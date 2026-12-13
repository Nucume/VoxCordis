import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Every request VoxCordis makes to GitHub goes through here, so that each
/// one gets a line in Settings → Logs → GitHub saying what asked for it,
/// and so that the API is left alone once GitHub says its limit is used up.
///
/// GitHub lets programs that aren't signed in make 60 API calls an hour
/// (api.github.com) per internet address. Everything on that address
/// shares them: other programs, other devices at home, and everyone else
/// on a VPN server or a provider that shares addresses. Past that it
/// answers 403 until the hour is over. Asking with an ETag doesn't help:
/// GitHub only lets a "not changed" answer skip the count for signed-in
/// callers. Plain github.com addresses (release downloads, a release's
/// file list, the releases feed, the latest-release link) don't count
/// against that limit, so every caller has a way round the API.
class GitHub {
  GitHub._();

  /// The one the app uses.
  static final instance = GitHub._();

  static const userAgent = 'VoxCordis';

  /// GitHub asks every caller to say who it is.
  static const headers = {'User-Agent': userAgent};

  /// Gets a line for Settings → Logs.
  void Function(String message, {bool error})? log;

  /// Where the pause is kept, so a restart doesn't ask the API again
  /// before GitHub said to. Without one it is only remembered this run.
  File? _stateFile;
  bool _loaded = false;
  DateTime? _pausedUntil;

  /// The longest the API is left alone for, whatever a header says (a
  /// clock that is far off must not stop updates for days).
  static const maxPause = Duration(hours: 2);

  void useStateFile(File file) {
    _stateFile = file;
    _loaded = false;
  }

  @visibleForTesting
  void reset() {
    _stateFile = null;
    _loaded = false;
    _pausedUntil = null;
    log = null;
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = _stateFile;
      if (f == null || !await f.exists()) return;
      final j = jsonDecode(await f.readAsString());
      final at = DateTime.tryParse('${(j as Map)['apiPausedUntil']}');
      if (at != null) _pausedUntil = _capped(at.toLocal(), DateTime.now());
    } on Object {
      // Unreadable: the API is asked again, which is all it costs.
    }
  }

  Future<void> _save() async {
    final f = _stateFile;
    if (f == null) return;
    try {
      await f.parent.create(recursive: true);
      await f.writeAsString(
        jsonEncode({'apiPausedUntil': _pausedUntil?.toUtc().toIso8601String()}),
      );
    } on Object {
      // Kept for this run only.
    }
  }

  /// Until when the API is left alone, or null when it may be asked.
  Future<DateTime?> apiPausedUntil() async {
    await _load();
    final until = _pausedUntil;
    if (until != null && !DateTime.now().isBefore(until)) {
      _pausedUntil = null;
      await _save();
    }
    return _pausedUntil;
  }

  /// Why the API wasn't asked, in words.
  static String pausedWhy(DateTime until) =>
      'GitHub\'s API limit of 60 calls an hour is used up for this internet '
      'address until ${clock(until)}';

  /// A GET to GitHub's API, or null without asking while the limit is
  /// used up (see [apiPausedUntil]). A refusal for going over the limit
  /// pauses the API until GitHub says it is over.
  Future<http.Response?> api(
    http.Client client,
    Uri url, {
    required String why,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final paused = await apiPausedUntil();
    if (paused != null) {
      log?.call(
        'Did not ask the API (${url.path}) for $why: ${pausedWhy(paused)}.',
      );
      return null;
    }
    final http.Response res;
    try {
      res = await client
          .get(
            url,
            headers: {
              ...headers,
              'Accept': 'application/vnd.github+json',
              'X-GitHub-Api-Version': '2022-11-28',
            },
          )
          .timeout(timeout);
    } on Object catch (e) {
      log?.call('API ${url.path} for $why failed: $e', error: true);
      rethrow;
    }
    final left = res.headers['x-ratelimit-remaining'];
    final limit = res.headers['x-ratelimit-limit'];
    final count = left == null
        ? ''
        : ', $left of ${limit ?? 60} calls left this hour';
    final until = pauseAfter(res, DateTime.now());
    if (until != null) {
      _loaded = true;
      _pausedUntil = until;
      await _save();
    }
    log?.call(
      'API ${url.path} for $why: HTTP ${res.statusCode}$count.'
      '${until == null ? '' : ' The API is left alone until ${clock(until)}.'}',
      error: res.statusCode >= 400 && res.statusCode != 404,
    );
    return res;
  }

  /// A request to github.com itself (not the API), logged. Without
  /// [followRedirects] a redirect comes back as it is, to read where it
  /// points.
  Future<http.Response> web(
    http.Client client,
    Uri url, {
    required String why,
    String method = 'GET',
    bool followRedirects = true,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    try {
      final req = http.Request(method, url)
        ..headers.addAll(headers)
        ..followRedirects = followRedirects;
      final res = await client
          .send(req)
          .then(http.Response.fromStream)
          .timeout(timeout);
      log?.call(
        '$method $url for $why: HTTP ${res.statusCode}.',
        error: res.statusCode >= 400 && res.statusCode != 404,
      );
      return res;
    } on Object catch (e) {
      log?.call('$method $url for $why failed: $e', error: true);
      rethrow;
    }
  }

  /// A download from github.com starting, for the log.
  void download(Uri url, String why) => log?.call('Download $url for $why.');

  /// When the API may be asked again after [res], or null when [res]
  /// wasn't a refusal for asking too often. GitHub's rules: wait
  /// `retry-after` seconds when it says so; with no calls left, wait for
  /// `x-ratelimit-reset`; any other 403 or 429 is a "secondary" limit,
  /// to wait out for a while.
  static DateTime? pauseAfter(http.Response res, DateTime now) {
    if (res.statusCode != 403 && res.statusCode != 429) return null;
    final h = res.headers;
    final retryAfter = int.tryParse(h['retry-after'] ?? '');
    if (retryAfter != null) {
      return _capped(now.add(Duration(seconds: retryAfter)), now);
    }
    if (h['x-ratelimit-remaining'] == '0') {
      final reset = int.tryParse(h['x-ratelimit-reset'] ?? '');
      final at = reset == null
          ? now.add(const Duration(hours: 1))
          : DateTime.fromMillisecondsSinceEpoch(
              reset * 1000,
            ).add(const Duration(seconds: 5));
      return _capped(at, now);
    }
    return now.add(const Duration(minutes: 15));
  }

  static DateTime _capped(DateTime at, DateTime now) =>
      at.isAfter(now.add(maxPause)) ? now.add(maxPause) : at;

  /// 14:05, in this computer's time.
  static String clock(DateTime at) {
    final l = at.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(l.hour)}:${two(l.minute)}';
  }

  /// The newest release's tag of [repo], read from where
  /// `github.com/<repo>/releases/latest` points, without the API. Null when
  /// the repository has no release (or can't be seen).
  Future<String?> latestTag(http.Client client, String repo) async {
    final res = await web(
      client,
      Uri.parse('https://github.com/$repo/releases/latest'),
      why: 'the newest release',
      method: 'HEAD',
      followRedirects: false,
    );
    if (res.statusCode == 404) return null;
    final to = res.headers['location'];
    if (res.statusCode < 300 || res.statusCode >= 400 || to == null) {
      throw HttpException(
        'github.com answered HTTP ${res.statusCode} for the newest release',
      );
    }
    final m = RegExp(r'/releases/tag/([^/?#]+)').firstMatch(to);
    return m == null ? null : Uri.decodeComponent(m.group(1)!);
  }

  /// A release's files as the API lists them (`name`,
  /// `browser_download_url`, `digest`), read from the file list on the
  /// release page instead of the API.
  Future<List<Map<String, Object?>>> releaseAssetsFromPage(
    http.Client client,
    String repo,
    String tag,
  ) async {
    final res = await web(
      client,
      Uri.parse(
        'https://github.com/$repo/releases/expanded_assets/'
        '${Uri.encodeComponent(tag)}',
      ),
      why: 'the files of $tag',
    );
    if (res.statusCode != 200) {
      throw HttpException(
        'github.com answered HTTP ${res.statusCode} for the files of $tag',
      );
    }
    return assetsFromReleasePage(res.body, repo, tag);
  }

  /// The files on a release's file list page (`expanded_assets`), with the
  /// SHA-256 GitHub shows next to each, in the API's shape.
  static List<Map<String, Object?>> assetsFromReleasePage(
    String html,
    String repo,
    String tag,
  ) {
    final prefix = '/$repo/releases/download/$tag/';
    final links = RegExp(
      'href="(${RegExp.escape(prefix)}[^"]+)"',
      caseSensitive: false,
    );
    final digests = <String, String>{};
    for (final m in RegExp(r'<clipboard-copy\b[^>]*>').allMatches(html)) {
      final tagText = m.group(0)!;
      final label = RegExp(
        r'aria-label="[^"]*digest for ([^"]+)"',
      ).firstMatch(tagText);
      final value = RegExp(
        r'value="(sha256:[0-9a-fA-F]{64})"',
      ).firstMatch(tagText);
      if (label != null && value != null) {
        digests[_unescape(label.group(1)!)] = value.group(1)!.toLowerCase();
      }
    }
    final out = <Map<String, Object?>>[];
    final seen = <String>{};
    for (final m in links.allMatches(html)) {
      final path = _unescape(m.group(1)!);
      final name = Uri.decodeComponent(path.substring(prefix.length));
      if (name.contains('/') || !seen.add(name)) continue;
      out.add({
        'name': name,
        'browser_download_url': 'https://github.com$path',
        'digest': digests[name],
      });
    }
    return out;
  }

  /// The notes of [tag] from a releases Atom feed, as plain text, or ''.
  static String notesFromFeed(String atom, String repo, String tag) {
    for (final entry in RegExp(r'<entry>([\s\S]*?)</entry>').allMatches(atom)) {
      final e = entry.group(1)!;
      if (!e.contains('/$repo/releases/tag/$tag"')) continue;
      final c = RegExp(r'<content[^>]*>([\s\S]*?)</content>').firstMatch(e);
      if (c == null) return '';
      return htmlToText(_unescape(c.group(1)!));
    }
    return '';
  }

  /// Rough plain text of a release's HTML notes.
  static String htmlToText(String html) {
    final text = html
        .replaceAll(RegExp(r'<li[^>]*>', caseSensitive: false), '\n• ')
        .replaceAll(
          RegExp(
            r'<br\s*/?>|</(p|li|ul|ol|h\d|div|pre)>',
            caseSensitive: false,
          ),
          '\n',
        )
        .replaceAll(RegExp(r'<[^>]+>'), '');
    return _unescape(text)
        .split('\n')
        .map((l) => l.trimRight())
        .join('\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  static String _unescape(String s) => s
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&#x27;', "'")
      .replaceAll('&amp;', '&');
}
