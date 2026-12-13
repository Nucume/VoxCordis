import '../../data/voces/voces_library.dart';
import '../../data/voces/voces_models.dart';
import 'scenario_split.dart';
import 'untrusted_text.dart';
import 'voces_import.dart';

/// What importing a pasted backstory would add, worked out before anything
/// is saved so the human can see it first.
class BackstoryPlan {
  const BackstoryPlan({
    required this.settingAdded,
    required this.settingAfter,
    required this.entries,
    required this.people,
    required this.skippedPeople,
    required this.cleaned,
  });

  /// The text this import puts in Setting and tone (empty when none).
  final String settingAdded;

  /// How Setting and tone reads afterwards.
  final String settingAfter;

  /// Lorebook entries it adds, called up when the story touches them.
  final List<LoreEntry> entries;

  /// People it names that would become characters.
  final List<ScenarioPerson> people;

  /// Names left out because a character of that name already exists.
  final List<String> skippedPeople;

  /// The pasted text after clean-up, cut at [BackstoryImport.maxChars].
  final String cleaned;

  BackstoryPlan withEntries(List<LoreEntry> entries) => BackstoryPlan(
    settingAdded: settingAdded,
    settingAfter: settingAfter,
    entries: entries,
    people: people,
    skippedPeople: skippedPeople,
    cleaned: cleaned,
  );

  /// What the narrator reads every turn from this import: the setting and
  /// the entries marked always.
  int get alwaysChars =>
      settingAfter.length +
      entries.where((e) => e.always).fold(0, (n, e) => n + e.text.length);

  bool get isEmpty => settingAdded.isEmpty && entries.isEmpty && people.isEmpty;
}

/// Turns a backstory pasted as plain text (from Soulkyn or anywhere) into
/// a world: the start becomes Setting and tone, the rest a lorebook, and
/// people it lists by name characters. Works for a new world or one that
/// exists, which then keeps what it has and gets the new parts added.
class BackstoryImport {
  static const maxChars = 60000;

  static final _rule = RegExp(
    r'\b(rules?|tone|style|commands?|ooc|instructions?|generation|state|'
    r'startup)\b',
    caseSensitive: false,
  );

  /// Whether a section titled [title] reads as rules for the narrator.
  static bool isRule(String title) => _rule.hasMatch(title);

  /// Works out what [text] would add.
  ///
  /// [into] is the world it is added to (null for a new one). With
  /// [startInSetting] false, an existing world's setting is left alone and
  /// the text's start becomes a lorebook entry instead. [taken] holds the
  /// lower-cased names of characters that already exist.
  static BackstoryPlan plan(
    String text, {
    VocesWorld? into,
    bool startInSetting = true,
    Set<String> taken = const {},
  }) {
    final cleaned = UntrustedText.clean(text, maxChars: maxChars);
    final split = ScenarioSplit.of(cleaned);
    // Rules, tone and commands have to hold every turn, and their headings
    // are never words a story says, so they are marked always.
    final entries = [
      for (final e in split.entries) e.copyWith(always: isRule(e.title)),
    ];
    var added = split.setting;
    final current = into?.setting.trim() ?? '';
    if (current.isNotEmpty && !startInSetting && added.isNotEmpty) {
      entries.insert(
        0,
        LoreEntry(
          title: 'Backstory',
          keys: ScenarioSplit.keysFor(into?.name, added),
          text: added,
        ),
      );
      added = '';
    }
    final people = <ScenarioPerson>[];
    final skipped = <String>[];
    for (final p in split.people) {
      if (taken.contains(p.name.toLowerCase())) {
        skipped.add(p.name);
      } else {
        people.add(p);
      }
    }
    return BackstoryPlan(
      settingAdded: added,
      settingAfter: added.isEmpty
          ? current
          : current.isEmpty
          ? added
          : '$current\n\n$added',
      entries: entries,
      people: people,
      skippedPeople: skipped,
      cleaned: cleaned,
    );
  }

  /// Saves [plan] into [library]. For a new world pass [newName] (and
  /// [adult]); for an existing one pass [into]. Only people whose names are
  /// in [peopleNames] become characters.
  static Future<VocesImported> apply(
    BackstoryPlan plan,
    VocesLibrary library, {
    VocesWorld? into,
    String? newName,
    bool adult = false,
    required Set<String> peopleNames,
  }) async {
    final worldName = into?.name ?? newName!.trim();
    final cast = [
      for (final p in plan.people)
        if (peopleNames.contains(p.name))
          await library.saveCharacter(
            VocesCharacter(
              id: '',
              name: p.name,
              line: VocesImport.firstSentence(p.text),
              sections: [SheetSection('Who they are', p.text)],
              source: 'A pasted backstory ($worldName)',
              created: DateTime.now(),
            ),
          ),
    ];
    final book = plan.entries.isEmpty
        ? null
        : await library.saveLorebook(
            Lorebook(
              id: '',
              name: '$worldName backstory',
              entries: plan.entries,
              source: 'imported',
            ),
          );
    var world = into;
    if (world == null) {
      world = VocesWorld(
        id: '',
        name: worldName,
        line: VocesImport.firstSentence(plan.settingAfter),
        setting: plan.settingAfter,
        narratorLed: true,
        adult: adult,
        source: 'A pasted backstory',
        created: DateTime.now(),
      );
    } else {
      world = world.copyWith(setting: plan.settingAfter);
    }
    world = await library.saveWorld(
      world.copyWith(
        castIds: [
          ...world.castIds,
          for (final c in cast)
            if (!world.castIds.contains(c.id)) c.id,
        ],
        lorebookIds: [
          ...world.lorebookIds,
          if (book != null && !world.lorebookIds.contains(book.id)) book.id,
        ],
      ),
    );
    return VocesImported(
      world: world,
      cast: cast,
      lorebook: book,
      notes: [
        if (into != null) 'It was added to the world; what was there stays.',
        if (plan.skippedPeople.isNotEmpty)
          'Left out, since they already exist as characters: '
              '${plan.skippedPeople.join(', ')}.',
        'Check the 18+ switch and the tags in the world\'s editor.',
      ],
    );
  }
}
