import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const _first = 'https://first.example.test';
const _second = 'https://second.example.test';

List<Map<String, Object?>> _hostAttempts(AppDiagnostics diagnostics) =>
    (diagnostics.snapshot()['events'] as List)
        .cast<Map<String, Object?>>()
        .where((event) => event['channel'] == 'host')
        .toList();

List<Map<String, Object?>> _exportedEvents(AppDiagnostics diagnostics) =>
    ((jsonDecode(diagnostics.exportJson()) as Map)['events'] as List)
        .cast<Map<String, Object?>>();

class _PairingClient extends FakeHostClient {
  _PairingClient(super.connection);
  VoidCallback? beforeAccess;

  @override
  Future<Access> access() async {
    beforeAccess?.call();
    return super.access();
  }

  @override
  Future<Access> pair({
    required String code,
    required String deviceName,
  }) async => identity = Access.fromJson({'status': 'pending'});

  @override
  Future<AccountBinding> bindAccountSession(String sessionId) async =>
      AccountBinding.fromJson({'bound': false});
}

void main() {
  late MemorySecrets secrets;
  late AppDiagnostics diagnostics;

  setUp(() async {
    secrets = MemorySecrets();
    SharedPreferences.setMockInitialValues({});
    diagnostics = AppDiagnostics(
      loadStore: SharedPreferences.getInstance,
      secretStore: secrets,
    );
    await diagnostics.initialize();
    addTearDown(diagnostics.dispose);
  });

  test(
    'two unverified attempts at the same address have separate aliases',
    () async {
      final repository = HostRepository(
        secrets,
        diagnostics: diagnostics,
        clientFactory: (connection, _, _) =>
            FakeHostClient(connection)
              ..identity = Access.fromJson({'status': 'unpaired'}),
      );
      addTearDown(repository.dispose);

      await repository.connect(_first);
      await repository.connect(_first);

      final attempts = _hostAttempts(diagnostics);
      expect(attempts.map((event) => event['state']), [
        'connecting',
        'unavailable',
        'connecting',
        'unavailable',
      ]);
      expect(attempts.first['computer'], isNotNull);
      expect(attempts.first['computer'], attempts[1]['computer']);
      expect(attempts[2]['computer'], attempts.last['computer']);
      expect(attempts.first['computer'], isNot(attempts.last['computer']));
    },
  );

  test(
    'ending a nonselected authorization clears diagnostics immediately',
    () async {
      const old = AccountLogin(
        accountId: 'old-account',
        sessionId: 'old-login',
      );
      const next = AccountLogin(
        accountId: 'new-account',
        sessionId: 'new-login',
      );
      final repository = HostRepository(
        secrets,
        diagnostics: diagnostics,
        accountLogin: () async => next,
        clientFactory: (connection, _, _) => FakeHostClient(connection),
      );
      addTearDown(repository.dispose);
      await repository.connect(_second);
      await repository.adoptLogin();
      repository.saved = [
        const SavedHost(address: _first, name: 'Old computer', login: old),
        ...repository.saved,
      ];
      diagnostics.recordLifecycle(DiagnosticLifecycleState.paused);
      final generation = diagnostics.generation;

      await repository.adoptLogin();

      expect(repository.current?.address, _second);
      expect(
        repository.saved
            .firstWhere((host) => host.address == _first)
            .authorized,
        isFalse,
      );
      expect(diagnostics.generation, greaterThan(generation));
      expect(diagnostics.length, 0);
    },
  );
  test('a verified independent Access associates only its own start', () async {
    final repository = HostRepository(
      secrets,
      diagnostics: diagnostics,
      clientFactory: (connection, _, _) => _PairingClient(connection),
    );
    addTearDown(repository.dispose);

    await repository.connect(_first);
    expect(diagnostics.computerScope(repository.client), isNotNull);

    final events = _exportedEvents(diagnostics);
    final attempts = events
        .where((event) => event['channel'] == 'host')
        .toList();
    final ready = events.singleWhere((event) => event['state'] == 'ready');
    expect(attempts, hasLength(2));
    expect(attempts.first['computer'], ready['computer']);
    expect(attempts.last['computer'], ready['computer']);
  });

  test('an unknown login does not become an independent pairing', () async {
    var signedOut = false;
    final repository = HostRepository(
      secrets,
      diagnostics: diagnostics,
      diagnosticLogin: () => (
        generation: 0,
        signedOut: signedOut,
        accountId: null,
        sessionId: null,
      ),
      clientFactory: (connection, _, _) => _PairingClient(connection),
    );
    addTearDown(repository.dispose);

    await repository.connect(_first);
    expect(repository.access?.approved, isTrue);
    expect(diagnostics.computerScope(repository.client), isNull);

    signedOut = true;
    await repository.refresh();
    final scope = diagnostics.computerScope(repository.client);
    expect(scope, isNotNull);
    diagnostics.recordConnection(
      hostKey: _first,
      state: DiagnosticConnectionState.ready,
      computer: scope,
    );

    final events = _exportedEvents(diagnostics);
    final unverified = events.firstWhere(
      (event) => event['state'] == 'connecting',
    );
    expect(unverified['computer'], isNot(events.last['computer']));
  });

  test(
    'same-address new code retires the old scope even while pending',
    () async {
      late _PairingClient client;
      final repository = HostRepository(
        secrets,
        diagnostics: diagnostics,
        clientFactory: (connection, _, _) =>
            client = _PairingClient(connection),
      );
      addTearDown(repository.dispose);
      await repository.connect(_first);
      final previous = diagnostics.computerScope(client);
      final pairingGeneration = diagnostics.pairingGeneration;
      expect(previous, isNotNull);

      await repository.pair('12345678', 'Synthetic phone');
      expect(repository.access?.status, 'pending');
      expect(diagnostics.pairingGeneration, pairingGeneration + 1);
      expect(diagnostics.computerScope(client), isNull);

      client.identity = approvedAccess();
      await repository.refresh();
      final scope = diagnostics.computerScope(client);
      expect(scope, isNotNull);
      expect(identical(scope, previous), isFalse);
      diagnostics.recordConnection(
        hostKey: _first,
        state: DiagnosticConnectionState.ready,
        computer: scope,
      );

      final events = _exportedEvents(diagnostics);
      final old = events.singleWhere(
        (event) => event['state'] == 'connected' && event['channel'] == 'host',
      );
      expect(old['computer'], isNot(events.last['computer']));
    },
  );

  test(
    'late login synchronization cannot reverify Access cleared while saving',
    () async {
      final writingIndex = Completer<void>();
      final releaseIndex = Completer<void>();
      final readLogin = Completer<void>();
      String? session;
      const login = AccountLogin(accountId: 'account-a', sessionId: 'login-a');
      secrets.beforeWrite = (key, _) async {
        if (key == 'host.index.v1' && !writingIndex.isCompleted) {
          writingIndex.complete();
          await releaseIndex.future;
        }
      };
      final repository = HostRepository(
        secrets,
        diagnostics: diagnostics,
        diagnosticLogin: () => (
          generation: 0,
          signedOut: false,
          accountId: login.accountId,
          sessionId: session,
        ),
        accountLogin: () async {
          session = login.sessionId;
          if (!readLogin.isCompleted) readLogin.complete();
          return login;
        },
        clientFactory: (connection, _, _) => _PairingClient(connection),
      );
      addTearDown(repository.dispose);

      final connected = repository.connect(_first);
      await writingIndex.future;
      diagnostics.clear();
      releaseIndex.complete();
      await connected;
      await readLogin.future;
      await Future<void>.delayed(Duration.zero);

      expect(repository.access?.approved, isTrue);
      expect(diagnostics.computerScope(repository.client), isNull);

      await repository.refresh();
      expect(diagnostics.computerScope(repository.client), isNotNull);
    },
  );
  test(
    'a late login lookup can only link the attempt that requested it',
    () async {
      const login = AccountLogin(accountId: 'owner', sessionId: 'login');
      final first = Completer<AccountLogin>(),
          second = Completer<AccountLogin>();
      var lookups = 0;
      String? session;
      final repository = HostRepository(
        secrets,
        diagnostics: diagnostics,
        diagnosticLogin: () => (
          generation: 0,
          signedOut: false,
          accountId: login.accountId,
          sessionId: session,
        ),
        accountLogin: () => (lookups++ == 0 ? first : second).future,
        clientFactory: (connection, _, _) => _PairingClient(connection),
      );
      addTearDown(repository.dispose);

      await repository.connect(_first);
      await repository.connect(_second);
      expect(lookups, 2);
      session = login.sessionId;
      first.complete(login);
      await Future<void>.delayed(Duration.zero);
      expect(diagnostics.computerScope(repository.client), isNull);

      second.complete(login);
      await Future<void>.delayed(Duration.zero);
      final scope = diagnostics.computerScope(repository.client);
      expect(scope, isNotNull);
      diagnostics.recordConnection(
        hostKey: _second,
        state: DiagnosticConnectionState.ready,
        computer: scope,
      );

      final events = _exportedEvents(diagnostics);
      final starts = events
          .where((event) => event['state'] == 'connecting')
          .toList();
      expect(starts, hasLength(2));
      expect(starts.first['computer'], isNot(events.last['computer']));
      expect(starts.last['computer'], events.last['computer']);
    },
  );
  test(
    'an observed device change uses the same verified read without linking its old start',
    () async {
      late _PairingClient client;
      final repository = HostRepository(
        secrets,
        diagnostics: diagnostics,
        clientFactory: (connection, _, _) =>
            client = _PairingClient(connection),
      );
      addTearDown(repository.dispose);
      await repository.connect(_first);
      final oldScope = diagnostics.computerScope(client);
      expect(oldScope, isNotNull);

      client.beforeAccess = () {
        client.identity = approvedAccess('new-phone-pairing');
        repository.synchronizeAccess();
      };
      await repository.resume();

      final scope = diagnostics.computerScope(client);
      expect(scope, isNotNull);
      expect(identical(scope, oldScope), isFalse);
      final attempts = _exportedEvents(
        diagnostics,
      ).where((event) => event['channel'] == 'host').toList();
      expect(attempts, hasLength(4));
      expect(attempts[2]['state'], 'connecting');
      expect(attempts.last['state'], 'connected');
      expect(attempts[2]['computer'], isNot(attempts.last['computer']));
    },
  );
  test(
    'a successful pair POST loses its access read without retaining the old scope',
    () async {
      late AgentKibClient client;
      final pairingReads = <String>[];
      var posted = false, failedRead = false;
      DiagnosticComputerScope? scopeWhenPosting;
      final repository = HostRepository(
        secrets,
        diagnostics: diagnostics,
        clientFactory: (connection, credentials, pending) =>
            client = AgentKibClient(
              connection: connection,
              credentialStore: credentials,
              pendingStore: pending,
              httpClient: MockClient((request) async {
                final route = request.url.pathSegments.last;
                if (request.method == 'POST' && route == 'pair') {
                  pairingReads.add('POST pair');
                  scopeWhenPosting = diagnostics.computerScope(client);
                  posted = true;
                  return http.Response('{}', 200);
                }
                if (route == 'access') {
                  if (posted) {
                    pairingReads.add('GET access');
                    if (!failedRead) {
                      failedRead = true;
                      return http.Response(
                        '{"error":"connection_failed"}',
                        503,
                      );
                    }
                  }
                  return http.Response(jsonEncode(approvedAccess().json), 200);
                }
                return http.Response('{"sessions":[],"workspaces":[]}', 200);
              }),
            ),
      );
      addTearDown(repository.dispose);
      await repository.connect(_first);
      final oldScope = diagnostics.computerScope(client);
      expect(oldScope, isNotNull);

      await expectLater(
        repository.pair('12345678', 'Synthetic phone'),
        throwsA(
          isA<ApiException>().having(
            (error) => error.statusCode,
            'status',
            503,
          ),
        ),
      );
      expect(pairingReads, ['POST pair', 'GET access']);
      expect(scopeWhenPosting, isNull);
      expect(diagnostics.computerScope(client), isNull);

      await repository.refresh();
      final freshScope = diagnostics.computerScope(client);
      expect(freshScope, isNotNull);
      expect(identical(freshScope, oldScope), isFalse);
      expect(pairingReads, ['POST pair', 'GET access', 'GET access']);
      diagnostics.recordConnection(
        hostKey: _first,
        state: DiagnosticConnectionState.ready,
        computer: freshScope,
      );
      final events = _exportedEvents(diagnostics);
      final old = events.singleWhere(
        (event) => event['state'] == 'connected' && event['channel'] == 'host',
      );
      expect(old['computer'], isNot(events.last['computer']));
    },
  );
}
