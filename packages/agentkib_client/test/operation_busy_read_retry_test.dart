import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

const _requestDeadline = Duration(seconds: 25);

/// Drive deadline ordering without waiting through the real retry intervals.
class _RetryTimers {
  _RetryTimers({this.holdBackoff = false});

  final bool holdBackoff;
  final delays = <Duration>[];
  final backoffStarted = Completer<void>();
  late void Function() expire;

  Future<T> run<T>(Future<T> Function() request) => runZoned(
    request,
    zoneSpecification: ZoneSpecification(
      createTimer: (_, parent, zone, duration, callback) {
        if (duration == _requestDeadline) {
          final timer = parent.createTimer(zone, duration, callback);
          expire = () {
            expect(timer.isActive, isTrue);
            timer.cancel();
            zone.run(callback);
          };
          return timer;
        }
        delays.add(duration);
        if (!backoffStarted.isCompleted) backoffStarted.complete();
        return parent.createTimer(
          zone,
          holdBackoff ? duration : Duration.zero,
          callback,
        );
      },
    ),
  );
}

void main() {
  final connection = HostConnection.https(
    Uri.parse('https://busy-host.example.invalid'),
  );
  final busy = {'error': 'operation_busy'};

  Future<AgentKibClient> connectLan(
    List<ConnectionRouteFailure> failures,
    Future<http.Response> Function(http.Request) request,
  ) async {
    final access = {
      ...fixture('access'),
      'directConnection': {
        'version': 1,
        'controlOrigin': connection.baseUri.origin,
        'previewOrigin': 'https://preview.example.invalid',
        'candidates': [
          {'address': '192.168.1.10', 'controlPort': 7443, 'previewPort': 7444},
        ],
      },
    };
    http.Client publicClient() => MockClient((request) async {
      expect(endpoint(request), 'access');
      return response(access);
    });
    final client = AgentKibClient(
      connection: connection,
      httpClient: publicClient(),
      publicHttpClientFactory: publicClient,
      enableDirectConnections: true,
      requestTimeout: _requestDeadline,
      directHttpClientFactory: (_, _) => MockClient(
        (incoming) async => endpoint(incoming) == 'access'
            ? response(access)
            : request(incoming),
      ),
    );
    addTearDown(client.close);
    final subscription = client.routeFailures.listen(failures.add);
    addTearDown(subscription.cancel);
    final selected = client.routeChanges.firstWhere(
      (route) => route == ConnectionRouteState.lan,
    );
    await client.connect();
    await selected;
    expect(client.routeState, ConnectionRouteState.lan);
    return client;
  }

  for (final route in ['catalog', 'events']) {
    test('$route quietly retries the host busy refusal on LAN', () async {
      var reads = 0;
      final failures = <ConnectionRouteFailure>[];
      final client = await connectLan(failures, (request) async {
        expect((request.method, endpoint(request)), ('GET', route));
        if (++reads <= 2) return response(busy, status: 409);
        return response(
          route == 'catalog' ? fixture('catalog') : {'events': <Object?>[]},
        );
      });
      if (route == 'catalog') {
        await client.catalog();
      } else {
        await client.events('session-test');
      }
      expect(reads, 3);
      expect(failures, isEmpty);
      expect(client.routeState, ConnectionRouteState.lan);
    });
  }

  for (final priorBusy in [false, true]) {
    test(
      priorBusy
          ? 'a retry still in flight at the deadline keeps the busy refusal'
          : 'an initial GET deadline still reports a transport timeout on LAN',
      () async {
        final responsePending = Completer<http.Response>();
        final inFlight = Completer<void>();
        final failures = <ConnectionRouteFailure>[];
        var reads = 0;
        final client = await connectLan(failures, (request) async {
          expect((request.method, endpoint(request)), ('GET', 'catalog'));
          reads++;
          if (priorBusy && reads <= 3) return response(busy, status: 409);
          inFlight.complete();
          return responsePending.future;
        });
        final timers = _RetryTimers();
        final result = expectLater(
          timers.run(client.catalog),
          throwsA(
            priorBusy
                ? isA<ApiException>()
                      .having((error) => error.code, 'code', 'operation_busy')
                      .having((error) => error.statusCode, 'HTTP status', 409)
                : apiError('request_timeout'),
          ),
        );
        await inFlight.future;
        try {
          timers.expire();
          await result;
          if (priorBusy) {
            expect(reads, 4);
            expect(timers.delays, [
              const Duration(milliseconds: 250),
              const Duration(milliseconds: 500),
              const Duration(seconds: 1),
            ]);
            expect(failures, isEmpty);
            expect(client.routeState, ConnectionRouteState.lan);
          } else {
            expect(reads, 1);
            expect(failures, hasLength(1));
            expect(failures.single.route, ConnectionRouteState.lan);
            expect(
              failures.single.stage,
              ConnectionRouteFailureStage.transport,
            );
            expect(
              failures.single.category,
              ConnectionRouteFailureCategory.timeout,
            );
          }
        } finally {
          responsePending.complete(response(fixture('catalog')));
        }
      },
    );
  }

  test('returns busy after all eight retries are used', () async {
    final failures = <ConnectionRouteFailure>[];
    var reads = 0;
    final client = await connectLan(failures, (_) async {
      reads++;
      return response(busy, status: 409);
    });
    final timers = _RetryTimers();
    await expectLater(
      timers.run(client.catalog),
      throwsA(apiError('operation_busy')),
    );
    expect(reads, 9);
    expect(timers.delays, [
      const Duration(milliseconds: 250),
      const Duration(milliseconds: 500),
      const Duration(seconds: 1),
      ...List.filled(5, const Duration(seconds: 2)),
    ]);
    expect(failures, isEmpty);
    expect(client.routeState, ConnectionRouteState.lan);
  });

  test('returns busy when the deadline expires during backoff', () async {
    final failures = <ConnectionRouteFailure>[];
    var reads = 0;
    final client = await connectLan(failures, (_) async {
      reads++;
      return response(busy, status: 409);
    });
    final timers = _RetryTimers(holdBackoff: true);
    final result = expectLater(
      timers.run(client.catalog),
      throwsA(apiError('operation_busy')),
    );
    await timers.backoffStarted.future;
    timers.expire();
    await result;
    expect(reads, 1);
    expect(failures, isEmpty);
    expect(client.routeState, ConnectionRouteState.lan);
  });

  test('busy is preserved when the read deadline cannot fit a retry', () async {
    var reads = 0;
    final client = AgentKibClient(
      connection: connection,
      requestTimeout: const Duration(milliseconds: 200),
      httpClient: MockClient((request) async {
        if (endpoint(request) == 'access') return response(fixture('access'));
        reads++;
        return response(busy, status: 409);
      }),
    );
    addTearDown(client.close);
    await client.connect();
    await expectLater(client.catalog(), throwsA(apiError('operation_busy')));
    expect(reads, 1);
  });

  test('closing the client cancels a scheduled retry', () async {
    final refused = Completer<void>();
    var reads = 0;
    final client = AgentKibClient(
      connection: connection,
      httpClient: MockClient((request) async {
        if (endpoint(request) == 'access') return response(fixture('access'));
        reads++;
        refused.complete();
        return response(busy, status: 409);
      }),
    );
    addTearDown(client.close);
    await client.connect();
    final checked = expectLater(
      client.catalog(),
      throwsA(apiError('client_closed')),
    );
    await refused.future;
    // Let the response finish decoding and the backoff timer start.
    await Future<void>(() {});
    client.close();
    await checked;
    expect(reads, 1);
  });

  for (final (operation, code) in [
    ('other conflict', 'stale_state'),
    ('best-effort GET', 'operation_busy'),
    ('read receipt POST', 'operation_busy'),
  ]) {
    test('$operation is never retried', () async {
      final methods = <String>[];
      final client = AgentKibClient(
        connection: connection,
        httpClient: MockClient((request) async {
          if (endpoint(request) == 'access') return response(fixture('access'));
          methods.add(request.method);
          return response({'error': code}, status: 409);
        }),
      );
      addTearDown(client.close);
      await client.connect();
      final request = switch (operation) {
        'best-effort GET' => client.handoffEvents(
          'session-test',
          CancellationToken(),
        ),
        'read receipt POST' => client.acknowledgeReadState(
          'session-test',
          expectedVersion: 'v1',
          seenResultId: 'result-1',
        ),
        _ => client.catalog(),
      };
      await expectLater(
        request,
        throwsA(
          apiError(
            code,
            outcome: operation.endsWith('POST') ? 'unknown' : null,
          ),
        ),
      );
      expect(methods, [
        if (operation == 'read receipt POST') 'POST' else 'GET',
      ]);
    });
  }
}
