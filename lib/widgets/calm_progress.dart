import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Rebuilds [fps] times a second while tickers are on here (the route is
/// showing, the widget isn't offstage), for small looping animations.
///
/// An AnimationController asks for a frame on every refresh of the screen,
/// 60 or more a second, and every frame draws the whole window again. For
/// a spinner or pulsing dots a dozen steps a second look the same and cost
/// a fifth as much, which matters with a weak graphics card or one busy
/// with a model.
mixin CalmTicks<T extends StatefulWidget> on State<T> {
  Timer? _timer;
  final _clock = Stopwatch();

  int get fps => 12;

  /// Whether to move at all; checked when the widget's dependencies
  /// change (e.g. "reduce motion" in [MediaQuery]).
  bool get ticking => true;

  /// Seconds the loop has been running.
  double get seconds => _clock.elapsedMicroseconds / 1e6;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final on = TickerMode.valuesOf(context).enabled && ticking;
    if (on && _timer == null) {
      _clock.start();
      _timer = Timer.periodic(
        Duration(microseconds: 1000000 ~/ fps),
        (_) => setState(() {}),
      );
    } else if (!on && _timer != null) {
      _timer!.cancel();
      _timer = null;
      _clock.stop();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// A [CircularProgressIndicator] that turns in [CalmTicks] steps instead
/// of on every frame. With [value] it shows that much done and holds still.
class CalmSpinner extends StatelessWidget {
  const CalmSpinner({super.key, this.value, this.strokeWidth = 4, this.color});

  final double? value;
  final double strokeWidth;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    if (value != null) {
      return CircularProgressIndicator(
        value: value,
        strokeWidth: strokeWidth,
        color: color,
      );
    }
    return _Turning(
      strokeWidth: strokeWidth,
      color: color ?? Theme.of(context).colorScheme.primary,
    );
  }
}

class _Turning extends StatefulWidget {
  const _Turning({required this.strokeWidth, required this.color});

  final double strokeWidth;
  final Color color;

  @override
  State<_Turning> createState() => _TurningState();
}

class _TurningState extends State<_Turning> with CalmTicks {
  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Working',
    child: ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      child: CustomPaint(
        painter: _ArcPainter(
          turn: seconds / _ArcPainter.period,
          strokeWidth: widget.strokeWidth,
          color: widget.color,
        ),
      ),
    ),
  );
}

class _ArcPainter extends CustomPainter {
  _ArcPainter({
    required this.turn,
    required this.strokeWidth,
    required this.color,
  });

  /// Seconds for one turn: slow enough that a step at [CalmTicks.fps] is
  /// a small one.
  static const period = 1.5;

  /// Turns so far.
  final double turn;
  final double strokeWidth;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final inset = strokeWidth / 2;
    final rect = Rect.fromLTWH(
      inset,
      inset,
      size.width - strokeWidth,
      size.height - strokeWidth,
    );
    // The arc grows and shrinks as it goes round, like the stock one.
    final sweep = math.pi * (0.9 + 0.6 * math.sin(turn * math.pi));
    canvas.drawArc(
      rect,
      turn * 2 * math.pi - math.pi / 2,
      sweep,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_ArcPainter old) =>
      old.turn != turn || old.color != color || old.strokeWidth != strokeWidth;
}

/// A [LinearProgressIndicator] that slides in [CalmTicks] steps instead of
/// on every frame. With [value] it shows that much done and holds still.
class CalmBar extends StatelessWidget {
  const CalmBar({super.key, this.value, this.borderRadius});

  final double? value;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    if (value != null) {
      return LinearProgressIndicator(value: value, borderRadius: borderRadius);
    }
    return _Sliding(borderRadius: borderRadius);
  }
}

class _Sliding extends StatefulWidget {
  const _Sliding({this.borderRadius});

  final BorderRadius? borderRadius;

  @override
  State<_Sliding> createState() => _SlidingState();
}

class _SlidingState extends State<_Sliding> with CalmTicks {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: 'Working',
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: double.infinity,
          minHeight: 4,
        ),
        child: CustomPaint(
          painter: _SlidePainter(
            phase: (seconds / _SlidePainter.period) % 1,
            color: scheme.primary,
            track: scheme.secondaryContainer,
            radius: widget.borderRadius ?? BorderRadius.zero,
          ),
        ),
      ),
    );
  }
}

class _SlidePainter extends CustomPainter {
  _SlidePainter({
    required this.phase,
    required this.color,
    required this.track,
    required this.radius,
  });

  /// Seconds for one pass from left to right.
  static const period = 1.8;

  final double phase;
  final Color color;
  final Color track;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final whole = Offset.zero & size;
    canvas.save();
    canvas.clipRRect(radius.toRRect(whole));
    canvas.drawRect(whole, Paint()..color = track);
    // A piece a third as long crosses from just off the left to just off
    // the right, quicker in the middle.
    final t = Curves.easeInOut.transform(phase);
    final w = size.width / 3;
    final left = -w + (size.width + w) * t;
    canvas.drawRRect(
      radius.toRRect(Rect.fromLTWH(left, 0, w, size.height)),
      Paint()..color = color,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SlidePainter old) =>
      old.phase != phase ||
      old.color != color ||
      old.track != track ||
      old.radius != radius;
}
