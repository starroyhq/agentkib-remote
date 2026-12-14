import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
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
// _FrameVisibilityObserver._registered == false on the first MotionVisibility
// mount.
void main() {
  testWidgets(
    'first StatusMark mounted in offscreen ListView cacheExtent stops clock with zero ticks and resumes when scrolled in',
    (tester) async {
      final scroll = ScrollController();
      final showRing = ValueNotifier<bool>(false);
      addTearDown(scroll.dispose);
      addTearDown(showRing.dispose);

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
                children: [
                  const SizedBox(height: 220),
                  SizedBox(
                    height: 44,
                    child: ValueListenableBuilder<bool>(
                      valueListenable: showRing,
                      builder: (_, visible, _) => visible
                          ? const Center(child: StatusTag(AppStatus.running))
                          : const SizedBox.shrink(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      var phaseTicks = 0;
      void onPhase() => phaseTicks++;
      StatusMarkClock.phase.addListener(onPhase);
      addTearDown(() => StatusMarkClock.phase.removeListener(onPhase));

      // Insert the process's first running ring directly inside offscreen
      // cacheExtent (center y=242 in 120px viewport) without scrolling.
      showRing.value = true;
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      // Advance 3 seconds without forcing extra frames: at most one cleanup
      // frame, zero phase ticks, and no lingering scheduled frame.
      final drawn = await _advanceAndDrawScheduledFrames(tester, steps: 300);
      expect(drawn, lessThanOrEqualTo(1));
      expect(phaseTicks, 0);
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);

      // Scroll the cached row into view: shared clock resumes at 12 fps.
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
