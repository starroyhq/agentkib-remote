import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  test('reads workspace-specific creation options from the host', () async {
    const workspace = 'fixture/workspace + two';
    final host = Harness(
      handler: (request) async {
        expect(endpoint(request), 'managed/options');
        expect(request.method, 'GET');
        return response({
          'available': true,
          'provider': {
            'create': {
              'mode': 'empty',
              'catalogScope': 'workspace',
              'attachments': true,
              'permissionPicker': true,
            },
          },
          'workspaces': [
            {'id': workspace, 'name': 'Synthetic workspace'},
          ],
          if (request.url.queryParameters['workspaceId'] == workspace)
            'policies': [
              {'id': 'fixture-policy', 'name': 'Workspace permission'},
            ],
        });
      },
    );
    addTearDown(host.client.closeAndWait);
    await host.client.connect();

    final catalog = await host.client.managedOptions(agent: 'deepseek-harness');
    expect(host.requests.last.url.queryParameters, {
      'agent': 'deepseek-harness',
    });
    expect(catalog.create?.workspaceScoped, isTrue);
    expect(catalog.create?.withFirstMessage, isFalse);
    expect(catalog.create?.attachments, isTrue);
    expect(catalog.create?.permissionPicker, isTrue);
    expect(catalog.policies, isEmpty);

    final options = await host.client.managedOptions(
      agent: 'deepseek-harness',
      workspaceId: workspace,
    );
    expect(host.requests.last.url.queryParameters, {
      'agent': 'deepseek-harness',
      'workspaceId': workspace,
    });
    expect(options.workspaces.single.id, workspace);
    expect(options.policies.single.id, 'fixture-policy');
    expect(options.permissionModes, isEmpty);
  });

  test('creation sends either a policy or a native permission mode', () async {
    final host = Harness(
      handler: (request) async {
        expect(endpoint(request), 'managed/create');
        expect(request.method, 'POST');
        final body = requestBody(request);
        return response({
          'accepted': true,
          'completed': true,
          'controlOutcome': 'accepted',
          'sessionId': 'fixture-session',
          if (body['policyId'] case final String policyId) 'policyId': policyId,
        });
      },
    );
    addTearDown(host.client.closeAndWait);
    await host.client.connect();

    final policy = await host.client.managedAction(
      'create',
      agent: 'deepseek-harness',
      workspaceId: 'fixture-workspace',
      policyId: 'fixture-policy',
    );
    final policyRequest = requestBody(host.requests.last);
    expect(policyRequest, containsPair('workspaceId', 'fixture-workspace'));
    expect(policyRequest, containsPair('agent', 'deepseek-harness'));
    expect(policyRequest, containsPair('policyId', 'fixture-policy'));
    expect(policyRequest, isNot(contains('permissionMode')));
    expect(policyRequest, isNot(contains('prompt')));
    expect(policy.policyId, 'fixture-policy');

    final mode = await host.client.managedAction(
      'create',
      agent: 'antigravity',
      workspaceId: 'fixture-workspace',
      permissionMode: 'plan',
      prompt: 'Synthetic first message',
    );
    final modeRequest = requestBody(host.requests.last);
    expect(modeRequest, containsPair('workspaceId', 'fixture-workspace'));
    expect(modeRequest, containsPair('agent', 'antigravity'));
    expect(modeRequest, containsPair('permissionMode', 'plan'));
    expect(modeRequest, containsPair('prompt', 'Synthetic first message'));
    expect(modeRequest, isNot(contains('policyId')));
    expect(mode.policyId, isNull);
  });

  test('attachment capability uses per-kind grants when reported', () async {
    JsonMap? projection;
    final host = Harness(
      handler: (request) async {
        expect(endpoint(request), 'managed/capabilities');
        expect(request.url.queryParameters, {
          'sessionId': 'fixture-session',
          'agent': 'deepseek-harness',
        });
        return response({
          'sessionId': 'fixture-session',
          'features': {'attachments': ?projection},
        });
      },
    );
    addTearDown(host.client.closeAndWait);
    await host.client.connect();

    for (final (wire, images, files) in const <(JsonMap?, bool, bool)>[
      (null, false, false),
      ({'available': true}, true, true),
      ({'available': false}, false, false),
      (
        {
          'available': true,
          'attachmentKinds': {'image': false, 'files': true},
        },
        false,
        true,
      ),
      (
        {
          'available': true,
          'attachmentKinds': {'image': true, 'files': false},
        },
        true,
        false,
      ),
      (
        {
          'available': false,
          'attachmentKinds': {'image': true, 'files': true},
        },
        false,
        false,
      ),
    ]) {
      projection = wire;
      final caps = await host.client.sessionCapabilities(
        'fixture-session',
        agent: 'deepseek-harness',
      );
      final attachments = caps.features['attachments'];
      expect(
        attachments?.allowsImageAttachment ?? false,
        images,
        reason: '$wire',
      );
      expect(
        attachments?.allowsFileAttachment ?? false,
        files,
        reason: '$wire',
      );
    }
  });
}
