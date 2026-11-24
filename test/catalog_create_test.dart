import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/pickers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/images.dart';
import 'support/real_io.dart';
import 'support/sheet_actions.dart';

class _CreateClient extends FakeHostClient {
  _CreateClient(super.connection) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'device': {
        ...approvedAccess().device!.json,
        'manage': true,
        'accessMode': 'full',
      },
    });
  }

  final creates = <Map<String, Object?>>[];
  bool created = false;
  String createdAgent = 'codex';

  /// What the computer says about starting a DeepSeek Harness conversation.
  Map<String, Object?> dshOptions = {'available': true};
  Map<String, Object?> scopedDshOptions = {};
  Map<String, Object?> codexOptions = {};
  final optionReads = <(String, String?)>[];
  bool confirmPolicy = true;

  LiveState _live(String id) =>
      LiveState.fromJson({...idleLive().json, 'sessionId': id});

  @override
  Future<LiveState> live(String sessionId) async => _live(sessionId);

  /// The new conversation's stream becomes ready.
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
          'workspace_id': 'workspace-test',
          'agent': createdAgent,
          'title': 'New conversation',
          'availability': 'readable',
        },
    ],
    'workspaces': [
      {'id': 'workspace-test', 'name': 'Synthetic'},
    ],
  });

  @override
  Future<ManagedOptions> managedOptions({
    String agent = 'codex',
    String? workspaceId,
  }) async {
    optionReads.add((agent, workspaceId));
    return ManagedOptions.fromJson({
      'available': true,
      'workspaces': [
        {'id': 'workspace-test', 'name': 'Synthetic'},
      ],
      // A new DeepSeek Harness session takes no model or permission here.
      if (agent == 'deepseek-harness') ...dshOptions,
      if (agent == 'deepseek-harness' && workspaceId != null)
        ...scopedDshOptions,
      if (agent == 'codex') ...codexOptions,
      if (agent != 'deepseek-harness')
        'models': [
          {
            'id': 'model-a',
            'name': 'Model A',
            'efforts': ['low', 'high'],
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
    bool? handoffConfirmed,
    String? handoffFingerprint,
  }) async {
    creates.add({
      'operation': operation,
      'agent': agent,
      'workspaceId': workspaceId,
      'model': model,
      'agentPreset': agentPreset,
      'policyId': ?policyId,
      'permissionMode': ?permissionMode,
      'prompt': ?prompt,
    });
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
      'policyId': ?policyId,
    });
  }
}

/// Opens the new-conversation sheet of a synthetic computer named Studio.
Future<_CreateClient> _openCreateSheet(
  WidgetTester tester, {
  void Function(_CreateClient)? setup,
}) async {
  late _CreateClient client;
  final secrets = MemorySecrets();
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) {
      client = _CreateClient(connection);
      setup?.call(client);
      return client;
    },
  );
  await host.connect('https://synthetic.example.test', name: 'Studio');
  final preferences = Preferences()
    ..locale = const Locale('en')
    ..reduceTransparency = true
    ..reduceMotion = true;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        preferencesProvider.overrideWith((_) => preferences),
        hostProvider.overrideWith((_) => host),
      ],
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(
      of: find.byType(LiquidGlassTabBar),
      matching: find.text('Conversations'),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('catalog-create')));
  await tester.pumpAndSettle();
  return client;
}

void main() {
  testWidgets(
    'a new conversation is created first, then opened with its message',
    (tester) async {
      final client = await _openCreateSheet(tester);
      // The only workspace is chosen; the computer is the current one.
      expect(find.text('Synthetic'), findsWidgets);
      expect(find.text('Studio'), findsWidgets);
      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Add the widget tests',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(client.creates, [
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
      expect(client.sends, 0);
      client.readyFor('new-session');
      await tester.pumpAndSettle();
      expect(client.sends, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('the five Agent names fit on a narrow sheet', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _openCreateSheet(tester);
    final agents = tester.widget<Wrap>(
      find.byKey(const ValueKey('create-agent')),
    );
    expect(
      agents.children.cast<LiquidGlassButton>().map((button) => button.label),
      ['Codex', 'Claude Code', 'DeepSeek Harness', 'Devin', 'Antigravity'],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Codex creates with the exact policy advertised by the host', (
    tester,
  ) async {
    final client = await _openCreateSheet(
      tester,
      setup: (client) {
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
            {'id': 'workspace-write-auto-review', 'name': 'Review'},
          ],
        };
      },
    );
    final permission = find.byKey(const ValueKey('create-permission'));
    tester.widget<AppPickerRow<String>>(permission).onChanged!(
      'workspace-write-auto-review',
    );
    await tester.pumpAndSettle();
    await tapSheetAction(tester, 'create-submit');
    await tester.pumpAndSettle();
    expect(client.creates.single['policyId'], 'workspace-write-auto-review');
    expect(client.creates.single.containsKey('permissionMode'), isFalse);
  });

  testWidgets(
    'a rejected workspace policy refreshes choices and keeps the draft',
    (tester) async {
      final client = await _openCreateSheet(
        tester,
        setup: (client) {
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
      await tester.tap(find.text('DeepSeek Harness'));
      await tester.pumpAndSettle();
      expect(
        client.optionReads,
        contains(('deepseek-harness', 'workspace-test')),
      );
      final permission = find.byKey(const ValueKey('create-permission'));
      tester.widget<AppPickerRow<String>>(permission).onChanged!('read-only');
      final message = find.byKey(const ValueKey('create-message'));
      await tester.enterText(message, 'Keep this message');
      await tester.pumpAndSettle();
      await tapSheetAction(tester, 'create-submit');
      await tester.pumpAndSettle();
      expect(client.creates, hasLength(1));
      expect(find.byType(ConversationScreen), findsNothing);
      final fields = find
          .ancestor(of: permission, matching: find.byType(Scrollable))
          .first;
      await tester.scrollUntilVisible(message, 110, scrollable: fields);
      expect(
        tester.widget<TextField>(message).controller!.text,
        'Keep this message',
      );
      expect(sheetActionEnabled(tester, 'create-submit'), isFalse);
      final picker = tester.widget<AppPickerRow<String>>(permission);
      expect(picker.choices.keys, ['', 'workspace-write']);
      picker.onChanged!('workspace-write');
      client.confirmPolicy = true;
      await tester.pumpAndSettle();
      await tapSheetAction(tester, 'create-submit');
      await tester.pumpAndSettle();
      expect(client.creates.last['policyId'], 'workspace-write');
      expect(
        tester
            .widget<ConversationScreen>(find.byType(ConversationScreen))
            .firstMessage,
        'Keep this message',
      );
    },
  );

  testWidgets(
    'a new Devin conversation starts with its first message, sent once',
    (tester) async {
      final client = await _openCreateSheet(tester);
      await tester.tap(find.text('Devin'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('create-message')),
        'Fix the build',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(client.creates, [
        {
          'operation': 'create',
          'agent': 'devin',
          'workspaceId': 'workspace-test',
          'model': null,
          'agentPreset': null,
          'prompt': 'Fix the build',
        },
      ]);
      final screen = tester.widget<ConversationScreen>(
        find.byType(ConversationScreen),
      );
      expect(screen.session.agent, 'devin');
      // The message went with the create; it is not sent again.
      expect(screen.firstMessage, anyOf(isNull, isEmpty));
      client.readyFor('new-session');
      await tester.pumpAndSettle();
      expect(client.sends, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'DeepSeek Harness creation stays disabled while the host cannot select a runtime',
    (tester) async {
      final client = await _openCreateSheet(tester);
      client.dshOptions = {
        'available': false,
        'reason': 'dsh-create-ambiguous',
      };
      await tester.tap(find.text('DeepSeek Harness'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Start the conversation in'), findsNothing);
      // Nothing to choose beyond the workspace.
      expect(find.byKey(const ValueKey('create-advanced')), findsNothing);
      expect(sheetActionEnabled(tester, 'create-submit'), isFalse);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      client.dshOptions = {'available': true};
      await tester.tap(find.byKey(const ValueKey('catalog-create')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('DeepSeek Harness'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(client.creates, [
        {
          'operation': 'create',
          'agent': 'deepseek-harness',
          'workspaceId': 'workspace-test',
          'model': null,
          'agentPreset': null,
        },
      ]);
      final screen = tester.widget<ConversationScreen>(
        find.byType(ConversationScreen),
      );
      expect(screen.session.id, 'new-session');
      expect(screen.session.agent, 'deepseek-harness');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a DeepSeek Harness conversation starts with the Agent preset chosen for it',
    (tester) async {
      final client = await _openCreateSheet(tester);
      client.dshOptions = {
        'available': true,
        'agentPresets': [
          {'id': 'standard', 'isDefault': true},
          {'id': 'ptc', 'isDefault': false},
          {'id': 'minimal', 'isDefault': false, 'broken': 'missing plugin'},
          {'id': 'mine', 'name': 'My preset', 'isDefault': false},
        ],
      };
      await tester.tap(find.text('DeepSeek Harness'));
      await tester.pumpAndSettle();
      AppPickerRow<String> row() =>
          tester.widget(find.byKey(const ValueKey('create-agent-preset')));
      // DSH's own names for the presets it ships; one it could not load is
      // not offered.
      expect(row().value, 'standard');
      expect(row().choices, {
        'standard': 'Standard mode',
        'ptc': 'PTC mode',
        'mine': 'My preset',
      });
      row().onChanged!('ptc');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(client.creates.single['agentPreset'], 'ptc');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a failed DeepSeek Harness start keeps the create action disabled',
    (tester) async {
      final client = await _openCreateSheet(tester);
      client.dshOptions = {'available': false, 'reason': 'dsh-start-failed'};
      await tester.tap(find.text('DeepSeek Harness'));
      await tester.pumpAndSettle();
      expect(find.textContaining('open DeepSeek Harness'), findsNothing);
      expect(find.text('dsh-start-failed'), findsNothing);
      expect(sheetActionEnabled(tester, 'create-submit'), isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'images chosen for a new conversation show in the sheet and can be removed; '
    'the sheet says when large ones were compressed',
    (tester) async {
      final folder = Directory.systemTemp.createTempSync('create-images');
      addTearDown(() => folder.deleteSync(recursive: true));
      // The picker scaled the first down to the limit; the second was small.
      final paths = [
        (File(
          '${folder.path}/first.png',
        )..writeAsBytesSync(png(2048, 1536))).path,
        (File(
          '${folder.path}/second.png',
        )..writeAsBytesSync(png(800, 600))).path,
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
      await _openCreateSheet(
        tester,
        setup: (client) {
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
      final add = find.byKey(const ValueKey('create-add-images'));
      await tester.ensureVisible(add);
      await tester.pumpAndSettle();
      await tester.tap(add);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create-photo')));
      final compressed = find.byKey(const ValueKey('create-images-compressed'));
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
      expect(
        find.byKey(const ValueKey('create-remove-first.png')),
        findsOneWidget,
      );
      expect(find.text('Large photos were compressed'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('create-remove-first.png')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('create-remove-first.png')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('create-remove-second.png')),
        findsOneWidget,
      );
      // Only the small one is left.
      expect(compressed, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('the default Agent preset is left to DeepSeek Harness', (
    tester,
  ) async {
    final client = await _openCreateSheet(tester);
    client.dshOptions = {
      'available': true,
      'agentPresets': [
        {'id': 'standard', 'isDefault': true},
        {'id': 'ptc', 'isDefault': false},
      ],
    };
    // Another agent offers no preset.
    expect(find.byKey(const ValueKey('create-agent-preset')), findsNothing);
    await tester.tap(find.text('DeepSeek Harness'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-agent-preset')), findsOneWidget);
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(client.creates.single['agentPreset'], isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
