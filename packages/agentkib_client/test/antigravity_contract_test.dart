import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

/// Synthetic Antigravity shapes from the AgentKib host (its CLI's `agy acp`);
/// see `fixtures/manifest.json`.
final antigravity = jsonObject(
  jsonDecode(File('fixtures/antigravity.json').readAsStringSync()),
);
JsonMap antigravityFixture(String name) => jsonObject(antigravity[name]);

void main() {
  test('an Antigravity session is controlled by AgentKib over ACP', () {
    expect(AgentKibClient.controlledAgents, contains('antigravity'));
    final idle = LiveState.fromJson(antigravityFixture('live'));
    expect(idle.executionMode, 'acp-managed');
    expect(idle.sendEnabled, isTrue);
    expect(idle.stopEnabled, isFalse);
    // A turn Antigravity could not run leaves its reason; sending stays open.
    final failed = LiveState.fromJson(antigravityFixture('liveFailed'));
    expect(failed.reason, 'antigravity-usage-limited');
    expect(failed.sendEnabled, isTrue);
    final capabilities = SessionCapabilities.fromJson(
      antigravityFixture('capabilities'),
    );
    expect(capabilities.allows('send'), isTrue);
    expect(capabilities.allows('settings-state'), isTrue);
    expect(capabilities.allows('settings'), isTrue);
    expect(capabilities.allows('answer'), isFalse);
  });

  test('a new Antigravity session carries its first message', () async {
    final h = Harness(
      live: antigravityFixture('live'),
      handler: (request) async => switch (endpoint(request)) {
        'managed/options' => response(antigravityFixture('createOptions')),
        'managed/create' => response(antigravityFixture('createResult')),
        _ => response({'accepted': true, 'controlOutcome': 'accepted'}),
      },
    );
    addTearDown(h.client.close);
    await h.ready();
    final options = await h.client.managedOptions(agent: 'antigravity');
    expect(h.requests.last.url.queryParameters, {'agent': 'antigravity'});
    expect(options.permissionModes.map((mode) => mode.id), [
      'default',
      'accept-edits',
      'auto',
      'plan',
    ]);
    expect(options.models.first.efforts, ['low', 'medium', 'high']);
    // Without its first message nothing is sent.
    final before = h.requests.length;
    expect(
      () => h.client.managedAction(
        'create',
        agent: 'antigravity',
        workspaceId: 'w1',
      ),
      throwsA(apiError('missing_prompt', outcome: 'not-dispatched')),
    );
    expect(h.requests.length, before);
    final result = await h.client.managedAction(
      'create',
      agent: 'antigravity',
      workspaceId: 'w1',
      model: 'gemini-3.8-flash',
      effort: 'low',
      permissionMode: 'accept-edits',
      prompt: 'Fix the build',
    );
    expect(endpoint(h.requests.last), 'managed/create');
    final body = requestBody(h.requests.last);
    expect(body, containsPair('agent', 'antigravity'));
    expect(body, containsPair('prompt', 'Fix the build'));
    expect(body, containsPair('effort', 'low'));
    expect(body, containsPair('permissionMode', 'accept-edits'));
    expect(result.sessionId, 's1');
  });
}
