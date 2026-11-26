import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  test('every session action is a kind a pending record may carry', () {
    for (final action in AgentKibClient.sessionActions) {
      final restored = PendingControl.fromJson(
        PendingControl(
          requestId: '6a44f107-15e7-41ab-a66d-f85bd9a84ace',
          kind: action,
          sessionId: 's1',
        ).toJson(),
      );
      expect(restored.kind, action);
    }
  });

  for (final agent in ['codex', 'claude-code']) {
    test('$agent delete posts its context to managed/action', () async {
      final h = Harness();
      addTearDown(h.client.close);
      final access = await h.client.connect();

      final result = await h.client.runSessionManagement(
        's1',
        agent: agent,
        action: 'delete',
      );

      final request = h.requests.last;
      expect(result.accepted, isTrue);
      expect(request.method, 'POST');
      expect(endpoint(request), 'managed/action');
      expect(result.requestId, isNotEmpty);
      expect(requestBody(request), {
        'sessionId': 's1',
        'bootId': access.bootId,
        'expectedRevision': fixture('live')['revision'],
        'requestId': result.requestId,
        'operation': 'delete',
        'agent': agent,
      });
    });
  }

  test('a failed delete keeps its pending entry and is not resent', () async {
    final h = Harness(
      handler: (request) async => endpoint(request) == 'managed/action'
          ? response({'code': 'delete_failed'}, status: 500)
          : response({'accepted': true}),
    );
    addTearDown(h.client.close);
    final ctx = await h.ready();
    await expectLater(
      h.client.sessionAction('delete', ctx),
      throwsA(apiError('delete_failed', outcome: 'unknown')),
    );
    // An uncertain outcome stays pending for reconcile and is never replayed.
    expect(await h.client.pendingControls(), hasLength(1));
    expect(
      h.requests.where((r) => endpoint(r) == 'managed/action'),
      hasLength(1),
    );
  });

  test(
    'sessionManagementFeatures returns only host-named management actions',
    () async {
      final h = Harness(
        handler: (request) async => endpoint(request).endsWith('capabilities')
            ? response(fixture('capabilities'))
            : response({'accepted': true}),
      );
      addTearDown(h.client.close);
      await h.client.connect();
      final features = await h.client.sessionManagementFeatures('s1');
      expect(features.keys.toSet(), {
        'rename',
        'archive',
        'unarchive',
        'delete',
      });
      expect(features['delete']!.available, isTrue);
      expect(features['unarchive']!.available, isFalse);
      expect(features['unarchive']!.reason, 'not_archived');
      expect(features.containsKey('send'), isFalse);
      expect(features.containsKey('fork'), isFalse);
    },
  );

  test('runSessionManagement refuses when access is not approved', () async {
    final h = Harness(access: {...fixture('access'), 'status': 'pending'});
    addTearDown(h.client.close);
    await h.client.connect();
    await expectLater(
      h.client.runSessionManagement('s1', agent: 'codex', action: 'delete'),
      throwsA(apiError('access_ended', outcome: 'not-dispatched')),
    );
  });

  test(
    'runSessionManagement reads live then dispatches at that revision',
    () async {
      final h = Harness();
      addTearDown(h.client.close);
      await h.client.connect();
      await h.client.runSessionManagement(
        's1',
        agent: 'codex',
        action: 'rename',
        name: 'Renamed',
      );
      expect(endpoint(h.requests.last), 'codex/rename');
      final body = requestBody(h.requests.last);
      expect(body['name'], 'Renamed');
      expect(body['sessionId'], 's1');
      expect(body['expectedRevision'], 7);
    },
  );
}
