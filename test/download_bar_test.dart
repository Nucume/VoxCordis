import 'package:companion/theme/app_theme.dart';
import 'package:companion/widgets/download_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget host(double? progress, {bool showText = true}) => MaterialApp(
    theme: ThemeData(extensions: [AppPalette.dark]),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 200,
          child: DownloadBar(progress: progress, showText: showText),
        ),
      ),
    ),
  );

  testWidgets('shows the percentage and waits before guessing a time', (
    tester,
  ) async {
    await tester.pumpWidget(host(0.42));
    expect(find.text('42%'), findsOneWidget);
    expect(find.text('calculating…'), findsOneWidget);
  });

  testWidgets('an unknown size shows dots and no time', (tester) async {
    await tester.pumpWidget(host(null));
    expect(find.text('…'), findsOneWidget);
    expect(find.textContaining('left'), findsNothing);
  });

  testWidgets('showText false draws just the bar', (tester) async {
    await tester.pumpWidget(host(0.5, showText: false));
    expect(find.text('50%'), findsNothing);
  });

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

  testWidgets('the light moves about 15 times a second, not on every '
      'refresh', (tester) async {
    await tester.pumpWidget(host(0.5));
    expect(await framesInOneSecond(tester), inInclusiveRange(13, 16));
  });

  testWidgets('holds still with animations turned off', (tester) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: host(null),
      ),
    );
    expect(await framesInOneSecond(tester), 0);
  });
}
