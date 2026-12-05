import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'direct_connection_test.dart' show RouteFixture, event, until;
import 'support.dart';

const _hostId = 'abcdef0123456789abcdef0123456789';
final _official = HostConnection.https(
  Uri.parse('https://$_hostId.control.remote.agentkib.com'),
);

JsonMap relayAccess() => {
  ...fixture('access'),
  'accountLogin': {
    'required': true,
    'proofVersion': 1,
    'deviceId': _hostId,
    'challenge': 'a' * 32,
    'bound': true,
    'accountId': 'synthetic-account',
  },
};

JsonMap relayLive({int revision = 29, bool sendEnabled = true}) => {
  ...fixture('live'),
  'runtimeBootId': 'runtime-1',
  'turnId': 'fresh-turn',
  'revision': revision,
  'sendEnabled': sendEnabled,
  'approvals': <Object?>[],
  'questions': <Object?>[],
};

class _PendingBarrier extends MemoryPendingControlStore {
  final remembered = Completer<void>(), release = Completer<void>();

  @override
  Future<void> write(String scope, List<PendingControl> pending) async {
    if (pending.isNotEmpty) {
      remembered.complete();
      await release.future;
    }
    await super.write(scope, pending);
  }
}

class _PublicPool extends RouteFixture {
  _PublicPool() : super(relayAccess());
  final releasePost = Completer<void>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (endpoint(request) == 'live') {
      requests.add(request);
      await request.finalize().drain<void>();
      return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(relayLive()))),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    if (endpoint(request) != 'send') return super.send(request);
    requests.add(request);
    await request.finalize().drain<void>();
    await Future.any([releasePost.future, closedSignal.future]);
    if (closed) throw http.ClientException('synthetic public pool closed');
    return http.StreamedResponse(
      Stream.value(utf8.encode('{"accepted":true}')),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

void main() {
  for (final relay in [false, true]) {
    test(
      'send preserves a definite rejection reason (relay: $relay)',
      () async {
        const reason = 'send-admission-revision-unavailable';
        final h = Harness(
          connection: relay ? _official : null,
          access: relay ? relayAccess() : fixture('access'),
          live: relayLive(),
          handler: (request) async {
            expect(endpoint(request), 'send');
            return response({
              'error': 'stale_state',
              'reason': reason,
              'controlOutcome': 'not-dispatched',
            }, status: 409);
          },
        );
        addTearDown(h.client.close);
        final context = await h.ready();
        h.requests.clear();

        final sending = relay
            ? h.client.sendWithHttpSnapshot('s1', text: 'Continue')
            : h.client.send(context, text: 'Continue');
        await expectLater(
          sending,
          throwsA(
            allOf(
              apiError('stale_state', outcome: 'not-dispatched'),
              isA<ApiException>().having(
                (error) => error.reason,
                'reason',
                reason,
              ),
            ),
          ),
        );
        expect(h.requests.map(endpoint), [
          if (relay) ...['access', 'live'],
          'send',
        ]);
        expect(await h.client.pendingControls(), isEmpty);
      },
    );
  }

  test(
    'official HTTP send authenticates and dispatches the fresh revision',
    () async {
      final h = Harness(
        connection: _official,
        access: relayAccess(),
        live: relayLive(revision: 12),
      );
      addTearDown(h.client.close);
      await h.ready();
      expect(h.client.canSendWithHttpSnapshot, isTrue);
      h.liveValue = relayLive();
      h.requests.clear();

      final result = await h.client.sendWithHttpSnapshot(
        's1',
        text: 'Continue',
      );
      expect(result.accepted, isTrue);
      expect(h.requests.map(endpoint), ['access', 'live', 'send']);
      final body = requestBody(h.requests.last);
      expect(body['sessionId'], 's1');
      expect(body['expectedRevision'], 29);
      expect(body['bootId'], fixture('access')['bootId']);
      expect(body['requestId'], result.requestId);
      expect(await h.client.pendingControls(), isEmpty);
    },
  );

  test(
    'self-hosted HTTPS and an unbound relay do not enable fallback',
    () async {
      for (final h in [
        Harness(access: relayAccess()),
        Harness(connection: _official),
        Harness(
          connection: _official,
          access: {
            ...relayAccess(),
            'accountLogin': {
              ...jsonObject(relayAccess()['accountLogin']),
              'deviceId': '1' * 32,
            },
          },
        ),
      ]) {
        addTearDown(h.client.close);
        await h.ready();
        expect(h.client.canSendWithHttpSnapshot, isFalse);
        h.requests.clear();
        await expectLater(
          h.client.sendWithHttpSnapshot('s1', text: 'Continue'),
          throwsA(apiError('control_not_ready', outcome: 'not-dispatched')),
        );
        expect(h.requests, isEmpty);
      }
    },
  );

  test(
    'changed access and unavailable snapshot never dispatch the send',
    () async {
      final h = Harness(
        connection: _official,
        access: relayAccess(),
        live: relayLive(),
      );
      addTearDown(h.client.close);
      await h.ready();
      h.liveValue = relayLive(sendEnabled: false);
      h.requests.clear();
      await expectLater(
        h.client.sendWithHttpSnapshot('s1', text: 'Continue'),
        throwsA(apiError('send_unavailable', outcome: 'not-dispatched')),
      );
      expect(h.requests.map(endpoint), ['access', 'live']);
      h.liveValue = {
        ...relayLive(),
        'approvals': [
          {'requestId': 'pending'},
        ],
      };
      h.requests.clear();
      await expectLater(
        h.client.sendWithHttpSnapshot('s1', text: 'Continue'),
        throwsA(apiError('send_unavailable', outcome: 'not-dispatched')),
      );
      expect(h.requests.map(endpoint), ['access', 'live']);
      h.liveValue = relayLive();
      h.accessValue = {...relayAccess(), 'bootId': 'replacement-boot'};
      h.requests.clear();
      await expectLater(
        h.client.sendWithHttpSnapshot('s1', text: 'Continue'),
        throwsA(apiError('control_not_ready', outcome: 'not-dispatched')),
      );
      expect(h.requests.map(endpoint), ['access']);
      expect(await h.client.pendingControls(), isEmpty);
    },
  );

  test(
    'stale app selection or a newer turn invalidates a persisted proof',
    () async {
      for (final selectAnother in [true, false]) {
        final pending = _PendingBarrier();
        final h = Harness(
          connection: _official,
          access: relayAccess(),
          live: relayLive(),
          pending: pending,
        );
        addTearDown(h.client.close);
        await h.ready();
        var selected = true;
        final result = expectLater(
          h.client.sendWithHttpSnapshot(
            's1',
            text: 'Continue',
            isCurrent: () => selected,
          ),
          throwsA(apiError('control_not_ready', outcome: 'not-dispatched')),
        );
        await pending.remembered.future;
        if (selectAnother) {
          selected = false;
        } else {
          h.liveValue = {...relayLive(), 'turnId': 'another-turn'};
          await h.client.live('s1');
        }
        pending.release.complete();
        await result;
        expect(h.requests.where((r) => r.method == 'POST'), isEmpty);
        expect(await h.client.pendingControls(), isEmpty);
      }
    },
  );

  test(
    'fresh sends dispatch once while old request IDs only read their receipt',
    () async {
      final posted = <String>[];
      final settled = <String>{};
      final correlation = jsonObject(
        jsonDecode(
          File(
            'fixtures/conversation-input-correlation.json',
          ).readAsStringSync(),
        ),
      );
      final bridgeAck = jsonObject(
        jsonObject(correlation['terminalReceipt'])['ack'],
      );
      final h = Harness(
        connection: _official,
        access: relayAccess(),
        live: relayLive(),
        handler: (request) async {
          if (endpoint(request) == 'send') {
            posted.add(requestBody(request)['requestId'] as String);
            throw http.ClientException('synthetic response loss');
          }
          expect(request.method, 'GET');
          final id = endpoint(request).split('/').last;
          return response({
            'found': true,
            'requestId': id,
            'sessionId': 's1',
            'operation': 'send',
            'status': settled.contains(id) ? 'accepted' : 'unknown',
            if (settled.contains(id)) 'ack': bridgeAck,
          });
        },
      );
      addTearDown(h.client.close);
      await h.ready();

      const firstText = 'First input', secondText = 'Next input';
      await expectLater(
        h.client.sendWithHttpSnapshot('s1', text: firstText),
        throwsA(apiError('connection_failed', outcome: 'unknown')),
      );
      final firstId = posted.single;
      expect((await h.client.pendingControls()).single.requestId, firstId);

      // Deliberately return the old identity from the fixture's ID factory.
      h.sequence = 0;
      h.requests.clear();
      await expectLater(
        h.client.sendWithHttpSnapshot('s1', text: firstText),
        throwsA(apiError('control_outcome_unconfirmed', outcome: 'unknown')),
      );
      expect(h.requests.map(endpoint), ['access', 'live', 'requests/$firstId']);
      expect(h.requests.map((r) => r.method), everyElement('GET'));

      await expectLater(
        h.client.sendWithHttpSnapshot('s1', text: secondText),
        throwsA(apiError('connection_failed', outcome: 'unknown')),
      );
      final secondId = posted.last;
      expect(posted, [firstId, isNot(firstId)]);
      expect(
        (await h.client.pendingControls()).map((entry) => entry.requestId),
        [firstId, secondId],
      );
      final sends = h.requests.where((r) => r.method == 'POST').toList();
      expect(sends, hasLength(1));
      expect(requestBody(sends.single)['text'], secondText);

      h.sequence = 1;
      h.requests.clear();
      await expectLater(
        h.client.sendWithHttpSnapshot('s1', text: secondText),
        throwsA(apiError('control_outcome_unconfirmed', outcome: 'unknown')),
      );
      expect(h.requests.map(endpoint), [
        'access',
        'live',
        'requests/$secondId',
      ]);
      expect(h.requests.map((r) => r.method), everyElement('GET'));

      settled.add(secondId);
      h.sequence = 1;
      h.requests.clear();
      final receipt = await h.client.sendWithHttpSnapshot(
        's1',
        text: secondText,
      );
      expect(receipt.accepted, isTrue);
      expect(receipt.reconciled, isTrue);
      expect(receipt.requestId, secondId);
      expect(receipt.nativeMessageId, bridgeAck['nativeMessageId']);
      expect(h.requests.map(endpoint), [
        'access',
        'live',
        'requests/$secondId',
      ]);
      expect(h.requests.map((r) => r.method), everyElement('GET'));
      expect((await h.client.pendingControls()).single.requestId, firstId);

      settled.add(firstId);
      h.requests.clear();
      expect(await h.client.reconcilePending(), isEmpty);
      expect(h.requests.map(endpoint), ['requests/$firstId']);
      expect(h.requests.map((r) => r.method), everyElement('GET'));
      expect(posted, [firstId, secondId]);
    },
  );

  test(
    'the HTTP proof does not enable other controls on an unready stream',
    () async {
      final route = _PublicPool();
      final client = AgentKibClient(
        connection: _official,
        httpClient: route,
        enableDirectConnections: true,
      );
      addTearDown(client.close);
      final access = await client.connect();
      final subscription = client.watchSession('s1').listen((_) {});
      addTearDown(subscription.cancel);
      await until(() => route.streams.isNotEmpty);
      final context = ControlContext.from(access, await client.live('s1'));
      expect(
        () => client.stop(context),
        throwsA(apiError('control_not_ready', outcome: 'not-dispatched')),
      );
      route.releasePost.complete();
      expect(
        (await client.sendWithHttpSnapshot('s1', text: 'Continue')).accepted,
        isTrue,
      );
      expect(route.requests.where((r) => r.method == 'POST').map(endpoint), [
        'send',
      ]);
    },
  );

  for (final idle in [true, false]) {
    test(
      'a public relay ${idle ? 'idle' : 'socket'} SSE failure keeps finite HTTP alive',
      () async {
        final initial = _PublicPool();
        final replacement = RouteFixture(relayAccess());
        final client = AgentKibClient(
          connection: _official,
          httpClient: initial,
          enableDirectConnections: true,
          streamIdleTimeout: Duration(milliseconds: idle ? 250 : 3000),
          requestTimeout: const Duration(seconds: 4),
          reconnectDelay: const Duration(milliseconds: 1),
          publicHttpClientFactory: () => replacement,
        );
        addTearDown(client.close);
        final access = await client.connect();
        final updates = <ConversationUpdate>[];
        final subscription = client.watchSession('s1').listen(updates.add);
        addTearDown(subscription.cancel);
        await until(() => initial.streams.length == 1);
        final baseline = snapshot(0);
        initial.streams.single.add(event('session-event', baseline.json));
        initial.streams.single.add(
          event('session-ready', {'cursor': baseline.cursor}),
        );
        await until(() => updates.isNotEmpty && updates.last.state.ready);

        final live = await client.live('s1');
        final send = client.send(
          ControlContext.from(access, live),
          text: 'Continue',
        );
        final accepted = expectLater(
          send,
          completion(
            isA<ControlResult>().having((r) => r.accepted, 'accepted', true),
          ),
        );
        await until(
          () => initial.requests.any((request) => endpoint(request) == 'send'),
        );
        if (!idle) {
          initial.streams.single.addError(
            const SocketException('synthetic SSE loss'),
          );
        }
        await until(() => initial.streams.length >= 2);
        initial.releasePost.complete();
        await accepted;
        expect(initial.closed, isFalse);
        expect(client.routeState, ConnectionRouteState.public);
        expect(
          initial.requests.where((request) => request.method == 'POST'),
          hasLength(1),
        );
        expect(replacement.requests, isEmpty);
        expect(await client.pendingControls(), isEmpty);
      },
    );
  }
}
