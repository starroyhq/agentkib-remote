import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_repository_test.dart' as fixture;
import 'support/diagnostic_terminal.dart';
import 'support/fakes.dart';

const _deviceId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _otherDeviceId = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _thirdDeviceId = 'cccccccccccccccccccccccccccccccc';
const _fourthDeviceId = 'dddddddddddddddddddddddddddddddd';
const _fifthDeviceId = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
const _session = '11111111-1111-4111-8111-111111111111';
const _tableKey = 'diagnostics.computerAliases.v1';
final _origin = Uri.https('$_deviceId.control.remote.agentkib.com');
const _phase = DiagnosticLifecycleState.paused;
final _officialRelay = AppConfig(
  apiOrigin: Uri.https('api.agentkib.com'),
  accountOrigin: Uri.https('account.agentkib.com'),
  clientId: 'agentkib-remote-ios',
);
const _revokedReceipt = {
  'revoked': true,
  'certificatesRevoked': 0,
  'certificatesPending': 0,
};

enum _DirectoryReadStart { beforeDispatch, whileInFlight, afterResponse }

enum _StartupEvidence { directory, receipt, checkpoint }

enum _InitialRead { beforeBatch, betweenBatches, afterBatches }

Json _device(String id, {bool revoked = false, bool online = true}) => {
  'deviceId': id,
  if (!revoked) 'controlHost': '$id.control.remote.agentkib.com',
  'online': online && !revoked,
  'revoked': revoked,
};

Json _directory({bool revoked = false, bool online = true}) => {
  'devices': [_device(_deviceId, revoked: revoked, online: online)],
};

Json _coldDirectory({
  bool firstRevoked = true,
  bool secondRevoked = false,
  required bool revokedWhileStopped,
}) => {
  'devices': [
    _device(_deviceId, revoked: firstRevoked),
    _device(_otherDeviceId, revoked: secondRevoked),
    _device(_thirdDeviceId, revoked: revokedWhileStopped),
  ],
};

int? _settledCount(fixture.MemorySecretStore store) {
  final checkpoint = store.values[_tableKey];
  return checkpoint == null
      ? null
      : (jsonDecode(checkpoint) as Map)['revokedCount'] as int?;
}

class _Server {
  Json directory = _directory();
  Future<http.Response>? nextDirectory;
  Future<http.Response> Function(String path)? nextDelete;
  final deleteDispatched = Completer<String>();
  final deleteReply = Completer<http.Response>();

  Future<http.Response> respond(http.Request request) async {
    if (fixture.isLogin(request)) return fixture.response(fixture.tokens());
    final path = request.url.path;
    if (path == '/v1/auth/reauth') return fixture.response({'ok': true});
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
  AppConfig? relay,
  bool signIn = true,
  bool restoreFirst = true,
}) async {
  final storage = retainedStorage ?? fixture.MemorySecretStore();
  final server = retainedServer ?? _Server();
  final config = relay ?? _officialRelay;
  if (retainedStorage == null) SharedPreferences.setMockInitialValues({});
  final diagnostics = AppDiagnostics(
    loadStore: SharedPreferences.getInstance,
    secretStore: storage,
    loadDiagnosticLogin: () =>
        AccountRepository.readDiagnosticLoginContinuity(storage, config),
  );
  final restoring = diagnostics.initialize();
  if (restoreFirst) await restoring;
  final account = AccountRepository(
    config: config,
    store: storage,
    client: MockClient((request) {
      expect(request.url.origin, config.apiOrigin.origin);
      return server.respond(request);
    }),
  );
  final container = ProviderContainer(
    overrides: [
      configProvider.overrideWithValue(config),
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

void _recordSendFailure(
  AppDiagnostics diagnostics, {
  String deviceId = _otherDeviceId,
}) {
  final client = FakeHostClient(
    HostConnection.https(Uri.https('$deviceId.control.remote.agentkib.com')),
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

Json _directoryWithRevocation({
  bool local = false,
  bool independent = false,
  bool later = false,
}) => {
  'devices': [
    _device(_deviceId, revoked: true),
    _device(_otherDeviceId, revoked: local),
    _device(_thirdDeviceId, revoked: later),
    _device(_fourthDeviceId, revoked: independent),
  ],
};

Future<
  ({
    AccountRepository account,
    AppDiagnostics diagnostics,
    _Server server,
    fixture.MemorySecretStore storage,
    Completer<http.Response> directory,
    Future<void> Function() finishCheckpoint,
  })
>
_holdStartupObservations() async {
  SharedPreferences.setMockInitialValues({});
  final storage = fixture.MemorySecretStore();
  final server = _Server()..directory = _directoryWithRevocation();
  final first = await _mountAccount(
    retainedStorage: storage,
    retainedServer: server,
  );
  _recordSendFailure(first.diagnostics, deviceId: _thirdDeviceId);
  await pumpEventQueue();
  final saved = storage.values[_tableKey];
  expect(saved, isNotNull);
  expect(_settledCount(storage), 1);

  final checkpoint = Completer<String?>();
  storage.onRead = (key) async =>
      key == _tableKey ? checkpoint.future : storage.values[key];
  final directory = Completer<http.Response>();
  server.nextDirectory = directory.future;
  final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
    retainedStorage: storage,
    retainedServer: server,
    signIn: false,
    restoreFirst: false,
  );
  await pumpEventQueue();
  expect(server.nextDirectory, isNull);
  expect(account.hasDeviceDirectory, isFalse);
  expect(await account.reauthenticate(password: 'synthetic password'), isTrue);

  return (
    account: account,
    diagnostics: diagnostics,
    server: server,
    storage: storage,
    directory: directory,
    finishCheckpoint: () async {
      storage.onRead = null;
      checkpoint.complete(saved);
      await diagnostics.initialize();
      await pumpEventQueue();
    },
  );
}

List<Object?> _exportedSendFailures(AppDiagnostics diagnostics) =>
    (jsonDecode(diagnostics.exportJson()) as Map)['sendFailureEvents']
        as List? ??
    const [];

http.Response _partialDirectory(
  List<String> revoked, {
  List<String> active = const [],
}) => fixture.response({
  'devices': [
    for (final id in revoked) _device(id, revoked: true),
    for (final id in active) _device(id),
  ],
}, 206);

void _expectPartialContents(
  Map file, {
  required List<String> phases,
  required int sends,
}) {
  final events = (file['events'] as List).cast<Map>();
  expect(
    events
        .where((event) => event['kind'] == 'lifecycle')
        .map((event) => event['state']),
    phases,
  );
  final receipts = events
      .where((event) => event['operation'] == 'send')
      .toList();
  expect(receipts, hasLength(sends));
  expect(file['sendFailureEvents'] ?? [], receipts);
}

Future<void> _expectPartialPersistence(
  AccountRepository account,
  AppDiagnostics diagnostics,
  fixture.MemorySecretStore storage,
  DiagnosticShareProbe share, {
  required bool keepsBetweenBatches,
}) async {
  await pumpEventQueue();
  final phases = [if (keepsBetweenBatches) 'paused', 'resumed'];
  final sends = keepsBetweenBatches ? 1 : 0;
  final document = await share.deliver(
    diagnostics.captureExport(),
    reason: 'the last directory and settled receipt leave the same contents',
  );
  _expectPartialContents(document, phases: phases, sends: sends);
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  _expectPartialContents(
    {
      'events': jsonDecode(prefs.getString('diagnostics.events.v1') ?? '[]'),
      'sendFailureEvents': jsonDecode(
        prefs.getString('diagnostics.sendFailures.v1') ?? '[]',
      ),
    },
    phases: phases,
    sends: sends,
  );
  expect(account.diagnosticCheckpointBound, isFalse);

  final coldPrefs = DiagnosticPreferences({
    for (final key in prefs.getKeys()) key: ?prefs.get(key),
  });
  final coldSecrets = fixture.MemorySecretStore()
    ..values.addAll(storage.values);
  final cold = AppDiagnostics(
    loadStore: () async => coldPrefs,
    secretStore: coldSecrets,
    loadDiagnosticLogin: () => AccountRepository.readDiagnosticLoginContinuity(
      coldSecrets,
      _officialRelay,
    ),
  );
  addTearDown(cold.dispose);
  await cold.initialize();
  _expectPartialContents(
    await share.deliver(
      cold.captureExport(),
      reason: 'cold after incomplete directory',
    ),
    phases: [],
    sends: 0,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final initialRead in _InitialRead.values) {
    for (final split in [false, true]) {
      for (final nextBatchExceedsHistory in [false, true]) {
        test(
          'partial directory advances at the same batch '
          '($initialRead, split=$split, excess=$nextBatchExceedsHistory)',
          () async {
            final (
              :account,
              :diagnostics,
              :server,
              :storage,
              :directory,
              :finishCheckpoint,
            ) = await _holdStartupObservations();
            if (initialRead == _InitialRead.beforeBatch) {
              await finishCheckpoint();
            }
            diagnostics.recordLifecycle(DiagnosticLifecycleState.inactive);
            _recordSendFailure(diagnostics);
            directory.complete(
              _partialDirectory([_thirdDeviceId, if (!split) _fourthDeviceId]),
            );
            await pumpEventQueue();
            expect(account.cachedDevices.last.revoked, isTrue);
            if (split) {
              server.nextDirectory = Future.value(
                _partialDirectory([_fourthDeviceId]),
              );
              await account.devices();
            }
            if (initialRead == _InitialRead.betweenBatches) {
              await finishCheckpoint();
            }
            diagnostics.recordLifecycle(DiagnosticLifecycleState.paused);
            _recordSendFailure(diagnostics);
            final share = DiagnosticShareProbe();
            addTearDown(share.close);
            final held = await share.holdWritten(diagnostics.captureExport());
            addTearDown(held.finish);

            server.nextDirectory = Future.value(
              _partialDirectory([_thirdDeviceId, _fourthDeviceId]),
            );
            await account.devices();
            server.nextDirectory = Future.value(fixture.response({}, 503));
            await expectLater(
              account.devices(),
              throwsA(isA<AccountException>()),
            );
            server.nextDirectory = Future.value(
              _partialDirectory([
                _deviceId,
                if (nextBatchExceedsHistory) _fifthDeviceId,
              ]),
            );
            await account.devices();
            diagnostics.recordLifecycle(DiagnosticLifecycleState.resumed);
            if (initialRead == _InitialRead.afterBatches) {
              await finishCheckpoint();
            }

            final oldFile = await held.finish();
            if (nextBatchExceedsHistory) {
              expect(oldFile, isNull);
            } else if (initialRead != _InitialRead.afterBatches) {
              _expectPartialContents(oldFile!, phases: ['paused'], sends: 1);
            }
            await _expectPartialPersistence(
              account,
              diagnostics,
              storage,
              share,
              keepsBetweenBatches: !nextBatchExceedsHistory,
            );
          },
        );
      }
    }

    for (final receiptFirst in [false, true]) {
      for (final status in [200, 403, 503]) {
        test(
          'partial directory waits for matching dispatch coverage '
          '($initialRead, receipt first=$receiptFirst, DELETE=$status)',
          () async {
            final (
              :account,
              :diagnostics,
              :server,
              :storage,
              :directory,
              :finishCheckpoint,
            ) = await _holdStartupObservations();
            if (initialRead == _InitialRead.beforeBatch) {
              await finishCheckpoint();
            }
            directory.complete(_partialDirectory([], active: [_thirdDeviceId]));
            await pumpEventQueue();
            expect(account.cachedDevices.single.revoked, isFalse);

            final revoke = account
                .revokeDevice(_thirdDeviceId)
                .then<Object?>(
                  (receipt) => receipt,
                  onError: (Object error) => error,
                );
            await server.deleteDispatched.future;
            Future<void> completeReceipt() async {
              if (server.deleteReply.isCompleted) return;
              server.deleteReply.complete(
                status == 200
                    ? fixture.response(_revokedReceipt)
                    : fixture.response({}, status),
              );
              await pumpEventQueue();
            }

            try {
              diagnostics.recordLifecycle(DiagnosticLifecycleState.inactive);
              server.nextDirectory = Future.value(
                _partialDirectory([_thirdDeviceId, _fourthDeviceId]),
              );
              await account.devices();
              if (initialRead == _InitialRead.betweenBatches) {
                await finishCheckpoint();
              }
              diagnostics.recordLifecycle(DiagnosticLifecycleState.paused);
              _recordSendFailure(diagnostics);
              final share = DiagnosticShareProbe();
              addTearDown(share.close);
              final held = await share.holdWritten(diagnostics.captureExport());
              addTearDown(held.finish);

              if (receiptFirst) await completeReceipt();
              server.nextDirectory = Future.value(
                _partialDirectory([_deviceId]),
              );
              await account.devices();
              diagnostics.recordLifecycle(DiagnosticLifecycleState.resumed);
              if (initialRead == _InitialRead.afterBatches) {
                await finishCheckpoint();
              }
              if (!receiptFirst) {
                expect(await held.finish(), isNull);
                _expectPartialContents(
                  await share.deliver(
                    diagnostics.captureExport(),
                    reason:
                        'only settled positions can reach the share channel',
                  ),
                  phases: ['resumed'],
                  sends: 0,
                );
                await completeReceipt();
              }
              await held.finish();
              expect(
                await revoke,
                status == 200
                    ? _revokedReceipt
                    : isA<AccountException>().having(
                        (error) => error.status,
                        'status',
                        status,
                      ),
              );
              await _expectPartialPersistence(
                account,
                diagnostics,
                storage,
                share,
                keepsBetweenBatches: status == 403,
              );
            } finally {
              await completeReceipt();
              if (storage.onRead != null) await finishCheckpoint();
              await revoke;
            }
          },
        );
      }
    }
  }

  for (final checkpointFirst in [false, true]) {
    for (final status in [200, 403, 503]) {
      test('a matched directory cannot release or settle pending coverage '
          '(initial read first=$checkpointFirst, DELETE=$status)', () async {
        final (
          :account,
          :diagnostics,
          :server,
          :storage,
          :directory,
          :finishCheckpoint,
        ) = await _holdStartupObservations();
        directory.complete(fixture.response(server.directory));
        await pumpEventQueue();
        expect(account.cachedDevices[1].revoked, isFalse);
        if (checkpointFirst) await finishCheckpoint();

        final revoke = account.revokeDevice(_otherDeviceId);
        final result = status == 200
            ? expectLater(revoke, completion(_revokedReceipt))
            : expectLater(
                revoke,
                throwsA(
                  isA<AccountException>().having(
                    (error) => error.status,
                    'status',
                    status,
                  ),
                ),
              );
        void completeReceipt() {
          if (server.deleteReply.isCompleted) return;
          server.deleteReply.complete(
            status == 200
                ? fixture.response(_revokedReceipt)
                : fixture.response({'error': 'synthetic'}, status),
          );
        }

        var checkpointFinished = checkpointFirst;
        Future<void> completeCheckpoint() async {
          if (checkpointFinished) return;
          checkpointFinished = true;
          await finishCheckpoint();
        }

        PendingDiagnosticShare? held;
        try {
          await server.deleteDispatched.future;
          _recordSendFailure(diagnostics, deviceId: _thirdDeviceId);
          final share = DiagnosticShareProbe();
          addTearDown(share.close);
          final output = diagnostics.captureExport();
          held = await share.holdWritten(output);
          expect(_exportedSendFailures(diagnostics), hasLength(1));

          server.directory = _directoryWithRevocation(local: true);
          await account.devices();
          diagnostics.recordLifecycle(DiagnosticLifecycleState.resumed);
          await pumpEventQueue();
          expect(account.cachedDevices[1].revoked, isTrue);
          expect(
            _settledCount(storage),
            1,
            reason: 'coverage awaits the receipt',
          );
          expect(await held.finish(), isNull);
          final pending = await share.deliver(
            diagnostics.captureExport(),
            reason:
                'prepare a new file while the local request is still outstanding',
          );
          expect(pending['sendFailureEvents'], isNull);
          expect((pending['events'] as List).single['state'], 'resumed');

          completeReceipt();
          await completeCheckpoint();
          await result;
          await pumpEventQueue();
          final settled = await share.deliver(
            diagnostics.captureExport(),
            reason: 'regenerate after the originating request has an outcome',
          );
          expect(
            (settled['sendFailureEvents'] as List? ?? []),
            hasLength(status == 403 ? 0 : 1),
          );
          expect((settled['events'] as List).last['state'], 'resumed');
          expect(_settledCount(storage), 2);
        } finally {
          completeReceipt();
          await completeCheckpoint();
          await result;
          await held?.finish();
        }
      });
    }
  }

  for (final completeWithExtraRevoke in [false, true]) {
    test('a partial page cannot count an already covered target again '
        '(later complete view adds C=$completeWithExtraRevoke)', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = fixture.MemorySecretStore();
      final server = _Server()..directory = _directoryWithRevocation();
      await _mountAccount(retainedStorage: storage, retainedServer: server);
      expect(_settledCount(storage), 1);
      server.nextDirectory = Future.value(
        fixture.response({
          'devices': [_device(_otherDeviceId), _device(_thirdDeviceId)],
        }, 206),
      );
      final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        signIn: false,
      );
      expect(account.diagnosticCheckpointBound, isFalse);
      Future<void> partial(String id) async {
        server.nextDirectory = Future.value(
          fixture.response({
            'devices': [_device(id, revoked: true)],
          }, 206),
        );
        await account.devices();
      }

      _recordSendFailure(diagnostics);
      await partial(_thirdDeviceId);
      expect(_exportedSendFailures(diagnostics), isEmpty);
      _recordSendFailure(diagnostics);
      final share = DiagnosticShareProbe();
      addTearDown(share.close);
      final pending = await share.holdWritten(diagnostics.captureExport());
      await partial(_deviceId);
      expect(
        diagnostics.length,
        1,
        reason: 'A can be the one old revoked device',
      );
      server.nextDirectory = Future.value(fixture.response({}, 503));
      await expectLater(account.devices(), throwsA(isA<AccountException>()));

      server.directory = _directoryWithRevocation(
        later: true,
        independent: completeWithExtraRevoke,
      );
      await account.devices();
      final oldFile = await pending.finish();
      final regenerated = await share.deliver(
        diagnostics.captureExport(),
        reason: 'full view resolves the partial evidence',
      );
      if (completeWithExtraRevoke) {
        expect(oldFile, isNull);
        expect(regenerated['sendFailureEvents'], isNull);
      } else {
        expect(oldFile?['sendFailureEvents'], hasLength(1));
        expect(regenerated['sendFailureEvents'], hasLength(1));
      }
      expect(account.diagnosticCheckpointBound, isFalse);
      expect(_settledCount(storage), isNull);
    });
  }

  for (final status in [200, 206]) {
    test(
      'a complete view after 206 still proves a new revoke ($status)',
      () async {
        final relay = _Server();
        relay.nextDirectory = Future.value(
          fixture.response(relay.directory, 206),
        );
        final (:account, :diagnostics, :server, host: _) = await _mountAccount(
          retainedServer: relay,
        );
        expect(account.diagnosticCheckpointBound, isFalse);
        await account.devices();
        _recordSendFailure(diagnostics);
        final old = diagnostics.captureExport();
        server.nextDirectory = Future.value(
          fixture.response({
            'devices': [
              _device(_deviceId),
              _device(_thirdDeviceId, revoked: true),
            ],
          }, status),
        );
        await account.devices();
        await pumpEventQueue();

        expect(account.cachedDevices.last.revoked, isTrue);
        expect(account.diagnosticCheckpointBound, isFalse);
        expect(old.isCurrent(), isFalse);
        expect(_exportedSendFailures(diagnostics), isEmpty);
      },
    );
  }

  test(
    'a full view after 206 can recognize an already covered revoke',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = fixture.MemorySecretStore();
      final server = _Server()
        ..directory = _coldDirectory(revokedWhileStopped: false);
      await _mountAccount(retainedStorage: storage, retainedServer: server);
      expect(_settledCount(storage), 1);
      server.nextDirectory = Future.value(
        fixture.response({
          'devices': [_device(_otherDeviceId), _device(_thirdDeviceId)],
        }, 206),
      );
      final mounted = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        signIn: false,
      );
      expect(mounted.account.diagnosticCheckpointBound, isFalse);
      server.nextDirectory = Future.value(
        fixture.response({
          'devices': [
            _device(_otherDeviceId),
            _device(_thirdDeviceId, revoked: true),
          ],
        }, 206),
      );
      _recordSendFailure(mounted.diagnostics);
      await mounted.account.devices();
      expect(_exportedSendFailures(mounted.diagnostics), isEmpty);

      _recordSendFailure(mounted.diagnostics);
      final fresh = mounted.diagnostics.captureExport();
      server.directory = _coldDirectory(revokedWhileStopped: true);
      await mounted.account.devices();
      await pumpEventQueue();

      expect(fresh.isCurrent(), isTrue);
      expect(_exportedSendFailures(mounted.diagnostics), hasLength(1));
      expect(_settledCount(storage), isNull);
      expect(mounted.account.diagnosticCheckpointBound, isFalse);
    },
  );

  for (final directoryFirst in [false, true]) {
    test('refusal leaves the independent directory cut intact '
        '(directory first=$directoryFirst)', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = fixture.MemorySecretStore();
      final (:account, :diagnostics, :server, host: _) = await _mountAccount(
        retainedStorage: storage,
      );
      expect(
        await account.reauthenticate(password: 'synthetic password'),
        isTrue,
      );
      final refusal = expectLater(
        account.revokeDevice(_deviceId),
        throwsA(isA<AccountException>()),
      );
      expect(
        await server.deleteDispatched.future,
        '/v1/account/devices/$_deviceId',
      );
      _recordSendFailure(diagnostics);
      final old = diagnostics.captureExport();

      Future<void> refuse() async {
        server.deleteReply.complete(
          fixture.response({'error': 'refused'}, 403),
        );
        await refusal;
      }

      if (!directoryFirst) await refuse();
      server.directory = _directory(revoked: true);
      await account.devices();
      diagnostics.recordLifecycle(_phase);
      if (directoryFirst) await refuse();
      await account.devices();
      await pumpEventQueue();

      expect(old.isCurrent(), isFalse);
      expect(_exportedSendFailures(diagnostics), isEmpty);
      expect(diagnostics.length, 1);
      expect(_settledCount(storage), 1);
    });
  }

  for (final failsWrite in [false, true]) {
    test('directory-first revoke waits for durable count and can retry locally '
        '(write fails=$failsWrite)', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = fixture.MemorySecretStore();
      final (:account, :diagnostics, :server, host: _) = await _mountAccount(
        retainedStorage: storage,
      );
      expect(
        await account.reauthenticate(password: 'synthetic password'),
        isTrue,
      );
      var returned = false;
      final revoking = account.revokeDevice(_deviceId).then((reply) {
        returned = true;
        return reply;
      });
      expect(
        await server.deleteDispatched.future,
        '/v1/account/devices/$_deviceId',
      );
      _recordSendFailure(diagnostics);
      await pumpEventQueue();
      expect(diagnostics.clearInProgress, isFalse);
      final afterDispatch = diagnostics.captureExport();

      final reached = Completer<void>(), releaseReadback = Completer<void>();
      if (failsWrite) {
        storage.onWrite = (key, value) async {
          if (key == _tableKey &&
              (jsonDecode(value) as Map)['revokedCount'] == 1) {
            throw StateError('synthetic checkpoint failure');
          }
        };
      } else {
        storage.onRead = (key) async {
          if (key == _tableKey &&
              _settledCount(storage) == 1 &&
              !reached.isCompleted) {
            reached.complete();
            await releaseReadback.future;
          }
          return storage.values[key];
        };
      }
      server.directory = _directory(revoked: true);
      await account.devices();
      server.deleteReply.complete(fixture.response(_revokedReceipt));
      if (!failsWrite) {
        try {
          await reached.future;
          await pumpEventQueue();
          expect(_settledCount(storage), 1);
          expect(returned, isFalse, reason: 'readback is still pending');
        } finally {
          releaseReadback.complete();
        }
      }
      expect(await revoking, _revokedReceipt);
      expect(account.diagnosticRevocationUnconfirmed, failsWrite);

      if (failsWrite) {
        expect(_settledCount(storage), isNull);
        expect(diagnostics.clearFailed, isTrue);
        storage.onWrite = null;
        // Local retry must preserve both the post-dispatch preview and the
        // records that will be restored under the verified count.
        diagnostics.clear();
        await pumpEventQueue();
        expect(diagnostics.clearFailed, isFalse);
      }
      expect(_settledCount(storage), 1);
      expect(afterDispatch.isCurrent(), isTrue);

      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      SharedPreferences.setMockInitialValues({
        for (final key in prefs.getKeys()) key: ?prefs.get(key),
      });
      final cold = await _mountAccount(
        retainedStorage: fixture.MemorySecretStore()
          ..values.addAll(storage.values),
        retainedServer: server,
        signIn: false,
      );
      await pumpEventQueue();
      expect(_exportedSendFailures(cold.diagnostics), hasLength(1));
    });
  }

  for (final independent in [false, true]) {
    test('a startup directory predating the receipt applies independent '
        'evidence at its own arrival (independent=$independent)', () async {
      final (
        :account,
        :diagnostics,
        :server,
        storage: _,
        :directory,
        :finishCheckpoint,
      ) = await _holdStartupObservations();
      final revoking = account.revokeDevice(_otherDeviceId);
      expect(
        await server.deleteDispatched.future,
        '/v1/account/devices/$_otherDeviceId',
      );
      _recordSendFailure(diagnostics, deviceId: _thirdDeviceId);
      final afterDispatch = diagnostics.captureExport();
      expect(_exportedSendFailures(diagnostics), hasLength(1));

      server.deleteReply.complete(fixture.response(_revokedReceipt));
      await pumpEventQueue();
      expect(account.isDeviceRevocationConfirmed(_otherDeviceId), isTrue);
      // The held GET captured B before the DELETE, even though it arrives later.
      directory.complete(
        fixture.response(_directoryWithRevocation(independent: independent)),
      );
      await pumpEventQueue();
      expect(account.cachedDevices.last.revoked, independent);
      if (independent) {
        expect(afterDispatch.isCurrent(), isFalse);
        expect(_exportedSendFailures(diagnostics), isEmpty);
      }
      // An event after that observation must survive the later initial read.
      diagnostics.recordLifecycle(_phase);
      await finishCheckpoint();
      expect(await revoking, _revokedReceipt);

      server.nextDirectory = Future.value(
        fixture.response({'error': 'unavailable'}, 503),
      );
      await expectLater(account.devices(), throwsA(isA<AccountException>()));
      expect(afterDispatch.isCurrent(), !independent);
      expect(
        _exportedSendFailures(diagnostics),
        hasLength(independent ? 0 : 1),
      );
      expect(diagnostics.length, independent ? 1 : 2);
    });
  }

  for (final finishBeforeReceipt in [false, true]) {
    test(
      'a preceding independent revoke stays covered across '
      'checkpoint and receipt (checkpoint first=$finishBeforeReceipt)',
      () async {
        final (
          :account,
          :diagnostics,
          :server,
          :storage,
          :directory,
          :finishCheckpoint,
        ) = await _holdStartupObservations();
        directory.complete(
          fixture.response(_directoryWithRevocation(independent: true)),
        );
        await pumpEventQueue();
        expect(account.cachedDevices.last.revoked, isTrue);
        expect(account.cachedDevices[1].revoked, isFalse);

        final revoking = account.revokeDevice(_otherDeviceId);
        expect(
          await server.deleteDispatched.future,
          '/v1/account/devices/$_otherDeviceId',
        );
        _recordSendFailure(diagnostics, deviceId: _thirdDeviceId);
        if (finishBeforeReceipt) {
          await finishCheckpoint();
          expect(_settledCount(storage), 2);
        }
        server.deleteReply.complete(fixture.response(_revokedReceipt));
        await pumpEventQueue();
        expect(account.isDeviceRevocationConfirmed(_otherDeviceId), isTrue);
        if (!finishBeforeReceipt) await finishCheckpoint();
        expect(await revoking, _revokedReceipt);
        final settledAtReceipt = _settledCount(storage);
        _recordSendFailure(diagnostics, deviceId: _thirdDeviceId);
        await pumpEventQueue();
        expect(_exportedSendFailures(diagnostics), hasLength(2));
        final current = diagnostics.captureExport();
        server.directory = _directoryWithRevocation(
          local: true,
          independent: true,
        );

        if (finishBeforeReceipt) {
          server.nextDirectory = Future.value(
            fixture.response({'error': 'unavailable'}, 503),
          );
          await expectLater(
            account.devices(),
            throwsA(isA<AccountException>()),
          );
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          expect(
            jsonDecode(prefs.getString('diagnostics.sendFailures.v1')!) as List,
            hasLength(2),
          );
          final saved = fixture.MemorySecretStore()
            ..values.addAll(storage.values);
          SharedPreferences.setMockInitialValues({
            for (final key in prefs.getKeys()) key: prefs.get(key)!,
          });
          final restarted = await _mountAccount(
            retainedStorage: saved,
            retainedServer: server,
            signIn: false,
          );
          await pumpEventQueue();
          expect(_exportedSendFailures(restarted.diagnostics), hasLength(2));
          expect(settledAtReceipt, 3);
          expect(_settledCount(saved), 3);
        } else {
          await account.devices();
          await pumpEventQueue();
          expect(current.isCurrent(), isTrue);
          expect(_exportedSendFailures(diagnostics), hasLength(2));
          expect(_settledCount(storage), 3);
          server.directory = _directoryWithRevocation(
            local: true,
            independent: true,
            later: true,
          );
          await account.devices();
          await pumpEventQueue();
          expect(current.isCurrent(), isFalse);
          expect(_exportedSendFailures(diagnostics), isEmpty);
          expect(_settledCount(storage), 4);
        }
      },
    );
  }

  for (final finalStatus in [200, 206]) {
    test('a device first seen active in a partial directory is retired '
        'when status $finalStatus confirms its revoke', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = fixture.MemorySecretStore();
      final server = _Server();
      await _mountAccount(retainedStorage: storage, retainedServer: server);
      server.nextDirectory = Future.value(fixture.response(_directory(), 206));
      final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        signIn: false,
      );
      await pumpEventQueue();
      expect(account.diagnosticCheckpointBound, isFalse);
      expect(account.cachedDevices.single.online, isTrue);
      _recordSendFailure(diagnostics, deviceId: _deviceId);
      final pending = diagnostics.captureExport();
      expect(_exportedSendFailures(diagnostics), hasLength(1));

      server.nextDirectory = Future.value(
        fixture.response(_directory(revoked: true), finalStatus),
      );
      await account.devices();
      expect(account.isDiagnosticOriginRetired(_origin), isTrue);
      server.nextDirectory = Future.value(
        fixture.response({'error': 'unavailable'}, 503),
      );
      await expectLater(account.devices(), throwsA(isA<AccountException>()));

      expect(pending.isCurrent(), isFalse);
      expect(_exportedSendFailures(diagnostics), isEmpty);
    });
  }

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

  test(
    'an empty complete directory isolates only the old boot after 1 → 0',
    () async {
      final storage = fixture.MemorySecretStore();
      SharedPreferences.setMockInitialValues({});
      final server = _Server()
        ..directory = _coldDirectory(revokedWhileStopped: false);
      final first = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      _recordSendFailure(first.diagnostics);
      await pumpEventQueue();
      expect(_settledCount(storage), 1);

      final reply = Completer<http.Response>();
      server.nextDirectory = reply.future;
      final restored = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        signIn: false,
      );
      restored.diagnostics.recordLifecycle(_phase);
      final beforeContradiction = restored.diagnostics.captureExport();
      expect(beforeContradiction.document, contains('sendFailureEvents'));
      expect(restored.diagnostics.length, 2);
      await pumpEventQueue();
      expect(server.nextDirectory, isNull);
      reply.complete(fixture.response({'devices': <Json>[]}));
      await pumpEventQueue();

      expect(restored.account.cachedDevices, isEmpty);
      expect(beforeContradiction.isCurrent(), isFalse);
      expect(restored.diagnostics.length, 1);
      expect(
        restored.diagnostics.exportJson(),
        isNot(contains('sendFailureEvents')),
      );
      expect(
        await AccountRepository.readDiagnosticLoginContinuity(
          storage,
          _officialRelay,
        ),
        DiagnosticStoredLogin.unverified,
      );
    },
  );

  for (final revived in [false, true]) {
    test(
      'same-count replacement clears independent revoke (old row revived=$revived)',
      () async {
        final storage = fixture.MemorySecretStore();
        SharedPreferences.setMockInitialValues({});
        final server = _Server()
          ..directory = _coldDirectory(revokedWhileStopped: false);
        final (
          :account,
          :diagnostics,
          host: _,
          server: _,
        ) = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
        );
        _recordSendFailure(diagnostics);
        await pumpEventQueue();
        final previous = diagnostics.captureExport();
        expect(_settledCount(storage), 1);
        expect(previous.document, contains('sendFailureEvents'));

        server.directory = {
          'devices': [
            if (revived) _device(_deviceId),
            _device(_otherDeviceId),
            _device(_thirdDeviceId, revoked: true),
          ],
        };
        await account.devices();
        await pumpEventQueue();

        expect(previous.isCurrent(), isFalse);
        expect(diagnostics.hasEvents, isFalse);
        expect(_settledCount(storage), isNull);
        expect(
          await AccountRepository.readDiagnosticLoginContinuity(
            storage,
            _officialRelay,
          ),
          DiagnosticStoredLogin.unverified,
        );
      },
    );
  }

  for (final (label, flag, duplicate, nextPage, status) in [
    ('explicitly paged', true, false, true, 200),
    ('HTTP 206', true, false, false, 206),
    ('missing revoke flag', null, false, false, 200),
    ('non-boolean revoke flag', 'true', false, false, 200),
    ('duplicate ID', true, true, false, 200),
  ]) {
    test(
      '$label still clears an independent positive without settling the count',
      () async {
        final storage = fixture.MemorySecretStore();
        SharedPreferences.setMockInitialValues({});
        final server = _Server()
          ..directory = _coldDirectory(revokedWhileStopped: false);
        final (
          :account,
          :diagnostics,
          host: _,
          server: _,
        ) = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
        );
        _recordSendFailure(diagnostics);
        await pumpEventQueue();
        final previous = diagnostics.captureExport();
        expect(_settledCount(storage), 1);
        expect(previous.document, contains('sendFailureEvents'));
        final first = _device(_deviceId, revoked: true)..remove('revoked');
        server.nextDirectory = Future.value(
          fixture.response({
            'devices': [
              {...first, 'revoked': ?flag},
              if (duplicate) _device(_deviceId, revoked: true),
              _device(_otherDeviceId),
              _device(_thirdDeviceId, revoked: true),
            ],
            if (nextPage) 'nextCursor': 'next-synthetic-page',
          }, status),
        );
        await account.devices();
        await pumpEventQueue();

        expect(account.cachedDevices.last.revoked, isTrue);
        expect(previous.isCurrent(), isFalse);
        expect(diagnostics.hasEvents, isFalse);
        expect(_settledCount(storage), isNull);
        expect(
          await AccountRepository.readDiagnosticLoginContinuity(
            storage,
            _officialRelay,
          ),
          DiagnosticStoredLogin.unverified,
        );
      },
    );
  }

  for (final holdCheckpoint in [false, true]) {
    test(
      'a partial cold directory proves a revoke (checkpoint held=$holdCheckpoint)',
      () async {
        final storage = fixture.MemorySecretStore();
        SharedPreferences.setMockInitialValues({});
        final server = _Server()
          ..directory = _coldDirectory(
            firstRevoked: false,
            revokedWhileStopped: false,
          );
        final first = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
        );
        _recordSendFailure(first.diagnostics);
        await pumpEventQueue();
        // The checkpoint stores a scalar field only when it is greater than zero.
        expect(storage.values[_tableKey], isNotNull);
        expect(_settledCount(storage), isNull);
        expect(
          await AccountRepository.readDiagnosticLoginContinuity(
            storage,
            _officialRelay,
          ),
          DiagnosticStoredLogin.continuous,
        );

        final heldRead = Completer<String?>();
        if (holdCheckpoint) {
          storage.onRead = (key) async =>
              key == _tableKey ? heldRead.future : storage.values[key];
        }
        final reply = Completer<http.Response>();
        server.nextDirectory = reply.future;
        final restored = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
          signIn: false,
          restoreFirst: !holdCheckpoint,
        );
        restored.diagnostics.recordLifecycle(_phase);
        final beforeEvidence = restored.diagnostics.captureExport();
        expect(
          beforeEvidence.document.contains('sendFailureEvents'),
          !holdCheckpoint,
        );
        expect(restored.diagnostics.length, holdCheckpoint ? 1 : 2);
        await pumpEventQueue();
        expect(server.nextDirectory, isNull);
        expect(restored.account.hasDeviceDirectory, isFalse);

        reply.complete(
          fixture.response({
            'devices': [_device(_deviceId, revoked: true)],
          }, 206),
        );
        await pumpEventQueue();

        expect(restored.account.cachedDevices.single.revoked, isTrue);
        if (holdCheckpoint) {
          expect(restored.diagnostics.length, 1);
          storage.onRead = null;
          heldRead.complete(storage.values[_tableKey]);
          await restored.diagnostics.initialize();
          await pumpEventQueue();
        }
        expect(beforeEvidence.isCurrent(), isFalse);
        expect(restored.diagnostics.hasEvents, isFalse);
        expect(_settledCount(storage), isNull);
        expect(
          await AccountRepository.readDiagnosticLoginContinuity(
            storage,
            _officialRelay,
          ),
          DiagnosticStoredLogin.unverified,
        );
      },
    );
  }

  for (final oversized in [false, true]) {
    test(
      'a failed directory read keeps verified diagnostics (oversized=$oversized)',
      () async {
        final storage = fixture.MemorySecretStore();
        SharedPreferences.setMockInitialValues({});
        final server = _Server()
          ..directory = _coldDirectory(revokedWhileStopped: false);
        final (
          :account,
          :diagnostics,
          host: _,
          server: _,
        ) = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
        );
        _recordSendFailure(diagnostics);
        await pumpEventQueue();
        final previous = diagnostics.captureExport();
        expect(_settledCount(storage), 1);
        http.Response failure() => oversized
            ? fixture.response({'devices': <Json>[], 'padding': 'x' * 65536})
            : fixture.response({'error': 'service_unavailable'}, 503);
        server.nextDirectory = Future.value(failure());
        await expectLater(account.devices(), throwsA(isA<AccountException>()));
        expect(previous.isCurrent(), isTrue);
        expect(diagnostics.exportJson(), contains('sendFailureEvents'));
        expect(_settledCount(storage), 1);

        server.nextDirectory = Future.value(failure());
        final restored = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
          signIn: false,
        );
        await pumpEventQueue();
        expect(server.nextDirectory, isNull);
        expect(restored.account.profile?.id, 'account_a');
        expect(restored.diagnostics.length, 1);
        expect(
          restored.diagnostics.exportJson(),
          contains('sendFailureEvents'),
        );
        expect(_settledCount(storage), 1);
      },
    );
  }

  test(
    'a custom relay retains live diagnostics and does not recover login history',
    () async {
      final storage = fixture.MemorySecretStore();
      SharedPreferences.setMockInitialValues({});
      final server = _Server();
      final first = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        relay: fixture.config,
      );
      _recordSendFailure(first.diagnostics);
      await pumpEventQueue();
      final previous = first.diagnostics.captureExport();
      expect(previous.document, contains('sendFailureEvents'));
      expect(_settledCount(storage), isNull);

      final restored = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        relay: fixture.config,
        signIn: false,
      );
      await pumpEventQueue();
      expect(restored.account.profile?.id, 'account_a');
      expect(restored.diagnostics.hasEvents, isFalse);
      _recordSendFailure(restored.diagnostics);
      final current = restored.diagnostics.captureExport();
      expect(current.document, contains('sendFailureEvents'));
      expect(current.isCurrent(), isTrue);

      server.directory = _directory(revoked: true);
      await restored.account.devices();
      expect(current.isCurrent(), isFalse);
      expect(restored.diagnostics.hasEvents, isFalse);
    },
  );

  for (final explicitlyDisabled in [false, true]) {
    test('boot with unproven stored login safely establishes the next baseline '
        'only for a legacy journal (disabled=$explicitlyDisabled)', () async {
      final storage = fixture.MemorySecretStore();
      SharedPreferences.setMockInitialValues({});
      final server = _Server()
        ..directory = _coldDirectory(revokedWhileStopped: false);
      final first = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      _recordSendFailure(first.diagnostics);
      await pumpEventQueue();
      expect(_settledCount(storage), 1);
      final journalKey = storage.values.keys.singleWhere(
        (key) => key.startsWith('account.v1.'),
      );
      final login = jsonDecode(storage.values[journalKey]!) as Map;
      expect(login.remove('diagnosticCheckpointBound'), isTrue);
      if (explicitlyDisabled) login['diagnosticCheckpointBound'] = false;
      storage.values[journalKey] = jsonEncode(login);

      final secureRead = Completer<String?>();
      storage.onRead = (key) async =>
          key == _tableKey ? secureRead.future : storage.values[key];
      final directoryReply = Completer<http.Response>();
      server.nextDirectory = directoryReply.future;
      final restored = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        signIn: false,
        restoreFirst: false,
      );
      restored.diagnostics.recordLifecycle(_phase);
      final fresh = restored.diagnostics.captureExport();
      try {
        await pumpEventQueue();
        expect(server.nextDirectory, isNull);
        expect(restored.account.profile?.id, 'account_a');
        expect(restored.account.diagnosticCheckpointBound, isFalse);
        secureRead.complete(storage.values[_tableKey]);
        storage.onRead = null;
        await restored.diagnostics.initialize();
        expect(restored.diagnostics.length, 1);
        expect(
          restored.diagnostics.exportJson(),
          isNot(contains('sendFailureEvents')),
        );
      } finally {
        storage.onRead = null;
        if (!secureRead.isCompleted) {
          secureRead.complete(storage.values[_tableKey]);
        }
        directoryReply.complete(fixture.response(server.directory));
      }
      await pumpEventQueue();

      expect(restored.account.diagnosticCheckpointBound, !explicitlyDisabled);
      expect(fresh.isCurrent(), isTrue);
      expect(restored.diagnostics.length, 1);
      expect(
        restored.diagnostics.exportJson(),
        isNot(contains('sendFailureEvents')),
      );
      expect(_settledCount(storage), explicitlyDisabled ? null : 1);
    });
  }

  test(
    'repeated explicit success for one ID settles once before returning',
    () async {
      final storage = fixture.MemorySecretStore();
      SharedPreferences.setMockInitialValues({});
      final server = _Server();
      final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      _recordSendFailure(diagnostics);
      final beforeDispatch = diagnostics.captureExport();
      for (var attempt = 0; attempt < 2; attempt++) {
        server.nextDelete = (path) async {
          expect(path, '/v1/account/devices/$_deviceId');
          return fixture.response(_revokedReceipt);
        };
        expect(await account.revokeDevice(_deviceId), _revokedReceipt);
        expect(_settledCount(storage), 1);
      }
      expect(beforeDispatch.isCurrent(), isFalse);
      expect(diagnostics.hasEvents, isFalse);
      _recordSendFailure(diagnostics);
      final afterDispatch = diagnostics.captureExport();
      server.directory = _directory(revoked: true);
      await account.devices();
      expect(afterDispatch.isCurrent(), isTrue);
      expect(_settledCount(storage), 1);
    },
  );

  test(
    'a proven receipt waits for the durable diagnostic checkpoint',
    () async {
      final storage = fixture.MemorySecretStore();
      SharedPreferences.setMockInitialValues({});
      final server = _Server();
      final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      final writing = Completer<void>();
      final release = Completer<void>();
      storage.onWrite = (key, value) async {
        if (key == _tableKey &&
            (jsonDecode(value) as Map)['revokedCount'] == 1 &&
            !writing.isCompleted) {
          writing.complete();
          await release.future;
        }
      };
      server.nextDelete = (_) async => fixture.response(_revokedReceipt);
      _recordSendFailure(diagnostics);
      final beforeDispatch = diagnostics.captureExport();
      var returned = false;
      final revoking = account.revokeDevice(_deviceId).then((reply) {
        returned = true;
        return reply;
      });
      try {
        await writing.future.timeout(const Duration(seconds: 1));
        expect(beforeDispatch.isCurrent(), isFalse);
        expect(diagnostics.hasEvents, isFalse);
        expect(_settledCount(storage), isNull);
        expect(returned, isFalse);
      } finally {
        release.complete();
      }
      expect(await revoking, _revokedReceipt);
      expect(_settledCount(storage), 1);
    },
  );

  for (final hasBaseline in [false, true]) {
    test(
      'an unproven revoke reply does not guess the checkpoint (baseline=$hasBaseline)',
      () async {
        final storage = fixture.MemorySecretStore();
        SharedPreferences.setMockInitialValues({});
        final server = _Server();
        if (!hasBaseline) {
          server.nextDirectory = Future.value(
            fixture.response({'error': 'unavailable'}, 503),
          );
        }
        final (
          :account,
          :diagnostics,
          host: _,
          server: _,
        ) = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
        );
        expect(account.hasDeviceDirectory, hasBaseline);
        final reply = hasBaseline ? {'ok': true} : _revokedReceipt;
        server.nextDelete = (_) async => fixture.response(reply);
        final beforeDispatch = diagnostics.captureExport();

        expect(await account.revokeDevice(_deviceId), reply);
        expect(beforeDispatch.isCurrent(), isFalse);
        await pumpEventQueue();
        expect(_settledCount(storage), isNull);
      },
    );
  }

  test(
    'an older directory cannot undo a receipt but still clears another revoked ID',
    () async {
      final storage = fixture.MemorySecretStore();
      SharedPreferences.setMockInitialValues({});
      final server = _Server()
        ..directory = _coldDirectory(
          firstRevoked: false,
          revokedWhileStopped: false,
        );
      final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      final oldReply = Completer<http.Response>();
      server.nextDirectory = oldReply.future;
      final oldDirectory = account.devices();
      await pumpEventQueue();
      expect(server.nextDirectory, isNull);

      server.nextDelete = (_) async => fixture.response(_revokedReceipt);
      expect(await account.revokeDevice(_deviceId), _revokedReceipt);
      expect(_settledCount(storage), 1);
      _recordSendFailure(diagnostics);
      final beforeOtherRevoke = diagnostics.captureExport();
      expect(beforeOtherRevoke.document, contains('sendFailureEvents'));
      oldReply.complete(
        fixture.response(
          _coldDirectory(firstRevoked: false, revokedWhileStopped: true),
        ),
      );
      await oldDirectory;
      await pumpEventQueue();

      expect(account.cachedDevices.first.revoked, isFalse);
      expect(account.isDiagnosticOriginRetired(_origin), isTrue);
      expect(beforeOtherRevoke.isCurrent(), isFalse);
      expect(diagnostics.hasEvents, isFalse);
      expect(_settledCount(storage), 2);

      diagnostics.recordLifecycle(_phase);
      final fresh = diagnostics.captureExport();
      server.directory = _coldDirectory(revokedWhileStopped: true);
      await account.devices();
      await pumpEventQueue();
      expect(fresh.isCurrent(), isTrue);
      expect(diagnostics.length, 1);
      expect(_settledCount(storage), 2);
    },
  );

  test(
    'a directory older than a receipt can settle an unrelated unknown DELETE',
    () async {
      final storage = fixture.MemorySecretStore();
      SharedPreferences.setMockInitialValues({});
      final server = _Server()
        ..directory = _coldDirectory(
          firstRevoked: false,
          revokedWhileStopped: false,
        );
      final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      final first = account.revokeDevice(_deviceId);
      final unknown = expectLater(first, throwsA(isA<AccountException>()));
      expect(
        await server.deleteDispatched.future,
        '/v1/account/devices/$_deviceId',
      );
      server.deleteReply.complete(
        fixture.response({'error': 'unavailable'}, 503),
      );
      await unknown;
      await account.refresh(includeDevices: false);
      expect(account.uncertain, isFalse);
      expect(account.isDiagnosticOriginRetired(_origin), isTrue);

      final activeReply = Completer<http.Response>();
      server.nextDirectory = activeReply.future;
      final oldDirectory = account.devices();
      await pumpEventQueue();
      expect(server.nextDirectory, isNull);

      server.nextDelete = (path) async {
        expect(path, '/v1/account/devices/$_otherDeviceId');
        return fixture.response(_revokedReceipt);
      };
      expect(await account.revokeDevice(_otherDeviceId), _revokedReceipt);
      expect(_settledCount(storage), 1);
      _recordSendFailure(diagnostics, deviceId: _thirdDeviceId);
      final afterSecondReceipt = diagnostics.captureExport();
      final generation = diagnostics.generation;
      expect(afterSecondReceipt.document, contains('sendFailureEvents'));

      activeReply.complete(fixture.response(server.directory));
      await oldDirectory;
      expect(afterSecondReceipt.isCurrent(), isTrue);
      expect(_settledCount(storage), 1);
      final retiredAfterActiveRead = account.isDiagnosticOriginRetired(_origin);
      expect(
        account.isDiagnosticOriginRetired(
          Uri.https('$_otherDeviceId.control.remote.agentkib.com'),
        ),
        isTrue,
      );

      server.directory = {
        'devices': [
          _device(_deviceId, revoked: true),
          _device(_otherDeviceId, revoked: true),
          _device(_thirdDeviceId),
        ],
      };
      await account.devices();
      await pumpEventQueue();
      expect(afterSecondReceipt.isCurrent(), isFalse);
      expect(retiredAfterActiveRead, isFalse);
      expect(diagnostics.generation, generation + 1);
      expect(diagnostics.hasEvents, isFalse);
      expect(_settledCount(storage), 2);
    },
  );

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

  for (final admittedBeforeFailure in [false, true]) {
    test('a failed refresh cannot undo an admitted cold revoke '
        '(already admitted=$admittedBeforeFailure)', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = fixture.MemorySecretStore();
      final server = _Server()
        ..directory = _coldDirectory(
          firstRevoked: false,
          revokedWhileStopped: false,
        );
      final first = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      _recordSendFailure(first.diagnostics);
      await pumpEventQueue();
      final savedCheckpoint = storage.values[_tableKey];
      expect(savedCheckpoint, isNotNull);
      expect(_settledCount(storage), isNull);

      final heldCheckpoint = Completer<String?>();
      storage.onRead = (key) async =>
          key == _tableKey ? heldCheckpoint.future : storage.values[key];
      final firstReply = Completer<http.Response>();
      server.nextDirectory = firstReply.future;
      final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        signIn: false,
        restoreFirst: false,
      );
      await pumpEventQueue();
      expect(server.nextDirectory, isNull);
      expect(account.hasDeviceDirectory, isFalse);
      diagnostics.recordLifecycle(_phase);
      final earlySnapshot = diagnostics.captureExport();
      final atStartupPublication = diagnostics.initialize().then(
        (_) => jsonDecode(diagnostics.captureExport().document) as Map,
      );
      final revocation = fixture.response(
        _coldDirectory(revokedWhileStopped: false),
      );

      if (admittedBeforeFailure) {
        firstReply.complete(revocation);
        await pumpEventQueue();
        expect(account.cachedDevices.first.revoked, isTrue);
      }
      server.nextDirectory = Future.value(
        fixture.response({'error': 'unavailable'}, 503),
      );
      await expectLater(account.devices(), throwsA(isA<AccountException>()));
      if (!admittedBeforeFailure) firstReply.complete(revocation);
      await pumpEventQueue();
      expect(account.hasDeviceDirectory, admittedBeforeFailure);

      storage.onRead = null;
      heldCheckpoint.complete(savedCheckpoint);
      await diagnostics.initialize();
      await pumpEventQueue();

      expect(earlySnapshot.isCurrent(), !admittedBeforeFailure);
      expect(_settledCount(storage), admittedBeforeFailure ? 1 : null);
      expect(
        (await atStartupPublication).containsKey('sendFailureEvents'),
        !admittedBeforeFailure,
      );
      diagnostics.recordLifecycle(DiagnosticLifecycleState.resumed);
      final output = jsonDecode(diagnostics.captureExport().document) as Map;
      expect(output.containsKey('sendFailureEvents'), !admittedBeforeFailure);
      expect(output['events'], hasLength(admittedBeforeFailure ? 1 : 3));
    });
  }

  test(
    'an admitted revoke survives a different receipt during startup',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = fixture.MemorySecretStore();
      final server = _Server()
        ..directory = _coldDirectory(
          firstRevoked: false,
          revokedWhileStopped: false,
        );
      final first = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      _recordSendFailure(first.diagnostics);
      await pumpEventQueue();
      final savedCheckpoint = storage.values[_tableKey];
      expect(savedCheckpoint, isNotNull);
      expect(_settledCount(storage), isNull);

      final heldCheckpoint = Completer<String?>();
      storage.onRead = (key) async =>
          key == _tableKey ? heldCheckpoint.future : storage.values[key];
      final firstReply = Completer<http.Response>();
      server.nextDirectory = firstReply.future;
      final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        signIn: false,
        restoreFirst: false,
      );
      await pumpEventQueue();
      expect(server.nextDirectory, isNull);
      expect(account.hasDeviceDirectory, isFalse);

      final localRevoke = account.revokeDevice(_otherDeviceId);
      expect(
        await server.deleteDispatched.future,
        '/v1/account/devices/$_otherDeviceId',
      );
      _recordSendFailure(diagnostics, deviceId: _thirdDeviceId);
      final postDispatch = diagnostics.captureExport();
      expect(postDispatch.document, contains('sendFailureEvents'));
      expect(postDispatch.isCurrent(), isTrue);

      firstReply.complete(
        fixture.response(_coldDirectory(revokedWhileStopped: false)),
      );
      await pumpEventQueue();
      expect(account.cachedDevices.first.revoked, isTrue);
      expect(account.cachedDevices[1].revoked, isFalse);
      server.deleteReply.complete(fixture.response(_revokedReceipt));
      await pumpEventQueue();
      expect(account.isDeviceRevocationConfirmed(_otherDeviceId), isTrue);

      storage.onRead = null;
      heldCheckpoint.complete(savedCheckpoint);
      expect(await localRevoke, _revokedReceipt);
      await diagnostics.initialize();
      await pumpEventQueue();

      expect(postDispatch.isCurrent(), isFalse);
      expect(diagnostics.hasEvents, isFalse);
      expect(diagnostics.exportJson(), isNot(contains('sendFailureEvents')));
      // The full read arrived before the receipt. Startup can now settle both
      // its independent revoke and the confirmed target without a second GET.
      expect(_settledCount(storage), 2);

      _recordSendFailure(diagnostics, deviceId: _thirdDeviceId);
      final afterClear = diagnostics.captureExport();
      server.directory = {
        'devices': [
          _device(_deviceId, revoked: true),
          _device(_otherDeviceId, revoked: true),
          _device(_thirdDeviceId),
        ],
      };
      await account.devices();
      await pumpEventQueue();
      expect(_settledCount(storage), 2);
      expect(afterClear.isCurrent(), isTrue);
      expect(diagnostics.exportJson(), contains('sendFailureEvents'));

      server.directory = {
        'devices': [
          _device(_deviceId, revoked: true),
          _device(_otherDeviceId, revoked: true),
          _device(_thirdDeviceId, revoked: true),
        ],
      };
      await account.devices();
      await pumpEventQueue();
      expect(afterClear.isCurrent(), isFalse);
      expect(diagnostics.hasEvents, isFalse);
    },
  );

  const directory = _StartupEvidence.directory;
  const receipt = _StartupEvidence.receipt;
  const initialRead = _StartupEvidence.checkpoint;
  for (final (order, hasHistory) in [
    ([initialRead, directory, receipt], false),
    ([initialRead, receipt, directory], false),
    ([directory, initialRead, receipt], false),
    ([directory, receipt, initialRead], false),
    ([receipt, initialRead, directory], false),
    ([receipt, directory, initialRead], false),
    ([directory, receipt, initialRead], true),
  ]) {
    test('${order.map((event) => event.name).join(' → ')} retains events after '
        'the same revoke (older revoke=$hasHistory)', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = fixture.MemorySecretStore();
      final server = _Server()
        ..directory = _coldDirectory(
          firstRevoked: hasHistory,
          revokedWhileStopped: false,
        );
      final first = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      _recordSendFailure(first.diagnostics);
      await pumpEventQueue();
      final checkpoint = storage.values[_tableKey];
      expect(checkpoint, isNotNull);
      expect(_settledCount(storage), hasHistory ? 1 : null);

      final heldCheckpoint = Completer<String?>();
      storage.onRead = (key) async =>
          key == _tableKey ? heldCheckpoint.future : storage.values[key];
      final firstDirectory = Completer<http.Response>();
      server.nextDirectory = firstDirectory.future;
      final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        signIn: false,
        restoreFirst: false,
      );
      await pumpEventQueue();
      expect(server.nextDirectory, isNull);
      expect(account.hasDeviceDirectory, isFalse);

      late Future<Json> localRevoke;
      late DiagnosticExport afterDispatch;
      for (final event in order) {
        switch (event) {
          case _StartupEvidence.checkpoint:
            storage.onRead = null;
            heldCheckpoint.complete(checkpoint);
            await diagnostics.initialize();
          case _StartupEvidence.directory:
            final includesReceipt =
                order.indexOf(receipt) < order.indexOf(directory);
            firstDirectory.complete(
              fixture.response(
                _coldDirectory(
                  firstRevoked: hasHistory,
                  secondRevoked: includesReceipt,
                  revokedWhileStopped: false,
                ),
              ),
            );
            await pumpEventQueue();
            expect(account.cachedDevices[1].revoked, includesReceipt);
          case _StartupEvidence.receipt:
            localRevoke = account.revokeDevice(_otherDeviceId);
            expect(
              await server.deleteDispatched.future,
              '/v1/account/devices/$_otherDeviceId',
            );
            _recordSendFailure(diagnostics, deviceId: _thirdDeviceId);
            afterDispatch = diagnostics.captureExport();
            server.deleteReply.complete(fixture.response(_revokedReceipt));
            await pumpEventQueue();
            expect(account.isDeviceRevocationConfirmed(_otherDeviceId), isTrue);
        }
      }
      expect(await localRevoke, _revokedReceipt);
      _recordSendFailure(diagnostics, deviceId: _thirdDeviceId);
      final beforeRefresh = diagnostics.captureExport();
      expect(diagnostics.length, 2);
      expect(afterDispatch.isCurrent(), isTrue);

      server.directory = _coldDirectory(
        firstRevoked: hasHistory,
        secondRevoked: true,
        revokedWhileStopped: false,
      );
      await account.devices();
      await pumpEventQueue();
      expect(beforeRefresh.isCurrent(), isTrue);
      expect(diagnostics.length, 2);
      expect(diagnostics.exportJson(), contains('sendFailureEvents'));
      expect(_settledCount(storage), hasHistory ? 2 : 1);

      server.directory = _coldDirectory(
        firstRevoked: hasHistory,
        secondRevoked: true,
        revokedWhileStopped: true,
      );
      await account.devices();
      await pumpEventQueue();
      expect(beforeRefresh.isCurrent(), isFalse);
      expect(diagnostics.hasEvents, isFalse);
      expect(_settledCount(storage), hasHistory ? 3 : 2);
    });
  }

  test(
    'a receipt with no prior active row does not hide a separate revoke',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = fixture.MemorySecretStore();
      final server = _Server()
        ..directory = _coldDirectory(
          firstRevoked: false,
          secondRevoked: true,
          revokedWhileStopped: false,
        );
      final first = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
      );
      _recordSendFailure(first.diagnostics, deviceId: _deviceId);
      await pumpEventQueue();
      final checkpoint = storage.values[_tableKey];
      expect(_settledCount(storage), 1);

      final heldCheckpoint = Completer<String?>();
      storage.onRead = (key) async =>
          key == _tableKey ? heldCheckpoint.future : storage.values[key];
      final firstDirectory = Completer<http.Response>();
      server.nextDirectory = firstDirectory.future;
      final (:account, :diagnostics, host: _, server: _) = await _mountAccount(
        retainedStorage: storage,
        retainedServer: server,
        signIn: false,
        restoreFirst: false,
      );
      await pumpEventQueue();
      expect(server.nextDirectory, isNull);
      expect(account.hasDeviceDirectory, isFalse);

      final repeat = account.revokeDevice(_otherDeviceId);
      expect(
        await server.deleteDispatched.future,
        '/v1/account/devices/$_otherDeviceId',
      );
      _recordSendFailure(diagnostics, deviceId: _deviceId);
      final pendingExport = diagnostics.captureExport();
      server.deleteReply.complete(fixture.response(_revokedReceipt));
      await pumpEventQueue();
      expect(account.isDeviceRevocationConfirmed(_otherDeviceId), isTrue);
      expect(_settledCount(storage), 1);

      firstDirectory.complete(
        fixture.response(
          _coldDirectory(
            firstRevoked: false,
            secondRevoked: true,
            revokedWhileStopped: true,
          ),
        ),
      );
      await pumpEventQueue();
      expect(account.cachedDevices.last.revoked, isTrue);
      storage.onRead = null;
      heldCheckpoint.complete(checkpoint);
      expect(await repeat, _revokedReceipt);
      await diagnostics.initialize();
      await pumpEventQueue();

      expect(pendingExport.isCurrent(), isFalse);
      expect(diagnostics.hasEvents, isFalse);
      expect(_settledCount(storage), 2);
    },
  );

  for (final history in [1, 2]) {
    test(
      'directory count rollback stays invalid after a new revoke (history=$history)',
      () async {
        const untouched = 'dddddddddddddddddddddddddddddddd';
        SharedPreferences.setMockInitialValues({});
        final storage = fixture.MemorySecretStore();
        final server = _Server()
          ..directory = {
            'devices': [
              _device(_deviceId, revoked: true),
              if (history == 2) _device(_otherDeviceId, revoked: true),
              _device(untouched),
            ],
          };
        final first = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
        );
        _recordSendFailure(first.diagnostics, deviceId: untouched);
        await pumpEventQueue();
        final checkpoint = storage.values[_tableKey];
        expect(_settledCount(storage), history);

        final heldCheckpoint = Completer<String?>();
        storage.onRead = (key) async =>
            key == _tableKey ? heldCheckpoint.future : storage.values[key];
        server.directory = {
          'devices': [_device(untouched)],
        };
        final (
          :account,
          :diagnostics,
          host: _,
          server: _,
        ) = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
          signIn: false,
          restoreFirst: false,
        );
        await pumpEventQueue();
        expect(account.cachedDevices.single.id, untouched);
        _recordSendFailure(diagnostics, deviceId: untouched);
        final beforeRevoke = diagnostics.captureExport();
        server.directory = {
          'devices': [
            _device(_thirdDeviceId, revoked: true),
            _device(untouched),
          ],
        };
        await account.devices();
        expect(account.cachedDevices.first.revoked, isTrue);
        diagnostics.recordLifecycle(DiagnosticLifecycleState.resumed);
        final afterRevoke = diagnostics.captureExport();

        storage.onRead = null;
        heldCheckpoint.complete(checkpoint);
        await diagnostics.initialize();
        await pumpEventQueue();

        expect(account.diagnosticCheckpointBound, isFalse);
        expect(_settledCount(storage), isNull);
        expect(beforeRevoke.isCurrent(), isFalse);
        expect(afterRevoke.isCurrent(), isTrue);
        expect(diagnostics.length, 1);
        expect(diagnostics.exportJson(), isNot(contains('sendFailureEvents')));
      },
    );
  }

  for (final (listedInPartial, holdCheckpoint) in [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    test(
      'a new revoke still invalidates the export after a partial directory '
      '(listed in partial=$listedInPartial, checkpoint held=$holdCheckpoint)',
      () async {
        SharedPreferences.setMockInitialValues({});
        final storage = fixture.MemorySecretStore();
        final server = _Server()
          ..directory = {
            'devices': [_device(_deviceId), _device(_otherDeviceId)],
          };
        final first = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
        );
        _recordSendFailure(first.diagnostics);
        await pumpEventQueue();
        final checkpoint = storage.values[_tableKey];
        expect(checkpoint, isNotNull);
        final heldCheckpoint = Completer<String?>();
        if (holdCheckpoint) {
          storage.onRead = (key) async =>
              key == _tableKey ? heldCheckpoint.future : storage.values[key];
        }
        final (
          :account,
          :diagnostics,
          host: _,
          server: _,
        ) = await _mountAccount(
          retainedStorage: storage,
          retainedServer: server,
          signIn: false,
          restoreFirst: !holdCheckpoint,
        );
        await pumpEventQueue();
        expect(account.diagnosticCheckpointBound, isTrue);
        expect(account.cachedDevices.map((device) => device.id), [
          _deviceId,
          _otherDeviceId,
        ]);
        server.nextDirectory = Future.value(
          fixture.response({
            'devices': [
              _device(_deviceId),
              _device(_otherDeviceId),
              if (listedInPartial) _device(_thirdDeviceId),
            ],
          }, 206),
        );
        await account.devices();
        expect(account.diagnosticCheckpointBound, isFalse);
        if (holdCheckpoint) {
          storage.onRead = null;
          heldCheckpoint.complete(checkpoint);
          await diagnostics.initialize();
        }
        await pumpEventQueue();
        expect(diagnostics.hasEvents, isFalse);

        _recordSendFailure(diagnostics);
        final pendingExport = diagnostics.captureExport();
        expect(pendingExport.document, contains('sendFailureEvents'));
        server.directory = _coldDirectory(
          firstRevoked: false,
          revokedWhileStopped: true,
        );
        await account.devices();
        await pumpEventQueue();

        expect(account.cachedDevices.last.revoked, isTrue);
        expect(pendingExport.isCurrent(), isFalse);
        expect(diagnostics.hasEvents, isFalse);
        expect(_settledCount(storage), isNull);
        diagnostics.recordLifecycle(_phase);
        final fresh = diagnostics.captureExport();
        await account.devices();
        expect(fresh.isCurrent(), isTrue);
      },
    );
  }

  for (final reply in <Json>[
    {'ok': true},
    {'revoked': false},
  ]) {
    for (final confirmedActiveAfterReply in [false, true]) {
      test('an unconfirmed 2xx uses only a later directory to settle a revoke '
          '(reply=$reply, later active=$confirmedActiveAfterReply)', () async {
        final (:account, :diagnostics, :server, host: _) =
            await _mountAccount();
        final revoking = account.revokeDevice(_deviceId);
        expect(
          await server.deleteDispatched.future,
          '/v1/account/devices/$_deviceId',
        );
        final activeReply = Completer<http.Response>();
        server.nextDirectory = activeReply.future;
        final preReceiptRead = account.devices();
        await pumpEventQueue();
        expect(server.nextDirectory, isNull);

        server.deleteReply.complete(fixture.response(reply));
        await revoking;
        activeReply.complete(fixture.response(_directory()));
        await preReceiptRead;
        expect(account.isDiagnosticOriginRetired(_origin), isTrue);
        if (confirmedActiveAfterReply) await account.devices();
        final retiredAfterDirectory = account.isDiagnosticOriginRetired(
          _origin,
        );

        _recordSendFailure(diagnostics);
        final pendingExport = diagnostics.captureExport();
        expect(pendingExport.document, contains('sendFailureEvents'));
        server.directory = _directory(revoked: true);
        await account.devices();
        await pumpEventQueue();

        expect(account.cachedDevices.single.revoked, isTrue);
        expect(pendingExport.isCurrent(), !confirmedActiveAfterReply);
        expect(diagnostics.hasEvents, !confirmedActiveAfterReply);
        expect(retiredAfterDirectory, !confirmedActiveAfterReply);
      });
    }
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
