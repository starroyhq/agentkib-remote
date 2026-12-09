import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/tool_activity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Map<String, Object?> _tool(
  String id,
  String name,
  String content, {
  String status = 'completed',
  int? duration,
}) => {
  'id': id,
  'kind': 'tool-call',
  'tool_name': name,
  'tool_status': status,
  'content': content,
  'duration_ms': ?duration,
};

Map<String, Object?> _approval() => {
  'requestId': 'a1',
  'turnId': 'turn',
  'method': 'item/commandExecution/requestApproval',
  'supported': true,
  'toolName': 'exec_command',
  'cwd': '/synthetic/workspace',
  'command': 'flutter build ios',
  'availableDecisions': ['accept', 'decline'],
  'decisionOptions': [
    {
      'id': 'once',
      'label': 'Allow once',
      'scope': 'once',
      'decision': 'accept',
    },
    {
      'id': 'session',
      'label': 'Allow for session',
      'scope': 'session',
      'decision': 'acceptForSession',
    },
    {'id': 'deny', 'label': 'Deny', 'scope': 'once', 'decision': 'decline'},
  ],
};

class _Client extends FakeHostClient {
  _Client(super.connection, {Map<String, Object?> device = const {}}) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'historySearch': true,
      'device': {
        ...approvedAccess().device!.json,
        'extendedApproval': true,
        ...device,
      },
    });
  }

  Map<String, Object?> features = {};
  SessionSummary? declaredSession;
  final approvals = <(Object?, bool)>[];

  @override
  Future<ConversationCatalog> catalog() async {
    final catalog = await super.catalog();
    final declared = declaredSession;
    return declared == null
        ? catalog
        : ConversationCatalog.fromJson({
            ...catalog.json,
            'sessions': [declared.json],
          });
  }

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': features,
  });

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({'sessionId': sessionId, 'data': []});

  @override
  Future<ControlResult> approve(
    ControlContext context, {
    required Approval approval,
    String? decision,
    Object? nativeDecision,
    bool confirmExtendedScope = false,
  }) async {
    approvals.add((nativeDecision, confirmExtendedScope));
    return ControlResult.fromJson({'accepted': true});
  }
}

void main() {
  late HostRepository host;
  late _Client client;

  Future<void> open(
    WidgetTester tester, {
    Map<String, Object?> device = const {},
    List<Map<String, Object?>> events = const [],
    LiveState? live,
    Map<String, Object?> features = const {},
    Size? size,
    double textScale = 1,
    String? firstMessage,
    bool ready = true,
    String agent = 'codex',
    Map<String, Object?>? projectAgent,
  }) async {
    final session = SessionSummary.fromJson({
      ...testSession(agent: agent).json,
      'projectAgent': ?projectAgent,
    });
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        client = _Client(connection, device: device)
          ..features = features
          ..declaredSession = projectAgent == null ? null : session
          ..page = ConversationEventPage.fromJson({
            'events': [
              {'id': 'question', 'kind': 'user-message', 'content': 'Build it'},
              ...events,
            ],
          });
        if (live != null) client.state = live;
        return client;
      },
    );
    await host.connect('https://synthetic.example.test');
    if (size != null) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((ref) => host)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: ConversationScreen(
            session: session,
            firstMessage: firstMessage,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (ready) {
      client.ready();
      await tester.pumpAndSettle();
    }
  }

  Finder inStrip(String text) => find.descendant(
    of: find.byKey(const ValueKey('conversation-status')),
    matching: find.text(text),
  );

  testWidgets('consecutive tool calls fold into one row that opens each call', (
    tester,
  ) async {
    await open(
      tester,
      events: [
        _tool('t1', 'exec_command', 'rg "BottomNav" lib', duration: 400),
        _tool('t2', 'exec_command', 'flutter analyze', duration: 72000),
        _tool(
          't3',
          'apply_patch',
          '*** Begin Patch\n*** Update File: lib/ui/chrome.dart\n@@\n',
        ),
        {'id': 'answer', 'kind': 'agent-message', 'content': 'Done'},
        _tool('t4', 'read_file', 'lib/main.dart'),
      ],
    );
    expect(find.text('Process'), findsOneWidget);
    expect(find.text('Ran 2 commands · Changed 1 file'), findsNothing);
    expect(find.text('flutter analyze'), findsNothing);
    // A single call stays a row of its own.
    expect(find.textContaining('read_file'), findsOneWidget);
    await tester.tap(find.text('Process'));
    await tester.pumpAndSettle();
    expect(find.text('exec_command'), findsNWidgets(2));
    expect(find.text('1m 12s'), findsOneWidget);
    expect(find.text('apply_patch'), findsOneWidget);
    await tester.tap(find.text('exec_command').at(1));
    await tester.pumpAndSettle();
    // The call expands inline in place rather than opening a separate page.
    expect(find.byType(ConversationScreen), findsOneWidget);
    expect(
      find.widgetWithText(SelectableText, 'flutter analyze'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('tool group switches between the current step and the outcome', (
    tester,
  ) async {
    Future<void> render({
      String firstStatus = 'completed',
      bool latest = true,
      String? outcome,
      bool reply = false,
      bool commentary = false,
      bool cliError = false,
    }) async {
      final tools = [
        ConversationItem.fromJson(
          _tool('first', 'exec_command', 'flutter test', status: firstStatus),
        ),
        ConversationItem.fromJson({
          ..._tool('second', 'exec_command', 'git diff --check'),
          if (outcome != null)
            'turn_meta': {'outcome': outcome, 'duration_ms': 5000},
        }),
      ];
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ToolActivityGroup(
              items: tools,
              turn: ProcessTurn([
                ...tools,
                if (commentary)
                  ConversationItem.fromJson({
                    'id': 'note',
                    'kind': 'agent-message',
                    'message_phase': 'commentary',
                    'content': 'One more check',
                  }),
                if (reply)
                  ConversationItem.fromJson({
                    'id': 'reply',
                    'kind': 'agent-message',
                    'message_phase': 'final_answer',
                    'content': 'Done',
                  }),
                if (cliError)
                  ConversationItem.fromJson({
                    'id': 'cli-error',
                    'kind': 'agent-message',
                    'cli_output': true,
                    'content': 'Not logged in · Please run /login',
                  }),
              ], latest: latest),
              live: idleLive(1).merge({'status': 'running'}),
              expanded: false,
              onExpandedChanged: (_) {},
              onOpen: (_) {},
            ),
          ),
        ),
      );
    }

    for (final status in [
      'running',
      ' In-Progress ',
      'inProgress',
      'pending',
      'queued',
    ]) {
      await render(firstStatus: status);
      expect(find.text('flutter test'), findsOneWidget, reason: status);
      expect(find.text('git diff --check'), findsNothing, reason: status);
    }

    await render();
    expect(find.text('flutter test'), findsNothing);
    expect(find.text('git diff --check'), findsOneWidget);

    await render(latest: false);
    expect(find.text('git diff --check'), findsNothing);
    expect(find.text('Process'), findsOneWidget);

    await render(firstStatus: 'running', outcome: 'aborted');
    expect(find.text('Interrupted · 5s'), findsOneWidget);
    expect(find.text('flutter test'), findsNothing);

    await render(firstStatus: 'running', outcome: 'failed');
    expect(find.text('Failed · 5s'), findsOneWidget);
    expect(find.textContaining('commands'), findsNothing);

    await render(firstStatus: 'failed', outcome: 'failed');
    expect(find.text('Failed · 5s · 1 failed'), findsOneWidget);

    await render(firstStatus: 'failed', outcome: 'failed', reply: true);
    expect(find.text('Failed · 5s · 1 failed'), findsOneWidget);

    await render(firstStatus: 'failed', outcome: 'failed', cliError: true);
    expect(find.text('Failed · 5s · 1 failed'), findsOneWidget);

    await render(firstStatus: 'failed', outcome: 'completed', commentary: true);
    expect(find.text('Completed · 5s'), findsOneWidget);
    expect(find.textContaining('1 failed'), findsNothing);

    await render(firstStatus: 'failed', outcome: 'completed', reply: true);
    expect(find.text('Worked 5s'), findsOneWidget);
    expect(find.textContaining('1 failed'), findsNothing);

    await render(firstStatus: 'failed', latest: false, reply: true);
    expect(find.text('Process'), findsOneWidget);
    expect(find.textContaining('1 failed'), findsNothing);

    await render(firstStatus: 'failed');
    expect(find.text('git diff --check'), findsOneWidget);
    expect(find.textContaining('1 failed'), findsNothing);
  });

  testWidgets(
    'a waiting approval shows above the composer and at the transcript end',
    (tester) async {
      await open(
        tester,
        live: LiveState.fromJson({
          ...idleLive(3).json,
          'approvals': [
            {..._approval(), 'toolName': null},
          ],
        }),
      );
      expect(inStrip('Waiting for approval'), findsOneWidget);
      expect(find.text('Run a command'), findsOneWidget);
      expect(find.text('item/commandExecution/requestApproval'), findsNothing);
      expect(find.text('flutter build ios'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('conversation-status')));
      await tester.pumpAndSettle();
      expect(find.byType(InteractionScreen), findsOneWidget);
      Navigator.of(tester.element(find.byType(InteractionScreen))).pop();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Allow once'));
      await tester.tap(find.text('Allow once'));
      await tester.pumpAndSettle();
      // The card sends only the one-time grant and clears the waiting strip.
      expect(client.approvals, [('accept', false)]);
      expect(find.byKey(const ValueKey('conversation-status')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a run here shows a stop button and lightweight transcript status',
    (tester) async {
      await open(
        tester,
        events: [
          _tool('t1', 'exec_command', 'flutter build ios', status: 'running'),
        ],
        live: LiveState.fromJson({
          ...idleLive(2).json,
          'status': 'running',
          'turnId': 'turn-a',
          'sendEnabled': false,
          'stopEnabled': true,
        }),
      );
      expect(inStrip('Working…'), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-send')), findsNothing);
      expect(
        tester
            .widget<ComposerCircleButton>(
              find.byKey(const ValueKey('composer-stop')),
            )
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an unknown outcome without a message binding keeps the new draft editable',
    (tester) async {
      await open(tester);
      client.onSend = () async {
        client.pending = [
          const PendingControl(
            requestId: '00000000-0000-4000-8000-000000000001',
            kind: 'send',
            sessionId: 'session-test',
          ),
        ];
        throw const ApiException('network_unknown', controlOutcome: 'unknown');
      };
      await tester.enterText(find.byType(TextField), 'Only once');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();
      expect(find.text('The last message’s outcome is unknown'), findsNothing);
      expect(
        find.textContaining('will not be sent again automatically'),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
      expect(find.text('Outcome unconfirmed'), findsNothing);
      expect(find.text('Checking'), findsOneWidget);
      expect(inStrip('Unverified'), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
      await tester.enterText(find.byType(TextField), 'Only once, edited');
      await tester.pump();
      // The next message has its own send action, and the first was sent once.
      expect(
        tester
            .widget<ComposerCircleButton>(
              find.byKey(const ValueKey('composer-send')),
            )
            .onPressed,
        isNotNull,
      );
      expect(client.sends, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a new conversation sends its first message once it can', (
    tester,
  ) async {
    await open(tester, firstMessage: 'Start with the tests', ready: false);
    // Not sent before the conversation is ready; it waits as the draft.
    expect(client.sends, 0);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Start with the tests',
    );
    client.ready();
    await tester.pumpAndSettle();
    expect(client.sends, 1);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    client.ready();
    await tester.pumpAndSettle();
    expect(client.sends, 1);
  });

  testWidgets('a first message that fails stays as the draft, unsent again', (
    tester,
  ) async {
    await open(tester, firstMessage: 'Start with the tests', ready: false);
    client.onSend = () async => throw const ApiException(
      'stale_revision',
      controlOutcome: 'not-dispatched',
    );
    client.ready();
    await tester.pumpAndSettle();
    expect(client.sends, 1);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Start with the tests',
    );
    client.ready();
    await tester.pumpAndSettle();
    expect(client.sends, 1);
  });

  testWidgets('an edited first message is left for the person to send', (
    tester,
  ) async {
    await open(tester, firstMessage: 'Start with the tests', ready: false);
    await tester.enterText(find.byType(TextField), 'Start with the docs');
    client.ready();
    await tester.pumpAndSettle();
    expect(client.sends, 0);
  });

  testWidgets('a Codex conversation offers to be a Project Agent', (
    tester,
  ) async {
    await open(tester, projectAgent: {'lead': true, 'worker': true});
    await tester.tap(find.byKey(const ValueKey('conversation-controls')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-project-agent')), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
  });

  testWidgets('a DeepSeek Harness conversation offers to be one too', (
    tester,
  ) async {
    await open(
      tester,
      agent: 'deepseek-harness',
      projectAgent: {'lead': true, 'worker': true},
    );
    await tester.tap(find.byKey(const ValueKey('conversation-controls')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-project-agent')), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
  });

  testWidgets('an absent Project Agent declaration does not expose the entry', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('conversation-controls')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-project-agent')), findsNothing);
  });

  for (final agent in ['devin', 'antigravity']) {
    testWidgets('$agent reads Project Agent eligibility from the host', (
      tester,
    ) async {
      await open(
        tester,
        agent: agent,
        projectAgent: {'lead': false, 'worker': true},
      );
      await tester.tap(find.byKey(const ValueKey('conversation-controls')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('menu-project-agent')), findsNothing);
    });

    testWidgets('$agent shows a declared Project Agent entry', (tester) async {
      await open(
        tester,
        agent: agent,
        projectAgent: {'lead': true, 'worker': true},
      );
      await tester.tap(find.byKey(const ValueKey('conversation-controls')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('menu-project-agent')), findsOneWidget);
    });
  }

  testWidgets(
    'a conversation opened over one still on screen takes the stream after the frame',
    (tester) async {
      await open(tester);
      final under = tester.element(find.byType(ConversationScreen));
      final first = ProviderScope.containerOf(
        under,
      ).read(conversationStateProvider).acquire(testSession());
      expect(first.suspended, isFalse);
      unawaited(
        Navigator.of(under).push(
          MaterialPageRoute<void>(
            builder: (_) => ConversationScreen(
              session: SessionSummary.fromJson({
                ...testSession().json,
                'id': 'session-over',
              }),
            ),
          ),
        ),
      );
      // The page under it is still mounted while the new one is built: told
      // then that its stream closed, it would rebuild during that build.
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(first.suspended, isTrue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('More keeps settings and details without queue alongside remote handover', (
    tester,
  ) async {
    await open(
      tester,
      agent: 'claude-code',
      device: {'advancedControl': true},
      features: {'settings-state': {'available': true}},
      live: idleLive(3).merge({
        'executionMode': 'claude-follower',
        'terminalHandover': {'remoteAvailable': true},
      }),
    );
    await tester.tap(find.byKey(const ValueKey('conversation-controls')));
    await tester.pumpAndSettle();
    for (final id in ['menu-settings', 'menu-controls']) {
      expect(find.byKey(ValueKey(id)), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('menu-queue')), findsNothing);
    expect(find.byKey(const ValueKey('menu-manage')), findsNothing);
    final handover = find.byKey(const ValueKey('menu-terminal-handover'));
    await tester.ensureVisible(handover);
    await tester.tap(handover);
    await tester.pumpAndSettle();
    expect(find.textContaining('ends the Claude Code session'), findsOneWidget);
  });

  testWidgets('menus disable ungranted actions without desktop directions', (
    tester,
  ) async {
    await open(
      tester,
      device: {'organize': false, 'manage': false, 'attachments': false},
      features: {
        for (final key in ['rename', 'archive', 'fork', 'attachments'])
          key: {'available': true},
      },
    );
    InkWell menuInkWell(String id) => tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(ValueKey(id)),
        matching: find.byType(InkWell),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('conversation-controls')));
    await tester.pumpAndSettle();
    for (final id in ['menu-rename', 'menu-archive', 'menu-fork']) {
      expect(menuInkWell(id).onTap, isNull, reason: id);
    }
    expect(find.text('Turn this on in AgentKib on the computer'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-attach')));
    await tester.pumpAndSettle();
    for (final id in ['add-file', 'add-photo', 'add-camera']) {
      expect(menuInkWell(id).onTap, isNull, reason: id);
    }
    expect(menuInkWell('add-history').onTap, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the add menu uses the host file and image capabilities independently',
    (tester) async {
      await open(
        tester,
        features: {
          'attachments': {
            'available': true,
            'attachmentKinds': {'files': true, 'image': false},
          },
        },
      );
      await tester.tap(find.byKey(const ValueKey('composer-attach')));
      await tester.pumpAndSettle();
      InkWell item(String id) => tester.widget<InkWell>(
        find.descendant(
          of: find.byKey(ValueKey(id)),
          matching: find.byType(InkWell),
        ),
      );
      expect(item('add-file').onTap, isNotNull);
      expect(item('add-photo').onTap, isNull);
      expect(item('add-camera').onTap, isNull);
      expect(item('add-plan').onTap, isNull);
      expect(item('add-goal').onTap, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the header, strip and composer fit 320 wide with large text', (
    tester,
  ) async {
    await open(
      tester,
      size: const Size(320, 640),
      textScale: 1.8,
      features: {
        'settings': {'available': true},
      },
      live: LiveState.fromJson({
        ...idleLive(3).json,
        'approvals': [_approval()],
      }),
    );
    expect(tester.takeException(), isNull);
    for (final key in [
      'conversation-controls',
      'composer-attach',
      'composer-send',
    ]) {
      expect(find.byKey(ValueKey(key)).hitTestable(), findsOneWidget);
    }
  });

  test('tool calls are told apart by name and named by their file', () {
    ConversationItem item(String name, String content) =>
        ConversationItem.fromJson(_tool('x', name, content));
    expect(toolKind(item('exec_command', 'ls')), ToolKind.command);
    expect(toolKind(item('Bash', 'ls')), ToolKind.command);
    expect(toolKind(item('apply_patch', '')), ToolKind.fileChange);
    expect(toolKind(item('Edit', '')), ToolKind.fileChange);
    expect(toolKind(item('Read', '')), ToolKind.other);
    expect(
      toolLine(item('Edit', '{"file_path": "lib/main.dart", "old": "a"}')),
      'lib/main.dart',
    );
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));
    expect(toolDuration(en, 6200), '6.2s');
    expect(toolDuration(zh, 72000), '1 分 12 秒');
  });

  testWidgets('a native menu keeps disabled items silent and unselectable', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (anchor) => TextButton(
                onPressed: () => showLiquidGlassMenu<int>(
                  context: anchor,
                  anchorContext: anchor,
                  fitContent: true,
                  items: const [
                    LiquidGlassMenuItem(value: 1, label: 'Open'),
                    LiquidGlassMenuItem(
                      value: 2,
                      label: 'Fork',
                      enabled: false,
                    ),
                    LiquidGlassMenuItem(
                      value: 3,
                      label: 'Take over',
                      enabled: false,
                    ),
                  ],
                ),
                child: const Text('More'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fork'));
    await tester.pumpAndSettle();
    expect(find.text('Fork'), findsOneWidget);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Fork'), findsNothing);
  });
}
