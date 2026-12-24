import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/delegation.dart';
import 'package:agentkib_remote/conversations/project_agent_reasons.dart';
import 'package:agentkib_remote/conversations/project_agent_screen.dart';
import 'package:agentkib_remote/conversations/worker_role_presets.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_delegation.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/session_row.dart';
import 'package:agentkib_remote/ui/settings_row.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';

class _Host extends Mock implements HostRepository {}

class _Client extends Mock implements AgentKibClient {}

class _Controller extends Mock implements ConversationController {}

const _lead = {
  'sessionId': 's',
  'paused': false,
  'reason': null,
  'scope': {
    'workspaceIds': ['w1'],
    'policies': ['workspace-write-on-request'],
    'maxLanes': 4,
    'maxAutoTurns': 25,
    'approvals': ['command'],
    'answers': false,
  },
  'pendingReports': 0,
  'workers': [
    {
      'name': 'api',
      'sessionId': 'codex-1',
      'status': 'running',
      'title': 'Fix login',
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
            'agent': 'claude-code',
            'availability': 'readable',
            'archived': false,
            'sidechain': false,
            ...session,
          },
      ],
      'workspaces': [
        {'id': 'w1', 'name': 'App', 'path': '/fixture/app'},
      ],
    });

void main() {
  test(
    'uses the disconnected Worker label for both Claude handover reasons',
    () {
      const locales = [
        Locale('zh', 'CN'),
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        Locale('en'),
        Locale('ja'),
      ];
      for (final locale in locales) {
        for (final code in [
          'claude-handover-initialize-unconfirmed',
          'claude-handover-settings-unconfirmed',
        ]) {
          final failure = extractProjectAgentFailure(
            StateError('Request refused [reason=$code]'),
            locale,
          );
          expect(failure.code, code);
          expect(
            failure.phrase,
            projectAgentReasonPhrase(locale, 'worker-terminal-disconnected'),
          );
          expect(failure.retry, ProjectAgentRetryPolicy.afterRefresh);
          expect(failure.recovery, ProjectAgentRecoveryKind.refresh);
        }
      }
    },
  );

  late _Host host;
  late _Client client;
  late _Controller controller;
  late Map<String, Object?> device;

  setUp(() {
    host = _Host();
    client = _Client();
    controller = _Controller();
    device = {
      'id': 'phone',
      'name': 'Phone',
      'accessMode': 'full',
      'send': true,
      'approve': true,
      'manage': true,
      'advancedControl': true,
    };
    when(() => host.access).thenAnswer(
      (_) => Access.fromJson({'status': 'approved', 'device': device}),
    );
    when(() => host.catalog).thenReturn(_catalog([]));
    when(() => client.connection).thenReturn(
      HostConnection.https(Uri.parse('https://synthetic.example.test')),
    );
    when(() => controller.host).thenReturn(host);
    when(() => controller.client).thenReturn(client);
    when(() => controller.session).thenReturn(
      SessionSummary.fromJson({
        'id': 's',
        'agent': 'claude-code',
        'title': 'Release',
        'workspace_id': 'w1',
      }),
    );
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: ProjectAgentScreen(
          controller: controller,
          monotonicMilliseconds: () =>
              tester.binding.clock.now().millisecondsSinceEpoch,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('shows only a future Worker recheck from the host overview', (
    tester,
  ) async {
    var hostNow = 1796370000000;
    Map<String, Object?> worker(String sessionId, [int? retryAt]) => {
      'name': sessionId,
      'sessionId': sessionId,
      'status': 'unavailable',
      'admissionRetryAt': ?retryAt,
    };
    var workers = [
      worker('pending-worker', hostNow + 2000),
      worker('expired-worker', hostNow),
      worker('older-host-worker'),
    ];
    when(() => client.projectAgent('s')).thenAnswer(
      (_) async => ProjectAgentStatus.fromJson({
        'hostNow': hostNow,
        'lead': {..._lead, 'workers': workers},
      }),
    );
    await pump(tester);
    expect(find.text('Check again in 2 s'), findsOneWidget);
    expect(find.textContaining('Check again in'), findsOneWidget);

    workers = [worker('pending-worker'), ...workers.skip(1)];
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.text('pending-worker'), findsOneWidget);
    expect(find.textContaining('Check again in'), findsNothing);

    hostNow += 10000;
    workers = [worker('pending-worker', hostNow + 2000)];
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.text('Check again in 2 s'), findsOneWidget);
    verify(() => client.projectAgent('s')).called(3);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final editSettings in [false, true]) {
    testWidgets(
      'expires a Worker recheck on the same overview (edit settings: $editSettings)',
      (tester) async {
        const hostNow = 1796370000000;
        final overview = ProjectAgentStatus.fromJson({
          'hostNow': hostNow,
          'lead': {
            ..._lead,
            'workers': [
              {
                'name': 'pending-worker',
                'sessionId': 'pending-worker',
                'status': 'unavailable',
                'admissionRetryAt': hostNow + 2000,
              },
            ],
          },
        });
        when(() => client.projectAgent('s')).thenAnswer((_) async => overview);
        await pump(tester);
        expect(find.text('Check again in 2 s'), findsOneWidget);

        for (final expected in ['Check again in 1 s', null]) {
          if (editSettings) {
            await tester.tap(find.byKey(const ValueKey('project-agent-edit')));
            await tester.pump();
            expect(find.text('pending-worker'), findsNothing);
          }
          await tester.pump(const Duration(seconds: 1));
          if (editSettings) {
            await tester.tap(find.text('Cancel'));
            await tester.pump();
          }
          expect(find.text('pending-worker'), findsOneWidget);
          if (expected == null) {
            expect(find.textContaining('Check again in'), findsNothing);
          } else {
            expect(find.text(expected), findsOneWidget);
          }
        }
        verify(() => client.projectAgent('s')).called(1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'sets a conversation up as a Project Agent from a device with full access',
    (tester) async {
      when(() => client.projectAgent('s')).thenAnswer(
        (_) async =>
            ProjectAgentStatus.fromJson({'lead': null, 'capable': true}),
      );
      when(
        () => client.manageProjectAgent(
          's',
          'designate',
          scope: any(named: 'scope'),
        ),
      ).thenAnswer(
        (_) async =>
            ProjectAgentStatus.fromJson({'lead': _lead, 'capable': true}),
      );
      await pump(tester);
      await tester.tap(find.text('Make Project Agent…'));
      await tester.pump();
      // A toggle row switches at its switch.
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(
            SettingsRow,
            'Workers\' approvals to run commands outside the sandbox',
          ),
          matching: find.byType(LiquidGlassSwitch),
        ),
      );
      await tester.pump();
      final make = find.text('Make Project Agent');
      await tester.tap(make);
      await tester.pump();
      await tester.pump();
      final scope =
          verify(
                () => client.manageProjectAgent(
                  's',
                  'designate',
                  scope: captureAny(named: 'scope'),
                ),
              ).captured.single
              as Map<String, Object?>;
      expect(scope, {
        'maxAutoTurns': 25,
        'stallMinutes': 10,
        'approvals': ['command'],
        'answers': false,
      });
      await tester.pumpAndSettle();
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 2000));
      await tester.pumpAndSettle();
      expect(find.text('1 worker'), findsOneWidget);
      expect(find.text('api'), findsOneWidget);
      expect(find.text('Pause delegation'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    "stops a worker's turn, lets a worker go, and changes the settings",
    (tester) async {
      final running = {
        ..._lead,
        'workers': [
          {
            'name': 'api',
            'sessionId': 'codex-1',
            'status': 'running',
            'stopEnabled': true,
            'title': 'Fix login',
            'lastReportAt': null,
          },
        ],
      };
      final answer = ProjectAgentStatus.fromJson({
        'lead': running,
        'capable': true,
      });
      when(() => client.projectAgent('s')).thenAnswer((_) async => answer);
      when(
        () => client.manageProjectAgent(
          's',
          any(),
          scope: any(named: 'scope'),
          worker: any(named: 'worker'),
        ),
      ).thenAnswer((_) async => answer);
      await pump(tester);
      final actions = find.byKey(const ValueKey('worker-actions-codex-1'));
      await tester.tap(actions);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();
      verify(
        () => client.manageProjectAgent('s', 'stop-worker', worker: 'codex-1'),
      ).called(1);
      // Letting one go asks first, and says what stays.
      await tester.tap(actions);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Its conversation stays'), findsOneWidget);
      await tester.tap(find.text('Remove').last);
      await tester.pumpAndSettle();
      verify(
        () =>
            client.manageProjectAgent('s', 'remove-worker', worker: 'codex-1'),
      ).called(1);
      // Its settings: the setup form again, with what it may do now.
      final edit = find.byKey(const ValueKey('project-agent-edit'));
      await tester.scrollUntilVisible(
        edit,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(edit);
      await tester.pumpAndSettle();
      final save = find.text('Save');
      await tester.tap(save);
      await tester.pumpAndSettle();
      final scope =
          verify(
                () => client.manageProjectAgent(
                  's',
                  'update',
                  scope: captureAny(named: 'scope'),
                ),
              ).captured.single
              as Map<String, Object?>;
      expect(scope, {
        'maxAutoTurns': 25,
        'stallMinutes': 10,
        'approvals': ['command'],
        'answers': false,
      });
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('offers a device only what it may do with a worker', (
    tester,
  ) async {
    // It may stop a turn but neither let a worker go nor change the settings.
    device = {
      'id': 'phone',
      'name': 'Phone',
      'accessMode': 'full',
      'send': true,
    };
    when(() => client.projectAgent('s')).thenAnswer(
      (_) async => ProjectAgentStatus.fromJson({
        'lead': {
          ..._lead,
          'workers': [
            {
              'name': 'api',
              'sessionId': 'codex-1',
              'status': 'idle',
              'stopEnabled': false,
              'title': null,
              'lastReportAt': null,
            },
          ],
        },
        'capable': true,
      }),
    );
    await pump(tester);
    // An idle worker has no turn to stop, and nothing else is this device's.
    expect(find.byKey(const ValueKey('worker-actions-codex-1')), findsNothing);
    expect(find.byKey(const ValueKey('project-agent-edit')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shows a device without full access the state, and no controls', (
    tester,
  ) async {
    device = {'id': 'phone', 'name': 'Phone', 'send': true, 'manage': true};
    when(() => client.projectAgent('s')).thenAnswer(
      (_) async =>
          ProjectAgentStatus.fromJson({'lead': _lead, 'capable': true}),
    );
    await pump(tester);
    expect(find.text('1 worker'), findsOneWidget);
    expect(find.text('Pause delegation'), findsNothing);
    expect(find.text('Stop being a Project Agent'), findsNothing);
    expect(find.byKey(const ValueKey('worker-actions-codex-1')), findsNothing);
    expect(find.byKey(const ValueKey('project-agent-edit')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('omits the designate control when the session cannot lead', (
    tester,
  ) async {
    when(() => client.projectAgent('s')).thenAnswer(
      (_) async =>
          ProjectAgentStatus.fromJson({'lead': null, 'capable': false}),
    );
    await pump(tester);
    expect(find.text('Make Project Agent'), findsNothing);
    expect(find.text('Make Project Agent…'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'disables designation on an older host and checks availability once',
    (tester) async {
      when(() => client.projectAgent('s')).thenAnswer(
        (_) async => throw const ApiException('not_found', statusCode: 404),
      );
      await pump(tester);
      final designate = find.widgetWithText(
        LiquidGlassButton,
        'Make Project Agent',
      );
      expect(tester.widget<LiquidGlassButton>(designate).onPressed, isNull);
      expect(find.byType(ErrorNotice), findsNothing);
      await tester.pump(const Duration(seconds: 12));
      verify(() => client.projectAgent('s')).called(1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'disables designation over a local network without asking the host',
    (tester) async {
      when(
        () => client.connection,
      ).thenReturn(HostConnection.lan(Uri.parse('http://192.168.1.20:8787')));
      await pump(tester);
      final designate = find.widgetWithText(
        LiquidGlassButton,
        'Make Project Agent',
      );
      expect(tester.widget<LiquidGlassButton>(designate).onPressed, isNull);
      verifyNever(() => client.projectAgent(any()));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets("opens a Worker in place of the Project Agent's conversation", (
    tester,
  ) async {
    when(() => client.projectAgent('s')).thenAnswer(
      (_) async =>
          ProjectAgentStatus.fromJson({'lead': _lead, 'capable': true}),
    );
    final router = GoRouter(
      initialLocation: '/list',
      routes: [
        GoRoute(path: '/list', builder: (_, _) => const Text('list')),
        GoRoute(
          path: '/conversation/:id',
          builder: (_, state) => Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => ProjectAgentScreen(controller: controller),
                ),
              ),
              child: Text('conversation ${state.pathParameters['id']}'),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        routerConfig: router,
      ),
    );
    unawaited(router.push('/conversation/s'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('conversation s'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('api'));
    await tester.pumpAndSettle();
    // One conversation is on screen at a time: the Worker's took the place of
    // the Project Agent's, and of this page over it.
    expect(find.text('conversation codex-1'), findsOneWidget);
    expect(find.byType(ProjectAgentScreen), findsNothing);
    expect(find.text('conversation s', skipOffstage: false), findsNothing);
    // Back leads to where the Project Agent's conversation was opened from.
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('list'), findsOneWidget);
    expect(find.text('conversation codex-1'), findsNothing);
  });

  for (final reason in ['usage-limit', 'report-undelivered']) {
    testWidgets(
      'shows automatic recovery for $reason without asking to resume',
      (tester) async {
        when(() => client.projectAgent('s')).thenAnswer(
          (_) async => ProjectAgentStatus.fromJson({
            'lead': {
              ..._lead,
              'paused': true,
              'reason': reason,
              'recovering': true,
              'workers': [],
            },
          }),
        );

        await pump(tester);

        expect(find.text('Resuming delegation…'), findsOneWidget);
        expect(find.text('Resume delegation'), findsNothing);
        expect(
          find.text('No workers yet. Ask this conversation to open one.'),
          findsNothing,
        );
      },
    );
  }

  testWidgets(
    'shows automatic recovery in the delegation mark and keeps it out of Needs you',
    (tester) async {
      final catalog = _catalog([
        {
          'id': 'lead-1',
          'title': 'Release',
          'orchestration': {
            'role': 'lead',
            'paused': true,
            'reason': 'report-undelivered',
            'recovering': true,
          },
        },
      ]);
      late DelegationMark mark;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Builder(
            builder: (context) {
              mark = delegationMark(
                catalog.sessions.single.orchestration,
                AppLocalizations.of(context),
              )!;
              return Scaffold(body: InboxDelegation(catalog: catalog));
            },
          ),
        ),
      );

      expect(mark.text, 'Project Agent · Resuming delegation…');
      expect(find.byKey(const ValueKey('inbox-delegation')), findsNothing);
    },
  );

  testWidgets(
    'marks a Worker with its Project Agent in lists, and lists a paused one under Needs you',
    (tester) async {
      final catalog = _catalog([
        {
          'id': 'lead-1',
          'title': 'Release',
          'orchestration': {
            'role': 'lead',
            'workers': 1,
            'paused': true,
            'reason': 'auto-turn-limit',
          },
        },
        {
          'id': 'codex-1',
          'agent': 'codex',
          'title': 'Fix login',
          'orchestration': {
            'role': 'worker',
            'leadId': 'lead-1',
            'name': 'api',
          },
        },
      ]);
      late DelegationMark worker;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Builder(
            builder: (context) {
              final s = AppLocalizations.of(context);
              worker = delegationMark(
                catalog.sessions[1].orchestration,
                s,
                catalog: catalog,
              )!;
              return Scaffold(
                body: ListView(
                  children: [
                    SessionRow(
                      title: 'Fix login',
                      agent: 'codex',
                      delegation: worker.text,
                      delegationLabel: worker.label,
                    ),
                    InboxDelegation(catalog: catalog),
                  ],
                ),
              );
            },
          ),
        ),
      );
      expect(worker.text, 'Worker · Delegated by Release');
      expect(worker.label, 'Worker · Delegated by Release');
      expect(
        find.bySemanticsLabel(RegExp('Delegated by Release')),
        findsWidgets,
      );
      expect(find.text('Delegation paused'), findsWidgets);
      expect(find.text('Release'), findsOneWidget);
    },
  );

  testWidgets(
    'displays Worker model, reasoning effort, and speed summary like desktop (U55)',
    (tester) async {
      when(() => client.projectAgent('s')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            ..._lead,
            'workers': [
              {
                'name': 'codex-fast',
                'sessionId': 'w-1',
                'status': 'running',
                'title': 'Refactor auth',
                'settings': {
                  'model': {'id': 'gpt-5.4', 'label': 'GPT-5.4'},
                  'reasoningEffort': 'high',
                  'speed': {'id': 'priority', 'label': 'Priority'},
                  'editable': true,
                },
              },
              {
                'name': 'claude-max',
                'sessionId': 'w-2',
                'status': 'idle',
                'title': null,
                'settings': {
                  'model': {'id': 'claude-opus-4-6', 'label': 'Opus 4.6'},
                  'reasoningEffort': 'max',
                  'speed': null,
                  'editable': false,
                  'reason': 'running',
                },
              },
              {
                'name': 'codex-std',
                'sessionId': 'w-3',
                'status': 'idle',
                'settings': {
                  'model': {'id': 'o3', 'label': ''},
                  'reasoningEffort': 'none',
                  'speed': {'id': null},
                  'editable': true,
                },
              },
              {
                'name': 'codex-ultra',
                'sessionId': 'w-4',
                'status': 'idle',
                'settings': {
                  'model': null,
                  'reasoningEffort': null,
                  'speed': {'id': 'ultrafast'},
                  'editable': true,
                },
              },
              {
                'name': 'custom-tier',
                'sessionId': 'w-5',
                'status': 'idle',
                'settings': {
                  'model': null,
                  'reasoningEffort': 'ultra',
                  'speed': {'id': 'turbo', 'label': 'Turbo'},
                  'editable': true,
                },
              },
              {
                'name': 'legacy-worker',
                'sessionId': 'w-6',
                'status': 'idle',
                'title': 'Legacy task',
              },
            ],
          },
        }),
      );

      // Simplified Chinese formatting.
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ProjectAgentScreen(controller: controller),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('GPT-5.4 · 高 · 快速'), findsOneWidget);
      expect(find.text('Refactor auth'), findsOneWidget);
      expect(find.text('Opus 4.6 · 最高'), findsOneWidget);
      expect(find.text('o3 · 无 · 标准'), findsOneWidget);
      expect(find.text('超快'), findsOneWidget);
      expect(find.text('Ultra · Turbo'), findsOneWidget);
      expect(find.text('Legacy task'), findsOneWidget);
      // Read-only: no extra hint telling the user to open the conversation to edit.
      expect(find.textContaining('running'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      // English formatting.
      await pump(tester);
      expect(find.text('GPT-5.4 · High · Fast'), findsOneWidget);
      expect(find.text('Opus 4.6 · Max'), findsOneWidget);
      expect(find.text('o3 · None · Standard'), findsOneWidget);
      expect(find.text('Ultrafast'), findsOneWidget);
      expect(find.text('Ultra · Turbo'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'displays Worker row status labels matching desktop project-agent-copy across 4 locales',
    (tester) async {
      when(() => client.projectAgent('s')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            ..._lead,
            'workers': [
              {'name': 'w-idle', 'sessionId': 'w1', 'status': 'idle'},
              {'name': 'w-run', 'sessionId': 'w2', 'status': 'running'},
              {'name': 'w-start', 'sessionId': 'w3', 'status': 'starting'},
              {
                'name': 'w-approve',
                'sessionId': 'w4',
                'status': 'awaiting-approval',
              },
              {'name': 'w-input', 'sessionId': 'w5', 'status': 'waiting-input'},
              {
                'name': 'w-unknown',
                'sessionId': 'w6',
                'status': 'unavailable',
              },
            ],
          },
        }),
      );

      final expected = <(Locale, List<String>)>[
        (
          const Locale('zh'),
          ['空闲', '运行中', '启动中', '等你审批', '等你回答', '状态未知'],
        ),
        (
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
          ['閒置', '執行中', '啟動中', '等你核准', '等你回答', '狀態未知'],
        ),
        (
          const Locale('ja'),
          ['待機中', '実行中', '起動中', '承認待ち', '回答待ち', '状態不明'],
        ),
        (
          const Locale('en'),
          [
            'Idle',
            'Running',
            'Starting',
            'Waiting for your approval',
            'Waiting for your answer',
            'Status unknown',
          ],
        ),
      ];

      for (final (locale, labels) in expected) {
        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ProjectAgentScreen(controller: controller),
          ),
        );
        await tester.pump();
        await tester.pump();
        for (final label in labels) {
          expect(
            find.text(label),
            findsOneWidget,
            reason: 'Expected "$label" for locale $locale',
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  for (final configured in [false, true]) {
    for (final toolsReady in <bool?>[true, false, null]) {
      testWidgets(
        'only shows a tools badge for false (configured=$configured, toolsReady=$toolsReady)',
        (tester) async {
          when(() => client.projectAgent('s')).thenAnswer(
            (_) async => ProjectAgentStatus.fromJson({
              'capable': true,
              'eligibility': {
                'availability': {'available': true},
                'toolsReady': toolsReady,
              },
              'lead': configured ? _lead : null,
            }),
          );
          await pump(tester);

          final badges = find.byKey(const ValueKey('project-agent-lead-badges'));
          final label = find.text('Tools not ready');
          expect(badges, toolsReady == false ? findsOneWidget : findsNothing);
          expect(label, toolsReady == false ? findsOneWidget : findsNothing);
          expect(find.text('Tools ready'), findsNothing);
          expect(find.text('Tools unconfirmed'), findsNothing);
          if (!configured) {
            final designate = find.widgetWithText(
              LiquidGlassButton,
              'Make Project Agent…',
            );
            expect(
              tester.widget<LiquidGlassButton>(designate).onPressed,
              isNotNull,
            );
          }
        },
      );
    }
  }

  testWidgets(
    'keeps the eligibility reason and designate disabled for an unavailable lead',
    (tester) async {
      when(() => client.projectAgent('s')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'eligibility': {
            'availability': {
              'available': false,
              'reason': 'lead-claude-terminal-disconnected',
            },
            'toolsReady': null,
          },
          'lead': null,
        }),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ProjectAgentScreen(controller: controller),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('未连接'), findsOneWidget);
      expect(find.text('工具待确认'), findsNothing);
      expect(find.text('工具已就绪'), findsNothing);
      final designate = find.widgetWithText(
        LiquidGlassButton,
        '设为项目 Agent',
      );
      expect(tester.widget<LiquidGlassButton>(designate).onPressed, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'separates worker role badge from task title, renders unavailable short status word without tooltip/prose, honors actions.stop, and edits/clears roles with 8 presets and roleChanges',
    (tester) async {
      var currentStatus = ProjectAgentStatus.fromJson({
        'capable': true,
        'eligibility': {
          'availability': {'available': true},
          'toolsReady': null,
        },
        'lead': {
          ..._lead,
          'roleChanges': [
            {
              'workerSessionId': 'codex-1',
              'roleLabel': '软件架构师',
              'updatedAt': '2026-11-28T07:00:00.000Z',
              'updatedBy': 'project-agent',
            },
          ],
          'workers': [
            {
              'name': 'api',
              'sessionId': 'codex-1',
              'status': 'running',
              'stopEnabled': true,
              'title': '重构认证接口',
              'role': {
                'label': '后端工程师',
                'description': '负责后台服务、协议和测试；不修改界面。',
                'updatedAt': '2026-11-28T07:30:00.000Z',
                'updatedBy': 'user',
              },
              'eligibility': {
                'executionSide': 'terminal',
                'availability': {
                  'available': false,
                  'reason': 'worker-terminal-disconnected',
                },
                'actions': {'stop': false},
              },
            },
            {
              'name': 'devin-w',
              'sessionId': 'devin-2',
              'status': 'idle',
              'title': '检查构建产物',
              'eligibility': {
                'executionSide': 'external',
                'availability': {
                  'available': false,
                  'reason': 'devin-login-required',
                },
                'actions': <String, Object?>{},
              },
            },
          ],
        },
      });

      when(() => client.projectAgent('s')).thenAnswer((_) async => currentStatus);
      when(
        () => client.manageProjectAgent(
          's',
          'worker-role',
          worker: any(named: 'worker'),
          role: any(named: 'role'),
          clearRole: any(named: 'clearRole'),
        ),
      ).thenAnswer((invocation) async {
        final clearRole = invocation.namedArguments[#clearRole] as bool;
        final roleInput = invocation.namedArguments[#role] as WorkerRoleInput?;
        currentStatus = ProjectAgentStatus.fromJson({
          'capable': true,
          'eligibility': {
            'availability': {'available': true},
            'toolsReady': true,
          },
          'lead': {
            ..._lead,
            'roleChanges': [
              {
                'workerSessionId': 'codex-1',
                'roleLabel': '软件架构师',
                'updatedAt': '2026-11-28T07:00:00.000Z',
                'updatedBy': 'project-agent',
              },
              {
                'workerSessionId': 'codex-1',
                'roleLabel': clearRole ? null : roleInput?.label,
                'updatedAt': '2026-11-28T08:00:00.000Z',
                'updatedBy': 'user',
              },
            ],
            'workers': [
              {
                'name': 'api',
                'sessionId': 'codex-1',
                'status': 'running',
                'stopEnabled': true,
                'title': '重构认证接口',
                if (!clearRole && roleInput != null)
                  'role': {
                    'label': roleInput.label,
                    'description': roleInput.description,
                    'updatedAt': '2026-11-28T08:00:00.000Z',
                    'updatedBy': 'user',
                  },
              },
            ],
          },
        });
        return currentStatus;
      });

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ProjectAgentScreen(controller: controller),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('project-agent-lead-badges')),
        findsNothing,
      );
      // Role badge separate from current task title.
      expect(
        find.byKey(const ValueKey('worker-role-badge-codex-1')),
        findsOneWidget,
      );
      expect(find.text('后端工程师'), findsOneWidget);
      expect(find.text('重构认证接口'), findsOneWidget);
      // Execution side + short unavailable words with zero Tooltip prose.
      expect(find.text('终端'), findsOneWidget);
      expect(find.text('外部'), findsOneWidget);
      final unavailBadge = find.byKey(
        const ValueKey('worker-unavailable-codex-1'),
      );
      expect(unavailBadge, findsOneWidget);
      expect(find.text('未连接'), findsOneWidget);
      expect(find.text('未登录'), findsOneWidget);
      expect(
        find.ancestor(of: unavailBadge, matching: find.byType(Tooltip)),
        findsNothing,
      );
      // roleChanges initial entry from project-agent.
      expect(
        find.text('项目 Agent 将 api 的职责设为「软件架构师」'),
        findsOneWidget,
      );

      // eligibility.actions['stop'] == false disables Stop item in menu.
      await tester.tap(find.byKey(const ValueKey('worker-actions-codex-1')));
      await tester.pumpAndSettle();
      final stopItem = find.byKey(const ValueKey('worker-stop'));
      expect(stopItem, findsOneWidget);
      expect(
        tester
            .widget<InkWell>(
              find.descendant(of: stopItem, matching: find.byType(InkWell)),
            )
            .onTap,
        isNull,
      );
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Open role editor for codex-1.
      await tester.tap(find.byKey(const ValueKey('worker-role-edit-codex-1')));
      await tester.pumpAndSettle();
      expect(find.text('api · 职责'), findsOneWidget);
      // Verify all eight formal job-title presets are available.
      for (final (id, label) in [
        ('architect', '软件架构师'),
        ('frontend', '前端工程师'),
        ('backend', '后端工程师'),
        ('qa', '测试工程师'),
        ('release', '发布工程师'),
        ('reviewer', '代码审查工程师'),
        ('product', '产品经理'),
        ('designer', 'UI/UX 设计师'),
      ]) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('worker-role-preset-$id')),
            matching: find.text(label),
          ),
          findsOneWidget,
        );
      }
      final reviewer = workerRolePresets(
        const Locale('zh'),
      ).singleWhere((preset) => preset.id == 'reviewer');
      await tester.tap(
        find.byKey(const ValueKey('worker-role-preset-reviewer')),
      );
      await tester.pump();
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('worker-role-label-input')),
            )
            .controller!
            .text,
        reviewer.label,
      );
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('worker-role-description-input')),
            )
            .controller!
            .text,
        reviewer.description,
      );
      // Single-line sanitization and >48 length disables Save.
      await tester.enterText(
        find.byKey(const ValueKey('worker-role-label-input')),
        'A\n${'B' * 50}',
      );
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byKey(const ValueKey('worker-role-save'))).onPressed,
        isNull,
      );
      // Tap preset "前端工程师" and save.
      await tester.tap(find.byKey(const ValueKey('worker-role-preset-frontend')));
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byKey(const ValueKey('worker-role-save'))).onPressed,
        isNotNull,
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('worker-role-save')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const ValueKey('worker-role-save')));
      await tester.pumpAndSettle();

      final savedRole =
          verify(
                () => client.manageProjectAgent(
                  's',
                  'worker-role',
                  worker: 'codex-1',
                  role: captureAny(named: 'role'),
                  clearRole: false,
                ),
              ).captured.single
              as WorkerRoleInput;
      expect(savedRole.label, '前端工程师');
      expect(find.text('前端工程师'), findsOneWidget);
      expect(find.text('你将 api 的职责设为「前端工程师」'), findsOneWidget);

      // Re-open editor and clear role.
      await tester.tap(find.byKey(const ValueKey('worker-role-edit-codex-1')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('worker-role-clear')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const ValueKey('worker-role-clear')));
      await tester.pumpAndSettle();
      verify(
        () => client.manageProjectAgent(
          's',
          'worker-role',
          worker: 'codex-1',
          role: null,
          clearRole: true,
        ),
      ).called(1);
      expect(find.text('你清除了 api 的职责'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('worker-role-badge-codex-1')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'greys out worker role button without prose when paired device lacks settings-edit permission (U16)',
    (tester) async {
      // Paired device lacks approve while lead delegates command approval -> cannot edit settings/roles.
      device = {
        'id': 'phone',
        'name': 'Phone',
        'accessMode': 'full',
        'send': true,
        'approve': false,
        'manage': true,
        'advancedControl': true,
      };
      when(() => client.projectAgent('s')).thenAnswer(
        (_) async => ProjectAgentStatus.fromJson({
          'capable': true,
          'lead': {
            ..._lead,
            'roleChanges': <Object?>[],
            'workers': [
              {
                'name': 'api',
                'sessionId': 'codex-1',
                'status': 'idle',
                'role': {
                  'label': '后端工程师',
                  'description': '负责后台服务、协议和测试；不修改界面。',
                  'updatedAt': '2026-11-28T07:30:00.000Z',
                  'updatedBy': 'user',
                },
              },
            ],
          },
        }),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ProjectAgentScreen(controller: controller),
        ),
      );
      await tester.pump();
      await tester.pump();

      final roleBtn = find.byKey(const ValueKey('worker-role-edit-codex-1'));
      expect(roleBtn, findsOneWidget);
      expect(tester.widget<OutlinedButton>(roleBtn).onPressed, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'retries transient read failures with backoff, never replays writes, reconciles unknown outcomes, and obeys U35',
    (tester) async {
      var reads = 0;
      when(() => client.projectAgent('s')).thenAnswer((_) async {
        reads++;
        if (reads == 1) {
          throw const ApiException('request_timeout', statusCode: 504);
        }
        return ProjectAgentStatus.fromJson({'capable': true, 'lead': _lead});
      });

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ProjectAgentScreen(controller: controller),
        ),
      );
      await tester.pump();
      expect(reads, 1);
      // Automatic backoff retry after 400 ms succeeds.
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(reads, 2);
      expect(find.text('1 个 Worker'), findsOneWidget);

      // Known write refusal reason (even when client conservatively sets controlOutcome: 'unknown')
      // shows its exact short phrase instead of collapsing to unknown outcome.
      when(() => client.manageProjectAgent('s', 'pause')).thenAnswer(
        (_) async => throw const ApiException(
          'project_agent_failed',
          reason: 'antigravity-acp-disabled',
          statusCode: 409,
          controlOutcome: 'unknown',
        ),
      );
      await tester.tap(find.text('暂停委派'));
      await tester.pumpAndSettle();
      expect(find.text('仅可查看'), findsOneWidget);
      verify(() => client.manageProjectAgent('s', 'pause')).called(1);

      // Unknown write reason -> 操作未完成, no replay, no desktop-only U35 text.
      when(() => client.manageProjectAgent('s', 'pause')).thenAnswer(
        (_) async => throw const ApiException(
          'project_agent_failed',
          reason: 'totally-unmapped-reason',
          statusCode: 500,
          controlOutcome: 'unknown',
        ),
      );
      await tester.tap(find.text('暂停委派'));
      await tester.pumpAndSettle();
      expect(find.text('操作未完成'), findsOneWidget);
      expect(find.textContaining('电脑'), findsNothing);
      expect(find.text('连接终端'), findsNothing);
      expect(find.text('集成设置'), findsNothing);
      expect(find.text('工作区设置'), findsNothing);
      verify(() => client.manageProjectAgent('s', 'pause')).called(1);

      // Unknown control outcome -> 结果未确认, never replays write, triggers read-only GET reconcile.
      final readsBeforeUnknown = reads;
      when(() => client.manageProjectAgent('s', 'pause')).thenAnswer(
        (_) async => throw const ApiException(
          'network_unknown',
          controlOutcome: 'unknown',
        ),
      );
      await tester.tap(find.text('暂停委派'));
      await tester.pump();
      await tester.pump();
      expect(find.text('结果未确认'), findsOneWidget);
      expect(reads, greaterThan(readsBeforeUnknown));
      verify(() => client.manageProjectAgent('s', 'pause')).called(1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('worker role presets and reason phrases cover all 4 locales cleanly', () {
    for (final locale in [
      const Locale('zh'),
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      const Locale('ja'),
      const Locale('en'),
    ]) {
      final presets = workerRolePresets(locale);
      expect(presets.map((preset) => preset.id), [
        'architect',
        'frontend',
        'backend',
        'qa',
        'release',
        'reviewer',
        'product',
        'designer',
      ]);
      for (final preset in presets) {
        expect(
          validateWorkerRoleDraft(preset.label, preset.description),
          isNotNull,
        );
      }
      expect(
        projectAgentReasonPhrase(locale, 'unknown-brand-new-code'),
        isNotEmpty,
      );
      expect(
        projectAgentReasonPhrase(locale, 'antigravity-acp-disabled'),
        isNot(projectAgentReasonPhrase(locale, 'unknown-brand-new-code')),
      );
    }
    expect(
      projectAgentReasonPhrase(const Locale('zh'), 'unknown-brand-new-code'),
      '操作未完成',
    );
    expect(
      projectAgentReasonPhrase(const Locale('en'), 'unknown-brand-new-code'),
      'Action did not complete',
    );
  });
}
