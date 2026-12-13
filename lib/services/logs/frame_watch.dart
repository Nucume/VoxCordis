import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' show FramePhase;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../system/posix_native.dart';
import 'app_log.dart';

/// Notes in Settings → Logs (Speed) when the window stutters: frames that
/// took long to show, and the app being too busy to draw at all, with what
/// was going on at the time.
///
/// Each frame says how long the app worked on it ("app") and how long the
/// graphics card took to draw it ("drawing"), which tells a slow app from
/// a busy or full graphics card. At most one line a minute.
///
/// Frames drawn while the window is in the background, or in the moment
/// after it comes back (Alt+Tab), say so: then the desktop's own effects
/// share the graphics card, and with little free memory the app first
/// gets its memory back from swap, which the memory line shows.
class FrameWatch with WidgetsBindingObserver {
  FrameWatch({
    required this.log,
    required this.situation,
    this.slowFrame = defaultSlowFrame,
    this.every = const Duration(minutes: 1),
    this.focused,
    int Function()? clock,
    int? Function()? pageFaults,
    Future<Map<Object?, Object?>?> Function()? mainThread,
  }) : _now = clock ?? (() => Timeline.now),
       _pageFaults = pageFaults ?? majorPageFaults,
       _mainThread = mainThread ?? _mainThreadFromRunner;

  /// Whether the window has the keyboard focus: Alt+Tab changes it, which
  /// the app's lifecycle doesn't show on every desktop.
  final ValueListenable<bool>? focused;

  final AppLog log;

  /// What was going on (model loaded, a reply running, the phone…).
  final String Function() situation;

  /// A frame that took longer than this shows as a stutter; the app being
  /// too busy to check in for longer than this does too.
  final Duration slowFrame;

  /// Shorter hitches are hard to see, so they aren't written down.
  static const defaultSlowFrame = Duration(milliseconds: 250);

  /// How often a line may be written.
  final Duration every;

  /// Microseconds on the clock frame timings use (the timeline's, which
  /// never jumps with the wall clock).
  final int Function() _now;

  /// Where the main thread was held up, and GTK's warnings, since the last
  /// line (Linux, from the runner: see linux/runner/main_thread_watch.h).
  final Future<Map<Object?, Object?>?> Function() _mainThread;

  /// The app's major page faults so far: each one a page of its code or
  /// memory that had to come back from swap or disk. Null where unknown.
  final int? Function() _pageFaults;

  /// How often the app checks it isn't stuck.
  static const _tick = Duration(milliseconds: 250);

  /// A gap this long is the computer sleeping, not the app.
  static const _asleep = Duration(seconds: 20);

  /// How long after the window comes to the front a frame counts as
  /// "just back".
  static const _settle = Duration(milliseconds: 1500);

  /// How long page-fault counts are kept, to match them with frames that
  /// are reported late or written up to a minute later.
  static const _keep = Duration(minutes: 3);

  final _slow = <FrameTiming>[];

  /// When the window went to the background (false) or came to the front
  /// (true), oldest first.
  final _moves = <(int, bool)>[];
  var _frontAtStart = true;
  var _resumed = true;

  /// Stretches (start, end) the app was too busy to check in.
  final _busy = <(int, int)>[];

  /// (time, page faults so far) at each check.
  final _faults = <(int, int)>[];
  int? _faultsAtLine;
  var _frames = 0;
  Timer? _ticker;
  int? _lastCheck;
  DateTime? _lastLine;

  void start() {
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _resumed = state == null || state == AppLifecycleState.resumed;
    _frontAtStart = _front;
    focused?.addListener(_onFocus);
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _ticker = Timer.periodic(_tick, (_) => check());
  }

  void stop() {
    WidgetsBinding.instance.removeObserver(this);
    focused?.removeListener(_onFocus);
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _ticker?.cancel();
    _ticker = null;
  }

  @visibleForTesting
  void addTimings(List<FrameTiming> timings) => _onTimings(timings);

  /// Writes what was seen, whatever the time since the last line.
  @visibleForTesting
  Future<void> writeNow() => _write();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _moved();
  }

  void _onFocus() => _moved();

  /// In front: the app resumed and, where known, its window focused.
  bool get _front => _resumed && (focused?.value ?? true);

  void _moved() {
    final front = _front;
    final was = _moves.isEmpty ? _frontAtStart : _moves.last.$2;
    if (front == was) return;
    _moves.add((_now(), front));
    if (_moves.length > 50) _moves.removeAt(0);
  }

  static const _justBack = 'just back in front';

  /// "in the background" or "just back in front" at [t], or null: in
  /// front and settled.
  String? _labelAt(int t) {
    var front = _frontAtStart;
    int? since;
    for (final (at, f) in _moves) {
      if (at > t) break;
      if (f && !front) since = at;
      front = f;
    }
    if (!front) return 'in the background';
    if (since != null && t - since < _settle.inMicroseconds) return _justBack;
    return null;
  }

  /// Page faults between [from] and [to], from the checks around them.
  int? _faultsBetween(int from, int to) {
    (int, int)? before;
    (int, int)? after;
    for (final f in _faults) {
      if (f.$1 <= from) before = f;
      if (f.$1 >= to) {
        after = f;
        break;
      }
    }
    if (before == null || after == null) return null;
    return after.$2 - before.$2;
  }

  void _onTimings(List<FrameTiming> timings) {
    _frames += timings.length;
    for (final t in timings) {
      if (t.totalSpan > slowFrame) _slow.add(t);
    }
    // A long run of stutters keeps only the worst.
    if (_slow.length > 200) {
      _slow.sort((a, b) => b.totalSpan.compareTo(a.totalSpan));
      _slow.removeRange(100, _slow.length);
    }
  }

  /// Notes the time and page faults, and a gap since the last check as the
  /// app being too busy; writes a line when there is something to say.
  @visibleForTesting
  void check() {
    final now = _now();
    final faults = _pageFaults();
    if (faults != null) {
      _faults.add((now, faults));
      _faultsAtLine ??= faults;
      while (_faults.isNotEmpty &&
          now - _faults.first.$1 > _keep.inMicroseconds) {
        _faults.removeAt(0);
      }
    }
    final last = _lastCheck;
    _lastCheck = now;
    if (last != null) {
      final gap = now - last;
      // Longer than a tick plus a slow frame between two checks: the app
      // was busy (or the computer was asleep, see [_asleep]).
      if (gap > (_tick + slowFrame).inMicroseconds &&
          gap < _asleep.inMicroseconds) {
        _busy.add((last, now));
      }
    }
    if (_slow.isEmpty && _busy.isEmpty) return;
    final lastLine = _lastLine;
    final wall = DateTime.now();
    if (lastLine != null && wall.difference(lastLine) < every) return;
    _lastLine = wall;
    _write().ignore();
  }

  /// What is known about the stretch [from]..[to]: the time of day, the
  /// pages fetched back meanwhile, and whether the window was away.
  String _about(int from, int to) {
    final now = _now();
    // Timings on another clock (never seen, but cheap to guard): say
    // nothing rather than something wrong.
    if (from > now + 5000000 || now - from > 2 * _keep.inMicroseconds) {
      return '';
    }
    final at = DateTime.now().subtract(Duration(microseconds: now - from));
    final parts = [
      'at ${_two(at.hour)}:${_two(at.minute)}:${_two(at.second)}',
      if (_faultsBetween(from, to) case final f?)
        '$f page${f == 1 ? '' : 's'} from swap or disk',
      // A stretch that ends just after the window came back belongs to
      // the switch: the app hears of the switch only once it can run again.
      ?(_labelAt(to) == _justBack ? _justBack : _labelAt(from)),
    ];
    return ' (${parts.join(', ')})';
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  String _frame(FrameTiming t) {
    final from = t.timestampInMicroseconds(FramePhase.vsyncStart);
    final to = t.timestampInMicroseconds(FramePhase.rasterFinish);
    return '${_ms(t.totalSpan)}: ${_split(t)}${_about(from, to)}';
  }

  Future<void> _write() async {
    if (_slow.isEmpty && _busy.isEmpty) return;
    final slow = [..._slow]..sort((a, b) => b.totalSpan.compareTo(a.totalSpan));
    int span((int, int) b) => b.$2 - b.$1;
    final busy = [..._busy]..sort((a, b) => span(b).compareTo(span(a)));
    final frames = _frames;
    _slow.clear();
    _busy.clear();
    _frames = 0;
    final faultsNow = _faults.isEmpty ? null : _faults.last.$2;
    final faultsBefore = _faultsAtLine;
    _faultsAtLine = faultsNow;
    final parts = <String>[];
    if (slow.isNotEmpty) {
      parts.add(
        '${slow.length} slow frame${slow.length == 1 ? '' : 's'} of '
        '$frames, worst ${_frame(slow.first)}',
      );
    }
    if (busy.isNotEmpty) {
      parts.add(
        'the app was too busy to draw ${busy.length} '
        'time${busy.length == 1 ? '' : 's'}, longest '
        '${_ms(Duration(microseconds: span(busy.first) - _tick.inMicroseconds))}',
      );
    }
    final card = await graphicsCard();
    final drawing = await _graphics();
    final memory = await _memory();
    final back = await _warmUp();
    final held = await _mainThread();
    final stallLengths = [
      for (final s in held?['stalls'] as List? ?? const [])
        if (s case {'length': final int length}) length,
    ]..sort();
    if (stallLengths.isNotEmpty) {
      parts.add(
        'the main thread was held up ${stallLengths.length} '
        'time${stallLengths.length == 1 ? '' : 's'}, longest '
        '${_ms(Duration(microseconds: stallLengths.last))}',
      );
    }
    final details = [
      situation(),
      ?drawing,
      ?card,
      ?memory,
      if (faultsNow != null && faultsBefore != null)
        'Pages fetched from swap or disk since the last line: '
            '${faultsNow - faultsBefore}',
      ?back,
      if (slow.isNotEmpty) ...[
        '',
        'Slowest frames (app = laying out and building, drawing = the '
            'graphics card, waiting = before the app could start on it or '
            'before it could be drawn):',
        for (final t in slow.take(12)) '  ${_frame(t)}',
      ],
      if (busy.isNotEmpty) ...[
        '',
        'Too busy to draw:',
        for (final b in busy.take(12))
          '  ${_ms(Duration(microseconds: span(b) - _tick.inMicroseconds))}'
              '${_about(b.$1, b.$2)}',
      ],
      ..._heldUp(held),
    ].join('\n');
    log.add(
      LogKind.speed,
      'Window stuttered: ${parts.join('; ')}',
      details: details,
    );
  }

  /// Major page faults of this process so far on Linux, or null elsewhere.
  static int? majorPageFaults() =>
      Platform.isLinux ? PosixNative.majorPageFaults() : null;

  static const _window = MethodChannel('voxcordis/window');
  static String? _drawing;

  /// What draws the window (Linux: the OpenGL renderer and the session, from
  /// the runner), asked once: a software renderer or the wrong card shows
  /// here.
  static Future<String?> _graphics() async {
    if (_drawing != null || !Platform.isLinux) return _drawing;
    try {
      final text = await _window
          .invokeMethod<String>('graphics')
          .timeout(const Duration(seconds: 2));
      return _drawing = text == null ? null : 'Drawn by: $text';
    } on Object {
      return null;
    }
  }

  static Future<Map<Object?, Object?>?> _mainThreadFromRunner() async {
    if (!Platform.isLinux) return null;
    try {
      return await _window
          .invokeMethod<Map<Object?, Object?>>('mainThread')
          .timeout(const Duration(seconds: 2));
    } on Object {
      return null;
    }
  }

  /// The runner's report: each time the main thread was held up, with what
  /// it was waiting on, and what GTK warned about.
  List<String> _heldUp(Map<Object?, Object?>? report) {
    if (report == null) return const [];
    final stalls = [
      for (final s in report['stalls'] as List? ?? const [])
        if (s case {'start': final int start, 'length': final int length})
          (start, length, s),
    ];
    final warned = [
      for (final w in report['warnings'] as List? ?? const [])
        if (w case {'at': final int at, 'text': final String text}) (at, text),
    ];
    if (stalls.isEmpty && warned.isEmpty) return const [];
    String focusNote(int start, int length, Map s) {
      final out = s['focusOut'] as int? ?? 0;
      final back = s['focusIn'] as int? ?? 0;
      final (at, what) = out > back
          ? (out, 'the window lost focus')
          : (back, 'the window got the focus');
      if (at == 0 || at > start + length || start - at > 2 * second) return '';
      return start >= at
          ? ', ${(start - at) ~/ 1000} ms after $what'
          : ', as $what';
    }

    final warnings = [
      if (warned.isNotEmpty) ...[
        '',
        'GTK and Flutter warned:',
        for (final (at, text) in warned.take(8)) '  $text${_about(at, at)}',
      ],
    ];
    // Longest first; the looks (where the thread was) share what room the
    // log line has left, so the warnings below are never cut off.
    stalls.sort((a, b) => b.$2.compareTo(a.$2));
    var room =
        heldUpRoom - warnings.fold<int>(0, (sum, l) => sum + l.length + 1);
    var leftOut = 0;
    final held = <String>[];
    for (final (start, length, s) in stalls.take(8)) {
      final headline =
          '  ${_ms(Duration(microseconds: length))}'
          '${_with(_about(start, start + length), focusNote(start, length, s))}';
      held.add(headline);
      room -= headline.length + 1;
      for (final sample in s['samples'] as List? ?? const []) {
        final look = '    ${compactFrames('$sample')}';
        if (look.length + 1 > room) {
          leftOut++;
          continue;
        }
        held.add(look);
        room -= look.length + 1;
      }
    }
    return [
      if (held.isNotEmpty) ...[
        '',
        'Main thread held up (the app shares it with GTK, which puts the '
            'window on screen):',
        ...held,
        if (leftOut > 0)
          '  ($leftOut more look${leftOut == 1 ? '' : 's'} left out to keep '
              'the line short)',
      ],
      ...warnings,
    ];
  }

  /// Room in a log line's details for the main thread section.
  @visibleForTesting
  static const heldUpRoom = 4000;

  /// Shortens "where it was" by naming each library once per run of frames
  /// in it: "libc.so.6+0x1 < libc.so.6+0x2 f+0x3" reads
  /// "libc.so.6+0x1 < +0x2 f+0x3".
  @visibleForTesting
  static String compactFrames(String look) {
    final split = look.indexOf('; ');
    if (split < 0) return look;
    String? last;
    final frames = <String>[];
    for (final frame in look.substring(split + 2).split(' < ')) {
      final at = frame.indexOf('+0x');
      final file = at > 0 ? frame.substring(0, at) : null;
      frames.add(file != null && file == last ? frame.substring(at) : frame);
      last = file;
    }
    return '${look.substring(0, split + 2)}${frames.join(' < ')}';
  }

  static const second = 1000000;

  /// [about] (" (at 12:00:01, …)") with [more] (", …") added inside.
  static String _with(String about, String more) {
    if (more.isEmpty) return about;
    if (about.endsWith(')')) {
      return '${about.substring(0, about.length - 1)}$more)';
    }
    return ' (${more.substring(2)})';
  }

  /// What coming back to the front last had to fetch back into memory
  /// (Linux, from the runner), e.g. "Back in front 12 s ago: fetched 30 MB
  /// of code and 52 MB of data back into memory in 380 ms".
  static Future<String?> _warmUp() async {
    if (!Platform.isLinux) return null;
    try {
      return await _window
          .invokeMethod<String>('warmUp')
          .timeout(const Duration(seconds: 2));
    } on Object {
      return null;
    }
  }

  static String _split(FrameTiming t) {
    final waiting = t.totalSpan - t.buildDuration - t.rasterDuration;
    final text =
        'app ${_ms(t.buildDuration)}, drawing ${_ms(t.rasterDuration)}, '
        'waiting ${_ms(waiting)}';
    if (waiting < const Duration(milliseconds: 50)) return text;
    // Before the app could start on it (the main thread was busy), or
    // between the app and drawing (the drawing thread was).
    int at(FramePhase p) => t.timestampInMicroseconds(p);
    final toStart = at(FramePhase.buildStart) - at(FramePhase.vsyncStart);
    final toDraw = at(FramePhase.rasterStart) - at(FramePhase.buildFinish);
    return '$text (${toStart ~/ 1000} to start, ${toDraw ~/ 1000} to draw)';
  }

  static String _ms(Duration d) => '${d.inMilliseconds} ms';

  /// Free memory and swap, on Linux: with the computer's memory nearly
  /// full, the app and the desktop wait for their memory to come back
  /// from swap before they can draw.
  static Future<String?> _memory() async {
    if (!Platform.isLinux) return null;
    try {
      return describeMemory(
        meminfo: await File('/proc/meminfo').readAsString(),
        status: await File('/proc/self/status').readAsString(),
        pressure: await File(
          '/proc/pressure/memory',
        ).readAsString().catchError((Object _) => ''),
      );
    } on Object {
      return null;
    }
  }

  /// "Memory: 1.1 of 31.2 GB free, 4.4 GB in swap; VoxCordis 89 MB in
  /// RAM, 88 MB in swap; waiting for memory 3% of the last 10 s" from the
  /// text of /proc/meminfo, /proc/self/status and /proc/pressure/memory.
  @visibleForTesting
  static String? describeMemory({
    required String meminfo,
    required String status,
    String pressure = '',
  }) {
    int? kb(String text, String key) {
      final m = RegExp('^$key:\\s+(\\d+) kB', multiLine: true).firstMatch(text);
      return m == null ? null : int.parse(m.group(1)!);
    }

    String gb(int kb) => (kb / 1024 / 1024).toStringAsFixed(1);
    String mb(int kb) => '${(kb / 1024).round()} MB';

    final total = kb(meminfo, 'MemTotal');
    final free = kb(meminfo, 'MemAvailable');
    if (total == null || free == null) return null;
    final swapTotal = kb(meminfo, 'SwapTotal') ?? 0;
    final swapFree = kb(meminfo, 'SwapFree') ?? 0;
    final parts = [
      'Memory: ${gb(free)} of ${gb(total)} GB free'
          '${swapTotal > 0 ? ', ${gb(swapTotal - swapFree)} GB in swap' : ''}',
    ];
    final rss = kb(status, 'VmRSS');
    final swapped = kb(status, 'VmSwap');
    if (rss != null) {
      parts.add(
        'VoxCordis ${mb(rss)} in RAM'
        '${swapped != null && swapped > 0 ? ', ${mb(swapped)} in swap' : ''}',
      );
    }
    final some = RegExp(
      r'^some avg10=([\d.]+)',
      multiLine: true,
    ).firstMatch(pressure);
    if (some != null) {
      final pct = double.parse(some.group(1)!).round();
      if (pct > 0) parts.add('waiting for memory $pct% of the last 10 s');
    }
    return parts.join('; ');
  }

  /// Used memory on NVIDIA cards, best effort: `nvidia-smi` lines like
  /// `NVIDIA GeForce RTX 3090, 23040, 24576, 4` (MiB, MiB, % busy).
  static Future<String?> graphicsCard() async {
    try {
      final r = await Process.run('nvidia-smi', [
        '--query-gpu=name,memory.used,memory.total,utilization.gpu',
        '--format=csv,noheader,nounits',
      ]).timeout(const Duration(seconds: 3));
      if (r.exitCode != 0) return null;
      final lines = '${r.stdout}'.trim().split('\n');
      return [
        for (final l in lines)
          if (l.split(',').map((s) => s.trim()).toList() case [
            final name,
            final used,
            final total,
            final busy,
          ])
            '$name: $used of $total MiB in use, $busy% busy',
      ].join('; ');
    } on Object {
      return null;
    }
  }
}
