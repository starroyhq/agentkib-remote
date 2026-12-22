import 'dart:async';
import 'dart:typed_data';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/account_screen.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_connection_gate.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/conversations/project_agent_screen.dart';
import 'package:agentkib_remote/conversations/session_row_menu.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/diagnostics_screen.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/computer_details_screen.dart';
import 'package:agentkib_remote/hosts/computers_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/computer_row.dart';
import 'package:agentkib_remote/ui/settings_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';

import 'support/fakes.dart';

const _address = 'https://nav-safety.example.test';
const _computerName = 'Synthetic Studio';

SessionSummary _session({
  String id = 'session-orig',
  String title = 'Original session',
}) => SessionSummary.fromJson({
  ...testSession().json,
  'id': id,
  'title': title,
  'pendingInteraction': false,
});

class _NavTestClient extends FakeHostClient {
  _NavTestClient(super.connection) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'experimentalEnabled': true,
      'device': {
        ...approvedAccess().device!.json,
        'send': true,
        'approve': true,
        'manage': true,
        'organize': true,
        'advancedControl': true,
      },
    });
  }

  List<SessionSummary> sessions = [_session()];
  Future<Access> Function()? onAccess;
  int forkCalls = 0;
  final archiveActions = <String>[];

  void readyFor(String sessionId) => updates.add(
    ConversationUpdate(
      state: ConversationState(
        sessionId: sessionId,
        live: LiveState.fromJson({...state.json, 'sessionId': sessionId}),
        ready: true,
      ),
      event: const HostEvent(type: 'session-ready'),
    ),
  );

  @override
  Future<LiveState> live(String sessionId) async {
    liveReads++;
    return LiveState.fromJson({...state.json, 'sessionId': sessionId});
  }

  @override
  Future<Access> connect() async {
    final next = await (onAccess?.call() ?? Future.value(identity!));
    identity = next;
    return next;
  }

  @override
  Future<Access> access() async {
    final next = await (onAccess?.call() ?? Future.value(identity!));
    identity = next;
    return next;
  }

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': [for (final s in sessions) s.json],
    'workspaces': [
      {'id': 'workspace-test', 'name': 'Synthetic'},
    ],
  });

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      'fork': {'available': true},
      'rename': {'available': true},
      'archive': {'available': true},
    },
  });

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    if (action == 'fork') {
      forkCalls++;
      final forked = _session(id: 'session-fork', title: 'Forked session');
      sessions = [...sessions, forked];
      return ControlResult.fromJson({
        'accepted': true,
        'requestId': 'req-fork-$forkCalls',
        'sessionId': forked.id,
      });
    }
    if (action == 'archive' || action == 'unarchive') {
      archiveActions.add(action);
      return ControlResult.fromJson({
        'accepted': true,
        'requestId': 'req-arch-${archiveActions.length}',
      });
    }
    return super.sessionAction(
      action,
      context,
      agent: agent,
      parameters: parameters,
    );
  }

  @override
  Future<ControlResult> runSessionManagement(
    String sessionId, {
    required String agent,
    required String action,
    String? name,
  }) async {
    if (action == 'archive' || action == 'unarchive') {
      archiveActions.add(action);
      return ControlResult.fromJson({
        'accepted': true,
        'requestId': 'req-mgmt-${archiveActions.length}',
      });
    }
    return super.runSessionManagement(
      sessionId,
      agent: agent,
      action: action,
      name: name,
    );
  }
}

AccountRepository _account(MemorySecrets store) => AccountRepository(
  config: AppConfig(
    apiOrigin: Uri.https('api.example.test'),
    accountOrigin: Uri.https('account.example.test'),
    clientId: 'agentkib-remote-ios',
  ),
  store: store,
  client: MockClient((_) async => throw StateError('Unexpected account call')),
);

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
}

Future<GoRouter> _mountApp(
  WidgetTester tester,
  HostRepository host,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  final secrets = host.store as MemorySecrets;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        hostProvider.overrideWith((_) => host),
        accountProvider.overrideWith((_) => _account(secrets)),
        preferencesProvider.overrideWith(
          (_) => Preferences()
            ..locale = const Locale('en')
            ..reduceMotion = true
            ..reduceTransparency = true,
        ),
        secretStoreProvider.overrideWithValue(secrets),
      ],
      child: const AgentKibApp(),
    ),
  );
  await _pump(tester);
  return GoRouter.of(tester.element(find.byType(InboxScreen)));
}

class _MockHost extends Mock implements HostRepository {}

class _MockClient extends Mock implements AgentKibClient {}

class _MockController extends Mock implements ConversationController {}

const _paLead = {
  'sessionId': 'lead-s',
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
  'roleChanges': <Object?>[],
  'workers': [
    {
      'name': 'api',
      'sessionId': 'codex-1',
      'status': 'running',
      'title': 'Fix login',
      'lastReportAt': null,
      'role': {
        'label': 'Backend Engineer',
        'description': 'Own server protocols and tests.',
        'updatedAt': '2026-12-01T00:00:00.000Z',
        'updatedBy': 'user',
      },
    },
  ],
};

({
  _MockHost host,
  _MockClient client,
  _MockController controller,
}) _projectAgentMocks() {
  final host = _MockHost();
  final client = _MockClient();
  final controller = _MockController();
  when(() => host.access).thenReturn(
    Access.fromJson({
      'status': 'approved',
      'device': {
        'id': 'phone',
        'name': 'Phone',
        'accessMode': 'full',
        'send': true,
        'approve': true,
        'manage': true,
        'advancedControl': true,
      },
    }),
  );
  when(() => host.catalog).thenReturn(
    ConversationCatalog.fromJson({
      'sessions': <Object?>[],
      'workspaces': [
        {'id': 'w1', 'name': 'App', 'path': '/fixture/app'},
      ],
    }),
  );
  when(() => client.connection).thenReturn(
    HostConnection.https(Uri.parse('https://synthetic.example.test')),
  );
  when(() => client.projectAgent('lead-s')).thenAnswer(
    (_) async =>
        ProjectAgentStatus.fromJson({'lead': _paLead, 'capable': true}),
  );
  when(() => controller.host).thenReturn(host);
  when(() => controller.client).thenReturn(client);
  when(() => controller.session).thenReturn(
    SessionSummary.fromJson({
      'id': 'lead-s',
      'agent': 'claude-code',
      'title': 'Lead session',
      'workspace_id': 'w1',
    }),
  );
  return (host: host, client: client, controller: controller);
}

void main() {
  group('navigation stack preservation', () {
    testWidgets(
      'forking a conversation preserves the back stack back to the source conversation and inbox',
      (tester) async {
        late _NavTestClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              client = _NavTestClient(connection),
        );
        await host.connect(_address, name: _computerName);
        final router = await _mountApp(tester, host);

        unawaited(
          router.push<void>('/conversation/session-orig', extra: _session()),
        );
        await _pump(tester);
        client.readyFor('session-orig');
        await _pump(tester);
        expect(find.text('Original session'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await _pump(tester);
        await tester.tap(find.byKey(const ValueKey('menu-fork')));
        await _pump(tester);
        client.readyFor('session-fork');
        await _pump(tester);

        expect(client.forkCalls, 1);
        expect(find.text('Forked session'), findsOneWidget);
        final forkedScreen = tester.element(find.byType(ConversationScreen));
        expect(Navigator.canPop(forkedScreen), isTrue);
        final backButton = find.byIcon(Icons.arrow_back_ios_new);
        expect(backButton, findsOneWidget);
        expect(find.bySemanticsLabel('Back'), findsOneWidget);

        await tester.tap(backButton);
        await _pump(tester);
        expect(find.text('Original session'), findsOneWidget);
        expect(find.text('Forked session'), findsNothing);

        await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
        await _pump(tester);
        expect(find.byType(InboxScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'connection gate to Computers preserves the back button and returns to the source gate intact',
      (tester) async {
        final secrets = MemorySecrets();
        final conn = HostRepository.connection(_address);
        await SecureHostCredentials(secrets).write(
          conn.storageKey,
          HostCredentials(bearerToken: 'synthetic-token'),
        );
        final seeder = HostRepository(
          secrets,
          clientFactory: (connection, _, _) => _NavTestClient(connection),
        );
        try {
          await seeder.connect(_address, name: _computerName);
        } finally {
          seeder.dispose();
        }

        final auth = Completer<Access>();
        final host = HostRepository(
          secrets,
          clientFactory: (connection, _, _) => _NavTestClient(connection)
            ..onAccess = () => auth.future,
        );
        await host.initialize();
        final router = await _mountApp(tester, host);

        unawaited(
          router.push<void>('/conversation/session-orig', extra: _session()),
        );
        await _pump(tester);
        auth.complete(Access.fromJson({'status': 'ended'}));
        await _pump(tester);

        expect(find.byType(ConversationConnectionGate), findsOneWidget);
        expect(
          find.text('This computer needs authorization again'),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('conversation-reauthorize')));
        await _pump(tester);
        expect(find.byType(ComputersScreen), findsOneWidget);
        final computersElement = tester.element(find.byType(ComputersScreen));
        expect(Navigator.canPop(computersElement), isTrue);
        expect(find.byIcon(Icons.arrow_back_ios_new), findsOneWidget);
        expect(find.bySemanticsLabel('Back'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
        await _pump(tester);
        expect(find.byType(ComputersScreen), findsNothing);
        expect(find.byType(ConversationConnectionGate), findsOneWidget);
        expect(
          find.text('This computer needs authorization again'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Computer disconnected or changed'),
          findsNothing,
        );

        await tester.tap(
          find.byKey(const ValueKey('conversation-switch-computer')),
        );
        await _pump(tester);
        expect(find.byType(ComputersScreen), findsOneWidget);
        expect(find.byIcon(Icons.arrow_back_ios_new), findsOneWidget);

        await Navigator.maybePop(
          tester.element(find.byType(ComputersScreen)),
        );
        await _pump(tester);
        expect(find.byType(ConversationConnectionGate), findsOneWidget);

        await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
        await _pump(tester);
        expect(find.byType(InboxScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('ProjectAgentScreen dirty protection and worker stack', () {
    testWidgets(
      'guards dirty role draft and settings form against accidental back/pop',
      (tester) async {
        final mocks = _projectAgentMocks();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) =>
                          ProjectAgentScreen(controller: mocks.controller),
                    ),
                  ),
                  child: const Text('Open Lead'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Lead'));
        await tester.pumpAndSettle();

        // Dirty WorkerRoleEditor must prompt before discarding draft.
        await tester.tap(find.byKey(const ValueKey('worker-role-edit-codex-1')));
        await tester.pumpAndSettle();
        const unsaved = 'Long custom responsibilities draft that must not vanish.';
        await tester.enterText(
          find.byKey(const ValueKey('worker-role-description-input')),
          unsaved,
        );
        await tester.pump();

        // System/back pop while dirty shows destructive discard confirmation.
        await Navigator.maybePop(
          tester.element(find.byType(ProjectAgentScreen)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Discard changes?'), findsOneWidget);
        expect(find.text('Discard'), findsOneWidget);

        // Cancelling keeps the role editor open with draft intact.
        await tester.tap(find.text('Cancel').last);
        await tester.pumpAndSettle();
        expect(find.byType(ProjectAgentScreen), findsOneWidget);
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('worker-role-description-input')),
              )
              .controller!
              .text,
          unsaved,
        );

        // Confirming discard returns to ProjectAgentScreen overview (not popping the screen).
        await Navigator.maybePop(
          tester.element(find.byType(ProjectAgentScreen)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Discard'));
        await tester.pumpAndSettle();
        expect(find.byType(ProjectAgentScreen), findsOneWidget);
        expect(
          find.byKey(const ValueKey('project-agent-summary')),
          findsOneWidget,
        );

        // Dirty settings form also prompts on back/pop.
        final edit = find.byKey(const ValueKey('project-agent-edit'));
        await tester.scrollUntilVisible(
          edit,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(edit);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(LiquidGlassSwitch).last);
        await tester.pump();

        await Navigator.maybePop(
          tester.element(find.byType(ProjectAgentScreen)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Discard changes?'), findsOneWidget);
        await tester.tap(find.text('Discard'));
        await tester.pumpAndSettle();
        expect(find.byType(ProjectAgentScreen), findsOneWidget);
        expect(
          find.byKey(const ValueKey('project-agent-summary')),
          findsOneWidget,
        );

        // Clean overview pops normally back to the lead conversation.
        await Navigator.maybePop(
          tester.element(find.byType(ProjectAgentScreen)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Open Lead'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'opening a Worker pushes onto the stack and preserves return path to Project Agent and Lead',
      (tester) async {
        final mocks = _projectAgentMocks();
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
                      builder: (_) =>
                          ProjectAgentScreen(controller: mocks.controller),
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
        unawaited(router.push('/conversation/lead-s'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('conversation lead-s'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('api'));
        await tester.pumpAndSettle();

        expect(find.text('conversation codex-1'), findsOneWidget);
        router.pop();
        await tester.pumpAndSettle();
        expect(find.byType(ProjectAgentScreen), findsOneWidget);

        await Navigator.maybePop(
          tester.element(find.byType(ProjectAgentScreen)),
        );
        await tester.pumpAndSettle();
        expect(find.text('conversation lead-s'), findsOneWidget);

        router.pop();
        await tester.pumpAndSettle();
        expect(find.text('list'), findsOneWidget);
      },
    );

    testWidgets(
      'overview allows popping back while an action is busy without swallowing back',
      (tester) async {
        final mocks = _projectAgentMocks();
        final pendingPause = Completer<ProjectAgentStatus>();
        when(
          () => mocks.client.manageProjectAgent('lead-s', 'pause'),
        ).thenAnswer((_) => pendingPause.future);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) =>
                          ProjectAgentScreen(controller: mocks.controller),
                    ),
                  ),
                  child: const Text('Open Lead'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Lead'));
        await tester.pumpAndSettle();

        final pauseToggle = find.byKey(
          const ValueKey('project-agent-pause-toggle'),
        );
        await tester.scrollUntilVisible(
          pauseToggle,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(pauseToggle);
        await tester.pump();
        verify(
          () => mocks.client.manageProjectAgent('lead-s', 'pause'),
        ).called(1);

        // Overview has no unsaved draft: back button/system pop must succeed
        // immediately even while the host mutation is still pending.
        final popped = await Navigator.maybePop(
          tester.element(find.byType(ProjectAgentScreen)),
        );
        await tester.pumpAndSettle();
        expect(popped, isTrue);
        expect(find.byType(ProjectAgentScreen), findsNothing);
        expect(find.text('Open Lead'), findsOneWidget);

        // Late resolution after pop must not throw on an unmounted state.
        pendingPause.complete(
          ProjectAgentStatus.fromJson({'lead': _paLead, 'capable': true}),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('decoupled dual stop + submit buttons while running', () {
    Future<({HostRepository host, _RunningComposerClient client})>
    openRunningConversation(
      WidgetTester tester, {
      bool allowQueue = true,
      Size size = const Size(390, 844),
      double textScale = 1.0,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late _RunningComposerClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            client = _RunningComposerClient(connection, allowQueue: allowQueue),
      );
      await host.connect(_address, name: _computerName);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hostProvider.overrideWith((_) => host),
            preferencesProvider.overrideWith(
              (_) => Preferences()
                ..locale = const Locale('en')
                ..reduceMotion = true
                ..reduceTransparency = true,
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: ConversationScreen(session: testSession()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      client.ready();
      await tester.pumpAndSettle();
      return (host: host, client: client);
    }

    testWidgets(
      'empty draft shows only prominent stop; non-empty sendable and unsendable drafts show decoupled stop + send side-by-side without face-flip',
      (tester) async {
        final env = await openRunningConversation(tester, allowQueue: true);
        final stopFinder = find.byKey(const ValueKey('composer-stop'));
        final sendFinder = find.byKey(const ValueKey('composer-send'));

        // Running + empty draft: concise single stop button only.
        expect(stopFinder, findsOneWidget);
        expect(sendFinder, findsNothing);
        expect(tester.widget<ComposerCircleButton>(stopFinder).prominent, true);

        // Running + valid sendable draft: both stop (secondary) and send (prominent) visible side by side.
        await tester.enterText(find.byType(TextField), 'Next turn message');
        await tester.pumpAndSettle();
        expect(stopFinder, findsOneWidget);
        expect(sendFinder, findsOneWidget);
        final stopBtn = tester.widget<ComposerCircleButton>(stopFinder);
        final sendBtn = tester.widget<ComposerCircleButton>(sendFinder);
        expect(stopBtn.prominent, isFalse);
        expect(stopBtn.onPressed, isNotNull);
        expect(sendBtn.prominent, isTrue);
        expect(sendBtn.onPressed, isNotNull);
        expect(
          tester.getRect(stopFinder).right,
          lessThanOrEqualTo(tester.getRect(sendFinder).left),
        );

        // Running + unsendable (oversized) draft: send stays honestly disabled in the right slot, NEVER flips to stop.
        final oversized = '文' * 5500;
        await tester.enterText(find.byType(TextField), oversized);
        await tester.pumpAndSettle();
        expect(stopFinder, findsOneWidget);
        expect(sendFinder, findsOneWidget);
        final stopOnOversized = tester.widget<ComposerCircleButton>(stopFinder);
        final sendOnOversized = tester.widget<ComposerCircleButton>(sendFinder);
        expect(stopOnOversized.prominent, isFalse);
        expect(stopOnOversized.onPressed, isNotNull);
        expect(sendOnOversized.prominent, isFalse);
        expect(sendOnOversized.onPressed, isNull);

        // Tapping disabled send must NOT stop the running turn.
        await tester.tap(sendFinder);
        await tester.pumpAndSettle();
        expect(env.client.stops, 0);

        // Tapping explicit stop button stops the turn and preserves the draft.
        await tester.tap(stopFinder);
        await tester.pumpAndSettle();
        expect(env.client.stops, 1);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          oversized,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'running with non-empty draft when queue/steer unavailable keeps send disabled next to stop and fits narrow 320px large text',
      (tester) async {
        final env = await openRunningConversation(
          tester,
          allowQueue: false,
          size: const Size(320, 700),
          textScale: 1.8,
        );
        await tester.enterText(find.byType(TextField), 'Draft while blocked');
        await tester.pumpAndSettle();

        final stopFinder = find.byKey(const ValueKey('composer-stop'));
        final sendFinder = find.byKey(const ValueKey('composer-send'));
        expect(stopFinder, findsOneWidget);
        expect(sendFinder, findsOneWidget);
        expect(tester.widget<ComposerCircleButton>(stopFinder).onPressed, isNotNull);
        expect(tester.widget<ComposerCircleButton>(sendFinder).onPressed, isNull);

        final stopRect = tester.getRect(stopFinder);
        final sendRect = tester.getRect(sendFinder);
        expect(stopRect.left, greaterThanOrEqualTo(0));
        expect(sendRect.right, lessThanOrEqualTo(320));
        expect(stopRect.right, lessThanOrEqualTo(sendRect.left));
        expect(stopRect.width, greaterThanOrEqualTo(44));
        expect(stopRect.height, greaterThanOrEqualTo(44));
        expect(sendRect.width, greaterThanOrEqualTo(44));
        expect(sendRect.height, greaterThanOrEqualTo(44));

        await tester.tap(sendFinder);
        await tester.pumpAndSettle();
        expect(env.client.stops, 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'running with empty text and uploading/failed draftUploads, uploaded attachment, or resource keeps stop and dimmed send decoupled',
      (tester) async {
        final env = await openRunningConversation(tester, allowQueue: false);
        final stopFinder = find.byKey(const ValueKey('composer-stop'));
        final sendFinder = find.byKey(const ValueKey('composer-send'));

        void expectDecoupledDisabledSend() {
          expect(
            tester.widget<TextField>(find.byType(TextField)).controller!.text,
            isEmpty,
          );
          expect(stopFinder, findsOneWidget);
          expect(sendFinder, findsOneWidget);
          final stopBtn = tester.widget<ComposerCircleButton>(stopFinder);
          final sendBtn = tester.widget<ComposerCircleButton>(sendFinder);
          expect(stopBtn.prominent, isFalse);
          expect(stopBtn.onPressed, isNotNull);
          expect(sendBtn.prominent, isFalse);
          expect(sendBtn.onPressed, isNull);
          expect(
            tester.getRect(stopFinder).right,
            lessThanOrEqualTo(tester.getRect(sendFinder).left),
          );
        }

        // Empty draft starts as single prominent stop.
        expect(stopFinder, findsOneWidget);
        expect(sendFinder, findsNothing);

        final controller = ProviderScope.containerOf(
          tester.element(find.byType(ConversationScreen)),
        ).read(conversationStateProvider).acquire(testSession());
        final payload = Uint8List.fromList(const [1, 2, 3, 4]);

        // 1) In-flight draftUploads (empty text): send stays honestly dimmed
        // beside stop and never flips back to single stop.
        final pendingUpload = Completer<UploadedAttachment>();
        env.client.onUpload = (_, _, _, _) => pendingUpload.future;
        final uploadFuture = controller.startUpload(
          'capture.bin',
          'application/octet-stream',
          openStream: () => Stream<List<int>>.value(payload),
          size: payload.length,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(controller.hasUploadingDrafts, isTrue);
        expectDecoupledDisabledSend();

        await tester.tap(sendFinder);
        await tester.pump();
        expect(env.client.stops, 0);

        // 2) Failed draftUpload (empty text): still keeps dual buttons with
        // dimmed send.
        pendingUpload.completeError(const ApiException('upload_failed'));
        expect(await uploadFuture, isFalse);
        await tester.pumpAndSettle();
        expect(controller.hasFailedDraftUploads, isTrue);
        expectDecoupledDisabledSend();

        // Removing the failed upload returns to single stop.
        controller.removeDraftUpload(controller.draftUploads.single.id);
        await tester.pumpAndSettle();
        expect(stopFinder, findsOneWidget);
        expect(sendFinder, findsNothing);

        // 3) Uploaded attachment with empty text when queue/steer unavailable:
        // still keeps dual buttons with dimmed send.
        env.client.onUpload = null;
        expect(
          await controller.startUpload(
            'report.txt',
            'text/plain',
            openStream: () => Stream<List<int>>.value(payload),
            size: payload.length,
          ),
          isTrue,
        );
        await tester.pumpAndSettle();
        expect(controller.attachments, hasLength(1));
        expectDecoupledDisabledSend();

        // Removing uploaded attachment returns to single stop.
        await controller.removeAttachment(controller.attachments.single);
        await tester.pumpAndSettle();
        expect(stopFinder, findsOneWidget);
        expect(sendFinder, findsNothing);

        // 4) Resource-only draft (empty text) when queue/steer unavailable:
        // still keeps dual buttons with dimmed send, and stop works directly.
        controller.toggleResource('res-1');
        await tester.pumpAndSettle();
        expect(controller.resourceIds, ['res-1']);
        expectDecoupledDisabledSend();

        await tester.tap(sendFinder);
        await tester.pumpAndSettle();
        expect(env.client.stops, 0);

        await tester.tap(stopFinder);
        await tester.pumpAndSettle();
        expect(env.client.stops, 1);
        expect(controller.resourceIds, ['res-1']);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('destructive confirmation alignment, undo, ID redaction, and 44pt hit target', () {
    testWidgets(
      'clearing diagnostics asks confirmation and offers lossless undo toast',
      (tester) async {
        final log = AppDiagnostics()
          ..recordLifecycle(DiagnosticLifecycleState.resumed)
          ..recordLifecycle(DiagnosticLifecycleState.paused);
        addTearDown(log.dispose);
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              diagnosticsProvider.overrideWith((_) => log),
              diagnosticPushStatusProvider.overrideWithValue((
                registered: false,
                startToken: false,
                liveActivities: false,
              )),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: const DiagnosticsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(log.length, 2);

        // First tap opens confirmation rather than clearing immediately.
        await tester.tap(find.byKey(const Key('diagnostics-clear')));
        await tester.pumpAndSettle();
        expect(
          find.text('Clear all recorded diagnostic events on this device?'),
          findsOneWidget,
        );
        expect(log.length, 2);

        // Cancel preserves events.
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(log.length, 2);

        // Confirm clears and shows Undo toast.
        await tester.tap(find.byKey(const Key('diagnostics-clear')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Clear events').last);
        await tester.pumpAndSettle();
        expect(log.length, 0);
        final undo = find.byKey(const ValueKey('app-toast-action'));
        expect(undo, findsOneWidget);

        // Tapping Undo restores the cleared events.
        await tester.tap(undo);
        await tester.pumpAndSettle();
        expect(log.length, 2);
      },
    );

    testWidgets(
      'clearing a Worker role asks confirmation and offers undo to restore the previous role',
      (tester) async {
        final mocks = _projectAgentMocks();
        final calls = <(String, WorkerRoleInput?, bool)>[];
        when(
          () => mocks.client.manageProjectAgent(
            'lead-s',
            'worker-role',
            worker: any(named: 'worker'),
            role: any(named: 'role'),
            clearRole: any(named: 'clearRole'),
          ),
        ).thenAnswer((invocation) async {
          final role = invocation.namedArguments[#role] as WorkerRoleInput?;
          final clearRole = invocation.namedArguments[#clearRole] as bool;
          calls.add(('worker-role', role, clearRole));
          return ProjectAgentStatus.fromJson({
            'capable': true,
            'lead': {
              ..._paLead,
              'workers': [
                {
                  'name': 'api',
                  'sessionId': 'codex-1',
                  'status': 'running',
                  'title': 'Fix login',
                  if (!clearRole && role != null)
                    'role': {
                      'label': role.label,
                      'description': role.description,
                      'updatedAt': '2026-12-01T00:05:00.000Z',
                      'updatedBy': 'user',
                    },
                },
              ],
            },
          });
        });
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: ProjectAgentScreen(controller: mocks.controller),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('worker-role-edit-codex-1')));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('worker-role-clear')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const ValueKey('worker-role-clear')));
        await tester.pumpAndSettle();

        // Confirmation dialog appears; nothing cleared yet.
        expect(find.text("Clear api's role?"), findsOneWidget);
        expect(calls, isEmpty);

        // Cancel leaves role untouched.
        await tester.tap(find.text('Cancel').last);
        await tester.pumpAndSettle();
        expect(calls, isEmpty);

        // Confirm clears role and surfaces Undo toast.
        await tester.tap(find.byKey(const ValueKey('worker-role-clear')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Clear role').last);
        await tester.pumpAndSettle();
        expect(calls, hasLength(1));
        expect(calls.single.$3, isTrue);

        final undo = find.byKey(const ValueKey('app-toast-action'));
        expect(undo, findsOneWidget);
        await tester.tap(undo);
        await tester.pumpAndSettle();
        expect(calls, hasLength(2));
        expect(calls.last.$3, isFalse);
        expect(calls.last.$2?.label, 'Backend Engineer');
        expect(calls.last.$2?.description, 'Own server protocols and tests.');
      },
    );

    testWidgets(
      'queue dock delete button has >=44pt touch target, confirms before deleting, and offers undo',
      (tester) async {
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

        late _QueueSafetyClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              client = _QueueSafetyClient(connection),
        );
        await host.connect(_address, name: _computerName);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [hostProvider.overrideWith((_) => host)],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: ConversationScreen(session: testSession()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        final deleteFinder = find.byKey(const ValueKey('queue-dock-delete-q1'));
        expect(deleteFinder, findsOneWidget);
        final deleteSize = tester.getSize(deleteFinder);
        expect(deleteSize.width, greaterThanOrEqualTo(44));
        expect(deleteSize.height, greaterThanOrEqualTo(44));

        // First tap asks confirmation; cancelling dispatches nothing.
        await tester.tap(deleteFinder);
        await tester.pumpAndSettle();
        expect(
          find.text('Remove this pending item from the queue?'),
          findsOneWidget,
        );
        expect(client.dispatched, isEmpty);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(client.dispatched, isEmpty);
        expect(find.text('Queued follow-up'), findsOneWidget);

        // Confirm deletes and shows Undo toast even after dock empties.
        await tester.tap(deleteFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove').last);
        await tester.pumpAndSettle();
        expect(client.dispatched.single.$1, 'queue-delete');
        expect(find.text('Queued follow-up'), findsNothing);

        final undo = find.byKey(const ValueKey('app-toast-action'));
        expect(undo, findsOneWidget);
        await tester.tap(undo);
        await tester.pumpAndSettle();
        expect(client.dispatched.last.$1, 'queue-add');
        expect(client.dispatched.last.$2['text'], 'Queued follow-up');
        expect(find.text('Queued follow-up'), findsOneWidget);
      },
    );

    testWidgets(
      'reversible archive action executes without confirmation modal and offers undo toast in both row menu and conversation menu',
      (tester) async {
        late _ArchiveTestClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              client = _ArchiveTestClient(connection),
        );
        await host.connect(_address, name: _computerName);
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

        final session = _session(id: 'session-arch', title: 'Reversible chat');
        await tester.pumpWidget(
          ProviderScope(
            overrides: [hostProvider.overrideWith((_) => host)],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: Scaffold(
                body: Center(
                  child: SessionRowMenu(session: session, host: host),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('session-menu:session-arch')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('session-menu-archive')));
        await tester.pumpAndSettle();

        // No confirmation modal; archived immediately with Undo toast.
        expect(find.text('Archive this conversation?'), findsNothing);
        expect(client.managedActions, ['archive']);
        final undo = find.byKey(const ValueKey('app-toast-action'));
        expect(undo, findsOneWidget);
        await tester.tap(undo);
        await tester.pumpAndSettle();
        expect(client.managedActions, ['archive', 'unarchive']);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // Conversation menu archive is neutral (non-destructive), executes
        // without a modal confirmation, and offers an Undo toast.
        late _NavTestClient convClient;
        final convHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              convClient = _NavTestClient(connection),
        );
        await convHost.connect(_address, name: _computerName);
        final router = await _mountApp(tester, convHost);
        unawaited(
          router.push<void>('/conversation/session-orig', extra: _session()),
        );
        await _pump(tester);
        convClient.readyFor('session-orig');
        await _pump(tester);

        await tester.tap(find.byKey(const ValueKey('conversation-controls')));
        await _pump(tester);
        final menuArchive = find.byKey(const ValueKey('menu-archive'));
        expect(menuArchive, findsOneWidget);
        final theme = Theme.of(tester.element(menuArchive));
        final archiveStyle = tester.widget<DefaultTextStyle>(
          find
              .descendant(
                of: menuArchive,
                matching: find.byType(DefaultTextStyle),
              )
              .first,
        );
        expect(archiveStyle.style.color, isNot(theme.colorScheme.error));

        await tester.tap(menuArchive);
        await _pump(tester);
        expect(find.text('Archive this conversation?'), findsNothing);
        expect(convClient.archiveActions, ['archive']);
        final convUndo = find.byKey(const ValueKey('app-toast-action'));
        expect(convUndo, findsOneWidget);
        await tester.tap(convUndo);
        await _pump(tester);
        expect(convClient.archiveActions, ['archive', 'unarchive']);
      },
    );

    testWidgets(
      'revoke computer dialog shows readable computer name instead of raw device.id and end-access row omits trailing chevron',
      (tester) async {
        const rawDeviceId = 'dev-internal-uuid-9f8e7d6c-5b4a';
        final device = AccountDevice(
          id: rawDeviceId,
          controlHost: 'studio.remote.agentkib.com',
          online: true,
          revoked: false,
          lastSeenAt: '2026-12-15T10:00:00Z',
          name: 'Studio Mac',
          renamable: true,
        );
        final secrets = MemorySecrets();
        final account = _FixedDevicesAccount(secrets, [device]);
        final host = HostRepository(
          secrets,
          clientFactory: (connection, _, _) => _NavTestClient(connection),
        );
        await host.connect(_address, name: _computerName);
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

        for (final useComputersScreen in [false, true]) {
          final iterSecrets = MemorySecrets();
          final iterAccount = _FixedDevicesAccount(iterSecrets, [device]);
          final iterHost = HostRepository(
            iterSecrets,
            clientFactory: (connection, _, _) => _NavTestClient(connection),
          );
          await iterHost.connect(_address, name: _computerName);
          final router = GoRouter(
            initialLocation: useComputersScreen
                ? ComputersScreen.path
                : AccountScreen.path,
            routes: [
              GoRoute(
                path: AccountScreen.path,
                builder: (_, _) => const AccountScreen(),
              ),
              GoRoute(
                path: ComputersScreen.path,
                builder: (_, _) => const ComputersScreen(),
              ),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                hostProvider.overrideWith((_) => iterHost),
                accountProvider.overrideWith((_) => iterAccount),
                preferencesProvider.overrideWith(
                  (_) => Preferences()
                    ..locale = const Locale('en')
                    ..reduceMotion = true
                    ..reduceTransparency = true,
                ),
                secretStoreProvider.overrideWithValue(iterSecrets),
              ],
              child: MaterialApp.router(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                routerConfig: router,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(disableAnimations: true),
                  child: child!,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final target = find.text('Studio Mac');
          await tester.scrollUntilVisible(
            target,
            180,
            scrollable: find.byType(Scrollable).first,
          );
          final row = find.ancestor(
            of: target,
            matching: find.byType(ComputerRow),
          );
          await tester.tap(
            find.descendant(of: row, matching: find.byTooltip('More options')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Revoke').last);
          await tester.pumpAndSettle();

          expect(
            find.textContaining('Studio Mac'),
            findsWidgets,
          );
          expect(
            find.text('Revoke access for Studio Mac? Pair it again to reconnect'),
            findsOneWidget,
          );
          expect(find.textContaining(rawDeviceId), findsNothing);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }

        // ComputerDetailsScreen end-access row must not show a misleading chevron.
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              hostProvider.overrideWith((_) => host),
              accountProvider.overrideWith((_) => account),
              preferencesProvider.overrideWith(
                (_) => Preferences()
                  ..locale = const Locale('en')
                  ..reduceMotion = true
                  ..reduceTransparency = true,
              ),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: ComputerDetailsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final endAccess = find.byKey(const ValueKey('computer-end-access'));
        await tester.scrollUntilVisible(
          endAccess,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(tester.widget<SettingsRow>(endAccess).chevron, isFalse);
      },
    );
  });
}

class _QueueSafetyClient extends FakeHostClient {
  _QueueSafetyClient(super.connection) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'experimentalEnabled': true,
      'device': {
        ...approvedAccess().device!.json,
        'send': true,
        'approve': true,
        'manage': true,
        'advancedControl': true,
      },
    });
    state = LiveState.fromJson({
      ...idleLive(5).json,
      'status': 'running',
      'turnId': 'turn-q',
    });
  }

  final items = <Map<String, Object?>>[
    {'id': 'q1', 'text': 'Queued follow-up', 'status': 'pending'},
  ];
  final dispatched = <(String, Map<String, Object?>)>[];

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'queueActions': ['list', 'add', 'update', 'delete', 'pause', 'resume'],
    'features': {
      'queue-list': {'available': true},
      'queue-add': {'available': true},
      'queue-update': {'available': true},
      'queue-delete': {'available': true},
      'queue-pause': {'available': true},
      'queue-resume': {'available': true},
    },
  });

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({
    'sessionId': sessionId,
    'paused': false,
    'data': items,
  });

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    dispatched.add((action, Map<String, Object?>.of(parameters)));
    if (action == 'queue-delete') {
      items.removeWhere((e) => e['id'] == parameters['queuedSubmissionId']);
    } else if (action == 'queue-add') {
      items.add({
        'id': 'q-restored-${dispatched.length}',
        'text': parameters['text'],
        'status': 'pending',
      });
    }
    return ControlResult.fromJson({
      'accepted': true,
      'requestId': 'req-${dispatched.length}',
    });
  }
}

class _ArchiveTestClient extends FakeHostClient {
  _ArchiveTestClient(super.connection) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'experimentalEnabled': true,
      'device': {
        ...approvedAccess().device!.json,
        'send': true,
        'approve': true,
        'manage': true,
        'organize': true,
        'advancedControl': true,
      },
    });
  }

  final managedActions = <String>[];

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      'archive': {'available': true},
      'unarchive': {'available': true},
      'rename': {'available': true},
    },
  });

  @override
  Future<ControlResult> runSessionManagement(
    String sessionId, {
    required String agent,
    required String action,
    String? name,
  }) async {
    managedActions.add(action);
    return ControlResult.fromJson({
      'accepted': true,
      'requestId': 'mgmt-${managedActions.length}',
    });
  }
}

class _FixedDevicesAccount extends AccountRepository {
  _FixedDevicesAccount(MemorySecrets store, this._list)
    : super(
        config: AppConfig(
          apiOrigin: Uri.https('api.example.test'),
          accountOrigin: Uri.https('account.example.test'),
          clientId: 'agentkib-remote-ios',
        ),
        store: store,
        client: MockClient((_) async => throw StateError('Unexpected HTTP')),
      );

  final List<AccountDevice> _list;

  @override
  AccountProfile? get profile => const AccountProfile(
    id: 'acc-1',
    username: 'alex',
    deviceCount: 1,
    deviceLimit: 5,
    totpEnabled: false,
  );

  @override
  bool get hasDeviceDirectory => true;

  @override
  List<AccountDevice> get cachedDevices => _list;

  @override
  Future<List<AccountDevice>> devices() async => _list;
}

class _RunningComposerClient extends FakeHostClient {
  _RunningComposerClient(super.connection, {required this.allowQueue}) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'experimentalEnabled': true,
      'device': {
        ...approvedAccess().device!.json,
        'send': true,
        'approve': true,
        'manage': true,
        'advancedControl': true,
        'settings': true,
      },
    });
    state = LiveState.fromJson({
      ...idleLive(3).json,
      'status': 'running',
      'turnId': 'turn-live',
      'sendEnabled': false,
      'stopEnabled': true,
    });
  }

  final bool allowQueue;
  int stops = 0;
  Future<UploadedAttachment> Function(
    String name,
    String mime,
    CancellationToken? cancellation,
    void Function(int sent, int total)? onProgress,
  )?
  onUpload;

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      'settings': {'available': true},
      'attachments': {
        'available': true,
        'allowsImageAttachment': true,
        'allowsFileAttachment': true,
      },
      'resources': {'available': true},
      'queue-add': {'available': allowQueue},
      'steer': {'available': allowQueue},
    },
  });

  @override
  Future<UploadedAttachment> uploadAttachment(
    String sessionId, {
    required String name,
    required String mime,
    List<int>? bytes,
    Stream<List<int>>? stream,
    int? length,
    CancellationToken? cancellation,
    void Function(int sent, int total)? onProgress,
  }) async {
    if (stream != null) await stream.drain<void>();
    if (onUpload != null) {
      return onUpload!(name, mime, cancellation, onProgress);
    }
    return UploadedAttachment.fromJson({
      'id': 'att-$name',
      'name': name,
      'mime': mime,
      'size': length ?? bytes?.length ?? 0,
      'version': '1',
    });
  }

  @override
  Future<void> deleteAttachment(
    String sessionId,
    String attachmentId, {
    required String version,
  }) async {}

  @override
  Future<ControlResult> stop(ControlContext context) async {
    stops++;
    return ControlResult.fromJson({'accepted': true, 'requestId': 'stop-$stops'});
  }
}
