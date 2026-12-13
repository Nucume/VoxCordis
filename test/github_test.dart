import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:companion/services/github.dart';
import 'package:companion/services/runtime/runtime_installer.dart';

void main() {
  final gh = GitHub.instance;
  setUp(gh.reset);

  group('when to leave the API alone', () {
    final now = DateTime(2026, 12, 12, 14);

    test('until the reset GitHub gives once no calls are left', () {
      final reset = now.add(const Duration(minutes: 40));
      final at = GitHub.pauseAfter(
        http.Response(
          '',
          403,
          headers: {
            'x-ratelimit-remaining': '0',
            'x-ratelimit-reset': '${reset.millisecondsSinceEpoch ~/ 1000}',
          },
        ),
        now,
      );
      expect(at, reset.add(const Duration(seconds: 5)));
    });

    test('for retry-after seconds when GitHub says so', () {
      final at = GitHub.pauseAfter(
        http.Response('', 429, headers: {'retry-after': '120'}),
        now,
      );
      expect(at, now.add(const Duration(minutes: 2)));
    });

    test('a while after any other 403, never after an answer', () {
      expect(
        GitHub.pauseAfter(http.Response('', 403), now),
        now.add(const Duration(minutes: 15)),
      );
      expect(GitHub.pauseAfter(http.Response('', 200), now), isNull);
      expect(GitHub.pauseAfter(http.Response('', 404), now), isNull);
    });

    test('never longer than two hours, whatever the header says', () {
      final at = GitHub.pauseAfter(
        http.Response(
          '',
          403,
          headers: {
            'x-ratelimit-remaining': '0',
            'x-ratelimit-reset':
                '${now.add(const Duration(days: 3)).millisecondsSinceEpoch ~/ 1000}',
          },
        ),
        now,
      );
      expect(at, now.add(GitHub.maxPause));
    });
  });

  test('after the limit is used up the API is not asked again, and every '
      'request is logged', () async {
    var calls = 0;
    final client = MockClient((req) async {
      calls++;
      return http.Response(
        '{"message":"API rate limit exceeded"}',
        403,
        headers: {
          'x-ratelimit-remaining': '0',
          'x-ratelimit-limit': '60',
          'x-ratelimit-reset':
              '${DateTime.now().add(const Duration(minutes: 30)).millisecondsSinceEpoch ~/ 1000}',
        },
      );
    });
    final lines = <(String, bool)>[];
    gh.log = (m, {error = false}) => lines.add((m, error));
    final url = Uri.parse('https://api.github.com/repos/a/b/releases/latest');

    final first = await gh.api(client, url, why: 'the update check');
    expect(first!.statusCode, 403);
    expect(await gh.api(client, url, why: 'the update check'), isNull);
    expect(await gh.api(client, url, why: 'a CUDA build'), isNull);
    expect(calls, 1);
    expect(await gh.apiPausedUntil(), isNotNull);

    expect(lines, hasLength(3));
    expect(lines[0].$1, contains('HTTP 403, 0 of 60 calls left'));
    expect(lines[0].$1, contains('the update check'));
    expect(lines[0].$2, isTrue);
    expect(lines[2].$1, contains('Did not ask the API'));
    expect(lines[2].$1, contains('a CUDA build'));
  });

  test('the pause outlives a restart', () async {
    final dir = await Directory.systemTemp.createTemp('gh');
    addTearDown(() => dir.delete(recursive: true));
    final state = File('${dir.path}/github.json');
    gh.useStateFile(state);
    final client = MockClient(
      (_) async =>
          http.Response('', 403, headers: {'x-ratelimit-remaining': '0'}),
    );
    await gh.api(client, Uri.parse('https://api.github.com/x'), why: 'test');
    expect(state.existsSync(), isTrue);

    // A fresh start reads it back and asks nothing.
    gh.reset();
    gh.useStateFile(state);
    var asked = false;
    final after = await gh.api(
      MockClient((_) async {
        asked = true;
        return http.Response('[]', 200);
      }),
      Uri.parse('https://api.github.com/x'),
      why: 'test',
    );
    expect(after, isNull);
    expect(asked, isFalse);

    // Once it is over, the API is asked again.
    state.writeAsStringSync(
      jsonEncode({
        'apiPausedUntil': DateTime.now()
            .subtract(const Duration(minutes: 1))
            .toUtc()
            .toIso8601String(),
      }),
    );
    gh.reset();
    gh.useStateFile(state);
    expect(await gh.apiPausedUntil(), isNull);
  });

  test('reads the newest release from where /releases/latest points', () async {
    final client = MockClient((req) async {
      expect(req.method, 'HEAD');
      expect(req.url.toString(), 'https://github.com/a/b/releases/latest');
      return http.Response(
        '',
        302,
        headers: {'location': 'https://github.com/a/b/releases/tag/v0.4.6'},
      );
    });
    expect(await gh.latestTag(client, 'a/b'), 'v0.4.6');
    expect(
      await gh.latestTag(
        MockClient((_) async => http.Response('', 404)),
        'a/b',
      ),
      isNull,
    );
  });

  test('reads a release\'s files and checksums from its file list', () {
    final sha = 'ab' * 32;
    final html =
        '''
<a href="/a/b/releases/download/v0.4.5/VoxCordis-0.4.5-x86_64.AppImage" rel="nofollow" data-turbo="false" class="wb-break-all">
  <span class="text-bold">VoxCordis-0.4.5-x86_64.AppImage</span></a>
<clipboard-copy id="clipboard-button-sha256:$sha" aria-label="Copy to clipboard digest for VoxCordis-0.4.5-x86_64.AppImage" type="button" value="sha256:$sha" class="Button"></clipboard-copy>
<a href="/a/b/releases/download/v0.4.5/VoxCordis-0.4.5-x86_64.AppImage.sig" rel="nofollow">x</a>
<a href="/a/b/archive/refs/tags/v0.4.5.zip">Source code</a>
''';
    final assets = GitHub.assetsFromReleasePage(html, 'a/b', 'v0.4.5');
    expect(assets, hasLength(2));
    expect(assets[0]['name'], 'VoxCordis-0.4.5-x86_64.AppImage');
    expect(
      assets[0]['browser_download_url'],
      'https://github.com/a/b/releases/download/v0.4.5/VoxCordis-0.4.5-x86_64.AppImage',
    );
    expect(assets[0]['digest'], 'sha256:$sha');
    expect(assets[1]['name'], 'VoxCordis-0.4.5-x86_64.AppImage.sig');
    expect(assets[1]['digest'], isNull);
  });

  test('takes a release\'s notes from the releases feed as text', () {
    const feed = '''
<feed><entry><id>1</id>
<link rel="alternate" type="text/html" href="https://github.com/a/b/releases/tag/v0.4.6"/>
<content type="html">&lt;h2&gt;New&lt;/h2&gt;&lt;ul&gt;&lt;li&gt;Faster &amp;amp; calmer&lt;/li&gt;&lt;/ul&gt;</content>
</entry><entry>
<link rel="alternate" type="text/html" href="https://github.com/a/b/releases/tag/v0.4.5"/>
<content type="html">&lt;p&gt;Old&lt;/p&gt;</content></entry></feed>''';
    expect(
      GitHub.notesFromFeed(feed, 'a/b', 'v0.4.6'),
      'New\n\n• Faster & calmer',
    );
    expect(GitHub.notesFromFeed(feed, 'a/b', 'v0.4.5'), 'Old');
    expect(GitHub.notesFromFeed(feed, 'a/b', 'v9'), '');
  });

  test('llama.cpp\'s file list is asked for once, and read from the release '
      'page when the API limit is used up', () async {
    final support = await Directory.systemTemp.createTemp('rt');
    addTearDown(() => support.delete(recursive: true));
    const tag = RuntimeInstaller.pinnedTag;
    const name = 'llama-$tag-bin-ubuntu-vulkan-x64.tar.gz';
    final archive = utf8.encode('not really an archive');
    final sha = sha256.convert(archive).toString();
    final asked = <String>[];
    final client = MockClient((req) async {
      final u = req.url.toString();
      asked.add(u);
      if (req.url.host == 'api.github.com') {
        return http.Response('', 403, headers: {'x-ratelimit-remaining': '0'});
      }
      if (u.contains('/expanded_assets/')) {
        return http.Response(
          '<a href="/ggml-org/llama.cpp/releases/download/$tag/$name">x</a>'
          '<clipboard-copy aria-label="Copy to clipboard digest for $name" '
          'value="sha256:$sha"></clipboard-copy>',
          200,
        );
      }
      return http.Response.bytes(archive, 200);
    });
    final installer = RuntimeInstaller(
      support,
      client: client,
      nvidiaDriver: () async => null,
    );
    if (!Platform.isLinux) return;
    // Not a real archive, so unpacking fails, but only after the list was
    // read without the API and the download matched its checksum.
    await expectLater(
      installer.ensureInstalled(cuda: false),
      throwsA(anything),
    );
    expect(asked.where((u) => u.contains('api.github.com')), hasLength(1));
    expect(asked.where((u) => u.contains('/expanded_assets/')), hasLength(1));
    expect(asked.where((u) => u.endsWith('/$name')), isNotEmpty);
    expect(
      File('${support.path}/runtime/$tag.assets.json').existsSync(),
      isTrue,
    );

    // The next try uses the kept list: no API, no page.
    asked.clear();
    gh.reset();
    await expectLater(
      installer.ensureInstalled(cuda: false),
      throwsA(anything),
    );
    expect(asked.where((u) => u.contains('api.github.com')), isEmpty);
    expect(asked.where((u) => u.contains('/expanded_assets/')), isEmpty);
  });
}
