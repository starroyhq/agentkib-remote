import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_repository_test.dart' as fixture;
import 'support/fakes.dart';

const _deviceId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _session = '11111111-1111-4111-8111-111111111111';
final _origin = Uri.https('$_deviceId.control.remote.agentkib.com');
const _phase = DiagnosticLifecycleState.paused;

Json _directory({bool revoked = false, bool online = true}) => {
  'devices': [
    {
      'deviceId': _deviceId,
      if (!revoked) 'controlHost': _origin.host,
      'online': online,
      'revoked': revoked,
    },
  ],
};

class _Server {
  Json directory = _directory();
  Future<http.Response>? nextDirectory;
  final deleteDispatched = Completer<String>();
  final deleteReply = Completer<http.Response>();

  Future<http.Response> respond(http.Request request) async {
    if (fixture.isLogin(request)) return fixture.response(fixture.tokens());
    final path = request.url.path;
    if (request.method == 'DELETE') {
      deleteDispatched.complete(path);
      return deleteReply.future;
    }
    if (path == '/v1/account/sessions') {
      return fixture.response({
        'sessions': [
          {'id': _session, 'current': true},
        ],
      });
    }
    if (path == '/v1/account/devices') {
      final next = nextDirectory;
      nextDirectory = null;
      if (next != null) return next;
      return fixture.response(directory);
    }
    throw StateError('Unexpected account request');
  }
}

Future<
  ({
    AccountRepository account,
    AppDiagnostics diagnostics,
    HostRepository host,
    _Server server,
  })
>
_mountAccount() async {
  final storage = fixture.MemorySecretStore(), server = _Server();
  SharedPreferences.setMockInitialValues({});
  final diagnostics = AppDiagnostics(
    loadStore: SharedPreferences.getInstance,
    secretStore: storage,
  );
  await diagnostics.initialize();
  final account = AccountRepository(
    config: fixture.config,
    store: storage,
    client: MockClient(server.respond),
  );
  await account.initialize();
  final container = ProviderContainer(
    overrides: [
      configProvider.overrideWithValue(fixture.config),
      secretStoreProvider.overrideWithValue(storage),
      diagnosticsProvider.overrideWithValue(diagnostics),
      accountProvider.overrideWith((_) => account),
    ],
  );
  addTearDown(diagnostics.dispose);
  addTearDown(container.dispose);
  final host = container.read(hostProvider);
  await host.savedComputersReady;
  await account.login(username: 'account_a', password: 'synthetic password');
  await pumpEventQueue();
  expect(account.diagnosticLogin.sessionId, _session);
  return (
    account: account,
    diagnostics: diagnostics,
    host: host,
    server: server,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'only the first current directory revocation clears diagnostics',
    () async {
      final (:account, :diagnostics, :host, :server) = await _mountAccount();
      expect(host.current, isNull);
      final client = FakeHostClient(HostConnection.https(_origin));
      addTearDown(client.close);
      final scope = diagnostics.verifyComputer(
        client,
        deviceId: client.identity!.device!.id,
        login: (accountId: 'account_a', sessionId: _session),
      );
      expect(scope, isNotNull);
      diagnostics.recordConnection(
        hostKey: _origin.origin,
        state: DiagnosticConnectionState.connected,
        computer: scope,
      );
      final previous = diagnostics.captureExport();
      final generation = diagnostics.generation;

      final staleRevocation = Completer<http.Response>();
      server.nextDirectory = staleRevocation.future;
      final olderRead = account.devices();
      await pumpEventQueue();
      expect(server.nextDirectory, isNull);
      server.directory = _directory(online: false);
      await account.devices();
      staleRevocation.complete(fixture.response(_directory(revoked: true)));
      await olderRead;
      expect(account.cachedDevices.single.revoked, isFalse);
      expect(account.cachedDevices.single.online, isFalse);
      expect(previous.isCurrent(), isTrue);
      expect(diagnostics.generation, generation);

      server.directory = _directory(revoked: true, online: false);
      await account.devices();
      expect(account.cachedDevices.single.revoked, isTrue);
      expect(account.cachedDevices.single.connectionUri, isNull);
      expect(account.isDiagnosticOriginRetired(_origin), isTrue);
      expect(previous.isCurrent(), isFalse);
      expect(diagnostics.computerScope(client), isNull);
      expect(diagnostics.generation, generation + 1);
      expect(diagnostics.length, 0);

      diagnostics.recordLifecycle(_phase);
      final fresh = diagnostics.captureExport();
      await account.devices();
      server.directory = {'devices': []};
      await account.devices();
      server.directory = _directory(revoked: true, online: false);
      await account.devices();
      expect(diagnostics.generation, generation + 1);
      expect(fresh.isCurrent(), isTrue);
      expect(diagnostics.length, 1);
    },
  );

  test(
    'local revoke and directory confirmation retire the same scope once',
    () async {
      final (:account, :diagnostics, :server, host: _) = await _mountAccount();
      diagnostics.recordLifecycle(_phase);
      final previous = diagnostics.captureExport();
      final generation = diagnostics.generation;

      final revoke = account.revokeDevice(_deviceId);
      expect(
        await server.deleteDispatched.future,
        '/v1/account/devices/$_deviceId',
      );
      expect(previous.isCurrent(), isFalse);
      expect(account.isDiagnosticOriginRetired(_origin), isTrue);
      expect(diagnostics.generation, generation + 1);
      diagnostics.recordLifecycle(_phase);
      final fresh = diagnostics.captureExport();
      server.directory = _directory(revoked: true, online: false);
      await account.devices();
      server.deleteReply.complete(fixture.response({'ok': true}));
      await revoke;
      expect(fresh.isCurrent(), isTrue);
      expect(diagnostics.generation, generation + 1);
      expect(diagnostics.length, 1);
    },
  );

  test(
    'a delayed account deletion response preserves newly recorded diagnostics',
    () async {
      final (:account, :diagnostics, :server, host: _) = await _mountAccount();
      diagnostics.recordLifecycle(_phase);
      final previous = diagnostics.captureExport();
      final generation = diagnostics.generation;

      final deletion = account.deleteAccount();
      expect(await server.deleteDispatched.future, '/v1/account');
      expect(account.profile, isNotNull);
      expect(account.diagnosticLogin.accountId, isNull);
      expect(previous.isCurrent(), isFalse);
      expect(diagnostics.generation, generation + 1);

      diagnostics.clear();
      diagnostics.recordLifecycle(_phase);
      final fresh = diagnostics.captureExport();
      server.deleteReply.complete(fixture.response({'ok': true}));
      await deletion;

      expect(account.profile, isNull);
      expect(fresh.isCurrent(), isTrue);
      expect(diagnostics.generation, generation + 2);
      expect(diagnostics.length, 1);
    },
  );
}
