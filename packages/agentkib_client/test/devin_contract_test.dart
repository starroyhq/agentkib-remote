import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

/// Synthetic Devin shapes from the AgentKib host (each turn runs as
/// `devin -p`); see `fixtures/manifest.json`.
final devin = jsonObject(
  jsonDecode(File('fixtures/devin.json').readAsStringSync()),
);
JsonMap devinFixture(String name) => jsonObject(devin[name]);

void main() {
  test('a Devin session is run by AgentKib, never followed', () {
    final idle = LiveState.fromJson(devinFixture('live'));
    expect(idle.executionMode, 'devin-print');
    expect(idle.followsExternalTurn, isFalse);
    expect(idle.sendEnabled, isTrue);
    expect(idle.stopEnabled, isFalse);
    final running = LiveState.fromJson(devinFixture('liveRunning'));
    expect(running.sendEnabled, isFalse);
    expect(running.stopEnabled, isTrue);
    // A turn Devin refused to run leaves its reason; sending stays open.
    final refused = LiveState.fromJson(devinFixture('liveUntrusted'));
    expect(refused.reason, 'devin-workspace-untrusted');
    expect(refused.sendEnabled, isTrue);
  });

  test("a Devin session's subagents read like any other agent's", () {
    final catalog = SubagentCatalog.fromJson(devinFixture('subagents'));
    final agent = catalog.agents.single;
    expect(agent.agent, 'devin');
    expect(agent.name, 'Find where the config is read');
    // Devin does not record whether a subagent still runs.
    expect(agent.status, 'unknown');
    expect(agent.readable, isTrue);
  });

  test('Devin offers sending, stopping and settings, nothing mid-turn', () {
    final capabilities = SessionCapabilities.fromJson(
      devinFixture('capabilities'),
    );
    expect(capabilities.allows('send'), isTrue);
    expect(capabilities.allows('settings-state'), isTrue);
    expect(capabilities.allows('settings'), isTrue);
    expect(capabilities.allows('approve'), isFalse);
    expect(capabilities.allows('answer'), isFalse);
  });

  test('a new Devin session carries its first message', () async {
    final h = Harness(
      live: devinFixture('live'),
      handler: (request) async => switch (endpoint(request)) {
        'managed/options' => response(devinFixture('createOptions')),
        'managed/create' => response(devinFixture('createResult')),
        _ => response({'accepted': true, 'controlOutcome': 'accepted'}),
      },
    );
    addTearDown(h.client.close);
    await h.ready();
    final options = await h.client.managedOptions(agent: 'devin');
    expect(h.requests.last.url.queryParameters, {'agent': 'devin'});
    expect(options.permissionModes.map((mode) => mode.id), [
      'auto',
      'accept-edits',
      'smart',
      'dangerous',
    ]);
    expect(options.models.map((model) => model.id), [
      'swe-2',
      'claude-opus-5.5',
    ]);
    // Without its first message nothing is sent: Devin cannot start empty.
    final before = h.requests.length;
    expect(
      () => h.client.managedAction('create', agent: 'devin', workspaceId: 'w1'),
      throwsA(apiError('missing_prompt', outcome: 'not-dispatched')),
    );
    expect(h.requests.length, before);
    final result = await h.client.managedAction(
      'create',
      agent: 'devin',
      workspaceId: 'w1',
      model: 'swe-2',
      permissionMode: 'accept-edits',
      prompt: 'Fix the build',
    );
    expect(endpoint(h.requests.last), 'managed/create');
    final body = requestBody(h.requests.last);
    expect(body, containsPair('agent', 'devin'));
    expect(body, containsPair('prompt', 'Fix the build'));
    expect(body, containsPair('permissionMode', 'accept-edits'));
    expect(body, containsPair('model', 'swe-2'));
    expect(result.sessionId, 's1');
  });

  test('Devin settings read and change through the managed routes', () async {
    final h = Harness(
      live: devinFixture('live'),
      handler: (request) async => switch (endpoint(request)) {
        'managed/settings' => response(devinFixture('settings')),
        _ => response({'accepted': true, 'controlOutcome': 'accepted'}),
      },
    );
    addTearDown(h.client.close);
    final ctx = await h.ready();
    final settings = await h.client.sessionSettings('s1', agent: 'devin');
    expect(endpoint(h.requests.last), 'managed/settings');
    expect(h.requests.last.url.queryParameters, {
      'sessionId': 's1',
      'agent': 'devin',
    });
    expect(settings.current.modelId, 'swe-2');
    expect(settings.current.permissionMode, 'accept-edits');
    expect(settings.writable['permissionMode']?.available, isTrue);
    expect(settings.writable['effort']?.available, isFalse);
    await h.client.sessionAction(
      'settings',
      ctx,
      agent: 'devin',
      parameters: {'permissionMode': 'auto'},
    );
    expect(endpoint(h.requests.last), 'managed/action');
    final body = requestBody(h.requests.last);
    expect(body, containsPair('operation', 'settings'));
    expect(body, containsPair('agent', 'devin'));
    expect(body, containsPair('permissionMode', 'auto'));
  });
}
