import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/delegation.dart';
import 'package:agentkib_remote/conversations/project_agent_screen.dart';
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
        home: ProjectAgentScreen(controller: controller),
      ),
    );
    await tester.pump();
    await tester.pump();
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
      final make = find.widgetWithText(FilledButton, 'Make Project Agent');
      await tester.scrollUntilVisible(
        make,
        200,
        scrollable: find.byType(Scrollable).first,
      );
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
      final save = find.widgetWithText(FilledButton, 'Save');
      await tester.scrollUntilVisible(
        save,
        200,
        scrollable: find.byType(Scrollable).first,
      );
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
      final designate = find.widgetWithText(FilledButton, 'Make Project Agent');
      expect(tester.widget<FilledButton>(designate).onPressed, isNull);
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
      final designate = find.widgetWithText(FilledButton, 'Make Project Agent');
      expect(tester.widget<FilledButton>(designate).onPressed, isNull);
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
      expect(worker.text, 'Worker api');
      expect(worker.label, 'Worker api · Delegated by Release');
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
      expect(find.text('Opus 4.6 · Maximum'), findsOneWidget);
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
}
