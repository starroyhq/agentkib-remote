import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

List<Map<String, Object?>> _attempts(AppDiagnostics log) =>
    (log.snapshot()['events'] as List)
        .cast<Map<String, Object?>>()
        .where((event) => event.containsKey('attempt'))
        .toList();

void main() {
  testWidgets('cold access failure is logged and retries a saved pairing', (
    tester,
  ) async {
    List<Map<String, Object?>> hostAttempts(AppDiagnostics log) =>
        _attempts(log).where((event) => event['channel'] == 'host').toList();

    const address = 'https://synthetic.example.test';
    final store = MemorySecrets();
    await store.write(
      'host.index.v1',
      jsonEncode([
        const SavedHost(address: address, name: 'Synthetic').toJson(),
      ]),
    );
    final log = AppDiagnostics();
    final requests = <(String, String)>[];
    final first = Completer<http.Response>();
    final host = HostRepository(
      store,
      diagnostics: log,
      clientFactory: (connection, credentials, pending) => AgentKibClient(
        connection: connection,
        credentialStore: credentials,
        pendingStore: pending,
        requestTimeout: const Duration(milliseconds: 50),
        httpClient: MockClient((request) async {
          requests.add((request.method, request.url.pathSegments.last));
          if (requests.length == 1) return first.future;
          final data = request.url.pathSegments.last == 'access'
              ? approvedAccess().json
              : {'sessions': [], 'workspaces': []};
          return http.Response(jsonEncode(data), 200);
        }),
      ),
    );
    addTearDown(host.dispose);
    addTearDown(log.dispose);
    await host.initialize();
    await tester.pump();
    expect(hostAttempts(log).single['state'], 'connecting');
    await tester.pump(const Duration(milliseconds: 55));

    final failed = hostAttempts(log);
    expect(failed.map((event) => event['state']), [
      'connecting',
      'disconnected',
    ]);
    expect(failed.last['attempt'], failed.first['attempt']);
    expect(failed.last['code'], 'request_timeout');
    expect(failed.last['phase'], 'connect');
    expect(failed.last['route'], 'public');
    expect(failed.last['elapsedMs'], isA<int>());
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(hostAttempts(log).map((event) => event['state']), [
      'connecting',
      'disconnected',
      'connecting',
      'connected',
    ]);
    expect(hostAttempts(log).last['attempt'], isNot(failed.last['attempt']));
    expect(requests, [
      ('GET', 'access'),
      ('GET', 'access'),
      ('GET', 'catalog'),
      ('GET', 'stream'),
    ]);
    first.complete(http.Response('{}', 200));
    await tester.pump();
    expect(hostAttempts(log), hasLength(4));
    expect(log.exportJson(), isNot(contains(address)));
  });

  test(
    'connection attempt metadata survives restart, using only allowed fields',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final log = AppDiagnostics(loadStore: () async => prefs);
      addTearDown(log.dispose);
      await log.initialize();
      log.recordConnectionAttempt(
        attemptId: log.nextConnectionAttempt(),
        hostKey: 'https://private.example.test',
        sessionKey: 'private-session-id',
        channel: DiagnosticConnectionChannel.conversation,
        state: DiagnosticConnectionState.disconnected,
        phase: StreamDisconnectPhase.firstBytes,
        route: ConnectionRouteState.lan,
        elapsedMs: 1200,
        reason: 'stream_first_bytes_timeout',
        httpStatus: 200,
        retryDelayMs: 2000,
      );
      await Future<void>.delayed(Duration.zero);
      final copied = AppDiagnostics(loadStore: () async => prefs);
      addTearDown(copied.dispose);
      await copied.initialize();
      expect(_attempts(copied), _attempts(log));
      expect(
        _attempts(copied).single['attempt'],
        matches(r'^attempt-[0-9a-f]{16}$'),
      );
      expect(copied.exportJson(), isNot(contains('private')));
    },
  );
}
