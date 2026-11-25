import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'direct_connection_test.dart' show RouteFixture, event, until;
import 'support.dart';

final _relay = HostConnection.https(
  Uri.parse(
    'https://11111111111111111111111111111111.control.remote.agentkib.com',
  ),
);

class _AwaitingHeaders extends RouteFixture {
  _AwaitingHeaders() : super(fixture('access'));

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (endpoint(request) != 'stream') return super.send(request);
    requests.add(request);
    await (request as http.AbortableRequest).abortTrigger;
    throw http.RequestAbortedException(request.url);
  }
}

class _Lan extends RouteFixture {
  _Lan() : super({...fixture('access'), 'bearerToken': 'synthetic-bearer'});

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (endpoint(request) != 'info') return super.send(request);
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(fixture('info')))),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

class _RefusingHeaders extends RouteFixture {
  _RefusingHeaders(this.status) : super(fixture('access'));
  final int status;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (endpoint(request) != 'stream') return super.send(request);
    return http.StreamedResponse(
      Stream.value(utf8.encode('{"error":"private host response"}')),
      status,
      headers: {'content-type': 'application/json'},
    );
  }
}

List<StreamDisconnectDetails> _disconnections(
  List<ConversationUpdate> updates,
) => [for (final update in updates) ?update.event.streamDisconnect];

Future<void> _ready(
  RouteFixture route,
  List<ConversationUpdate> updates,
) async {
  final baseline = snapshot(0);
  route.streams.single.add(event('session-event', baseline.json));
  route.streams.single.add(event('session-ready', {'cursor': baseline.cursor}));
  await until(() => updates.any((update) => update.state.ready));
}

void main() {
  Future<List<ConversationUpdate>> start(
    AgentKibClient client, {
    List<StreamAttemptDetails>? attempts,
  }) async {
    addTearDown(client.close);
    if (attempts != null) {
      final subscription = client.streamAttempts.listen(attempts.add);
      addTearDown(subscription.cancel);
    }
    await client.connect();
    final updates = <ConversationUpdate>[];
    final subscription = client.watchSession('s1').listen(updates.add);
    addTearDown(subscription.cancel);
    return updates;
  }

  for (final phase in [
    StreamDisconnectPhase.firstBytes,
    StreamDisconnectPhase.firstFrame,
    StreamDisconnectPhase.readiness,
    StreamDisconnectPhase.close,
  ]) {
    test(
      'clean stream EOF reports ${phase.name} without an invented error',
      () async {
        final route = RouteFixture(fixture('access'));
        final updates = await start(
          AgentKibClient(
            connection: _relay,
            httpClient: route,
            reconnectDelay: const Duration(seconds: 3),
          ),
        );
        await until(() => route.streams.isNotEmpty);
        final stream = route.streams.single;
        if (phase == StreamDisconnectPhase.firstFrame) {
          stream.add(utf8.encode(': heartbeat\n\n'));
        } else if (phase == StreamDisconnectPhase.readiness) {
          stream.add(event('session-event', snapshot(0).json));
        } else if (phase == StreamDisconnectPhase.close) {
          await _ready(route, updates);
        }
        unawaited(stream.close());
        await until(() => _disconnections(updates).isNotEmpty);
        final detail = _disconnections(updates).single;
        expect(detail.reason, 'stream_closed');
        expect(detail.phase, phase);
        expect(detail.wasReady, phase == StreamDisconnectPhase.close);
        expect(detail.httpStatus, 200);
        expect(detail.retryDelayMs, 3000);
        expect(detail.transportCategory, isNull);
      },
    );
  }

  for (final (status, reason, category) in [
    (200, 'stream_unavailable', ConnectionRouteFailureCategory.invalidResponse),
    (
      401,
      'stream_authentication_unavailable',
      ConnectionRouteFailureCategory.authorization,
    ),
    (
      403,
      'stream_permission_unavailable',
      ConnectionRouteFailureCategory.authorization,
    ),
    (503, 'stream_unavailable', null),
  ]) {
    test(
      'HTTP $status is a header-phase refusal with a bounded local reason',
      () async {
        final updates = await start(
          AgentKibClient(
            connection: _relay,
            httpClient: _RefusingHeaders(status),
          ),
        );
        await until(() => _disconnections(updates).isNotEmpty);
        expect(_disconnections(updates).single.toJson(), {
          'reason': reason,
          'phase': 'headers',
          'wasReady': false,
          'httpStatus': status,
          'retryDelayMs': 2000,
          if (category != null) 'transportCategory': category.name,
        });
      },
    );
  }

  test(
    'a timeout waiting for headers is distinct from a silent response body',
    () async {
      final attempts = <StreamAttemptDetails>[];
      final updates = await start(
        AgentKibClient(
          connection: _relay,
          httpClient: _AwaitingHeaders(),
          requestTimeout: const Duration(milliseconds: 35),
        ),
        attempts: attempts,
      );
      await until(() => _disconnections(updates).isNotEmpty);
      expect(_disconnections(updates).single.toJson(), {
        'reason': 'stream_connect_timeout',
        'phase': 'connect',
        'wasReady': false,
        'retryDelayMs': 2000,
        'transportCategory': 'timeout',
      });
      expect(attempts.map((event) => event.state), [
        StreamAttemptState.started,
        StreamAttemptState.failed,
      ]);
      expect(attempts.map((event) => event.attemptId), [1, 1]);
      expect(
        attempts.every((event) => event.route == ConnectionRouteState.public),
        true,
      );
      expect(attempts.last.elapsedMs, greaterThanOrEqualTo(30));
      expect(attempts.last.httpStatus, isNull);
      expect(attempts.last.retryDelayMs, 2000);
    },
  );

  for (final ready in [true, false]) {
    test('body deadline reports ${ready ? 'idle' : 'first bytes'}', () async {
      final route = RouteFixture(fixture('access'));
      final attempts = <StreamAttemptDetails>[];
      final updates = await start(
        AgentKibClient(
          connection: _relay,
          httpClient: route,
          streamFirstBytesTimeout: const Duration(milliseconds: 80),
          streamIdleTimeout: const Duration(milliseconds: 120),
        ),
        attempts: attempts,
      );
      await until(() => route.streams.isNotEmpty);
      if (ready) await _ready(route, updates);
      await until(() => _disconnections(updates).isNotEmpty);
      final detail = _disconnections(updates).single;
      expect(
        detail.reason,
        ready ? 'stream_idle_timeout' : 'stream_first_bytes_timeout',
      );
      expect(
        detail.phase,
        ready ? StreamDisconnectPhase.idle : StreamDisconnectPhase.firstBytes,
      );
      expect(detail.wasReady, ready);
      expect(detail.transportCategory, ConnectionRouteFailureCategory.timeout);
      expect(attempts.map((event) => event.state), [
        StreamAttemptState.started,
        if (ready) StreamAttemptState.connected,
        StreamAttemptState.failed,
      ]);
      expect(attempts.map((event) => event.attemptId).toSet(), {1});
      expect(attempts.last.httpStatus, 200);
      expect(attempts.last.reason, detail.reason);
      expect(attempts.last.phase, detail.phase);
    });
  }

  for (final snapshotSeen in [true, false]) {
    test(
      'heartbeats cannot keep an unready stream open (snapshot $snapshotSeen)',
      () async {
        final route = RouteFixture(fixture('access'));
        final attempts = <StreamAttemptDetails>[];
        final updates = await start(
          AgentKibClient(
            connection: _relay,
            httpClient: route,
            streamFirstBytesTimeout: const Duration(milliseconds: 80),
            streamReadinessTimeout: const Duration(milliseconds: 80),
            streamIdleTimeout: const Duration(milliseconds: 200),
          ),
          attempts: attempts,
        );
        await until(() => route.streams.isNotEmpty);
        final stream = route.streams.single;
        final heartbeat = utf8.encode(': heartbeat\n\n');
        stream.add(
          snapshotSeen ? event('session-event', snapshot(0).json) : heartbeat,
        );
        final timer = Timer.periodic(const Duration(milliseconds: 5), (_) {
          if (!stream.isClosed) stream.add(heartbeat);
        });
        addTearDown(timer.cancel);
        await until(() => _disconnections(updates).isNotEmpty);
        final failure = attempts.last;
        expect(failure.reason, 'stream_readiness_timeout');
        expect(
          failure.phase,
          snapshotSeen
              ? StreamDisconnectPhase.readiness
              : StreamDisconnectPhase.firstFrame,
        );
        expect(failure.state, StreamAttemptState.failed);
        expect(attempts.map((event) => event.state), [
          StreamAttemptState.started,
          StreamAttemptState.failed,
        ]);
      },
    );
  }

  test('manual LAN attempts report LAN and a real cancellation', () async {
    final route = _Lan();
    final client = AgentKibClient(
      connection: HostConnection.lan(Uri.parse('http://192.168.1.10:7443')),
      httpClient: route,
    );
    final attempts = <StreamAttemptDetails>[];
    addTearDown(client.close);
    final listener = client.streamAttempts.listen(attempts.add);
    addTearDown(listener.cancel);
    await client.connect();
    final watch = client.watchSession('s1').listen((_) {});
    await until(() => route.streams.isNotEmpty);
    await watch.cancel();
    expect(attempts.map((event) => event.state), [
      StreamAttemptState.started,
      StreamAttemptState.cancelled,
    ]);
    expect(
      attempts.every((event) => event.route == ConnectionRouteState.lan),
      true,
    );
  });

  for (final (kind, reason, phase, category) in [
    (
      'read',
      'stream_connection_failed',
      StreamDisconnectPhase.read,
      ConnectionRouteFailureCategory.network,
    ),
    (
      'invalid',
      'stream_invalid_event',
      StreamDisconnectPhase.validation,
      ConnectionRouteFailureCategory.invalidResponse,
    ),
    ('stale', 'stream_stale_state', StreamDisconnectPhase.validation, null),
  ]) {
    test('$kind after readiness emits local diagnostic fields only', () async {
      final route = RouteFixture(fixture('access'));
      final updates = await start(
        AgentKibClient(connection: _relay, httpClient: route),
      );
      await until(() => route.streams.isNotEmpty);
      await _ready(route, updates);
      switch (kind) {
        case 'read':
          route.streams.single.addError(
            const SocketException('private socket details'),
          );
        case 'invalid':
          route.streams.single.add(
            utf8.encode(
              'event: session-event\ndata: malformed private text\n\n',
            ),
          );
        case 'stale':
          route.streams.single.add(
            event('session-event', envelope('state', 3, const {}).json),
          );
      }
      await until(() => _disconnections(updates).isNotEmpty);
      final detail = _disconnections(updates).single;
      expect(detail.reason, reason);
      expect(detail.phase, phase);
      expect(detail.wasReady, true);
      expect(detail.transportCategory, category);
      expect(jsonEncode(detail.toJson()), isNot(contains('private')));
    });
  }

  for (final opening in [true, false]) {
    test(
      'local retirement during ${opening ? 'connect' : 'body'} emits only route changes',
      () async {
        final route = opening
            ? _AwaitingHeaders()
            : RouteFixture(fixture('access'));
        final access = {
          ...fixture('access'),
          'directConnection': {
            'version': 1,
            'controlOrigin': _relay.baseUri.origin,
            'previewOrigin': 'https://preview.synthetic.test',
            'candidates': [
              {
                'address': '192.168.1.10',
                'controlPort': 7443,
                'previewPort': 7444,
              },
            ],
          },
        };
        route.accessValue = access;
        final next = RouteFixture(access)..accessBarrier = Completer<void>();
        final client = AgentKibClient(
          connection: _relay,
          enableDirectConnections: true,
          httpClient: route,
          directHttpClientFactory: (_, _) => next,
          reconnectDelay: const Duration(milliseconds: 2),
          requestTimeout: const Duration(seconds: 3),
        );
        final attempts = <StreamAttemptDetails>[];
        final updates = await start(client, attempts: attempts);
        await until(
          () => opening
              ? route.requests.any((request) => endpoint(request) == 'stream')
              : updates.any((update) => update.event.type == 'connected'),
        );
        next.accessBarrier!.complete();
        await until(() => next.streams.isNotEmpty);
        expect(client.routeState, ConnectionRouteState.public);
        expect(_disconnections(updates), isEmpty);
        await _ready(next, updates);
        await until(() => client.routeState == ConnectionRouteState.lan);
        expect(_disconnections(updates).map((detail) => detail.toJson()), [
          {
            'reason': 'route_changed',
            'phase': 'routeChange',
            'wasReady': false,
            'retryDelayMs': 0,
          },
        ]);
        expect(next.streams, hasLength(1));
        expect(
          attempts
              .where((event) => event.route == ConnectionRouteState.lan)
              .map((event) => (event.attemptId, event.state)),
          [(2, StreamAttemptState.started), (2, StreamAttemptState.connected)],
        );
        expect(
          attempts
              .singleWhere(
                (event) => event.state == StreamAttemptState.cancelled,
              )
              .reason,
          'route_changed',
        );
      },
    );
  }
}
