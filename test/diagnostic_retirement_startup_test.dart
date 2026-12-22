import 'dart:async';
import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_repository_test.dart' as fixture;
import 'support/diagnostic_terminal.dart';

const _events = 'diagnostics.events.v1';
const _failures = 'diagnostics.sendFailures.v1';
const _aliases = 'diagnostics.computerAliases.v1';
const _retired = '{"rotating":true,"diagnosticCheckpointBound":false}';
final _config = AppConfig(
  apiOrigin: Uri.https('api.agentkib.com'),
  accountOrigin: Uri.https('account.agentkib.com'),
  clientId: 'agentkib-remote-ios',
);
final _journal =
    'account.v1.${sha256.convert(utf8.encode('${_config.apiOrigin}|${_config.clientId}'))}';
final _now = DateTime.utc(2026, 12, 15, 13);

enum _HeldStartupRead { ordinary, aliases, passiveCredential, credentialLane }

enum _RejectedCandidate { beforeWrite, duringWrite, afterWriteFailure }

class _Startup {
  _Startup({
    required this.disk,
    required this.prefs,
    Set<int> failReads = const {},
    Future<void>? beforeFirstRead,
    Future<void>? beforePreferences,
  }) {
    disk.onRead = (key) async {
      if (key == _journal) {
        final read = ++reads;
        if (read == 1) await beforeFirstRead;
        if (failReads.contains(read)) {
          throw StateError('Temporary credential read failure');
        }
      }
      return disk.values[key];
    };
    disk.onDelete = (key) async {
      if (key == _journal) removals++;
    };
    log = _newLog(disk, prefs, beforePreferences: beforePreferences);
    log.addListener(() {});
    container = ProviderContainer(
      overrides: [
        configProvider.overrideWithValue(_config),
        secretStoreProvider.overrideWithValue(disk),
        diagnosticsProvider.overrideWithValue(log),
      ],
    );
    addTearDown(log.dispose);
    addTearDown(container.dispose);
  }

  final fixture.MemorySecretStore disk;
  final DiagnosticPreferences prefs;
  late final AppDiagnostics log;
  late final ProviderContainer container;
  int reads = 0, removals = 0, requests = 0;

  Future<AccountRepository> startAccount({
    bool signedIn = false,
    bool startHosts = false,
    Future<http.Response> Function(http.Request)? respond,
  }) async {
    final account = http.runWithClient(
      () => container.read(accountProvider),
      () => MockClient((request) async {
        requests++;
        if (respond != null) return respond(request);
        throw StateError('No remote action on diagnostic recovery');
      }),
    );
    if (startHosts) await container.read(hostProvider).savedComputersReady;
    await pumpEventQueue();
    expect(account.restoring, isFalse);
    expect(account.profile != null, signedIn);
    return account;
  }

  void recordFresh() {
    log.recordLifecycle(DiagnosticLifecycleState.resumed);
    log.recordReceipt(
      hostKey: 'https://independent.example.test',
      operation: DiagnosticOperation.send,
      outcome: DiagnosticReceiptOutcome.notFound,
    );
  }

  Iterable<Object?> get ordinaryDiskStates =>
      _storedRows(prefs, _events).map((row) => row['state']).nonNulls;

  Iterable<Object?> get failureDiskOutcomes =>
      _storedRows(prefs, _failures).map((row) => row['outcome']);

  Future<void> expectProtected() async {
    await pumpEventQueue();
    expect(disk.values[_journal], _retired);
    expect(removals, 0);
    expect(requests, 0);
    expect(ordinaryDiskStates, isEmpty);
    expect(failureDiskOutcomes, isEmpty);
    expect(_exportedFailures(log), ['notFound']);
    expect(log.exportJson(), isNot(contains('"state": "paused"')));
  }

  Future<void> expectCompleted({
    int expectedRequests = 0,
    bool discardedCandidate = false,
  }) async {
    await pumpEventQueue();
    expect(disk.values[_journal], isNull);
    expect(removals, discardedCandidate ? inInclusiveRange(1, 2) : 1);
    expect(requests, expectedRequests);
    expect(log.clearInProgress, isFalse);
    expect(log.clearFailed, isFalse);
    expect(ordinaryDiskStates, ['resumed']);
    expect(failureDiskOutcomes, ['notFound']);
    expect(_exportedFailures(log), ['notFound']);

    // Reconstruct from just the two persistent stores.
    final next = fromCurrentDisk();
    await next.initialize();
    expect(_exportedFailures(next), ['notFound']);
    expect(next.exportJson(), contains('"state": "resumed"'));
    expect(next.exportJson(), isNot(contains('"state": "paused"')));
  }

  AppDiagnostics fromCurrentDisk() {
    final nextDisk = fixture.MemorySecretStore()..values.addAll(disk.values);
    final next = _newLog(nextDisk, DiagnosticPreferences(prefs.values));
    addTearDown(next.dispose);
    return next;
  }
}

AppDiagnostics _newLog(
  fixture.MemorySecretStore disk,
  SharedPreferences prefs, {
  Future<void>? beforePreferences,
}) => AppDiagnostics(
  now: () => _now,
  loadStore: () async {
    await beforePreferences;
    return prefs;
  },
  secretStore: disk,
  loadDiagnosticLogin: () =>
      AccountRepository.readDiagnosticLoginContinuity(disk, _config),
);

List<Map> _storedRows(SharedPreferences prefs, String key) =>
    (jsonDecode(prefs.getString(key) ?? '[]') as List).cast<Map>();

Iterable<Object?> _exportedFailures(AppDiagnostics log) =>
    _failureOutcomes(jsonDecode(log.exportJson()) as Map);

Iterable<Object?> _failureOutcomes(Map document) =>
    (document['sendFailureEvents'] as List? ?? []).map(
      (row) => (row as Map)['outcome'],
    );

Future<DiagnosticDisk> _savedDiagnosticHistory({required bool signedIn}) async {
  final disk = fixture.MemorySecretStore();
  if (signedIn) {
    disk.values[_journal] = jsonEncode({
      ...fixture.tokens(),
      'accessExpiresAt': DateTime.now()
          .add(const Duration(hours: 1))
          .millisecondsSinceEpoch,
      'diagnosticCheckpointBound': true,
    });
    disk.values[_aliases] = '{"version":1,"cleared":true,"revokedCount":1}';
  }
  final prefs = DiagnosticPreferences();
  final log = _newLog(disk, prefs);
  addTearDown(log.dispose);
  await log.initialize();
  log.recordLifecycle(DiagnosticLifecycleState.paused);
  log.recordReceipt(
    hostKey: 'https://older.example.test',
    operation: DiagnosticOperation.send,
    outcome: DiagnosticReceiptOutcome.unknown,
  );
  await pumpEventQueue();
  expect(_storedRows(prefs, _failures), hasLength(1));
  return (prefs: Map.of(prefs.values), secrets: Map.of(disk.values));
}

Future<_Startup> _start({
  Set<int> failReads = const {},
  bool retired = true,
  Future<void>? beforeFirstRead,
  Future<void>? beforePreferences,
}) async {
  final beforeExit = _now
      .subtract(const Duration(minutes: 1))
      .toIso8601String();
  final oldFailure = {
    'at': beforeExit,
    'kind': 'receipt',
    'operation': 'send',
    'outcome': 'unknown',
  };
  final prefs = DiagnosticPreferences({
    _events: jsonEncode([
      {'at': beforeExit, 'kind': 'lifecycle', 'state': 'paused'},
      oldFailure,
    ]),
    _failures: jsonEncode([oldFailure]),
  });
  final disk = fixture.MemorySecretStore();
  if (retired) disk.values[_journal] = _retired;
  return _Startup(
    disk: disk,
    prefs: prefs,
    beforeFirstRead: beforeFirstRead,
    beforePreferences: beforePreferences,
    failReads: failReads,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('an unreadable first credential read keeps early logs in RAM', () async {
    final run = await _start(failReads: {1});
    await run.log.initialize();
    run.recordFresh();
    await run.expectProtected();
    await run.startAccount();
    await run.expectCompleted();
  });

  for (final accountFirst in [false, true]) {
    test('a local retry reacquires the exit owner after one failed account '
        'startup read (account first: $accountFirst)', () async {
      final run = await _start(failReads: {accountFirst ? 1 : 2});
      if (accountFirst) await run.startAccount();
      await run.log.initialize();
      run.recordFresh();
      await run.expectProtected();
      if (!accountFirst) await run.startAccount();
      expect(run.log.clearFailed, isTrue);
      run.log.clear();
      await run.expectCompleted();
    });
  }

  test(
    'a retry without an account owner leaves an observed marker in place',
    () async {
      final run = await _start(failReads: {1});
      await run.log.initialize();
      run.recordFresh();
      expect(run.log.clearFailed, isTrue);
      run.log.clear();
      await run.expectProtected();
      expect(run.log.clearFailed, isTrue);
      await run.startAccount();
      await run.expectCompleted();
    },
  );

  test(
    'a later signed-out read releases the RAM-only gate without an account',
    () async {
      final run = await _start(failReads: {1, 2}, retired: false);
      await run.log.initialize();
      run.recordFresh();
      await pumpEventQueue();
      // Unreadable is a hold on restoring and saving. The older disk data is
      // still legitimate if the local retry proves there was no retirement.
      expect(run.ordinaryDiskStates, ['paused']);
      expect(run.failureDiskOutcomes, ['unknown']);
      expect(_exportedFailures(run.log), ['notFound']);
      expect(run.log.clearFailed, isTrue);
      run.log.clear();
      await pumpEventQueue();
      expect(run.log.clearFailed || run.log.clearInProgress, isFalse);
      expect(run.ordinaryDiskStates, ['paused', 'resumed']);
      expect(run.failureDiskOutcomes, ['unknown', 'notFound']);
      expect(run.removals, 0);
      expect(run.requests, 0);
    },
  );
  for (final canceled in [true, false]) {
    test('an unaccepted new login retains a pending exit through cold start '
        '(canceled: $canceled)', () async {
      final beforePreferences = Completer<void>();
      final run = await _start(
        failReads: {2},
        beforePreferences: beforePreferences.future,
      );
      final restoring = run.log.initialize();
      await pumpEventQueue();
      expect(run.reads, 1);
      final account = await run.startAccount(
        respond: (request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/v1/auth/native/login');
          return fixture.response(fixture.tokens());
        },
      );
      expect(account.error, 'secure_storage_unavailable');

      final entered = Completer<void>(), finishWrite = Completer<void>();
      run.disk.onWrite = (key, value) async {
        if (key == _journal && value.contains('"refreshToken"')) {
          entered.complete();
          await finishWrite.future;
          if (!canceled) {
            run.disk.values[key] = value;
            throw StateError('Credential write took effect before failing');
          }
        }
      };
      final login = account.login(
        username: 'account_a',
        password: 'synthetic password',
      );
      final refused = expectLater(
        login,
        throwsA(
          fixture.failure(
            canceled ? 'identity_changed' : 'secure_storage_unavailable',
          ),
        ),
      );
      await entered.future;
      final cancellation = canceled ? account.cancelAuthentication() : null;
      finishWrite.complete();
      await cancellation;
      await refused;
      expect(account.profile, isNull);
      expect(run.disk.values[_journal], anyOf(_retired, isNull));
      expect(run.failureDiskOutcomes, ['unknown']);

      final interrupted = run.fromCurrentDisk();
      await interrupted.initialize();
      final share = DiagnosticShareProbe();
      addTearDown(share.close);
      final file = await share.deliver(
        interrupted.captureExport(),
        reason: 'the old ordinary and failure logs are inaccessible',
      );
      expect(_failureOutcomes(file), isEmpty);
      expect(jsonEncode(file), isNot(contains('"state":"paused"')));

      run.recordFresh();
      beforePreferences.complete();
      await restoring;
      await run.expectCompleted(expectedRequests: 1, discardedCandidate: true);
    });
  }

  for (final canceled in [true, false]) {
    for (final heldRead in [null, ..._HeldStartupRead.values]) {
      test('an unaccepted login retains signed-out history '
          '(canceled: $canceled, held read: $heldRead)', () async {
        final releaseRestore = Completer<void>();
        final passive = heldRead == _HeldStartupRead.passiveCredential;
        final credentialLane = heldRead == _HeldStartupRead.credentialLane;
        final run = await _start(
          retired: false,
          beforeFirstRead: passive ? releaseRestore.future : null,
          beforePreferences:
              heldRead == _HeldStartupRead.ordinary || credentialLane
              ? releaseRestore.future
              : null,
        );
        if (heldRead == _HeldStartupRead.aliases) {
          final read = run.disk.onRead!;
          run.disk.onRead = (key) async {
            if (key == _aliases) await releaseRestore.future;
            return read(key);
          };
        }
        final restoring = run.log.initialize();
        await pumpEventQueue();
        expect(run.reads, 1);
        final account = await run.startAccount(
          respond: (request) async {
            expect(request.method, 'POST');
            expect(request.url.path, '/v1/auth/native/login');
            return fixture.response(fixture.tokens());
          },
        );
        expect(account.diagnosticLogin.signedOut, isTrue);
        final originalLogin = account.diagnosticLogin;
        if (heldRead == null) await restoring;

        var clears = 0;
        final writeStarted = Completer<void>(), finishWrite = Completer<void>();
        run.disk.onWrite = (key, value) async {
          if (key == _aliases && value.contains('"clearing":true')) clears++;
          if (key != _journal || !value.contains('"refreshToken"')) return;
          // The passive reader can see bytes written before the operation
          // finishes. Only the account lane can attest a restored login.
          if (passive || credentialLane) run.disk.values[key] = value;
          writeStarted.complete();
          await finishWrite.future;
          if (!canceled) {
            run.disk.values[key] = value;
            throw StateError('Candidate credential was written before error');
          }
        };

        final login = expectLater(
          account.login(username: 'account_a', password: 'synthetic password'),
          throwsA(
            fixture.failure(
              canceled ? 'identity_changed' : 'secure_storage_unavailable',
            ),
          ),
        );
        await writeStarted.future;
        if (passive) {
          releaseRestore.complete();
          await pumpEventQueue();
        }
        final ownerRead = credentialLane
            ? account.retryDiagnosticLoginRead()
            : null;
        final initialize = credentialLane ? account.initialize() : null;
        final cancellation = canceled ? account.cancelAuthentication() : null;
        finishWrite.complete();
        await cancellation;
        await login;
        await initialize;
        if (ownerRead != null) {
          expect(await ownerRead, DiagnosticStoredLogin.unreadable);
        }
        expect(account.profile, isNull);
        expect(account.diagnosticLogin, originalLogin);
        expect(run.disk.values[_journal], isNull);
        expect(run.requests, 1);

        run.recordFresh();
        if (!releaseRestore.isCompleted) releaseRestore.complete();
        await restoring;
        await pumpEventQueue();
        final cold = run.fromCurrentDisk();
        await cold.initialize();
        final share = DiagnosticShareProbe();
        addTearDown(share.close);
        final file = await share.deliver(
          cold.captureExport(),
          reason: 'unaccepted credentials cannot change who owns old records',
        );
        const outcomes = ['unknown', 'notFound'];
        const states = ['paused', 'resumed'];
        final ordinary = (file['events'] as List).cast<Map>();
        expect(_failureOutcomes(file), outcomes);
        expect(ordinary.map((event) => event['outcome']).nonNulls, outcomes);
        expect(ordinary.map((event) => event['state']).nonNulls, states);
        expect(run.ordinaryDiskStates, states);
        expect(run.failureDiskOutcomes, outcomes);
        expect(clears, 0);
      });
    }
  }

  test('a passive credential read waits for temporarily unavailable '
      'account proof before importing or isolating history', () async {
    final passiveRead = Completer<void>();
    final run = await _start(
      retired: false,
      beforeFirstRead: passiveRead.future,
      failReads: {2},
    );
    final restoring = run.log.initialize();
    await pumpEventQueue();
    expect(run.reads, 1);

    final delayedProofs = <DiagnosticStoredLogin>[];
    final account = AccountRepository(
      config: _config,
      store: run.disk,
      retireDiagnostics: run.log.retireAccountDiagnostics,
      observeStoredLogin: (evidence) {
        if (evidence == DiagnosticStoredLogin.unreadable) {
          run.log.observeAccountStoredLogin(evidence);
        } else {
          delayedProofs.add(evidence);
        }
      },
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/v1/auth/native/login');
        ++run.requests;
        return fixture.response(fixture.tokens());
      }),
    );
    addTearDown(account.dispose);
    addTearDown(
      run.log.attachDiagnosticLoginReader(account.retryDiagnosticLoginRead),
    );
    await account.initialize();
    expect(account.error, 'secure_storage_unavailable');
    expect(delayedProofs, isEmpty);

    final writeStarted = Completer<void>(), finishWrite = Completer<void>();
    var clears = 0;
    run.disk.onWrite = (key, value) async {
      if (key == _aliases && value.contains('"clearing":true')) clears++;
      if (key == _journal && value.contains('"refreshToken"')) {
        run.disk.values[key] = value;
        writeStarted.complete();
        await finishWrite.future;
      }
    };
    final login = expectLater(
      account.login(username: 'account_a', password: 'synthetic password'),
      throwsA(fixture.failure('identity_changed')),
    );
    await writeStarted.future;
    expect(delayedProofs, [DiagnosticStoredLogin.signedOut]);
    passiveRead.complete();
    await restoring;
    await pumpEventQueue();
    expect(_exportedFailures(run.log), isEmpty);
    expect(run.failureDiskOutcomes, ['unknown']);
    expect(clears, 0);

    final canceled = account.cancelAuthentication();
    finishWrite.complete();
    await canceled;
    await login;
    expect(run.requests, 1);
    expect(run.disk.values[_journal], isNull);

    run.recordFresh();
    for (final proof in delayedProofs) {
      run.log.observeAccountStoredLogin(proof);
    }
    await pumpEventQueue();
    expect(run.ordinaryDiskStates, ['paused', 'resumed']);
    expect(run.failureDiskOutcomes, ['unknown', 'notFound']);
    expect(clears, 0);
    final cold = run.fromCurrentDisk();
    await cold.initialize();
    final share = DiagnosticShareProbe();
    addTearDown(share.close);
    final file = await share.deliver(
      cold.captureExport(),
      reason: 'the credential owner resolved the deferred import',
    );
    expect(_failureOutcomes(file), ['unknown', 'notFound']);
  });

  for (final rejected in _RejectedCandidate.values) {
    test('an unaccepted credential preserves a displaced continuous login '
        'after a failed startup read ($rejected)', () async {
      final image = await _savedDiagnosticHistory(signedIn: true);
      final savedLogin = image.secrets[_journal]!;
      final run = _Startup(
        disk: fixture.MemorySecretStore()..values.addAll(image.secrets),
        prefs: DiagnosticPreferences(image.prefs),
        failReads: {2},
      );
      await run.log.initialize();
      expect(run.reads, 1);
      final requested = Completer<void>();
      final reply = Completer<http.Response>();
      final account = await run.startAccount(
        respond: (request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/v1/auth/native/login');
          requested.complete();
          return reply.future;
        },
      );
      expect(account.error, 'secure_storage_unavailable');

      final startedWrite = Completer<void>(), finishWrite = Completer<void>();
      var clears = 0;
      run.disk.onWrite = (key, value) async {
        if (key == _aliases && value.contains('"clearing":true')) clears++;
        if (key != _journal ||
            jsonDecode(value)['account']?['id'] != 'account_b') {
          return;
        }
        run.disk.values[key] = value;
        startedWrite.complete();
        await finishWrite.future;
        if (rejected == _RejectedCandidate.afterWriteFailure) {
          throw StateError('The candidate write was applied before the error');
        }
      };
      final failed = expectLater(
        account.login(username: 'account_b', password: 'synthetic password'),
        throwsA(
          fixture.failure(
            rejected == _RejectedCandidate.afterWriteFailure
                ? 'secure_storage_unavailable'
                : 'identity_changed',
          ),
        ),
      );
      await requested.future;
      if (rejected == _RejectedCandidate.beforeWrite) {
        await account.cancelAuthentication();
        reply.complete(fixture.response(fixture.tokens(id: 'account_b')));
        expect(startedWrite.isCompleted, isFalse);
      } else {
        reply.complete(fixture.response(fixture.tokens(id: 'account_b')));
        await startedWrite.future;
        expect(run.disk.values[_journal], isNot(savedLogin));
        final cancellation = rejected == _RejectedCandidate.duringWrite
            ? account.cancelAuthentication()
            : null;
        finishWrite.complete();
        await cancellation;
      }
      await failed;
      expect(account.profile, isNull);
      expect(run.requests, 1);

      run.recordFresh();
      await pumpEventQueue();
      final cold = run.fromCurrentDisk();
      await cold.initialize();
      final share = DiagnosticShareProbe();
      addTearDown(share.close);
      final file = await share.deliver(
        cold.captureExport(),
        reason: 'the earlier credential still owns the continuous history',
      );
      expect(run.disk.values[_journal] == savedLogin, isTrue);
      expect(_failureOutcomes(file), ['unknown', 'notFound']);
      expect(run.ordinaryDiskStates, ['paused', 'resumed']);
      expect(run.failureDiskOutcomes, ['unknown', 'notFound']);
      expect(jsonDecode(run.disk.values[_aliases]!)['revokedCount'], 1);
      expect(clears, 0);
    });
  }

  for (final canceled in [true, false]) {
    test('a rejected replacement restores the sealed login it displaced '
        '(canceled: $canceled)', () async {
      final secrets = fixture.MemorySecretStore();
      var logins = 0;
      final account = fixture.repository(secrets, (request) {
        if (!fixture.isLogin(request)) {
          throw http.ClientException('Synthetic lost refresh response');
        }
        return fixture.response(
          ++logins == 1
              ? fixture.tokens(expires: 1)
              : fixture.tokens(access: 'b', refresh: 's'),
        );
      });
      await account.login(
        username: 'account_a',
        password: 'synthetic password',
      );
      await expectLater(
        account.events(),
        throwsA(fixture.failure('network_unknown')),
      );
      final sealed = secrets.values[fixture.storageKey]!;
      expect(account.needsReauthentication, isTrue);

      final startedWrite = Completer<void>(), finishWrite = Completer<void>();
      secrets.onWrite = (key, value) async {
        if (jsonDecode(value)['refreshToken'] != fixture.token('s')) return;
        secrets.values[key] = value;
        startedWrite.complete();
        await finishWrite.future;
        if (!canceled) {
          throw StateError('Replacement write completed before error');
        }
      };
      final replacement = expectLater(
        account.login(username: 'account_a', password: 'synthetic password'),
        throwsA(
          fixture.failure(
            canceled ? 'identity_changed' : 'secure_storage_unavailable',
          ),
        ),
      );
      await startedWrite.future;
      final cancellation = canceled ? account.cancelAuthentication() : null;
      finishWrite.complete();
      await cancellation;
      await replacement;
      expect(secrets.values[fixture.storageKey] == sealed, isTrue);
      expect(account.profile?.id, 'account_a');
      expect(account.needsReauthentication, isTrue);
      expect(logins, 2);
    });
  }

  test('an accepted new login can take over a pending exit', () async {
    final beforePreferences = Completer<void>();
    final run = await _start(
      failReads: {2},
      beforePreferences: beforePreferences.future,
    );
    final restoring = run.log.initialize();
    await pumpEventQueue();
    final account = await run.startAccount(
      startHosts: true,
      respond: (request) async {
        if (request.method == 'POST') {
          expect(request.url.path, '/v1/auth/native/login');
          return fixture.response(fixture.tokens());
        }
        switch (request.url.path) {
          case '/v1/account/devices':
            return fixture.response({'devices': []});
          case '/v1/account/sessions':
            return fixture.response({
              'sessions': [
                {'id': '11111111-1111-4111-8111-111111111111', 'current': true},
              ],
            });
          case '/v1/account':
            return fixture.response(fixture.account());
          default:
            throw StateError('Unexpected synthetic account request');
        }
      },
    );
    expect(account.error, 'secure_storage_unavailable');

    await account.login(username: 'account_a', password: 'synthetic password');
    expect(account.profile?.id, 'account_a');
    run.recordFresh();
    beforePreferences.complete();
    await restoring;
    await pumpEventQueue();

    expect(run.removals, 0);
    expect(jsonDecode(run.disk.values[_journal]!)['refreshToken'], isNotNull);
    expect(run.ordinaryDiskStates, ['resumed']);
    expect(run.failureDiskOutcomes, ['notFound']);
    final cold = run.fromCurrentDisk();
    await cold.initialize();
    expect(_exportedFailures(cold), ['notFound']);
  });

  test('account evidence can release a deferred startup import', () async {
    final run = await _start(failReads: {1, 2}, retired: false);
    await run.log.initialize();
    run.recordFresh();
    await pumpEventQueue();
    expect(_exportedFailures(run.log), ['notFound']);
    expect(run.failureDiskOutcomes, ['unknown']);

    await run.startAccount();
    await pumpEventQueue();
    expect(run.log.clearFailed || run.log.clearInProgress, isFalse);
    expect(run.ordinaryDiskStates, ['paused', 'resumed']);
    expect(run.failureDiskOutcomes, ['unknown', 'notFound']);
    expect(_exportedFailures(run.log), ['unknown', 'notFound']);
    expect(run.removals, 0);
    expect(run.requests, 0);
  });

  for (final directoryCode in [null, 200, 503]) {
    for (final failedReadFirst in [false, true]) {
      test(
        'verified cold-start history survives a stale credential read failure '
        '(directory: $directoryCode, failed read first: $failedReadFirst)',
        () async {
          final signedIn = directoryCode != null;
          final image = await _savedDiagnosticHistory(signedIn: signedIn);
          final firstRead = Completer<void>(), preferences = Completer<void>();
          final run = _Startup(
            disk: fixture.MemorySecretStore()..values.addAll(image.secrets),
            prefs: DiagnosticPreferences(image.prefs),
            failReads: {1},
            beforeFirstRead: firstRead.future,
            beforePreferences: preferences.future,
          );
          var cuts = 0;
          run.disk.onWrite = (key, value) async {
            if (key == _aliases && value.contains('"clearing":true')) cuts++;
          };
          final restoring = run.log.initialize();
          await pumpEventQueue();
          expect(run.reads, 1);
          if (failedReadFirst) {
            firstRead.complete();
            await pumpEventQueue();
          }
          final account = await run.startAccount(
            signedIn: signedIn,
            startHosts: true,
            respond: (request) async {
              expect(request.method, 'GET');
              switch (request.url.path) {
                case '/v1/account':
                  return fixture.response(fixture.account());
                case '/v1/account/sessions':
                  return fixture.response({
                    'sessions': [
                      {
                        'id': '11111111-1111-4111-8111-111111111111',
                        'current': true,
                      },
                    ],
                  });
                case '/v1/account/devices':
                  if (directoryCode == 503) {
                    return fixture.response({
                      'error': 'service_unavailable',
                    }, 503);
                  }
                  return fixture.response({
                    'devices': [
                      {
                        'deviceId': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                        'revoked': true,
                      },
                    ],
                  });
                default:
                  throw StateError('Unexpected synthetic account request');
              }
            },
          );
          expect(account.hasDeviceDirectory, directoryCode == 200);
          expect(run.requests, signedIn ? 3 : 0);
          if (!failedReadFirst) firstRead.complete();

          run.recordFresh();
          preferences.complete();
          await restoring;
          await pumpEventQueue();
          expect(cuts, 0);
          expect(run.ordinaryDiskStates, ['paused', 'resumed']);
          expect(run.failureDiskOutcomes, ['unknown', 'notFound']);
          expect(_exportedFailures(run.log), ['unknown', 'notFound']);
          expect(run.log.clearFailed || run.log.clearInProgress, isFalse);
          if (signedIn) {
            expect(jsonDecode(run.disk.values[_aliases]!)['revokedCount'], 1);
          }
          final cold = run.fromCurrentDisk();
          await cold.initialize();
          expect(_exportedFailures(cold), ['unknown', 'notFound']);
          final share = DiagnosticShareProbe();
          addTearDown(share.close);
          final file = await share.deliver(
            cold.captureExport(),
            reason: 'the verified retained history survives disk and sharing',
          );
          expect(_failureOutcomes(file), ['unknown', 'notFound']);
        },
      );
    }
  }

  test(
    'a confirmed absence before diagnostics restores does not strand saves',
    () async {
      final run = await _start(failReads: {1}, retired: false);
      await run.startAccount();
      await run.log.initialize();
      run.recordFresh();
      await pumpEventQueue();

      expect(run.log.clearFailed || run.log.clearInProgress, isFalse);
      expect(run.ordinaryDiskStates, ['paused', 'resumed']);
      expect(run.failureDiskOutcomes, ['unknown', 'notFound']);
      expect(run.removals, 0);
      expect(run.requests, 0);
    },
  );
}
