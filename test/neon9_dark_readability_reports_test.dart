import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/advanced_screen.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/worker_report_card.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _AgentSettingsClient extends FakeHostClient {
  _AgentSettingsClient(super.connection, {required this.agent});

  final String agent;
  int settingsReads = 0;
  int revision = 1;
  JsonMap? lastParameters;

  SessionSettings _makeSettings() => SessionSettings.fromJson({
    'sessionId': 'session-test',
    'revision': revision,
    'available': true,
    'current': {
      'modelId': 'm1',
      'effort': 'high',
      'permissionMode': agent == 'devin' ? 'accept-edits' : 'default',
    },
    'writable': {
      'model': {'available': true},
      'effort': {'available': true},
      'permissionMode': {'available': true},
    },
    'options': {
      'models': [
        {
          'id': 'm1',
          'name': 'Model One',
          'efforts': ['low', 'high'],
        },
      ],
      'permissionModes': agent == 'devin'
          ? [
              {'id': 'accept-edits', 'name': 'Accept edits'},
              {'id': 'auto', 'name': 'Auto'},
              {'id': 'smart', 'name': 'Smart'},
            ]
          : [
              {'id': 'default', 'name': 'Default'},
              {'id': 'accept-edits', 'name': 'Accept edits'},
              {'id': 'plan', 'name': 'Plan'},
            ],
      'policies': [
        {'id': 'workspace-write-on-request', 'name': 'Ask for approval'},
      ],
      'collaborationModes': [
        {'id': 'default', 'name': 'Default'},
      ],
      'serviceTiers': [
        {'id': 'default', 'name': 'Default'},
      ],
    },
  });

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'executionMode': agent == 'devin'
        ? 'devin-print'
        : 'antigravity-acp-managed',
    'features': {
      'settings': {'available': true},
      'settings-state': {'available': true},
    },
  });

  @override
  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async {
    settingsReads++;
    return _makeSettings();
  }

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    lastParameters = parameters;
    return ControlResult.fromJson({'accepted': true, 'requestId': 'req-1'});
  }
}

void main() {
  test('P2-1 AppText.rowSubtitle and AppText.meta define default line height 1.4', () {
    expect(AppText.rowSubtitle.height, 1.4);
    expect(AppText.meta.height, 1.4);
  });

  testWidgets(
    'P1-3 DelayedSpinner stays hidden before 300ms and shows LiquidGlassActivityIndicator at 300ms',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: DelayedSpinner())),
      );
      expect(find.byType(LiquidGlassActivityIndicator), findsNothing);

      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(LiquidGlassActivityIndicator), findsNothing);

      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(LiquidGlassActivityIndicator), findsOneWidget);
    },
  );

  testWidgets('P0-2 urgent batch report card preserves translucent dark waiting tint and readable textSecondary metadata', (
    tester,
  ) async {
    final item = ConversationItem.fromJson({
      'id': 'ev-dark-report',
      'kind': 'user-message',
      'content': 'Worker reports',
      'worker_reports': {
        'omittedDetails': true,
        'parts': [
          {
            'workerName': 'Worker B',
            'workerSessionId': 'w-1',
            'agent': 'claude-code',
            'kind': 'waiting-approval',
            'requiresUser': true,
            'occurredAt': '2026-11-27T01:34:00Z',
            'waitingItems': [
              {'kind': 'command', 'summary': 'git status'},
            ],
          },
          {
            'workerName': 'Worker C',
            'workerSessionId': 'w-2',
            'agent': 'codex',
            'kind': 'restart-result',
            'outcome': 'unknown',
            'requiresUser': false,
            'occurredAt': '2026-11-27T01:35:00Z',
          },
        ],
      },
    });
    final target = SessionSummary.fromJson({
      'id': 'w-2',
      'workspace_id': 'w1',
      'agent': 'codex',
      'title': 'Worker C',
      'availability': 'readable',
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: WorkerReportCard(
              item: item,
              report: item.workerReports!,
              onOpenWorker: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final urgentBox = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('worker-report-urgent:w-1:waiting-approval')),
    );
    final decoration = urgentBox.decoration as BoxDecoration;
    // Must stay at AppColors.dark.waiting.soft (~0.16 alpha), never lifted to 0.45.
    expect(decoration.color, AppColors.dark.waiting.soft);

    // Aligned 2026-11-27 terminology checks
    expect(find.text('1 需你处理'), findsOneWidget);
    expect(find.text('1 其他'), findsOneWidget);
    expect(find.text('等你审批'), findsOneWidget);
    expect(find.text('重启待核对'), findsOneWidget);
    expect(
      find.text('部分较长的汇报已省略细节，完整记录在对应的 Worker 会话里。'),
      findsOneWidget,
    );

    // Subtitle metadata uses textSecondary rather than textTertiary
    final metaText = tester.widget<Text>(find.textContaining('Claude Code'));
    expect(metaText.style?.color, AppColors.dark.textSecondary);
    expect(target.id, 'w-2');
  });

  test('Worker report 4-locale terminology aligns with 2026-11-27 table and bans 限额/续跑', () {
    final zh = lookupAppLocalizations(const Locale('zh'));
    final zhHant = lookupAppLocalizations(
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    );
    final ja = lookupAppLocalizations(const Locale('ja'));
    final en = lookupAppLocalizations(const Locale('en'));

    expect(zh.workerReportBadgeNeedsApproval, '等你审批');
    expect(zh.workerReportBadgeApprovalDelegable, '待审批 · 可代批');
    expect(zh.workerReportBadgeUsageLimit, '达到使用上限');
    expect(zh.workerReportBadgeUsageLimitUser, '使用上限 · 需处理');
    expect(zh.workerReportBadgeInterruptedContinued, '中断后已自动继续');
    expect(zh.workerReportBadgeInterruptedStopped, '中断后未继续');
    expect(zh.workerReportBadgeInterruptedUnknown, '继续情况待核对');
    expect(zh.workerReportBadgeOfflineTemporary, '暂时离线');
    expect(zh.workerReportBadgeUserIntervention, '你已直接介入');
    expect(zh.workerReportVerifyNow, '去核对');
    expect(zh.workerReportNeedsActionCount(2), '2 需你处理');
    expect(zh.workerReportOtherCount(1), '1 其他');
    expect(zh.workerReportInterruptedContinuedSuffix, isNot(contains('续跑')));
    expect(zh.workerReportInterruptedNotContinuedSuffix, isNot(contains('续跑')));
    expect(zh.workerReportInterruptedUnknownSuffix, isNot(contains('续跑')));

    expect(zhHant.workerReportBadgeNeedsApproval, '等你核准');
    expect(zhHant.workerReportOpenSession, '檢視對話');
    expect(zhHant.workerReportVerifyNow, '去核對');
    expect(zhHant.workerReportBadgeUsageLimit, '達到使用上限');

    expect(ja.workerReportBadgeStalled, '停止の可能性');
    expect(ja.workerReportOpenSession, '会話を開く');
    expect(ja.workerReportVerifyNow, '確認する');
    expect(ja.workerReportBadgeUserIntervention, '直接操作しました');

    expect(en.workerReportBadgeNeedsApproval, 'Waiting for approval');
    expect(en.workerReportBadgeLongCommand, 'Long-running command');
    expect(en.workerReportOpenSession, 'View session');
    expect(en.workerReportVerifyNow, 'Verify');
    expect(en.workerReportNeedsActionCount(1), '1 needs you');
  });

  for (final agent in ['devin', 'antigravity']) {
    testWidgets(
      'P0-3 $agent settings refresh and reload preserve agent flag and permissionMode form',
      (tester) async {
        late _AgentSettingsClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            client = _AgentSettingsClient(conn, agent: agent)
              ..identity = Access.fromJson({
                'status': 'approved',
                'bootId': 'boot-p03-$agent',
                'protocolVersion': 2,
                'csrfToken': 'csrf',
                'experimentalEnabled': true,
                'device': {
                  'id': 'phone',
                  'name': 'iPhone',
                  'accessMode': 'full',
                  'send': true,
                  'approve': true,
                  'manage': true,
                  'settings': true,
                  'advancedControl': true,
                },
              });
            return client;
          },
        );
        addTearDown(host.dispose);
        await host.connect('https://p03-$agent.example.test', name: 'Mac');
        final session = testSession(agent: agent);
        final controller = ConversationController(
          host,
          session,
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        await controller.refreshCapabilities();

        // Seed cached settings so opening the sheet triggers _refresh()!
        final initial = await client.sessionSettings(session.id, agent: agent);
        host.rememberSessionSettings(initial);

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => showSessionSettings(context, controller),
                    child: const Text('Open Settings'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Settings'));
        await tester.pumpAndSettle();

        // After _refresh() ran, form MUST still be Devin/Antigravity (no Codex serviceTier/mode)
        expect(client.settingsReads, greaterThanOrEqualTo(2));
        expect(find.text('Service tier'), findsNothing);
        expect(find.text('Mode'), findsNothing);
        expect(find.text('Permissions'), findsOneWidget);

        // Simulate stale revision -> tap Reload draft -> triggers _reload()
        client.revision = 2;
        client.state = idleLive(2);
        await controller.refreshLive();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Reload form'));
        await tester.pumpAndSettle();

        // After _reload(), form MUST still keep devin/antigravity flag (still no Codex fields)
        expect(find.text('Service tier'), findsNothing);
        expect(find.text('Mode'), findsNothing);
        expect(find.text('Permissions'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
