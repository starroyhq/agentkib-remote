import 'dart:async';

import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_status.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/activity_indicator.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/motion_visibility.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:agentkib_remote/ui/toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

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
    'running StatusMark advances via shared stepped clock without 60fps VSYNC ticker or widget rebuilds',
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

      final initialStep = StatusMarkClock.phase.value;
      await tester.pump(StatusMarkClock.stepInterval);
      expect(
        StatusMarkClock.phase.value,
        (initialStep + 1) % StatusMarkClock.stepsPerTurn,
      );

      for (var i = 0; i < StatusMarkClock.stepsPerTurn - 1; i++) {
        await tester.pump(StatusMarkClock.stepInterval);
      }
      // Full revolution in 1 second with zero widget rebuilds.
      expect(StatusMarkClock.phase.value, initialStep);
      expect(rotationRebuilds, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
    },
  );

  testWidgets(
    'multiple running StatusMarks share one clock and stop when reduced motion toggles',
    (tester) async {
      await tester.pumpWidget(
        _wrapGlass(
          const Column(
            children: [
              StatusTag(AppStatus.running),
              StatusTag(AppStatus.running),
              StatusTag(AppStatus.running),
              StatusTag(AppStatus.running),
              StatusTag(AppStatus.running),
            ],
          ),
          reduceMotion: false,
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
              StatusTag(AppStatus.running),
            ],
          ),
          reduceMotion: true,
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
      final frozen = StatusMarkClock.phase.value;
      await tester.pump(const Duration(seconds: 1));
      expect(StatusMarkClock.phase.value, frozen);
    },
  );

  testWidgets(
    'offscreen KeepAlive StatusMark pauses clock until scrolled back into view',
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
                      child: Center(child: StatusTag(AppStatus.running)),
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
      expect(StatusMarkClock.activeCount, 1);
      expect(StatusMarkClock.isRunning, isTrue);

      // Scroll to top: KeepAlive child remains mounted offscreen, clock stops.
      scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      expect(find.byType(StatusTag, skipOffstage: false), findsOneWidget);
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      // Scroll back down: clock resumes cleanly.
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(StatusMarkClock.activeCount, 1);
      expect(StatusMarkClock.isRunning, isTrue);
    },
  );

  testWidgets(
    'StatusMark pauses when covered by a modal route and resumes on dismiss',
    (tester) async {
      late BuildContext hostContext;
      await tester.pumpWidget(
        _wrapGlass(
          Builder(
            builder: (context) {
              hostContext = context;
              return const Center(child: StatusTag(AppStatus.running));
            },
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 1);
      expect(StatusMarkClock.isRunning, isTrue);

      unawaited(
        showDialog<void>(
          context: hostContext,
          builder: (_) => const AlertDialog(content: Text('Covering dialog')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Covering dialog'), findsOneWidget);
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      Navigator.of(hostContext).pop();
      await tester.pumpAndSettle();
      expect(StatusMarkClock.activeCount, 1);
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
      expect(StatusMarkClock.activeCount, 1);
      expect(tester.hasRunningAnimations, isTrue);

      // Outer paused cannot be overridden by inner paused: false.
      await tester.pumpWidget(buildTree(outerPaused: true, innerPaused: false));
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
      expect(tester.hasRunningAnimations, isFalse);

      // Unpausing restores both.
      await tester.pumpWidget(buildTree(outerPaused: false, innerPaused: false));
      await tester.pump();
      expect(StatusMarkClock.activeCount, 1);
      expect(StatusMarkClock.isRunning, isTrue);
      expect(tester.hasRunningAnimations, isTrue);
    },
  );

  testWidgets(
    'StatusMark pauses on AppLifecycleState.inactive/paused and TickerMode disabled',
    (tester) async {
      await tester.pumpWidget(
        _wrapGlass(
          const TickerMode(
            enabled: true,
            child: StatusTag(AppStatus.running),
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 1);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(StatusMarkClock.activeCount, 1);
      expect(StatusMarkClock.isRunning, isTrue);

      await tester.pumpWidget(
        _wrapGlass(
          const TickerMode(
            enabled: false,
            child: StatusTag(AppStatus.running),
          ),
        ),
      );
      await tester.pump();
      expect(StatusMarkClock.activeCount, 0);
      expect(StatusMarkClock.isRunning, isFalse);
    },
  );

  testWidgets(
    'offscreen KeepAlive AppActivityIndicator pauses its ticker until scrolled into view',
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
                      child: Center(child: AppActivityIndicator(size: 20)),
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
      expect(find.byType(AppActivityIndicator), findsOneWidget);
      expect(tester.hasRunningAnimations, isTrue);

      // Scroll back to top: KeepAlive child remains mounted offscreen; ticker stops.
      scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      expect(
        find.byType(AppActivityIndicator, skipOffstage: false),
        findsOneWidget,
      );
      expect(tester.hasRunningAnimations, isFalse);

      // Scroll back to bottom: resumes cleanly.
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(tester.hasRunningAnimations, isTrue);
    },
  );

  testWidgets(
    'showAppToast skips entry and exit animations when app reduceMotion is enabled',
    (tester) async {
      late BuildContext hostContext;
      await tester.pumpWidget(
        _wrapGlass(
          Builder(
            builder: (context) {
              hostContext = context;
              return const SizedBox.shrink();
            },
          ),
          reduceMotion: true,
          disableAnimations: false,
        ),
      );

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
