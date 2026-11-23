import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/subagents.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CapsuleClient extends FakeHostClient {
  _CapsuleClient(super.connection) {
    page = ConversationEventPage.fromJson({
      'events': [
        for (var index = 0; index < 35; index++)
          {
            'id': 'message-$index',
            'kind': index.isEven ? 'user-message' : 'agent-message',
            'content':
                'Synthetic message $index. ${List.filled(8, 'Reading text.').join(' ')}',
            'turn_id': 'turn-${index ~/ 2}',
          },
      ],
      'next_cursor': null,
    });
  }

  bool hasChildren = true;
  bool failChildren = false;
  String childStatus = 'running';
  int childReads = 0;

  @override
  Future<SubagentCatalog> subagents(String sessionId) async {
    childReads++;
    if (failChildren) throw const ApiException('network_unknown');
    return SubagentCatalog.fromJson({
      'version': 1,
      'sessionId': sessionId,
      'agents': [
        if (hasChildren)
          {
            'id': 'child-one',
            'name': 'Synthetic child',
            'agent': 'codex',
            'status': childStatus,
            'readable': true,
          },
      ],
    });
  }

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({'sessionId': sessionId, 'data': []});
}

void main() {
  late _CapsuleClient client;

  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(393, 852),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = _CapsuleClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((_) => host)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: ConversationScreen(session: testSession()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  ScrollPosition position(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  final capsule = find.byKey(const ValueKey('subagents-capsule'));
  final latest = find.byKey(const ValueKey('conversation-jump-latest'));
  final companion = find.byKey(const ValueKey('companion-capsule'));

  Future<void> openGroup(
    WidgetTester tester, {
    required double width,
    bool hasChildren = true,
    double textScale = 1,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = Size(width, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = _CapsuleClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    client.hasChildren = hasChildren;
    final parent = ConversationController(
      host,
      testSession(),
      loadHistory: false,
      watch: false,
    );
    await parent.initialize();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      parent.dispose();
      host.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: SubagentPanel(
            parent: parent,
            companions: [
              LiquidGlassButton(
                key: const ValueKey('companion-capsule'),
                id: 'companion-capsule',
                label: 'Other action',
                onPressed: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void expectOnlySubagentLabel(WidgetTester tester, String label) {
    expect(
      tester
          .widgetList<Text>(
            find.descendant(of: capsule, matching: find.byType(Text)),
          )
          .map((text) => text.data),
      [label],
    );
    expect(
      find.descendant(of: capsule, matching: find.byType(Icon)),
      findsNothing,
    );
    final control = tester.widget(capsule);
    if (control is LiquidGlassButton) {
      expect(control.label, label);
      expect(control.icon, isNull);
      expect(control.sfSymbol, isNull);
      expect(control.menuIndicator, isFalse);
    }
  }

  for (final (locale, label) in [
    (const Locale('en'), 'Subagents'),
    (const Locale('zh'), '子代理'),
    (const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '子代理'),
    (const Locale('ja'), 'サブエージェント'),
  ]) {
    testWidgets(
      'the compact capsule contains only its localized label in $locale',
      (tester) async {
        await openGroup(tester, width: 393, locale: locale);
        expectOnlySubagentLabel(tester, label);
        // The system's small glass button: 34 points of glass on iOS 26, a
        // 44-point touch area everywhere.
        final button = tester.widget<LiquidGlassButton>(capsule);
        expect(button.size, LiquidGlassButtonSize.small);
        expect(tester.getSize(capsule).height, greaterThanOrEqualTo(44));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'active, stale and completed children do not change the capsule label',
    (tester) async {
      await openGroup(tester, width: 393);
      expectOnlySubagentLabel(tester, 'Subagents');
      final firstReads = client.childReads;
      client.failChildren = true;
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(client.childReads, greaterThan(firstReads));
      expectOnlySubagentLabel(tester, 'Subagents');
      client.failChildren = false;
      client.childStatus = 'completed';
      final staleReads = client.childReads;
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(client.childReads, greaterThan(staleReads));
      expectOnlySubagentLabel(tester, 'Subagents');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'two capsules share one centered group rather than centering independently',
    (tester) async {
      await openGroup(tester, width: 600);
      final first = tester.getRect(capsule);
      final second = tester.getRect(companion);
      final group = first.expandToInclude(second);
      expect(group.center.dx, closeTo(300, 0.5));
      expect(first.center.dy, closeTo(second.center.dy, 0.5));
      expect(first.center.dx, lessThan(300));
      expect(second.center.dx, greaterThan(300));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a companion without children has no phantom spacing and stays centered',
    (tester) async {
      await openGroup(tester, width: 393, hasChildren: false);
      expect(capsule, findsNothing);
      expect(tester.getCenter(companion).dx, closeTo(393 / 2, 0.5));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a narrow large-text capsule group wraps without overflowing', (
    tester,
  ) async {
    await openGroup(tester, width: 320, textScale: 1.8);
    final first = tester.getRect(capsule);
    final second = tester.getRect(companion);
    final group = first.expandToInclude(second);
    expect(group.center.dx, closeTo(160, 0.5));
    expect(group.left, greaterThanOrEqualTo(0));
    expect(group.right, lessThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a sole child-agent capsule is horizontally centered', (
    tester,
  ) async {
    await open(tester);
    expect(capsule, findsOneWidget);
    expect(tester.getCenter(capsule).dx, closeTo(393 / 2, 0.5));
    expect(latest, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('latest appears solely beyond the desktop distance threshold', (
    tester,
  ) async {
    await open(tester);
    final reader = position(tester);
    expect(reader.maxScrollExtent, greaterThan(300));
    // Keep an actual drag active while testing the boundary: a programmatic
    // near-end jump is intentionally followed to the tail as lazy rows resize.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ListView).first),
    );
    addTearDown(gesture.cancel);
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    Future<void> dragToGap(double distance) async {
      for (var i = 0; i < 3; i++) {
        await gesture.moveBy(Offset(0, distance - reader.extentAfter));
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    await dragToGap(95);
    expect(reader.extentAfter, closeTo(95, 0.5));
    expect(latest, findsNothing);

    // No stream event or new message is delivered between these two positions.
    await dragToGap(96);
    expect(reader.extentAfter, closeTo(96, 0.5));
    expect(latest, findsOneWidget);
    expect(tester.getCenter(latest).dx, closeTo(393 / 2, 0.5));

    await dragToGap(80);
    expect(latest, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'tapping latest reaches the end and removes the centered button',
    (tester) async {
      await open(tester);
      final reader = position(tester);
      reader.jumpTo(reader.maxScrollExtent - 220);
      await tester.pumpAndSettle();
      expect(latest, findsOneWidget);
      await tester.tap(latest);
      await tester.pumpAndSettle();
      expect(reader.extentAfter, lessThan(1));
      expect(latest, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [320.0, 600.0]) {
    testWidgets(
      'capsule and latest stay centered at width $width with large text',
      (tester) async {
        await open(tester, size: Size(width, 852), textScale: 1.8);
        expect(tester.getCenter(capsule).dx, closeTo(width / 2, 0.5));
        final reader = position(tester);
        reader.jumpTo(reader.maxScrollExtent - 180);
        await tester.pumpAndSettle();
        expect(tester.getCenter(latest).dx, closeTo(width / 2, 0.5));
        expect(tester.takeException(), isNull);
      },
    );
  }
}
