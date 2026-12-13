import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// A picture of something soft (colour gradients and glows) made once and
/// shown again on every frame, until its look or its size changes.
///
/// The graphics engine draws a gradient with several passes of its own on
/// every frame, and every keystroke, caret blink or streamed word redraws
/// the whole window. With the background glows, the panels' sheen and the
/// portrait's rim that was most of the work of each frame, competing with
/// a local model for the graphics card. A picture is one quick copy.
///
/// Gradients have no fine detail, so the picture is made at a fraction of
/// the size and stretched smoothly.
class PictureCache {
  ui.Image? _image;
  Object? _look;
  Size? _size;

  /// The picture of [look] at [size], made with [paint] when either
  /// changed. [paint] draws in [size]'s coordinates.
  ui.Image picture(
    Object look,
    Size size,
    void Function(Canvas canvas, Size size) paint, {
    double scale = 0.25,
  }) {
    final image = _image;
    if (image != null && _look == look && _size == size) return image;
    final w = _pixels(size.width, scale);
    final h = _pixels(size.height, scale);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(w / size.width, h / size.height);
    paint(canvas, size);
    final pic = recorder.endRecording();
    final made = pic.toImageSync(w, h);
    pic.dispose();
    _image?.dispose();
    _image = made;
    _look = look;
    _size = size;
    return made;
  }

  /// Small boxes keep their own size; big ones go down to [scale], but
  /// never under 48 pixels across.
  static int _pixels(double side, double scale) {
    if (side <= 48) return math.max(1, side.ceil());
    return math.max(48, (side * scale).ceil());
  }

  /// Draws [image] over [rect], stretched smoothly.
  static void draw(Canvas canvas, ui.Image image, Rect rect, [Paint? paint]) {
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      rect,
      (paint ?? Paint())..filterQuality = FilterQuality.medium,
    );
  }

  void dispose() {
    _image?.dispose();
    _image = null;
    _look = null;
    _size = null;
  }
}

/// A [BoxDecoration] whose gradient is drawn from a [PictureCache]: use it
/// wherever a gradient stays on screen. Looks the same as [box].
@immutable
class BakedDecoration extends Decoration {
  const BakedDecoration(this.box, {this.scale = 0.25, this.stretch});

  final BoxDecoration box;

  /// How finely the gradient is drawn, as a part of the box's size.
  final double scale;

  /// Draws the gradient once at this size and stretches it to whatever
  /// size the box has, for a box that grows or shrinks on every frame of
  /// an animation (it would be drawn afresh each frame otherwise). Fine
  /// for soft gradients; null draws it at the box's own size.
  final Size? stretch;

  @override
  EdgeInsetsGeometry get padding => box.padding;

  @override
  bool get isComplex => box.isComplex;

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) =>
      box.getClipPath(rect, textDirection);

  @override
  bool hitTest(Size size, Offset position, {TextDirection? textDirection}) =>
      box.hitTest(size, position, textDirection: textDirection);

  @override
  BakedDecoration? lerpFrom(Decoration? a, double t) => switch (a) {
    null => BakedDecoration(
      BoxDecoration.lerp(null, box, t)!,
      scale: scale,
      stretch: stretch,
    ),
    BakedDecoration(:final box) => BakedDecoration(
      BoxDecoration.lerp(box, this.box, t)!,
      scale: scale,
      stretch: stretch,
    ),
    BoxDecoration() => BakedDecoration(
      BoxDecoration.lerp(a, box, t)!,
      scale: scale,
      stretch: stretch,
    ),
    _ => null,
  };

  @override
  BakedDecoration? lerpTo(Decoration? b, double t) => switch (b) {
    null => BakedDecoration(
      BoxDecoration.lerp(box, null, t)!,
      scale: scale,
      stretch: stretch,
    ),
    BakedDecoration(:final box) => BakedDecoration(
      BoxDecoration.lerp(this.box, box, t)!,
      scale: scale,
      stretch: stretch,
    ),
    BoxDecoration() => BakedDecoration(
      BoxDecoration.lerp(box, b, t)!,
      scale: scale,
      stretch: stretch,
    ),
    _ => null,
  };

  @override
  bool operator ==(Object other) =>
      other is BakedDecoration &&
      other.box == box &&
      other.scale == scale &&
      other.stretch == stretch;

  @override
  int get hashCode => Object.hash(box, scale, stretch);

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _BakedPainter(this, onChanged);
}

class _BakedPainter extends BoxPainter {
  _BakedPainter(this._d, super.onChanged)
    : _plain = _d.box.gradient == null
          ? _d.box.createBoxPainter(onChanged)
          // Shadows, picture and border as usual; the fill comes from
          // [_cache] in between.
          : BoxDecoration(
              boxShadow: _d.box.boxShadow,
              borderRadius: _d.box.borderRadius,
              shape: _d.box.shape,
            ).createBoxPainter(onChanged),
      _image = _d.box.image == null || _d.box.gradient == null
          ? null
          : BoxDecoration(
              image: _d.box.image,
              borderRadius: _d.box.borderRadius,
              shape: _d.box.shape,
            ).createBoxPainter(onChanged);

  final BakedDecoration _d;
  final BoxPainter _plain;
  final BoxPainter? _image;
  final _cache = PictureCache();

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    _plain.paint(canvas, offset, configuration);
    final box = _d.box;
    final gradient = box.gradient;
    final size = configuration.size;
    if (gradient == null || size == null || size.isEmpty) return;
    final dir = configuration.textDirection;
    final rect = offset & size;
    // Drawn the way BoxDecoration fills its background: the colour's
    // opacity applies to the gradient.
    // Only the fill's look counts: the corners and border are drawn
    // separately, so a box changing only those keeps its picture.
    final look = (box.gradient, box.color, dir);
    final image = _cache.picture(look, _d.stretch ?? size, (c, s) {
      final fill = Paint()
        ..shader = gradient.createShader(Offset.zero & s, textDirection: dir);
      if (box.color != null) fill.color = box.color!;
      c.drawRect(Offset.zero & s, fill);
    }, scale: _d.scale);
    canvas.save();
    switch (box.shape) {
      case BoxShape.circle:
        canvas.clipPath(Path()..addOval(rect));
      case BoxShape.rectangle:
        final radius = box.borderRadius?.resolve(dir);
        if (radius == null || radius == BorderRadius.zero) {
          canvas.clipRect(rect);
        } else {
          canvas.clipRRect(radius.toRRect(rect));
        }
    }
    final paint = Paint();
    if (box.backgroundBlendMode != null) {
      paint.blendMode = box.backgroundBlendMode!;
    }
    PictureCache.draw(canvas, image, rect, paint);
    canvas.restore();
    _image?.paint(canvas, offset, configuration);
    box.border?.paint(
      canvas,
      rect,
      shape: box.shape,
      borderRadius: box.borderRadius?.resolve(dir),
      textDirection: dir,
    );
  }

  @override
  void dispose() {
    _plain.dispose();
    _image?.dispose();
    _cache.dispose();
    super.dispose();
  }
}

/// Fills its box with [paint], drawn once into a picture and shown again
/// until [look] or the size changes (see [PictureCache]).
class BakedPaint extends StatefulWidget {
  const BakedPaint({
    super.key,
    required this.look,
    required this.paint,
    this.scale = 0.25,
    this.child,
  });

  /// Equal for the same picture.
  final Object look;
  final void Function(Canvas canvas, Size size) paint;
  final double scale;
  final Widget? child;

  @override
  State<BakedPaint> createState() => _BakedPaintState();
}

class _BakedPaintState extends State<BakedPaint> {
  final _cache = PictureCache();

  @override
  void dispose() {
    _cache.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _CachedPainter(widget, _cache),
    child: widget.child ?? const SizedBox.expand(),
  );
}

class _CachedPainter extends CustomPainter {
  _CachedPainter(this.w, this.cache);

  final BakedPaint w;
  final PictureCache cache;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final image = cache.picture(w.look, size, w.paint, scale: w.scale);
    PictureCache.draw(canvas, image, Offset.zero & size);
  }

  @override
  bool shouldRepaint(_CachedPainter old) => old.w.look != w.look;
}
