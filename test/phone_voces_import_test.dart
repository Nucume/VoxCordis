import 'dart:convert';
import 'dart:io';

import 'package:companion/app_scope.dart';
import 'package:companion/data/database.dart';
import 'package:companion/data/database_key.dart';
import 'package:companion/data/settings.dart';
import 'package:companion/data/voces/voces_library.dart';
import 'package:companion/data/voces/voces_models.dart';
import 'package:companion/services/phone/phone_devices.dart';
import 'package:companion/services/phone/phone_server.dart';
import 'package:companion/services/runtime/runtime_controller.dart';
import 'package:companion/services/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Link implements PhoneLink {
  final sent = <Map<String, Object?>>[];

  @override
  PairedPhone? get phone => null;

  @override
  Future<void> send(Map<String, Object?> message) async => sent.add(message);

  @override
  Future<void> close() async {}
}

/// Importing into Voces Mundi from a phone.
void main() {
  late Directory tmp;
  late AppServices services;
  late VocesLibrary lib;
  final link = _Link();

  Future<Map<String, Object?>> ask(String op, [Map<String, Object?>? r]) =>
      services.phone.handle(link, op, r ?? const {});

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('phone_voces');
    final key = DatabaseKey(
      tmp,
      secrets: SecretStore(Directory('${tmp.path}/secrets'), system: false),
    );
    await key.unlock();
    services = AppServices(
      settings: SettingsStore(
        File('${tmp.path}/settings.json'),
        AppSettings(
          companionName: 'Aria',
          userName: 'Haru',
          companionFolder: '${tmp.path}/Aria',
          modelsFolder: '${tmp.path}/models',
          llmEndpoint: 'http://127.0.0.1:9/v1',
          llmMode: LlmMode.external,
          llmModel: 'mock',
          vocesMundi: true,
        ),
      ),
      db: await openAppDatabase(inMemoryDatabasePath),
      dbKey: key,
      runtime: RuntimeController(tmp),
    );
    services.phone.connected(link);
    lib = VocesLibrary.inside(tmp.path);
  });

  tearDown(() async {
    services.phone.disconnected(link);
    await tmp.delete(recursive: true).then((_) {}, onError: (_) {});
  });

  String b64(String s) => base64.encode(utf8.encode(s));

  const card = {
    'spec': 'chara_card_v2',
    'data': {
      'name': 'Mira',
      'description': 'A lamplighter who keeps a smuggler\'s ledger.',
      'character_book': {
        'entries': [
          {
            'keys': ['gull'],
            'content': 'The Gull is the tavern on the quay.',
          },
        ],
      },
    },
  };

  test('a card file is shown first, then saved as a character', () async {
    final read = await ask('voces.import.file', {
      'name': 'mira.json',
      'data': b64(jsonEncode(card)),
    });
    expect((read['card']! as Map)['name'], 'Mira');
    expect((read['lorebook']! as Map)['entries'], 1);
    expect(await lib.characters(), isEmpty);
    final got = await ask('voces.import.save', {'token': read['token']});
    expect(got['name'], 'Mira');
    expect((await lib.characters()).single.name, 'Mira');
    expect((await lib.lorebooks()).single.entries, hasLength(1));
    // The read is spent.
    expect(
      () => ask('voces.import.save', {'token': read['token']}),
      throwsA(isA<PhoneError>()),
    );
  });

  test('a taken name is asked for, never replaced', () async {
    await lib.saveCharacter(const VocesCharacter(id: '', name: 'Mira'));
    final read = await ask('voces.import.file', {
      'name': 'mira.json',
      'data': b64(jsonEncode(card)),
    });
    final first = await ask('voces.import.save', {'token': read['token']});
    expect(first['clash'], {
      'kind': 'character',
      'name': 'Mira',
      'suggest': 'Mira 2',
    });
    expect(await lib.characters(), hasLength(1));
    final got = await ask('voces.import.save', {
      'token': read['token'],
      'names': {'character': 'Mira of the Gull'},
    });
    expect(got['name'], 'Mira of the Gull');
    final names = {for (final c in await lib.characters()) c.name};
    expect(names, {'Mira', 'Mira of the Gull'});
    // The card's own lorebook follows the new name.
    expect((await lib.lorebooks()).single.name, "Mira of the Gull's lore");
  });

  test('a card can come in as a world the narrator runs', () async {
    final read = await ask('voces.import.file', {
      'name': 'mira.json',
      'data': b64(jsonEncode(card)),
    });
    final got = await ask('voces.import.save', {
      'token': read['token'],
      'world': true,
    });
    final world = (await lib.worlds()).single;
    expect(got['world'], world.id);
    expect(world.narratorLed, true);
  });

  test('a lorebook file comes in as a lorebook', () async {
    final read = await ask('voces.import.file', {
      'name': 'harbour.json',
      'data': b64(
        jsonEncode({
          'entries': {
            '0': {
              'key': ['gull'],
              'content': 'A tavern.',
              'comment': 'The Gull',
            },
          },
        }),
      ),
    });
    expect(read['card'], isNull);
    expect((read['lorebook']! as Map)['entries'], 1);
    final got = await ask('voces.import.save', {'token': read['token']});
    expect((await lib.lorebooks()).single.id, got['lorebook']);
  });

  test('what is not a card says so', () async {
    expect(
      () => ask('voces.import.file', {'name': 'x.json', 'data': b64('hello')}),
      throwsA(isA<PhoneError>()),
    );
    expect(
      () => ask('voces.import.link', {'url': 'https://example.com/@x'}),
      throwsA(isA<PhoneError>()),
    );
  });

  test('a backstory is planned, then saved as a new world', () async {
    const text = '''
The Ember Coast is black sand under a smoking volcano. Ships come in at dusk.

## Characters
- Mira: a lamplighter who knows every alley in the port.
- Oren: a retired excise man who still counts every crate.
''';
    final plan = await ask('voces.backstory.plan', {'text': text});
    expect(plan['empty'], false);
    expect(plan['settingAdded'], greaterThan(0));
    final people = [
      for (final p in plan['people']! as List) (p as Map)['name'],
    ];
    expect(people, containsAll(['Mira', 'Oren']));
    final got = await ask('voces.backstory.save', {
      'text': text,
      'name': 'Ember Coast',
      'people': ['Mira'],
    });
    final world = (await lib.worlds()).single;
    expect(got['world'], world.id);
    expect(world.name, 'Ember Coast');
    expect((await lib.characters()).map((c) => c.name), ['Mira']);
    // A name that is taken is refused.
    expect(
      () => ask('voces.backstory.save', {
        'text': text,
        'name': 'ember coast',
        'people': <String>[],
      }),
      throwsA(isA<PhoneError>()),
    );
  });

  test('a Soulkyn chat export becomes a story', () async {
    const csv = '''Created At,From,Message
2026-09-09T19:22:44Z,System,"Welcome to Harbor Town! You just moved in next door."
2026-09-09T19:22:44Z,System,"(Out of context: Generate the opening  Lina Moss greets Robin according to the scenario established in the intro, you have no previous memories)"
2026-09-09T19:22:44Z,Lina Moss,"*Lina waves from the porch* Hey, neighbour! I'm Lina."
2026-09-09T19:29:20Z,sailor_77,"*waves back* Hi Lina, I'm Robin."
2026-09-09T19:31:53Z,Lina Moss,"*She pours two cups* Here you go."
''';
    final read = await ask('voces.import.file', {
      'name': 'chat.csv',
      'data': b64(csv),
    });
    final chat = read['chat']! as Map;
    expect(chat['kyn'], 'Lina Moss');
    expect(chat['persona'], 'Robin');
    final got = await ask('voces.chat.save', {
      'token': read['token'],
      'how': 'character',
      'title': 'Next door',
    });
    final story = (await lib.stories()).single;
    expect(got['story'], story.id);
    expect(story.title, 'Next door');
    expect((await lib.worlds()).single.narratorLed, false);
  });
}
