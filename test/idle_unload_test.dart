import 'dart:io';

import 'package:companion/data/settings.dart';
import 'package:companion/services/runtime/runtime_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the models let go after a quiet minute, never mid-reply', () async {
    final tmp = await Directory.systemTemp.createTemp('idle');
    addTearDown(() => tmp.delete(recursive: true));
    final runtime = RuntimeController(tmp);
    const off = AppSettings(modelPath: '/nowhere.gguf');
    final on = off.copyWith(freeGpuWhenIdle: true);

    runtime.touch(off);
    expect(runtime.idleUnloadPending, isFalse);
    runtime.touch(on);
    expect(runtime.idleUnloadPending, isTrue);

    // A reply (or two at once) keeps them loaded until the last one ends.
    runtime
      ..hold()
      ..hold();
    expect(runtime.idleUnloadPending, isFalse);
    runtime.release(on);
    expect(runtime.idleUnloadPending, isFalse);
    runtime.release(on);
    expect(runtime.idleUnloadPending, isTrue);

    // Turning it off, or a server-hosted brain, stops the countdown.
    runtime.touch(off);
    expect(runtime.idleUnloadPending, isFalse);
    runtime.touch(on.copyWith(llmMode: LlmMode.external));
    expect(runtime.idleUnloadPending, isFalse);
  });

  test('the wait is a choice, and Voces Mundi can keep the model', () async {
    final tmp = await Directory.systemTemp.createTemp('idle');
    addTearDown(() => tmp.delete(recursive: true));
    final runtime = RuntimeController(tmp);
    const on = AppSettings(
      modelPath: '/nowhere.gguf',
      freeGpuWhenIdle: true,
      idleMinutes: 15,
    );
    expect(RuntimeController.idleUnload(on), const Duration(minutes: 15));
    expect(
      RuntimeController.idleUnload(const AppSettings()),
      const Duration(minutes: 1),
    );
    runtime.keepLoaded = true;
    runtime.touch(on);
    expect(runtime.idleUnloadPending, isFalse);
    runtime
      ..hold()
      ..release(on);
    expect(runtime.idleUnloadPending, isFalse);
    // Leaving Voces Mundi starts the wait again.
    runtime.keepLoaded = false;
    runtime.touch(on);
    expect(runtime.idleUnloadPending, isTrue);
    runtime.touch(const AppSettings());
  });

  test('the setting is saved', () {
    final s = AppSettings.fromJson(
      const AppSettings(freeGpuWhenIdle: true).toJson(),
    );
    expect(s.freeGpuWhenIdle, isTrue);
    expect(AppSettings.fromJson(const {}).freeGpuWhenIdle, isFalse);
  });

  test(
    'typing does not load a model again soon after it failed to load',
    () async {
      final tmp = await Directory.systemTemp.createTemp('idle');
      addTearDown(() => tmp.delete(recursive: true));
      var now = DateTime(2026, 12, 12, 16);
      final runtime = RuntimeController(tmp, clock: () => now);
      addTearDown(runtime.stop);
      // A model that can't load (here: no file), freed while idle.
      const s = AppSettings(modelPath: '/nowhere.gguf', freeGpuWhenIdle: true);

      await expectLater(runtime.ensureReady(s), throwsA(anything));
      expect(runtime.startAttempts, 1);

      // Typing, once a second, for a while: no new tries.
      for (var i = 0; i < 5; i++) {
        now = now.add(const Duration(seconds: 1));
        runtime.touch(s, warm: true);
      }
      await pumpEventQueue();
      expect(runtime.startAttempts, 1);

      // Another model (or span) is a fresh start. The start runs on real
      // files, so wait for it to end (ensureReady joins a start that is
      // already under way for the same model) rather than pump the queue.
      final other = s.copyWith(contextSize: 16384);
      runtime.touch(other, warm: true);
      expect(runtime.startAttempts, 2);
      await expectLater(runtime.ensureReady(other), throwsA(anything));
      expect(runtime.startAttempts, 2);

      // Later, typing tries the first one again.
      now = now.add(RuntimeController.warmRetryAfter);
      runtime.touch(s, warm: true);
      expect(runtime.startAttempts, 3);
      await expectLater(runtime.ensureReady(s), throwsA(anything));
      expect(runtime.startAttempts, 3);

      // Sending (ensureReady) always tries at once.
      await expectLater(runtime.ensureReady(s), throwsA(anything));
      expect(runtime.startAttempts, 4);
    },
  );
}
