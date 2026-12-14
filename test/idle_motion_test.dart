import 'dart:async';
import 'dart:math' as math;

import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_status.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/activity_indicator.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/editor_popup.dart';
import 'package:agentkib_remote/ui/motion_visibility.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:agentkib_remote/ui/toast.dart';
import 'package:flutter/material.dart';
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

      StatusMarkClock.phase.addListener(onTick);
      addTearDown(() => StatusMarkClock.phase.removeListener(onTick));

      // Fixed wall-clock stepping (100 x 10ms = 1000ms) independent of
      // StatusMarkClock constants: verifies exact 12 fps cadence and 12 angles.
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(ticks, 12);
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

      StatusMarkClock.phase.addListener(onTick);
      addTearDown(() => StatusMarkClock.phase.removeListener(onTick));

      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(ticks, 12);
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
      await tester.pump(const Duration(milliseconds: 550));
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
