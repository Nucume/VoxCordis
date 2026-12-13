import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show PlatformDispatcher, Size;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../../data/settings.dart';
import '../folder_service.dart';
import 'quit_signal.dart';
import 'tray.dart';
import 'windows_native.dart';

/// Keeps VoxCordis running when its window is closed, so reminders and
/// automations still happen: with Settings → General → "Close to the system
/// tray" on, closing the window hides it behind a tray icon ([Tray]), or
/// minimizes it where there is no tray. Quit in the tray menu or Settings
/// really closes it. Also starts it with the computer.
class Background with WindowListener {
  Background({required this.settings, required this.beforeQuit});

  final SettingsStore settings;

  /// Stops the model and anything else before the app quits.
  final Future<void> Function() beforeQuit;

  /// The argument the login item starts VoxCordis with.
  static const startHiddenArg = '--background';

  /// The smallest the window may get: every tab with its name and a
  /// readable chat, with the companion card folded into the menu button
  /// (it folds below HomeShell.roomForCard).
  static const minWindowSize = Size(820, 720);

  /// [minWindowSize], held to what the screen has room for: at 200% scaling a
  /// 1080p screen has only 960×540 to give. Narrower windows shrink the
  /// interface to fit (see InterfaceScale). A window that opened bigger than
  /// the screen is brought back onto it.
  Future<Size> _fitToScreen() async {
    final display = PlatformDispatcher.instance.displays.firstOrNull;
    if (display == null || display.devicePixelRatio <= 0) return minWindowSize;
    final room = display.size / display.devicePixelRatio;
    // Leaves the taskbar and window frame their share.
    final usable = Size(room.width * 0.95, room.height * 0.88);
    final min = Size(
      math.min(minWindowSize.width, usable.width),
      math.min(minWindowSize.height, usable.height),
    );
    final size = await windowManager.getSize();
    if (size.width > usable.width || size.height > usable.height) {
      await windowManager.setSize(
        Size(
          math.min(size.width, usable.width),
          math.min(size.height, usable.height),
        ),
      );
      await windowManager.center();
    }
    return min;
  }

  bool _ready = false;
  bool _keepRunning = false;

  /// The tray icon while "Close to system tray" is on and there is a tray.
  Tray? _tray;
  bool _inTray = false;

  /// Hooks into the window. [startHidden] when the computer started it.
  Future<void> start({bool startHidden = false}) async {
    try {
      await windowManager.ensureInitialized();
      // Below this the card, the tabs and the chat squeeze into each other.
      await windowManager.setMinimumSize(await _fitToScreen());
      windowManager.addListener(this);
      _ready = true;
      await _apply();
      settings.addListener(_onSettings);
      if (startHidden) {
        // Once the first frame is up, out of the way.
        Future.delayed(const Duration(seconds: 2), _putAway);
      }
    } on Object catch (e) {
      debugPrint('Window hooks unavailable: $e');
    }
    await syncLoginItem(settings.value.startMode).catchError((_) {});
  }

  void _onSettings() {
    final s = settings.value;
    if (s.keepRunning != _keepRunning) _apply().ignore();
    if (s.startMode != _loginItem) {
      syncLoginItem(s.startMode).ignore();
    }
  }

  Future<void> _apply() async {
    _keepRunning = settings.value.keepRunning;
    if (!_ready) return;
    // Closing the window always comes through [onWindowClose], so the model
    // is stopped and the chats closed before the app goes. Left to itself
    // the window closed at once, and the app with it, mid-way.
    await windowManager.setPreventClose(true);
    if (_keepRunning) {
      _tray ??= Tray.forPlatform(
        onOpen: () => showWindow().ignore(),
        onQuit: () => quit().ignore(),
      );
      _inTray = await _tray?.show() ?? false;
    } else {
      await _tray?.hide();
      _inTray = false;
    }
  }

  /// Out of the way: into the tray, or down to the taskbar without one.
  Future<void> _putAway() async {
    if (_inTray) {
      await windowManager.hide();
    } else {
      await windowManager.minimize();
    }
  }

  /// Whether the window has the keyboard focus, so a notification would
  /// only repeat what is on screen.
  Future<bool> windowFocused() async {
    if (!_ready) return false;
    try {
      return await windowManager.isVisible() &&
          await windowManager.isFocused() &&
          !await windowManager.isMinimized();
    } on Object {
      return false;
    }
  }

  /// Brings the window back, e.g. for an approval.
  Future<void> showWindow() async {
    if (!_ready || _quitting) return;
    if (!await windowManager.isVisible()) await windowManager.show();
    if (await windowManager.isMinimized()) await windowManager.restore();
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  void onWindowClose() async {
    if (_keepRunning) {
      await _putAway();
      return;
    }
    await quit();
  }

  /// The most [beforeQuit] may take: a model or a phone that doesn't let go
  /// never keeps VoxCordis from quitting.
  static const quitLimit = Duration(seconds: 15);

  bool _quitting = false;

  /// Really closes VoxCordis, also with "Close to the system tray" on. The
  /// window and the tray icon go at once; the model, the phone link and the
  /// chats are closed after that.
  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    // First, so opening VoxCordis again from now on waits for this copy to
    // go rather than bringing back its window.
    await QuitSignal.send();
    if (_ready) await windowManager.hide().catchError((_) {});
    await _tray?.hide().catchError((_) {});
    await beforeQuit().timeout(quitLimit, onTimeout: () {}).catchError((_) {});
    if (_ready) {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } else {
      exit(0);
    }
  }

  StartMode? _loginItem;

  /// The command that starts this copy of VoxCordis: the AppImage itself
  /// when it runs from one (the binary inside lives in a temporary mount).
  static String get launchCommand =>
      Platform.environment['APPIMAGE'] ?? Platform.resolvedExecutable;

  static String get _linuxAutostart => p.join(
    Platform.environment['XDG_CONFIG_HOME'] ?? p.join(homeDir, '.config'),
    'autostart',
    'com.nucume.voxcordis.desktop',
  );

  /// Adds or removes VoxCordis from what starts when the human logs in, with
  /// the window put away ([StartMode.minimized]) or showing.
  Future<void> syncLoginItem(StartMode mode) async {
    _loginItem = mode;
    if (Platform.isLinux) await _dropOldAutostart();
    final on = mode != StartMode.off;
    final hidden = mode == StartMode.minimized;
    if (Platform.isLinux) {
      final file = File(_linuxAutostart);
      if (on) {
        await file.parent.create(recursive: true);
        await file.writeAsString(
          linuxAutostartEntry(launchCommand, hidden: hidden),
        );
      } else if (await file.exists()) {
        await file.delete();
      }
    } else if (Platform.isWindows) {
      await WindowsNative.setLoginItem(
        !on
            ? null
            : hidden
            ? '"$launchCommand" $startHiddenArg'
            : '"$launchCommand"',
      );
    }
  }

  /// Before the program became voxcordisai the entry was named after the
  /// old app id; the new one replaces it.
  Future<void> _dropOldAutostart() async {
    try {
      final old = File(
        p.join(
          File(_linuxAutostart).parent.path,
          'com.nucume.companion.desktop',
        ),
      );
      if (await old.exists()) await old.delete();
    } on FileSystemException {
      // Leave it.
    }
  }

  /// [command] quoted for a .desktop file's Exec line, as the spec asks.
  static String quoteExec(String command) =>
      '"${command.replaceAll(r'\', r'\\\\').replaceAll('"', r'\"').replaceAll(r'$', r'\$').replaceAll('`', r'\`')}"';

  /// The autostart .desktop file for [command], quoted as the spec asks.
  static String linuxAutostartEntry(String command, {bool hidden = true}) {
    final quoted = quoteExec(command);
    return '[Desktop Entry]\n'
        'Type=Application\n'
        'Name=VoxCordis\n'
        'Comment=Keeps your companion\'s reminders running\n'
        'Exec=$quoted${hidden ? ' $startHiddenArg' : ''}\n'
        'Icon=com.nucume.voxcordis\n'
        'X-GNOME-Autostart-enabled=true\n'
        'Terminal=false\n';
  }
}
