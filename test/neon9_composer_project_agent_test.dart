import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/advanced_screen.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_controls.dart';
import 'package:agentkib_remote/conversations/conversation_menu.dart';
import 'package:agentkib_remote/conversations/policy_labels.dart';
import 'package:agentkib_remote/conversations/project_agent_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/group.dart';
import 'package:agentkib_remote/ui/settings_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'support/fakes.dart';

class _MockHost extends Mock implements HostRepository {}

class _MockClient extends Mock implements AgentKibClient {}

class _MockController extends Mock implements ConversationController {}

class _CodexSettingsClient extends FakeHostClient {
  _CodexSettingsClient(super.connection);

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'executionMode': 'codex-managed',
    'features': {
      'settings': {'available': true},
      'settings-state': {'available': true},
    },
  });

  @override
  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionSettings.fromJson({
    'sessionId': sessionId,
    'revision': 1,
    'available': true,
    'current': {
      'modelId': 'gpt-5.4',
      'effort': 'high',
      'policyId': 'workspace-write-on-request',
      'mode': 'default',
      'serviceTierId': 'priority',
    },
    'selected': {'serviceTierId': 'priority'},
    'options': {
      'models': [
        {
          'id': 'gpt-5.4',
          'name': 'GPT-5.4',
          'efforts': ['low', 'medium', 'high'],
          'serviceTierIds': ['default', 'priority', 'ultrafast'],
        },
      ],
      'policies': [
        {'id': 'workspace-write-on-request', 'name': 'Ask for approval'},
      ],
      'collaborationModes': [
        {'id': 'default', 'name': 'Default'},
      ],
      'serviceTiers': [
        {'id': 'default', 'name': 'Default'},
        {'id': 'priority', 'name': 'Priority'},
        {'id': 'ultrafast', 'name': 'Ultrafast'},
      ],
    },
    'writable': {
      'model': {'available': true},
      'effort': {'available': true},
      'policy': {'available': true},
      'mode': {'available': true},
      'serviceTier': {'available': true},
    },
  });
}

void main() {
  test('P1-1 compact composer permission short labels cover 4 locales', () {
    expect(composerPermissionShortLabel('acceptEdits', const Locale('zh')), '自动编辑');
    expect(composerPermissionShortLabel('default', const Locale('zh')), '默认');
    expect(composerPermissionShortLabel('plan', const Locale('zh')), '计划');
    expect(
      composerPermissionShortLabel(
        'acceptEdits',
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      ),
      '自動編輯',
    );
    expect(composerPermissionShortLabel('acceptEdits', const Locale('ja')), '自動編集');
    expect(composerPermissionShortLabel('acceptEdits', const Locale('en')), 'Auto edit');
  });

  testWidgets('P1-1 expanded 390pt composer shows permission and model in horizontal strip without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final text = TextEditingController(text: '继续检查');
    addTearDown(text.dispose);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: ChatComposer(
                text: text,
                hint: '输入消息',
                enabled: true,
                attachments: const [],
                onChanged: (_) {},
                onAdd: (_) {},
                permission: '自动编辑',
                onPermission: () {},
                model: 'Opus 4.6 · 高',
                onModel: () {},
                onSend: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('composer-capsules')), findsOneWidget);
    expect(find.text('自动编辑'), findsOneWidget);
    expect(find.text('Opus 4.6 · 高'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P1-6 Codex session settings localizes service tiers to Standard/Fast/Ultrafast', (
    tester,
  ) async {
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (conn, _, _) => _CodexSettingsClient(conn)
        ..identity = Access.fromJson({
          'status': 'approved',
          'bootId': 'boot-p16',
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
        }),
    );
    addTearDown(host.dispose);
    await host.connect('https://p16.example.test', name: 'Studio');
    final controller = ConversationController(
      host,
      testSession(agent: 'codex'),
      loadHistory: false,
      watch: false,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.refreshCapabilities();

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showSessionSettings(context, controller),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('快速'), findsOneWidget);
    expect(find.text('Priority'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('P0-4 & P1-2 ProjectAgentScreen shows usage-limit pause, stallMinutes stepper, grouped summary, and destructive release row', (
    tester,
  ) async {
    final host = _MockHost();
    final client = _MockClient();
    final controller = _MockController();
    final device = {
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
    when(() => controller.host).thenReturn(host);
    when(() => controller.client).thenReturn(client);
    when(() => controller.session).thenReturn(testSession(agent: 'claude-code'));

    final status = ProjectAgentStatus.fromJson({
      'capable': true,
      'lead': {
        'sessionId': 'session-test',
        'paused': true,
        'reason': 'usage-limit',
        'pendingReports': 0,
        'scope': {
          'maxAutoTurns': 20,
          'stallMinutes': 15,
          'approvals': ['file-change'],
          'answers': true,
        },
        'workers': <Object?>[],
      },
    });
    when(() => client.projectAgent('session-test')).thenAnswer((_) async => status);
    when(
      () => client.manageProjectAgent(
        'session-test',
        any(),
        scope: any(named: 'scope'),
        worker: any(named: 'worker'),
      ),
    ).thenAnswer((_) async => status);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildAppTheme(Brightness.light),
        home: ProjectAgentScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    // P0-4 usage-limit pause copy and U68 empty-state cleanup
    expect(find.byKey(const ValueKey('project-agent-summary')), findsOneWidget);
    expect(find.textContaining('已达使用上限'), findsOneWidget);
    expect(find.text('在桌面会话目录中指派 Worker。'), findsNothing);

    // P1-2 destructive release row in its own AppGroup, and vertical gap between buttons
    final releaseRow = tester.widget<SettingsRow>(
      find.byKey(const ValueKey('project-agent-release')),
    );
    expect(releaseRow.destructive, isTrue);
    final resumeRect = tester.getRect(
      find.byKey(const ValueKey('project-agent-pause-toggle')),
    );
    final editRect = tester.getRect(
      find.byKey(const ValueKey('project-agent-edit')),
    );
    expect(editRect.top, greaterThanOrEqualTo(resumeRect.bottom));

    // P0-4 edit form has stallMinutes stepper and omits deprecated fields
    await tester.tap(find.byKey(const ValueKey('project-agent-edit')));
    await tester.pumpAndSettle();
    expect(find.text('无响应时长（分钟）'), findsOneWidget);
    expect(find.text('15'), findsOneWidget);
    expect(find.text('Worker 数量上限'), findsNothing);
    expect(find.text('Worker 可以使用的工作区'), findsNothing);
    expect(find.text('允许 Worker 使用 Codex 自动审核'), findsNothing);
    expect(find.byType(AppGroup), findsNWidgets(2));
  });

  testWidgets('a Project Agent this phone cannot edit shows its inactivity limit as a plain value', (
    tester,
  ) async {
    final host = _MockHost();
    final client = _MockClient();
    final controller = _MockController();
    when(() => host.access).thenAnswer(
      (_) => Access.fromJson({
        'status': 'approved',
        'device': {
          'id': 'phone',
          'name': 'Phone',
          'accessMode': 'full',
          'send': true,
          'approve': false,
          'manage': true,
          'advancedControl': true,
        },
      }),
    );
    when(() => host.catalog).thenReturn(
      ConversationCatalog.fromJson({'sessions': <Object?>[], 'workspaces': <Object?>[]}),
    );
    when(() => client.connection).thenReturn(
      HostConnection.https(Uri.parse('https://synthetic.example.test')),
    );
    when(() => controller.host).thenReturn(host);
    when(() => controller.client).thenReturn(client);
    when(() => controller.session).thenReturn(testSession(agent: 'claude-code'));
    when(() => client.projectAgent('session-test')).thenAnswer(
      (_) async => ProjectAgentStatus.fromJson({
        'capable': true,
        'lead': {
          'sessionId': 'session-test',
          'paused': true,
          'reason': 'usage-limit',
          'pendingReports': 0,
          'scope': {
            'maxAutoTurns': 20,
            'stallMinutes': 15,
            'approvals': ['file-change'],
            'answers': true,
          },
          'workers': <Object?>[],
        },
      }),
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildAppTheme(Brightness.light),
        home: ProjectAgentScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    final row = tester.widget<SettingsRow>(
      find.ancestor(
        of: find.text('无响应时长'),
        matching: find.byType(SettingsRow),
      ),
    );
    expect(row.value, '15 分钟');
    expect(row.onTap, isNull);
    expect(row.chevron, isFalse);
    expect(find.textContaining('模型静默'), findsNothing);
  });

  testWidgets('P1-9 conversation menu checks projectAgent.lead capability independently from orchestration.role', (
    tester,
  ) async {
    Future<bool> hasProjectAgentMenu(
      WidgetTester tester,
      SessionSummary session,
    ) async {
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (conn, _, _) => FakeHostClient(conn),
      );
      addTearDown(host.dispose);
      await host.connect('https://p19.example.test', name: 'Mac');
      host.catalog = ConversationCatalog.fromJson({
        'workspaces': [
          {'id': 'workspace-test', 'name': 'App'},
        ],
        'sessions': [session.json],
      });
      final controller = ConversationController(
        host,
        session,
        loadHistory: false,
        watch: false,
      );
      addTearDown(controller.dispose);
      final controls = ConversationControls(controller);
      addTearDown(controls.dispose);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showConversationMenu(
                    context,
                    anchorContext: context,
                    controls: controls,
                  ),
                  child: const Text('Menu'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Menu'));
      await tester.pumpAndSettle();
      final found = find.text('项目 Agent…').evaluate().isNotEmpty;
      Navigator.of(tester.element(find.byType(Scaffold))).maybePop();
      await tester.pumpAndSettle();
      return found;
    }

    // Ordinary session (no orchestration role yet) whose provider declares lead capability
    final eligibleNonLead = SessionSummary.fromJson({
      ...testSession(agent: 'claude-code').json,
      'projectAgent': {'lead': true, 'worker': true},
    });
    expect(eligibleNonLead.orchestration, isNull);
    expect(eligibleNonLead.projectAgent?.lead, isTrue);
    expect(await hasProjectAgentMenu(tester, eligibleNonLead), isTrue);

    // Session whose provider does NOT declare lead capability
    final nonEligible = SessionSummary.fromJson({
      ...testSession(agent: 'codex').json,
      'projectAgent': {'lead': false, 'worker': true},
    });
    expect(nonEligible.projectAgent?.lead, isFalse);
    expect(await hasProjectAgentMenu(tester, nonEligible), isFalse);
  });
}
