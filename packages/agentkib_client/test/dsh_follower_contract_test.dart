import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

/// Synthetic DeepSeek Harness follower shapes from the AgentKib host; see
/// `fixtures/manifest.json`.
final dsh = jsonObject(
  jsonDecode(File('fixtures/dsh_follower.json').readAsStringSync()),
);
JsonMap dshFixture(String name) => jsonObject(dsh[name]);

void main() {
  test('a DeepSeek Harness follower reads as following an external turn', () {
    final live = LiveState.fromJson(dshFixture('live'));
    expect(live.executionMode, 'dsh-follower');
    expect(live.followsExternalTurn, isTrue);
    expect(live.stopEnabled, isTrue);
    final offline = LiveState.fromJson(dshFixture('liveOffline'));
    // Without a running DSH nothing follows; the reason says why.
    expect(offline.followsExternalTurn, isFalse);
    expect(offline.reason, 'dsh-runtime-offline');
    expect(
      LiveState.fromJson({
        ...dshFixture('live'),
        'executionMode': 'codex-follower',
      }).followsExternalTurn,
      isTrue,
    );
    expect(
      LiveState.fromJson({
        ...dshFixture('live'),
        'executionMode': 'claude-managed',
      }).followsExternalTurn,
      isFalse,
    );
  });

  test('a DeepSeek Harness that AgentKib starts runs here, not elsewhere', () {
    // No DSH runs yet: the next message starts one, so sending stays open.
    final startable = LiveState.fromJson(dshFixture('liveStartable'));
    expect(startable.executionLocation, isNull);
    expect(startable.status, 'idle');
    expect(startable.reason, isNull);
    expect(startable.sendEnabled, isTrue);
    for (final name in ['liveBackground', 'liveBackgroundRunning']) {
      final background = LiveState.fromJson(dshFixture(name));
      expect(background.executionLocation, 'agentkib', reason: name);
      expect(background.followsExternalTurn, isFalse, reason: name);
    }
    expect(
      LiveState.fromJson(dshFixture('liveBackgroundRunning')).stopEnabled,
      isTrue,
    );
  });

  test('DeepSeek Harness sessions use the managed routes', () async {
    final h = Harness(
      live: dshFixture('live'),
      handler: (request) async => switch (endpoint(request)) {
        'managed/capabilities' => response(dshFixture('capabilities')),
        'managed/queue' => response(dshFixture('queue')),
        _ => response({'accepted': true, 'controlOutcome': 'accepted'}),
      },
    );
    addTearDown(h.client.close);
    final ctx = await h.ready();
    final capabilities = await h.client.sessionCapabilities(
      's1',
      agent: 'deepseek-harness',
    );
    expect(endpoint(h.requests.last), 'managed/capabilities');
    expect(h.requests.last.url.queryParameters, {
      'sessionId': 's1',
      'agent': 'deepseek-harness',
    });
    expect(capabilities.allows('queue-steer'), isTrue);
    expect(capabilities.allows('queue-reorder'), isFalse);
    final queue = await h.client.sessionQueue('s1', agent: 'deepseek-harness');
    expect(endpoint(h.requests.last), 'managed/queue');
    expect(queue.items.map((item) => item.text), [
      'Then run the linter',
      'Compare with this screenshot',
    ]);
    // A message with images waits in DSH like any other; it cannot be edited.
    expect(queue.items.map((item) => item.hasAttachments), [false, true]);
    await h.client.sessionAction(
      'queue-steer',
      ctx,
      agent: 'deepseek-harness',
      parameters: {'queuedSubmissionId': 'q1'},
    );
    expect(endpoint(h.requests.last), 'managed/action');
    expect(
      requestBody(h.requests.last),
      containsPair('operation', 'queue-steer'),
    );
    expect(
      requestBody(h.requests.last),
      containsPair('agent', 'deepseek-harness'),
    );
    expect(
      requestBody(h.requests.last),
      containsPair('queuedSubmissionId', 'q1'),
    );
    // Unknown agents are still refused before anything is sent.
    final sent = h.requests.length;
    await expectLater(
      h.client.sessionAction('queue-steer', ctx, agent: 'antigravity'),
      throwsA(apiError('unsupported_agent', outcome: 'not-dispatched')),
    );
    expect(h.requests.length, sent);
  });

  test(
    'a running DeepSeek Harness session renames and forks; the rest waits',
    () {
      final capabilities = SessionCapabilities.fromJson(
        dshFixture('capabilities'),
      );
      expect(capabilities.allows('rename'), isTrue);
      expect(capabilities.allows('fork'), isTrue);
      expect(capabilities.allows('settings-state'), isTrue);
      // Images go with a queued or steered message while the turn runs.
      expect(capabilities.allows('attachments'), isTrue);
      // A permission preset and the goal change during the turn too.
      expect(capabilities.allows('settings'), isTrue);
      for (final action in ['goal', 'goal-set', 'goal-pause', 'goal-clear']) {
        expect(capabilities.allows(action), isTrue);
      }
      for (final action in ['archive', 'unarchive', 'compact']) {
        expect(capabilities.allows(action), isFalse);
        expect(capabilities.features[action]?.reason, 'session-busy');
      }
    },
  );

  test('a DeepSeek Harness goal is bounded by rounds, not tokens', () async {
    final h = Harness(
      live: dshFixture('liveIdle'),
      handler: (request) async => switch (endpoint(request)) {
        'managed/goals' => response(dshFixture('goal')),
        _ => response({'accepted': true, 'controlOutcome': 'accepted'}),
      },
    );
    addTearDown(h.client.close);
    await h.ready();
    final state = await h.client.sessionGoals('s1', agent: 'deepseek-harness');
    expect(endpoint(h.requests.last), 'managed/goals');
    expect(h.requests.last.url.queryParameters, {
      'sessionId': 's1',
      'agent': 'deepseek-harness',
    });
    expect(state.boundedByRounds, isTrue);
    expect(state.goal?.status, 'blocked');
    expect(state.goal?.rounds?.used, 3);
    expect(state.goal?.rounds?.limit, 256);
    expect(state.goal?.detail, 'Which branch should I release from?');
    expect(state.goal?.tokenBudget, isNull);
    expect(state.actions['pause']?.reason, 'goal-action-unavailable');
    expect(state.actions['resume']?.available, isTrue);
    // A Codex goal still counts tokens.
    expect(
      SessionGoalState.fromJson({
        'available': true,
        'revision': 1,
      }).boundedByRounds,
      isFalse,
    );
  });

  test('DeepSeek Harness permission presets are its execution policy', () {
    final settings = SessionSettings.fromJson(dshFixture('settings'));
    expect(settings.current.policyId, 'workspace-write');
    expect(settings.writable['policy']?.available, isTrue);
    expect(settings.options.policies.map((policy) => policy.id), [
      'read-only',
      'workspace-write',
      'danger-full-access',
    ]);
    expect(
      settings.options.policies.last.name,
      'Full access · no approval prompts',
    );
  });

  test('DeepSeek Harness slash commands come with the capabilities', () {
    final commands = SessionCapabilities.fromJson(
      dshFixture('capabilities'),
    ).commands;
    List<String> names({required bool fullAccess}) => [
      for (final command in dshMenuCommands(commands, fullAccess: fullAccess))
        command.name,
    ];
    // `/export` works only in DSH's window; `/goal` and `/permission` need
    // full access.
    expect(names(fullAccess: false), ['compact', 'plan']);
    expect(names(fullAccess: true), ['compact', 'goal', 'permission', 'plan']);
    final goal = dshMenuCommands(commands, fullAccess: true)[1];
    expect(goal.description, 'Set or view the goal for a long-running task');
    expect(
      goal.argumentHint,
      '[<objective>|clear|edit <objective>|pause|resume]',
    );
  });

  test('a DeepSeek Harness session lists its subagents', () async {
    final h = Harness(
      live: dshFixture('liveIdle'),
      handler: (request) async => switch (endpoint(request)) {
        'subagents' => response(dshFixture('subagents')),
        _ => response({'accepted': true, 'controlOutcome': 'accepted'}),
      },
    );
    addTearDown(h.client.close);
    await h.ready();
    final catalog = await h.client.subagents('s1');
    expect(catalog.agents.map((agent) => agent.agent).toSet(), {
      'deepseek-harness',
    });
    expect(catalog.agents.map((agent) => [agent.name, agent.status]), [
      ['Explore the repo', 'completed'],
      ['Run the tests', 'stopped'],
    ]);
    expect(catalog.agents.every((agent) => agent.readable), isTrue);
  });

  test('a compacting DeepSeek Harness session takes no message', () {
    final live = LiveState.fromJson(dshFixture('liveCompacting'));
    expect(live.activity, 'compacting');
    expect(live.sendEnabled, isFalse);
    expect(live.reason, 'session-compacting');
    expect(LiveState.fromJson(dshFixture('liveIdle')).activity, isNull);
  });

  test(
    'DeepSeek Harness models come from the managed settings route',
    () async {
      final h = Harness(
        live: dshFixture('liveIdle'),
        handler: (request) async => switch (endpoint(request)) {
          'managed/settings' => response(dshFixture('settings')),
          _ => response({'accepted': true, 'controlOutcome': 'accepted'}),
        },
      );
      addTearDown(h.client.close);
      await h.ready();
      final settings = await h.client.sessionSettings(
        's1',
        agent: 'deepseek-harness',
      );
      expect(endpoint(h.requests.last), 'managed/settings');
      expect(h.requests.last.url.queryParameters, {
        'sessionId': 's1',
        'agent': 'deepseek-harness',
      });
      expect(settings.current.modelId, 'deepseek/deepseek-chat');
      expect(settings.current.effort, 'low');
      // A provider name with a slash stays one encoded picker ID.
      expect(settings.options.models.map((model) => model.id), [
        'deepseek/deepseek-chat',
        'mock%2Flocal/m-1',
      ]);
      expect(settings.writable['model']?.available, isTrue);
      expect(settings.writable['mode']?.available, isFalse);
    },
  );

  test('a new DeepSeek Harness session says why it cannot start', () async {
    final h = Harness(
      live: dshFixture('liveIdle'),
      handler: (request) async => switch (endpoint(request)) {
        'managed/options' => response(dshFixture('createOptionsAmbiguous')),
        _ => response({'accepted': true, 'controlOutcome': 'accepted'}),
      },
    );
    addTearDown(h.client.close);
    await h.ready();
    final options = await h.client.managedOptions(agent: 'deepseek-harness');
    expect(endpoint(h.requests.last), 'managed/options');
    expect(h.requests.last.url.queryParameters, {'agent': 'deepseek-harness'});
    expect(options.available, isFalse);
    expect(options.reason, 'dsh-create-ambiguous');
    expect(options.workspaces.single.id, 'w1');
    final ready = ManagedOptions.fromJson(dshFixture('createOptions'));
    expect(ready.available, isTrue);
    // Nothing to choose beyond the workspace.
    expect(ready.models, isEmpty);
    expect(ready.permissionModes, isEmpty);
  });

  test('a queue-steer awaiting its receipt survives storage', () {
    final control = PendingControl.fromJson({
      'requestId': '00000000-0000-4000-8000-000000000001',
      'kind': 'queue-steer',
      'sessionId': 's1',
    });
    expect(control.kind, 'queue-steer');
  });

  test('every agent the client controls can be kept as a pending control', () {
    // A name the store rejects would make every later read throw and block
    // all controls on that computer, as a DeepSeek Harness steer once did.
    for (final agent in AgentKibClient.controlledAgents) {
      final control = PendingControl.fromJson(
        PendingControl(
          requestId: '00000000-0000-4000-8000-000000000001',
          kind: 'steer',
          sessionId: 's1',
          agent: agent,
        ).toJson(),
      );
      expect(control.agent, agent);
    }
  });

  test('a DeepSeek Harness steer leaves the next control possible', () async {
    final pending = MemoryPendingControlStore();
    final h = Harness(
      live: dshFixture('live'),
      pending: pending,
      handler: (request) async => response({
        'accepted': true,
        'controlOutcome': 'accepted',
        'live': dshFixture('live'),
      }),
    );
    addTearDown(h.client.close);
    final ctx = await h.ready();
    final result = await h.client.sessionAction(
      'steer',
      ctx,
      agent: 'deepseek-harness',
      parameters: {'text': 'then the linter', 'turnId': 'dsh-turn-3'},
    );
    expect(result.accepted, isTrue);
    // The accepted request is no longer pending, and reading the store works.
    expect(await h.client.pendingControls(), isEmpty);
  });

  test('DeepSeek Harness approvals and questions parse', () {
    final approval = Approval.fromJson(dshFixture('approval'));
    expect(approval.method, 'dsh/approval');
    expect(approval.toolName, 'bash');
    expect(approval.availableDecisions, ['accept', 'decline']);
    final nativeOnly = Approval.fromJson(dshFixture('approvalNativeOnly'));
    expect(nativeOnly.supported, isFalse);
    expect(nativeOnly.unsupportedReason, 'dsh-handle-in-native-ui');
    final question = UserQuestionRequest.fromJson(dshFixture('question'));
    expect(question.method, 'dsh/question');
    expect(question.questions.single.options.map((o) => o.label), [
      'main',
      'release',
    ]);
    expect(question.questions.single.allowCustom, isTrue);
  });
}
