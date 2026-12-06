import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/outcome_status_slot.dart';
import 'package:agentkib_remote/conversations/request_presentation.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/request_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _OutcomeTestClient extends FakeHostClient {
  _OutcomeTestClient(super.connection);

  Future<ControlResult> Function(String action, JsonMap parameters)?
  onSessionAction;
  Future<ControlReceipt> Function(String requestId)? onReceipt;
  Future<List<PendingControl>> Function()? onReconcilePending;
  Future<ControlResult> Function()? onApprove;
  Future<ControlResult> Function()? onAnswer;
  SessionCapabilities? testCapabilities;
  int receiptChecks = 0;
  int pendingReconciles = 0;
  int approves = 0;
  int answers = 0;
  final List<String> checkedReceiptIds = [];

  String? sentRequestId;

  @override
  Future<ControlResult> send(
    ControlContext context, {
    String text = '',
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
  }) {
    sentRequestId = context.requestId;
    return super.send(
      context,
      text: text,
      attachmentIds: attachmentIds,
      resourceIds: resourceIds,
      historyReferences: historyReferences,
    );
  }

  void publishMessages(List<JsonMap> items) {
    final event = SessionStreamEvent.fromJson({
      'protocolVersion': 2,
      'subscriptionId': 'subscription',
      'sessionId': 'session-test',
      'runtimeBootId': 'boot-test',
      'epoch': 'epoch',
      'seq': 0,
      'cursor': 'cursor',
      'type': 'snapshot',
      'payload': {'live': state.json, 'items': items},
    });
    updates.add(
      ConversationUpdate(
        state: reduceSessionEvent(
          ConversationState(
            sessionId: 'session-test',
            subscriptionId: 'subscription',
            ready: true,
          ),
          event,
        ),
        event: HostEvent(type: 'session-event', data: event.json),
      ),
    );
  }

  void controlChanged() {
    updates.add(
      ConversationUpdate(
        state: ConversationState(
          sessionId: 'session-test',
          live: state,
          ready: true,
        ),
        event: const HostEvent(
          type: 'control-changed',
          data: {'sessionId': 'session-test'},
        ),
      ),
    );
  }

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async =>
      testCapabilities ?? super.sessionCapabilities(sessionId, agent: agent);

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String? agent,
    JsonMap parameters = const {},
  }) async {
    if (action == 'steer' || action == 'queue-add') sends++;
    if (onSessionAction != null) return onSessionAction!(action, parameters);
    return ControlResult.fromJson({'accepted': true, 'requestId': 'req-alt'});
  }

  @override
  Future<ControlResult> approve(
    ControlContext context, {
    required Approval approval,
    String? decision,
    Object? nativeDecision,
    bool confirmExtendedScope = false,
  }) async {
    approves++;
    if (onApprove != null) return onApprove!();
    return super.approve(
      context,
      approval: approval,
      decision: decision,
      nativeDecision: nativeDecision,
      confirmExtendedScope: confirmExtendedScope,
    );
  }

  @override
  Future<ControlResult> answer(
    ControlContext context, {
    required UserQuestionRequest question,
    required Map<String, List<String>> answers,
    Map<String, String>? answerNotes,
  }) async {
    this.answers++;
    if (onAnswer != null) return onAnswer!();
    return super.answer(
      context,
      question: question,
      answers: answers,
      answerNotes: answerNotes,
    );
  }

  @override
  Future<ControlReceipt> receipt(String requestId) async {
    receiptChecks++;
    checkedReceiptIds.add(requestId);
    if (onReceipt != null) return onReceipt!(requestId);
    return super.receipt(requestId);
  }

  @override
  Future<List<PendingControl>> reconcilePending() async {
    pendingReconciles++;
    if (onReconcilePending != null) return onReconcilePending!();
    return super.reconcilePending();
  }
}

void main() {
  Future<_OutcomeTestClient> openConversation(
    WidgetTester tester, {
    Locale locale = const Locale('zh'),
    LiveState? live,
    SessionCapabilities? capabilities,
    bool settle = true,
    Duration frameDelay = const Duration(milliseconds: 200),
    String agent = 'codex',
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late _OutcomeTestClient client;
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        client = _OutcomeTestClient(connection)
          ..identity = Access.fromJson({
            'status': 'approved',
            'protocolVersion': 2,
            'bootId': 'boot-test',
            'experimentalEnabled': true,
            'device': {
              'id': 'device-test',
              'accessMode': 'full',
              'send': true,
              'approve': true,
              'advancedControl': true,
              'manage': true,
            },
          })
          ..state = live ?? idleLive()
          ..testCapabilities =
              capabilities ??
              SessionCapabilities.fromJson({
                'sessionId': 'session-test',
                'features': {
                  'send': {'available': true},
                  'steer': {'available': true},
                  'queue-add': {'available': true},
                  'stop': {'available': true},
                },
              })
          ..page = ConversationEventPage.fromJson({
            'events': [
              {
                'id': 'm1',
                'kind': 'user-message',
                'turn_id': 't1',
                'content': 'Check the layout',
              },
              {
                'id': 'm2',
                'kind': 'agent-message',
                'turn_id': 't1',
                'content': 'Looking into it now.',
              },
            ],
            'next_cursor': null,
          });
        return client;
      },
    );
    await host.connect('https://synthetic.example.test');
    final prefs = Preferences()..locale = locale;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hostProvider.overrideWith((_) => host),
          preferencesProvider.overrideWith((_) => prefs),
        ],
        child: MaterialApp(
          locale: locale,
          theme: buildAppTheme(Brightness.light),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: ConversationScreen(session: testSession(agent: agent)),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
      client.ready();
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(frameDelay);
      client.ready();
      await tester.pump();
      await tester.pump(frameDelay);
    }
    return client;
  }

  for (final phase in ['reconciling', 'unconfirmed']) {
    testWidgets('host phase $phase without a message does not use Slot B', (
      tester,
    ) async {
      final live = idleLive().merge({
        'executionMode': 'claude-managed',
        'reconciliation': {'phase': phase},
      });
      final client = await openConversation(
        tester,
        live: live,
        agent: 'claude-code',
      );
      final composer = find.byKey(const ValueKey('conversation-composer-body'));

      await tester.enterText(find.byType(TextField), 'Independent message');
      await tester.pumpAndSettle();
      final composeY = tester.getTopLeft(composer).dy;
      expect(
        tester
            .widget<ComposerCircleButton>(
              find.byKey(const ValueKey('composer-send')),
            )
            .onPressed,
        isNotNull,
      );
      expect(client.receiptChecks, 0);

      final next = phase == 'reconciling' ? 'unconfirmed' : 'reconciling';
      client.state = live.merge({
        'revision': 2,
        'reconciliation': {'phase': next},
      });
      client.ready();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('session-status-slot-b')), findsNothing);
      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      expect(find.text('结果未确认'), findsNothing);
      expect(find.text('核对中'), findsNothing);
      expect(tester.getTopLeft(composer).dy, closeTo(composeY, 0.5));
    });
  }

  testWidgets('legacy outcome hint without a message also stays silent', (
    tester,
  ) async {
    await openConversation(
      tester,
      live: idleLive().merge({
        'executionMode': 'claude-managed',
        'reason': 'control-outcome-unconfirmed',
      }),
      agent: 'claude-code',
    );
    expect(find.byKey(const ValueKey('session-status-slot-b')), findsNothing);
    expect(find.text('结果未确认'), findsNothing);
  });

  testWidgets(
    'a verified running Claude turn ignores host-only receipt phases',
    (tester) async {
      final live = idleLive().merge({
        'executionMode': 'claude-managed',
        'status': 'running',
        'turnId': 't1',
        'sendEnabled': false,
        'stopEnabled': true,
        'reason': 'control-outcome-unconfirmed',
      });
      final client = await openConversation(
        tester,
        live: live,
        agent: 'claude-code',
        settle: false,
      );
      expect(find.text('正在工作…'), findsOneWidget);
      expect(find.text('结果未确认'), findsNothing);
      for (final (index, phase) in [
        'reconciling',
        'unconfirmed',
        null,
      ].indexed) {
        client.state = live.merge({
          'revision': 2 + index,
          'reconciliation': phase == null ? null : {'phase': phase},
        });
        client.ready();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('正在工作…'), findsOneWidget);
        expect(find.text('结果未确认'), findsNothing);
        expect(find.text('核对中'), findsNothing);
        expect(
          find.byKey(const ValueKey('session-status-slot-b')),
          findsNothing,
        );
        expect(client.receiptChecks, 0);
      }
    },
  );

  testWidgets('host phase does not hide retry for the current unsent draft', (
    tester,
  ) async {
    final client = await openConversation(
      tester,
      live: idleLive().merge({
        'executionMode': 'claude-managed',
        'reconciliation': {'phase': 'unconfirmed'},
      }),
      agent: 'claude-code',
    );
    expect(find.text('结果未确认'), findsNothing);
    client.onSend = () async {
      throw const ApiException('busy', controlOutcome: 'not-dispatched');
    };
    await tester.enterText(find.byType(TextField), 'Current draft');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pumpAndSettle();
    expect(client.sends, 1);
    expect(find.text('结果未确认'), findsNothing);
    expect(find.text('未发送'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('conversation-not-dispatched-retry')),
      findsOneWidget,
    );
  });

  testWidgets(
    'running send keeps the composer anchored without a receipt notice',
    (tester) async {
      final inFlight = Completer<ControlResult>();
      final client = await openConversation(
        tester,
        settle: false,
        live: LiveState.fromJson({
          'sessionId': 'session-test',
          'revision': 2,
          'status': 'running',
          'turnId': 'turn-active',
          'sendEnabled': false,
          'stopEnabled': true,
        }),
      );
      client.onSessionAction = (_, _) => inFlight.future;

      final composerFinder = find.byKey(
        const ValueKey('conversation-composer-body'),
      );

      await tester.enterText(find.byType(TextField), '顺手把测试一起跑了');
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final before = tester.getRect(composerFinder);

      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pump(const Duration(milliseconds: 120));

      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      expect(
        find.byKey(const ValueKey('conversation-not-dispatched')),
        findsNothing,
      );
      final during = tester.getRect(composerFinder);
      expect(during.top, closeTo(before.top, 0.5));
      expect(during.bottom, closeTo(before.bottom, 0.5));

      inFlight.complete(
        ControlResult.fromJson({'accepted': true, 'requestId': 'req-steer'}),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(client.sends, 1);
      final after = tester.getRect(composerFinder);
      expect(after.bottom, closeTo(before.bottom, 0.5));
    },
  );

  testWidgets('receipt status follows only the exact native Claude message', (
    tester,
  ) async {
    late String requestId;
    const otherId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
    const content = 'Same text on two messages';
    final client = await openConversation(
      tester,
      locale: const Locale('en'),
      agent: 'claude-code',
      live: idleLive().merge({'executionMode': 'claude-managed'}),
    );
    final firstReceipt = Completer<ControlReceipt>();
    client.onReceipt = (_) => firstReceipt.future;
    client.onSend = () async {
      requestId = client.sentRequestId!;
      client.publishMessages([
        {
          'id': otherId,
          'turn_id': otherId,
          'kind': 'user-message',
          'content': content,
        },
        {
          'id': requestId,
          'turn_id': requestId,
          'kind': 'user-message',
          'content': content,
        },
      ]);
      throw ApiException(
        'request_timeout',
        controlOutcome: 'unknown',
        requestId: requestId,
      );
    };

    final composer = find.byKey(const ValueKey('conversation-composer-body'));
    final slot = find.byKey(const ValueKey('session-status-slot-b'));
    final unrelatedBadge = find.byKey(
      const ValueKey('message-receipt:$otherId'),
    );
    await tester.enterText(find.byType(TextField), content);
    await tester.pumpAndSettle();
    final composerBefore = tester.getRect(composer);
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(client.sends, 1);
    final badge = find.byKey(ValueKey('message-receipt:$requestId'));
    final bubble = find.byKey(ValueKey('user-message-bubble:$requestId'));
    expect(client.checkedReceiptIds, [requestId]);
    expect(
      find.byKey(const ValueKey('user-message-bubble:$otherId')),
      findsOneWidget,
    );
    expect(bubble, findsOneWidget);
    expect(unrelatedBadge, findsNothing);
    expect(badge, findsNothing);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<Text>(badge).data, 'Checking');
    expect(slot, findsNothing);
    final bubbleBefore = tester.getRect(bubble);
    expect(tester.getRect(composer), composerBefore);

    firstReceipt.complete(
      ControlReceipt.fromJson({'found': false, 'requestId': requestId}),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(badge).data, 'Checking');
    await tester.pump(const Duration(minutes: 2));
    expect(tester.widget<Text>(badge).data, 'Outcome unconfirmed');
    expect(unrelatedBadge, findsNothing);
    expect(tester.getRect(bubble), bubbleBefore);
    expect(tester.getRect(composer), composerBefore);
    expect(slot, findsNothing);

    // A later successful send archives the first receipt. Its label must
    // still clear before any unrelated checks have finished.
    client.onSend = null;
    await tester.enterText(find.byType(TextField), 'Send a different message');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pumpAndSettle();
    expect(client.sends, 2);
    expect(tester.widget<Text>(badge).data, 'Outcome unconfirmed');

    client.state = client.state.merge({
      'revision': 2,
      'reconciliation': {'phase': 'unconfirmed'},
    });
    client.ready();
    await tester.pump();
    expect(tester.widget<Text>(badge).data, 'Outcome unconfirmed');

    final settled = Completer<ControlReceipt>();
    final pendingStarted = Completer<void>();
    final pending = Completer<List<PendingControl>>();
    client.onReconcilePending = () {
      if (!pendingStarted.isCompleted) pendingStarted.complete();
      return pending.future;
    };
    client.onReceipt = (_) => settled.future;
    client.controlChanged();
    await tester.pump();
    expect(tester.widget<Text>(badge).data, 'Outcome unconfirmed');
    settled.complete(
      ControlReceipt.fromJson({
        'found': true,
        'requestId': requestId,
        'sessionId': 'session-test',
        'operation': 'send',
        'status': 'accepted',
      }),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(client.checkedReceiptIds.toSet(), {requestId});
    expect(pendingStarted.isCompleted, isTrue);
    expect(badge, findsNothing);
    expect(unrelatedBadge, findsNothing);
    expect(tester.getRect(bubble), bubbleBefore);
    expect(tester.getRect(composer), composerBefore);
    expect(client.sends, 2);
    pending.complete([]);
    await tester.pump(const Duration(milliseconds: 350));
    expect(badge, findsNothing);
  });

  testWidgets(
    'U140: local receipt row leaves Slot B silent and prevents replay',
    (tester) async {
      final firstReceipt = Completer<ControlReceipt>();
      final client = await openConversation(tester);
      client.onSend = () async {
        throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
          requestId: 'req-uncertain-1',
        );
      };
      client.onReceipt = (_) => firstReceipt.future;

      final composerFinder = find.byKey(
        const ValueKey('conversation-composer-body'),
      );
      final field = find.byType(TextField);
      final send = find.byKey(const ValueKey('composer-send'));
      const original = '请保留草稿';

      await tester.enterText(field, original);
      await tester.pumpAndSettle();
      final before = tester.getRect(composerFinder);

      await tester.tap(send);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 350));

      expect(client.sends, 1);
      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      expect(find.text('核对中'), findsOneWidget);
      expect(find.byKey(const ValueKey('outcome-slot-spinner')), findsNothing);
      expect(find.textContaining('不会自动重发'), findsNothing);
      expect(tester.widget<TextField>(field).enabled, isTrue);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(find.text(original), findsOneWidget);
      expect(tester.widget<ComposerCircleButton>(send).onPressed, isNull);
      expect(tester.getRect(composerFinder).top, closeTo(before.top, 0.5));
      expect(
        tester.getRect(composerFinder).bottom,
        closeTo(before.bottom, 0.5),
      );

      // A different draft is eligible even during the automatic check.
      await tester.enterText(field, '新的草稿');
      await tester.pump();
      expect(tester.widget<ComposerCircleButton>(send).onPressed, isNotNull);
      await tester.enterText(field, original);
      await tester.pump();
      expect(tester.widget<ComposerCircleButton>(send).onPressed, isNull);

      firstReceipt.complete(ControlReceipt.fromJson(const {'found': false}));
      await tester.pumpAndSettle();

      expect(client.sends, 1);
      expect(find.text('结果未确认'), findsNothing);
      expect(find.text('待核对'), findsNothing);
      expect(find.text('核对失败'), findsNothing);
      expect(find.text('核对'), findsNothing);
      expect(find.text('解锁输入'), findsNothing);
      expect(
        find.byKey(const ValueKey('conversation-verify-reconcile')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('uncertain-send-unlock')), findsNothing);
      expect(tester.getRect(composerFinder).top, closeTo(before.top, 0.5));
      expect(
        tester.getRect(composerFinder).bottom,
        closeTo(before.bottom, 0.5),
      );
      expect(tester.widget<ComposerCircleButton>(send).onPressed, isNull);
      await tester.tap(send, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(client.sends, 1);

      client.onSend = null;
      await tester.enterText(field, '继续发下一条');
      await tester.pump();
      expect(tester.widget<ComposerCircleButton>(send).onPressed, isNotNull);
      await tester.tap(send);
      await tester.pumpAndSettle();

      expect(client.sends, 2);
      expect(client.checkedReceiptIds, isNotEmpty);
      expect(client.checkedReceiptIds, everyElement('req-uncertain-1'));
      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    },
  );

  testWidgets(
    'confirmed not-dispatched receipt shows muted Slot B with manual Retry and never auto-replays',
    (tester) async {
      final client = await openConversation(tester);
      client.onSend = () async {
        throw const ApiException(
          'request_timeout',
          controlOutcome: 'unknown',
          requestId: 'req-not-sent',
        );
      };
      client.onReceipt = (id) async => ControlReceipt.fromJson({
        'found': true,
        'requestId': id,
        'sessionId': 'session-test',
        'operation': 'send',
        'status': 'not-dispatched',
      });

      final composerFinder = find.byKey(
        const ValueKey('conversation-composer-body'),
      );

      await tester.enterText(find.byType(TextField), '等会手动重发');
      await tester.pumpAndSettle();
      final before = tester.getRect(composerFinder);

      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();

      // Auto-reconcile confirmed not-dispatched -> muted Slot B 未发送 + 重试, never auto-replayed.
      expect(client.sends, 1);
      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      final notSentSlot = find.byKey(
        const ValueKey('conversation-not-dispatched'),
      );
      expect(notSentSlot, findsOneWidget);
      expect(
        find.descendant(of: notSentSlot, matching: find.text('未发送')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: notSentSlot, matching: find.text('重试')),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '等会手动重发',
      );
      expect(tester.getRect(composerFinder).top, closeTo(before.top, 0.5));
      expect(
        tester.getRect(composerFinder).bottom,
        closeTo(before.bottom, 0.5),
      );

      // Manual tap on 重试 sends once and clears the Slot B bar.
      client.onSend = null;
      await tester.tap(
        find.byKey(const ValueKey('conversation-not-dispatched-retry')),
      );
      await tester.pumpAndSettle();

      expect(client.sends, 2);
      expect(
        find.byKey(const ValueKey('conversation-not-dispatched')),
        findsNothing,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    },
  );

  testWidgets(
    'direct not-dispatched refusal shows 未发送 + 重试 immediately, keeps draft, clears on draft edit, and retries once manually',
    (tester) async {
      final client = await openConversation(tester);
      client.onSend = () async {
        throw const ApiException(
          'busy',
          controlOutcome: 'not-dispatched',
          requestId: 'req-refused-1',
        );
      };

      final composerFinder = find.byKey(
        const ValueKey('conversation-composer-body'),
      );

      await tester.enterText(find.byType(TextField), '直接被拒绝的草稿');
      await tester.pumpAndSettle();
      final before = tester.getRect(composerFinder);

      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();

      // Immediate not-dispatched refusal -> muted Slot B 未发送 + 重试, never auto-replayed.
      expect(client.sends, 1);
      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      final notSentSlot = find.byKey(
        const ValueKey('conversation-not-dispatched'),
      );
      expect(notSentSlot, findsOneWidget);
      expect(
        find.descendant(of: notSentSlot, matching: find.text('未发送')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: notSentSlot, matching: find.text('重试')),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '直接被拒绝的草稿',
      );
      expect(tester.getRect(composerFinder).top, closeTo(before.top, 0.5));
      expect(
        tester.getRect(composerFinder).bottom,
        closeTo(before.bottom, 0.5),
      );

      // Rewriting the draft clears 未发送 immediately.
      await tester.enterText(find.byType(TextField), '改写后的新草稿');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('conversation-not-dispatched')),
        findsNothing,
      );

      // Trigger direct refusal again, then tap manual 重试 to send once.
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();
      expect(client.sends, 2);
      expect(
        find.byKey(const ValueKey('conversation-not-dispatched')),
        findsOneWidget,
      );

      client.onSend = null;
      await tester.tap(
        find.byKey(const ValueKey('conversation-not-dispatched-retry')),
      );
      await tester.pumpAndSettle();

      expect(client.sends, 3);
      expect(
        find.byKey(const ValueKey('conversation-not-dispatched')),
        findsNothing,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    },
  );

  testWidgets(
    'sending a second message retains the prior uncertain requestId for read-only receipt checks without corrupting the new draft',
    (tester) async {
      final client = await openConversation(tester);
      client.onSend = () async {
        throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
          requestId: 'req-first-uncertain',
        );
      };
      client.onReceipt = (_) async =>
          ControlReceipt.fromJson(const {'found': false});

      await tester.enterText(find.byType(TextField), '第一条不确定消息');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();

      expect(client.sends, 1);
      expect(find.text('结果未确认'), findsNothing);

      // User writes and sends an independent 2nd message immediately.
      client.onSend = null;
      await tester.enterText(find.byType(TextField), '第二条独立消息');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();

      expect(client.sends, 2);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );

      // User starts typing a 3rd draft; background reconcile checks the 1st
      // message's preserved requestId read-only and settles it without
      // clearing the 3rd draft or replaying any send.
      await tester.enterText(find.byType(TextField), '第三条新草稿');
      await tester.pump();
      client.checkedReceiptIds.clear();
      client.onReceipt = (id) async => ControlReceipt.fromJson({
        'found': true,
        'requestId': id,
        'sessionId': 'session-test',
        'operation': 'send',
        'status': 'accepted',
      });

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      client.ready();
      await tester.pumpAndSettle();

      expect(client.checkedReceiptIds, contains('req-first-uncertain'));
      expect(client.sends, 2);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '第三条新草稿',
      );
    },
  );

  testWidgets(
    'approval card transitions from 核对中 to 结果未确认 on found: false while staying deduplicated with zero manual verify buttons',
    (tester) async {
      final receiptFlight = Completer<ControlReceipt>();
      final client = await openConversation(
        tester,
        settle: false,
        live: LiveState.fromJson({
          'sessionId': 'session-test',
          'revision': 3,
          'status': 'running',
          'turnId': 'turn-1',
          'sendEnabled': false,
          'stopEnabled': true,
          'approvals': [
            {
              'requestId': 'appr-1',
              'turnId': 'turn-1',
              'method': 'item/commandExecution/requestApproval',
              'supported': true,
              'toolName': 'Shell',
              'command': 'ls',
              'availableDecisions': ['accept', 'decline'],
            },
          ],
        }),
      );
      client.onApprove = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
        requestId: 'req-appr-1',
      );
      client.onReceipt = (_) => receiptFlight.future;

      await tester.tap(find.text('允许一次'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(client.approves, 1);
      expect(find.text('核对中'), findsWidgets);
      expect(find.byKey(const ValueKey('request-check')), findsNothing);
      expect(find.text('核对结果'), findsNothing);
      expect(find.text('允许一次'), findsNothing);

      // Receipt returns found: false -> transitions to terminal 结果未确认,
      // keeps decision buttons hidden (deduplicated) and zero auto-replay.
      receiptFlight.complete(ControlReceipt.fromJson(const {'found': false}));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(client.approves, 1);
      expect(find.text('结果未确认'), findsWidgets);
      expect(find.text('核对中'), findsNothing);
      expect(find.text('允许一次'), findsNothing);
      expect(find.byKey(const ValueKey('request-check')), findsNothing);
      expect(find.text('核对结果'), findsNothing);
    },
  );

  testWidgets(
    'question card transitions from 核对中 to 结果未确认 on found: false while staying deduplicated with zero manual verify buttons',
    (tester) async {
      final receiptFlight = Completer<ControlReceipt>();
      final client = await openConversation(
        tester,
        settle: false,
        live: LiveState.fromJson({
          'sessionId': 'session-test',
          'revision': 4,
          'status': 'running',
          'turnId': 'turn-q1',
          'sendEnabled': false,
          'stopEnabled': true,
          'questions': [
            {
              'requestId': 'q-1',
              'turnId': 'turn-q1',
              'method': 'item/tool/requestUserInput',
              'supported': true,
              'questions': [
                {
                  'id': 'env',
                  'header': 'Target',
                  'question': 'Which environment?',
                  'options': [
                    {'label': 'Staging', 'description': 'Pre-prod'},
                    {'label': 'Production', 'description': 'Live'},
                  ],
                },
              ],
            },
          ],
        }),
      );
      client.onAnswer = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
        requestId: 'req-q-1',
      );
      client.onReceipt = (_) => receiptFlight.future;

      await tester.tap(find.text('Staging'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('question-submit')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(client.answers, 1);
      expect(find.text('核对中'), findsWidgets);
      expect(find.text('提交'), findsNothing);
      expect(find.byKey(const ValueKey('request-check')), findsNothing);
      expect(find.text('核对结果'), findsNothing);

      // Receipt returns found: false -> transitions to terminal 结果未确认,
      // keeps submit hidden (deduplicated) and never auto-replays.
      receiptFlight.complete(ControlReceipt.fromJson(const {'found': false}));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(client.answers, 1);
      expect(find.text('结果未确认'), findsWidgets);
      expect(find.text('核对中'), findsNothing);
      expect(find.text('提交'), findsNothing);
      expect(find.byKey(const ValueKey('request-check')), findsNothing);
      expect(find.text('核对结果'), findsNothing);
    },
  );

  testWidgets(
    'OutcomeStatusSlot delays its spinner and keeps 44x44pt targets and opaque disabled styling',
    (tester) async {
      for (final brightness in Brightness.values) {
        final colors = brightness == Brightness.light
            ? AppColors.light
            : AppColors.dark;
        var retried = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: Center(
                child: OutcomeStatusSlot(
                  tone: OutcomeStatusTone.blue,
                  title: '核对中',
                  busy: true,
                  actions: [
                    OutcomeStatusAction(
                      key: const ValueKey('enabled-action'),
                      label: '重试',
                      onPressed: () => retried++,
                    ),
                    const OutcomeStatusAction(
                      key: ValueKey('dimmed-action'),
                      label: '重试',
                      onPressed: null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // Under 300ms: silent, no spinner.
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const ValueKey('outcome-slot-spinner')),
          findsNothing,
        );

        // At 300ms+: native spinner appears.
        await tester.pump(const Duration(milliseconds: 150));
        expect(
          find.byKey(const ValueKey('outcome-slot-spinner')),
          findsOneWidget,
        );

        // Hit targets >= 44x44pt and edge-tappable.
        for (final key in const [
          ValueKey('enabled-action'),
          ValueKey('dimmed-action'),
        ]) {
          final size = tester.getSize(find.byKey(key));
          expect(
            size.width,
            greaterThanOrEqualTo(44),
            reason: '$brightness $key',
          );
          expect(
            size.height,
            greaterThanOrEqualTo(44),
            reason: '$brightness $key',
          );
        }
        final enabledRect = tester.getRect(
          find.byKey(const ValueKey('enabled-action')),
        );
        await tester.tapAt(Offset(enabledRect.center.dx, enabledRect.top + 2));
        expect(retried, 1);

        // Keep the disabled action unclickable and readable in place (U16/U273).
        final action = find.byKey(const ValueKey('dimmed-action'));
        expect(action, findsOneWidget);
        expect(find.byType(Tooltip), findsNothing);
        expect(tester.widget<InkWell>(action).onTap, isNull);
        expect(
          find.descendant(of: action, matching: find.byType(Opacity)),
          findsNothing,
        );
        final capsule = tester.widget<Container>(
          find.descendant(of: action, matching: find.byType(Container)),
        );
        expect((capsule.decoration! as BoxDecoration).color, colors.surface2);
        expect((capsule.child! as Text).style!.color, colors.textTertiary);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    },
  );

  testWidgets(
    'draft B exposes retry while prior draft A keeps reading its original receipt ID',
    (tester) async {
      final client = await openConversation(tester);
      client.onSend = () async {
        client.pending = const [
          PendingControl(
            requestId: 'req-a-unsettled',
            kind: 'send',
            sessionId: 'session-test',
          ),
        ];
        throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
          requestId: 'req-a-unsettled',
        );
      };
      client.onReceipt = (_) async =>
          ControlReceipt.fromJson(const {'found': false});

      // Draft A keeps its receipt ID without creating a composer status.
      await tester.enterText(find.byType(TextField), '草稿 A 未知结果');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();

      expect(client.sends, 1);
      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      expect(find.text('结果未确认'), findsNothing);

      // 2. User edits draft to B and sends -> B explicitly receives not-dispatched
      //    while A's pending entry still remains unsettled.
      client.onSend = () async {
        throw const ApiException(
          'busy',
          controlOutcome: 'not-dispatched',
          requestId: 'req-b-refused',
        );
      };
      await tester.enterText(find.byType(TextField), '草稿 B 明确未发送');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();

      expect(client.sends, 2);
      // B alone has an actionable composer status.
      final notSentSlot = find.byKey(
        const ValueKey('conversation-not-dispatched'),
      );
      expect(notSentSlot, findsOneWidget);
      expect(
        find.descendant(of: notSentSlot, matching: find.text('未发送')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: notSentSlot, matching: find.text('重试')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '草稿 B 明确未发送',
      );

      // 3. Background reconcile continues reading A's original receipt ID without
      //    corrupting draft B or replaying A.
      client.checkedReceiptIds.clear();
      client.onReceipt = (id) async => ControlReceipt.fromJson({
        'found': true,
        'requestId': id,
        'sessionId': 'session-test',
        'operation': 'send',
        'status': 'accepted',
      });
      client.onReconcilePending = () async {
        client.pending = const [];
        return const [];
      };
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      client.ready();
      await tester.pumpAndSettle();

      expect(client.checkedReceiptIds, contains('req-a-unsettled'));
      expect(client.sends, 2);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '草稿 B 明确未发送',
      );
      expect(notSentSlot, findsOneWidget);
    },
  );

  testWidgets(
    'multiple approvals retain independent unconfirmed terminal state per native interaction key',
    (tester) async {
      final approvalA = Approval.fromJson({
        'requestId': 'appr-a',
        'turnId': 'turn-1',
        'method': 'item/commandExecution/requestApproval',
        'supported': true,
        'toolName': 'Shell',
        'command': 'echo A',
        'availableDecisions': ['accept', 'decline'],
      });
      final approvalB = Approval.fromJson({
        'requestId': 'appr-b',
        'turnId': 'turn-1',
        'method': 'item/commandExecution/requestApproval',
        'supported': true,
        'toolName': 'Shell',
        'command': 'echo B',
        'availableDecisions': ['accept', 'decline'],
      });

      late _OutcomeTestClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) {
          client = _OutcomeTestClient(connection)
            ..identity = approvedAccess()
            ..state = LiveState.fromJson({
              'sessionId': 'session-test',
              'revision': 5,
              'status': 'running',
              'turnId': 'turn-1',
              'sendEnabled': false,
              'stopEnabled': true,
              'approvals': [approvalA.json, approvalB.json],
            })
            ..onReceipt = (_) async =>
                ControlReceipt.fromJson(const {'found': false});
          return client;
        },
      );
      await host.connect('https://synthetic.example.test');
      final controller = ConversationController(
        host,
        testSession(),
        watch: false,
      );
      addTearDown(() {
        controller.dispose();
        host.dispose();
      });
      await controller.initialize();
      controller.connected = true;

      // 1. Approval A enters unknown -> receipt returns found: false -> terminal 结果未确认.
      client.onApprove = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
        requestId: 'req-appr-a',
      );
      await expectLater(
        controller.approve(approvalA, decision: 'accept'),
        throwsA(isA<ApiException>()),
      );
      await controller.reconcile();
      expect(controller.approvalChecking(approvalA), isTrue);
      expect(controller.approvalUnconfirmed(approvalA), isTrue);
      expect(controller.approvalCurrent(approvalA), isFalse);
      expect(
        approvalCardState(
          controller,
          approvalA,
          choicesForApproval(controller, approvalA),
        ),
        RequestCardState.checking,
      );
      expect(controller.approvalCurrent(approvalB), isTrue);

      // 2. Approval B enters unknown -> receipt returns found: false -> A MUST NOT revert to pending.
      client.onApprove = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
        requestId: 'req-appr-b',
      );
      await expectLater(
        controller.approve(approvalB, decision: 'accept'),
        throwsA(isA<ApiException>()),
      );
      await controller.reconcile();

      expect(controller.approvalChecking(approvalA), isTrue);
      expect(controller.approvalUnconfirmed(approvalA), isTrue);
      expect(controller.approvalCurrent(approvalA), isFalse);
      expect(
        approvalCardState(
          controller,
          approvalA,
          choicesForApproval(controller, approvalA),
        ),
        RequestCardState.checking,
      );

      expect(controller.approvalChecking(approvalB), isTrue);
      expect(controller.approvalUnconfirmed(approvalB), isTrue);
      expect(controller.approvalCurrent(approvalB), isFalse);
      expect(
        approvalCardState(
          controller,
          approvalB,
          choicesForApproval(controller, approvalB),
        ),
        RequestCardState.checking,
      );

      expect(
        controller.visibleInteractionReceiptIds,
        containsAll(['req-appr-a', 'req-appr-b']),
      );

      // Re-submitting A is refused locally without dispatching another approve call.
      final approvesBefore = client.approves;
      expect(
        () => controller.approve(approvalA, decision: 'accept'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.controlOutcome,
            'controlOutcome',
            'not-dispatched',
          ),
        ),
      );
      expect(client.approves, approvesBefore);

      // Render InteractionScreen and assert both cards show 结果未确认 with zero decision buttons.
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          theme: buildAppTheme(Brightness.light),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: InteractionScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('echo A'), findsOneWidget);
      expect(find.text('echo B'), findsOneWidget);
      expect(find.text('结果未确认'), findsAtLeastNWidgets(2));
      expect(find.text('核对中'), findsNothing);
      expect(find.text('允许一次'), findsNothing);
    },
  );

  test(
    'multiple questions retain independent unconfirmed terminal state per native interaction key',
    () async {
      final questionA = UserQuestionRequest.fromJson({
        'requestId': 'q-a',
        'turnId': 'turn-q',
        'method': 'item/tool/requestUserInput',
        'supported': true,
        'questions': [
          {
            'id': 'q1',
            'question': 'First question?',
            'options': [
              {'label': 'Yes'},
            ],
          },
        ],
      });
      final questionB = UserQuestionRequest.fromJson({
        'requestId': 'q-b',
        'turnId': 'turn-q',
        'method': 'item/tool/requestUserInput',
        'supported': true,
        'questions': [
          {
            'id': 'q2',
            'question': 'Second question?',
            'options': [
              {'label': 'No'},
            ],
          },
        ],
      });

      late _OutcomeTestClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) {
          client = _OutcomeTestClient(connection)
            ..identity = approvedAccess()
            ..state = LiveState.fromJson({
              'sessionId': 'session-test',
              'revision': 6,
              'status': 'running',
              'turnId': 'turn-q',
              'sendEnabled': false,
              'stopEnabled': true,
              'questions': [questionA.json, questionB.json],
            })
            ..onReceipt = (_) async =>
                ControlReceipt.fromJson(const {'found': false});
          return client;
        },
      );
      await host.connect('https://synthetic.example.test');
      final controller = ConversationController(
        host,
        testSession(),
        watch: false,
      );
      addTearDown(() {
        controller.dispose();
        host.dispose();
      });
      await controller.initialize();
      controller.connected = true;

      client.onAnswer = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
        requestId: 'req-q-a',
      );
      await expectLater(
        controller.answer(questionA, const {
          'q1': ['Yes'],
        }),
        throwsA(isA<ApiException>()),
      );
      await controller.reconcile();
      expect(controller.questionUnconfirmed(questionA), isTrue);
      expect(controller.questionCurrent(questionA), isFalse);

      client.onAnswer = () async => throw const ApiException(
        'network_unknown',
        controlOutcome: 'unknown',
        requestId: 'req-q-b',
      );
      await expectLater(
        controller.answer(questionB, const {
          'q2': ['No'],
        }),
        throwsA(isA<ApiException>()),
      );
      await controller.reconcile();

      expect(controller.questionChecking(questionA), isTrue);
      expect(controller.questionUnconfirmed(questionA), isTrue);
      expect(controller.questionCurrent(questionA), isFalse);
      expect(
        questionCardState(controller, questionA),
        RequestCardState.checking,
      );

      expect(controller.questionChecking(questionB), isTrue);
      expect(controller.questionUnconfirmed(questionB), isTrue);
      expect(controller.questionCurrent(questionB), isFalse);
      expect(
        questionCardState(controller, questionB),
        RequestCardState.checking,
      );

      expect(
        controller.visibleInteractionReceiptIds,
        containsAll(['req-q-a', 'req-q-b']),
      );

      final answersBefore = client.answers;
      expect(
        () => controller.answer(questionA, const {
          'q1': ['Yes'],
        }),
        throwsA(
          isA<ApiException>().having(
            (e) => e.controlOutcome,
            'controlOutcome',
            'not-dispatched',
          ),
        ),
      );
      expect(client.answers, answersBefore);
    },
  );
}
