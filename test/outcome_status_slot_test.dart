import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/outcome_status_slot.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/verify_card.dart';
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
  SessionCapabilities? testCapabilities;
  int receiptChecks = 0;
  int pendingReconciles = 0;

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
  Future<ControlReceipt> receipt(String requestId) async {
    receiptChecks++;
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
          home: ConversationScreen(session: testSession()),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
      client.ready();
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      client.ready();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }
    return client;
  }

  testWidgets(
    'running send keeps composer anchored with zero VerifyCard or Slot B',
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

      expect(find.byType(VerifyCard), findsNothing);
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

  testWidgets(
    'Slot B checking -> unverified -> failed unlocks without replay or composer shift',
    (tester) async {
      final firstReceipt = Completer<ControlReceipt>();
      final client = await openConversation(tester);
      client.onSend = () async {
        client.pending = const [
          PendingControl(
            requestId: 'req-uncertain-1',
            kind: 'send',
            sessionId: 'session-test',
          ),
        ];
        throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
          requestId: 'req-uncertain-1',
        );
      };
      var calls = 0;
      client.onReceipt = (_) {
        calls++;
        if (calls == 1) return firstReceipt.future;
        return Future.value(ControlReceipt.fromJson(const {'found': false}));
      };

      final composerFinder = find.byKey(
        const ValueKey('conversation-composer-body'),
      );

      await tester.enterText(find.byType(TextField), '请保留草稿');
      await tester.pumpAndSettle();
      final before = tester.getRect(composerFinder);

      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 350));

      // Active auto-check (>=300ms): blue Slot B shows 核对中 with spinner, no buttons.
      expect(client.sends, 1);
      expect(find.byType(VerifyCard), findsNothing);
      final slot = find.byKey(const ValueKey('conversation-verify'));
      expect(slot, findsOneWidget);
      expect(
        find.descendant(of: slot, matching: find.text('核对中')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('outcome-slot-spinner')), findsOneWidget);
      expect(find.textContaining('不会自动重发'), findsNothing);
      expect(tester.getRect(composerFinder).top, closeTo(before.top, 0.5));
      expect(
        tester.getRect(composerFinder).bottom,
        closeTo(before.bottom, 0.5),
      );

      // Receipt still pending on host -> amber Slot B shows 待核对 + 核对 button.
      firstReceipt.complete(
        ControlReceipt.fromJson(const {
          'found': true,
          'requestId': 'req-uncertain-1',
          'sessionId': 'session-test',
          'operation': 'send',
          'status': 'pending',
        }),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: slot, matching: find.text('待核对')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: slot, matching: find.text('核对')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('uncertain-send-unlock')),
        findsNothing,
      );
      expect(tester.getRect(composerFinder).top, closeTo(before.top, 0.5));
      expect(
        tester.getRect(composerFinder).bottom,
        closeTo(before.bottom, 0.5),
      );

      // Manual tap on 核对 clears host pending & receipt missing -> red Slot B 核对失败 + 核对 + 解锁输入.
      client.pending = const [];
      await tester.tap(
        find.byKey(const ValueKey('conversation-verify-reconcile')),
      );
      await tester.pumpAndSettle();

      expect(client.sends, 1);
      expect(client.receiptChecks, greaterThanOrEqualTo(2));
      expect(client.pendingReconciles, greaterThanOrEqualTo(1));
      expect(
        find.descendant(of: slot, matching: find.text('核对失败')),
        findsOneWidget,
      );
      final unlock = find.byKey(const ValueKey('uncertain-send-unlock'));
      expect(unlock, findsOneWidget);
      expect(
        find.descendant(of: slot, matching: find.text('解锁输入')),
        findsOneWidget,
      );
      expect(tester.getRect(composerFinder).top, closeTo(before.top, 0.5));
      expect(
        tester.getRect(composerFinder).bottom,
        closeTo(before.bottom, 0.5),
      );

      // Tapping 解锁输入 clears guard without replaying and keeps draft.
      await tester.tap(unlock);
      await tester.pumpAndSettle();

      expect(client.sends, 1);
      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '请保留草稿',
      );
      expect(
        tester
            .widget<ComposerCircleButton>(
              find.byKey(const ValueKey('composer-send')),
            )
            .onPressed,
        isNotNull,
      );
      expect(tester.getRect(composerFinder).top, closeTo(before.top, 0.5));
      expect(
        tester.getRect(composerFinder).bottom,
        closeTo(before.bottom, 0.5),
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
    'OutcomeStatusSlot obeys U44 300ms spinner delay and U16 silent dimming',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: const Scaffold(
            body: Center(
              child: OutcomeStatusSlot(
                tone: OutcomeStatusTone.blue,
                title: '核对中',
                busy: true,
                actions: [
                  OutcomeStatusAction(
                    key: ValueKey('dimmed-action'),
                    label: '核对',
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
      expect(find.byKey(const ValueKey('outcome-slot-spinner')), findsNothing);

      // At 300ms+: native spinner appears.
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const ValueKey('outcome-slot-spinner')), findsOneWidget);

      // Disabled action stays in place silently dimmed (U16, no Tooltip).
      final action = find.byKey(const ValueKey('dimmed-action'));
      expect(action, findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);
      final opacity = tester.widget<Opacity>(
        find.descendant(of: action, matching: find.byType(Opacity)),
      );
      expect(opacity.opacity, closeTo(0.38, 0.01));
    },
  );
}
