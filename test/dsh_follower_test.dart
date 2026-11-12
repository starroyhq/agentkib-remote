import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/approval_card.dart';
import 'package:agentkib_remote/ui/queue_item_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/ui_harness.dart';

/// The synthetic DeepSeek Harness shapes the client package checks against
/// the host (see packages/agentkib_client/fixtures/manifest.json).
final _dsh = jsonObject(
  jsonDecode(
    File(
      'packages/agentkib_client/fixtures/dsh_follower.json',
    ).readAsStringSync(),
  ),
);
JsonMap _fixture(String name) => jsonObject(_dsh[name]);

final _session = SessionSummary.fromJson({
  'id': 'session-test',
  'workspace_id': 'workspace-test',
  'agent': 'deepseek-harness',
  'title': 'Synthetic DSH conversation',
  'availability': 'readable',
});

LiveState _live(String name) =>
    LiveState.fromJson({..._fixture(name), 'sessionId': 'session-test'});

class _DshClient extends FakeHostClient {
  _DshClient(super.connection);
  final capabilityAgents = <String>[];

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': [_session.json],
    'workspaces': [
      {'id': 'workspace-test', 'name': 'Synthetic'},
    ],
  });

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async {
    capabilityAgents.add(agent);
    return SessionCapabilities.fromJson({
      ..._fixture('capabilities'),
      'sessionId': sessionId,
    });
  }

  @override
  Future<SubagentCatalog> subagents(String sessionId) async =>
      SubagentCatalog.fromJson({
        ..._fixture('subagents'),
        'sessionId': sessionId,
      });
}

void main() {
  late _DshClient client;

  Future<void> open(WidgetTester tester, LiveState live) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) =>
          client = _DshClient(connection)..state = live,
    );
    await host.connect('https://synthetic.example.test');
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((_) => host)],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: ConversationScreen(session: _session),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a connected DeepSeek Harness says where it runs and its host decides the controls',
    (tester) async {
      await open(tester, _live('liveIdle'));
      expect(
        find.text('Running in DeepSeek Harness · Connected'),
        findsOneWidget,
      );
      // Following is not being held elsewhere.
      expect(find.textContaining('In use in'), findsNothing);
      expect(client.capabilityAgents, contains('deepseek-harness'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a DeepSeek Harness session shows its subagents, read-only', (
    tester,
  ) async {
    await open(tester, _live('liveIdle'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('subagents-capsule')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'without a running DeepSeek Harness the phone says how to continue, not that it works',
    (tester) async {
      await open(tester, _live('liveOffline'));
      expect(find.text("DeepSeek Harness isn't connected"), findsOneWidget);
      expect(
        find.text('Open DeepSeek Harness on the computer to continue'),
        findsOneWidget,
      );
      expect(find.text('Working…'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a DeepSeek Harness that AgentKib starts is neither missing nor elsewhere',
    (tester) async {
      await open(tester, _live('liveStartable'));
      expect(find.text("DeepSeek Harness isn't connected"), findsNothing);
      expect(
        find.text('Running in DeepSeek Harness · Connected'),
        findsNothing,
      );
      expect(find.textContaining('In use in'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await open(tester, _live('liveBackgroundRunning'));
      expect(find.text('Working…'), findsOneWidget);
      expect(find.textContaining('In use in'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a DeepSeek Harness version AgentKib cannot start says what to do',
    (tester) async {
      await open(
        tester,
        LiveState.fromJson({
          ..._fixture('liveOffline'),
          'sessionId': 'session-test',
          'reason': 'dsh-version-unsupported',
        }),
      );
      expect(
        find.text(
          'AgentKib cannot start this DeepSeek Harness version yet. '
          'Update AgentKib on the computer, or open DeepSeek Harness to continue',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('DeepSeek Harness approvals and questions can be answered here', () {
    expect(approvalRenderable(Approval.fromJson(_fixture('approval'))), isTrue);
    expect(
      approvalRenderable(Approval.fromJson(_fixture('approvalNativeOnly'))),
      isFalse,
    );
    // DSH offers allow once and decline only.
    expect(
      approvalRenderable(
        Approval.fromJson({
          ..._fixture('approval'),
          'availableDecisions': ['accept', 'decline', 'cancel'],
        }),
      ),
      isFalse,
    );
    expect(
      questionRenderable(UserQuestionRequest.fromJson(_fixture('question'))),
      isTrue,
    );
  });

  testWidgets('a request only DeepSeek Harness can answer says where', (
    tester,
  ) async {
    await pumpComponent(
      tester,
      ApprovalCard(
        approval: Approval.fromJson(_fixture('approvalNativeOnly')),
        decisions: const [],
        supported: false,
        unsupportedText: 'Handle this request in DeepSeek Harness',
      ),
    );
    expect(
      find.text('Handle this request in DeepSeek Harness'),
      findsOneWidget,
    );
    expect(
      find.text('This host does not support this operation'),
      findsNothing,
    );
  });

  testWidgets('only a host that can steer a queued message shows the button', (
    tester,
  ) async {
    var steered = 0;
    await pumpComponent(
      tester,
      Column(
        children: [
          QueueItemRow(
            position: 1,
            text: 'Then run the linter',
            editLabel: 'Edit',
            moveUpLabel: 'Move up',
            removeLabel: 'Remove',
            steerLabel: 'Insert into current turn',
            onSteer: () => steered++,
          ),
          const QueueItemRow(
            position: 2,
            text: 'A queued Codex message',
            editLabel: 'Edit',
            moveUpLabel: 'Move up',
            removeLabel: 'Remove',
          ),
        ],
      ),
    );
    await tester.tap(find.byKey(const ValueKey('queue-steer-1')));
    expect(steered, 1);
    expect(find.byKey(const ValueKey('queue-steer-2')), findsNothing);
  });
}
