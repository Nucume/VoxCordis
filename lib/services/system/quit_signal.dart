import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Tells the runner that VoxCordis is quitting, before anything is closed.
///
/// A second launch while the app quits (closing the model and the chats
/// takes a few seconds) used to hand over to this copy and bring back its
/// window: a window with nothing left behind it, drawn as an outline or not
/// answering. Told in time, the runner instead lets the new launch wait
/// until this copy has gone and then start afresh (Linux: my_application.cc,
/// Windows: main.cpp).
abstract final class QuitSignal {
  static const _window = MethodChannel('voxcordis/window');

  static bool _sent = false;

  /// Whether [send] ran.
  static bool get sent => _sent;

  static Future<void> send() async {
    if (_sent) return;
    _sent = true;
    if (!Platform.isLinux && !Platform.isWindows) return;
    try {
      await _window
          .invokeMethod<void>('quitting')
          .timeout(const Duration(seconds: 1));
    } on Object catch (e) {
      // An older runner, or none (tests): quitting goes on all the same.
      debugPrint('Quit signal not sent: $e');
    }
  }
}
