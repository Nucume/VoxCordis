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
import 'package:path/path.dart' as p;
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

/// Making and changing the Voces Mundi library from a phone.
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

  test('a world made on the phone is tidied and saved', () async {
    final mira = await lib.saveCharacter(
      const VocesCharacter(id: '', name: 'Mira'),
    );
    final r = await ask('voces.world.save', {
      'item': {
        'name': ' Ember Coast ',
        'line': 'Salt and smugglers',
        'tags': ['Cosy', 'Gore', 'Not a tag', 'Mystery', 'Horror'],
        'cast': [mira.id, 'nobody'],
        'lorebooks': ['missing'],
        'chatExamples': ['a' * 1000, '', 'b', 'c', 'd', 'e'],
        'openings': [
          {'title': 'Docks', 'text': 'Rain.'},
          {'title': 'Empty', 'text': '  '},
        ],
        'adult': false,
        // Never taken from the phone.
        'source': 'phone says so',
      },
    });
    final w = (await lib.worlds()).single;
    expect(w.id, r['id']);
    expect(w.name, 'Ember Coast');
    // Gore is for 18+ worlds; unknown tags go.
    expect(w.tags, ['Cosy', 'Mystery']);
    expect(w.castIds, [mira.id]);
    expect(w.lorebookIds, isEmpty);
    expect(w.chatExamples, hasLength(4));
    expect(w.chatExamples.first, hasLength(VocesWorld.maxExampleChars));
    expect(w.openings.map((o) => o.title), ['Docks']);
    expect(w.source, '');
  });

  test('18+ worlds need Mature content on the PC', () async {
    expect(
      () => ask('voces.world.save', {
        'item': {'name': 'Pit', 'adult': true},
      }),
      throwsA(isA<PhoneError>()),
    );
  });

  test('an uploaded picture becomes the world picture', () async {
    final png = base64.encode([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, //
    ]);
    final r = await ask('voces.world.save', {
      'item': {'name': 'Ember'},
      'picture': {'data': png},
    });
    final w = (await lib.worlds()).single;
    expect(w.id, r['id']);
    expect(lib.worldPicture(w)!.existsSync(), isTrue);
    expect(p.extension(w.picture!), '.png');
    // Not a picture at all.
    expect(
      () => ask('voces.world.save', {
        'item': {'id': w.id, 'name': 'Ember'},
        'picture': {'data': base64.encode(utf8.encode('hello'))},
      }),
      throwsA(isA<PhoneError>()),
    );
    // Only pictures VoxCordis gave the phone can be picked by name.
    expect(
      () => ask('voces.world.save', {
        'item': {'id': w.id, 'name': 'Ember'},
        'picture': {'ref': 'p999'},
      }),
      throwsA(isA<PhoneError>()),
    );
  });

  test('a character name may not be taken twice', () async {
    await ask('voces.character.save', {
      'item': {
        'name': 'Mira',
        'sections': [
          {'heading': 'Who they are', 'text': 'A smuggler.'},
          {'heading': '', 'text': ''},
        ],
      },
    });
    final mira = (await lib.characters()).single;
    expect(mira.sections, hasLength(1));
    expect(
      () => ask('voces.character.save', {
        'item': {'name': ' mira '},
      }),
      throwsA(isA<PhoneError>()),
    );
    // Saving herself under her own name is fine.
    await ask('voces.character.save', {
      'item': {'id': mira.id, 'name': 'Mira', 'line': 'Captain'},
    });
    expect((await lib.characters()).single.line, 'Captain');
  });

  test('deleting a character takes them out of every world', () async {
    final mira = await lib.saveCharacter(
      const VocesCharacter(id: '', name: 'Mira'),
    );
    final book = await lib.saveLorebook(const Lorebook(id: '', name: 'Lore'));
    final w = await lib.saveWorld(
      VocesWorld(
        id: '',
        name: 'Ember',
        castIds: [mira.id],
        lorebookIds: [book.id],
      ),
    );
    final before = services.vocesChanged.value;
    await ask('voces.character.delete', {'id': mira.id});
    await ask('voces.lorebook.delete', {'id': book.id});
    final after = (await lib.worlds()).single;
    expect(after.id, w.id);
    expect(after.castIds, isEmpty);
    expect(after.lorebookIds, isEmpty);
    expect(await lib.characters(), isEmpty);
    expect(services.vocesChanged.value, before + 2);
  });

  test('a lorebook is saved whole, and Try it finds its entries', () async {
    final r = await ask('voces.lorebook.save', {
      'item': {
        'name': 'Harbour',
        'entries': [
          {
            'title': 'Gull',
            'keys': ['gull', 'tavern'],
            'text': 'A tavern.',
          },
          {'title': '', 'keys': <String>[], 'text': ''},
          {'title': 'Tone', 'text': 'Grim.', 'always': true},
        ],
      },
    });
    final b = (await lib.lorebooks()).single;
    expect(b.id, r['id']);
    expect(b.entries.map((e) => e.title), ['Gull', 'Tone']);
    final hits = await ask('voces.lore.try', {
      'line': 'We meet at the tavern.',
      'entries': [for (final e in b.entries) e.toJson()],
    });
    expect(hits['hits'], [0, 1]);
  });

  test('drafts are the same ones the PC editors open', () async {
    await ask('voces.draft.keep', {
      'kind': 'world',
      'id': '',
      'item': {'name': 'Half a world'},
    });
    expect(lib.draft('world-new')?.item['name'], 'Half a world');
    final info = await ask('voces.world', {'id': ''});
    expect((info['draft'] as Map)['item'], {'name': 'Half a world'});
    await ask('voces.draft.drop', {'kind': 'world', 'id': ''});
    expect(lib.draft('world-new'), isNull);
    expect(
      () => ask('voces.draft.keep', {
        'kind': 'world',
        'id': '../x',
        'item': {'name': 'x'},
      }),
      throwsA(isA<PhoneError>()),
    );
  });

  test(
    'the home lists characters and lorebooks; pages say where they are used',
    () async {
      final mira = await lib.saveCharacter(
        const VocesCharacter(id: '', name: 'Mira', line: 'Lamplighter'),
      );
      final book = await lib.saveLorebook(
        const Lorebook(
          id: '',
          name: 'Lore',
          entries: [
            LoreEntry(title: 'Gull', keys: ['gull'], text: 'A tavern'),
          ],
        ),
      );
      final w = await lib.saveWorld(
        VocesWorld(
          id: '',
          name: 'Ember',
          castIds: [mira.id],
          lorebookIds: [book.id],
        ),
      );
      final home = await ask('voces');
      final people = (home['characters']! as List).cast<Map<String, Object?>>();
      expect(people.single['name'], 'Mira');
      expect(people.single['worlds'], 1);
      final books = (home['lorebooks']! as List).cast<Map<String, Object?>>();
      expect(books.single['entries'], 1);
      expect(books.single['worlds'], 1);

      final world = await ask('voces.world', {'id': w.id});
      expect((world['world']! as Map)['name'], 'Ember');
      expect((world['art']! as Map)['colors'], hasLength(greaterThan(1)));
      final who = await ask('voces.character', {'id': mira.id});
      expect((who['worlds']! as List).single, {'id': w.id, 'name': 'Ember'});
      expect(who['art'], isA<Map>());
      final lore = await ask('voces.lorebook', {'id': book.id});
      expect((lore['worlds']! as List).single, {'id': w.id, 'name': 'Ember'});
      // A new one: nothing saved yet, the parts a sheet starts with.
      final fresh = await ask('voces.character', {'id': ''});
      expect(fresh['character'], isNull);
      expect(fresh['parts'], isNotEmpty);
    },
  );
}
