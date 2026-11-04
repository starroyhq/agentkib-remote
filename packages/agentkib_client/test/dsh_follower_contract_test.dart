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
    expect(queue.items.single.text, 'Then run the linter');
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
