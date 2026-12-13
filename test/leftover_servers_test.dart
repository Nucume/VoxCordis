import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:companion/services/runtime/runtime_controller.dart';

/// A model still loading when VoxCordis quit went on loading after the app
/// had gone, and held the graphics card until the next start.
void main() {
  late Directory support;
  late RuntimeController runtime;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('leftovers');
    runtime = RuntimeController(support);
  });

  tearDown(() async {
    await support.delete(recursive: true);
  });

  /// A stand-in for llama-server: a long sleep whose command line names it.
  Future<Process> fakeServer() async {
    final script = File('${support.path}/llama-server');
    await script.writeAsString('#!/bin/sh\nsleep 60\n');
    await Process.run('chmod', ['+x', script.path]);
    return Process.start(script.path, const []);
  }

  Future<File> pidFile(String name, int pid) async {
    final f = File('${support.path}/runtime/$name');
    await f.parent.create(recursive: true);
    await f.writeAsString('$pid');
    return f;
  }

  test(
    'a start stops servers an earlier run left behind and waits for them',
    () async {
      final server = await fakeServer();
      final file = await pidFile('recall.pid', server.pid);
      await runtime.stopLeftovers();
      expect(await file.exists(), isFalse);
      // Already gone when stopLeftovers is done, not some time later.
      final code = await server.exitCode.timeout(
        const Duration(milliseconds: 500),
      );
      expect(code, isNonZero);
    },
    skip: !Platform.isLinux,
  );

  test('quitting also stops a server that is still loading', () async {
    final server = await fakeServer();
    // Written as it spawned; the app doesn't hold it as a server yet.
    final file = await pidFile('server.pid', server.pid);
    await runtime.stopAll();
    expect(await file.exists(), isFalse);
    await server.exitCode.timeout(const Duration(milliseconds: 500));
  }, skip: !Platform.isLinux);

  test('a pid that is not llama-server is left alone', () async {
    final other = await Process.start('sleep', ['60']);
    addTearDown(other.kill);
    final file = await pidFile('eyes.pid', other.pid);
    await runtime.stopLeftovers();
    expect(await file.exists(), isFalse);
    var exited = false;
    other.exitCode.then((_) => exited = true).ignore();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(exited, isFalse);
  }, skip: !Platform.isLinux);
}
