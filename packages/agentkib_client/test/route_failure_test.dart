import 'dart:async';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

final _control = Uri.parse('https://control.synthetic.test');
JsonMap _access() => {
  ...fixture('access'),
  'directConnection': {
    'version': 1,
    'controlOrigin': _control.origin,
    'previewOrigin': 'https://preview.synthetic.test',
    'candidates': [
      {'address': '192.168.1.10', 'controlPort': 7443, 'previewPort': 7444},
    ],
  },
};

Future<void> _until(bool Function() ready) async {
  for (var i = 0; i < 300; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail('Expected route diagnostic was not reached');
}

class _PrivateError {
  @override
  String toString() => throw StateError('Do not stringify route failures');
}

void main() {
  group('foreground route after HTTP rate limiting', () {
    late AgentKibClient client;
    final requests = <(String, Duration)>[];
    final clock = Stopwatch();
    var refuseProbe = false;

    setUp(() async {
      requests.clear();
      clock.reset();
      refuseProbe = false;
      http.Client transport() => MockClient((request) async {
        final path = endpoint(request);
        requests.add((path, clock.elapsed));
        if (path == 'catalog' || refuseProbe) {
          refuseProbe = false;
          return response(
            {'error': 'rate_limited'},
            status: 429,
            headers: {'retry-after': '1'},
          );
        }
        return response(fixture('access'));
      });
      client = AgentKibClient(
        connection: HostConnection.https(_control),
        httpClient: transport(),
        publicHttpClientFactory: transport,
        enableDirectConnections: true,
        directRefreshInterval: const Duration(hours: 1),
        requestTimeout: const Duration(seconds: 4),
      );
      addTearDown(client.close);
      await client.connect();
      requests.clear();
      clock.start();
      await expectLater(client.catalog(), throwsA(apiError('rate_limited')));
      expect(client.requestBackoffRemaining, greaterThan(Duration.zero));
      client.setForeground(false);
      client.setForeground(true);
    });

    test(
      'wakes once without another route event, respecting Retry-After',
      () async {
        await client.networkChanged();
        expect(client.routeState, ConnectionRouteState.recovering);
        expect(requests.map((r) => r.$1), ['catalog']);
        expect((await client.accessWhenAvailable()).approved, isTrue);
        expect(client.routeState, ConnectionRouteState.public);
        expect(requests.map((r) => r.$1), ['catalog', 'access']);
        expect(
          requests.last.$2,
          greaterThanOrEqualTo(const Duration(seconds: 1)),
        );
      },
    );

    test('a new 429 on the recovery probe postpones the same wake', () async {
      refuseProbe = true;
      expect((await client.accessWhenAvailable()).approved, isTrue);
      expect(requests.map((r) => r.$1), ['catalog', 'access', 'access']);
      expect(
        requests[2].$2 - requests[1].$2,
        greaterThanOrEqualTo(const Duration(seconds: 1)),
      );
    });

    test('going back to the background cancels the wake', () async {
      client.setForeground(false);
      await Future<void>.delayed(
        client.requestBackoffRemaining + const Duration(milliseconds: 100),
      );
      expect(requests.map((r) => r.$1), ['catalog']);
      client.setForeground(true);
      expect((await client.accessWhenAvailable()).approved, isTrue);
      expect(requests.map((r) => r.$1), ['catalog', 'access']);
    });
  });

  const private = 'https://192.168.1.10/private?token=secret';
  for (final entry in <Object, ConnectionRouteFailureCategory>{
    const HandshakeException(private): ConnectionRouteFailureCategory.tls,
    TimeoutException(private): ConnectionRouteFailureCategory.timeout,
    const SocketException(private): ConnectionRouteFailureCategory.network,
    http.ClientException(private): ConnectionRouteFailureCategory.network,
    const FormatException(private):
        ConnectionRouteFailureCategory.invalidResponse,
    const ApiException(private, statusCode: 403):
        ConnectionRouteFailureCategory.authorization,
    _PrivateError(): ConnectionRouteFailureCategory.unknown,
  }.entries) {
    test(
      'candidate failures expose only ${entry.value.name} classification',
      () async {
        final failures = <ConnectionRouteFailure>[];
        final client = AgentKibClient(
          connection: HostConnection.https(_control),
          httpClient: MockClient((_) async => response(_access())),
          enableDirectConnections: true,
          directHttpClientFactory: (_, _) =>
              MockClient((_) async => throw entry.key),
        );
        addTearDown(client.close);
        final subscription = client.routeFailures.listen(failures.add);
        addTearDown(subscription.cancel);
        await client.connect();
        await _until(() => failures.isNotEmpty);
        expect(failures, hasLength(1));
        expect(failures.single.route, ConnectionRouteState.lan);
        expect(
          failures.single.stage,
          ConnectionRouteFailureStage.candidateProbe,
        );
        expect(failures.single.category, entry.value);
        expect(client.routeState, ConnectionRouteState.public);
      },
    );
  }

  test(
    'probe deadline reports timeout without waiting for the candidate',
    () async {
      final delayed = Completer<http.Response>();
      final failures = <ConnectionRouteFailure>[];
      final client = AgentKibClient(
        connection: HostConnection.https(_control),
        httpClient: MockClient((_) async => response(_access())),
        enableDirectConnections: true,
        directProbeTimeout: const Duration(milliseconds: 10),
        directHttpClientFactory: (_, _) => MockClient((_) => delayed.future),
      );
      addTearDown(client.close);
      final subscription = client.routeFailures.listen(failures.add);
      addTearDown(subscription.cancel);
      await client.connect();
      await _until(() => failures.isNotEmpty);
      expect(failures.single.category, ConnectionRouteFailureCategory.timeout);
      delayed.complete(response(_access()));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(failures, hasLength(1));
      expect(client.routeState, ConnectionRouteState.public);
    },
  );

  for (final finish in ['background', 'close', 'new-access', 'cancelled']) {
    test(
      '$finish does not turn an abandoned probe into a route failure',
      () async {
        final delayed = Completer<http.Response>();
        final dispatched = Completer<void>();
        final failures = <ConnectionRouteFailure>[];
        var probes = 0;
        final client = AgentKibClient(
          connection: HostConnection.https(_control),
          httpClient: MockClient((_) async => response(_access())),
          enableDirectConnections: true,
          directHttpClientFactory: (_, _) {
            final initial = probes++ == 0;
            return MockClient((_) async {
              if (!initial) return response(_access());
              dispatched.complete();
              return delayed.future;
            });
          },
        );
        addTearDown(client.close);
        final subscription = client.routeFailures.listen(failures.add);
        addTearDown(subscription.cancel);
        await client.connect();
        await dispatched.future.timeout(const Duration(seconds: 1));
        switch (finish) {
          case 'background':
            client.setForeground(false);
          case 'close':
            client.close();
          case 'new-access':
            await client.access();
          case 'cancelled':
            break;
        }
        delayed.completeError(
          finish == 'cancelled'
              ? http.RequestAbortedException(_control)
              : const HandshakeException(private),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(failures, isEmpty);
      },
    );
  }

  test(
    'a different boot is reported without accepting the candidate',
    () async {
      final failures = <ConnectionRouteFailure>[];
      final client = AgentKibClient(
        connection: HostConnection.https(_control),
        httpClient: MockClient((_) async => response(_access())),
        enableDirectConnections: true,
        directHttpClientFactory: (_, _) => MockClient(
          (_) async =>
              response({..._access(), 'bootId': 'another-synthetic-boot'}),
        ),
      );
      addTearDown(client.close);
      final subscription = client.routeFailures.listen(failures.add);
      addTearDown(subscription.cancel);
      await client.connect();
      await _until(() => failures.isNotEmpty);
      expect(
        failures.single.category,
        ConnectionRouteFailureCategory.identityMismatch,
      );
      expect(client.routeState, ConnectionRouteState.public);
      expect(client.accessState!.bootId, fixture('access')['bootId']);
    },
  );

  test(
    'active LAN transport preserves TLS failure category during recovery',
    () async {
      final failures = <ConnectionRouteFailure>[];
      final client = AgentKibClient(
        connection: HostConnection.https(_control),
        httpClient: MockClient((_) async => response(_access())),
        publicHttpClientFactory: () =>
            MockClient((_) async => response(_access())),
        enableDirectConnections: true,
        directHttpClientFactory: (_, _) => MockClient((request) async {
          if (endpoint(request) == 'access') return response(_access());
          throw const HandshakeException(private);
        }),
      );
      addTearDown(client.close);
      final subscription = client.routeFailures.listen(failures.add);
      addTearDown(subscription.cancel);
      final access = await client.connect();
      await _until(() => client.routeState == ConnectionRouteState.lan);
      await expectLater(
        client.send(
          ControlContext.from(access, LiveState.fromJson(fixture('live'))),
          text: 'synthetic',
        ),
        throwsA(apiError('connection_failed', outcome: 'unknown')),
      );
      await _until(() => failures.isNotEmpty);
      expect(failures.single.route, ConnectionRouteState.lan);
      expect(failures.single.stage, ConnectionRouteFailureStage.transport);
      expect(failures.single.category, ConnectionRouteFailureCategory.tls);
      await _until(() => client.routeState == ConnectionRouteState.public);
    },
  );

  test(
    'one network probe failure leaves the existing public pool untouched',
    () async {
      final failures = <ConnectionRouteFailure>[];
      var publicProbes = 0;
      final client = AgentKibClient(
        connection: HostConnection.https(_control),
        httpClient: MockClient((_) async => response(fixture('access'))),
        enableDirectConnections: true,
        publicHttpClientFactory: () {
          final healthProbe = publicProbes++ == 0;
          return MockClient((_) async {
            if (healthProbe) throw const SocketException(private);
            return response(fixture('access'));
          });
        },
      );
      addTearDown(client.close);
      final subscription = client.routeFailures.listen(failures.add);
      addTearDown(subscription.cancel);
      await client.connect();
      await client.networkChanged();
      await _until(() => failures.isNotEmpty);
      expect(failures.single.route, ConnectionRouteState.public);
      expect(failures.single.stage, ConnectionRouteFailureStage.networkProbe);
      expect(failures.single.category, ConnectionRouteFailureCategory.network);
      expect(client.routeState, ConnectionRouteState.public);
      expect(
        publicProbes,
        1,
        reason: 'no replacement pool on the first failure',
      );
    },
  );

  test(
    'foreground recovery reports malformed access without losing the grant',
    () async {
      final failures = <ConnectionRouteFailure>[];
      final client = AgentKibClient(
        connection: HostConnection.https(_control),
        httpClient: MockClient((_) async => response(fixture('access'))),
        enableDirectConnections: true,
        publicHttpClientFactory: () =>
            MockClient((_) async => response({'status': 'invalid'})),
      );
      addTearDown(client.close);
      final subscription = client.routeFailures.listen(failures.add);
      addTearDown(subscription.cancel);
      await client.connect();
      client.setForeground(false);
      client.setForeground(true);
      await _until(() => failures.isNotEmpty);
      expect(failures.single.route, ConnectionRouteState.public);
      expect(failures.single.stage, ConnectionRouteFailureStage.recovery);
      expect(
        failures.single.category,
        ConnectionRouteFailureCategory.invalidResponse,
      );
      expect(client.accessState!.approved, true);
      expect(client.routeState, ConnectionRouteState.recovering);
    },
  );
}
