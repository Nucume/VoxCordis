import 'dart:io';
import 'dart:ui' show AppLifecycleState, FrameTiming;

import 'package:companion/data/database.dart';
import 'package:companion/services/logs/app_log.dart';
import 'package:companion/services/logs/frame_watch.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A frame starting [at] µs that waited [wait] ms before the app started
/// on it, then took [build] ms in the app and [raster] ms drawing.
FrameTiming frame(int build, int raster, {int wait = 1, int at = 0}) {
  const ms = 1000;
  final buildStart = at + wait * ms;
  final buildFinish = buildStart + build * ms;
  final rasterFinish = buildFinish + raster * ms;
  return FrameTiming(
    vsyncStart: at,
    buildStart: buildStart,
    buildFinish: buildFinish,
    rasterStart: buildFinish,
    rasterFinish: rasterFinish,
    rasterFinishWallTime: rasterFinish,
  );
}

const second = 1000000;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late AppLog log;

  /// The watch's clock (µs) and page-fault count, moved by the tests.
  var now = 0;
  int? faults = 0;
  FrameWatch watch([String situation = '']) => FrameWatch(
    log: log,
    situation: () => situation,
    clock: () => now,
    pageFaults: () => faults,
    slowFrame: const Duration(milliseconds: 100),
  );

  setUp(() async {
    db = await openAppDatabase(inMemoryDatabasePath);
    log = AppLog(db: () => db, enabled: (_) => true);
    now = 100 * second;
    faults = 0;
  });
  tearDown(() => db.close());

  /// The one Speed line, once written (a check writes on its own).
  Future<LogEntry> line() async {
    for (var i = 0; i < 100; i++) {
      final lines = await log.entries(kinds: {LogKind.speed});
      if (lines.isNotEmpty) return lines.single;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    throw StateError('No Speed line');
  }

  test('notes slow frames, the worst first, with what was going on', () async {
    final w = watch('Model: Artemis');
    w.addTimings([
      frame(3, 4, at: 90 * second),
      frame(5, 180, at: 91 * second),
      frame(2, 6, at: 92 * second),
      frame(140, 10, wait: 30, at: 93 * second),
    ]);
    await w.writeNow();
    final l = await line();
    expect(
      l.message,
      startsWith(
        'Window stuttered: 2 slow frames of 4, worst 186 ms: '
        'app 5 ms, drawing 180 ms, waiting 1 ms (at ',
      ),
    );
    expect(l.details, startsWith('Model: Artemis'));
    expect(
      l.details,
      contains('  180 ms: app 140 ms, drawing 10 ms, waiting 30 ms (at '),
    );
  });

  test('by default, hitches under a quarter second are left out', () async {
    final w = FrameWatch(
      log: log,
      situation: () => '',
      clock: () => now,
      pageFaults: () => faults,
    );
    expect(w.slowFrame, const Duration(milliseconds: 250));
    // 249 ms in all, and the app away for 450 ms between two quarter-second
    // checks (200 ms too busy).
    w.addTimings([frame(100, 148, at: now - second)]);
    w.check();
    now += 450000;
    w.check();
    await w.writeNow();
    expect(await log.entries(kinds: {LogKind.speed}), isEmpty);

    w.addTimings([frame(100, 160, at: now - second)]);
    await w.writeNow();
    expect((await line()).message, contains('1 slow frame of 2, worst 261 ms'));
  });

  test('writes nothing when every frame was quick', () async {
    final w = watch();
    w.addTimings([frame(3, 4), frame(8, 20)]);
    await w.writeNow();
    expect(await log.entries(kinds: {LogKind.speed}), isEmpty);
  });

  test('says which frames came while the window was away, by when they '
      'started, not when they were reported', () async {
    final w = watch();
    now = 10 * second;
    w.didChangeAppLifecycleState(AppLifecycleState.inactive);
    now = 20 * second;
    w.didChangeAppLifecycleState(AppLifecycleState.resumed);
    now = 40 * second;
    // Reported together, long after.
    w.addTimings([
      frame(5, 150, at: 15 * second),
      frame(300, 20, at: 20 * second + 200000),
      frame(120, 5, at: 30 * second),
    ]);
    await w.writeNow();
    final l = await line();
    expect(
      l.message,
      contains(
        'worst 321 ms: app 300 ms, drawing 20 ms, '
        'waiting 1 ms (at ',
      ),
    );
    expect(l.message, endsWith(', just back in front)'));
    expect(
      l.details,
      matches(
        RegExp(
          r'  156 ms: app 5 ms, drawing 150 ms, waiting 1 ms '
          r'\(at \d\d:\d\d:\d\d, in the background\)',
        ),
      ),
    );
    expect(
      l.details,
      matches(
        RegExp(
          r'  126 ms: app 120 ms, drawing 5 ms, waiting 1 ms '
          r'\(at \d\d:\d\d:\d\d\)',
        ),
      ),
    );
  });

  test(
    'window focus counts too: Alt+Tab may not change the lifecycle',
    () async {
      final focused = ValueNotifier(true);
      final w = FrameWatch(
        log: log,
        situation: () => '',
        slowFrame: const Duration(milliseconds: 100),
        focused: focused,
        clock: () => now,
        pageFaults: () => faults,
      );
      w.start();
      addTearDown(w.stop);
      now = 10 * second;
      focused.value = false;
      now = 20 * second;
      focused.value = true;
      now = 40 * second;
      w.addTimings([
        frame(5, 150, at: 12 * second),
        frame(300, 20, at: 20 * second + 500000),
      ]);
      await w.writeNow();
      final l = await line();
      expect(l.message, endsWith(', just back in front)'));
      expect(l.details, contains(', in the background)'));
    },
  );

  test(
    'a long wait says whether it was before the app or the drawing',
    () async {
      final w = watch();
      w.addTimings([frame(0, 1, wait: 221, at: now - second)]);
      await w.writeNow();
      final l = await line();
      expect(
        l.message,
        contains(
          '222 ms: app 0 ms, drawing 1 ms, waiting 221 ms '
          '(221 to start, 0 to draw)',
        ),
      );
    },
  );

  test('says where the main thread was held up, and what GTK warned', () async {
    final w = FrameWatch(
      log: log,
      situation: () => '',
      slowFrame: const Duration(milliseconds: 100),
      clock: () => now,
      pageFaults: () => faults,
      mainThread: () async => {
        'stalls': [
          {
            'start': now - 2 * second,
            'length': 214000,
            'focusOut': now - 2 * second - 3000,
            'focusIn': now - 60 * second,
            'samples': [
              '+80 ms: waiting in ioctl on /dev/nvidia0; libEGL_nvidia.so.0+0x1',
              '+140 ms: working (not waiting on anything)',
            ],
          },
        ],
        'warnings': [
          {
            'at': now - 2 * second,
            'text':
                'Timed out waiting for OpenGL frame of size 10x10 (have 10x9)',
          },
        ],
      },
    );
    w.addTimings([frame(0, 1, wait: 221, at: now - 2 * second)]);
    await w.writeNow();
    final l = await line();
    expect(
      l.message,
      contains('the main thread was held up 1 time, longest 214 ms'),
    );
    expect(
      l.details,
      matches(
        RegExp(
          r'Main thread held up \(the app shares it with GTK, which puts '
          r'the window on screen\):\n'
          r'  214 ms \(at [\d:]+, 3 ms after the window lost focus\)\n'
          r'    \+80 ms: waiting in ioctl on /dev/nvidia0; '
          r'libEGL_nvidia\.so\.0\+0x1\n'
          r'    \+140 ms: working \(not waiting on anything\)',
        ),
      ),
    );
    expect(
      l.details,
      contains(
        'GTK and Flutter warned:\n  Timed out waiting for OpenGL frame of '
        'size 10x10 (have 10x9) (at ',
      ),
    );
  });

  test('names each library once per run of frames', () {
    expect(
      FrameWatch.compactFrames(
        '+80 ms: working (not waiting on anything); libapp.so+0x1 < '
        'libapp.so+0x2 < libc.so.6+0x3 free+0x4 < 0x7f00 < libapp.so+0x5',
      ),
      '+80 ms: working (not waiting on anything); libapp.so+0x1 < +0x2 < '
      'libc.so.6+0x3 free+0x4 < 0x7f00 < libapp.so+0x5',
    );
    expect(
      FrameWatch.compactFrames('+80 ms: working (not waiting on anything)'),
      '+80 ms: working (not waiting on anything)',
    );
  });

  test(
    'many long looks stay within the room, longest stall first, warnings kept',
    () async {
      final look =
          '+80 ms: working (not waiting on anything); '
          '${List.filled(14, 'libflutter_linux_gtk.so+0xf411b5').join(' < ')}';
      final w = FrameWatch(
        log: log,
        situation: () => '',
        slowFrame: const Duration(milliseconds: 100),
        clock: () => now,
        pageFaults: () => faults,
        mainThread: () async => {
          'stalls': [
            for (var i = 0; i < 20; i++)
              {
                'start': now - 30 * second + i * second,
                'length': 100000 + i * 1000,
                'samples': [look, look, look, look],
              },
          ],
          'warnings': [
            for (var i = 0; i < 20; i++)
              {'at': now - second, 'text': 'Timed out waiting $i'},
          ],
        },
      );
      w.addTimings([frame(0, 1, wait: 221, at: now - 2 * second)]);
      await w.writeNow();
      final l = await line();
      expect(l.message, contains('held up 20 times, longest 119 ms'));
      final section = l.details.substring(
        l.details.indexOf('Main thread held up'),
      );
      expect(section.length, lessThan(FrameWatch.heldUpRoom + 200));
      expect(section, isNot(contains('… (cut)')));
      expect(
        RegExp(r'\n  (\d+) ms').firstMatch(section)?.group(1),
        '119',
        reason: 'the longest stall comes first',
      );
      expect(section, contains('looks left out to keep the line short'));
      expect(section, contains('Timed out waiting 7 (at '));
      expect(section, isNot(contains('Timed out waiting 8 (at ')));
    },
  );

  test(
    'a stall the app sat in while coming back counts as just back',
    () async {
      final focused = ValueNotifier(false);
      final w = FrameWatch(
        log: log,
        situation: () => '',
        slowFrame: const Duration(milliseconds: 100),
        focused: focused,
        clock: () => now,
        pageFaults: () => faults,
      );
      w.start();
      addTearDown(w.stop);
      now = 10 * second;
      w.check();
      // Brought back to the front, but the app only hears of it once it
      // can run again, 900 ms later.
      now += 900000;
      focused.value = true;
      w.check();
      await w.writeNow();
      final l = await line();
      expect(l.details, contains('Too busy to draw:\n  650 ms (at '));
      expect(l.details, contains(', just back in front)'));
    },
  );

  test(
    'counts the pages fetched from swap or disk during each stall',
    () async {
      final w = watch();
      // Checks every quarter second, then the app stuck for 1.2 s while 3000
      // pages came back.
      for (var i = 0; i < 4; i++) {
        now += 250000;
        faults = faults! + 2;
        w.check();
      }
      final stuckAt = now;
      now += 1200000;
      faults = faults! + 3000;
      w.addTimings([frame(1150, 10, wait: 20, at: stuckAt + 10000)]);
      w.check();
      now += 250000;
      w.check();
      await w.writeNow();
      final l = await line();
      expect(
        l.message,
        contains(
          'worst 1180 ms: app 1150 ms, drawing 10 ms, '
          'waiting 20 ms (at ',
        ),
      );
      expect(l.message, contains(', 3000 pages from swap or disk)'));
      expect(
        l.message,
        contains(
          'the app was too busy to draw 1 time, '
          'longest 950 ms',
        ),
      );
      expect(
        l.details,
        contains(
          'Pages fetched from swap or disk since the '
          'last line: 3006',
        ),
      );
      expect(l.details, contains('Too busy to draw:\n  950 ms (at '));
      expect(
        l.details,
        matches(
          RegExp(
            r'950 ms \(at [\d:]+, 3000 pages from '
            r'swap or disk\)',
          ),
        ),
      );
    },
  );

  test('reads major page faults like /proc/self/stat field 12', () {
    final stat = File('/proc/self/stat').readAsStringSync();
    final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
    final fromFile = int.parse(fields[9]);
    final counted = FrameWatch.majorPageFaults();
    expect(counted, isNotNull);
    expect(counted! - fromFile, inInclusiveRange(0, 50));
  }, skip: Platform.isLinux ? false : 'Linux only');

  test('describes free memory, swap and memory pressure', () {
    const meminfo = '''MemTotal:       32702508 kB
MemFree:          312000 kB
MemAvailable:    1153434 kB
SwapTotal:      32702460 kB
SwapFree:       28088892 kB
''';
    const status = '''Name:\tvoxcordisai
VmRSS:\t   91136 kB
VmSwap:\t   90112 kB
''';
    const pressure = '''some avg10=12.40 avg60=3.10 avg300=1.00 total=1
full avg10=4.00 avg60=1.00 avg300=0.20 total=1
''';
    expect(
      FrameWatch.describeMemory(
        meminfo: meminfo,
        status: status,
        pressure: pressure,
      ),
      'Memory: 1.1 of 31.2 GB free, 4.4 GB in swap; VoxCordis 89 MB in RAM, '
      '88 MB in swap; waiting for memory 12% of the last 10 s',
    );
    expect(
      FrameWatch.describeMemory(
        meminfo:
            'MemTotal: 8000000 kB\nMemAvailable: 6000000 kB\n'
            'SwapTotal: 0 kB\nSwapFree: 0 kB\n',
        status: 'VmRSS: 204800 kB\nVmSwap: 0 kB\n',
      ),
      'Memory: 5.7 of 7.6 GB free; VoxCordis 200 MB in RAM',
    );
    expect(FrameWatch.describeMemory(meminfo: '', status: ''), isNull);
  });
}
