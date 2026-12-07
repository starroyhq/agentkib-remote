import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/photo_picking.dart' show photoPickLimit;
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/new_conversation_screen.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/menu_icons.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';
import 'support/images.dart';
import 'support/primary_navigation.dart';
import 'support/real_io.dart';

class _CreateClient extends FakeHostClient {
  _CreateClient(super.connection, {bool fullAccess = true}) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'device': {
        ...approvedAccess().device!.json,
        'manage': true,
        'accessMode': fullAccess ? 'full' : 'standard',
      },
    });
  }

  final creates = <Map<String, Object?>>[];
  bool created = false;
  String createdAgent = 'codex';
  List<Map<String, Object?>> workspaces = [
    {'id': 'workspace-test', 'name': 'Synthetic'},
  ];

  Map<String, Object?> dshOptions = {'available': true};
  Map<String, Object?> scopedDshOptions = {};
  Map<String, Object?> codexOptions = {};
  Map<String, Object?> claudeOptions = {};
  Map<String, Object?> devinOptions = {};
  Map<String, Object?> antigravityOptions = {};
  final optionReads = <(String, String?)>[];
  bool confirmPolicy = true;
  Object? createFailure;
  bool returnUnconfirmedPolicy = false;

  LiveState _live(String id) =>
      LiveState.fromJson({...idleLive().json, 'sessionId': id});

  @override
  Future<LiveState> live(String sessionId) async => _live(sessionId);

  void readyFor(String id) => updates.add(
    ConversationUpdate(
      state: ConversationState(sessionId: id, live: _live(id), ready: true),
      event: const HostEvent(type: 'session-ready'),
    ),
  );

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': [
      testSession().json,
      if (created)
        {
          'id': 'new-session',
          'workspace_id': workspaces.first['id'],
          'agent': createdAgent,
          'title': 'New conversation',
          'availability': 'readable',
        },
    ],
    'workspaces': workspaces,
  });

  @override
  Future<ManagedOptions> managedOptions({
    String agent = 'codex',
    String? workspaceId,
  }) async {
    optionReads.add((agent, workspaceId));
    return ManagedOptions.fromJson({
      'available': true,
      'workspaces': workspaces,
      if (agent == 'deepseek-harness') ...dshOptions,
      if (agent == 'deepseek-harness' && workspaceId != null)
        ...scopedDshOptions,
      if (agent == 'codex') ...codexOptions,
      if (agent == 'claude-code') ...claudeOptions,
      if (agent == 'devin') ...devinOptions,
      if (agent == 'antigravity') ...antigravityOptions,
      if (agent != 'deepseek-harness')
        'models': [
          {
            'id': 'model-a',
            'name': 'Model A',
            'efforts': ['low', 'high'],
          },
          {
            'id': 'model-b',
            'name': 'Model B',
            'efforts': ['medium'],
          },
        ],
    });
  }

  @override
  Future<ControlResult> managedAction(
    String operation, {
    String agent = 'codex',
    String? sessionId,
    String? workspaceId,
    String? name,
    String? model,
    String? effort,
    String? permissionMode,
    String? policyId,
    String? agentPreset,
    String? prompt,
    int? expectedRevision,
    bool endOwnedProcess = false,
  }) async {
    creates.add({
      'operation': operation,
      'agent': agent,
      'workspaceId': workspaceId,
      'model': model,
      'effort': ?effort,
      'agentPreset': agentPreset,
      'policyId': ?policyId,
      'permissionMode': ?permissionMode,
      'prompt': ?prompt,
    });
    if (createFailure case final failure?) {
      throw failure;
    }
    if (agent == 'deepseek-harness' && policyId != null && !confirmPolicy) {
      scopedDshOptions = {
        ...scopedDshOptions,
        'policies': [
          {'id': 'workspace-write', 'name': 'Workspace Write'},
        ],
      };
      throw const ApiException('dsh-create-permission-not-applied');
    }
    created = true;
    createdAgent = agent;
    return ControlResult.fromJson({
      'accepted': true,
      'sessionId': 'new-session',
      if (!returnUnconfirmedPolicy && policyId != null) 'policyId': policyId,
    });
  }
}

bool _sendEnabled(WidgetTester tester) =>
    tester
        .widget<ComposerCircleButton>(
          find.byKey(const ValueKey('composer-send')),
        )
        .onPressed !=
    null;

Future<void> _tapSend(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('composer-send')));
  await tester.pumpAndSettle();
}

Future<void> _pickAgent(
  WidgetTester tester,
  String label, {
  String? presetLabel,
}) async {
  await tester.tap(find.byKey(const ValueKey('create-agent')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
  if (presetLabel != null) {
    await tester.tap(find.text(presetLabel).last);
    await tester.pumpAndSettle();
  }
}

Future<({
  _CreateClient client,
  HostRepository host,
  Preferences preferences,
  Map<String, _CreateClient> clientsByOrigin,
})>
_openNewSession(
  WidgetTester tester, {
  void Function(_CreateClient client, String origin)? setup,
  bool fullAccess = true,
  List<(String address, String name)> extraComputers = const [],
  Preferences? preferences,
  String? initialAgent,
  String? initialWorkspace,
}) async {
  SharedPreferences.setMockInitialValues({});
  final secrets = MemorySecrets();
  final clients = <String, _CreateClient>{};
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) {
      final origin = connection.origin.origin;
      final client = _CreateClient(connection, fullAccess: fullAccess);
      setup?.call(client, origin);
      clients[origin] = client;
      return client;
    },
  );
  for (final (address, name) in extraComputers) {
    await host.connect(address, name: name);
  }
  await host.connect('https://studio.example.test', name: 'Studio');
  final prefs =
      preferences ??
      (Preferences()
        ..locale = const Locale('en')
        ..reduceTransparency = true
        ..reduceMotion = true);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        preferencesProvider.overrideWith((_) => prefs),
        hostProvider.overrideWith((_) => host),
      ],
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(primaryNavigationIcon(Icons.chat_bubble_outline));
  await tester.pumpAndSettle();
  if (initialAgent != null || initialWorkspace != null) {
    final catalogCtx = tester.element(find.byType(CatalogScreen));
    createConversation(
      catalogCtx,
      host,
      agent: initialAgent,
      workspaceId: initialWorkspace,
    );
    await tester.pumpAndSettle();
  } else {
    await tester.tap(find.byKey(const ValueKey('catalog-create')));
    await tester.pumpAndSettle();
  }
  return (
    client: clients['https://studio.example.test']!,
    host: host,
    preferences: prefs,
    clientsByOrigin: clients,
  );
}

void main() {
  testWidgets('skips a stopped new-session Agent while keeping a live draft', (
    tester,
  ) async {
    final fixture = await _openNewSession(
      tester,
      initialAgent: 'devin',
      setup: (client, _) {
        client.identity = Access.fromJson({
          ...client.identity!.json,
          'disabledSessionProviders': {'devin': 'session-unavailable'},
        });
      },
    );
    final client = fixture.client;
    expect(client.optionReads, [('codex', null)]);
    await tester.tap(find.byKey(const ValueKey('create-agent')));
    await tester.pumpAndSettle();
    expect(find.text('Devin'), findsNothing);
    await tester.tap(find.text('Claude Code').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Synthetic draft');
    await tester.pump();

    client.identity = Access.fromJson({
      ...client.identity!.json,
      'disabledSessionProviders': {
        'claude-code': 'session-unavailable',
        'devin': 'session-unavailable',
      },
    });
    fixture.host.synchronizeAccess();
    await tester.pumpAndSettle();
    expect(find.text('Synthetic draft'), findsOneWidget);
    expect(find.text('Codex'), findsOneWidget);
    expect(client.optionReads.map((entry) => entry.$1), [
      'codex',
      'claude-code',
    ]);
  });

  testWidgets('disabled default skips enabled Agents that cannot create', (
    tester,
  ) async {
    final fixture = await _openNewSession(
      tester,
      initialAgent: 'devin',
      setup: (client, _) {
        client.identity = Access.fromJson({
          ...client.identity!.json,
          'disabledSessionProviders': {'devin': 'session-unavailable'},
        });
        client.codexOptions = {'available': false};
      },
    );
    expect(fixture.client.optionReads, [
      ('codex', null),
      ('claude-code', null),
    ]);
    expect(find.text('Claude Code'), findsOneWidget);
    expect(fixture.client.creates, isEmpty);
  });

  test('3-tier default priority resolves context -> remembered -> first', () {
    final workspaces = [
      WorkspaceSummary.fromJson({'id': 'ws-a', 'name': 'Alpha'}),
      WorkspaceSummary.fromJson({'id': 'ws-b', 'name': 'Beta'}),
      WorkspaceSummary.fromJson({'id': 'ws-c', 'name': 'Gamma'}),
    ];
    expect(
      resolveNewSessionAgent(
        contextAgent: 'claude-code',
        rememberedAgent: 'devin',
      ),
      'claude-code',
    );
    expect(
      resolveNewSessionAgent(contextAgent: null, rememberedAgent: 'devin'),
      'devin',
    );
    expect(resolveNewSessionAgent(), 'codex');

    expect(
      resolveNewSessionWorkspace(
        workspaces,
        contextWorkspace: 'ws-c',
        rememberedWorkspace: 'ws-b',
      ),
      'ws-c',
    );
    expect(
      resolveNewSessionWorkspace(
        workspaces,
        contextWorkspace: 'missing',
        rememberedWorkspace: 'ws-b',
      ),
      'ws-b',
    );
    expect(
      resolveNewSessionWorkspace(
        workspaces,
        contextWorkspace: 'missing',
        rememberedWorkspace: 'also-missing',
      ),
      'ws-a',
    );
    expect(
      resolveNewSessionWorkspace(
        workspaces,
        explicitWorkspace: 'ws-b',
        contextWorkspace: 'ws-c',
        rememberedWorkspace: 'ws-a',
      ),
      'ws-b',
    );
  });

  test('per-computer remembered selections persist independently', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final prefs = Preferences(loadStore: () async => store);
    await prefs.initialize();
    await prefs.rememberNewSession(
      address: 'https://studio.example.test/path',
      agent: 'claude-code',
      workspaceId: 'ws-studio',
      permission: 'acceptEdits',
      model: 'claude-sonnet',
      effort: 'high',
    );
    await prefs.rememberNewSession(
      address: 'https://mini.example.test',
      agent: 'deepseek-harness',
      workspaceId: 'ws-mini',
      permission: 'workspace-write',
      preset: 'ptc',
    );

    final reloaded = Preferences(loadStore: () async => store);
    await reloaded.initialize();
    final studio = reloaded.newSessionDefaultsFor('https://studio.example.test');
    final mini = reloaded.newSessionDefaultsFor('https://mini.example.test');
    expect(studio?.agent, 'claude-code');
    expect(studio?.workspaceId, 'ws-studio');
    expect(studio?.forAgent('claude-code')?.permission, 'acceptEdits');
    expect(studio?.forAgent('claude-code')?.model, 'claude-sonnet');
    expect(studio?.forAgent('claude-code')?.effort, 'high');
    expect(mini?.agent, 'deepseek-harness');
    expect(mini?.workspaceId, 'ws-mini');
    expect(mini?.forAgent('deepseek-harness')?.preset, 'ptc');
    expect(mini?.forAgent('deepseek-harness')?.permission, 'workspace-write');
  });

  testWidgets(
    'tapping + opens full-screen empty new-session page; send creates and opens conversation',
    (tester) async {
      final env = await _openNewSession(tester);
      // Full screen, not a sheet; no Start button; no Advanced settings;
      // single computer hides the computer capsule.
      expect(find.byType(NewConversationScreen), findsOneWidget);
      expect(find.byType(AppSheetPage), findsNothing);
      expect(find.text('Start'), findsNothing);
      expect(find.text('Advanced settings'), findsNothing);
      expect(find.byKey(const ValueKey('create-computer')), findsNothing);
      expect(find.byKey(const ValueKey('create-workspace')), findsOneWidget);
      expect(find.byKey(const ValueKey('create-agent')), findsOneWidget);
      expect(find.text('Synthetic'), findsWidgets);
      expect(_sendEnabled(tester), isFalse);

      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Add the widget tests',
      );
      await tester.pumpAndSettle();
      expect(_sendEnabled(tester), isTrue);
      await _tapSend(tester);

      expect(env.client.creates, [
        {
          'operation': 'create',
          'agent': 'codex',
          'workspaceId': 'workspace-test',
          'model': null,
          'agentPreset': null,
        },
      ]);
      final screen = tester.widget<ConversationScreen>(
        find.byType(ConversationScreen),
      );
      expect(screen.session.id, 'new-session');
      expect(screen.firstMessage, 'Add the widget tests');
      expect(env.client.sends, 0);
      env.client.readyFor('new-session');
      await tester.pumpAndSettle();
      expect(env.client.sends, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    '3-tier defaults apply in UI and remember last selection per computer',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final prefs = Preferences(loadStore: () async => store)
        ..locale = const Locale('en')
        ..reduceTransparency = true
        ..reduceMotion = true;
      await prefs.initialize();
      await prefs.rememberNewSession(
        address: 'https://studio.example.test',
        agent: 'claude-code',
        workspaceId: 'ws-2',
        permission: 'acceptEdits',
        model: 'model-a',
        effort: 'high',
      );
      final env = await _openNewSession(
        tester,
        preferences: prefs,
        setup: (client, _) {
          client.workspaces = [
            {'id': 'ws-1', 'name': 'First WS'},
            {'id': 'ws-2', 'name': 'Remembered WS'},
            {'id': 'ws-3', 'name': 'Context WS'},
          ];
          client.claudeOptions = {
            'permissionModes': [
              {'id': 'default', 'name': 'Manual'},
              {'id': 'acceptEdits', 'name': 'Accept edits'},
            ],
          };
        },
      );
      // Tier 2 (remembered) restored when no explicit context was supplied.
      expect(find.text('Remembered WS'), findsOneWidget);
      expect(find.text('Claude Code'), findsOneWidget);
      expect(find.text('Model A · High'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Run remembered settings',
      );
      await tester.pumpAndSettle();
      await _tapSend(tester);
      expect(env.client.creates.single, {
        'operation': 'create',
        'agent': 'claude-code',
        'workspaceId': 'ws-2',
        'model': 'model-a',
        'effort': 'high',
        'agentPreset': null,
        'permissionMode': 'acceptEdits',
      });
      await tester.pumpWidget(const SizedBox.shrink());

      // Tier 1 (context) overrides Tier 2 (remembered).
      final prefs2 = Preferences(loadStore: () async => store)
        ..locale = const Locale('en')
        ..reduceTransparency = true
        ..reduceMotion = true;
      await prefs2.initialize();
      final env2 = await _openNewSession(
        tester,
        preferences: prefs2,
        initialAgent: 'codex',
        initialWorkspace: 'ws-3',
        setup: (client, _) {
          client.workspaces = [
            {'id': 'ws-1', 'name': 'First WS'},
            {'id': 'ws-2', 'name': 'Remembered WS'},
            {'id': 'ws-3', 'name': 'Context WS'},
          ];
        },
      );
      expect(find.text('Context WS'), findsOneWidget);
      expect(find.text('Codex'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Use context',
      );
      await tester.pumpAndSettle();
      await _tapSend(tester);
      expect(env2.client.creates.single['agent'], 'codex');
      expect(env2.client.creates.single['workspaceId'], 'ws-3');
      expect(
        prefs2.newSessionDefaultsFor('https://studio.example.test')?.agent,
        'codex',
      );
      expect(
        prefs2
            .newSessionDefaultsFor('https://studio.example.test')
            ?.workspaceId,
        'ws-3',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'multiple computers show computer capsule first and switching preserves draft',
    (tester) async {
      final env = await _openNewSession(
        tester,
        extraComputers: [('https://mini.example.test', 'Mac Mini')],
        setup: (client, origin) {
          client.workspaces = origin.contains('mini')
              ? [
                  {'id': 'ws-mini', 'name': 'Mini Repo'},
                ]
              : [
                  {'id': 'ws-studio', 'name': 'Studio Repo'},
                ];
        },
      );
      final computerCapsule = find.byKey(const ValueKey('create-computer'));
      final workspaceCapsule = find.byKey(const ValueKey('create-workspace'));
      expect(computerCapsule, findsOneWidget);
      expect(
        tester.getTopLeft(computerCapsule).dx,
        lessThan(tester.getTopLeft(workspaceCapsule).dx),
      );
      expect(find.text('Studio Repo'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Keep draft across computer switch',
      );
      await tester.pumpAndSettle();

      await tester.tap(computerCapsule);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mac Mini').last);
      await tester.pumpAndSettle();

      expect(find.text('Mini Repo'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('create-message')))
            .controller!
            .text,
        'Keep draft across computer switch',
      );
      await _tapSend(tester);
      expect(env.clientsByOrigin['https://mini.example.test']!.creates, [
        {
          'operation': 'create',
          'agent': 'codex',
          'workspaceId': 'ws-mini',
          'model': null,
          'agentPreset': null,
        },
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'toolbar permission & model/effort pickers work and dim full-access-only options (U16)',
    (tester) async {
      final env = await _openNewSession(
        tester,
        fullAccess: false,
        setup: (client, _) {
          client.codexOptions = {
            'provider': {
              'create': {
                'mode': 'empty',
                'catalogScope': 'host',
                'permissionPicker': true,
                'modelPicker': true,
              },
            },
            'policies': [
              {'id': 'workspace-write-on-request', 'name': 'Ask'},
              {'id': 'workspace-write-auto-review', 'name': 'Review'},
              {'id': 'full-access-on-request', 'name': 'Full access'},
            ],
          };
        },
      );
      // Open toolbar permission picker: full-access options appear dimmed & disabled.
      await tester.tap(find.byKey(const ValueKey('composer-permission')));
      await tester.pumpAndSettle();
      final autoReviewItem = find.byKey(
        const ValueKey('create-permission:workspace-write-auto-review'),
      );
      expect(autoReviewItem, findsOneWidget);
      expect(
        tester
            .widget<InkWell>(
              find.descendant(
                of: autoReviewItem,
                matching: find.byType(InkWell),
              ),
            )
            .onTap,
        isNull,
      );
      final disabledRiskyItem = find.byKey(
        const ValueKey('create-permission:full-access-on-request'),
      );
      expect(disabledRiskyItem, findsOneWidget);
      expect(
        tester
            .widget<InkWell>(
              find.descendant(
                of: disabledRiskyItem,
                matching: find.byType(InkWell),
              ),
            )
            .onTap,
        isNull,
      );
      expect(
        find.descendant(of: disabledRiskyItem, matching: find.byType(Image)),
        findsNothing,
      );
      final askItem = find.byKey(
        const ValueKey('create-permission:workspace-write-on-request'),
      );
      expect(
        tester
            .widget<InkWell>(
              find.descendant(of: askItem, matching: find.byType(InkWell)),
            )
            .onTap,
        isNotNull,
      );
      await tester.tap(askItem);
      await tester.pumpAndSettle();

      // Open toolbar model & effort picker (no Advanced settings layer).
      await tester.tap(find.byKey(const ValueKey('composer-model')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create-model:model-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-model')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create-effort:high')));
      await tester.pumpAndSettle();
      expect(find.text('Model A · High'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Test toolbar controls',
      );
      await tester.pumpAndSettle();
      await _tapSend(tester);
      expect(env.client.creates.single, {
        'operation': 'create',
        'agent': 'codex',
        'workspaceId': 'workspace-test',
        'model': 'model-a',
        'effort': 'high',
        'agentPreset': null,
        'policyId': 'workspace-write-on-request',
      });
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'new-session permission menu marks enabled risky choices with amber warning icon',
    (tester) async {
      await _openNewSession(
        tester,
        fullAccess: true,
        setup: (client, _) {
          client.codexOptions = {
            'provider': {
              'create': {
                'mode': 'empty',
                'catalogScope': 'host',
                'permissionPicker': true,
              },
            },
            'policies': [
              {'id': 'workspace-write-on-request', 'name': 'Ask'},
              {'id': 'full-access-on-request', 'name': 'Full access'},
            ],
          };
        },
      );
      await tester.tap(find.byKey(const ValueKey('composer-permission')));
      await tester.pumpAndSettle();
      final askRow = find.byKey(
        const ValueKey('create-permission:workspace-write-on-request'),
      );
      final riskyRow = find.byKey(
        const ValueKey('create-permission:full-access-on-request'),
      );
      expect(
        find.descendant(of: askRow, matching: find.byType(Image)),
        findsNothing,
      );
      final riskyImage = tester.widget<Image>(
        find.descendant(of: riskyRow, matching: find.byType(Image)),
      );
      expect(riskyImage.image, isA<MemoryImage>());
      expect(
        (riskyImage.image as MemoryImage).bytes,
        riskyMenuIconPng(AppColors.light.waiting.main),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'rejected workspace policy stays on page, refreshes choices, keeps draft & retries',
    (tester) async {
      final env = await _openNewSession(
        tester,
        setup: (client, _) {
          client.dshOptions = {
            'provider': {
              'create': {
                'mode': 'empty',
                'catalogScope': 'workspace',
                'permissionPicker': true,
              },
            },
          };
          client.scopedDshOptions = {
            'policies': [
              {'id': 'read-only', 'name': 'Read Only'},
            ],
          };
          client.confirmPolicy = false;
        },
      );
      await _pickAgent(tester, 'DeepSeek Harness');
      expect(
        env.client.optionReads,
        contains(('deepseek-harness', 'workspace-test')),
      );
      await tester.tap(find.byKey(const ValueKey('composer-permission')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create-permission:read-only')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Keep this message',
      );
      await tester.pumpAndSettle();
      await _tapSend(tester);

      // Failed: stays on NewConversationScreen, preserves draft, shows short error line.
      expect(env.client.creates, hasLength(1));
      expect(find.byType(ConversationScreen), findsNothing);
      expect(find.byType(NewConversationScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('create-error')), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('create-message')))
            .controller!
            .text,
        'Keep this message',
      );
      // Old policy is gone after cache eviction, so Send stays disabled until re-selected.
      expect(_sendEnabled(tester), isFalse);

      await tester.tap(find.byKey(const ValueKey('composer-permission')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('create-permission:read-only')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('create-permission:workspace-write')),
      );
      env.client.confirmPolicy = true;
      await tester.pumpAndSettle();
      await _tapSend(tester);
      expect(env.client.creates.last['policyId'], 'workspace-write');
      expect(
        tester
            .widget<ConversationScreen>(find.byType(ConversationScreen))
            .firstMessage,
        'Keep this message',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'U118: unknown create outcome shows unconfirmed status without manual verify or auto-replay and keeps input unlocked',
    (tester) async {
      final env = await _openNewSession(tester);
      env.client.createFailure = const ApiException(
        'outcome_unconfirmed',
        controlOutcome: 'unknown',
      );
      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Do not duplicate',
      );
      await tester.pumpAndSettle();
      await _tapSend(tester);

      expect(env.client.creates, hasLength(1));
      expect(find.byKey(const ValueKey('create-verify')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('create-verify')),
          matching: find.byType(TextButton),
        ),
        findsNothing,
      );
      expect(_sendEnabled(tester), isTrue);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('create-message')))
            .controller!
            .text,
        'Do not duplicate',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'prompt-at-create agents (Devin & Antigravity) send prompt with create once',
    (tester) async {
      for (final (agentId, agentLabel) in [
        ('devin', 'Devin'),
        ('antigravity', 'Antigravity'),
      ]) {
        final env = await _openNewSession(
          tester,
          setup: (client, _) {
            client.devinOptions = {
              'provider': {
                'create': {'mode': 'prompt', 'attachments': true},
              },
            };
            client.antigravityOptions = {
              'provider': {
                'create': {'mode': 'prompt', 'attachments': true},
              },
            };
          },
        );
        await _pickAgent(tester, agentLabel);
        expect(_sendEnabled(tester), isFalse);
        // Image attachment button hidden for prompt-at-create agents.
        expect(find.byKey(const ValueKey('composer-actions')), findsNothing);

        await tester.enterText(
          find.byKey(const ValueKey('create-message')),
          'Fix the build',
        );
        await tester.pumpAndSettle();
        expect(_sendEnabled(tester), isTrue);
        await _tapSend(tester);

        expect(env.client.creates, [
          {
            'operation': 'create',
            'agent': agentId,
            'workspaceId': 'workspace-test',
            'model': null,
            'agentPreset': null,
            'prompt': 'Fix the build',
          },
        ]);
        final screen = tester.widget<ConversationScreen>(
          find.byType(ConversationScreen),
        );
        expect(screen.session.agent, agentId);
        expect(screen.firstMessage, anyOf(isNull, isEmpty));
        env.client.readyFor('new-session');
        await tester.pumpAndSettle();
        expect(env.client.sends, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets(
    'DeepSeek Harness presets merge into Agent menu without a separate row',
    (tester) async {
      final env = await _openNewSession(tester);
      env.client.dshOptions = {
        'available': true,
        'agentPresets': [
          {'id': 'standard', 'isDefault': true},
          {'id': 'ptc', 'isDefault': false},
          {'id': 'minimal', 'isDefault': false, 'broken': 'missing plugin'},
          {'id': 'mine', 'name': 'My preset', 'isDefault': false},
        ],
      };
      await _pickAgent(tester, 'DeepSeek Harness');
      // No standalone preset row exists.
      expect(find.byKey(const ValueKey('create-agent-preset')), findsNothing);
      // Open Agent menu -> DeepSeek Harness branch shows non-broken presets.
      await tester.tap(find.byKey(const ValueKey('create-agent')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('DeepSeek Harness').last);
      await tester.pumpAndSettle();
      expect(find.text('Standard mode'), findsWidgets);
      expect(find.text('PTC mode'), findsOneWidget);
      expect(find.text('My preset'), findsOneWidget);
      expect(find.text('minimal'), findsNothing);
      await tester.tap(find.text('PTC mode'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Start with PTC',
      );
      await tester.pumpAndSettle();
      await _tapSend(tester);
      expect(env.client.creates.single['agentPreset'], 'ptc');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('default DeepSeek Harness preset leaves agentPreset null', (
    tester,
  ) async {
    final env = await _openNewSession(tester);
    env.client.dshOptions = {
      'available': true,
      'agentPresets': [
        {'id': 'standard', 'isDefault': true},
        {'id': 'ptc', 'isDefault': false},
      ],
    };
    await _pickAgent(tester, 'DeepSeek Harness');
    await tester.enterText(
      find.byKey(const ValueKey('create-message')),
      'Start default DSH',
    );
    await tester.pumpAndSettle();
    await _tapSend(tester);
    expect(env.client.creates.single['agentPreset'], isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'unavailable DeepSeek Harness keeps send disabled without raw reason prose',
    (tester) async {
      final env = await _openNewSession(tester);
      env.client.dshOptions = {
        'available': false,
        'reason': 'dsh-start-failed',
      };
      await _pickAgent(tester, 'DeepSeek Harness');
      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Try anyway',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('open DeepSeek Harness'), findsNothing);
      expect(find.text('dsh-start-failed'), findsNothing);
      expect(_sendEnabled(tester), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('images attach via composer + button and can be removed', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('create-images');
    addTearDown(() => folder.deleteSync(recursive: true));
    final paths = [
      (File('${folder.path}/first.png')..writeAsBytesSync(png(2048, 1536))).path,
      (File('${folder.path}/second.png')..writeAsBytesSync(png(800, 600))).path,
    ];
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/image_picker'),
      (call) async {
        calls.add(call);
        return call.method == 'pickMultiImage' ? paths : null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/image_picker'),
        null,
      ),
    );
    await _openNewSession(
      tester,
      setup: (client, _) {
        client.codexOptions = {
          'provider': {
            'create': {
              'mode': 'empty',
              'catalogScope': 'host',
              'attachments': true,
            },
          },
        };
      },
    );
    await tester.tap(find.byKey(const ValueKey('composer-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('create-photo')));
    await settleRealIo(
      tester,
      () => find
          .byKey(const ValueKey('create-remove-second.png'))
          .evaluate()
          .isNotEmpty,
    );
    expect(
      calls.single.arguments,
      allOf(
        containsPair('maxWidth', 2048.0),
        containsPair('imageQuality', 85),
        containsPair('limit', 10),
      ),
    );
    expect(_sendEnabled(tester), isTrue);
    await tester.tap(find.byKey(const ValueKey('create-remove-first.png')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-remove-first.png')), findsNothing);
    expect(
      find.byKey(const ValueKey('create-remove-second.png')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a photo removed from the form, or left when it closes, loses its copy',
    (tester) async {
      final folder = Directory.systemTemp.createTempSync('create-copies');
      addTearDown(() => folder.deleteSync(recursive: true));
      final paths = [
        (File('${folder.path}/first.png')..writeAsBytesSync(png(800, 600)))
            .path,
        (File('${folder.path}/second.png')..writeAsBytesSync(png(800, 600)))
            .path,
      ];
      for (final (channel, handler) in [
        (
          const MethodChannel('plugins.flutter.io/image_picker'),
          (MethodCall call) async =>
              call.method == 'pickMultiImage' ? paths : null,
        ),
        (
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall call) async =>
              call.method == 'getTemporaryDirectory' ? folder.path : null,
        ),
      ]) {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          handler,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );
      }
      final copies = '${folder.resolveSymbolicLinksSync()}/agentkib-photo-copies';
      Future<bool> gone(String name) async =>
          await tester.runAsync(() async {
            final file = File('$copies/$name');
            for (var i = 0; i < 100 && file.existsSync(); i++) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            return !file.existsSync();
          }) ??
          false;
      await _openNewSession(
        tester,
        setup: (client, _) {
          client.codexOptions = {
            'provider': {
              'create': {
                'mode': 'empty',
                'catalogScope': 'host',
                'attachments': true,
              },
            },
          };
        },
      );
      await tester.tap(find.byKey(const ValueKey('composer-actions')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create-photo')));
      await settleRealIo(
        tester,
        () => find
            .byKey(const ValueKey('create-remove-second.png'))
            .evaluate()
            .isNotEmpty,
      );
      expect(File('$copies/first.png').existsSync(), isTrue);
      await tester.tap(find.byKey(const ValueKey('create-remove-first.png')));
      await tester.pumpAndSettle();
      expect(await gone('first.png'), isTrue);
      expect(File('$copies/second.png').existsSync(), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(await gone('second.png'), isTrue);
    },
  );

  testWidgets(
    'photos picked beyond the limit lose their copies at once',
    (tester) async {
      final folder = Directory.systemTemp.createTempSync('create-copies');
      addTearDown(() => folder.deleteSync(recursive: true));
      final names = [
        for (var i = 1; i <= photoPickLimit + 1; i++)
          'p${i.toString().padLeft(2, '0')}.png',
      ];
      final paths = [
        for (final name in names)
          (File('${folder.path}/$name')..writeAsBytesSync(png(8, 6))).path,
      ];
      for (final (channel, handler) in [
        (
          const MethodChannel('plugins.flutter.io/image_picker'),
          (MethodCall call) async =>
              call.method == 'pickMultiImage' ? paths : null,
        ),
        (
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall call) async =>
              call.method == 'getTemporaryDirectory' ? folder.path : null,
        ),
      ]) {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          handler,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );
      }
      final copies = '${folder.resolveSymbolicLinksSync()}/agentkib-photo-copies';
      Future<bool> gone(String name) async =>
          await tester.runAsync(() async {
            final file = File('$copies/$name');
            for (var i = 0; i < 100 && file.existsSync(); i++) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            return !file.existsSync();
          }) ??
          false;
      await _openNewSession(
        tester,
        setup: (client, _) {
          client.codexOptions = {
            'provider': {
              'create': {
                'mode': 'empty',
                'catalogScope': 'host',
                'attachments': true,
              },
            },
          };
        },
      );
      await tester.tap(find.byKey(const ValueKey('composer-actions')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create-photo')));
      await settleRealIo(
        tester,
        () => find
            .byKey(ValueKey('create-remove-${names.first}'))
            .evaluate()
            .isNotEmpty,
      );
      for (final name in names.take(photoPickLimit)) {
        expect(File('$copies/$name').existsSync(), isTrue, reason: name);
      }
      expect(await gone(names.last), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      for (final name in names) {
        expect(await gone(name), isTrue, reason: name);
      }
    },
  );
}
