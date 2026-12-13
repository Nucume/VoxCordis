import 'package:companion/widgets/calm_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget host(Widget child, {bool tickers = true}) => MaterialApp(
    home: Scaffold(
      body: TickerMode(
        enabled: tickers,
        child: Center(child: SizedBox(width: 200, child: child)),
      ),
    ),
  );

  /// Frames asked for over one second of fake time, checked every 16 ms
  /// like a 60 Hz screen.
  Future<int> framesInOneSecond(WidgetTester tester) async {
    // Whatever the first build left to do.
    await tester.pump();
    var frames = 0;
    for (var i = 0; i < 60; i++) {
      await tester.binding.delayed(const Duration(microseconds: 16667));
      if (tester.binding.hasScheduledFrame) {
        frames++;
        await tester.pump();
      }
    }
    return frames;
  }

  for (final (name, widget) in [
    ('spinner', const CalmSpinner()),
    ('bar', const CalmBar()),
  ]) {
    testWidgets('the $name moves a dozen times a second, not on every '
        'refresh', (tester) async {
      await tester.pumpWidget(host(widget));
      final before = tester
          .widget<CustomPaint>(
            find.descendant(
              of: find.byWidget(widget),
              matching: find.byType(CustomPaint),
            ),
          )
          .painter!;
      final frames = await framesInOneSecond(tester);
      expect(frames, inInclusiveRange(10, 13));
      final after = tester
          .widget<CustomPaint>(
            find.descendant(
              of: find.byWidget(widget),
              matching: find.byType(CustomPaint),
            ),
          )
          .painter!;
      expect(after.shouldRepaint(before), isTrue);
    });

    testWidgets('the $name holds still where tickers are off', (tester) async {
      await tester.pumpWidget(host(widget, tickers: false));
      expect(await framesInOneSecond(tester), 0);
    });
  }

  testWidgets('with a value they show the stock, still indicators', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        const Column(children: [CalmSpinner(value: 0.3), CalmBar(value: 0.6)]),
      ),
    );
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.byType(CircularProgressIndicator),
          )
          .value,
      0.3,
    );
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.6,
    );
  });
}
