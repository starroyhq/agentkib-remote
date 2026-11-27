import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/read_state_fakes.dart';

class _Client extends ReadingClient {
  _Client(super.connection);

  final approvals = <Object?>[];

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({'sessionId': sessionId, 'data': []});

  @override
  Future<ControlResult> approve(
    ControlContext context, {
    required Approval approval,
    String? decision,
    Object? nativeDecision,
    bool confirmExtendedScope = false,
  }) async {
    approvals.add(nativeDecision ?? decision);
    return ControlResult.fromJson({'accepted': true});
  }

  void publish() => updates.add(
    ConversationUpdate(
      state: ConversationState(
        sessionId: 'session-test',
        live: state,
        ready: true,
      ),
      event: const HostEvent(type: 'session-ready'),
    ),
  );
}

void main() {
  late _Client client;
  late ProviderContainer container;
  late ConversationController controller;

  final body = find.byType(ListView).first;
  final footer = find.byKey(const ValueKey('conversation-floating-footer'));
  final surface = find.byKey(const ValueKey('composer-surface'));
  final field = find.byType(TextField);
  final finalReply = find.text('Synthetic final reply');
  final latest = find.byKey(const ValueKey('conversation-jump-latest'));

  Future<void> open(
    WidgetTester tester, {
    bool unread = false,
    bool ready = true,
    String resultText = 'Synthetic final reply',
    String outcome = 'completed',
    double width = 393,
    double height = 852,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
    final secrets = MemorySecrets();
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) {
        client = _Client(connection)
          ..reading = readingState(
            status: unread ? 'unread' : 'read',
            outcome: outcome,
          )
          ..page = ConversationEventPage.fromJson({
            'events': [
              for (var i = 0; i < 24; i++)
                {
                  'id': 'old-$i',
                  'kind': 'agent-message',
                  'content':
                      'Older synthetic reply $i. Reading text.\nSecond line.',
                  'turn_id': 'old-turn-$i',
                },
              {
                'id': 'reply',
                'kind': 'agent-message',
                'content': resultText,
                'turn_id': 'turn',
              },
            ],
            'next_cursor': null,
          });
        return client;
      },
    );
    await host.connect('https://synthetic.example.test');
    container = ProviderContainer(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        hostProvider.overrideWith((_) => host),
        preferencesProvider.overrideWith(
          (_) => Preferences()
            ..locale = const Locale('en')
            ..reduceMotion = true,
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: ConversationScreen(session: client.session),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (ready) {
      client.ready();
      await tester.pumpAndSettle();
    }
    controller = container
        .read(conversationStateProvider)
        .acquire(client.session);
  }

  ScrollPosition position(WidgetTester tester) =>
      tester.widget<ListView>(body).controller!.position;

  Future<void> jumpToLatest(WidgetTester tester) async {
    final reader = position(tester);
    reader.jumpTo(reader.maxScrollExtent);
    await tester.pumpAndSettle();
  }

  void expectReplyClearOfFooter(WidgetTester tester) {
    expect(finalReply, findsOneWidget);
    expect(
      tester.getRect(finalReply).bottom,
      lessThanOrEqualTo(tester.getRect(footer).top - 1),
    );
    expect(tester.takeException(), isNull);
  }

  Future<void> enterDraft(WidgetTester tester, {int lines = 1}) async {
    await tester.tap(field);
    await tester.enterText(
      field,
      List.generate(lines, (i) => 'Synthetic draft line $i').join('\n'),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the transcript extends beneath the floating footer', (
    tester,
  ) async {
    await open(tester);
    final contentRect = tester.getRect(body);
    final footerRect = tester.getRect(footer);
    expect(contentRect.bottom, greaterThan(footerRect.top));
    expect(contentRect.bottom, greaterThanOrEqualTo(footerRect.bottom - .5));
    expect(contentRect.overlaps(footerRect), isTrue);
    expectReplyClearOfFooter(tester);
  });

  testWidgets(
    'expanding and typing more lines reserve the measured footer space',
    (tester) async {
      await open(tester);
      final compact = tester.getRect(footer).height;
      await enterDraft(tester);
      final focused = tester.getRect(footer).height;
      expect(focused, greaterThan(compact));
      await enterDraft(tester, lines: 8);
      expect(tester.getRect(footer).height, greaterThan(focused + 20));
      await jumpToLatest(tester);
      expectReplyClearOfFooter(tester);
    },
  );

  testWidgets(
    'an attachment updates the footer reserve without hiding the last reply',
    (tester) async {
      await open(tester);
      await enterDraft(tester);
      final before = tester.getRect(footer).height;
      controller.attachments = [
        UploadedAttachment.fromJson({
          'id': 'synthetic-attachment',
          'name': 'Synthetic attachment.txt',
          'mime': 'text/plain',
          'size': 12,
          'version': 'v1',
        }),
      ];
      client.publish();
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey('composer-attachment-card:synthetic-attachment'),
        ),
        findsOneWidget,
      );
      expect(tester.getRect(footer).height, greaterThan(before + 40));
      await jumpToLatest(tester);
      expectReplyClearOfFooter(tester);
    },
  );

  testWidgets('a newly reported subagent changes the floating footer reserve', (
    tester,
  ) async {
    await open(tester);
    final before = tester.getRect(footer).height;
    client.state = LiveState.fromJson({
      ...idleLive(2).json,
      'subagents': {
        'version': 1,
        'sessionId': 'session-test',
        'agents': [
          {
            'id': 'child-one',
            'name': 'Synthetic child',
            'agent': 'codex',
            'status': 'running',
            'readable': true,
          },
        ],
      },
    });
    client.publish();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('subagents-capsule')), findsOneWidget);
    expect(tester.getRect(footer).height, greaterThan(before + 20));
    await jumpToLatest(tester);
    expectReplyClearOfFooter(tester);
  });

  testWidgets('pending approvals float above the body and remain actionable', (
    tester,
  ) async {
    await open(tester);
    final before = tester.getRect(footer).height;
    client.state = LiveState.fromJson({
      ...idleLive(2).json,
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
    });
    client.publish();
    await tester.pumpAndSettle();
    expect(tester.getRect(footer).height, greaterThan(before + 40));
    expect(
      find.descendant(of: footer, matching: find.text('echo synthetic')),
      findsOneWidget,
    );
    await jumpToLatest(tester);
    expectReplyClearOfFooter(tester);
    await tester.ensureVisible(find.text('Allow once'));
    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    expect(client.approvals, ['accept']);
    expect(client.sends, 0);
  });

  testWidgets('the return-to-latest button stays above the actual footer', (
    tester,
  ) async {
    await open(tester);
    await enterDraft(tester, lines: 6);
    position(tester).jumpTo(0);
    await tester.pumpAndSettle();
    expect(latest, findsOneWidget);
    expect(
      tester.getRect(latest).bottom,
      lessThanOrEqualTo(tester.getRect(footer).top - 7),
    );
    expect(
      tester.getRect(latest).center.dx,
      closeTo(tester.getRect(body).center.dx, .5),
    );
    await tester.tap(latest);
    await tester.pumpAndSettle();
    expectReplyClearOfFooter(tester);
  });

  testWidgets(
    'a result behind the footer stays unread until exposed above it',
    (tester) async {
      await open(tester, unread: true, ready: false);
      await enterDraft(tester, lines: 6);
      await jumpToLatest(tester);
      final reader = position(tester);
      final hiddenTop = tester.getRect(footer).top + 8;
      final change = tester.getRect(finalReply).top - hiddenTop;
      reader.jumpTo((reader.pixels + change).clamp(0, reader.maxScrollExtent));
      await tester.pumpAndSettle();
      final hiddenRect = tester.getRect(finalReply);
      expect(hiddenRect.top, greaterThan(tester.getRect(footer).top));
      expect(hiddenRect.bottom, lessThan(tester.getRect(body).bottom));
      client.ready();
      await tester.pumpAndSettle();
      expect(client.readingGets, greaterThanOrEqualTo(2));
      expect(client.eventReads, greaterThanOrEqualTo(2));
      expect(client.readingPosts, 0);
      final openTop = tester.getRect(body).top + 16;
      final expose = tester.getRect(finalReply).top - openTop;
      reader.jumpTo((reader.pixels + expose).clamp(0, reader.maxScrollExtent));
      await tester.pumpAndSettle();
      expectReplyClearOfFooter(tester);
      expect(client.readingPosts, 1);
      expect(client.sends, 0);
    },
  );

  for (final (outcome, label) in [
    ('completed', 'Completed'),
    ('failed', 'Failed'),
    ('cancelled', 'Cancelled'),
  ]) {
    testWidgets('an empty $outcome result uses its visible ending marker', (
      tester,
    ) async {
      await open(
        tester,
        unread: true,
        ready: false,
        resultText: ' \n ',
        outcome: outcome,
      );
      await jumpToLatest(tester);
      final marker = find.byKey(const ValueKey('reading-result-marker'));
      expect(marker, findsOneWidget);
      expect(tester.widget<Text>(marker).data, label);
      expect(
        tester.getRect(marker).bottom,
        lessThan(tester.getRect(footer).top),
      );
      expect(client.readingPosts, 0);
      client.ready();
      await tester.pumpAndSettle();
      expect(client.readingPosts, 1);
      expect(client.sends, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('visible marker padding cannot ACK its footer-obscured text', (
    tester,
  ) async {
    await open(
      tester,
      unread: true,
      ready: false,
      resultText: '',
      outcome: 'failed',
    );
    await enterDraft(tester, lines: 6);
    await jumpToLatest(tester);
    final marker = find.byKey(const ValueKey('reading-result-marker'));
    final padding = find
        .ancestor(of: marker, matching: find.byType(Padding))
        .first;
    final reader = position(tester);
    final hiddenTop = tester.getRect(footer).top + 8;
    final change = tester.getRect(marker).top - hiddenTop;
    reader.jumpTo((reader.pixels + change).clamp(0, reader.maxScrollExtent));
    await tester.pumpAndSettle();
    expect(tester.getRect(padding).top, lessThan(tester.getRect(footer).top));
    expect(tester.getRect(marker).top, greaterThan(tester.getRect(footer).top));
    expect(
      tester.getRect(marker).bottom,
      lessThan(tester.getRect(body).bottom),
    );
    client.ready();
    await tester.pumpAndSettle();
    expect(client.readingGets, greaterThanOrEqualTo(2));
    expect(client.eventReads, greaterThanOrEqualTo(2));
    expect(client.readingPosts, 0);
    final openTop = tester.getRect(body).top + 16;
    final expose = tester.getRect(marker).top - openTop;
    reader.jumpTo((reader.pixels + expose).clamp(0, reader.maxScrollExtent));
    await tester.pumpAndSettle();
    expect(client.readingPosts, 1);
    expect(client.sends, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'narrow large text can still bring the last reply above the footer',
    (tester) async {
      await open(tester, width: 320, textScale: 1.8);
      await enterDraft(tester, lines: 4);
      await jumpToLatest(tester);
      expectReplyClearOfFooter(tester);
      expect(tester.getRect(surface).left, greaterThanOrEqualTo(0));
      expect(tester.getRect(surface).right, lessThanOrEqualTo(320));
      expect(
        tester.getRect(body).bottom,
        greaterThan(tester.getRect(footer).top),
      );
    },
  );
}
