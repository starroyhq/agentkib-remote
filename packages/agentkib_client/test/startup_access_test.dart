import 'dart:async';
import 'dart:io' show HttpDate;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  final connection = HostConnection.https(
    Uri.parse('https://host.example.invalid'),
  );

  test('paired access waits for runtime and shares both retries', () async {
    final store = MemoryCredentialStore();
    await store.write(
      connection.storageKey,
      HostCredentials(
        cookies: [
          const StoredCookie(
            name: 'session',
            value: 'synthetic-pairing',
            host: 'host.example.invalid',
            secure: true,
          ),
        ],
      ),
    );
    final stopwatch = Stopwatch()..start();
    final requested = <Duration>[];
    final client = AgentKibClient(
      connection: connection,
      credentialStore: store,
      httpClient: MockClient((request) async {
        expect((request.method, endpoint(request)), ('GET', 'access'));
        expect(request.headers['cookie'], 'session=synthetic-pairing');
        requested.add(stopwatch.elapsed);
        if (requested.length <= 2) {
          return response(
            {'error': 'runtime_unavailable'},
            status: 503,
            headers: {'retry-after': '1'},
          );
        }
        return response({...fixture('access'), 'bootId': 'new-boot'});
      }),
    );
    addTearDown(client.close);

    final results = await Future.wait([client.connect(), client.access()]);
    for (final access in results) {
      expect(access.approved, isTrue);
      expect(access.bootId, 'new-boot');
      expect(access.device?.id, 'device-fixture');
      expect(access.device?.approve, isTrue);
    }
    expect(requested, hasLength(3));
    for (var i = 1; i < requested.length; i++) {
      expect(
        requested[i] - requested[i - 1],
        greaterThanOrEqualTo(const Duration(milliseconds: 950)),
      );
    }
  });

  test('access returns runtime unavailability after two retries', () async {
    var calls = 0;
    final client = AgentKibClient(
      connection: connection,
      httpClient: MockClient((request) async {
        expect((request.method, endpoint(request)), ('GET', 'access'));
        calls++;
        return response({'error': 'runtime_unavailable'}, status: 503);
      }),
    );
    addTearDown(client.close);

    await expectLater(
      client.connect(),
      throwsA(apiError('runtime_unavailable')),
    );
    expect(calls, 3);
  });

  for (final (status, code, expectedAccess) in [
    (401, 'access_ended', 'ended'),
    (401, 'account_login_required', 'unpaired'),
    (403, 'forbidden', 'approved'),
    (500, 'request_failed', 'approved'),
    (500, 'runtime_unavailable', 'approved'),
    (503, 'request_failed', 'approved'),
    (503, 'runtime_unavailable', 'approved'),
  ]) {
    test('access never retries $status $code', () async {
      var calls = 0;
      final client = AgentKibClient(
        connection: connection,
        httpClient: MockClient((request) async {
          expect((request.method, endpoint(request)), ('GET', 'access'));
          if (calls++ == 0) return response(fixture('access'));
          return response(
            {'error': code},
            status: status,
            headers: {'retry-after': '1'},
          );
        }),
      );
      addTearDown(client.close);

      await client.connect();
      await expectLater(client.access(), throwsA(apiError(code)));
      expect(calls, 2);
      expect(client.accessState?.status, expectedAccess);
    });
  }

  test('logout fences a cold connection already in startup backoff', () async {
    final retryDelayRead = Completer<void>();
    final now = DateTime.utc(2026, 11, 29);
    var accessCalls = 0;
    final client = AgentKibClient(
      connection: connection,
      now: () {
        if (!retryDelayRead.isCompleted) retryDelayRead.complete();
        return now;
      },
      httpClient: MockClient((request) async {
        expect((request.method, endpoint(request)), ('GET', 'access'));
        accessCalls++;
        return response(
          {'error': 'runtime_unavailable'},
          status: 503,
          headers: {
            'retry-after': HttpDate.format(now.add(const Duration(seconds: 1))),
          },
        );
      }),
    );
    addTearDown(client.close);

    final checked = expectLater(
      client.connect(),
      throwsA(apiError('stale_response')),
    );
    await retryDelayRead.future;
    await client.logout();
    await checked;
    expect(accessCalls, 1);
    expect(client.accessState?.status, 'ended');
  });
}
