import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../app_scope.dart';
import '../../data/desk/pictures.dart';
import '../../data/desk/shared_files.dart';
import '../../data/message_repository.dart';
import '../../data/settings.dart';
import '../../services/logs/app_log.dart';
import '../../services/schedule/poke.dart';
import '../../services/telegram/telegram_api.dart';
import '../chat/chat_controller.dart';
import '../chat/chat_text.dart';
import '../chat/prompt_history.dart';

/// Texts the human through a Telegram bot they made, once turned on in
/// Settings → Connections: pokes, reminders and task results reach their
/// phone wherever they are, and what they write to the bot goes into the
/// chat like a message from the phone page (no computer tools, questions
/// asked there with buttons).
///
/// Only the human's own Telegram account is answered: it is linked once
/// with a short code shown in Settings. Everybody else gets silence.
/// Telegram's servers see these messages (bots can't use secret chats);
/// Settings says so.
class TelegramBridge {
  TelegramBridge(this.services, {this.makeApi = _realApi});

  final AppServices services;

  /// Makes the client for a token; replaced in tests.
  final TelegramApi Function(String token) makeApi;

  static TelegramApi _realApi(String token) => TelegramApi(token);

  /// Where the bot's token is kept.
  static const secretName = 'telegram-bot';

  /// How long a pairing code works.
  static const codeLife = Duration(minutes: 10);

  /// Signs a pairing code is made of: no 0/O or 1/I to mix up.
  static const codeSigns = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  /// What's wrong, for Settings to show; null while all is well.
  final problem = ValueNotifier<String?>(null);

  /// The pairing code while one is live.
  final code = ValueNotifier<String?>(null);
  DateTime? _codeUntil;
  int _wrongCodes = 0;

  TelegramApi? _api;
  int _generation = 0;
  int _offset = 0;
  String? _named;
  bool _started = false;

  TelegramPrefs get _prefs => services.settings.value.telegram;
  bool get linked => _prefs.linked && _api != null;

  void start() {
    if (_started) return;
    _started = true;
    services.settings.addListener(_apply);
    _apply();
  }

  Future<void> _apply() async {
    final s = services.settings.value;
    final want = s.telegram.on && s.isSetUp;
    if (!want) {
      _stop();
      return;
    }
    if (_api == null) {
      final token = await services.settings.secrets?.read(secretName);
      // Turned off, or started by another call, while the keyring read.
      if (!services.settings.value.telegram.on || _api != null) return;
      if (token == null || token.isEmpty) {
        problem.value =
            'The bot\'s token is missing from the keyring. Disconnect and '
            'connect the bot again.';
        return;
      }
      _run(makeApi(token));
    }
    _bindChat();
    if (_named != s.companionName) {
      _named = s.companionName;
      // The bot goes by the companion's name. Telegram limits renames, so
      // a refusal is fine: it keeps the old one.
      _api?.rename(s.companionName).catchError((_) {}).ignore();
    }
  }

  /// Stops listening for good (tests, quitting).
  void stop() {
    services.settings.removeListener(_apply);
    _started = false;
    _stop();
  }

  void _stop() {
    _generation++;
    _api?.close();
    _api = null;
    _named = null;
    _chat?.removeListener(_chatChanged);
    _chat = null;
    _typing?.cancel();
    for (final a in _asks.values) {
      if (!a.isCompleted) a.complete(false);
    }
    _asks.clear();
  }

  // ---------------------------------------------------------------- setup

  /// Checks [token] with Telegram and starts listening. Returns what went
  /// wrong, or null.
  Future<String?> connect(String token) async {
    token = token.trim();
    if (!TelegramApi.looksLikeToken(token)) {
      return 'That doesn\'t look like a bot token. It looks like '
          '123456789:AAH… and comes from @BotFather.';
    }
    final api = makeApi(token);
    final String bot;
    try {
      final me = await api.me();
      bot = '${me['username'] ?? ''}';
    } on TelegramError catch (e) {
      api.close();
      return e.badToken
          ? 'Telegram doesn\'t know that token. Copy it again from '
                '@BotFather.'
          : e.message;
    }
    api.close();
    final secrets = services.settings.secrets;
    if (secrets == null) return 'There is nowhere safe to keep the token.';
    await secrets.write(secretName, token);
    _stop();
    _offset = 0;
    await services.settings.update(
      services.settings.value.copyWith(
        telegram: services.settings.value.telegram.copyWith(
          on: true,
          bot: bot,
          owner: 0,
          ownerName: '',
        ),
      ),
    );
    newCode();
    services.log.add(LogKind.connections, 'Telegram: connected to @$bot');
    return null;
  }

  /// Forgets the bot: token, link and all.
  Future<void> disconnect() async {
    _stop();
    code.value = null;
    problem.value = null;
    await services.settings.secrets?.delete(secretName);
    final t = services.settings.value.telegram;
    await services.settings.update(
      services.settings.value.copyWith(
        telegram: TelegramPrefs(
          pokes: t.pokes,
          reminders: t.reminders,
          tasks: t.tasks,
          onlyAway: t.onlyAway,
        ),
      ),
    );
    services.log.add(LogKind.connections, 'Telegram: disconnected');
  }

  /// Stops answering the linked account, and makes a new code to link one.
  Future<void> unlink() async {
    await services.settings.update(
      services.settings.value.copyWith(
        telegram: _prefs.copyWith(owner: 0, ownerName: ''),
      ),
    );
    newCode();
    services.log.add(LogKind.connections, 'Telegram: unlinked');
  }

  /// A fresh pairing code, live for [codeLife].
  String newCode([Random? random]) {
    final r = random ?? Random.secure();
    final c = String.fromCharCodes([
      for (var i = 0; i < 6; i++) codeSigns.codeUnitAt(r.nextInt(32)),
    ]);
    code.value = c;
    _codeUntil = DateTime.now().add(codeLife);
    _wrongCodes = 0;
    return c;
  }

  bool get _codeLive {
    final until = _codeUntil;
    if (code.value == null || until == null) return false;
    if (DateTime.now().isAfter(until)) {
      code.value = null;
      return false;
    }
    return true;
  }

  /// The link that opens the bot in Telegram and sends it the code.
  String? get startLink {
    final bot = _prefs.bot;
    final c = code.value;
    if (bot.isEmpty) return null;
    return c == null ? 'https://t.me/$bot' : 'https://t.me/$bot?start=$c';
  }

  /// Sends a line to see how it arrives.
  Future<String?> test() async {
    final api = _api;
    if (api == null || !_prefs.linked) return 'The bot isn\'t linked yet.';
    try {
      await api.send(
        _prefs.owner,
        'This is how ${services.settings.value.companionName}\'s messages '
        'will reach you here.',
      );
      return null;
    } on TelegramError catch (e) {
      return e.message;
    }
  }

  // ------------------------------------------------------------- incoming

  Future<void> _run(TelegramApi api) async {
    final generation = ++_generation;
    _api = api;
    var wait = const Duration(seconds: 2);
    while (generation == _generation) {
      try {
        final updates = await api.updates(_offset);
        if (generation != _generation) break;
        problem.value = null;
        wait = const Duration(seconds: 2);
        for (final u in updates) {
          _offset = u.id + 1;
          try {
            await _handle(api, u);
          } on Object catch (e) {
            services.log.add(
              LogKind.connections,
              'Telegram: couldn\'t handle a message',
              details: '$e',
              error: true,
            );
          }
        }
      } on TelegramError catch (e) {
        if (generation != _generation) break;
        if (e.badToken) {
          problem.value =
              'Telegram doesn\'t know this bot any more. Disconnect and '
              'connect it again with a new token.';
          services.log.add(
            LogKind.connections,
            'Telegram: the bot\'s token stopped working',
            error: true,
          );
          break;
        }
        problem.value = e.conflict
            ? 'Another program is reading this bot\'s messages too. Only '
                  'one may: stop the other one, or make a new bot.'
            : e.message;
        await Future<void>.delayed(e.retryAfter ?? wait);
        wait = Duration(seconds: min(wait.inSeconds * 2, 300));
      } on Object catch (e) {
        if (generation != _generation) break;
        debugPrint('Telegram: $e');
        await Future<void>.delayed(wait);
        wait = Duration(seconds: min(wait.inSeconds * 2, 300));
      }
    }
  }

  Future<void> _handle(TelegramApi api, TelegramUpdate u) async {
    if (u.button case final b?) return _pressed(api, b);
    final m = u.message;
    if (m == null) return;
    final chat = m['chat'];
    if (chat is! Map || chat['type'] != 'private') return;
    final chatId = chat['id'] as int;
    final text = '${m['text'] ?? m['caption'] ?? ''}'.trim();
    final owner = _prefs.owner;
    if (owner == 0) {
      if (!_codeLive) return;
      if (_matchesCode(text)) return _link(api, chatId, m['from']);
      if (++_wrongCodes >= 20) code.value = null;
      await api.send(
        chatId,
        'Send me the code shown in VoxCordis, under Settings → '
        'Connections → Telegram.',
      );
      return;
    }
    // Nobody but the linked account gets anything, not even a no.
    if (chatId != owner) return;
    final name = services.settings.value.companionName;
    if (text == '/start' || text.startsWith('/start ')) {
      await api.send(chatId, 'You\'re linked. Write to $name any time.');
      return;
    }
    final picture = _pictureIn(m);
    if (text.isEmpty && picture == null) {
      await api.send(chatId, '$name can read text and pictures here.');
      return;
    }
    _inbox.add((text: text, picture: picture));
    _drain().ignore();
  }

  bool _matchesCode(String text) {
    final c = code.value;
    if (c == null) return false;
    final words = text.toUpperCase().split(RegExp(r'\s+'));
    return words.contains(c);
  }

  Future<void> _link(TelegramApi api, int chatId, Object? from) async {
    final f = from is Map ? from : const {};
    final who = [
      f['first_name'],
      f['last_name'],
    ].whereType<String>().join(' ').trim();
    final username = f['username'] as String?;
    code.value = null;
    await services.settings.update(
      services.settings.value.copyWith(
        telegram: _prefs.copyWith(
          owner: chatId,
          ownerName: username != null ? '@$username' : who,
        ),
      ),
    );
    final name = services.settings.value.companionName;
    services.log.add(LogKind.connections, 'Telegram: linked your account');
    await api.send(
      chatId,
      'Linked. $name will write to you here, and you can write back any '
      'time while VoxCordis is running on your computer.',
    );
  }

  /// The biggest size of a photo, or a picture sent as a file.
  static String? _pictureIn(Map<String, Object?> m) {
    final photos = m['photo'];
    if (photos is List && photos.isNotEmpty && photos.last is Map) {
      return (photos.last as Map)['file_id'] as String?;
    }
    final doc = m['document'];
    if (doc is Map && '${doc['mime_type']}'.startsWith('image/')) {
      return doc['file_id'] as String?;
    }
    return null;
  }

  final _inbox = <({String text, String? picture})>[];
  bool _draining = false;
  Timer? _typing;

  /// Hands what the human wrote to the chat, one at a time, waiting for a
  /// reply that's being written to end first.
  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (_inbox.isNotEmpty) {
        final api = _api;
        if (api == null) {
          _inbox.clear();
          break;
        }
        final job = _inbox.removeAt(0);
        final owner = _prefs.owner;
        final until = DateTime.now().add(const Duration(minutes: 10));
        while (services.chat.busy && DateTime.now().isBefore(until)) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        final chat = services.chat;
        final name = services.settings.value.companionName;
        if (chat.busy) {
          await api.send(owner, '$name is still busy. Try again soon.');
          continue;
        }
        File? file;
        if (job.picture case final id?) {
          try {
            file = await _save(api, id);
          } on Object catch (e) {
            await api.send(owner, 'Couldn\'t fetch that picture ($e).');
            if (job.text.isEmpty) continue;
          }
        }
        _typing?.cancel();
        _typing = Timer.periodic(const Duration(seconds: 4), (_) {
          if (chat.forTelegram) api.typing(owner).catchError((_) {}).ignore();
        });
        api.typing(owner).catchError((_) {}).ignore();
        try {
          await chat.send(job.text, images: [?file?.path], via: 'telegram');
        } finally {
          _typing?.cancel();
          _typing = null;
          if (file != null) await file.delete().then((_) {}, onError: (_) {});
        }
        if (chat.error case final e?) {
          await api.send(owner, '$name couldn\'t reply: $e');
        }
      }
    } finally {
      _draining = false;
    }
  }

  /// Saves a picture the human sent where the chat can copy it from.
  Future<File> _save(TelegramApi api, String fileId) async {
    final bytes = await api.download(fileId);
    if (bytes.length > SharedFiles.maxPictureBytes) {
      throw const TelegramError('it is too big');
    }
    final ext = Pictures.imageExtensionOf(bytes);
    if (ext == null) throw const TelegramError('it isn\'t a picture');
    final dir = Directory(
      p.join(services.runtime.supportDir.path, 'telegram-uploads'),
    );
    await dir.create(recursive: true);
    final f = File(
      p.join(
        dir.path,
        'telegram-${DateTime.now().millisecondsSinceEpoch}.$ext',
      ),
    );
    await f.writeAsBytes(bytes, flush: true);
    return f;
  }

  // ------------------------------------------------------------ questions

  final _asks = <String, Completer<bool>>{};
  int _askCount = 0;

  /// Asks the human in Telegram, with two buttons, while the companion is
  /// answering a message written there. False when nobody answers in five
  /// minutes.
  Future<bool> ask({
    required String title,
    required String body,
    String yes = 'Allow',
  }) async {
    final api = _api;
    if (api == null || !_prefs.linked) return false;
    final owner = _prefs.owner;
    final id = 'a${++_askCount}';
    final done = _asks[id] = Completer<bool>();
    final text = '$title\n\n$body';
    int message;
    try {
      message = await api.send(
        owner,
        text,
        buttons: [(yes, 'y:$id'), ('Don\'t allow', 'n:$id')],
      );
    } on TelegramError {
      _asks.remove(id);
      return false;
    }
    final answer = await done.future.timeout(
      const Duration(minutes: 5),
      onTimeout: () => false,
    );
    _asks.remove(id);
    api
        .edit(owner, message, '$text\n\n${answer ? '✓ $yes' : '✗ Not allowed'}')
        .catchError((_) {})
        .ignore();
    return answer;
  }

  Future<void> _pressed(TelegramApi api, Map<String, Object?> b) async {
    final from = b['from'];
    final id = '${b['id']}';
    api.answerButton(id).catchError((_) {}).ignore();
    if (from is! Map || from['id'] != _prefs.owner) return;
    final data = '${b['data'] ?? ''}';
    if (data.length < 3 || data[1] != ':') return;
    final ask = _asks[data.substring(2)];
    if (ask != null && !ask.isCompleted) ask.complete(data[0] == 'y');
  }

  // ------------------------------------------------------------- outgoing

  ChatController? _chat;
  Timer? _settle;
  bool _forwarding = false;
  bool _again = false;

  /// Replies older than this have been dealt with.
  DateTime _mark = DateTime.now();

  void _bindChat() {
    final chat = services.chat;
    if (identical(chat, _chat)) return;
    _chat?.removeListener(_chatChanged);
    _chat = chat..addListener(_chatChanged);
  }

  void _chatChanged() {
    if (!linked) return;
    _settle ??= Timer(const Duration(milliseconds: 1200), () {
      _settle = null;
      _forward().ignore();
    });
  }

  /// Sends the companion's new messages that belong on Telegram.
  Future<void> _forward() async {
    if (_forwarding) {
      _again = true;
      return;
    }
    // A reply being written goes once it's done.
    if (services.chat.busy) return;
    _forwarding = true;
    try {
      do {
        _again = false;
        final recent = await services.messages.recent(limit: 40);
        final fresh = [
          for (final m in recent)
            if (m.role == 'assistant' && m.ts.isAfter(_mark)) m,
        ];
        if (fresh.isEmpty) continue;
        _mark = fresh.map((m) => m.ts).reduce((a, b) => a.isAfter(b) ? a : b);
        final away = !(await services.background?.windowFocused() ?? false);
        for (final m in fresh) {
          if (shouldSend(m, recent, _prefs, away: away)) await _deliver(m);
        }
      } while (_again);
    } on Object catch (e) {
      services.log.add(
        LogKind.connections,
        'Telegram: couldn\'t send a message',
        details: '$e',
        error: true,
      );
      if (e is TelegramError) problem.value = e.message;
    } finally {
      _forwarding = false;
    }
  }

  /// Whether the companion's message [m] goes to Telegram: everything
  /// while the human's last message came from there, otherwise pokes,
  /// reminders and task results as [prefs] say.
  @visibleForTesting
  static bool shouldSend(
    ChatMessage m,
    List<ChatMessage> recent,
    TelegramPrefs prefs, {
    required bool away,
  }) {
    if (!prefs.linked) return false;
    ChatMessage? asked;
    for (final x in recent) {
      if (x.ts.isAfter(m.ts)) break;
      if (x.role == 'user') asked = x;
    }
    if (asked?.via == 'telegram') return true;
    final wanted = switch (m.via) {
      Poke.via => prefs.pokes,
      'reminder' => prefs.reminders,
      'automation' => prefs.tasks,
      _ => false,
    };
    return wanted && (away || !prefs.onlyAway);
  }

  Future<void> _deliver(ChatMessage m) async {
    final api = _api;
    if (api == null) return;
    final owner = _prefs.owner;
    final content = cutEndMark(m.content).text;
    final pictures = Pictures.inText(content);
    final text = tidyBlankLines(SharedFiles.withoutMarkers(content)).trim();
    if (text.isNotEmpty) await api.send(owner, text);
    final folder = services.settings.value.companionFolder;
    if (folder == null) return;
    for (final rel in pictures) {
      final f = Pictures.fileIn(folder, rel.split('. ').first);
      if (f != null) await api.photo(owner, f);
    }
  }
}
