import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/baked_paint.dart';
import 'calm_progress.dart';

/// The bar every download uses: a thick accent gradient with a light sweep
/// over it, the percentage under it on the left and the time left on the
/// right. A null [progress] shows a slow slide, for when the size is not
/// known yet. Set [showText] false where the surrounding text already says
/// it (e.g. the status of a drawing).
class DownloadBar extends StatefulWidget {
  const DownloadBar({super.key, required this.progress, this.showText = true});

  final double? progress;
  final bool showText;

  @override
  State<DownloadBar> createState() => _DownloadBarState();
}

class _DownloadBarState extends State<DownloadBar> with CalmTicks {
  final _samples = <(int, double)>[]; // (ms, progress)
  final _clock = Stopwatch()..start();

  /// The fill and the light over it, drawn once: a gradient drawn afresh
  /// costs the graphics card several passes on every step of the sweep,
  /// and a download can run for many minutes.
  final _fill = PictureCache();
  final _shine = PictureCache();

  /// Seconds for the light (or, with no size yet, the bar) to go across.
  static const _period = 1.8;

  @override
  int get fps => 15;

  @override
  bool get ticking => !MediaQuery.disableAnimationsOf(context);

  @override
  void initState() {
    super.initState();
    _note();
  }

  @override
  void didUpdateWidget(DownloadBar old) {
    super.didUpdateWidget(old);
    _note();
  }

  @override
  void dispose() {
    _fill.dispose();
    _shine.dispose();
    super.dispose();
  }

  void _note() {
    final p = widget.progress;
    if (p == null) {
      _samples.clear();
      return;
    }
    final now = _clock.elapsedMilliseconds;
    // A smaller value means a new download started in the same bar.
    if (_samples.isNotEmpty && p < _samples.last.$2) _samples.clear();
    _samples.add((now, p));
    _samples.removeWhere((s) => now - s.$1 > 10000);
  }

  /// Time left from the speed over the last ten seconds, or null while there
  /// is too little to go on.
  Duration? get _left {
    final p = widget.progress;
    if (p == null || _samples.length < 2) return null;
    final first = _samples.first;
    final last = _samples.last;
    final ms = last.$1 - first.$1;
    final gained = last.$2 - first.$2;
    if (ms < 3000 || gained <= 0) return null;
    final seconds = (1 - p) * ms / gained / 1000;
    return Duration(seconds: seconds.ceil());
  }

  static String _span(Duration d) {
    final s = d.inSeconds;
    if (s < 60) return '$s s';
    if (s < 3600) return '${s ~/ 60} min ${s % 60} s';
    return '${s ~/ 3600} h ${(s % 3600) ~/ 60} min';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = context.palette;
    final p = widget.progress?.clamp(0.0, 1.0);
    final left = _left;
    final style = TextStyle(fontSize: 11.5, color: palette.textMuted);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 12,
          child: CustomPaint(
            painter: _BarPainter(
              value: p,
              phase: seconds / _period % 1,
              animate: ticking,
              accent: scheme.primary,
              track: scheme.onSurface.withValues(alpha: 0.12),
              fill: _fill,
              shine: _shine,
            ),
          ),
        ),
        if (widget.showText) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                p == null ? '…' : '${(p * 100).floor()}%',
                style: style.copyWith(
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const Spacer(),
              if (p != null && p < 1)
                Text(
                  left == null ? 'calculating…' : 'about ${_span(left)} left',
                  style: style,
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _BarPainter extends CustomPainter {
  _BarPainter({
    required this.value,
    required this.phase,
    required this.animate,
    required this.accent,
    required this.track,
    required this.fill,
    required this.shine,
  });

  final double? value;
  final double phase;
  final bool animate;
  final Color accent;
  final Color track;
  final PictureCache fill;
  final PictureCache shine;

  /// Both gradients run left to right only, so a small picture of each
  /// stretched to the rect looks the same.
  static const _baked = Size(96, 12);

  ui.Image _fillImage() => fill.picture(
    accent,
    _baked,
    (canvas, size) => canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          colors: [accent, _partner(accent)],
        ).createShader(Offset.zero & size),
    ),
    scale: 1,
  );

  ui.Image _shineImage() => shine.picture(
    'shine',
    _baked,
    (canvas, size) => canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          colors: [
            Colors.white.withValues(alpha: 0),
            Colors.white.withValues(alpha: 0.5),
            Colors.white.withValues(alpha: 0),
          ],
        ).createShader(Offset.zero & size),
    ),
    scale: 1,
  );

  /// The accent's slightly lighter, slightly warmer neighbour, so the fill
  /// is a gradient in every Colorway (Haru's red ends in a lighter red, not
  /// the dark grey of its glows).
  static Color _partner(Color c) {
    final h = HSLColor.fromColor(c);
    return h
        .withHue((h.hue + 24) % 360)
        .withLightness(min(0.85, h.lightness + 0.08))
        .toColor();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    final full = RRect.fromRectAndRadius(Offset.zero & size, r);
    canvas.drawRRect(full, Paint()..color = track);

    final double left;
    final double right;
    if (value == null) {
      // Unknown size: a third of the bar slides back and forth.
      final t = Curves.easeInOut.transform(
        phase < 0.5 ? phase * 2 : (1 - phase) * 2,
      );
      left = (size.width * 0.65) * t;
      right = left + size.width * 0.35;
    } else {
      left = 0;
      right = max(size.height, size.width * value!);
    }
    final filled = Rect.fromLTRB(left, 0, min(right, size.width), size.height);
    canvas.save();
    canvas.clipRRect(full);
    final fillShape = RRect.fromRectAndRadius(filled, r);
    canvas.clipRRect(fillShape);
    PictureCache.draw(canvas, _fillImage(), filled);
    if (animate) {
      final w = max(40.0, filled.width * 0.5);
      final x = filled.left - w + (filled.width + w) * phase;
      PictureCache.draw(
        canvas,
        _shineImage(),
        Rect.fromLTWH(x, 0, w, size.height),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BarPainter o) =>
      o.value != value ||
      o.phase != phase ||
      o.accent != accent ||
      o.track != track ||
      o.animate != animate;
}
