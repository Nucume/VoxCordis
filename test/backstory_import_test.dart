import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:companion/data/voces/voces_library.dart';
import 'package:companion/data/voces/voces_models.dart';
import 'package:companion/features/voces/backstory_dialog.dart';
import 'package:companion/services/import/backstory_import.dart';

const _people = '''
Welcome to the Gull, a smuggler ship bound for Ember Coast.

## Characters
- **Mira Vane** (34): captain of the Gull, dry and quick, owes the wrong people money.
- Tomas: a dockhand of seventeen who knows every hiding place on the ship.

## The Lantern Guild
The Lantern Guild keeps the lighthouses lit and takes a tithe of every cargo. Its masters meet in the Glass Hall at Ember Point.
''';

String get _long =>
    '$_people\n## Old history\n${'The coast burned once. ' * 150}';

void main() {
  test('a backstory splits into setting, lore and people', () {
    final plan = BackstoryImport.plan(_long);
    expect(plan.settingAdded, contains('Welcome to the Gull'));
    expect(plan.people.map((e) => e.name), ['Mira Vane', 'Tomas']);
    expect(plan.entries, isNotEmpty);
    expect(plan.settingAfter, plan.settingAdded);
    expect(plan.isEmpty, isFalse);
    expect(BackstoryImport.plan('   ').isEmpty, isTrue);
  });

  test('existing characters are left out, and the setting can stay', () {
    const world = VocesWorld(id: 'w', name: 'Gull', setting: 'My own setting.');
    final plan = BackstoryImport.plan(
      _long,
      into: world,
      startInSetting: false,
      taken: {'tomas'},
    );
    expect(plan.people.map((e) => e.name), ['Mira Vane']);
    expect(plan.skippedPeople, ['Tomas']);
    expect(plan.settingAdded, isEmpty);
    expect(plan.settingAfter, 'My own setting.');
    // The start went to the lorebook instead.
    expect(plan.entries.first.title, 'Backstory');
    expect(plan.entries.first.text, contains('Welcome to the Gull'));

    final both = BackstoryImport.plan(_long, into: world);
    expect(both.settingAfter, startsWith('My own setting.\n\nWelcome'));
  });

  test('it saves a new world, and adds to one that exists', () async {
    final dir = Directory.systemTemp.createTempSync('backstory_import');
    addTearDown(() => dir.deleteSync(recursive: true));
    final lib = VocesLibrary.inside(p.join(dir.path));

    final plan = BackstoryImport.plan(_long);
    final got = await BackstoryImport.apply(
      plan,
      lib,
      newName: 'The Gull',
      adult: true,
      peopleNames: {'Mira Vane'},
    );
    expect(got.world!.narratorLed, isTrue);
    expect(got.world!.adult, isTrue);
    expect(got.world!.setting, contains('Welcome to the Gull'));
    expect(got.cast.map((c) => c.name), ['Mira Vane']);
    expect(got.lorebook!.name, 'The Gull backstory');
    expect(got.world!.lorebookIds, [got.lorebook!.id]);
    expect(got.world!.castIds, [got.cast.single.id]);

    // Added to that world: what it had stays, the new parts join it.
    final world = (await lib.worlds()).single;
    final more = BackstoryImport.plan(
      'A second tale.\n\n## The Docks\nThe docks smell of tar and salt, and '
      'the Dockmaster Rell never sleeps.',
      into: world,
      startInSetting: true,
    );
    final again = await BackstoryImport.apply(
      more,
      lib,
      into: world,
      peopleNames: {},
    );
    expect(again.world!.id, world.id);
    expect(again.world!.setting, startsWith(world.setting));
    expect(again.world!.setting, contains('A second tale.'));
    expect(again.world!.castIds, world.castIds);
    expect(again.world!.lorebookIds.length, greaterThanOrEqualTo(1));
    expect((await lib.worlds()).length, 1);
  });

  test('one long section is cut up instead of filling the setting', () {
    // "Backstory & Gameplay Rules" as the only heading, ~7000 characters.
    final body = [
      for (var i = 1; i <= 14; i++)
        'Part $i of the story. ${'The dorm halls are loud at night. ' * 14}',
    ].join('\n\n');
    final plan = BackstoryImport.plan('# Backstory & Gameplay Rules\n\n$body');
    expect(plan.settingAdded.length, lessThanOrEqualTo(1900));
    expect(plan.settingAdded, contains('Part 1 of the story'));
    expect(plan.entries.length, greaterThan(3));
    expect(plan.entries.first.title, contains('Backstory & Gameplay Rules'));
    // Nothing is lost: setting and lore together still hold every part.
    final all = [
      plan.settingAdded,
      for (final e in plan.entries) e.text,
    ].join('\n');
    for (var i = 1; i <= 14; i++) {
      expect(all, contains('Part $i of the story'));
    }

    // The same without any heading, and as one block of lines.
    final plain = BackstoryImport.plan(body);
    expect(plain.settingAdded.length, lessThanOrEqualTo(1900));
    final lines = BackstoryImport.plan(
      '## Rules\n${[for (var i = 0; i < 120; i++) 'Rule $i: ${'x' * 40}.'].join('\n')}',
    );
    expect(lines.settingAdded.length, lessThanOrEqualTo(1900));
    expect(lines.entries, isNotEmpty);
  });

  test('bracketed sections split on their names, and rules stay on', () {
    final text = [
      '[SCENARIO & WORLD:\nA lighthouse town where every door has a bell. '
          '${'The harbour never sleeps. ' * 12}\n]',
      '[PROGRESSION:\nThe player arrives by ferry. ${'They meet the keeper. ' * 14}\n]',
      '[tone:\nwarm and a little mischievous\n]',
      '[CRITICAL GAME RULES:\n1 NO PLAYER CONTROL: never act for the player\n'
          '${'2 CONSEQUENCES: every action has a cost and a rumour. ' * 30}\n]',
      '[OOC & COMMANDS:\nCOMMANDS: /stats /map /help\n]',
      '[PLACES:\nThe Bell Tower stands over the Salt Market. ${'Old stones. ' * 110}\n]',
    ].join('\n\n');
    final plan = BackstoryImport.plan(text);
    // The world, progression and tone stay in the setting.
    expect(plan.settingAdded, contains('SCENARIO & WORLD'));
    expect(plan.settingAdded, contains('PROGRESSION'));
    expect(plan.settingAdded.length, lessThanOrEqualTo(1900));
    expect(plan.settingAdded, isNot(contains('CRITICAL GAME RULES')));
    expect(plan.settingAdded, isNot(contains(']')));
    // Rules and commands are entries that are always on; places are keyed.
    final byTitle = {for (final e in plan.entries) e.title: e};
    expect(byTitle['CRITICAL GAME RULES']!.always, isTrue);
    // Short commands may sit in the setting, which is always read.
    expect(
      plan.settingAdded.contains('OOC & COMMANDS') ||
          byTitle['OOC & COMMANDS']!.always,
      isTrue,
    );
    expect(byTitle['PLACES']!.always, isFalse);
    expect(byTitle['PLACES']!.keys, contains('PLACES'));
    expect(plan.alwaysChars, greaterThan(plan.settingAfter.length));
  });

  testWidgets('the dialog shows what it would add before importing', (
    tester,
  ) async {
    BackstoryChoice? chosen;
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => chosen = await showBackstoryImport(
              context,
              worlds: const [],
              characterNames: const {},
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing yet. Paste the text above.'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, _long);
    await tester.pump();
    expect(find.textContaining('Setting and tone:'), findsOneWidget);
    expect(find.text('Mira Vane'), findsOneWidget);
    expect(find.textContaining('entries'), findsWidgets);

    // A new world needs a name before it can be imported.
    FilledButton button() => tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Import'),
    );
    expect(button().onPressed, isNull);
    await tester.enterText(
      find.widgetWithText(TextField, 'World name'),
      'The Gull',
    );
    await tester.pump();
    expect(button().onPressed, isNotNull);

    // Unticking a person leaves them out.
    await tester.tap(find.text('Tomas'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Import'));
    await tester.pumpAndSettle();
    expect(chosen!.newName, 'The Gull');
    expect(chosen!.people, {'Mira Vane'});
  });
}
