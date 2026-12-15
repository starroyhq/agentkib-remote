import 'dart:async';
import 'dart:convert';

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
const _otherDeviceId = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _thirdDeviceId = 'cccccccccccccccccccccccccccccccc';
const _session = '11111111-1111-4111-8111-111111111111';
const _tableKey = 'diagnostics.computerAliases.v1';
final _origin = Uri.https('$_deviceId.control.remote.agentkib.com');
const _phase = DiagnosticLifecycleState.paused;

enum _DirectoryReadStart { beforeDispatch, whileInFlight, afterResponse }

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

Json _coldDirectory({required bool revokedWhileStopped}) => {
  'devices': [
    (_directory(revoked: true)['devices'] as List<Json>).single,
    {
      'deviceId': _otherDeviceId,
      'controlHost': '$_otherDeviceId.control.remote.agentkib.com',
      'online': true,
      'revoked': false,
    },
    {'deviceId': _thirdDeviceId, 'revoked': revokedWhileStopped},
  ],
};

class _Server {
  Json directory = _directory();
  Future<http.Response>? nextDirectory;
  Future<http.Response> Function(String path)? nextDelete;
  final deleteDispatched = Completer<String>();
  final deleteReply = Completer<http.Response>();

  Future<http.Response> respond(http.Request request) async {
    if (fixture.isLogin(request)) return fixture.response(fixture.tokens());
    final path = request.url.path;
    if (path == '/v1/auth/logout') return fixture.response({'ok': true});
    if (request.method == 'DELETE') {
      if (nextDelete case final respondToDelete?) {
        nextDelete = null;
        return respondToDelete(path);
      }
      deleteDispatched.complete(path);
      return deleteReply.future;
    }
    if (path == '/v1/account') return fixture.response(fixture.account());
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
_mountAccount({
  fixture.MemorySecretStore? retainedStorage,
  _Server? retainedServer,
  bool signIn = true,
  bool restoreFirst = true,
}) async {
  final storage = retainedStorage ?? fixture.MemorySecretStore();
  final server = retainedServer ?? _Server();
  if (retainedStorage == null) SharedPreferences.setMockInitialValues({});
  final diagnostics = AppDiagnostics(
    loadStore: SharedPreferences.getInstance,
    secretStore: storage,
  );
  final restoring = diagnostics.initialize();
  if (restoreFirst) await restoring;
  final account = AccountRepository(
    config: fixture.config,
    store: storage,
    client: MockClient(server.respond),
  );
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
  await account.initialize();
  if (signIn) {
    await account.login(username: 'account_a', password: 'synthetic password');
    await pumpEventQueue();
    expect(account.diagnosticLogin.sessionId, _session);
  }
  return (
    account: account,
    diagnostics: diagnostics,
    host: host,
    server: server,
  );
}

void _recordSendFailure(AppDiagnostics diagnostics) {
  final client = FakeHostClient(
    HostConnection.https(
      Uri.https('$_otherDeviceId.control.remote.agentkib.com'),
    ),
  );
  addTearDown(client.close);
  final scope = diagnostics.verifyComputer(
    client,
    deviceId: client.identity!.device!.id,
    login: (accountId: 'account_a', sessionId: _session),
  );
  expect(scope, isNotNull);
  diagnostics.recordReceipt(
    hostKey: client.connection.baseUri.origin,
    sessionKey: 'synthetic-activity',
    operation: DiagnosticOperation.send,
    outcome: DiagnosticReceiptOutcome.unknown,
    computer: scope,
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

  for (final (name, readStart, directory) in [
    (
      'a read started before dispatch',
      _DirectoryReadStart.beforeDispatch,
      _directory(),
    ),
    (
      'a read started before the DELETE returned',
      _DirectoryReadStart.whileInFlight,
      _directory(),
    ),
    (
      'a directory without the target',
      _DirectoryReadStart.afterResponse,
      {'devices': <Json>[]},
    ),
    (
      'a row without an explicit revocation state',
      _DirectoryReadStart.afterResponse,
      {
        'devices': [
          {'deviceId': _deviceId, 'online': true, 'controlHost': _origin.host},
        ],
      },
    ),
    (
      'conflicting rows including a confirmed revocation',
      _DirectoryReadStart.afterResponse,
      {
        'devices': [
          {'deviceId': _deviceId, 'revoked': false},
          {'deviceId': _deviceId, 'revoked': true},
        ],
      },
    ),
  ]) {
    test('$name does not settle an unknown DELETE as active', () async {
      final (:account, :diagnostics, :server, host: _) = await _mountAccount();
      final directoryReply = Completer<http.Response>();
      Future<List<AccountDevice>> startRead() {
        server.nextDirectory = directoryReply.future;
        return account.devices();
      }

      Future<List<AccountDevice>>? reading;
      if (readStart == _DirectoryReadStart.beforeDispatch) {
        reading = startRead();
        await pumpEventQueue();
        expect(server.nextDirectory, isNull);
      }

      final revoking = account.revokeDevice(_deviceId);
      final unknown = expectLater(revoking, throwsA(isA<AccountException>()));
      expect(
        await server.deleteDispatched.future,
        '/v1/account/devices/$_deviceId',
      );
      if (readStart == _DirectoryReadStart.whileInFlight) {
        reading = startRead();
        await pumpEventQueue();
        expect(server.nextDirectory, isNull);
      }
      server.deleteReply.complete(
        fixture.response({'error': 'unavailable'}, 503),
      );
      await unknown;
      expect(account.uncertain, isTrue);
      _recordSendFailure(diagnostics);
      final afterDispatch = diagnostics.captureExport();
      final generation = diagnostics.generation;

      reading ??= startRead();
      directoryReply.complete(fixture.response(directory));
      await reading;
      expect(account.isDiagnosticOriginRetired(_origin), isTrue);
      server.directory = _directory(revoked: true);
      await account.devices();

      expect(account.cachedDevices.single.revoked, isTrue);
      expect(afterDispatch.isCurrent(), isTrue);
      expect(diagnostics.generation, generation);
      expect(diagnostics.exportJson(), contains('sendFailureEvents'));
    });
  }

  test(
    'a refused second DELETE cannot restore the older dispatch settled by the directory',
    () async {
      final (:account, :diagnostics, :server, host: _) = await _mountAccount();
      const path = '/v1/account/devices/$_deviceId';
      final first = account.revokeDevice(_deviceId);
      final unknown = expectLater(first, throwsA(isA<AccountException>()));
      expect(await server.deleteDispatched.future, path);
      server.deleteReply.complete(
        fixture.response({'error': 'unavailable'}, 503),
      );
      await unknown;
      await account.refresh();

      final activeReply = Completer<http.Response>();
      server.nextDirectory = activeReply.future;
      final reading = account.devices();
      await pumpEventQueue();
      expect(server.nextDirectory, isNull);

      final secondDispatched = Completer<String>();
      final secondReply = Completer<http.Response>();
      server.nextDelete = (path) {
        secondDispatched.complete(path);
        return secondReply.future;
      };
      final second = account.revokeDevice(_deviceId);
      final refused = expectLater(second, throwsA(isA<AccountException>()));
      expect(await secondDispatched.future, path);
      _recordSendFailure(diagnostics);
      final beforeExternalRevoke = diagnostics.captureExport();
      final generation = diagnostics.generation;

      activeReply.complete(fixture.response(_directory()));
      await reading;
      expect(account.isDiagnosticOriginRetired(_origin), isTrue);
      secondReply.complete(fixture.response({'error': 'refused'}, 403));
      await refused;
      final retiredAfterRefusal = account.isDiagnosticOriginRetired(_origin);
      expect(beforeExternalRevoke.isCurrent(), isTrue);

      server.directory = _directory(revoked: true);
      await account.devices();
      expect(beforeExternalRevoke.isCurrent(), isFalse);
      expect(diagnostics.generation, generation + 1);
      expect(retiredAfterRefusal, isFalse);
      expect(diagnostics.hasEvents, isFalse);
    },
  );

  for (final (readBeforeDeletion, newRevocation) in [
    (true, true),
    (false, true),
    (false, false),
  ]) {
    test(
      'directory while account deletion awaits reply '
      '(started before deletion: $readBeforeDeletion, new revocation: $newRevocation)',
      () async {
        SharedPreferences.setMockInitialValues({});
        final secrets = fixture.MemorySecretStore();
        final server = _Server()
          ..directory = _coldDirectory(revokedWhileStopped: false);
        final (
          :account,
          :diagnostics,
          host: _,
          server: _,
        ) = await _mountAccount(
          retainedStorage: secrets,
          retainedServer: server,
        );
        expect(jsonDecode(secrets.values[_tableKey]!)['revokedCount'], 1);
        final directoryReply = Completer<http.Response>();
        server.nextDirectory = directoryReply.future;
        Future<List<AccountDevice>>? reading;
        if (readBeforeDeletion) {
          reading = account.devices();
          await pumpEventQueue();
          expect(server.nextDirectory, isNull);
        }

        _recordSendFailure(diagnostics);
        final beforeDelete = diagnostics.captureExport();
        final deleting = account.deleteAccount();
        final refused = expectLater(deleting, throwsA(isA<AccountException>()));
        expect(await server.deleteDispatched.future, '/v1/account');
        expect(beforeDelete.isCurrent(), isFalse);
        expect(diagnostics.hasEvents, isFalse);
        final dispatchedGeneration = diagnostics.generation;
        _recordSendFailure(diagnostics);
        final afterDispatch = diagnostics.captureExport();
        expect(afterDispatch.document, contains('sendFailureEvents'));

        reading ??= account.devices();
        server.directory = _coldDirectory(revokedWhileStopped: newRevocation);
        directoryReply.complete(fixture.response(server.directory));
        await reading;
        expect(account.cachedDevices.last.revoked, newRevocation);
        expect(account.busy, isTrue);
        final snapshotValidBeforeReply = afterDispatch.isCurrent();
        final hadFailuresBeforeReply = diagnostics.exportJson().contains(
          'sendFailureEvents',
        );
        diagnostics.recordLifecycle(_phase);
        final afterDirectory = diagnostics.captureExport();

        server.deleteReply.complete(
          fixture.response({'error': 'refused'}, 403),
        );
        await refused;
        await account.devices();
        await pumpEventQueue();
        expect(account.diagnosticLogin.sessionId, _session);
        expect(snapshotValidBeforeReply, !newRevocation);
        expect(hadFailuresBeforeReply, !newRevocation);
        expect(afterDirectory.isCurrent(), isTrue);
        expect(
          diagnostics.generation,
          dispatchedGeneration + (newRevocation ? 1 : 0),
        );
        expect(diagnostics.length, newRevocation ? 1 : 2);
        expect(
          jsonDecode(secrets.values[_tableKey]!)['revokedCount'],
          newRevocation ? 2 : 1,
        );
      },
    );
  }

  for (final revokedWhileStopped in [false, true]) {
    test(
      'restore login with a new remote revocation=$revokedWhileStopped',
      () async {
        SharedPreferences.setMockInitialValues({});
        final storage = fixture.MemorySecretStore();
        final server = _Server()
          ..directory = _coldDirectory(revokedWhileStopped: false);
        final first = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
        );
        expect(first.account.diagnosticLogin.sessionId, _session);
        expect(first.account.cachedDevices.first.revoked, isTrue);
        _recordSendFailure(first.diagnostics);
        await pumpEventQueue();
        final checkpoint = storage.values[_tableKey]!;
        expect(jsonDecode(checkpoint)['revokedCount'], 1);
        expect(utf8.encode(checkpoint).length, lessThanOrEqualTo(16 * 1024));
        expect(
          checkpoint,
          isNot(
            anyOf(
              contains(_deviceId),
              contains(_otherDeviceId),
              contains(_session),
            ),
          ),
        );
        expect(first.diagnostics.exportJson(), isNot(contains('revokedCount')));

        final readback = Completer<http.Response>();
        server.nextDirectory = readback.future;
        final restored = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
          signIn: false,
        );
        final pendingShare = restored.diagnostics.captureExport();
        expect(restored.diagnostics.length, 1);
        expect(
          restored.diagnostics.exportJson(),
          contains('sendFailureEvents'),
        );
        expect(server.nextDirectory, isNull);
        server.directory = _coldDirectory(
          revokedWhileStopped: revokedWhileStopped,
        );
        readback.complete(fixture.response(server.directory));
        await pumpEventQueue();
        expect(restored.account.diagnosticLogin.sessionId, _session);
        expect(
          restored.account.cachedDevices.last.revoked,
          revokedWhileStopped,
        );
        expect(pendingShare.isCurrent(), !revokedWhileStopped);
        expect(restored.diagnostics.length, revokedWhileStopped ? 0 : 1);
        expect(
          restored.diagnostics.exportJson().contains('sendFailureEvents'),
          !revokedWhileStopped,
        );
        restored.diagnostics.recordLifecycle(_phase);
        final fresh = restored.diagnostics.captureExport();
        await restored.account.devices();
        expect(fresh.isCurrent(), isTrue);
      },
    );
  }

  for (final clearAfterRead in [false, true]) {
    test(
      'the directory arrives before the checkpoint, later clear=$clearAfterRead',
      () async {
        SharedPreferences.setMockInitialValues({});
        final storage = fixture.MemorySecretStore();
        final server = _Server()
          ..directory = _coldDirectory(revokedWhileStopped: false);
        final first = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
        );
        _recordSendFailure(first.diagnostics);
        await pumpEventQueue();

        final checkpointRead = Completer<String?>();
        storage.onRead = (key) async =>
            key == _tableKey ? checkpointRead.future : storage.values[key];
        server.directory = _coldDirectory(revokedWhileStopped: clearAfterRead);
        final restored = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
          signIn: false,
          restoreFirst: false,
        );
        await pumpEventQueue();
        expect(restored.account.cachedDevices.last.revoked, clearAfterRead);
        if (clearAfterRead) restored.diagnostics.clear();
        restored.diagnostics.recordLifecycle(_phase);
        final beforeRestore = restored.diagnostics.captureExport();
        expect(restored.diagnostics.length, 1);

        checkpointRead.complete(storage.values[_tableKey]);
        storage.onRead = null;
        await restored.diagnostics.initialize();
        await pumpEventQueue();
        expect(beforeRestore.isCurrent(), isTrue);
        expect(restored.diagnostics.length, clearAfterRead ? 1 : 2);
        expect(
          restored.diagnostics.exportJson().contains('sendFailureEvents'),
          !clearAfterRead,
        );
        expect(
          jsonDecode(storage.values[_tableKey]!)['revokedCount'],
          clearAfterRead ? 2 : 1,
        );
      },
    );
  }

  test('a fresh login cannot reuse the previous login checkpoint', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = fixture.MemorySecretStore();
    final server = _Server()
      ..directory = _coldDirectory(revokedWhileStopped: false);
    final mounted = await _mountAccount(
      retainedStorage: storage,
      retainedServer: server,
    );
    _recordSendFailure(mounted.diagnostics);
    await pumpEventQueue();
    expect(jsonDecode(storage.values[_tableKey]!)['revokedCount'], 1);

    await mounted.account.logout();
    final readback = Completer<http.Response>();
    server.nextDirectory = readback.future;
    await mounted.account.login(
      username: 'account_a',
      password: 'synthetic password',
    );
    await pumpEventQueue();
    expect(mounted.diagnostics.hasEvents, isFalse);
    expect(jsonDecode(storage.values[_tableKey]!), {
      'version': 1,
      'cleared': true,
    });
    mounted.diagnostics.recordLifecycle(_phase);
    final afterLogin = mounted.diagnostics.captureExport();
    expect(server.nextDirectory, isNull);
    readback.complete(fixture.response(server.directory));
    await pumpEventQueue();
    expect(afterLogin.isCurrent(), isFalse);
    expect(mounted.diagnostics.hasEvents, isFalse);
  });

  test(
    'an unsuccessful account deletion keeps the original directory checkpoint',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = fixture.MemorySecretStore();
      final server = _Server()
        ..directory = _coldDirectory(revokedWhileStopped: false);
      final mounted = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      final previous = mounted.diagnostics.captureExport();
      final deleting = mounted.account.deleteAccount();
      final rejected = expectLater(deleting, throwsA(isA<AccountException>()));
      expect(await server.deleteDispatched.future, '/v1/account');
      expect(previous.isCurrent(), isFalse);
      server.deleteReply.complete(fixture.response({'error': 'rejected'}, 403));
      await rejected;
      _recordSendFailure(mounted.diagnostics);
      await pumpEventQueue();

      final restored = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        signIn: false,
      );
      await pumpEventQueue();
      expect(restored.diagnostics.length, 1);
      expect(restored.diagnostics.exportJson(), contains('sendFailureEvents'));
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
