import 'dart:io';
import 'dart:ui' show AppExitResponse, PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_acrylic/flutter_acrylic.dart';

import 'app.dart';
import 'app_scope.dart';
import 'data/database_key.dart';
import 'data/settings.dart';
import 'features/unlock/unlock_app.dart';
import 'services/avatar_video.dart';
import 'services/changelog.dart';
import 'services/logs/app_log.dart';
import 'services/logs/frame_watch.dart';
import 'services/system/background.dart';
import 'services/system/desktop_entry.dart';
import 'services/system/desktop_notifier.dart';
import 'services/updater.dart';
import 'shell/window_frame.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Video portraits, when libmpv and the video plugin are there.
  await AvatarVideo.init();
  await _makeWindowTranslucent();
  final dir = await AppServices.supportDir();
  // An older VoxCordis is running and has come forward instead.
  if (dir == null) {
    const hint =
        'An older VoxCordis is still running. Quit it from the tray, then '
        'start VoxCordis again.';
    stderr.writeln(hint);
    await const DesktopNotifier()
        .show('VoxCordis', hint)
        .timeout(const Duration(seconds: 3), onTimeout: () {});
    exit(0);
  }
  // VoxCordis' own title bar, unless the system's was chosen.
  await TitleBarChoice.load(dir);
  // Linux: the icon for Alt+Tab and the taskbar.
  DesktopEntry.install().ignore();
  final key = DatabaseKey(dir);
  // Started by the login item: out of the way once the window is up.
  final hidden = args.contains(Background.startHiddenArg);
  if (await key.unlock()) return _start(dir, key, startHidden: hidden);
  // Encrypted chats without their key here: ask for it first.
  runApp(UnlockApp(dbKey: key, onUnlocked: () => _start(dir, key)));
}

Future<void> _start(
  Directory dir,
  DatabaseKey key, {
  bool startHidden = false,
}) async {
  final services = await AppServices.open(dir, key);
  // A model an earlier run left loading still holds the graphics card.
  services.runtime.stopLeftovers().ignore();
  // Once only: Quit, the window closing and the system's own exit request
  // can all ask for it.
  Future<void>? quitting;
  Future<void> beforeQuit() => quitting ??= () async {
    const limit = Duration(seconds: 5);
    services.telegram.stop();
    // Each on its own clock, so one that hangs can't keep the model running.
    await Future.wait([
      services.phone.close().timeout(limit, onTimeout: () {}),
      services.webTools.close().timeout(limit, onTimeout: () {}),
    ]).catchError((_) => const <void>[]);
    await services.closeForExit();
  }();

  // Errors nothing else caught go to Settings → Logs as well.
  final flutterError = FlutterError.onError;
  FlutterError.onError = (details) {
    services.log.add(
      LogKind.errors,
      details.exceptionAsString(),
      details: '${details.stack ?? ''}',
      error: true,
    );
    flutterError?.call(details);
  };
  final platformError = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    services.log.add(LogKind.errors, '$error', details: '$stack', error: true);
    return platformError?.call(error, stack) ?? false;
  };
  final noVideo = AvatarVideo.unavailableReason;
  if (noVideo != null) services.log.add(LogKind.errors, noVideo);

  // Never leave a llama-server or the browser running after the window
  // closes.
  AppLifecycleListener(
    onExitRequested: () async {
      await beforeQuit();
      return AppExitResponse.exit;
    },
  );
  // With "Close to the system tray" on, closing the window only hides it.
  services.background = Background(
    settings: services.settings,
    beforeQuit: beforeQuit,
  );
  await services.background!.start(startHidden: startHidden);
  // Before setup can run, so a fresh install never counts as an update.
  services.whatsNew = await WhatsNew.inSupportDir(
    services.runtime.supportDir,
  ).pending(wasSetUp: services.settings.value.isSetUp);
  // Warm the model up while the window opens.
  if (services.settings.value.isSetUp) {
    services.runtime.ensureReady(services.settings.value).ignore();
    // With "free the graphics card" on, it lets go again if nobody types.
    services.runtime.touch(services.settings.value);
    services.rewriteIfAsked().ignore();
  }
  runApp(AppScope(services: services, child: const CompanionApp()));
  // Phone access, if it is on.
  services.phone.start();
  // The Telegram bot, if one is connected.
  services.telegram.start();
  // Stutters go to Settings → Logs → Speed, with what was going on.
  FrameWatch(
    log: services.log,
    situation: () => _situation(services),
    focused: TitleBarChoice.focused,
  ).start();
  // One quiet look for a newer release once the window is up.
  // Installers that earlier updates left in the temporary folder.
  Updater.deleteLeftoverInstallers().ignore();
  Future.delayed(const Duration(seconds: 3), services.updates.check);
  // Memories and chat that have no vector yet (after an update, or an
  // import) are embedded once the window is up.
  Future.delayed(const Duration(seconds: 20), services.recall.update);
}

/// What was going on when the window stuttered, for the Speed log.
String _situation(AppServices services) {
  final s = services.settings.value;
  final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
  final size = view?.physicalSize;
  final model = switch (s.llmMode) {
    LlmMode.builtIn when s.modelPath != null =>
      '${p.basename(s.modelPath!)}, span ${s.contextSize}',
    LlmMode.builtIn => 'none picked',
    LlmMode.external => 'server (${s.llmModel})',
  };
  return [
    'Model: $model, ${services.runtime.statusText.toLowerCase()}',
    'Replying: ${services.chat.busy ? 'yes' : 'no'}',
    'Drawing: ${services.imageEngine.current == null ? 'no' : 'yes'}',
    if (size != null)
      'Window: ${size.width.round()}×${size.height.round()} pixels, '
          'interface ${(s.interfaceScale * 100).round()}%',
    'Voces Mundi open: ${services.vocesOpen.value ? 'yes' : 'no'}',
    'Phone connected: ${services.phone.anyConnected ? 'yes' : 'no'}',
    'Telegram bot: ${services.telegram.linked ? 'on' : 'off'}',
  ].join('\n');
}

/// Real Mica/Acrylic on Windows, vibrancy on macOS. On Linux the runner
/// (my_application.cc) makes the window transparent itself, because the
/// plugin's Linux code drops keyboard focus; the compositor decides whether
/// it blurs (KDE does).
Future<void> _makeWindowTranslucent() async {
  if (Platform.isLinux) return;
  try {
    await Window.initialize();
    final effect = Platform.isWindows
        ? WindowEffect.mica
        : WindowEffect.underWindowBackground;
    await Window.setEffect(effect: effect, dark: true);
  } catch (_) {
    // Effects are cosmetic; the aurora background covers for them.
  }
}
