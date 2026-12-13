import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../data/voces/voces_models.dart';
import '../../services/import/backstory_import.dart';
import '../../theme/app_theme.dart';
import '../../theme/glass_popover.dart';

/// What the human chose in [showBackstoryImport].
typedef BackstoryChoice = ({
  BackstoryPlan plan,
  VocesWorld? into,
  String newName,
  bool adult,
  Set<String> people,
});

/// "Import from text": paste a backstory, pick a new world or one that
/// exists, see what would be added and how, and confirm. Null when
/// cancelled.
Future<BackstoryChoice?> showBackstoryImport(
  BuildContext context, {
  required List<VocesWorld> worlds,
  required Set<String> characterNames,
}) => showDialog<BackstoryChoice>(
  context: context,
  builder: (_) =>
      _BackstoryDialog(worlds: worlds, characterNames: characterNames),
);

class _BackstoryDialog extends StatefulWidget {
  const _BackstoryDialog({required this.worlds, required this.characterNames});

  final List<VocesWorld> worlds;
  final Set<String> characterNames;

  @override
  State<_BackstoryDialog> createState() => _BackstoryDialogState();
}

class _BackstoryDialogState extends State<_BackstoryDialog> {
  final _text = TextEditingController();
  final _name = TextEditingController();
  String? _worldId;
  var _adult = false;
  var _startInSetting = false;
  final _unticked = <String>{};
  // Entries whose Always tick was flipped from what was guessed.
  final _flipped = <String>{};
  String? _fileNote;

  VocesWorld? get _into =>
      widget.worlds.where((w) => w.id == _worldId).firstOrNull;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    _name.dispose();
    super.dispose();
  }

  BackstoryPlan get _plan {
    final plan = _basePlan;
    return plan.withEntries([
      for (final e in plan.entries)
        e.copyWith(always: e.always != _flipped.contains(e.title)),
    ]);
  }

  BackstoryPlan get _basePlan => BackstoryImport.plan(
    _text.text,
    into: _into,
    startInSetting: _into == null || _into!.setting.trim().isEmpty
        ? true
        : _startInSetting,
    taken: widget.characterNames,
  );

  Future<void> _openFile() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Text', extensions: ['txt', 'md']),
      ],
    );
    if (file == null) return;
    try {
      final text = await File(file.path).readAsString();
      if (!mounted) return;
      setState(() {
        _text.text = text;
        _fileNote = text.length > BackstoryImport.maxChars
            ? 'The file is long; only the first '
                  '${BackstoryImport.maxChars} characters are used.'
            : null;
      });
    } on Object {
      if (!mounted) return;
      setState(() => _fileNote = 'That file couldn\'t be read as text.');
    }
  }

  bool get _nameTaken {
    final n = _name.text.trim().toLowerCase();
    return n.isNotEmpty &&
        widget.worlds.any((w) => w.name.trim().toLowerCase() == n);
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 4),
    child: Text(
      text,
      style: TextStyle(
        fontWeight: FontWeight.w600,
        color: context.palette.textMuted,
        fontSize: 12.5,
      ),
    ),
  );

  String _snippet(String t, [int n = 220]) {
    final one = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    return one.length <= n ? one : '${one.substring(0, n).trim()}…';
  }

  List<Widget> _preview(BackstoryPlan plan) {
    final palette = context.palette;
    final muted = TextStyle(fontSize: 12, color: palette.textMuted);
    final into = _into;
    final entryNote = plan.entries.isEmpty
        ? null
        : '${plan.entries.length} '
              '${plan.entries.length == 1 ? 'entry' : 'entries'}, each '
              'shown only when the story touches its keywords.';
    return [
      _heading('What it will add'),
      if (plan.isEmpty)
        Text('Nothing yet. Paste the text above.', style: muted)
      else ...[
        Text(
          plan.settingAdded.isEmpty
              ? 'Setting and tone: unchanged.'
              : into == null || into.setting.trim().isEmpty
              ? 'Setting and tone: ${plan.settingAdded.length} characters '
                    '(always known to the narrator).'
              : 'Setting and tone: +${plan.settingAdded.length} characters '
                    'after what is there (${plan.settingAfter.length} in '
                    'all).',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        if (plan.settingAdded.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 4),
            child: Text(_snippet(plan.settingAdded), style: muted),
          ),
        if (plan.settingAfter.length > 3000 && plan.settingAdded.isNotEmpty)
          Text(
            'That is a long setting, and the narrator reads all of it every '
            'turn. Moving some to the lorebook keeps stories quicker.',
            style: muted.copyWith(color: palette.textMuted),
          ),
        const SizedBox(height: 6),
        Text(
          plan.entries.isEmpty
              ? 'Lorebook: nothing, the text is short enough to stay in the '
                    'setting.'
              : 'Lorebook "${into?.name ?? (_name.text.trim().isEmpty ? 'the new world' : _name.text.trim())} '
                    'backstory": $entryNote',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        if (plan.entries.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'Tick "always" for what the narrator must follow every turn '
              '(rules, tone, commands). The others come in only when their '
              'keywords show up in the story.',
              style: muted,
            ),
          ),
        for (final e in plan.entries)
          Row(
            children: [
              SizedBox(
                width: 28,
                child: Checkbox(
                  value: e.always,
                  onChanged: (v) => setState(() {
                    if (!_flipped.remove(e.title)) _flipped.add(e.title);
                  }),
                ),
              ),
              Expanded(
                child: Text(
                  '${e.title} · ${e.text.length} characters'
                  '${e.always || e.keys.isEmpty ? '' : '  (${e.keys.take(4).join(', ')})'}',
                  style: muted,
                ),
              ),
            ],
          ),
        const SizedBox(height: 6),
        Text(
          'Read every turn: ${plan.alwaysChars} characters (about '
          '${(plan.alwaysChars / 3.8).round()} tokens): the setting'
          '${plan.entries.any((e) => e.always) ? ' and the entries ticked' : ''}.',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        if (plan.people.isNotEmpty) ...[
          const SizedBox(height: 6),
          const Text(
            'Characters it names (tick the ones to add to the cast):',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          for (final p in plan.people)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: !_unticked.contains(p.name),
              onChanged: (v) => setState(
                () => v == true
                    ? _unticked.remove(p.name)
                    : _unticked.add(p.name),
              ),
              title: Text(p.name),
              subtitle: Text(_snippet(p.text, 110), style: muted),
            ),
        ],
        if (plan.skippedPeople.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Left out, since they already exist as characters: '
              '${plan.skippedPeople.join(', ')}.',
              style: muted,
            ),
          ),
      ],
      const SizedBox(height: 10),
      Text(
        'How it is split: the start (about 1800 characters) becomes Setting '
        'and tone; the rest is cut at headings or paragraphs into lorebook '
        'entries; people listed by name, like "Mira: captain of…", become '
        'characters. You can edit all of it afterwards.',
        style: muted,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final plan = _plan;
    final into = _into;
    final newWorld = into == null;
    final ok =
        !plan.isEmpty &&
        (!newWorld || (_name.text.trim().isNotEmpty && !_nameTaken));
    return AlertDialog(
      title: const Text('Import a backstory from text'),
      content: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _text,
                minLines: 6,
                maxLines: 10,
                decoration: const InputDecoration(
                  labelText: 'The backstory',
                  hintText: 'Paste it here…',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _openFile,
                  icon: const Icon(Icons.description_outlined),
                  label: const Text('Open a .txt or .md file'),
                ),
              ),
              if (_fileNote != null)
                Text(
                  _fileNote!,
                  style: TextStyle(fontSize: 12, color: palette.textMuted),
                ),
              _heading('Where it goes'),
              GlassSelect<String?>(
                value: _worldId,
                width: 320,
                options: [
                  const GlassOption<String?>(null, 'A new world'),
                  for (final w in widget.worlds)
                    GlassOption<String?>(w.id, 'Added to ${w.name}'),
                ],
                onChanged: (v) => setState(() {
                  _worldId = v;
                  _unticked.clear();
                  _flipped.clear();
                }),
              ),
              if (newWorld) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _name,
                  decoration: InputDecoration(
                    labelText: 'World name',
                    errorText: _nameTaken
                        ? 'A world with this name exists. Pick another, or '
                              'add to that world above.'
                        : null,
                    border: const OutlineInputBorder(),
                  ),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _adult,
                  onChanged: (v) => setState(() => _adult = v ?? false),
                  title: const Text('18+ world'),
                  subtitle: const Text(
                    'Only shown while Mature content is on in Settings.',
                  ),
                ),
              ] else if (into.setting.trim().isNotEmpty)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _startInSetting,
                  onChanged: (v) =>
                      setState(() => _startInSetting = v ?? false),
                  title: const Text('Also add the start to Setting and tone'),
                  subtitle: const Text(
                    'Off keeps the setting as it is and puts the start in '
                    'the lorebook instead.',
                  ),
                ),
              ..._preview(plan),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: !ok
              ? null
              : () => Navigator.pop<BackstoryChoice>(context, (
                  plan: plan,
                  into: into,
                  newName: _name.text.trim(),
                  adult: _adult,
                  people: {
                    for (final p in plan.people)
                      if (!_unticked.contains(p.name)) p.name,
                  },
                )),
          child: const Text('Import'),
        ),
      ],
    );
  }
}
