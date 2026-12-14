import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_status.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/chrome.dart';
import 'package:agentkib_remote/ui/status_strip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _Client extends FakeHostClient {
  _Client(super.connection);

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({'sessionId': sessionId, 'data': []});

  void publish({bool connected = true}) => updates.add(
    ConversationUpdate(
      state: ConversationState(
        sessionId: 'session-test',
        live: state,
        ready: connected,
      ),
      connected: connected,
      event: HostEvent(type: connected ? 'session-ready' : 'disconnected'),
    ),
  );
}

LiveState _running({Map<String, Object?> extra = const {}}) =>
    LiveState.fromJson({
      'sessionId': 'session-test',
      'revision': 2,
      'status': 'running',
      'turnId': 'turn-current',
      'sendEnabled': false,
      'stopEnabled': true,
      ...extra,
    });

void main() {
  late _Client client;

  final status = find.byKey(const ValueKey('conversation-status'));
  final transcriptStatus = find.byKey(
    const ValueKey('conversation-transcript-status'),
  );

  Future<void> open(
    WidgetTester tester, {
    LiveState? live,
    int messages = 1,
    Locale locale = const Locale('en'),
    double width = 393,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        client = _Client(connection)
          ..state = live ?? idleLive()
          ..page = ConversationEventPage.fromJson({
            'events': [
              for (var i = 0; i < messages; i++)
                {
                  'id': 'message-$i',
                  'kind': 'agent-message',
                  'turn_id': 'turn-$i',
                  'content': messages == 1
                      ? 'Last visible reply'
                      : 'Synthetic reply $i. ${List.filled(8, 'Reading text.').join(' ')}',
                },
            ],
            'next_cursor': null,
          });
        return client;
      },
    );
    await host.connect('https://synthetic.example.test');
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((_) => host)],
        child: MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: true,
            ),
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

  void expectBodyScrollsBehindHeader(WidgetTester tester) {
    final list = find.byType(ListView).first;
    final header = find.byType(AppPageHeader);
    final listTop = tester.getTopLeft(list).dy;
    final headerBottom = tester.getBottomLeft(header).dy;
    final listPadding = tester.widget<ListView>(list).padding!;
    expect(listTop, lessThan(headerBottom));
    expect(
      listTop + listPadding.resolve(TextDirection.ltr).top,
      closeTo(headerBottom + 8, .5),
    );
    expect(find.byType(StatusStrip), findsNothing);
  }

  testWidgets(
    'an idle Devin turn that did not run says why above the composer',
    (tester) async {
      await open(
        tester,
        live: LiveState.fromJson({
          ...idleLive().json,
          'executionMode': 'devin-print',
          'reason': 'devin-workspace-untrusted',
        }),
      );
      expect(
        find.textContaining('Workspace not authorized'),
        findsOneWidget,
      );
    },
  );

  testWidgets('the Devin reason is not shown for another agent', (
    tester,
  ) async {
    await open(
      tester,
      live: LiveState.fromJson({
        ...idleLive().json,
        'executionMode': 'codex-managed',
        'reason': 'devin-workspace-untrusted',
      }),
    );
    expect(find.textContaining('Workspace not authorized'), findsNothing);
  });

  testWidgets('working is an inline transcript tail after the last reply', (
    tester,
  ) async {
    await open(tester, live: _running());
    expectBodyScrollsBehindHeader(tester);
    expect(status, findsOneWidget);
    expect(find.text('Working…'), findsOneWidget);
    expect(
      find.ancestor(of: transcriptStatus, matching: find.byType(ListView)),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(status).dy,
      greaterThanOrEqualTo(
        tester.getBottomLeft(find.text('Last visible reply')).dy,
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'an externally running conversation shows work at the body tail',
    (tester) async {
      await open(
        tester,
        live: _running(extra: {'executionLocation': 'external'}),
      );
      expectBodyScrollsBehindHeader(tester);
      expect(find.text('Working…'), findsOneWidget);
      expect(find.textContaining('In use in'), findsNothing);
      expect(find.textContaining('Quit Codex'), findsNothing);
    },
  );

  testWidgets('an ended run removes its work note without a new message', (
    tester,
  ) async {
    await open(tester, live: _running());
    expect(find.text('Working…'), findsOneWidget);
    client.state = idleLive(3);
    client.publish();
    await tester.pumpAndSettle();
    expect(status, findsNothing);
    expect(find.text('Working…'), findsNothing);
    expect(find.text('Last visible reply'), findsOneWidget);
    expectBodyScrollsBehindHeader(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an idle owner-held conversation has no status placeholder', (
    tester,
  ) async {
    await open(
      tester,
      live: LiveState.fromJson({
        ...idleLive().json,
        'sendEnabled': false,
        'executionLocation': 'external',
        'ownershipReason': 'codex-owner-busy',
      }),
    );
    expectBodyScrollsBehindHeader(tester);
    expect(status, findsNothing);
    expect(find.textContaining('In use in'), findsNothing);
    expect(tester.getSize(find.byType(ConversationStatusStrip)).height, 0);
  });

  testWidgets('compaction status stays at the tail without a header band', (
    tester,
  ) async {
    await open(tester, live: _running(extra: {'activity': 'compacting'}));
    expectBodyScrollsBehindHeader(tester);
    expect(find.text('Organizing context…'), findsOneWidget);
    expect(find.text('Working…'), findsNothing);
    expect(
      tester.getTopLeft(status).dy,
      greaterThanOrEqualTo(
        tester.getBottomLeft(find.text('Last visible reply')).dy,
      ),
    );
  });

  testWidgets(
    'connection loss appears once in the header subtitle after settle delay',
    (tester) async {
      await open(tester, live: _running());
      final lost = find.text('Connection lost');
      final dot = find.byKey(const ValueKey('conversation-connection-dot'));
      client.publish(connected: false);
      await tester.pumpAndSettle();
      expect(lost, findsNothing);
      expect(dot, findsNothing);

      await tester.pump(ConversationStatusStrip.settleDelay);
      await tester.pumpAndSettle();
      expectBodyScrollsBehindHeader(tester);
      expect(find.bySemanticsLabel('Connection lost'), findsOneWidget);
      expect(
        find.descendant(of: find.byType(AppPageHeader), matching: lost),
        findsOneWidget,
      );
      expect(lost, findsOneWidget);
      expect(
        find.bySemanticsLabel('Connection lost, restoring…'),
        findsNothing,
      );
      expect(dot, findsNothing);
      expect(find.byKey(const ValueKey('session-status-slot-a')), findsNothing);
      expect(find.text('Working…'), findsNothing);
    },
  );

  testWidgets('the inline approval status still opens pending interactions', (
    tester,
  ) async {
    await open(
      tester,
      live: _running(
        extra: {
          'approvals': [
            {
              'requestId': 'approval-one',
              'turnId': 'turn-current',
              'method': 'item/commandExecution/requestApproval',
              'supported': true,
              'toolName': 'exec_command',
              'command': 'echo synthetic',
              'cwd': '/synthetic/workspace',
              'availableDecisions': ['accept', 'decline'],
            },
          ],
        },
      ),
    );
    expectBodyScrollsBehindHeader(tester);
    expect(
      find.descendant(of: status, matching: find.text('Waiting for approval')),
      findsOneWidget,
    );
    await tester.tap(status);
    await tester.pumpAndSettle();
    expect(find.byType(InteractionScreen), findsOneWidget);
    expect(client.sends, 0);
  });

  testWidgets(
    'status scrolls out with old content instead of staying by navigation',
    (tester) async {
      await open(tester, live: _running(), messages: 35);
      final reader = tester
          .widget<ListView>(find.byType(ListView).first)
          .controller!
          .position;
      expect(reader.extentAfter, lessThan(1));
      expect(status.hitTestable(), findsOneWidget);
      final header = find.byType(AppPageHeader);
      final originalHeader = tester.getRect(header);
      reader.jumpTo(0);
      await tester.pumpAndSettle();
      expect(status.hitTestable(), findsNothing);
      expect(tester.getRect(header), originalHeader);
      expectBodyScrollsBehindHeader(tester);
      expect(
        find.byKey(const ValueKey('conversation-jump-latest')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'scrolled messages fade continuously through the full large-text header without an opaque band',
    (tester) async {
      await open(tester, messages: 15, width: 375, textScale: 3.1);
      final header = find.byType(AppPageHeader);
      expect(
        find.byKey(const ValueKey('conversation-header-opaque-band')),
        findsNothing,
      );
      final backdrop = find.byKey(const ValueKey('conversation-header-backdrop'));
      final box = tester.widget<DecoratedBox>(backdrop);
      final gradient =
          (box.decoration as BoxDecoration).gradient! as LinearGradient;
      expect(gradient.colors.first.a, 1);
      expect(gradient.colors.last.a, 0);
      expect(
        tester.getBottomLeft(backdrop).dy,
        greaterThan(tester.getBottomLeft(header).dy),
      );
      tester
          .widget<ListView>(find.byType(ListView).first)
          .controller!
          .jumpTo(0);
      await tester.pumpAndSettle();
      expect(backdrop, findsNothing);
      expectBodyScrollsBehindHeader(tester);
    },
  );

  for (final (locale, label) in [
    (const Locale('en'), 'Working…'),
    (const Locale('zh'), '正在工作…'),
    (const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '正在工作…'),
    (const Locale('ja'), '作業中…'),
  ]) {
    testWidgets(
      'tail status fits ${locale.toLanguageTag()} on a narrow large-text screen',
      (tester) async {
        await open(
          tester,
          live: _running(),
          locale: locale,
          width: 320,
          textScale: 1.8,
        );
        expectBodyScrollsBehindHeader(tester);
        expect(find.text(label), findsOneWidget);
        final rect = tester.getRect(status);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));
        expect(tester.takeException(), isNull);
      },
    );
  }
}
