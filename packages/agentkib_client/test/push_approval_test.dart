import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

// Synthetic data following AgentKib #347's notification and receipt contract.
const _device = '0123456789abcdef0123456789abcdef';
const _id = '00000000-0000-8000-8000-000000000001';
const _account = 'owner-fixture';
const _token = 'm7vv8x4w.ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopq';
const _receiptPath = 'requests/$_id';
final _now = DateTime.utc(2026, 11, 25);

final _connection = HostConnection.https(
  Uri.parse('https://$_device.control.remote.agentkib.com'),
);

JsonMap _payload({Object id = 12, DateTime? expiresAt}) => {
  'device': _device,
  'ref': _device,
  'deliveryId': 'synthetic-delivery',
  'sessionId': 's1',
  'turnId': 'turn-1',
  'approvalId': id,
  'interactionRuntimeBootId': 'runtime-fixture',
  'expectedRevision': 7,
  'requestId': _id,
  'bootId': 'boot-fixture',
  'interactionDecisionId': 'decision-fixture',
  'pushActionToken': _token,
  'expiresAt': (expiresAt ?? _now.add(const Duration(minutes: 1)))
      .millisecondsSinceEpoch,
};

JsonMap _access({bool approve = true, int? version = 1, bool bound = true}) => {
  ...fixture('access'),
  'device': {...jsonObject(fixture('access')['device']), 'approve': approve},
  'accountLogin': {
    'required': true,
    'proofVersion': 1,
    'deviceId': _device,
    'challenge': 'synthetic00000000000000000000000',
    'bound': bound,
    if (bound) 'accountId': _account,
  },
  'push': {
    'version': 1,
    'subscribed': true,
    'alerts': true,
    'approvalActionsVersion': ?version,
  },
};

const _absent = {'found': false, 'requestId': _id};
const _accepted = {
  'found': true,
  'requestId': _id,
  'operation': 'approve',
  'sessionId': 's1',
  'turnId': 'turn-1',
  'runtimeBootId': 'runtime-fixture',
  'status': 'accepted',
};

void main() {
  test('decodes the selected binding without coercing the native ID', () {
    for (final nativeId in <Object>[12, '12']) {
      final action = PushApprovalAction.tryParse(_payload(id: nativeId))!;
      expect(action.approvalId, nativeId);
      expect(action.deliveryId, 'synthetic-delivery');
    }
    for (final (key, value) in <(String, Object?)>[
      ('device', 'https://untrusted.invalid'),
      ('approvalId', true),
      ('approvalId', -9223372036854775808),
      ('expectedRevision', -1),
      ('requestId', 'native-id-instead-of-receipt-id'),
      ('pushActionToken', 'invalid'),
      ('expiresAt', '0'),
    ]) {
      expect(PushApprovalAction.tryParse({..._payload(), key: value}), isNull);
    }
  });

  test(
    'the backgrounded client sends once, then only reads the receipt',
    () async {
      final requests = <http.Request>[];
      var posted = false;
      Future<http.Response> respond(http.Request request) async {
        requests.add(request);
        return switch (endpoint(request)) {
          'access' => response(_access()),
          _receiptPath => response(posted ? _accepted : _absent),
          'approve' => () {
            posted = true;
            return response({'accepted': true});
          }(),
          _ => throw StateError('Unexpected request'),
        };
      }

      final client = AgentKibClient(
        connection: _connection,
        now: () => _now,
        httpClient: MockClient(respond),
        publicHttpClientFactory: () => MockClient(respond),
        enableDirectConnections: true,
      );
      addTearDown(client.closeAndWait);
      client.setForeground(false);
      final action = PushApprovalAction.tryParse(_payload())!;
      final result = await client.approvePushAction(
        action,
        accountId: _account,
      );
      expect((result.accepted, result.requestId), (true, _id));
      final expired = PushApprovalAction.tryParse(_payload(expiresAt: _now))!;
      final again = await client.approvePushAction(
        expired,
        accountId: _account,
      );
      expect(
        (again.accepted, again.reconciled, again.requestId),
        (true, true, _id),
      );
      expect(requests.map(endpoint), [
        'access',
        _receiptPath,
        'approve',
        'access',
        _receiptPath,
      ]);
      expect(requests[2].headers['x-agentkib-protocol'], '2');
      expect(requests[2].headers['x-csrf-token'], 'synthetic-csrf');
      expect(requestBody(requests[2]), {
        'sessionId': 's1',
        'turnId': 'turn-1',
        'approvalId': 12,
        'interactionRuntimeBootId': 'runtime-fixture',
        'expectedRevision': 7,
        'requestId': _id,
        'bootId': 'boot-fixture',
        'interactionDecisionId': 'decision-fixture',
        'pushActionToken': _token,
      });
    },
  );

  test(
    'a rate-limited computer does not dispatch a lock-screen approval',
    () async {
      final backoff = HostRequestBackoff();
      final active = AgentKibClient(
        connection: _connection,
        requestBackoff: backoff,
        httpClient: MockClient(
          (_) async => http.Response(
            '{"code":"rate_limited"}',
            429,
            headers: {'Retry-After': '30'},
          ),
        ),
      );
      addTearDown(active.closeAndWait);
      await expectLater(active.connect(), throwsA(apiError('rate_limited')));

      var requests = 0;
      final detached = AgentKibClient(
        connection: _connection,
        requestBackoff: backoff,
        now: () => _now,
        httpClient: MockClient((_) async {
          requests++;
          return response(_access());
        }),
      );
      addTearDown(detached.closeAndWait);
      await expectLater(
        detached.approvePushAction(
          PushApprovalAction.tryParse(_payload())!,
          accountId: _account,
        ),
        throwsA(apiError('request_budget_paused', outcome: 'not-dispatched')),
      );
      expect(requests, 0);
    },
  );

  test(
    'an unknown result survives restart and only the receipt is retried',
    () async {
      final pending = MemoryPendingControlStore();
      final action = PushApprovalAction.tryParse(_payload())!;
      var confirmed = false;
      AgentKibClient makeClient(bool mayPost) => AgentKibClient(
        connection: _connection,
        pendingStore: pending,
        now: () => _now,
        httpClient: MockClient(
          (request) async => switch (endpoint(request)) {
            'access' => response(_access()),
            _receiptPath => response(confirmed ? _accepted : _absent),
            'approve' when mayPost => response({
              'code': 'duplicate_request',
              'controlOutcome': 'not-dispatched',
            }, status: 409),
            _ => throw StateError('Unexpected request'),
          },
        ),
      );
      final first = makeClient(true);
      addTearDown(first.closeAndWait);
      await expectLater(
        first.approvePushAction(action, accountId: _account),
        throwsA(apiError('duplicate_request', outcome: 'unknown')),
      );
      final entries = await first.pendingControls();
      expect(entries.single.toJson(), {
        'requestId': _id,
        'kind': 'approve',
        'sessionId': 's1',
      });
      final restarted = makeClient(false);
      addTearDown(restarted.closeAndWait);
      await expectLater(
        restarted.approvePushAction(action, accountId: _account),
        throwsA(apiError('control_outcome_unconfirmed', outcome: 'unknown')),
      );
      confirmed = true;
      final result = await restarted.approvePushAction(
        action,
        accountId: _account,
      );
      expect((result.accepted, result.reconciled), (true, true));
      expect(await restarted.pendingControls(), isEmpty);
    },
  );

  for (final pushFirst in [true, false]) {
    test(
      'one approval is submitted once across ${pushFirst ? 'lock screen then conversation' : 'conversation then lock screen'}',
      () async {
        const foregroundId = '00000000-0000-4000-8000-000000000001';
        final originalId = pushFirst ? _id : foregroundId;
        final approval = jsonObject(
          (fixture('live')['approvals'] as List).single,
        );
        var confirmed = false;
        final receiptReads = <String>[];
        final host = Harness(
          connection: _connection,
          access: {
            ..._access(),
            'pendingInteractions': {'version': 1},
          },
          live: {
            ...fixture('live'),
            'runtimeBootId': 'runtime-fixture',
            'approvals': [
              approval,
              {...approval, 'requestId': '12'},
            ],
            'pendingInteractions': [
              for (final id in <Object>[12, '12'])
                {
                  'version': 1,
                  'kind': 'approval',
                  'binding': {
                    'sessionId': 's1',
                    'runtimeBootId': 'runtime-fixture',
                    'turnId': 'turn-1',
                    'requestId': id,
                    'revision': 7,
                  },
                  'decisions': [
                    {
                      'id': 'decision-fixture',
                      'kind': 'deny',
                      'scope': 'once',
                      'available': true,
                    },
                  ],
                },
            ],
          },
          handler: (request) async {
            final path = endpoint(request);
            if (path.startsWith('requests/')) {
              final id = path.split('/').last;
              receiptReads.add(id);
              return response(
                confirmed && id == originalId
                    ? {..._accepted, 'requestId': id}
                    : {'found': false, 'requestId': id},
              );
            }
            if (path != 'approve') throw StateError('Unexpected request');
            if (requestBody(request)['requestId'] == originalId) {
              return response({
                'code': 'outcome_unknown',
                'controlOutcome': 'unknown',
              }, status: 502);
            }
            return response({'accepted': true});
          },
        );
        addTearDown(host.client.closeAndWait);
        final context = await host.ready();
        final live = await host.client.live('s1');
        final action = PushApprovalAction.tryParse(
          _payload(expiresAt: DateTime.utc(2100)),
        )!;
        Future<ControlResult> lockScreen() =>
            host.client.approvePushAction(action, accountId: _account);
        Future<ControlResult> conversation([Object id = 12]) =>
            host.client.approveInteraction(
              context,
              approval: live.approvals.singleWhere(
                (entry) => entry.requestId == id,
              ),
              interactionDecision: live
                  .interactionFor(InteractionKind.approval, id, 'turn-1')!
                  .decisions
                  .single,
            );
        Future<ControlResult> original() =>
            pushFirst ? lockScreen() : conversation();
        Future<ControlResult> duplicate() =>
            pushFirst ? conversation() : lockScreen();

        await expectLater(
          original(),
          throwsA(apiError('outcome_unknown', outcome: 'unknown')),
        );
        await expectLater(
          duplicate(),
          throwsA(
            apiError('control_outcome_unconfirmed', outcome: 'not-dispatched'),
          ),
        );
        final posts = host.requests.where(
          (request) => endpoint(request) == 'approve',
        );
        expect(posts.map((request) => requestBody(request)['requestId']), [
          originalId,
        ]);
        expect(
          (await host.client.pendingControls()).single.requestId,
          originalId,
        );

        // The string ID belongs to a different native approval in this turn.
        expect((await conversation('12')).accepted, isTrue);
        expect(posts.map((request) => requestBody(request)['approvalId']), [
          12,
          '12',
        ]);
        confirmed = true;
        receiptReads.clear();
        expect(await host.client.reconcilePending(), isEmpty);
        expect(receiptReads, [originalId]);
        await expectLater(
          duplicate(),
          throwsA(
            apiError(
              'interaction_already_submitted',
              outcome: 'not-dispatched',
            ),
          ),
        );
        expect(posts, hasLength(2));
      },
    );
  }

  test('fresh access blocks old, unbound or revoked pairings', () async {
    for (final (freshAccess, account, error) in [
      (_access(version: null), _account, 'push_action_unavailable'),
      (_access(approve: false), _account, 'permission_denied'),
      (_access(bound: false), _account, 'push_action_unavailable'),
      (_access(), 'other-account', 'push_action_unavailable'),
    ]) {
      var access = _access();
      final requests = <String>[];
      final client = AgentKibClient(
        connection: _connection,
        now: () => _now,
        httpClient: MockClient((request) async {
          final path = endpoint(request);
          requests.add(path);
          if (path != 'access') throw StateError('Unexpected request');
          return response(access);
        }),
      );
      addTearDown(client.closeAndWait);
      await client.connect();
      access = freshAccess;
      final action = PushApprovalAction.tryParse(_payload())!;
      await expectLater(
        client.approvePushAction(action, accountId: account),
        throwsA(apiError(error, outcome: 'not-dispatched')),
      );
      expect(requests, ['access', 'access']);
    }
  });

  test('expiry, host restart and account changes preclude dispatch', () async {
    for (final scenario in ['expiry', 'restart', 'account']) {
      var current = true;
      final requests = <String>[];
      final client = AgentKibClient(
        connection: _connection,
        now: () => _now,
        httpClient: MockClient((request) async {
          final path = endpoint(request);
          requests.add(path);
          if (path == 'access') {
            return response({
              ..._access(),
              if (scenario == 'restart') 'bootId': 'new-boot',
            });
          }
          if (path == _receiptPath) {
            if (scenario == 'account') current = false;
            return response(_absent);
          }
          throw StateError('Unexpected request');
        }),
      );
      addTearDown(client.closeAndWait);
      final action = PushApprovalAction.tryParse(
        _payload(expiresAt: scenario == 'expiry' ? _now : null),
      )!;
      await expectLater(
        client.approvePushAction(
          action,
          accountId: _account,
          isCurrent: () => current,
        ),
        throwsA(
          apiError(
            scenario == 'account' ? 'control_not_ready' : 'interaction_expired',
            outcome: 'not-dispatched',
          ),
        ),
      );
      expect(requests, ['access', _receiptPath]);
    }
  });
}
