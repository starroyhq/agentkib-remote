import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

JsonMap terminalLive({
  String? turnId,
  Object? remoteAvailable = true,
  String mode = 'claude-follower',
}) => {
  ...fixture('live'),
  'executionMode': mode,
  'executionLocation': 'terminal',
  'turnId': turnId,
  'terminalHandover': {'remoteAvailable': remoteAvailable},
};

Future<ControlResult> handover(AgentKibClient client, ControlContext context) =>
    client.sessionAction(
      'handover-terminal',
      context,
      agent: 'claude-code',
      parameters: {'handoffConfirmed': true},
    );

void main() {
  test(
    'only a live terminal with the explicit remote capability is allowed',
    () {
      expect(
        LiveState.fromJson(fixture('live')).remoteTerminalHandoverAvailable,
        false,
      );
      expect(
        LiveState.fromJson(terminalLive()).remoteTerminalHandoverAvailable,
        true,
      );
      for (final flag in [null, 'true', false]) {
        final live = LiveState.fromJson(terminalLive(remoteAvailable: flag));
        expect(live.isTerminalClaude, true);
        expect(live.remoteTerminalHandoverAvailable, false);
      }
      final managed = LiveState.fromJson(terminalLive(mode: 'claude-managed'));
      expect(managed.isTerminalClaude, false);
      expect(managed.remoteTerminalHandoverAvailable, false);
    },
  );

  for (final turn in ['terminal-turn', null]) {
    test(
      'handover carries the captured revision and optional turn $turn',
      () async {
        final h = Harness(live: terminalLive(turnId: turn));
        addTearDown(h.client.close);
        final context = await h.ready();
        await handover(h.client, context);
        expect(endpoint(h.requests.last), 'managed/action');
        expect(requestBody(h.requests.last), {
          'agent': 'claude-code',
          'operation': 'handover-terminal',
          'sessionId': context.sessionId,
          'bootId': context.bootId,
          'expectedRevision': context.expectedRevision,
          'turnId': ?turn,
          'handoffConfirmed': true,
          'requestId': '00000000-0000-4000-8000-000000000001',
        });
      },
    );
  }

  test(
    'rejects missing confirmation, a changed turn and revoked capability',
    () async {
      final h = Harness(live: terminalLive(turnId: 'older'));
      addTearDown(h.client.close);
      final context = await h.ready();
      final unavailable = throwsA(
        apiError('operation_unavailable', outcome: 'not-dispatched'),
      );
      await expectLater(
        h.client.sessionAction(
          'handover-terminal',
          context,
          agent: 'claude-code',
        ),
        unavailable,
      );
      h.liveValue = terminalLive(turnId: 'newer');
      await h.client.live(context.sessionId);
      await expectLater(handover(h.client, context), unavailable);
      h.liveValue = terminalLive(remoteAvailable: false, turnId: 'older');
      await h.client.live(context.sessionId);
      await expectLater(handover(h.client, context), unavailable);
      expect(h.requests.where((r) => r.method == 'POST'), isEmpty);
    },
  );

  for (final permission in ['advancedControl', 'send']) {
    test('handover requires the device grant $permission', () async {
      final access = fixture('access');
      final h = Harness(
        live: terminalLive(),
        access: {
          ...access,
          'device': {...jsonObject(access['device']), permission: false},
        },
      );
      addTearDown(h.client.close);
      final context = await h.ready();
      await expectLater(
        handover(h.client, context),
        throwsA(apiError('permission_denied', outcome: 'not-dispatched')),
      );
      expect(h.requests.where((r) => r.method == 'POST'), isEmpty);
    });
  }

  test(
    'an unknown handover is retained for receipts and never replayed',
    () async {
      final h = Harness(
        live: terminalLive(),
        handler: (_) async => response({
          'error': 'outcome_unknown',
          'controlOutcome': 'unknown',
        }, status: 502),
      );
      addTearDown(h.client.close);
      final context = await h.ready();
      await expectLater(
        handover(h.client, context),
        throwsA(apiError('outcome_unknown', outcome: 'unknown')),
      );
      expect(
        (await h.client.pendingControls()).single.kind,
        'handover-terminal',
      );
      await expectLater(
        handover(h.client, context),
        throwsA(
          apiError('control_outcome_unconfirmed', outcome: 'not-dispatched'),
        ),
      );
      expect(
        h.requests.where((r) => endpoint(r) == 'managed/action'),
        hasLength(1),
      );
    },
  );
}
