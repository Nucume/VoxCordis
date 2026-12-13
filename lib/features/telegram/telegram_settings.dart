import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_scope.dart';
import '../../data/settings.dart';
import '../../theme/app_theme.dart';
import '../../widgets/calm_progress.dart';
import '../phone/phone_settings.dart' show QrPainter;
import '../settings/settings_text.dart';

/// Settings → Connections → Telegram: connect a bot the human made with
/// @BotFather, link their own Telegram account to it with a code, and pick
/// what the companion sends there.
///
/// Saved at once, like the rest of Connections.
class TelegramSettings extends StatefulWidget {
  const TelegramSettings({super.key});

  @override
  State<TelegramSettings> createState() => _TelegramSettingsState();
}

class _TelegramSettingsState extends State<TelegramSettings> {
  final _token = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _tested;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await AppScope.of(context).telegram.connect(_token.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
      if (error == null) _token.clear();
    });
  }

  Future<void> _save(TelegramPrefs t) {
    final store = AppScope.of(context).settings;
    return store.update(store.value.copyWith(telegram: t));
  }

  Future<void> _test() async {
    final error = await AppScope.of(context).telegram.test();
    if (!mounted) return;
    setState(() => _tested = error ?? 'Sent. Check Telegram.');
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final bridge = services.telegram;
    return ListenableBuilder(
      listenable: Listenable.merge([
        services.settings,
        bridge.problem,
        bridge.code,
      ]),
      builder: (context, _) {
        final s = services.settings.value;
        final t = s.telegram;
        final problem = bridge.problem.value;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsSection('Telegram'),
            SettingsNote(
              'Let ${s.companionName} text you on Telegram: pokes, '
              'reminders and task results reach your phone wherever you '
              'are, and you can write back while VoxCordis runs on this '
              'computer. Telegram\'s servers carry these messages (bots '
              'can\'t use secret chats), so they are not end-to-end '
              'encrypted like the phone page.',
            ),
            const SizedBox(height: 12),
            if (problem != null && t.on)
              SettingsNote(problem, color: Theme.of(context).colorScheme.error),
            if (!t.on)
              ..._connectForm(s)
            else if (!t.linked)
              ..._linkStep(s)
            else
              ..._linked(s),
            if (_error case final e?)
              SettingsNote(e, color: Theme.of(context).colorScheme.error),
          ],
        );
      },
    );
  }

  List<Widget> _connectForm(AppSettings s) => [
    Text(
      '1. In Telegram, open @BotFather, send /newbot, and give the bot a '
      'name (like ${s.companionName}) and a username ending in "bot".',
      style: TextStyle(color: context.palette.text),
    ),
    Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => launchUrl(
          Uri.parse('https://t.me/BotFather'),
          mode: LaunchMode.externalApplication,
        ),
        icon: const Icon(Icons.open_in_new_rounded, size: 18),
        label: const Text('Open @BotFather'),
      ),
    ),
    const SizedBox(height: 4),
    Text(
      '2. Paste the token BotFather gives you:',
      style: TextStyle(color: context.palette.text),
    ),
    const SizedBox(height: 6),
    TextField(
      controller: _token,
      obscureText: true,
      enabled: !_busy,
      onSubmitted: (_) => _connect(),
      decoration: const InputDecoration(
        labelText: 'Bot token',
        hintText: '123456789:AAH…',
        helperText: 'Kept in your keyring. Anyone with it can be the bot.',
      ),
    ),
    const SizedBox(height: 12),
    Align(
      alignment: Alignment.centerLeft,
      child: FilledButton.icon(
        onPressed: _busy ? null : _connect,
        icon: _busy
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CalmSpinner(strokeWidth: 2),
              )
            : const Icon(Icons.link_rounded, size: 18),
        label: const Text('Connect'),
      ),
    ),
  ];

  Widget _botTile(AppSettings s, String line, {Widget? action}) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.tile,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            Icons.send_rounded,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Bot: @${s.telegram.bot}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  line,
                  style: TextStyle(fontSize: 12, color: palette.textMuted),
                ),
              ],
            ),
          ),
          ?action,
          TextButton.icon(
            onPressed: () => AppScope.of(context).telegram.disconnect(),
            icon: const Icon(Icons.link_off_rounded, size: 18),
            label: const Text('Disconnect'),
          ),
        ],
      ),
    );
  }

  List<Widget> _linkStep(AppSettings s) {
    final bridge = AppScope.of(context).telegram;
    final code = bridge.code.value;
    final link = bridge.startLink;
    final palette = context.palette;
    return [
      _botTile(s, 'Not linked to your Telegram yet'),
      const SizedBox(height: 12),
      if (code == null || link == null) ...[
        SettingsNote('The code ran out.'),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => setState(bridge.newCode),
            child: const Text('Make a new code'),
          ),
        ),
      ] else
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 150,
              height: 150,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: CustomPaint(painter: QrPainter(link)),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Link your Telegram',
                    style: TextStyle(
                      color: palette.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Scan this with your phone\'s camera and press Start in '
                    'Telegram. Or send @${s.telegram.bot} this code:',
                    style: TextStyle(color: palette.text),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    code,
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 4,
                    ),
                  ),
                  SettingsNote(
                    'Works for 10 minutes. The bot answers only the account '
                    'that sends it, and nobody else.',
                  ),
                ],
              ),
            ),
          ],
        ),
    ];
  }

  List<Widget> _linked(AppSettings s) {
    final t = s.telegram;
    final name = s.companionName;
    Widget toggle(String title, bool value, TelegramPrefs Function(bool) set) =>
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: value,
          onChanged: (v) => _save(set(v)),
          title: Text(title),
        );
    return [
      _botTile(
        s,
        'Linked to ${t.ownerName.isEmpty ? 'your Telegram' : t.ownerName}',
        action: TextButton(
          onPressed: () => AppScope.of(context).telegram.unlink(),
          child: const Text('Unlink'),
        ),
      ),
      const SizedBox(height: 8),
      SettingsNote(
        'When you write to the bot, $name answers there, without computer '
        'tools, like on the phone page. Anything that needs your yes comes '
        'with buttons. While your last message came from Telegram, '
        'everything $name says goes there too.',
      ),
      const SizedBox(height: 8),
      Text(
        'Also send to Telegram',
        style: TextStyle(color: context.palette.text),
      ),
      toggle('Pokes', t.pokes, (v) => t.copyWith(pokes: v)),
      toggle('Reminders', t.reminders, (v) => t.copyWith(reminders: v)),
      toggle('Results of planned tasks', t.tasks, (v) => t.copyWith(tasks: v)),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: t.onlyAway,
        onChanged: (v) => _save(t.copyWith(onlyAway: v)),
        title: const Text('Only while I\'m away from the computer'),
        subtitle: SettingsNote(
          t.onlyAway
              ? 'Not while the VoxCordis window is in front.'
              : 'Always, also while you\'re at the computer.',
        ),
      ),
      SettingsNote(
        'How often $name pokes, and the quiet hours, are under General → In '
        'the background. Whether Telegram shows the text on your lock screen '
        'is up to Telegram\'s own notification settings.',
      ),
      const SizedBox(height: 8),
      Row(
        children: [
          TextButton.icon(
            onPressed: _test,
            icon: const Icon(Icons.send_rounded, size: 18),
            label: const Text('Send a test message'),
          ),
          if (_tested case final r?) Expanded(child: SettingsNote(r)),
        ],
      ),
    ];
  }
}
