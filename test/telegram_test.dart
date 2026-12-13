import 'dart:convert';
import 'dart:io';

import 'package:companion/app_scope.dart';
import 'package:companion/data/database.dart';
import 'package:companion/data/database_key.dart';
import 'package:companion/data/message_repository.dart';
import 'package:companion/data/settings.dart';
import 'package:companion/features/telegram/telegram_bridge.dart';
import 'package:companion/services/runtime/runtime_controller.dart';
import 'package:companion/services/schedule/poke.dart';
import 'package:companion/services/secret_store.dart';
import 'package:companion/services/telegram/telegram_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _token = '123456789:AAHabcdefghijklmnopqrstuvwxyz0123456';

/// A pretend Telegram: hands out queued updates and keeps what was sent.
class _FakeTelegram {
  late HttpServer server;
  final updates = <Map<String, Object?>>[];
  final sent = <(String, Map<String, Object?>)>[];
  var _next = 1;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final method = req.uri.pathSegments.last;
      final token = req.uri.pathSegments.first.substring(3);
      Object? result;
      if (token != _token) {
        req.response.statusCode = 401;
        req.response.write(
          jsonEncode({
            'ok': false,
            'error_code': 401,
            'description': 'Unauthorized',
          }),
        );
        await req.response.close();
        return;
      }
      final String body;
      try {
        body = await utf8.decodeStream(req);
      } on HttpException {
        return; // the bridge stopped mid-call
      }
      final params = req.headers.contentType?.mimeType == 'application/json'
          ? (jsonDecode(body) as Map).cast<String, Object?>()
          : <String, Object?>{'multipart': body.length};
      switch (method) {
        case 'getMe':
          result = {'id': 1, 'first_name': 'Aria', 'username': 'aria_bot'};
        case 'getUpdates':
          final offset = params['offset'] as int? ?? 0;
          for (var i = 0; i < 20 && updates.isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          result = [
            for (final u in updates)
              if ((u['update_id'] as int) >= offset) u,
          ];
          updates.clear();
        case 'sendMessage':
          sent.add((method, params));
          result = {'message_id': sent.length};
        default:
          sent.add((method, params));
          result = true;
      }
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'ok': true, 'result': result}));
      await req.response.close();
    });
  }

  void message(int chat, String text, {String first = 'Sam'}) => updates.add({
    'update_id': _next++,
    'message': {
      'message_id': _next,
      'chat': {'id': chat, 'type': 'private'},
      'from': {'id': chat, 'first_name': first},
      'text': text,
    },
  });

  void press(int from, String data) => updates.add({
    'update_id': _next++,
    'callback_query': {
      'id': 'q$_next',
      'from': {'id': from},
      'data': data,
    },
  });

  List<String> textsTo(int chat) => [
    for (final (m, p) in sent)
      if (m == 'sendMessage' && p['chat_id'] == chat) '${p['text']}',
  ];
}

/// An OpenAI-compatible brain that always says [reply].
Future<HttpServer> _brain(String reply) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    await utf8.decodeStream(req);
    req.response.headers.contentType = ContentType('text', 'event-stream');
    req.response.write(
      'data: ${jsonEncode({
        'choices': [
          {
            'delta': {'content': reply},
          },
        ],
      })}\n\n',
    );
    req.response.write('data: [DONE]\n\n');
    await req.response.close();
  });
  return server;
}

Future<void> _until(bool Function() ok, [String what = '']) async {
  for (var i = 0; i < 300; i++) {
    if (ok()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail('Timed out waiting for $what');
}

ChatMessage _m(String role, int minute, {String via = 'app'}) => ChatMessage(
  id: '$role$minute',
  ts: DateTime(2026, 12, 8, 12, minute),
  role: role,
  content: 'x',
  via: via,
);

void main() {
  setUpAll(sqfliteFfiInit);

  test('long text is split at paragraphs; tokens are recognised', () {
    final text = '${'a' * 3000}\n\n${'b' * 3000}';
    final parts = TelegramApi.split(text);
    expect(parts, ['a' * 3000, 'b' * 3000]);
    expect(TelegramApi.split('x' * 5000).map((p) => p.length), [4096, 904]);
    expect(TelegramApi.looksLikeToken(_token), isTrue);
    expect(TelegramApi.looksLikeToken('hello'), isFalse);
  });

  test('what goes to Telegram', () {
    const prefs = TelegramPrefs(on: true, owner: 42);
    final poke = _m('assistant', 30, via: Poke.via);
    final inApp = [_m('user', 0), _m('assistant', 1), poke];
    expect(TelegramBridge.shouldSend(poke, inApp, prefs, away: true), isTrue);
    // At the computer, with "only while away".
    expect(TelegramBridge.shouldSend(poke, inApp, prefs, away: false), isFalse);
    expect(
      TelegramBridge.shouldSend(
        poke,
        inApp,
        prefs.copyWith(onlyAway: false),
        away: false,
      ),
      isTrue,
    );
    expect(
      TelegramBridge.shouldSend(
        poke,
        inApp,
        prefs.copyWith(pokes: false),
        away: true,
      ),
      isFalse,
    );
    // A reply in the window stays there.
    expect(
      TelegramBridge.shouldSend(inApp[1], inApp, prefs, away: true),
      isFalse,
    );
    // Talking on Telegram: everything goes, even at the computer.
    final onTg = [_m('user', 0, via: 'telegram'), _m('assistant', 1), poke];
    expect(
      TelegramBridge.shouldSend(onTg[1], onTg, prefs, away: false),
      isTrue,
    );
    expect(
      TelegramBridge.shouldSend(
        poke,
        onTg,
        prefs.copyWith(pokes: false),
        away: false,
      ),
      isTrue,
    );
    // Not linked: nothing.
    expect(
      TelegramBridge.shouldSend(
        onTg[1],
        onTg,
        const TelegramPrefs(on: true),
        away: true,
      ),
      isFalse,
    );
  });

  test('connect, link with the code, chat, and ignore strangers', () async {
    final tg = _FakeTelegram();
    await tg.start();
    final brain = await _brain('Doing great, thanks!');
    final tmp = await Directory.systemTemp.createTemp('telegram');
    final db = await openAppDatabase(inMemoryDatabasePath);
    final settings = AppSettings(
      companionName: 'Aria',
      companionFolder: '${tmp.path}/Aria',
      llmEndpoint: 'http://127.0.0.1:${brain.port}/v1',
      llmMode: LlmMode.external,
      llmModel: 'mock',
    );
    final services = AppServices(
      settings: SettingsStore(
        File('${tmp.path}/settings.json'),
        settings,
        secrets: SecretStore(Directory('${tmp.path}/secrets'), system: false),
      ),
      db: db,
      dbKey: DatabaseKey(Directory.systemTemp),
      runtime: RuntimeController(tmp),
    );
    final bridge = TelegramBridge(
      services,
      makeApi: (t) =>
          TelegramApi(t, base: 'http://127.0.0.1:${tg.server.port}'),
    );
    addTearDown(() async {
      bridge.stop();
      await tg.server.close(force: true);
      await brain.close(force: true);
      await db.close();
      await tmp.delete(recursive: true);
    });
    bridge.start();

    expect(await bridge.connect('nonsense'), contains('bot token'));
    expect(await bridge.connect(_token), isNull);
    final t = services.settings.value.telegram;
    expect((t.on, t.bot, t.linked), (true, 'aria_bot', false));
    final code = bridge.code.value!;
    expect(bridge.startLink, 'https://t.me/aria_bot?start=$code');
    await _until(() => tg.sent.any((s) => s.$1 == 'setMyName'), 'rename');

    // Someone else, while a code is live, is told to send the code.
    tg.message(99, 'hi');
    await _until(() => tg.textsTo(99).isNotEmpty, 'code hint');
    expect(tg.textsTo(99).single, contains('code'));

    tg.message(42, '/start $code', first: 'Sam');
    await _until(() => services.settings.value.telegram.linked, 'link');
    expect(services.settings.value.telegram.owner, 42);
    expect(services.settings.value.telegram.ownerName, 'Sam');
    expect(bridge.code.value, isNull);
    await _until(() => tg.textsTo(42).isNotEmpty, 'linked note');

    // After the link, strangers get nothing at all.
    tg.message(99, 'let me in');
    tg.message(42, 'How are you?');
    await _until(
      () => tg.textsTo(42).contains('Doing great, thanks!'),
      'reply',
    );
    expect(tg.textsTo(99), hasLength(1));
    final saved = await services.messages.recent();
    expect(saved.map((m) => (m.role, m.via, m.content)), [
      ('user', 'telegram', 'How are you?'),
      ('assistant', 'app', 'Doing great, thanks!'),
    ]);
    expect(tg.sent.any((s) => s.$1 == 'sendChatAction'), isTrue);

    // A question with buttons, answered by the owner only.
    final asked = bridge.ask(title: 'Aria wants to', body: 'post a thing');
    await _until(
      () => tg.textsTo(42).any((m) => m.contains('post a thing')),
      'question',
    );
    final q = tg.sent.lastWhere((s) => s.$1 == 'sendMessage').$2;
    final buttons = (q['reply_markup'] as Map)['inline_keyboard'] as List;
    expect((buttons.single as List).length, 2);
    tg.press(99, 'y:a1');
    tg.press(42, 'y:a1');
    expect(await asked.timeout(const Duration(seconds: 5)), isTrue);

    await bridge.disconnect();
    expect(services.settings.value.telegram.on, isFalse);
    expect(
      await services.settings.secrets!.read(TelegramBridge.secretName),
      isNull,
    );
  });
}
