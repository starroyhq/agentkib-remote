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
  Future<List<ConversationUpdate>> start(AgentKibClient client) async {
    addTearDown(client.close);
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
      final updates = await start(
        AgentKibClient(
          connection: _relay,
          httpClient: _AwaitingHeaders(),
          requestTimeout: const Duration(milliseconds: 35),
        ),
      );
      await until(() => _disconnections(updates).isNotEmpty);
      expect(_disconnections(updates).single.toJson(), {
        'reason': 'stream_connect_timeout',
        'phase': 'connect',
        'wasReady': false,
        'retryDelayMs': 2000,
        'transportCategory': 'timeout',
      });
    },
  );

  for (final ready in [true, false]) {
    test('body idle timeout records readiness $ready', () async {
      final route = RouteFixture(fixture('access'));
      final updates = await start(
        AgentKibClient(
          connection: _relay,
          httpClient: route,
          streamIdleTimeout: const Duration(milliseconds: 160),
        ),
      );
      await until(() => route.streams.isNotEmpty);
      if (ready) await _ready(route, updates);
      await until(() => _disconnections(updates).isNotEmpty);
      final detail = _disconnections(updates).single;
      expect(detail.reason, 'stream_idle_timeout');
      expect(
        detail.phase,
        ready ? StreamDisconnectPhase.idle : StreamDisconnectPhase.firstBytes,
      );
      expect(detail.wasReady, ready);
      expect(detail.transportCategory, ConnectionRouteFailureCategory.timeout);
    });
  }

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
        final updates = await start(client);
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
      },
    );
  }
}
