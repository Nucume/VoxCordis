import '../../data/voces/voces_models.dart';
import '../voces/sentence_words.dart';

/// One named person found in a card's scenario.
class ScenarioPerson {
  const ScenarioPerson(this.name, this.text);
  final String name;
  final String text;
}

/// A card's long scenario cut up for a narrator-led world: the start stays
/// in the world's setting (what the narrator always knows), the rest
/// becomes lore entries called up when the story touches them, and people
/// listed by name (under a heading like "Characters") become characters.
class ScenarioSplit {
  const ScenarioSplit({
    required this.setting,
    required this.entries,
    required this.people,
  });

  final String setting;
  final List<LoreEntry> entries;
  final List<ScenarioPerson> people;

  /// About how much of the scenario stays in the setting.
  static const settingChars = 1800;
  static const maxPeople = 12;
  static const maxEntries = 120;

  /// A block longer than this is cut into parts at paragraph ends, so one
  /// long section can't land whole in the setting or in one lore entry.
  static const maxPiece = 1400;

  static ScenarioSplit of(String text, {bool manyPeople = false}) {
    final blocks = _cutBig(
      _blocks(unbracket(text.replaceAll('\r\n', '\n').trim())),
      manyPeople,
    );
    final setting = StringBuffer();
    final entries = <LoreEntry>[];
    final people = <ScenarioPerson>[];
    final seen = <String>{};
    var lastPartInLore = false;
    for (final b in blocks) {
      final castBlock =
          manyPeople ||
          (b.heading != null && _castHeading.hasMatch(b.heading!));
      if (castBlock) {
        final found = _people(b.body);
        for (final p in found) {
          if (people.length >= maxPeople) break;
          if (seen.add(p.name.toLowerCase())) people.add(p);
        }
        // A block that was only a list of people needs no lore entry too.
        if (found.isNotEmpty && _leftover(b.body, found).length < 80) {
          continue;
        }
      }
      final whole = b.heading == null ? b.body : '${b.heading}\n${b.body}';
      // The later parts of a long section follow its first part into the
      // lorebook, rather than a short tail slipping into the setting.
      final follows = b.part > 1 && lastPartInLore;
      if (!follows &&
          (setting.length + whole.length <= settingChars ||
              setting.isEmpty && entries.isEmpty)) {
        lastPartInLore = false;
        if (setting.isNotEmpty) setting.write('\n\n');
        setting.write(whole);
        continue;
      }
      lastPartInLore = true;
      if (entries.length >= maxEntries) continue;
      entries.add(
        LoreEntry(
          title: b.heading ?? _title(b.body),
          keys: keysFor(b.base ?? b.heading, b.body),
          text: b.body,
        ),
      );
    }
    return ScenarioSplit(
      setting: setting.toString().trim(),
      entries: entries,
      people: people,
    );
  }

  static final _castHeading = RegExp(
    r'character|cast|npc|people|companion|who.?s who|residents|crew|'
    r'members|personas?',
    caseSensitive: false,
  );

  /// A heading line: markdown `#`, a whole bold line, or a short line in
  /// capitals or ending with a colon.
  static final _headingLine = RegExp(
    r'^\s*(?:#{1,6}\s+(.+?)\s*#*|\*\*([^*]{2,60})\*\*:?|__([^_]{2,60})__:?|'
    r'([A-Z][A-Z0-9 &/\x27-]{2,40}):?|([A-Z][^.!?:\n]{1,40}):)\s*$',
  );

  /// Prompts written as `[SECTION NAME:` … `]` blocks (common in game and
  /// roleplay cards) get a heading per section, so each one splits on
  /// its own. Text with fewer than two such sections is left as it is.
  static String unbracket(String text) {
    final open = RegExp(r'^\[([^\n\]:]{2,60}):[ \t]*$', multiLine: true);
    if (open.allMatches(text).length < 2) return text;
    return text
        .replaceAllMapped(open, (m) => '## ${m.group(1)!.trim()}')
        .replaceAll(RegExp(r'^[ \t]*\][ \t]*\n?', multiLine: true), '');
  }

  /// Cuts blocks longer than [maxPiece] into parts, each at paragraph
  /// ends (or line, then sentence ends when there are no paragraphs). A
  /// part after the first is titled `heading (2)` and keeps the heading
  /// as [base] for its keywords. People lists stay whole.
  static List<({String? heading, String body, String? base, int part})> _cutBig(
    List<({String? heading, String body})> blocks,
    bool manyPeople,
  ) {
    final out = <({String? heading, String body, String? base, int part})>[];
    for (final b in blocks) {
      final isCast =
          manyPeople ||
          (b.heading != null && _castHeading.hasMatch(b.heading!));
      if (isCast || b.body.length <= maxPiece) {
        out.add((heading: b.heading, body: b.body, base: null, part: 0));
        continue;
      }
      final parts = _pieces(b.body);
      for (var i = 0; i < parts.length; i++) {
        out.add((
          heading: i == 0
              ? b.heading
              : '${b.heading ?? _title(parts[i])} (${i + 1})',
          body: parts[i],
          base: i == 0 ? null : b.heading,
          part: i + 1,
        ));
      }
    }
    return out;
  }

  /// [text] cut at paragraph ends, and any paragraph still longer than
  /// [maxPiece] at line ends, then sentence ends.
  static List<String> _units(String text, int level) {
    final seps = [RegExp(r'\n\s*\n'), RegExp(r'\n'), RegExp(r'(?<=[.!?])\s+')];
    if (level >= seps.length) return [text];
    return [
      for (final u in text.split(seps[level]).map((u) => u.trim()))
        if (u.isNotEmpty)
          if (u.length > maxPiece) ..._units(u, level + 1) else u,
    ];
  }

  /// [body] in parts of at most [maxPiece] characters where it can be.
  static List<String> _pieces(String body) {
    final units = _units(body, 0);
    final parts = <String>[];
    final cur = StringBuffer();
    for (final u in units) {
      if (cur.isNotEmpty && cur.length + u.length + 2 > maxPiece) {
        parts.add(cur.toString().trim());
        cur.clear();
      }
      if (cur.isNotEmpty) cur.write('\n\n');
      cur.write(u);
    }
    if (cur.isNotEmpty) parts.add(cur.toString().trim());
    return parts;
  }

  static List<({String? heading, String body})> _blocks(String text) {
    final out = <({String? heading, String body})>[];
    String? heading;
    final body = StringBuffer();
    void flush() {
      final b = body.toString().trim();
      if (b.isNotEmpty) out.add((heading: heading, body: b));
      body.clear();
    }

    final lines = text.split('\n');
    final hasHeadings = lines.any((l) => _headingLine.hasMatch(l));
    for (final line in lines) {
      final m = hasHeadings ? _headingLine.firstMatch(line) : null;
      if (m != null) {
        flush();
        heading = [
          for (var i = 1; i <= 5; i++) m.group(i),
        ].firstWhere((g) => g != null)!.trim();
        continue;
      }
      if (!hasHeadings && line.trim().isEmpty) {
        // No headings: each paragraph is a block, joined until a
        // reasonable size so the lore isn't a hundred scraps.
        if (body.length > 500) flush();
        body.write('\n');
        continue;
      }
      body.writeln(line);
    }
    flush();
    return out;
  }

  /// "Mira Vane: captain of …", "- **Tomas** (17) - a dockhand …".
  static final _personLine = RegExp(
    r'^\s*(?:[-*•]\s*)?\**([A-Z][\p{L}\x27’.-]+(?: [A-Z][\p{L}\x27’.-]+){0,2})'
    r'\**\s*(?:\([^)]{0,40}\))?\s*\**\s*[:–—-]\s*\**\s*(.{15,})$',
    unicode: true,
  );

  static const _notNames = {
    'note',
    'notes',
    'rules',
    'rule',
    'setting',
    'world',
    'story',
    'plot',
    'location',
    'locations',
    'goal',
    'goals',
    'tone',
    'style',
    'important',
    'warning',
    'scenario',
    'start',
    'ooc',
    'system',
    'narrator',
    'user',
    'the',
    'you',
    'example',
    'tip',
    'stats',
    'level',
    'hp',
    'quest',
  };

  static List<ScenarioPerson> _people(String body) => [
    for (final line in body.split('\n'))
      if (_personLine.firstMatch(line) case final m?)
        if (!_notNames.contains(m.group(1)!.toLowerCase()) &&
            !_notNames.contains(m.group(1)!.split(' ').first.toLowerCase()))
          ScenarioPerson(
            m.group(1)!.trim(),
            m.group(2)!.replaceAll('**', '').trim(),
          ),
  ];

  static String _leftover(String body, List<ScenarioPerson> found) => [
    for (final line in body.split('\n'))
      if (_personLine.firstMatch(line) == null) line,
  ].join('\n').trim();

  static String _title(String body) {
    final words = body
        .replaceAll(RegExp(r'[*#_]'), '')
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(6)
        .join(' ');
    return words.length > 50 ? '${words.substring(0, 49)}…' : words;
  }

  /// The heading's words, and names said often in the body: capitalised
  /// words not at the start of a sentence.
  static List<String> keysFor(String? heading, String body) {
    final keys = <String>[];
    if (heading != null) {
      final h = heading
          .replaceAll(RegExp(r'[^\p{L}\p{N} \x27-]', unicode: true), '')
          .trim();
      if (h.isNotEmpty && h.length <= 40) keys.add(h);
    }
    final counts = <String, int>{};
    for (final m in RegExp(
      r'(?<![.!?]\s)(?<!^)\b([A-Z][\p{L}\x27-]{2,}(?: [A-Z][\p{L}\x27-]{2,})?)',
      unicode: true,
      multiLine: true,
    ).allMatches(body)) {
      final w = m.group(1)!;
      if (sentenceWords.contains(w.split(' ').first)) continue;
      counts[w] = (counts[w] ?? 0) + 1;
    }
    final top = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final e in top.take(4)) {
      if (!keys.any((k) => k.toLowerCase() == e.key.toLowerCase())) {
        keys.add(e.key);
      }
    }
    return keys;
  }
}
