import 'dart:async';
import 'dart:math' as math;

import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_status.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/activity_indicator.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/editor_popup.dart';
import 'package:agentkib_remote/ui/motion_visibility.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:agentkib_remote/ui/toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';
import 'support/ui_harness.dart';

class _KeepAliveBox extends StatefulWidget {
  const _KeepAliveBox({required this.child});
  final Widget child;

  @override
  State<_KeepAliveBox> createState() => _KeepAliveBoxState();
}

class _KeepAliveBoxState extends State<_KeepAliveBox>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class _ArcSpyCanvas extends Fake implements Canvas {
  final startAngles = <double>[];
  final sweepAngles = <double>[];

  @override
  void drawArc(
    Rect rect,
    double startAngle,
    double sweepAngle,
    bool useCenter,
    Paint paint,
  ) {
    startAngles.add(startAngle);
    sweepAngles.add(sweepAngle);
  }
}

class _SpokeSpyCanvas extends Fake implements Canvas {
  final spokeAlphas = <double>[];

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {
    spokeAlphas.add(paint.color.a);
  }
}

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

Widget _wrapGlass(
  Widget child, {
  bool reduceMotion = false,
  bool disableAnimations = false,
}) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  locale: const Locale('en'),
  supportedLocales: appLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  builder: (context, page) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(disableAnimations: disableAnimations),
    child: LiquidGlassTheme(
      data: LiquidGlassThemeData(reduceMotion: reduceMotion),
      child: page!,
    ),
  ),
  home: Scaffold(body: child),
);

void main() {
  testWidgets(
    'running StatusMark steps at real 12fps with 12 distinct painted arc angles and zero rebuilds',
    (tester) async {
      await pumpComponent(tester, const StatusTag(AppStatus.running));
      expect(find.byType(StatusMarkRing), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(StatusMarkRing),
          matching: find.byType(RepaintBoundary),
        ),
        findsOneWidget,
      );
      // Must NOT run a continuous VSYNC ticker (60-120 fps).
      expect(tester.hasRunningAnimations, isFalse);
      expect(StatusMarkClock.activeCount, 1);
      expect(StatusMarkClock.isRunning, isTrue);

      var rotationRebuilds = 0;
      final prev = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
        if (e.widget is RotationTransition ||
            e.widget is StatusMarkRing ||
            e.widget is StatusMark) {
          rotationRebuilds++;
        }
        prev?.call(e, builtOnce);
      };
      addTearDown(() => debugOnRebuildDirtyWidget = prev);

      final ringPaint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(StatusMarkRing),
          matching: find.byType(CustomPaint),
        ),
      );
      final painter = ringPaint.painter!;
      var ticks = 0;
      var painterRepaints = 0;
      final distinctAngles = <int>{};
      void captureAngle() {
        final spy = _ArcSpyCanvas();
        painter.paint(spy, const Size.square(18));
        expect(spy.startAngles, hasLength(1));
        expect(spy.sweepAngles.single, closeTo(math.pi * 1.5, 1e-6));
        distinctAngles.add((spy.startAngles.single * 1000).round());
      }

      void onTick() {
        ticks++;
        captureAngle();
      }

      void onPainterRepaint() => painterRepaints++;

      StatusMarkClock.phase.addListener(onTick);
      painter.addListener(onPainterRepaint);
      addTearDown(() {
        StatusMarkClock.phase.removeListener(onTick);
        painter.removeListener(onPainterRepaint);
      });

      // Fixed wall-clock stepping (100 x 10ms = 1000ms) independent of
      // StatusMarkClock constants: verifies exact 12 fps cadence, 12 painter
      // repaint notifications, 12 scheduled frames, and 12 painted angles.
      final drawn = await _advanceAndDrawScheduledFrames(tester, steps: 100);
      expect(ticks, 12);
      expect(painterRepaints, 12);
      expect(drawn, 12);
      expect(distinctAngles, hasLength(12));
      expect(rotationRebuilds, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
    },
  );

  testWidgets(
    'visible AppActivityIndicator steps at real 12fps with 12 distinct spoke phases and stops on reduceMotion',
    (tester) async {
      await tester.pumpWidget(
        _wrapGlass(
          const Center(child: AppActivityIndicator(size: 20, color: Colors.blue)),
        ),
      );
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
      expect(StatusMarkClock.activeCount, 1);
      expect(StatusMarkClock.isRunning, isTrue);
      expect(
        find.descendant(
          of: find.byType(AppActivityIndicator),
          matching: find.byType(RepaintBoundary),
        ),
        findsOneWidget,
      );

      final spinnerPaint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(AppActivityIndicator),
          matching: find.byType(CustomPaint),
        ),
      );
      final painter = spinnerPaint.painter!;
      var ticks = 0;
      var painterRepaints = 0;
      final brightestSpokes = <int>{};
      void onTick() {
        ticks++;
        final spy = _SpokeSpyCanvas();
        painter.paint(spy, const Size.square(20));
        expect(spy.spokeAlphas, hasLength(12));
        var bestIndex = 0;
        for (var i = 1; i < spy.spokeAlphas.length; i++) {
          if (spy.spokeAlphas[i] > spy.spokeAlphas[bestIndex]) {
            bestIndex = i;
          }
        }
        brightestSpokes.add(bestIndex);
      }

      void onPainterRepaint() => painterRepaints++;

      StatusMarkClock.phase.addListener(onTick);
      painter.addListener(onPainterRepaint);
      addTearDown(() {
        StatusMarkClock.phase.removeListener(onTick);
        painter.removeListener(onPainterRepaint);
      });

      final drawn = await _advanceAndDrawScheduledFrames(tester, steps: 100);
      expect(ticks, 12);
      expect(painterRepaints, 12);
      expect(drawn, 12);
      expect(brightestSpokes, hasLength(12));

      // Enabling reduceMotion freezes the spinner on static spokes with 0 ticks.
      await tester.pumpWidget(
        _wrapGlass(
          const Center(child: AppActivityIndicator(size: 20, color: Colors.blue)),
          reduceMotion: true,
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
      final pausedPaint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(AppActivityIndicator),
          matching: find.byType(CustomPaint),
        ),
      );
      final pausedSpy = _SpokeSpyCanvas();
      pausedPaint.painter!.paint(pausedSpy, const Size.square(20));
      expect(pausedSpy.spokeAlphas, hasLength(12));
      expect(pausedSpy.spokeAlphas.first, closeTo(0.65, 0.02));
      expect(pausedSpy.spokeAlphas.last, closeTo(0.16, 0.02));
    },
  );

  testWidgets(
    'multiple indicators share one clock and stop when app reduceMotion or system disableAnimations toggles',
    (tester) async {
      await tester.pumpWidget(
        _wrapGlass(
          const Column(
            children: [
              StatusTag(AppStatus.running),
              StatusTag(AppStatus.running),
              StatusTag(AppStatus.running),
              StatusTag(AppStatus.running),
              AppActivityIndicator(size: 20),
            ],
          ),
          reduceMotion: false,
          disableAnimations: false,
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 5);
      expect(StatusMarkClock.isRunning, isTrue);

      // App-level reduceMotion must stop the clock completely.
      await tester.pumpWidget(
        _wrapGlass(
          const Column(
            children: [
              StatusTag(AppStatus.running),
              StatusTag(AppStatus.running),
              StatusTag(AppStatus.running),
              StatusTag(AppStatus.running),
              AppActivityIndicator(size: 20),
            ],
          ),
          reduceMotion: true,
          disableAnimations: false,
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
      final frozen = StatusMarkClock.phase.value;
      await tester.pump(const Duration(seconds: 1));
      expect(StatusMarkClock.phase.value, frozen);

      // System-level MediaQuery.disableAnimations alone must also pause
      // MotionVisibility even when LiquidGlassTheme.reduceMotion is false.
      bool? observedActive;
      await tester.pumpWidget(
        _wrapGlass(
          MotionVisibility(
            builder: (_, active) {
              observedActive = active;
              return const StatusTag(AppStatus.running);
            },
          ),
          reduceMotion: false,
          disableAnimations: true,
        ),
      );
      await tester.pump();
      expect(observedActive, isFalse);
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
    },
  );

  testWidgets(
    'fast backgrounding (inactive -> hidden -> paused with zero frames) stops clock synchronously',
    (tester) async {
      await tester.pumpWidget(
        _wrapGlass(
          const Row(
            children: [
              StatusTag(AppStatus.running),
              AppActivityIndicator(size: 20),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);

      // Rapid iOS/Android background transition with NO intermediate pump().
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);

      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
      final phaseBefore = StatusMarkClock.phase.value;
      await tester.pump(const Duration(milliseconds: 500));
      expect(StatusMarkClock.phase.value, phaseBefore);
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      // Returning to foreground restores subscribers and shared clock.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);

      // TickerMode disabled also pauses both indicators.
      await tester.pumpWidget(
        _wrapGlass(
          const TickerMode(
            enabled: false,
            child: Row(
              children: [
                StatusTag(AppStatus.running),
                AppActivityIndicator(size: 20),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
    },
  );

  testWidgets(
    'offscreen KeepAlive StatusMark and AppActivityIndicator pause until scrolled back into view',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        _wrapGlass(
          ListView.builder(
            controller: scroll,
            itemCount: 41,
            itemBuilder: (context, index) => index == 40
                ? const _KeepAliveBox(
                    child: SizedBox(
                      height: 80,
                      child: Row(
                        children: [
                          StatusTag(AppStatus.running),
                          AppActivityIndicator(size: 20),
                        ],
                      ),
                    ),
                  )
                : SizedBox(height: 80, child: Text('Row $index')),
          ),
        ),
      );
      await tester.pump();
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);

      // Scroll to top: KeepAlive children remain mounted offscreen, clock stops.
      scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      expect(find.byType(StatusTag, skipOffstage: false), findsOneWidget);
      expect(
        find.byType(AppActivityIndicator, skipOffstage: false),
        findsOneWidget,
      );
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      // Scroll back down: resumes cleanly.
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);
    },
  );

  testWidgets(
    'SingleChildScrollView scroll jump pauses and resumes indicators via viewport bounds',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        _wrapGlass(
          SizedBox(
            height: 160,
            child: SingleChildScrollView(
              controller: scroll,
              child: const Column(
                children: [
                  SizedBox(
                    height: 60,
                    child: Row(
                      children: [
                        StatusTag(AppStatus.running),
                        AppActivityIndicator(size: 20),
                      ],
                    ),
                  ),
                  SizedBox(height: 900),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);

      scroll.jumpTo(650);
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);
    },
  );

  testWidgets(
    'layout growth pushing indicators out of SingleChildScrollView or ListView without scroll pauses and detaches offscreen repaint',
    (tester) async {
      final spacerHeight = ValueNotifier<double>(4);
      addTearDown(spacerHeight.dispose);
      const pushedRingKey = ValueKey('pushed-ring');

      await tester.pumpWidget(
        _wrapGlass(
          Column(
            children: [
              // Always-visible sibling keeps the shared clock running so we can
              // verify the offscreen indicator detaches its step listenable.
              const StatusTag(AppStatus.running),
              SizedBox(
                height: 120,
                child: SingleChildScrollView(
                  child: ValueListenableBuilder<double>(
                    valueListenable: spacerHeight,
                    builder: (_, height, child) => Column(
                      children: [
                        SizedBox(height: height),
                        child!,
                      ],
                    ),
                    child: const Row(
                      children: [
                        StatusTag(AppStatus.running, key: pushedRingKey),
                        AppActivityIndicator(size: 20),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 3);
      expect(
        tester
            .widget<StatusMarkRing>(
              find.descendant(
                of: find.byKey(pushedRingKey),
                matching: find.byType(StatusMarkRing),
              ),
            )
            .step,
        isNotNull,
      );

      // Push out of 120px viewport with zero scroll offset change.
      spacerHeight.value = 900;
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 1);
      expect(
        tester
            .widget<StatusMarkRing>(
              find.descendant(
                of: find.byKey(pushedRingKey),
                matching: find.byType(StatusMarkRing),
              ),
            )
            .step,
        isNull,
      );

      // Pull back into viewport without scroll offset change.
      spacerHeight.value = 4;
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 3);
      expect(
        tester
            .widget<StatusMarkRing>(
              find.descendant(
                of: find.byKey(pushedRingKey),
                matching: find.byType(StatusMarkRing),
              ),
            )
            .step,
        isNotNull,
      );

      // Repeat inside a ListView with KeepAlive (still scroll offset == 0).
      final listSpacer = ValueNotifier<double>(4);
      addTearDown(listSpacer.dispose);
      await tester.pumpWidget(
        _wrapGlass(
          SizedBox(
            height: 120,
            child: ListView(
              children: [
                ValueListenableBuilder<double>(
                  valueListenable: listSpacer,
                  builder: (_, height, _) => SizedBox(height: height),
                ),
                const _KeepAliveBox(
                  child: Row(
                    children: [
                      StatusTag(AppStatus.running),
                      AppActivityIndicator(size: 20),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);

      listSpacer.value = 900;
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      listSpacer.value = 4;
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);
    },
  );

  testWidgets(
    'indicators pause when covered by modal routes on same, nested Navigator, or GoRouter ShellRoute',
    (tester) async {
      // 1) Single Navigator + showDialog.
      late BuildContext singleContext;
      await tester.pumpWidget(
        _wrapGlass(
          Builder(
            builder: (context) {
              singleContext = context;
              return const Row(
                children: [
                  StatusTag(AppStatus.running),
                  AppActivityIndicator(size: 20),
                ],
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);

      unawaited(
        showDialog<void>(
          context: singleContext,
          builder: (_) => const AlertDialog(content: Text('Single modal')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Single modal'), findsOneWidget);
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      Navigator.of(singleContext).pop();
      await tester.pumpAndSettle();
      expect(StatusMarkClock.activeCount, 2);

      // 2) Plain nested Navigator covered by a root Navigator dialog.
      late BuildContext rootContext;
      await tester.pumpWidget(
        _wrapGlass(
          Builder(
            builder: (context) {
              rootContext = context;
              return Navigator(
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => const Center(
                    child: Row(
                      children: [
                        StatusTag(AppStatus.running),
                        AppActivityIndicator(size: 20),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);

      unawaited(
        showDialog<void>(
          context: rootContext,
          builder: (_) => const AlertDialog(content: Text('Root over nested')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Root over nested'), findsOneWidget);
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      Navigator.of(rootContext).pop();
      await tester.pumpAndSettle();
      expect(StatusMarkClock.activeCount, 2);

      // 3) GoRouter ShellRoute covered by root showEditorPopup.
      final rootKey = GlobalKey<NavigatorState>();
      final router = GoRouter(
        navigatorKey: rootKey,
        initialLocation: '/tab',
        routes: [
          ShellRoute(
            builder: (_, _, child) => Scaffold(body: child),
            routes: [
              GoRoute(
                path: '/tab',
                builder: (_, _) => const Center(
                  child: Row(
                    children: [
                      StatusTag(AppStatus.running),
                      AppActivityIndicator(size: 20),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        MaterialApp.router(
          theme: buildAppTheme(Brightness.light),
          locale: const Locale('en'),
          supportedLocales: appLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          routerConfig: router,
          builder: (context, page) => LiquidGlassTheme(
            data: const LiquidGlassThemeData(reduceMotion: false),
            child: page!,
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);

      unawaited(
        showEditorPopup<void>(
          rootKey.currentContext!,
          builder: (_) => const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Root editor popup'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Root editor popup'), findsOneWidget);
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      final phaseWhileCovered = StatusMarkClock.phase.value;
      await tester.pump(const Duration(milliseconds: 500));
      expect(StatusMarkClock.phase.value, phaseWhileCovered);

      rootKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);
    },
  );

  testWidgets(
    'StatusMark and AppActivityIndicator pause under MotionPauseScope (including nested scopes)',
    (tester) async {
      Widget buildTree({required bool outerPaused, required bool innerPaused}) =>
          _wrapGlass(
            MotionPauseScope(
              paused: outerPaused,
              child: MotionPauseScope(
                paused: innerPaused,
                child: const Column(
                  children: [
                    StatusTag(AppStatus.running),
                    AppActivityIndicator(size: 20),
                  ],
                ),
              ),
            ),
          );

      await tester.pumpWidget(buildTree(outerPaused: false, innerPaused: false));
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);

      // Outer paused cannot be overridden by inner paused: false.
      await tester.pumpWidget(buildTree(outerPaused: true, innerPaused: false));
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      // Unpausing restores both.
      await tester.pumpWidget(buildTree(outerPaused: false, innerPaused: false));
      await tester.pump();
      expect(StatusMarkClock.activeCount, 2);
      expect(StatusMarkClock.isRunning, isTrue);
    },
  );

  testWidgets(
    'showAppToast skips animations under reduceMotion and dismisses cleanly when reduceMotion toggles mid-entry or mid-exit',
    (tester) async {
      final reduce = ValueNotifier<bool>(true);
      final disableAnim = ValueNotifier<bool>(false);
      addTearDown(reduce.dispose);
      addTearDown(disableAnim.dispose);
      late BuildContext hostContext;

      await tester.pumpWidget(
        ValueListenableBuilder<bool>(
          valueListenable: reduce,
          builder: (_, reduced, _) => ValueListenableBuilder<bool>(
            valueListenable: disableAnim,
            builder: (_, disabled, _) => _wrapGlass(
              Builder(
                builder: (context) {
                  hostContext = context;
                  return const SizedBox.shrink();
                },
              ),
              reduceMotion: reduced,
              disableAnimations: disabled,
            ),
          ),
        ),
      );

      // 1) Starts with app reduceMotion enabled: zero entry/exit animations.
      showAppToast(
        hostContext,
        'Copied',
        duration: const Duration(milliseconds: 500),
      );
      await tester.pump();
      expect(find.text('Copied'), findsOneWidget);
      expect(tester.hasRunningAnimations, isFalse);

      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.text('Copied'), findsNothing);
      expect(tester.hasRunningAnimations, isFalse);

      // 2) Toggling app reduceMotion mid-exit must still dismiss toast cleanly.
      reduce.value = false;
      await tester.pump();
      showAppToast(
        hostContext,
        'Saved mid-exit',
        duration: const Duration(milliseconds: 500),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('Saved mid-exit'), findsOneWidget);

      // Timer fires at 500ms and starts 220ms reverse; toggle at +50ms.
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump(const Duration(milliseconds: 50));
      reduce.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Saved mid-exit'), findsNothing);
      expect(tester.hasRunningAnimations, isFalse);

      // 3) Toggling platform disableAnimations mid-exit also dismisses cleanly.
      reduce.value = false;
      await tester.pump();
      showAppToast(
        hostContext,
        'System toggle mid-exit',
        duration: const Duration(milliseconds: 500),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('System toggle mid-exit'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump(const Duration(milliseconds: 50));
      disableAnim.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('System toggle mid-exit'), findsNothing);
      expect(tester.hasRunningAnimations, isFalse);

      // 4) Toggling reduceMotion mid-entry snaps visible, then dismisses on timer.
      disableAnim.value = false;
      await tester.pump();
      showAppToast(
        hostContext,
        'Saved mid-entry',
        duration: const Duration(milliseconds: 500),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      reduce.value = true;
      await tester.pump();
      expect(find.text('Saved mid-entry'), findsOneWidget);
      expect(tester.hasRunningAnimations, isFalse);

      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(find.text('Saved mid-entry'), findsNothing);
      expect(tester.hasRunningAnimations, isFalse);
    },
  );

  testWidgets(
    'AppActivityIndicator pauses when only its transparent outer padding overlaps top or bottom viewport edge and resumes once graphic enters',
    (tester) async {
      // 1) Bottom edge: 120px viewport, outer 44x44 at 115..159 (5px margin),
      // centered 20x20 CustomPaint at 127..147 (completely offscreen).
      final bottomScroll = ScrollController();
      addTearDown(bottomScroll.dispose);
      await tester.pumpWidget(
        _wrapGlass(
          SizedBox(
            height: 120,
            child: SingleChildScrollView(
              controller: bottomScroll,
              child: const Column(
                children: [
                  SizedBox(height: 115),
                  AppActivityIndicator(size: 44),
                  SizedBox(height: 200),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      var ticks = 0;
      void onTick() => ticks++;
      StatusMarkClock.phase.addListener(onTick);
      addTearDown(() => StatusMarkClock.phase.removeListener(onTick));

      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
      expect(await _advanceAndDrawScheduledFrames(tester, steps: 100), 0);
      expect(ticks, 0);

      // Scroll slightly so the 20x20 painted graphic partially enters (112..132).
      bottomScroll.jumpTo(15);
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 1);
      expect(StatusMarkClock.isRunning, isTrue);
      expect(await _advanceAndDrawScheduledFrames(tester, steps: 100), 12);
      expect(ticks, 12);

      // 2) Top edge (catalog SliverList + DelayedSpinner size 32, vertical
      // padding 8, offset 37 -> outer -29..3, painted 20x20 at -23..-3).
      final topScroll = ScrollController();
      addTearDown(topScroll.dispose);
      await tester.pumpWidget(
        _wrapGlass(
          SizedBox(
            height: 120,
            child: CustomScrollView(
              controller: topScroll,
              slivers: const [
                SliverList(
                  delegate: SliverChildListDelegate.fixed([
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: DelayedSpinner(size: 32),
                    ),
                    SizedBox(height: 300),
                  ]),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      topScroll.jumpTo(37);
      await tester.pump();
      await tester.pump();

      ticks = 0;
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
      expect(await _advanceAndDrawScheduledFrames(tester, steps: 100), 0);
      expect(ticks, 0);

      // Scroll back slightly so painted graphic partially enters (-6..14).
      topScroll.jumpTo(20);
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 1);
      expect(StatusMarkClock.isRunning, isTrue);
      expect(await _advanceAndDrawScheduledFrames(tester, steps: 100), 12);
      expect(ticks, 12);
    },
  );

  testWidgets(
    'replacing showAppToast during reduced-motion expiry or mid-exit cancellation removes old entry only once and keeps new toast alive',
    (tester) async {
      for (final mode in [
        (name: 'app reduceMotion', app: true, sys: false),
        (name: 'system disableAnimations', app: false, sys: true),
      ]) {
        final reduce = ValueNotifier<bool>(mode.app);
        final disableAnim = ValueNotifier<bool>(mode.sys);
        addTearDown(reduce.dispose);
        addTearDown(disableAnim.dispose);
        late BuildContext hostContext;

        await tester.pumpWidget(
          ValueListenableBuilder<bool>(
            valueListenable: reduce,
            builder: (_, reduced, _) => ValueListenableBuilder<bool>(
              valueListenable: disableAnim,
              builder: (_, disabled, _) => _wrapGlass(
                Builder(
                  builder: (context) {
                    hostContext = context;
                    return const SizedBox.shrink();
                  },
                ),
                reduceMotion: reduced,
                disableAnimations: disabled,
              ),
            ),
          ),
        );
        await tester.pump();

        // Sequence 1: reduced motion active from start; A lasts 500ms, B
        // replaces A at 499ms without pumping a frame, then clock advances 2ms
        // so A's expiry timer fires before A unmounts.
        showAppToast(
          hostContext,
          'Toast A (${mode.name})',
          duration: const Duration(milliseconds: 500),
        );
        await tester.pump();
        expect(find.text('Toast A (${mode.name})'), findsOneWidget);

        await tester.binding.delayed(const Duration(milliseconds: 499));
        showAppToast(
          hostContext,
          'Toast B (${mode.name})',
          duration: const Duration(milliseconds: 500),
        );
        await tester.binding.delayed(const Duration(milliseconds: 2));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Toast A (${mode.name})'), findsNothing);
        expect(find.text('Toast B (${mode.name})'), findsOneWidget);

        // B stays alive until its own duration expires, then dismisses cleanly.
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Toast B (${mode.name})'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Toast B (${mode.name})'), findsNothing);

        // Sequence 2: A exits normally, reduced motion toggles +50ms into
        // reverse(), and a same-frame post-frame callback shows B.
        reduce.value = false;
        disableAnim.value = false;
        await tester.pump();

        showAppToast(
          hostContext,
          'Toast C (${mode.name})',
          duration: const Duration(milliseconds: 500),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        expect(find.text('Toast C (${mode.name})'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 280));
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Toast C (${mode.name})'), findsOneWidget);

        reduce.value = mode.app;
        disableAnim.value = mode.sys;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          showAppToast(
            hostContext,
            'Toast D (${mode.name})',
            duration: const Duration(milliseconds: 500),
          );
        });
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Toast C (${mode.name})'), findsNothing);
        expect(find.text('Toast D (${mode.name})'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Toast D (${mode.name})'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Toast D (${mode.name})'), findsNothing);
      }
    },
  );

  testWidgets(
    'consecutive showAppToast calls before first mount remove the replaced entry cleanly across normal and reduced-motion modes',
    (tester) async {
      for (final mode in [
        (name: 'normal', app: false, sys: false),
        (name: 'app reduceMotion', app: true, sys: false),
        (name: 'system disableAnimations', app: false, sys: true),
      ]) {
        for (final pumpBetween in [false, true]) {
          final reduce = ValueNotifier<bool>(mode.app);
          final disableAnim = ValueNotifier<bool>(mode.sys);
          late BuildContext hostContext;

          await tester.pumpWidget(
            ValueListenableBuilder<bool>(
              valueListenable: reduce,
              builder: (_, reduced, _) => ValueListenableBuilder<bool>(
                valueListenable: disableAnim,
                builder: (_, disabled, _) => _wrapGlass(
                  Builder(
                    builder: (context) {
                      hostContext = context;
                      return const SizedBox.shrink();
                    },
                  ),
                  reduceMotion: reduced,
                  disableAnimations: disabled,
                ),
              ),
            ),
          );
          await tester.pump();

          final tag = '${mode.name} pumpBetween=$pumpBetween';
          showAppToast(hostContext, 'Old action ($tag)');
          if (pumpBetween) {
            await tester.pump();
          } else {
            await tester.idle();
          }
          showAppToast(hostContext, 'New action ($tag)');
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          expect(find.text('Old action ($tag)'), findsNothing, reason: tag);
          expect(find.text('New action ($tag)'), findsOneWidget, reason: tag);

          // New stays alive until expiry, then clears with zero lingering Old.
          await tester.pump(const Duration(milliseconds: 2150));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: tag);
          expect(find.text('Old action ($tag)'), findsNothing, reason: tag);
          expect(find.text('New action ($tag)'), findsNothing, reason: tag);

          // Even after toggling reduced motion and waiting 10s, no hidden Old
          // entry resurfaces.
          reduce.value = true;
          disableAnim.value = true;
          await tester.pump();
          await tester.pump(const Duration(seconds: 10));
          expect(find.text('Old action ($tag)'), findsNothing, reason: tag);

          // A third toast hands off cleanly.
          showAppToast(hostContext, 'Third action ($tag)');
          await tester.pump();
          expect(find.text('Third action ($tag)'), findsOneWidget, reason: tag);
          await tester.pump(const Duration(milliseconds: 2500));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: tag);
          expect(find.text('Third action ($tag)'), findsNothing, reason: tag);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          reduce.dispose();
          disableAnim.dispose();
        }
      }
    },
  );

  testWidgets(
    'MotionVisibility frame observer schedules zero idle frames across steady states with a non-animated child',
    (tester) async {
      var phaseTicks = 0;
      void onPhase() => phaseTicks++;
      StatusMarkClock.phase.addListener(onPhase);
      addTearDown(() => StatusMarkClock.phase.removeListener(onPhase));

      Future<void> assertZeroIdleFrames() async {
        final drawn = await _advanceAndDrawScheduledFrames(tester, steps: 120);
        expect(drawn, 0);
        expect(phaseTicks, 0);
        expect(StatusMarkClock.activeCount, 0);
        expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
      }

      Widget buildIdle({
        bool tickerEnabled = true,
        bool paused = false,
        bool reduceMotion = false,
        bool disableAnimations = false,
        double topSpacer = 0,
      }) => _wrapGlass(
        TickerMode(
          enabled: tickerEnabled,
          child: MotionPauseScope(
            paused: paused,
            child: SizedBox(
              height: 120,
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    SizedBox(height: topSpacer),
                    MotionVisibility(
                      builder: (_, _) => const SizedBox.square(dimension: 20),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        reduceMotion: reduceMotion,
        disableAnimations: disableAnimations,
      );

      // Visible steady state + after an external frame.
      await tester.pumpWidget(buildIdle());
      await tester.pump();
      await assertZeroIdleFrames();
      await tester.pump();
      await assertZeroIdleFrames();

      // TickerMode disabled, MotionPauseScope, offscreen, app/system reduce,
      // and disposed.
      for (final tree in [
        buildIdle(tickerEnabled: false),
        buildIdle(paused: true),
        buildIdle(topSpacer: 400),
        buildIdle(reduceMotion: true),
        buildIdle(disableAnimations: true),
        const SizedBox.shrink(),
      ]) {
        await tester.pumpWidget(tree);
        await tester.pump();
        await tester.pump();
        await assertZeroIdleFrames();
      }
    },
  );

  testWidgets(
    'ConversationStatusStrip skips AnimatedSize when app reduceMotion is enabled',
    (tester) async {
      final secrets = MemorySecrets();
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) => FakeHostClient(connection),
      );
      await host.connect('https://status.example.test');
      final controller = ConversationController(host, testSession());
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrapGlass(
          ConversationStatusStrip(
            controller: controller,
            hasConnected: true,
          ),
          reduceMotion: true,
          disableAnimations: false,
        ),
      );
      await tester.pump();
      expect(find.byType(AnimatedSize), findsNothing);
    },
  );
}
