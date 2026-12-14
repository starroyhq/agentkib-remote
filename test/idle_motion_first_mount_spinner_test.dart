import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ui_harness.dart';

Future<int> _advanceAndDrawScheduledFrames(
  WidgetTester tester, {
  required int steps,
  Duration step = const Duration(milliseconds: 10),
}) async {
  var drawn = 0;
  for (var i = 0; i < steps; i++) {
    await tester.binding.delayed(step);
    if (SchedulerBinding.instance.hasScheduledFrame) {
      drawn++;
      await tester.pump();
    }
  }
  return drawn;
}

// Dedicated standalone test file so the Dart test isolate starts cold with
// _FrameVisibilityObserver._registered == false when DelayedSpinner mounts its
// first AppActivityIndicator after the 300ms threshold inside cacheExtent.
void main() {
  testWidgets(
    'first DelayedSpinner appearing in offscreen ListView cacheExtent stops clock with zero ticks and resumes when scrolled in',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('en'),
          supportedLocales: appLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (_, page) => LiquidGlassTheme(
            data: const LiquidGlassThemeData(reduceMotion: false),
            child: page!,
          ),
          home: Scaffold(
            body: SizedBox(
              height: 120,
              child: ListView(
                controller: scroll,
                cacheExtent: 500,
                children: const [
                  SizedBox(height: 220),
                  SizedBox(height: 44, child: DelayedSpinner()),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      var phaseTicks = 0;
      void onPhase() => phaseTicks++;
      StatusMarkClock.phase.addListener(onPhase);
      addTearDown(() => StatusMarkClock.phase.removeListener(onPhase));

      // Wait for DelayedSpinner's 300ms threshold to mount AppActivityIndicator
      // directly inside offscreen cacheExtent without scrolling.
      await tester.pump(const Duration(milliseconds: 300));
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      final drawn = await _advanceAndDrawScheduledFrames(tester, steps: 300);
      expect(drawn, lessThanOrEqualTo(1));
      expect(phaseTicks, 0);
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);

      // Scroll the cached row into view: spinner resumes at 12 fps.
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 1);
      expect(StatusMarkClock.isRunning, isTrue);

      final visibleDrawn = await _advanceAndDrawScheduledFrames(
        tester,
        steps: 100,
      );
      expect(phaseTicks, 12);
      expect(visibleDrawn, 12);
    },
  );
}
