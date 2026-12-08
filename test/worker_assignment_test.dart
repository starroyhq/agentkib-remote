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
      await tester.tap(
        find.byKey(const ValueKey('project-agent-assign-workers')),
      );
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

      // Assigned checkmark, short status phrases, remaining quota.
      expect(find.byKey(const ValueKey('assign-worker-check-w-assigned')), findsOneWidget);
      expect(find.text('未连接'), findsOneWidget);
      expect(find.text('未登录'), findsOneWidget);
      expect(find.text('占用中'), findsOneWidget);
      expect(find.text('仅可查看'), findsOneWidget);
      expect(find.text('还可指派 2 个 Worker'), findsOneWidget);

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

      // Selecting updates remaining count live and disables unavailable rows.
      await tester.tap(find.byKey(const ValueKey('assign-worker-row-w-ready-1')));
      await tester.pump();
      expect(find.text('还可指派 1 个 Worker'), findsOneWidget);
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
      expect(find.text('还可指派 2 个 Worker'), findsOneWidget);

      // Background refresh completes with updated remaining count.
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
      expect(find.text('还可指派 1 个 Worker'), findsOneWidget);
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

      // Candidates remain visible.
      expect(find.text('实现登录校验'), findsOneWidget);
      expect(find.text('未连接'), findsOneWidget);
      expect(find.text('还可指派 2 个 Worker'), findsOneWidget);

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
    'localizes Assign Workers copy cleanly across zh, zh_Hant, en, and ja',
    (tester) async {
      when(() => client.projectAgentAssignmentOptions('lead-1')).thenAnswer(
        (_) async => _options(
          remaining: 1,
          candidates: [
            {'sessionId': 'w-ready-1', 'reason': null},
          ],
        ),
      );
      final cases = <(Locale, String, String, String)>[
        (const Locale('zh'), '指派 Worker', '确认指派', '还可指派 1 个 Worker'),
        (
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
          '指派 Worker',
          '確認指派',
          '還可指派 1 個 Worker',
        ),
        (const Locale('en'), 'Assign Workers', 'Assign', '1 Worker slot remaining'),
        (const Locale('ja'), 'ワーカーを割り当てる', '割り当てる', 'あと 1 件割り当て可能'),
      ];
      for (final (locale, entryLabel, confirmLabel, remainingLabel) in cases) {
        clearWorkerAssignmentCache();
        await pumpScreen(tester, locale: locale);
        expect(find.text(entryLabel), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('project-agent-assign-workers')));
        await tester.pumpAndSettle();
        expect(find.text(confirmLabel), findsOneWidget);
        expect(find.text(remainingLabel), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );
}
