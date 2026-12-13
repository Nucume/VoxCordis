import 'package:companion/theme/baked_paint.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a picture is made once per look and size', () {
    final cache = PictureCache();
    var made = 0;
    void paint(Canvas c, Size s) {
      made++;
      c.drawRect(Offset.zero & s, Paint()..color = const Color(0xFF336699));
    }

    final a = cache.picture('glow', const Size(800, 600), paint);
    final again = cache.picture('glow', const Size(800, 600), paint);
    expect(identical(a, again), isTrue);
    expect(made, 1);
    // A quarter of the size, never under 48 pixels; small boxes keep theirs.
    expect((a.width, a.height), (200, 150));
    final wider = cache.picture('glow', const Size(1000, 600), paint);
    expect(made, 2);
    expect(wider.width, 250);
    cache.picture('other', const Size(1000, 600), paint);
    expect(made, 3);
    final small = cache.picture('other', const Size(40, 120), paint);
    expect((small.width, small.height), (40, 48));
    cache.dispose();
  });

  test('BakedDecoration compares and blends like its BoxDecoration', () {
    const a = BakedDecoration(
      BoxDecoration(
        gradient: LinearGradient(colors: [Colors.red, Colors.blue]),
      ),
    );
    const same = BakedDecoration(
      BoxDecoration(
        gradient: LinearGradient(colors: [Colors.red, Colors.blue]),
      ),
    );
    const b = BakedDecoration(
      BoxDecoration(
        gradient: LinearGradient(colors: [Colors.green, Colors.blue]),
      ),
    );
    expect(a, same);
    expect(a.hashCode, same.hashCode);
    expect(a == b, isFalse);
    final mid = Decoration.lerp(a, b, 0.5)! as BakedDecoration;
    expect(
      (mid.box.gradient! as LinearGradient).colors.first,
      Color.lerp(Colors.red, Colors.green, 0.5),
    );
  });

  testWidgets('a baked panel paints and keeps its picture across rebuilds', (
    tester,
  ) async {
    Widget panel(Color c) => Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          width: 300,
          height: 200,
          child: DecoratedBox(
            decoration: BakedDecoration(
              BoxDecoration(
                color: const Color(0xD91B1727),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: Colors.white24),
                boxShadow: const [BoxShadow(blurRadius: 8)],
                gradient: LinearGradient(colors: [c, Colors.transparent]),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(panel(Colors.white));
    final box = tester.renderObject<RenderDecoratedBox>(
      find.byType(DecoratedBox),
    );
    final decoration = box.decoration;
    await tester.pumpWidget(panel(Colors.white));
    expect(identical(box.decoration, decoration), isTrue);
    await tester.pumpWidget(panel(Colors.pink));
    expect(tester.takeException(), isNull);
  });
}
