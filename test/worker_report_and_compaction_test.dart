import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_header.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/worker_report_card.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/compaction_boundary.dart';
import 'package:agentkib_remote/ui/tool_activity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _ReportClient extends FakeHostClient {
  _ReportClient(super.connection);

  List<Map<String, Object?>> catalogSessions = [
    testSession(agent: 'claude-code').json,
    {
      'id': 'worker-session-a',
      'workspace_id': 'workspace-test',
      'agent': 'codex',
      'title': 'Worker A · Auth Fix',
      'availability': 'readable',
    },
    {
      'id': 'worker-session-b',
      'workspace_id': 'workspace-test',
      'agent': 'claude-code',
      'title': 'Worker B · UI Polish',
      'availability': 'readable',
    },
  ];

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'workspaces': [
      {'id': 'workspace-test', 'name': 'Synthetic'},
    ],
    'sessions': catalogSessions,
  });

  Completer<ControlReceipt>? pendingReceipt;
  final receiptRequests = <String>[];

  @override
  Future<ControlReceipt> receipt(String requestId) async {
    receiptRequests.add(requestId);
    if (pendingReceipt != null) return pendingReceipt!.future;
    return ControlReceipt.fromJson(const {'found': false});
  }

  void disconnect() => updates.add(
    ConversationUpdate(
      state: ConversationState(sessionId: 'session-test', live: state),
      event: const HostEvent(type: 'disconnected'),
      connected: false,
    ),
  );
}

void main() {
  var seq = 0;

  Future<_ReportClient> openConversation(
    WidgetTester tester, {
    List<Map<String, Object?>> events = const [],
    LiveState? live,
    Future<ControlResult> Function()? onSend,
    Locale locale = const Locale('en'),
  }) async {
    seq++;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    SharedPreferences.setMockInitialValues({});
    final secrets = MemorySecrets();
    late _ReportClient client;
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) {
        client = _ReportClient(connection)
          ..identity = Access.fromJson({
            'status': 'approved',
            'bootId': 'boot-neon7-$seq',
            'protocolVersion': 2,
            'csrfToken': 'csrf-neon7',
            'experimentalEnabled': true,
            'device': {
              'id': 'phone-neon7',
              'name': 'iPhone',
              'send': true,
              'approve': true,
              'manage': true,
              'files': true,
              'attachments': true,
              'advancedControl': true,
            },
          })
          ..state = live ?? idleLive()
          ..page = ConversationEventPage.fromJson({
            'events': events,
            'next_cursor': null,
          })
          ..onSend = onSend;
        return client;
      },
    );
    await host.connect('https://neon7-$seq.example.test', name: 'Lead Mac');
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        key: ValueKey('neon7-scope-$seq'),
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          hostProvider.overrideWith((ref) => host),
          preferencesProvider.overrideWith(
            (ref) => Preferences()..locale = locale,
          ),
        ],
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          darkTheme: buildAppTheme(Brightness.dark),
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ConversationScreen(
            key: ValueKey('neon7-conv-$seq'),
            session: testSession(agent: 'claude-code'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
    return client;
  }

  group('U56 #4 Worker reply folding threshold', () {
    test('does not fold replies within 6 lines and 320 chars', () {
      expect(shouldFoldWorkerReply(''), isFalse);
      expect(shouldFoldWorkerReply('Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6'), isFalse);
      expect(shouldFoldWorkerReply('a' * 320), isFalse);
      expect(shouldFoldWorkerReply('${'中' * 320}\n'), isFalse);
    });

    test('folds replies exceeding 6 lines or 320 chars', () {
      expect(
        shouldFoldWorkerReply('L1\nL2\nL3\nL4\nL5\nL6\nL7'),
        isTrue,
      );
      expect(shouldFoldWorkerReply('a' * 321), isTrue);
      expect(shouldFoldWorkerReply('中' * 321), isTrue);
    });
  });

  group('Worker report cards (U56 #3 & #4)', () {
    testWidgets(
      'renders all 14 WorkerReportKinds from shared fixture and keeps non-delivery message as ordinary bubble',
      (tester) async {
        final raw = jsonDecode(
          File('packages/agentkib_client/fixtures/worker-reports.json')
              .readAsStringSync(),
        ) as Map<String, Object?>;
        final events = (raw['events'] as List)
            .cast<Map<String, Object?>>()
            .toList();

        // Render each fixture event cleanly on phone width without errors.
        for (final event in events) {
          final item = ConversationItem.fromJson(event);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: MessageCard(item: item, paneWidth: 358),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: item.id);

          if (item.id == 'message-without-delivery') {
            expect(find.byType(WorkerReportCard), findsNothing);
            expect(
              find.textContaining(
                '[AgentKib report] This ordinary message has no recorded delivery.',
              ),
              findsOneWidget,
            );
          } else {
            expect(
              find.byType(WorkerReportCard),
              findsOneWidget,
              reason: item.id,
            );
            // Structured report card must not dump the raw [AgentKib report] wire envelope.
            expect(
              find.textContaining('[AgentKib report'),
              findsNothing,
              reason: item.id,
            );
            expect(
              find.textContaining('Use worker_read'),
              findsNothing,
              reason: item.id,
            );
          }
        }
      },
    );

    testWidgets(
      'short reply shows directly while long reply folds to 4 lines and toggles in place',
      (tester) async {
        final shortReply = 'Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6';
        final longReply =
            'Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6\nLine 7 extra detail';

        await openConversation(
          tester,
          events: [
            {
              'id': 'rep-short',
              'kind': 'user-message',
              'timestamp': '2026-11-27T09:00:00Z',
              'content': '[AgentKib report]',
              'attachment_count': 0,
              'truncated': false,
              'worker_reports': {
                'reportId': 'r-short',
                'parts': [
                  {
                    'kind': 'turn-ended',
                    'workerSessionId': 'worker-session-a',
                    'workerName': 'Worker Short',
                    'agent': 'codex',
                    'occurredAt': '2026-11-27T09:00:00Z',
                    'requiresUser': false,
                    'outcome': 'completed',
                    'durationMs': 45000,
                    'reply': shortReply,
                  },
                ],
              },
            },
            {
              'id': 'rep-long',
              'kind': 'user-message',
              'timestamp': '2026-11-27T09:05:00Z',
              'content': '[AgentKib report]',
              'attachment_count': 0,
              'truncated': false,
              'worker_reports': {
                'reportId': 'r-long',
                'parts': [
                  {
                    'kind': 'turn-ended',
                    'workerSessionId': 'worker-session-b',
                    'workerName': 'Worker Long',
                    'agent': 'claude-code',
                    'occurredAt': '2026-11-27T09:05:00Z',
                    'requiresUser': false,
                    'outcome': 'completed',
                    'durationMs': 90000,
                    'reply': longReply,
                  },
                ],
              },
            },
          ],
        );

        // Only the long reply gets a fold toggle button.
        final toggle = find.byKey(const ValueKey('worker-reply-toggle'));
        expect(toggle, findsOneWidget);
        expect(find.byKey(const ValueKey('worker-reply-collapsed')), findsOneWidget);
        expect(find.text('Show full reply'), findsOneWidget);

        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('worker-reply-collapsed')), findsNothing);
        expect(find.text('Show less'), findsOneWidget);

        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('worker-reply-collapsed')), findsOneWidget);
      },
    );

    testWidgets(
      'batch pins urgent parts expanded on top, folds >4 normal parts, and opens worker session',
      (tester) async {
        final normalParts = [
          for (var i = 1; i <= 6; i++)
            {
              'kind': 'turn-ended',
              'workerSessionId': 'worker-n-$i',
              'workerName': 'Worker N$i',
              'agent': 'codex',
              'occurredAt': '2026-11-27T09:0$i:00Z',
              'requiresUser': false,
              'outcome': 'completed',
              'durationMs': i * 15000,
              'reply': 'Summary for task $i.',
            },
        ];
        final urgentPart = {
          'kind': 'waiting-approval',
          'workerSessionId': 'worker-session-b',
          'workerName': 'Worker Urgent',
          'agent': 'claude-code',
          'occurredAt': '2026-11-27T09:09:00Z',
          'requiresUser': true,
          'delegable': false,
          'waitingItems': [
            {'kind': 'command', 'summary': 'git push origin main'},
          ],
        };

        await openConversation(
          tester,
          events: [
            {
              'id': 'batch-7',
              'kind': 'user-message',
              'timestamp': '2026-11-27T09:10:00Z',
              'content': '[AgentKib report]',
              'attachment_count': 0,
              'truncated': false,
              'worker_reports': {
                'reportId': 'r-batch-7',
                'omittedDetails': true,
                'parts': [...normalParts, urgentPart],
              },
            },
          ],
        );

        expect(find.text('7 Worker reports'), findsOneWidget);
        final urgentFinder = find.byKey(
          const ValueKey('worker-report-urgent:worker-session-b:waiting-approval'),
        );
        expect(urgentFinder, findsOneWidget);
        expect(find.text('Worker B · UI Polish'), findsOneWidget);
        expect(find.text('git push origin main'), findsOneWidget);
        // Urgent item sits above the first normal row.
        expect(
          tester.getTopLeft(urgentFinder).dy,
          lessThan(tester.getTopLeft(find.text('Worker N1')).dy),
        );

        // First 4 normal items visible; N5 and N6 folded under batch toggle.
        expect(find.text('Worker N4'), findsOneWidget);
        expect(find.text('Worker N5'), findsNothing);
        final moreBtn = find.byKey(const ValueKey('worker-report-batch-toggle'));
        expect(moreBtn, findsOneWidget);
        expect(find.text('Show 2 more reports'), findsOneWidget);

        await tester.ensureVisible(moreBtn);
        await tester.tap(moreBtn);
        await tester.pumpAndSettle();
        expect(find.text('Worker N5'), findsOneWidget);
        expect(find.text('Worker N6'), findsOneWidget);
        expect(
          find.textContaining('Details were omitted from some long reports'),
          findsOneWidget,
        );

        // Tapping "Handle" navigates to worker-session-b in host.catalog.
        final handleBtn = find.byKey(const ValueKey('worker-report-handle'));
        await tester.ensureVisible(handleBtn);
        await tester.tap(handleBtn);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ConversationHeader),
            matching: find.text('Worker B · UI Polish'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'displays workerRoleLabel badge on single and merged batch report cards and omits it when absent',
      (tester) async {
        final singleItem = ConversationItem.fromJson({
          'id': 'rep-role-single',
          'kind': 'user-message',
          'timestamp': '2026-11-28T09:00:00Z',
          'content': '[AgentKib report]',
          'attachment_count': 0,
          'truncated': false,
          'worker_reports': {
            'reportId': 'r-role-single',
            'parts': [
              {
                'kind': 'turn-ended',
                'workerSessionId': 'worker-role-1',
                'workerName': 'Worker QA',
                'workerRoleLabel': '测试工程师',
                'agent': 'codex',
                'occurredAt': '2026-11-28T09:00:00Z',
                'requiresUser': false,
                'outcome': 'completed',
                'reply': 'All acceptance checks passed.',
              },
            ],
          },
        });

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            theme: buildAppTheme(Brightness.light),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: MessageCard(item: singleItem, paneWidth: 358),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('worker-report-role:worker-role-1')),
          findsOneWidget,
        );
        expect(find.text('测试工程师'), findsOneWidget);

        // Merged batch: urgent with role, normal with role, normal without role.
        final batchItem = ConversationItem.fromJson({
          'id': 'rep-role-batch',
          'kind': 'user-message',
          'timestamp': '2026-11-28T09:10:00Z',
          'content': '[AgentKib report]',
          'attachment_count': 0,
          'truncated': false,
          'worker_reports': {
            'reportId': 'r-role-batch',
            'parts': [
              {
                'kind': 'waiting-approval',
                'workerSessionId': 'worker-urgent-role',
                'workerName': 'Worker Release',
                'workerRoleLabel': '发布工程师',
                'agent': 'claude-code',
                'occurredAt': '2026-11-28T09:08:00Z',
                'requiresUser': true,
                'waitingItems': [
                  {'kind': 'command', 'summary': 'git tag v1.2.0'},
                ],
              },
              {
                'kind': 'turn-ended',
                'workerSessionId': 'worker-normal-role',
                'workerName': 'Worker Backend',
                'workerRoleLabel': '后端工程师',
                'agent': 'codex',
                'occurredAt': '2026-11-28T09:09:00Z',
                'requiresUser': false,
                'outcome': 'completed',
                'reply': 'API schema synced.',
              },
              {
                'kind': 'turn-ended',
                'workerSessionId': 'worker-no-role',
                'workerName': 'Worker Plain',
                'agent': 'codex',
                'occurredAt': '2026-11-28T09:10:00Z',
                'requiresUser': false,
                'outcome': 'completed',
                'reply': 'Cleanup finished.',
              },
            ],
          },
        });

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            theme: buildAppTheme(Brightness.light),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: MessageCard(item: batchItem, paneWidth: 358),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('worker-report-role:worker-urgent-role')),
          findsOneWidget,
        );
        expect(find.text('发布工程师'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('worker-report-role:worker-normal-role')),
          findsOneWidget,
        );
        expect(find.text('后端工程师'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('worker-report-role:worker-no-role')),
          findsNothing,
        );
      },
    );
  });

  group('Context compaction boundary (P0-6)', () {
    testWidgets(
      'renders auto, manual, and unknown boundaries from shared fixture without crashing on null content',
      (tester) async {
        final raw = jsonDecode(
          File(
            'packages/agentkib_client/fixtures/conversation-compaction-boundaries.json',
          ).readAsStringSync(),
        ) as Map<String, Object?>;
        final claudeEvents = ((raw['claudeCode'] as Map)['events'] as List)
            .cast<Map<String, Object?>>();
        final codexEvents = ((raw['codex'] as Map)['events'] as List)
            .cast<Map<String, Object?>>();

        await openConversation(
          tester,
          events: [...claudeEvents, ...codexEvents],
        );

        expect(find.byType(CompactionBoundaryDivider), findsNWidgets(3));
        expect(find.byType(ToolActivityGroup), findsNothing);
        expect(find.textContaining('(auto)'), findsOneWidget);
        expect(find.textContaining('(manual)'), findsOneWidget);
        // Unknown trigger omits parenthetical.
        final unknownDivider = tester.widget<CompactionBoundaryDivider>(
          find.byType(CompactionBoundaryDivider).last,
        );
        expect(unknownDivider.item.compactionTrigger, 'unknown');
        expect(find.textContaining('(unknown)'), findsNothing);
      },
    );
  });

  group('PR #55 polish & terminology cleanup', () {
    testWidgets(
      'terminal approval keeps its notice while the receipt stays on the message',
      (tester) async {
        await openConversation(
          tester,
          live: LiveState.fromJson({
            'sessionId': 'session-test',
            'revision': 2,
            'status': 'waiting',
            'executionMode': 'claude-follower',
            'sendEnabled': false,
            'stopEnabled': false,
            'terminalHandover': {'remoteAvailable': true},
            'approvals': [
              {
                'requestId': 'appr-1',
                'turnId': 'turn-1',
                'supported': false,
                'method': 'item/commandExecution/requestApproval',
                'toolName': 'Bash',
                'command': 'git push',
              },
            ],
          }),
        );

        expect(
          find.byKey(const ValueKey('card-terminal-handover-bar')),
          findsOneWidget,
        );
        expect(find.text('In terminal'), findsOneWidget);
        expect(find.text('Take over to continue here.'), findsNothing);
        expect(find.textContaining('Occupied by a terminal'), findsNothing);

        final receiptFlight = Completer<ControlReceipt>();
        final client = await openConversation(
          tester,
          onSend: () async => throw const ApiException(
            'network_unknown',
            controlOutcome: 'unknown',
            requestId: 'req-missing',
          ),
        );
        client.pendingReceipt = receiptFlight;
        await tester.enterText(find.byType(TextField), 'Pending draft');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('composer-send')));
        // Keep the receipt lookup in flight beyond the old slot delay.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 350));

        expect(client.receiptRequests, contains('req-missing'));
        expect(client.sends, 1);
        expect(find.text('Checking'), findsOneWidget);
        expect(find.text('Draft kept'), findsNothing);
        expect(
          find.textContaining('will not be sent again automatically'),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('outcome-slot-spinner')),
          findsNothing,
        );

        client.disconnect();
        await tester.pumpAndSettle();
        client.ready();
        await tester.pump();
        receiptFlight.complete(ControlReceipt.fromJson(const {'found': false}));
        await tester.pumpAndSettle();

        expect(find.text('Outcome unconfirmed'), findsNothing);
        expect(client.sends, 1);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
        expect(
          find.byKey(const ValueKey('uncertain-send-unlock')),
          findsNothing,
        );
        expect(find.text('Unlock input'), findsNothing);
        expect(
          find.textContaining('will not be sent again automatically'),
          findsNothing,
        );
        expect(find.text('Draft kept'), findsNothing);
      },
    );

    test('ordinary Chinese UI l10n files avoid 主机 and 宿主机', () {
      for (final path in [
        'lib/l10n/app_zh.arb',
        'lib/l10n/app_zh_Hant.arb',
      ]) {
        final content = File(path).readAsStringSync();
        expect(content, isNot(contains('主机')), reason: path);
        expect(content, isNot(contains('主機')), reason: path);
        expect(content, isNot(contains('宿主机')), reason: path);
        expect(content, isNot(contains('宿主機')), reason: path);
      }
    });
  });
}
