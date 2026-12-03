import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  final connection = HostConnection.https(
    Uri.parse('https://busy-host.example.invalid'),
  );
  final busy = {'error': 'operation_busy'};

  for (final route in ['catalog', 'events']) {
    test('$route quietly retries the host busy refusal', () async {
      var reads = 0;
      final client = AgentKibClient(
        connection: connection,
        httpClient: MockClient((request) async {
          if (endpoint(request) == 'access') return response(fixture('access'));
          expect((request.method, endpoint(request)), ('GET', route));
          if (++reads <= 2) return response(busy, status: 409);
          return response(
            route == 'catalog' ? fixture('catalog') : {'events': <Object?>[]},
          );
        }),
      );
      addTearDown(client.close);
      final failures = <ConnectionRouteFailure>[];
      final subscription = client.routeFailures.listen(failures.add);
      addTearDown(subscription.cancel);
      await client.connect();
      if (route == 'catalog') {
        await client.catalog();
      } else {
        await client.events('session-test');
      }
      expect(reads, 3);
      expect(failures, isEmpty);
    });
  }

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
