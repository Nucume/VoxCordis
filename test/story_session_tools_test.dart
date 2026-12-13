import 'dart:io';

import 'package:companion/app_scope.dart';
import 'package:companion/data/database.dart';
import 'package:companion/data/database_key.dart';
import 'package:companion/data/settings.dart';
import 'package:companion/data/voces/story_log.dart';
import 'package:companion/data/voces/voces_library.dart';
import 'package:companion/data/voces/voces_models.dart';
import 'package:companion/services/runtime/runtime_controller.dart';
import 'package:companion/services/secret_store.dart';
import 'package:companion/services/voces/story_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The story tools the window and a phone share: rename, branch, save
/// someone to Characters.
void main() {
  late Directory tmp;
  late AppServices services;
  late VocesLibrary lib;
  late StorySession s;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('story_tools');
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
          // Nothing here answers: these tests never ask the model.
          llmEndpoint: 'http://127.0.0.1:9/v1',
          llmMode: LlmMode.external,
          llmModel: 'mock',
        ),
      ),
      db: await openAppDatabase(inMemoryDatabasePath),
      dbKey: key,
      runtime: RuntimeController(tmp),
    );
    lib = VocesLibrary.inside(tmp.path);
    final haru = await lib.saveCharacter(
      const VocesCharacter(id: '', name: 'Haru'),
    );
    final mira = await lib.saveCharacter(
      const VocesCharacter(id: '', name: 'Mira'),
    );
    final world = await lib.saveWorld(
      VocesWorld(
        id: '',
        name: 'Ember',
        castIds: [mira.id],
        openings: const [Opening('Docks', 'Rain on the docks.')],
      ),
    );
    final story = await lib.startStory(
      world: world,
      player: haru,
      title: 'Debt',
      opening: world.openings.first,
    );
    s = services.openStory(lib, story, cast: [mira.id]);
    for (var i = 0; i < 100 && s.turns.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(s.error, isNull);
    expect(s.turns, hasLength(1));
  });

  tearDown(() async {
    await services.releaseStory(s);
    // Work the session started in the background may still be finishing.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await tmp.delete(recursive: true).then((_) {}, onError: (_) {});
  });

  test('rename keeps the new title in the library', () async {
    await s.rename('  Old Debts ');
    expect(s.story.title, 'Old Debts');
    final saved = (await lib.stories()).single;
    expect(saved.title, 'Old Debts');
    await s.rename('   ');
    expect(s.story.title, 'Old Debts');
  });

  test('a branch copies the turns up to the one picked', () async {
    final t2 = await s.add(TurnKind.say, 'Hello.');
    await s.add(TurnKind.narrator, 'Mira looks up.');
    final copy = await s.branch(t2, title: 'Debt (branch)');
    expect(copy.id, isNot(s.story.id));
    expect(copy.title, 'Debt (branch)');
    expect(copy.turns, 2);
    final log = await services.openStoryLog(copy.id);
    try {
      expect(
        [for (final t in await log.turns()) t.text],
        ['Rain on the docks.', 'Hello.'],
      );
    } finally {
      await log.close();
    }
    // This story stays as it was.
    expect(s.turns, hasLength(3));
  });

  test('a branch taken while the story is being saved still works', () async {
    // Branching right after a turn: the story's own file is still being
    // written (beside it, then renamed), and the copy must not trip over
    // the temporary file (here also one a crash left behind).
    File(
      '${lib.storyFolder(s.story.id)}/notes.json.tmp',
    ).writeAsStringSync('{"half": ');
    for (var i = 0; i < 20; i++) {
      final saving = lib.saveStory(s.story.copyWith(place: 'Pier $i'));
      final copy = await lib.branchStory(s.story, title: 'Branch $i');
      await saving;
      expect(copy.title, 'Branch $i');
      final files = Directory(
        lib.storyFolder(copy.id),
      ).listSync(recursive: true).map((e) => e.path);
      expect(files.where((f) => f.endsWith('.tmp')), isEmpty);
    }
  });

  test('saving someone to Characters picks a free name', () async {
    final mira = s.engine!.world.cast.values.firstWhere(
      (c) => c.name == 'Mira',
    );
    final saved = await s.saveToCharacters(mira.id);
    expect(saved!.name, 'Mira 2');
    final again = await s.saveToCharacters(mira.id);
    expect(again!.name, 'Mira 3');
    expect(await s.saveToCharacters('nobody'), isNull);
  });

  test('turn finds a turn by id', () async {
    final t = await s.add(TurnKind.say, 'Hi.');
    expect(s.turn(t.id)?.text, 'Hi.');
    expect(s.turn(999), isNull);
  });
}
