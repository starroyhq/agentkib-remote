import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/project_agent_screen.dart';
import 'package:agentkib_remote/conversations/worker_assignment_sheet.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:agentkib_remote/ui/solid_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _Host extends Mock implements HostRepository {
  @override
  bool isSessionExcluded(String id) => false;
}

class _Client extends Mock implements AgentKibClient {}

class _Controller extends Mock implements ConversationController {}

const _leadBase = {
  'sessionId': 'lead-1',
  'paused': false,
  'reason': null,
  'scope': {
    'workspaceIds': ['w1'],
    'policies': ['workspace-write-on-request'],
    'maxLanes': 10,
    'maxAutoTurns': 25,
    'approvals': <String>[],
    'answers': false,
  },
  'pendingReports': 0,
  'workers': [
    {
      'name': 'api',
      'sessionId': 'w-assigned',
      'status': 'idle',
      'title': '后端接口重构',
      'lastReportAt': null,
    },
  ],
};

ConversationCatalog _catalog(List<Map<String, Object?>> sessions) =>
    ConversationCatalog.fromJson({
      'sessions': [
        for (final session in sessions)
          {
            'workspace_id': 'w1',
            'agent': 'codex',
            'availability': 'readable',
            'archived': false,
            'sidechain': false,
            ...session,
          },
      ],
      'workspaces': [
        {'id': 'w1', 'name': 'AgentKib', 'path': '/fixture/agentkib'},
      ],
    });

ProjectAgentAssignmentOptions _options({
  bool capable = true,
  int remaining = 2,
  String? reason,
  required List<Map<String, Object?>> candidates,
}) => ProjectAgentAssignmentOptions.fromJson({
  'capable': capable,
  'remaining': remaining,
  'reason': ?reason,
  'eligibility': {
    'executionSide': 'agentkib',
    'availability': {'available': capable, 'reason': ?reason},
    'toolsReady': true,
  },
  'candidates': candidates,
});

void main() {
  late _Host host;
  late _Client client;
  late _Controller controller;
  late Map<String, Object?> device;
  int? assignmentVersion;
  Map<String, String>? disabled;

  setUp(() {
    clearWorkerAssignmentCache();
    host = _Host();
    client = _Client();
    controller = _Controller();
    assignmentVersion = 1;
    disabled = null;
    device = {
      'id': 'phone',
      'name': 'Phone',
      'accessMode': 'full',
      'send': true,
      'approve': true,
      'manage': true,
      'advancedControl': true,
      'settings': true,
    };
    when(() => host.access).thenAnswer(
      (_) => Access.fromJson({
        'status': 'approved',
        'protocolVersion': 2,
        'csrfToken': 'csrf',
        'bootId': 'boot',
        'projectAgentAssignmentVersion': ?assignmentVersion,
        'disabledSessionProviders': ?disabled,
        'device': device,
      }),
    );
    when(() => host.catalog).thenReturn(
      _catalog([
        {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控项目发布'},
        {'id': 'w-assigned', 'agent': 'codex', 'title': '后端接口重构'},
        {'id': 'w-ready-1', 'agent': 'codex', 'title': '实现登录校验'},
        {
          'id': 'w-ready-2',
          'agent': 'deepseek-harness',
          'title':
              '超长标题测试：在窄屏和放大字号下依然应当在末尾稳定省略而不会撑破整行卡片布局导致溢出异常',
        },
        {'id': 'w-disconnected', 'agent': 'claude-code', 'title': '终端会话'},
        {'id': 'w-login', 'agent': 'devin', 'title': '外部构建'},
        {'id': 'w-busy', 'agent': 'codex', 'title': '正在使用的会话'},
        {'id': 'w-disabled', 'agent': 'antigravity', 'title': 'ACP 会话'},
      ]),
    );
    when(() => client.connection).thenReturn(
      HostConnection.https(Uri.parse('https://synthetic.example.test')),
    );
    when(() => controller.host).thenReturn(host);
    when(() => controller.client).thenReturn(client);
    when(() => controller.session).thenReturn(
      SessionSummary.fromJson({
        'id': 'lead-1',
        'agent': 'claude-code',
        'title': '主控项目发布',
        'workspace_id': 'w1',
      }),
    );
    when(() => client.projectAgent('lead-1')).thenAnswer(
      (_) async => ProjectAgentStatus.fromJson({
        'capable': true,
        'lead': _leadBase,
      }),
    );
  });

  Future<void> pumpScreen(
    WidgetTester tester, {
    Locale locale = const Locale('zh'),
    Size size = const Size(390, 844),
    double textScale = 1.0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ProjectAgentScreen(controller: controller),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('worker candidates omit policy-disabled Providers', (
    tester,
  ) async {
    disabled = {
      'devin': 'session-unavailable',
      'antigravity': 'antigravity-acp-disabled',
    };
    when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
      (_) async => _options(
        candidates: [
          {'sessionId': 'w-ready-1', 'reason': null},
          {'sessionId': 'w-login', 'reason': null},
          {'sessionId': 'w-disabled', 'reason': 'antigravity-acp-disabled'},
          {'sessionId': 'w-legacy-unlisted', 'reason': null},
        ],
      ),
    );
    await pumpScreen(tester);
    await tester.tap(
      find.byKey(const ValueKey('project-agent-assign-workers')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('assign-worker-row-w-login')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('assign-worker-row-w-ready-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('assign-worker-row-w-disabled')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('assign-worker-row-w-legacy-unlisted')),
      findsNothing,
    );
  });

  testWidgets(
    'candidate Agent takes precedence over a missing or stale catalog',
    (tester) async {
      disabled = {'devin': 'session-unavailable'};
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          candidates: [
            {'sessionId': 'w-unlisted', 'agent': 'codex'},
            {'sessionId': 'w-ready-1', 'agent': 'devin'},
            {'sessionId': 'w-login', 'agent': 'claude-code'},
          ],
        ),
      );
      await pumpScreen(tester);
      final assignEntry = find.byKey(
        const ValueKey('project-agent-assign-workers'),
      );
      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pumpAndSettle();

      final unlisted = find.byKey(
        const ValueKey('assign-worker-row-w-unlisted'),
      );
      expect(tester.widget<InkWell>(unlisted).onTap, isNotNull);
      expect(find.text('未命名会话'), findsOneWidget);
      expect(find.text('w-unlisted'), findsNothing);
      expect(
        find.byKey(const ValueKey('assign-worker-row-w-ready-1')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('assign-worker-row-w-login')),
        findsOneWidget,
      );
    },
  );

  for (final (locale, label) in const [
    (Locale('zh'), '不可控制'),
    (Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '不可控制'),
    (Locale('en'), 'Not controllable'),
    (Locale('ja'), '制御不可'),
  ]) {
    testWidgets('Devin trust refusals use the desktop label in $locale', (
      tester,
    ) async {
      const reasons = {
        'untrusted': 'devin-workspace-untrusted',
        'unverified': 'devin-workspace-trust-unverified',
      };
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          candidates: [
            for (final entry in reasons.entries)
              {'sessionId': entry.key, 'agent': 'devin', 'reason': entry.value},
          ],
        ),
      );
      await pumpScreen(tester, locale: locale);
      await tester.tap(
        find.byKey(const ValueKey('project-agent-assign-workers')),
      );
      await tester.pumpAndSettle();

      for (final id in reasons.keys) {
        final row = find.byKey(ValueKey('assign-worker-row-$id'));
        expect(find.descendant(of: row, matching: find.text(label)), findsOne);
        expect(tester.widget<InkWell>(row).onTap, isNull);
      }
    });
  }

  testWidgets('a Provider disabled just before confirm is not assigned', (
    tester,
  ) async {
    when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
      (_) async => _options(candidates: [
        {'sessionId': 'w-login', 'reason': null},
      ]),
    );
    await pumpScreen(tester);
    await tester.tap(find.byKey(const ValueKey('project-agent-assign-workers')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-login')));
    await tester.pumpAndSettle();

    final sheet = tester.widget<AppSheetPage>(
      find.byKey(const ValueKey('worker-assignment-sheet')),
    );
    final action = sheet.actions.singleWhere((a) => a.id == 'assign-workers-confirm');
    expect(action.onPressed, isNotNull);
    disabled = {'devin': 'session-unavailable'};
    action.onPressed!();
    await tester.pump();
    verifyNever(() => client.assignProjectAgentWorkers('lead-1', ['w-login']));
  });

  testWidgets(
    'hides Assign Workers entry when host omits projectAgentAssignmentVersion',
    (tester) async {
      assignmentVersion = null;
      await pumpScreen(tester);
      expect(
        find.byKey(const ValueKey('project-agent-assign-workers')),
        findsNothing,
      );
      expect(find.text('指派 Worker'), findsNothing);

      // Unsupported future version also hides the entry.
      assignmentVersion = 2;
      await pumpScreen(tester);
      expect(
        find.byKey(const ValueKey('project-agent-assign-workers')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'renders cached candidates immediately, refreshes in background, shows checkmarks, short reason tags, remaining quota, and ellipsizes long titles',
    (tester) async {
      final firstOptions = _options(
        remaining: 2,
        candidates: [
          {'sessionId': 'w-assigned', 'reason': 'session-is-a-worker', 'assigned': true},
          {'sessionId': 'w-ready-1', 'reason': null},
          {'sessionId': 'w-ready-2', 'reason': null},
          {'sessionId': 'w-disconnected', 'reason': 'worker-terminal-disconnected'},
          {'sessionId': 'w-login', 'reason': 'devin-login-required'},
          {'sessionId': 'w-busy', 'reason': 'codex-owner-busy'},
          {'sessionId': 'w-disabled', 'reason': 'antigravity-acp-disabled'},
        ],
      );
      final refreshedCompleter = Completer<ProjectAgentAssignmentOptions>();
      var calls = 0;
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer((_) {
        calls++;
        if (calls == 1) return Future.value(firstOptions);
        return refreshedCompleter.future;
      });

      await pumpScreen(tester, size: const Size(320, 720), textScale: 1.25);
      await tester.tap(
        find.byKey(const ValueKey('project-agent-assign-workers')),
      );
      await tester.pumpAndSettle();

      // Assigned checkmark, short status phrases, and U290: no remaining quota line when <= 10.
      expect(find.byKey(const ValueKey('assign-worker-check-w-assigned')), findsOneWidget);
      expect(find.text('未连接'), findsOneWidget);
      expect(find.text('未登录'), findsOneWidget);
      expect(find.text('占用中'), findsOneWidget);
      expect(find.text('仅可查看'), findsOneWidget);
      expect(find.textContaining('还可指派'), findsNothing);
      expect(find.byKey(const ValueKey('assign-workers-over-ten-notice')), findsNothing);
      expect(find.byKey(const ValueKey('assign-workers-limit-reached')), findsNothing);

      // Long title uses single-line ellipsis without overflow (ref #482).
      final longTitle = tester.widget<Text>(
        find.byKey(const ValueKey('assign-worker-title-w-ready-2')),
      );
      expect(longTitle.maxLines, 1);
      expect(longTitle.overflow, TextOverflow.ellipsis);
      expect(tester.takeException(), isNull);

      // U35 & U68: zero desktop instructions or explanatory paragraphs.
      expect(find.textContaining('回电脑'), findsNothing);
      expect(find.textContaining('连接终端'), findsNothing);
      expect(find.textContaining('首次指派会将此会话设为项目 Agent'), findsNothing);

      // Selecting keeps bottom notice hidden when total <= 10 and disables unavailable rows.
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-1')));
      await tester.pump();
      expect(find.textContaining('还可指派'), findsNothing);
      expect(find.byKey(const ValueKey('assign-workers-over-ten-notice')), findsNothing);
      expect(find.byKey(const ValueKey('assign-worker-check-w-ready-1')), findsOneWidget);

      // Unavailable row is non-interactive.
      expect(
        tester
            .widget<InkWell>(
              find.byKey(const ValueKey('assign-worker-row-w-disconnected')),
            )
            .onTap,
        isNull,
      );

      // Close and reopen: cached list appears immediately before refresh resolves.
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('project-agent-assign-workers')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(calls, 2);
      expect(find.text('实现登录校验'), findsOneWidget);
      expect(find.textContaining('还可指派'), findsNothing);

      // Background refresh completes with updated candidate list.
      refreshedCompleter.complete(
        _options(
          remaining: 1,
          candidates: [
            {'sessionId': 'w-assigned', 'reason': 'session-is-a-worker', 'assigned': true},
            {'sessionId': 'w-ready-1', 'reason': null},
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('还可指派'), findsNothing);
      expect(find.byKey(const ValueKey('assign-worker-row-w-disconnected')), findsNothing);
    },
  );

  testWidgets(
    'allows read-only devices to inspect candidates while dimming confirm silently (U16)',
    (tester) async {
      // Paired device without `settings` grant (read-only for assignment).
      device = {
        'id': 'phone',
        'name': 'Phone',
        'accessMode': 'full',
        'send': true,
        'approve': true,
        'manage': true,
        'advancedControl': true,
        'settings': false,
      };
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 2,
          candidates: [
            {'sessionId': 'w-assigned', 'reason': 'session-is-a-worker', 'assigned': true},
            {'sessionId': 'w-ready-1', 'reason': null},
            {'sessionId': 'w-disconnected', 'reason': 'worker-terminal-disconnected'},
          ],
        ),
      );

      await pumpScreen(tester);
      final entry = find.byKey(const ValueKey('project-agent-assign-workers'));
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      await tester.pumpAndSettle();

      // Candidates remain visible; U290 hides old remaining count when <= 10.
      expect(find.text('实现登录校验'), findsOneWidget);
      expect(find.text('未连接'), findsOneWidget);
      expect(find.textContaining('还可指派'), findsNothing);

      // Selectable row cannot be selected and confirm action is disabled.
      expect(
        tester
            .widget<InkWell>(
              find.byKey(const ValueKey('assign-worker-row-w-ready-1')),
            )
            .onTap,
        isNull,
      );
      final confirm = find.byKey(const ValueKey('assign-workers-confirm'));
      expect(tester.widget<AppSolidButton>(confirm).onPressed, isNull);
      final button = tester.widget<FilledButton>(
        find.descendant(of: confirm, matching: find.byType(FilledButton)),
      );
      expect(button.onPressed, isNull);
    },
  );

  testWidgets(
    'handles accepted, not-dispatched, and unknown assignment outcomes without auto-replay',
    (tester) async {
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 2,
          candidates: [
            {'sessionId': 'w-assigned', 'reason': 'session-is-a-worker', 'assigned': true},
            {'sessionId': 'w-ready-1', 'reason': null},
          ],
        ),
      );

      // 1. Confirmed not-dispatched refusal -> shows short reason, stays open, no replay.
      when(
        () => client.assignProjectAgentWorkers('lead-1', ['w-ready-1']),
      ).thenAnswer(
        (_) async => throw const ApiException(
          'project_agent_failed',
          statusCode: 409,
          reason: 'worker-limit-reached',
          controlOutcome: 'not-dispatched',
        ),
      );

      await pumpScreen(tester);
      await tester.tap(find.byKey(const ValueKey('project-agent-assign-workers')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-1')));
      await tester.pump();
      await tester.tap(find.text('确认指派'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('worker-assignment-sheet')), findsOneWidget);
      expect(find.text('名额已满'), findsOneWidget);
      verify(
        () => client.assignProjectAgentWorkers('lead-1', ['w-ready-1']),
      ).called(1);

      // 2. Unknown outcome -> U118: shows automatic checking/unconfirmed banner
      // with zero manual verify buttons, never replays POST, and automatically
      // reconciles via read-only GETs.
      final reconcileCompleter = Completer<ProjectAgentStatus>();
      when(() => client.projectAgent('lead-1')).thenAnswer(
        (_) => reconcileCompleter.future,
      );
      final reconciledLead = {
        ..._leadBase,
        'workers': [
          ...(_leadBase['workers'] as List),
          {
            'name': 'login',
            'sessionId': 'w-ready-1',
            'status': 'idle',
            'title': '实现登录校验',
            'lastReportAt': null,
          },
        ],
      };
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 1,
          candidates: [
            {'sessionId': 'w-assigned', 'reason': 'session-is-a-worker', 'assigned': true},
            {'sessionId': 'w-ready-1', 'reason': 'session-is-a-worker', 'assigned': true},
            {'sessionId': 'w-ready-2', 'reason': null},
          ],
        ),
      );
      when(
        () => client.assignProjectAgentWorkers('lead-1', ['w-ready-1']),
      ).thenAnswer(
        (_) async => throw const ApiException(
          'access_changed',
          statusCode: 409,
          controlOutcome: 'unknown',
        ),
      );
      await tester.tap(find.text('确认指派'));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const ValueKey('assign-workers-unknown')), findsOneWidget);
      expect(find.text('核对中'), findsOneWidget);
      expect(find.byKey(const ValueKey('assign-workers-reconcile')), findsNothing);
      expect(find.text('核对'), findsNothing);
      expect(find.text('待核对'), findsNothing);
      verify(
        () => client.assignProjectAgentWorkers('lead-1', ['w-ready-1']),
      ).called(1);

      // Automatic read-only reconcile finishes and clears the banner without replaying POST.
      reconcileCompleter.complete(
        ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': reconciledLead,
        }),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('assign-workers-unknown')), findsNothing);
      expect(
        find.byKey(const ValueKey('assign-worker-check-w-ready-1')),
        findsOneWidget,
      );
      verifyNever(
        () => client.assignProjectAgentWorkers('lead-1', ['w-ready-1']),
      );

      // 3. Accepted outcome -> updates ProjectAgentScreen and closes sheet.
      final afterAccept = ProjectAgentAssignWorkersResult.fromJson({
        'controlOutcome': 'accepted',
        'capable': true,
        'lead': {
          ...reconciledLead,
          'workers': [
            ...(reconciledLead['workers'] as List),
            {
              'name': 'title-worker',
              'sessionId': 'w-ready-2',
              'status': 'idle',
              'title': '超长标题任务',
              'lastReportAt': null,
            },
          ],
        },
      });
      when(
        () => client.assignProjectAgentWorkers('lead-1', ['w-ready-2']),
      ).thenAnswer((_) async => afterAccept);

      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-2')));
      await tester.pump();
      await tester.tap(find.text('确认指派'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('worker-assignment-sheet')), findsNothing);
      expect(find.text('3 个 Worker'), findsOneWidget);
      expect(
        find.text(
          '超长标题测试：在窄屏和放大字号下依然应当在末尾稳定省略而不会撑破整行卡片布局导致溢出异常',
        ),
        findsOneWidget,
      );
      expect(find.text('title-worker'), findsNothing);
    },
  );

  testWidgets(
    'U290: shows over-10 performance notice only when assigned + selected > 10, shows limit-reached at 0 remaining, hides otherwise, and keeps per-batch cap at 10',
    (tester) async {
      final assignedWorkers = [
        for (var i = 1; i <= 10; i++)
          {
            'name': 'w$i',
            'sessionId': 'w-a-$i',
            'status': 'idle',
            'title': '已指派 $i',
            'lastReportAt': null,
          },
      ];
      final extraCandidates = [
        for (var i = 1; i <= 11; i++)
          {'id': 'w-c-$i', 'agent': 'codex', 'title': '候选 $i'},
      ];
      when(() => host.catalog).thenReturn(
        _catalog([
          {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控项目发布'},
          for (var i = 1; i <= 10; i++)
            {'id': 'w-a-$i', 'agent': 'codex', 'title': '已指派 $i'},
          ...extraCandidates,
        ]),
      );
      when(() => client.projectAgent('lead-1')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {..._leadBase, 'workers': assignedWorkers},
        }),
      );
      // Host reports 22 total slots remaining (32 total - 10 assigned).
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 22,
          candidates: [
            for (var i = 1; i <= 10; i++)
              {
                'sessionId': 'w-a-$i',
                'reason': 'session-is-a-worker',
                'assigned': true,
              },
            for (var i = 1; i <= 11; i++) {'sessionId': 'w-c-$i', 'reason': null},
          ],
        ),
      );
      final tenSelectedIds = [for (var i = 1; i <= 10; i++) 'w-c-$i'];
      when(
        () => client.assignProjectAgentWorkers('lead-1', tenSelectedIds),
      ).thenAnswer(
        (_) async => ProjectAgentAssignWorkersResult.fromJson({
          'controlOutcome': 'accepted',
          'capable': true,
          'lead': {
            ..._leadBase,
            'workers': [
              ...assignedWorkers,
              for (var i = 1; i <= 10; i++)
                {
                  'name': 'w${10 + i}',
                  'sessionId': 'w-c-$i',
                  'status': 'idle',
                  'title': '候选 $i',
                  'lastReportAt': null,
                },
            ],
          },
        }),
      );

      await pumpScreen(tester, size: const Size(390, 900));
      await tester.tap(
        find.byKey(const ValueKey('project-agent-assign-workers')),
      );
      await tester.pumpAndSettle();

      // 10 assigned + 0 selected = 10 -> no notice, no old remaining line.
      expect(find.textContaining('还可指派'), findsNothing);
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('assign-workers-limit-reached')),
        findsNothing,
      );

      // Select 11th worker -> 10 + 1 = 11 > 10 -> shows warning without blocking submit.
      await tester.ensureVisible(
        find.byKey(const ValueKey('assign-worker-row-w-c-1')),
      );
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-c-1')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsOneWidget,
      );
      expect(
        find.text('超过 10 个 Worker 可能影响电脑性能'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('assign-workers-limit-reached')),
        findsNothing,
      );

      // Mobile single-batch cap remains 10 even when host remaining is 22:
      // select candidates 2..10, verify the 10th is checked, and candidate 11
      // must be dimmed/non-tappable.
      for (var i = 2; i <= 10; i++) {
        final row = find.byKey(ValueKey('assign-worker-row-w-c-$i'));
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pump();
      }
      expect(
        find.byKey(const ValueKey('assign-worker-check-w-c-10')),
        findsOneWidget,
      );
      final eleventhCandidate = find.byKey(
        const ValueKey('assign-worker-row-w-c-11'),
      );
      await tester.ensureVisible(eleventhCandidate);
      expect(tester.widget<InkWell>(eleventhCandidate).onTap, isNull);

      // Uncheck candidates 2..10, then uncheck 1 -> notice disappears.
      for (var i = 10; i >= 1; i--) {
        final row = find.byKey(ValueKey('assign-worker-row-w-c-$i'));
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pump();
      }
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );

      // Re-select all 10 candidates and confirm -> warning never blocks
      // submitting a full batch of 10.
      for (var i = 1; i <= 10; i++) {
        final row = find.byKey(ValueKey('assign-worker-row-w-c-$i'));
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pump();
      }
      await tester.tap(find.text('确认指派'));
      await tester.pumpAndSettle();
      verify(
        () => client.assignProjectAgentWorkers('lead-1', tenSelectedIds),
      ).called(1);
    },
  );

  testWidgets(
    'U290: shows limit-reached at remaining == 0 without over-10 notice',
    (tester) async {
      final assignedWorkers = [
        for (var i = 1; i <= 12; i++)
          {
            'name': 'w$i',
            'sessionId': 'w-full-$i',
            'status': 'idle',
            'title': '已指派 $i',
            'lastReportAt': null,
          },
      ];
      when(() => client.projectAgent('lead-1')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {..._leadBase, 'workers': assignedWorkers},
        }),
      );
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 0,
          candidates: [
            {'sessionId': 'w-ready-1', 'reason': null},
          ],
        ),
      );

      await pumpScreen(tester);
      final assignEntry = find.byKey(
        const ValueKey('project-agent-assign-workers'),
      );
      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('assign-workers-limit-reached')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('assign-workers-limit-reached')),
            )
            .data,
        '名额已满',
      );
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );
      expect(find.textContaining('还可指派'), findsNothing);
    },
  );

  testWidgets(
    'U290: counts cross-workspace and host-omitted disabled-provider assigned workers toward the 10-worker threshold',
    (tester) async {
      // Realistic host response: 8 assigned in other workspaces (only in
      // lead.workers) + 1 assigned with a policy-disabled provider (already
      // removed from options.candidates by host, still in lead.workers) +
      // 1 assigned in this workspace = 10 already assigned.
      disabled = {'devin': 'session-unavailable'};
      final assignedWorkers = [
        for (var i = 1; i <= 8; i++)
          {
            'name': 'ext-$i',
            'sessionId': 'w-ext-$i',
            'status': 'idle',
            'title': '其他项目 $i',
            'lastReportAt': null,
          },
        {
          'name': 'hidden',
          'sessionId': 'w-hidden',
          'status': 'idle',
          'title': '隐藏 Provider',
          'lastReportAt': null,
        },
        {
          'name': 'local',
          'sessionId': 'w-local',
          'status': 'idle',
          'title': '同项目',
          'lastReportAt': null,
        },
      ];
      when(() => host.catalog).thenReturn(
        _catalog([
          {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控项目发布'},
          {'id': 'w-local', 'agent': 'codex', 'title': '同项目'},
          {'id': 'w-ready-1', 'agent': 'codex', 'title': '实现登录校验'},
        ]),
      );
      when(() => client.projectAgent('lead-1')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {..._leadBase, 'workers': assignedWorkers},
        }),
      );
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 10,
          candidates: [
            {
              'sessionId': 'w-local',
              'agent': 'codex',
              'reason': 'session-is-a-worker',
              'assigned': true,
            },
            {'sessionId': 'w-ready-1', 'agent': 'codex', 'reason': null},
          ],
        ),
      );

      await pumpScreen(tester);
      final assignEntry = find.byKey(
        const ValueKey('project-agent-assign-workers'),
      );
      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pumpAndSettle();

      // 10 assigned + 0 selected = 10 -> hidden.
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('assign-worker-row-w-hidden')), findsNothing);

      // Selecting 1 more makes 11 -> shows notice.
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-1')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'U290: does not double-count a Worker whose lead lane uses a legacy index ID while options project its canonical ID',
    (tester) async {
      // Realistic paired payload: lead.workers carries the original lane ID
      // (`legacy-index-10`), options.candidates projects it onto canonical ID
      // (`canonical-10`), and the paired catalog omits indexedSessionId(s).
      final assignedWorkers = [
        for (var i = 1; i <= 9; i++)
          {
            'name': 'w$i',
            'sessionId': 'w-a-$i',
            'status': 'idle',
            'title': '已指派 $i',
            'lastReportAt': null,
          },
        {
          'name': 'w10',
          'sessionId': 'legacy-index-10',
          'status': 'idle',
          'title': '旧索引会话',
          'lastReportAt': null,
        },
      ];
      when(() => host.catalog).thenReturn(
        _catalog([
          {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控项目发布'},
          for (var i = 1; i <= 9; i++)
            {'id': 'w-a-$i', 'agent': 'codex', 'title': '已指派 $i'},
          {'id': 'canonical-10', 'agent': 'codex', 'title': '旧索引会话'},
          {'id': 'w-ready-1', 'agent': 'codex', 'title': '实现登录校验'},
        ]),
      );
      when(() => client.projectAgent('lead-1')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {..._leadBase, 'workers': assignedWorkers},
        }),
      );
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 10,
          candidates: [
            for (var i = 1; i <= 9; i++)
              {
                'sessionId': 'w-a-$i',
                'agent': 'codex',
                'reason': 'session-is-a-worker',
                'assigned': true,
              },
            {
              'sessionId': 'canonical-10',
              'agent': 'codex',
              'reason': 'session-is-a-worker',
              'assigned': true,
            },
            {'sessionId': 'w-ready-1', 'agent': 'codex', 'reason': null},
          ],
        ),
      );

      await pumpScreen(tester);
      final assignEntry = find.byKey(
        const ValueKey('project-agent-assign-workers'),
      );
      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pumpAndSettle();

      // Exactly 10 assigned + 0 selected = 10 -> notice MUST stay hidden.
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );

      // Selecting the 11th worker -> 10 + 1 = 11 -> notice appears.
      final readyRow = find.byKey(const ValueKey('assign-worker-row-w-ready-1'));
      await tester.ensureVisible(readyRow);
      await tester.tap(readyRow);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsOneWidget,
      );

      // Unchecking returns to 10 -> notice hides again.
      await tester.tap(readyRow);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'U290: refreshes lead workers alongside options when cross-workspace members are removed or added elsewhere',
    (tester) async {
      List<Map<String, Object?>> workersWithExternalCount(int extCount) => [
        for (var i = 1; i <= extCount; i++)
          {
            'name': 'ext-$i',
            'sessionId': 'w-ext-$i',
            'status': 'idle',
            'title': '其他项目 $i',
            'lastReportAt': null,
          },
        {
          'name': 'local-1',
          'sessionId': 'w-local-1',
          'status': 'idle',
          'title': '同项目 1',
          'lastReportAt': null,
        },
        {
          'name': 'local-2',
          'sessionId': 'w-local-2',
          'status': 'idle',
          'title': '同项目 2',
          'lastReportAt': null,
        },
      ];

      var currentExternalCount = 8; // 8 + 2 = 10 when ProjectAgentScreen opens.
      when(() => host.catalog).thenReturn(
        _catalog([
          {'id': 'lead-1', 'agent': 'claude-code', 'title': '主控项目发布'},
          {'id': 'w-local-1', 'agent': 'codex', 'title': '同项目 1'},
          {'id': 'w-local-2', 'agent': 'codex', 'title': '同项目 2'},
          {'id': 'w-ready-1', 'agent': 'codex', 'title': '实现登录校验'},
          {'id': 'w-ready-2', 'agent': 'codex', 'title': '补充回归测试'},
        ]),
      );
      when(() => client.projectAgent('lead-1')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            ..._leadBase,
            'workers': workersWithExternalCount(currentExternalCount),
          },
        }),
      );
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 10,
          candidates: [
            {
              'sessionId': 'w-local-1',
              'agent': 'codex',
              'reason': 'session-is-a-worker',
              'assigned': true,
            },
            {
              'sessionId': 'w-local-2',
              'agent': 'codex',
              'reason': 'session-is-a-worker',
              'assigned': true,
            },
            {'sessionId': 'w-ready-1', 'agent': 'codex', 'reason': null},
            {'sessionId': 'w-ready-2', 'agent': 'codex', 'reason': null},
          ],
        ),
      );

      await pumpScreen(tester);

      // 1. Another client removes 1 cross-workspace worker (10 -> 9) before the
      // user opens the sheet. Sheet refresh must sync lead workers to 9.
      currentExternalCount = 7;
      final assignEntry = find.byKey(
        const ValueKey('project-agent-assign-workers'),
      );
      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pumpAndSettle();

      // 9 assigned + 1 selected = 10 -> notice stays hidden.
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-1')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );

      // 9 assigned + 2 selected = 11 -> notice appears.
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-2')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsOneWidget,
      );

      // Close sheet; ProjectAgentScreen now reflects the refreshed 9 workers.
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // 2. Another client adds 1 cross-workspace worker (9 -> 10) before the
      // user reopens the sheet. Background refresh must sync lead workers to 10.
      currentExternalCount = 8;
      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pumpAndSettle();

      // 10 assigned + 0 selected = 10 -> hidden.
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );
      // 10 assigned + 1 selected = 11 -> notice appears.
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-1')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'U290: keeps candidates usable and defers over-10 notice when lead detail GET fails with operation_busy (cold and warm cache)',
    (tester) async {
      final tenWorkers = [
        for (var i = 1; i <= 8; i++)
          {
            'name': 'ext-$i',
            'sessionId': 'w-ext-$i',
            'status': 'idle',
            'title': '其他项目 $i',
            'lastReportAt': null,
          },
        {
          'name': 'local-1',
          'sessionId': 'w-assigned',
          'status': 'idle',
          'title': '后端接口重构',
          'lastReportAt': null,
        },
        {
          'name': 'local-2',
          'sessionId': 'w-local-2',
          'status': 'idle',
          'title': '同项目 2',
          'lastReportAt': null,
        },
      ];
      var leadCalls = 0;
      when(() => client.projectAgent('lead-1')).thenAnswer((_) async {
        leadCalls++;
        if (leadCalls == 1) {
          return ProjectAgentStatus.fromJson({
            'capable': true,
            'lead': {..._leadBase, 'workers': tenWorkers},
          });
        }
        if (leadCalls == 2) {
          throw const ApiException('operation_busy', statusCode: 409);
        }
        return ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {..._leadBase, 'workers': tenWorkers},
        });
      });
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 10,
          candidates: [
            {'sessionId': 'w-ready-1', 'reason': null},
            {'sessionId': 'w-ready-2', 'reason': null},
          ],
        ),
      );

      // 1. Cold open: parent read succeeded (call 1), sheet options succeed,
      // sheet lead GET fails with 409 operation_busy (call 2).
      await pumpScreen(tester);
      final assignEntry = find.byKey(
        const ValueKey('project-agent-assign-workers'),
      );
      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pumpAndSettle();

      // Candidates render cleanly without an error banner and are selectable.
      expect(find.byKey(const ValueKey('assign-workers-retry')), findsNothing);
      expect(find.byKey(const ValueKey('assign-worker-row-w-ready-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('assign-worker-row-w-ready-2')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-1')));
      await tester.pump();
      expect(find.byKey(const ValueKey('assign-worker-check-w-ready-1')), findsOneWidget);
      final confirmBtn = tester.widget<AppSolidButton>(
        find.byKey(const ValueKey('assign-workers-confirm')),
      );
      expect(confirmBtn.onPressed, isNotNull);
      // Lead detail failed -> defer over-10 notice until a reliable count arrives.
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );

      // Close sheet; warm cache now holds [w-ready-1, w-ready-2].
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // 2. Warm cache reopen: options resolves with ONLY [w-ready-1] while lead
      // fails again -> stale selection of w-ready-2 must be pruned and new list applied.
      final warmOptionsCompleter = Completer<ProjectAgentAssignmentOptions>();
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) => warmOptionsCompleter.future,
      );
      when(() => client.projectAgent('lead-1')).thenAnswer(
        (_) async => throw const ApiException('operation_busy', statusCode: 409),
      );

      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Tick w-ready-2 from warm cache before refresh completes.
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-2')));
      await tester.pump();
      expect(find.byKey(const ValueKey('assign-worker-check-w-ready-2')), findsOneWidget);

      // Fresh options removes w-ready-2 even though lead GET threw 409.
      warmOptionsCompleter.complete(
        _options(
          remaining: 10,
          candidates: [
            {'sessionId': 'w-ready-1', 'reason': null},
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('assign-worker-row-w-ready-2')), findsNothing);
      expect(find.byKey(const ValueKey('assign-worker-row-w-ready-1')), findsOneWidget);
      expect(
        tester
            .widget<AppSolidButton>(
              find.byKey(const ValueKey('assign-workers-confirm')),
            )
            .onPressed,
        isNull,
      );
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );

      // 3. Close and reopen once lead detail GET succeeds with 10 workers ->
      // reliable count restores the over-10 notice when selecting an 11th worker.
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      when(() => client.projectAgent('lead-1')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {..._leadBase, 'workers': tenWorkers},
        }),
      );
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 10,
          candidates: [
            {'sessionId': 'w-ready-1', 'reason': null},
          ],
        ),
      );
      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-1')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'U290: late sheet options or slow sheet lead read never regresses parent ProjectAgentScreen to older lead data',
    (tester) async {
      ProjectAgentStatus statusWithTitle(String title) =>
          ProjectAgentStatus.fromJson({
            'capable': true,
            'lead': {
              ..._leadBase,
              'workers': [
                {
                  'name': 'api',
                  'sessionId': 'w-assigned',
                  'status': 'idle',
                  'title': title,
                  'lastReportAt': null,
                },
              ],
            },
          });

      // Case A: sheet's lead read returns old title immediately while options
      // stays blocked; parent's 5s periodic poll reads newer title; then
      // options unblocks and sheet closes -> parent must keep newer title.
      var leadCalls = 0;
      when(() => client.projectAgent('lead-1')).thenAnswer((_) async {
        leadCalls++;
        if (leadCalls <= 2) return statusWithTitle('旧成员标题');
        return statusWithTitle('最新成员标题');
      });
      final blockedOptions = Completer<ProjectAgentAssignmentOptions>();
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) => blockedOptions.future,
      );

      await pumpScreen(tester);
      expect(find.text('旧成员标题'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('project-agent-assign-workers')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Trigger parent 5-second periodic refresh while options is still pending.
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();

      // Now let the late options response finish and dismiss the sheet.
      blockedOptions.complete(
        _options(
          remaining: 10,
          candidates: [
            {'sessionId': 'w-ready-1', 'reason': null},
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      expect(find.text('最新成员标题'), findsOneWidget);
      expect(find.text('旧成员标题'), findsNothing);

      // Case B: sheet's own lead GET is slower than parent's 5s poll and
      // arrives later with an older snapshot -> parent must still keep newest.
      final slowSheetLead = Completer<ProjectAgentStatus>();
      var phase2Calls = 0;
      when(() => client.projectAgent('lead-1')).thenAnswer((_) {
        phase2Calls++;
        if (phase2Calls == 1) return slowSheetLead.future;
        return Future.value(statusWithTitle('终极成员标题'));
      });
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 10,
          candidates: [
            {'sessionId': 'w-ready-1', 'reason': null},
          ],
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey('project-agent-assign-workers')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Parent's 5s poll overtakes the slow sheet lead GET.
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();

      // Slow sheet lead GET arrives late with older data.
      slowSheetLead.complete(statusWithTitle('过期旧标题'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      expect(find.text('终极成员标题'), findsOneWidget);
      expect(find.text('过期旧标题'), findsNothing);
    },
  );

  testWidgets(
    'U290: sheet count follows ordered parent periodic polls both upward (9->10) and downward (10->9)',
    (tester) async {
      ProjectAgentStatus statusWithExternalCount(int count) =>
          ProjectAgentStatus.fromJson({
            'capable': true,
            'lead': {
              ..._leadBase,
              'workers': [
                for (var i = 1; i <= count; i++)
                  {
                    'name': 'ext-$i',
                    'sessionId': 'w-ext-$i',
                    'status': 'idle',
                    'title': '外部成员 $i',
                    'lastReportAt': null,
                  },
              ],
            },
          });

      // 1. Upward (9 -> 10): sheet reads 9 workers while options is pending,
      // then parent's 5s poll confirms 10 workers before options resolves.
      // Ticking 1 candidate must show the over-10 notice (10 + 1 = 11 > 10).
      var upwardCalls = 0;
      when(() => client.projectAgent('lead-1')).thenAnswer((_) async {
        upwardCalls++;
        if (upwardCalls <= 2) return statusWithExternalCount(9);
        return statusWithExternalCount(10);
      });
      final upwardOptions = Completer<ProjectAgentAssignmentOptions>();
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) => upwardOptions.future,
      );

      await pumpScreen(tester);
      final assignEntry = find.byKey(
        const ValueKey('project-agent-assign-workers'),
      );
      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Parent's 5s poll confirms 10 workers while options is still blocked.
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();

      upwardOptions.complete(
        _options(
          remaining: 10,
          candidates: [
            {'sessionId': 'w-ready-1', 'reason': null},
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-1')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsOneWidget,
      );

      // 2. Downward (10 -> 9): while the sheet stays open with 1 candidate
      // ticked, parent's next 5s poll confirms an external worker was removed
      // (10 -> 9). Notice must disappear immediately (9 + 1 = 10 <= 10).
      when(() => client.projectAgent('lead-1')).thenAnswer(
        (_) async => statusWithExternalCount(9),
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();

      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'U290: automatic reconcile after unknown outcome preserves newer parent lead status when options resolve late',
    (tester) async {
      ProjectAgentStatus statusWithExternalCount(int count) =>
          ProjectAgentStatus.fromJson({
            'capable': true,
            'lead': {
              ..._leadBase,
              'workers': [
                for (var i = 1; i <= count; i++)
                  {
                    'name': 'ext-$i',
                    'sessionId': 'w-ext-$i',
                    'status': 'idle',
                    'title': '外部成员 $i',
                    'lastReportAt': null,
                  },
              ],
            },
          });

      var leadCalls = 0;
      when(() => client.projectAgent('lead-1')).thenAnswer((_) async {
        leadCalls++;
        // Call 1: ProjectAgentScreen initial read (9)
        // Call 2: WorkerAssignmentSheet initial _loadOptions lead read (9)
        // Call 3: _reconcile lead read after unknown outcome (still stale 9)
        // Call 4+: parent 5s poll confirms 10 workers!
        return statusWithExternalCount(leadCalls <= 3 ? 9 : 10);
      });

      var optionsCalls = 0;
      final reconcileOptions = Completer<ProjectAgentAssignmentOptions>();
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer((_) {
        optionsCalls++;
        if (optionsCalls == 1) {
          return Future.value(
            _options(
              remaining: 10,
              candidates: [
                {'sessionId': 'w-ready-1', 'reason': null},
                {'sessionId': 'w-ready-2', 'reason': null},
              ],
            ),
          );
        }
        return reconcileOptions.future;
      });

      var assignPosts = 0;
      when(
        () => client.assignProjectAgentWorkers('lead-1', ['w-ready-1']),
      ).thenAnswer((_) async {
        assignPosts++;
        throw ApiException(
          'request_failed',
          controlOutcome:
              AgentKibRemoteContract.remoteControlOutcomes['outcomeUnknown']!,
        );
      });

      await pumpScreen(tester);
      final assignEntry = find.byKey(
        const ValueKey('project-agent-assign-workers'),
      );
      await tester.scrollUntilVisible(
        assignEntry,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(assignEntry);
      await tester.pumpAndSettle();

      // Tick one candidate and submit -> outcome-unknown starts automatic _reconcile.
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('assign-workers-confirm')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(assignPosts, 1);
      expect(leadCalls, 3);
      expect(optionsCalls, 2);

      // While _reconcile's options GET is still pending, parent's 5s poll confirms 10 workers.
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(leadCalls, greaterThanOrEqualTo(4));

      // Now release _reconcile's options GET. Reconcile must keep parent's 10, not stale 9.
      reconcileOptions.complete(
        _options(
          remaining: 10,
          candidates: [
            {'sessionId': 'w-ready-2', 'reason': null},
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(assignPosts, 1);
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-2')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('assign-workers-over-ten-notice')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'localizes Assign Workers copy and U290 notices cleanly across zh, zh_Hant, en, and ja',
    (tester) async {
      final elevenWorkers = [
        for (var i = 1; i <= 11; i++)
          {
            'name': 'w$i',
            'sessionId': 'w-l10n-$i',
            'status': 'idle',
            'title': 'Worker $i',
            'lastReportAt': null,
          },
      ];
      when(() => client.projectAgent('lead-1')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {..._leadBase, 'workers': elevenWorkers},
        }),
      );
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 10,
          candidates: [
            {'sessionId': 'w-ready-1', 'reason': null},
          ],
        ),
      );
      final cases = <(Locale, String, String, String, String)>[
        (
          const Locale('zh'),
          '指派 Worker',
          '确认指派',
          '超过 10 个 Worker 可能影响电脑性能',
          '名额已满',
        ),
        (
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
          '指派 Worker',
          '確認指派',
          '超過 10 個 Worker 可能影響電腦效能',
          '名額已滿',
        ),
        (
          const Locale('en'),
          'Assign Workers',
          'Assign',
          'More than 10 Workers may affect computer performance',
          'Limit reached',
        ),
        (
          const Locale('ja'),
          'ワーカーを割り当てる',
          '割り当てる',
          'ワーカーが 10 件を超えるとコンピューターの性能に影響する場合があります',
          '上限に到達',
        ),
      ];
      for (final (locale, entryLabel, confirmLabel, noticeLabel, fullLabel)
          in cases) {
        clearWorkerAssignmentCache();
        when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
          (_) async => _options(
            remaining: 10,
            candidates: [
              {'sessionId': 'w-ready-1', 'reason': null},
            ],
          ),
        );
        await pumpScreen(tester, locale: locale);
        final assignEntry = find.byKey(
          const ValueKey('project-agent-assign-workers'),
        );
        await tester.scrollUntilVisible(
          assignEntry,
          240,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text(entryLabel), findsOneWidget);
        await tester.tap(assignEntry);
        await tester.pumpAndSettle();
        expect(find.text(confirmLabel), findsOneWidget);
        expect(find.text(noticeLabel), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());

        clearWorkerAssignmentCache();
        when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
          (_) async => _options(
            remaining: 0,
            candidates: [
              {'sessionId': 'w-ready-1', 'reason': null},
            ],
          ),
        );
        await pumpScreen(tester, locale: locale);
        await tester.scrollUntilVisible(
          assignEntry,
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(assignEntry);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('assign-workers-limit-reached')),
              )
              .data,
          fullLabel,
        );
        expect(find.text(noticeLabel), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );
}
