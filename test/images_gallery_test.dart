import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion/features/images/cover_thumbnail.dart';
import 'package:companion/features/images/images_screen.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('thumbnails fill a tile: the shorter side is decoded at the tile '
      'size, whatever the shape', () {
    final tall = CoverThumbnail.sizeFor(1024, 1536, 256);
    expect((tall.width, tall.height), (256, 384));
    final wide = CoverThumbnail.sizeFor(1536, 1024, 256);
    expect((wide.width, wide.height), (384, 256));
    final small = CoverThumbnail.sizeFor(200, 120, 256);
    expect((small.width, small.height), (null, null), reason: 'left as is');
  });

  test('a thumbnail is as wide as a tile at the display scale, in steps', () {
    expect(thumbnailSide(1), 256);
    expect(thumbnailSide(1.25), 320);
    expect(thumbnailSide(2), 448);
  });

  test('thumbnails of one file at two sizes are two pictures', () {
    final f = File('/x/a.png');
    expect(CoverThumbnail(f, 256), CoverThumbnail(File('/x/a.png'), 256));
    expect(CoverThumbnail(f, 256), isNot(CoverThumbnail(f, 448)));
    expect(CoverThumbnail(f, 256), isNot(FileImage(f)));
  });

  testWidgets('decodes a wide picture with its shorter side at the size', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('thumb');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File(p.join(dir.path, 'wide.png'))
      ..writeAsBytesSync(
        Uint8List.fromList(img.encodePng(img.Image(width: 900, height: 600))),
      );
    final image = await tester.runAsync(() async {
      final stream = CoverThumbnail(
        file,
        256,
      ).resolve(ImageConfiguration.empty);
      final done = Completer<ImageInfo>();
      stream.addListener(ImageStreamListener((i, _) => done.complete(i)));
      return done.future;
    });
    expect((image!.image.width, image.image.height), (384, 256));
  });

  test('lists the gallery newest first, pictures and clips only', () async {
    final root = Directory.systemTemp.createTempSync('gallery');
    addTearDown(() => root.deleteSync(recursive: true));
    final images = Directory(p.join(root.path, 'images'))..createSync();
    final base = DateTime(2026, 12, 13, 10);
    for (final (name, minutes) in [
      ('old.png', 0),
      ('new.JPG', 30),
      ('middle.webp', 10),
      ('clip.mp4', 20),
      ('notes.txt', 40),
    ]) {
      File(p.join(images.path, name))
        ..writeAsStringSync('x')
        ..setLastModifiedSync(base.add(Duration(minutes: minutes)));
    }
    Directory(p.join(images.path, 'folder.png')).createSync();
    final files = await listGallery(root.path);
    expect(
      [for (final f in files) p.basename(f.path)],
      ['new.JPG', 'clip.mp4', 'middle.webp', 'old.png'],
    );
    expect(await listGallery(null), isEmpty);
    expect(await listGallery(p.join(root.path, 'missing')), isEmpty);
  });
}
