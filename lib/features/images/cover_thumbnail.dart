import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// A picture file decoded small enough to fill a square tile of [side]
/// pixels (BoxFit.cover): its shorter side becomes [side], whatever its
/// shape, so a wide picture is as sharp as a tall one. Smaller pictures are
/// left as they are.
///
/// ResizeImage can only fit a picture inside a box, which leaves a wide
/// picture blurry once it is cropped to fill a square.
@immutable
class CoverThumbnail extends FileImage {
  const CoverThumbnail(super.file, this.side);

  /// Pixels the shorter side is decoded at.
  final int side;

  /// The size a [width]×[height] picture is decoded at.
  static ui.TargetImageSize sizeFor(int width, int height, int side) {
    final shorter = math.min(width, height);
    if (shorter <= side) return const ui.TargetImageSize();
    final scale = side / shorter;
    return ui.TargetImageSize(
      width: math.max(1, (width * scale).round()),
      height: math.max(1, (height * scale).round()),
    );
  }

  @override
  ImageStreamCompleter loadImage(FileImage key, ImageDecoderCallback decode) =>
      super.loadImage(
        key,
        (buffer, {getTargetSize}) => decode(
          buffer,
          getTargetSize: (width, height) => sizeFor(width, height, side),
        ),
      );

  @override
  bool operator ==(Object other) =>
      other is CoverThumbnail &&
      other.file.path == file.path &&
      other.side == side;

  @override
  int get hashCode => Object.hash(file.path, side);

  @override
  String toString() => 'CoverThumbnail("${file.path}", $side)';
}
