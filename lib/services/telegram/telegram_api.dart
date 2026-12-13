import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// What Telegram said went wrong. [retryAfter] is set when it asks to slow
/// down.
class TelegramError implements Exception {
  const TelegramError(this.message, {this.code = 0, this.retryAfter});

  final String message;
  final int code;
  final Duration? retryAfter;

  /// The token is wrong or the bot was deleted.
  bool get badToken => code == 401 || code == 404;

  /// Another program is reading this bot's messages too.
  bool get conflict => code == 409;

  @override
  String toString() => message;
}

/// One incoming update of the bot: a message, or a press on a button under
/// one of its messages.
class TelegramUpdate {
  const TelegramUpdate(this.id, this.raw);

  final int id;
  final Map<String, Object?> raw;

  Map<String, Object?>? get message => raw['message'] as Map<String, Object?>?;
  Map<String, Object?>? get button =>
      raw['callback_query'] as Map<String, Object?>?;
}

/// The few calls of the Telegram Bot API that VoxCordis needs, over plain
/// HTTPS: long polling for incoming messages (no webhook, so nothing has to
/// reach this computer from outside), sending text and pictures, and
/// fetching pictures the human sends.
///
/// The token is part of every address, so nothing here logs one.
class TelegramApi {
  TelegramApi(
    this.token, {
    http.Client? client,
    this.base = 'https://api.telegram.org',
  }) : _client = client ?? http.Client();

  final String token;
  final String base;
  final http.Client _client;

  /// Longest wait for a message in one [updates] call.
  static const pollSeconds = 50;

  /// Telegram's longest text message.
  static const maxText = 4096;

  /// Photos bigger than this go as files.
  static const maxPhotoBytes = 10 * 1024 * 1024;

  /// Telegram lets bots fetch files up to this size.
  static const maxDownloadBytes = 20 * 1024 * 1024;

  /// Whether [token] looks like one BotFather gives out
  /// (`123456789:AA...`).
  static bool looksLikeToken(String token) =>
      RegExp(r'^\d{5,}:[A-Za-z0-9_-]{30,}$').hasMatch(token.trim());

  Uri _method(String name) => Uri.parse('$base/bot$token/$name');

  Future<Object?> call(
    String method, [
    Map<String, Object?> params = const {},
    Duration timeout = const Duration(seconds: 30),
  ]) async {
    final http.Response r;
    try {
      r = await _client
          .post(
            _method(method),
            headers: {'content-type': 'application/json'},
            body: jsonEncode(params),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const TelegramError('Telegram didn\'t answer in time.');
    } on Exception catch (e) {
      throw TelegramError('Couldn\'t reach Telegram (${_noToken('$e')}).');
    }
    return _result(r.statusCode, r.body);
  }

  Object? _result(int status, String body) {
    Map<String, Object?> json;
    try {
      json = (jsonDecode(body) as Map).cast<String, Object?>();
    } on Object {
      throw TelegramError('Telegram sent something unexpected ($status).');
    }
    if (json['ok'] == true) return json['result'];
    final params = json['parameters'];
    final retry = params is Map ? params['retry_after'] : null;
    throw TelegramError(
      '${json['description'] ?? 'Telegram refused ($status).'}',
      code: json['error_code'] as int? ?? status,
      retryAfter: retry is int ? Duration(seconds: retry) : null,
    );
  }

  String _noToken(String s) => s.replaceAll(token, '<token>');

  /// The bot itself: its id, first_name and username.
  Future<Map<String, Object?>> me() async =>
      ((await call('getMe')) as Map).cast<String, Object?>();

  /// Waits up to [pollSeconds] for updates after [offset].
  Future<List<TelegramUpdate>> updates(int offset) async {
    final list = await call('getUpdates', {
      'offset': offset,
      'timeout': pollSeconds,
      'allowed_updates': ['message', 'callback_query'],
    }, const Duration(seconds: pollSeconds + 15));
    return [
      for (final u in (list as List? ?? const []).whereType<Map>())
        TelegramUpdate(u['update_id'] as int, u.cast<String, Object?>()),
    ];
  }

  /// Sends [text] in as many messages as it needs. [buttons] go under the
  /// last one, each `(label, data)`. Returns the last message's id.
  Future<int> send(
    int chat,
    String text, {
    List<(String, String)> buttons = const [],
  }) async {
    var id = 0;
    final parts = split(text);
    for (var i = 0; i < parts.length; i++) {
      final last = i == parts.length - 1;
      final m = await call('sendMessage', {
        'chat_id': chat,
        'text': parts[i],
        if (last && buttons.isNotEmpty)
          'reply_markup': {
            'inline_keyboard': [
              [
                for (final (label, data) in buttons)
                  {'text': label, 'callback_data': data},
              ],
            ],
          },
      });
      id = (m as Map)['message_id'] as int? ?? 0;
    }
    return id;
  }

  /// Swaps the text of a message the bot sent, dropping its buttons.
  Future<void> edit(int chat, int message, String text) => call(
    'editMessageText',
    {'chat_id': chat, 'message_id': message, 'text': _cut(text)},
  );

  /// Stops the little clock on a pressed button.
  Future<void> answerButton(String id) =>
      call('answerCallbackQuery', {'callback_query_id': id});

  /// Shows "typing…" for about five seconds.
  Future<void> typing(int chat) =>
      call('sendChatAction', {'chat_id': chat, 'action': 'typing'});

  /// Renames the bot as Telegram shows it.
  Future<void> rename(String name) => call('setMyName', {'name': name});

  /// Sends a picture from disk, with [caption] under it.
  Future<void> photo(int chat, File file, {String caption = ''}) async {
    final big = await file.length() > maxPhotoBytes;
    final req = http.MultipartRequest(
      'POST',
      _method(big ? 'sendDocument' : 'sendPhoto'),
    )..fields['chat_id'] = '$chat';
    if (caption.isNotEmpty) req.fields['caption'] = _cut(caption, 1024);
    req.files.add(
      await http.MultipartFile.fromPath(
        big ? 'document' : 'photo',
        file.path,
        filename: p.basename(file.path),
      ),
    );
    final http.StreamedResponse r;
    try {
      r = await _client.send(req).timeout(const Duration(minutes: 2));
    } on TimeoutException {
      throw const TelegramError('Sending the picture took too long.');
    } on Exception catch (e) {
      throw TelegramError('Couldn\'t reach Telegram (${_noToken('$e')}).');
    }
    _result(r.statusCode, await r.stream.bytesToString());
  }

  /// The bytes of a file the human sent, by its file_id.
  Future<Uint8List> download(String fileId) async {
    final f = (await call('getFile', {'file_id': fileId})) as Map;
    final size = f['file_size'] as int? ?? 0;
    if (size > maxDownloadBytes) {
      throw const TelegramError('That file is too big to fetch.');
    }
    final path = f['file_path'] as String?;
    if (path == null) throw const TelegramError('Telegram has no such file.');
    final http.Response r;
    try {
      r = await _client
          .get(Uri.parse('$base/file/bot$token/$path'))
          .timeout(const Duration(minutes: 2));
    } on TimeoutException {
      throw const TelegramError('Fetching the file took too long.');
    } on Exception catch (e) {
      throw TelegramError('Couldn\'t reach Telegram (${_noToken('$e')}).');
    }
    if (r.statusCode != 200) {
      throw TelegramError('Couldn\'t fetch the file (${r.statusCode}).');
    }
    return r.bodyBytes;
  }

  void close() => _client.close();

  static String _cut(String s, [int max = maxText]) =>
      s.length <= max ? s : '${s.substring(0, max - 1)}…';

  /// [text] in pieces Telegram takes, broken at paragraphs, then lines,
  /// then spaces where it can.
  static List<String> split(String text, [int max = maxText]) {
    final parts = <String>[];
    var rest = text.trim();
    while (rest.length > max) {
      var cut = -1;
      for (final sep in const ['\n\n', '\n', ' ']) {
        cut = rest.lastIndexOf(sep, max - 1);
        if (cut > max ~/ 2) break;
      }
      if (cut <= 0) cut = max;
      parts.add(rest.substring(0, cut).trimRight());
      rest = rest.substring(cut).trimLeft();
    }
    if (rest.isNotEmpty) parts.add(rest);
    return parts;
  }
}
