import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import 'account_repository_test.dart' as fixture;
import 'support/diagnostic_terminal.dart';
import 'support/fakes.dart';

const _eventsKey = 'diagnostics.events.v1';
const _failuresKey = 'diagnostics.sendFailures.v1';
const _checkpointKey = 'diagnostics.computerAliases.v1';
const _retiredJournal = '{"rotating":true,"diagnosticCheckpointBound":false}';
const _session = '11111111-1111-4111-8111-111111111111';
const _revokedId = '11111111111111111111111111111111';
final _relay = AppConfig(
  apiOrigin: Uri.https('api.agentkib.com'),
  accountOrigin: Uri.https('account.agentkib.com'),
  clientId: 'agentkib-remote-ios',
);

enum _Order { wuj, uwj, ujw }

enum _DeleteMarker { normal, timeout, failsOnce }

enum _Relog { none, forbidden, malformed, writeFails, accepted }

enum _DurableBoundary {
  isolationBeforeWrite,
  isolationWritten,
  isolationVerified,
  journalBeforeWrite,
  journalWritten,
  journalVerified,
  removalBeforeWrite,
  removalWritten,
  removalVerified,
}

class _WarningTimer implements Timer {
  _WarningTimer(this._callback);

  void Function()? _callback;
  @override
  bool get isActive => _callback != null;
  @override
  int tick = 0;
  @override
  void cancel() => _callback = null;

  void expire() {
    final callback = _callback!;
    _callback = null;
    tick++;
    callback();
  }
}

class _WarningClock {
  _WarningTimer? _timer;
  final _accountDeadlines = <_WarningTimer>[];

  Future<void> run(Future<void> Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (_, parent, zone, delay, callback) {
        if (delay > const Duration(seconds: 4) &&
            delay <= const Duration(seconds: 5)) {
          return _timer = _WarningTimer(zone.bindCallback(callback));
        }
        if (delay == const Duration(seconds: 2)) {
          final timer = _WarningTimer(zone.bindCallback(callback));
          _accountDeadlines.add(timer);
          return timer;
        }
        return parent.createTimer(zone, delay, callback);
      },
    ),
  );

  void expireAccountWait() {
    final accountDeadline = _accountDeadlines.where((timer) => timer.isActive);
    expect(
      accountDeadline,
      hasLength(1),
      reason: 'The login operation still waits',
    );
    accountDeadline.single.expire();
  }

  void expire() {
    expireAccountWait();
    expect(_timer?.isActive, isTrue, reason: 'The clear warning was scheduled');
    _timer!.expire();
  }
}

class _Harness {
  _Harness({
    required this.history,
    DiagnosticDisk? image,
    this.relog = _Relog.none,
  }) : prefs = DiagnosticPreferences(image?.prefs),
       secrets = fixture.MemorySecretStore()
         ..values.addAll(image?.secrets ?? {}) {
    log = AppDiagnostics(
      now: () => DateTime.utc(2026, 12, 15, 8),
      loadStore: () async => prefs,
      secretStore: secrets,
      loadDiagnosticLogin: () =>
          AccountRepository.readDiagnosticLoginContinuity(secrets, _relay),
    )..addListener(_diagnosticChanged);
    account = AccountRepository(
      config: _relay,
      store: secrets,
      retireDiagnostics: log.retireAccountDiagnostics,
      client: MockClient((request) async {
        switch ((request.method, request.url.path)) {
          case ('POST', '/v1/auth/native/login'):
            return switch (relog) {
              _Relog.forbidden => fixture.response({
                'error': 'invalid_credentials',
              }, 403),
              _Relog.malformed => fixture.response({'ok': true}),
              _ => fixture.response(fixture.tokens()),
            };
          case ('GET', '/v1/account/devices'):
            return fixture.response({
              'devices': [
                if (history == 1) {'deviceId': _revokedId, 'revoked': true},
              ],
            });
          case ('GET', '/v1/account/sessions'):
            return fixture.response({
              'sessions': [
                {'id': _session, 'current': true},
              ],
            });
          case ('POST', '/v1/auth/logout'):
          case ('DELETE', '/v1/account'):
            remoteOperations++;
            await remoteOutcome.future;
            return fixture.response({'ok': true});
          default:
            throw StateError('Unexpected synthetic account request');
        }
      }),
    );
    account.setDiagnosticRevocationHandlers(
      observeFact: log.applyAccountRevocation,
      isRetired: log.isAccountDeviceRetired,
    );
    boundaries = account.diagnosticLoginBoundaries.listen((boundary) {
      if (boundary == DiagnosticLoginBoundary.acceptedLogin) {
        final generation = account.identityGeneration;
        unawaited(
          log.clearForAcceptedLogin(allowAccountAliases: true).then((ok) async {
            if (ok) await account.bindDiagnosticCheckpoint(generation);
          }),
        );
      }
    });
  }

  final int history;
  final _Relog relog;
  final DiagnosticPreferences prefs;
  final fixture.MemorySecretStore secrets;
  final remoteOutcome = Completer<void>();
  final host = FakeHostClient(
    HostConnection.https(Uri.https('synthetic-pairing.example.test')),
  );
  late final AppDiagnostics log;
  late final AccountRepository account;
  late final StreamSubscription<DiagnosticLoginBoundary> boundaries;
  int remoteOperations = 0;

  void _diagnosticChanged() {}

  String get authKey =>
      secrets.values.keys.singleWhere((key) => key.startsWith('account.v1.'));

  DiagnosticDisk get disk =>
      (secrets: Map.of(secrets.values), prefs: Map.of(prefs.values));

  Future<void> signIn() =>
      account.login(username: 'account_a', password: 'synthetic password');

  void record({required bool old, bool signedIn = false}) {
    final proof = log.verifyComputer(
      host,
      deviceId: host.identity!.device!.id,
      login: signedIn ? (accountId: 'account_a', sessionId: _session) : null,
    );
    expect(proof, isNotNull);
    log.recordLifecycle(
      old ? DiagnosticLifecycleState.paused : DiagnosticLifecycleState.resumed,
    );
    log.recordReceipt(
      hostKey: host.connection.baseUri.origin,
      operation: DiagnosticOperation.send,
      outcome: old
          ? DiagnosticReceiptOutcome.unknown
          : DiagnosticReceiptOutcome.notFound,
      computer: proof,
    );
  }

  Iterable<String?> persistedOutcomes(String key) =>
      _outcomes(prefs.getString(key));

  Future<void> close() async {
    await boundaries.cancel();
    account.dispose();
    log.dispose();
    host.close();
  }
}

Iterable<String?> _outcomes(String? list) => (jsonDecode(list ?? '[]') as List)
    .map((row) => (row as Map)['outcome'] as String?);

List<Object?> _failures(AppDiagnostics log) =>
    ((jsonDecode(log.exportJson()) as Map)['sendFailureEvents'] as List?) ?? [];

void _expectFreshOnly(AppDiagnostics log) {
  expect(_failures(log).map((row) => (row as Map)['outcome']), ['notFound']);
  expect(log.exportJson(), isNot(contains('"state": "paused"')));
}

Future<DiagnosticDisk> _checkOriginal(
  _WarningClock warning, {
  required List<_Harness> runs,
  required bool delete,
  required int history,
  required _Order order,
  required _DeleteMarker deletion,
  required DiagnosticShareProbe share,
  required Map<_DurableBoundary, DiagnosticDisk> snapshots,
}) async {
  final run = _Harness(history: history);
  runs.add(run);
  await run.log.initialize();
  await run.account.initialize();
  final signIn = run.signIn();
  await pumpEventQueue(times: 3);
  await signIn;
  await run.account.devices();
  await pumpEventQueue(times: 3);
  expect(run.account.diagnosticCheckpointBound, isTrue);
  expect(
    (jsonDecode(run.secrets.values[_checkpointKey]!) as Map)['revokedCount'] ??
        0,
    history,
  );
  run.record(old: true, signedIn: true);
  await pumpEventQueue(times: 3);
  expect(run.persistedOutcomes(_failuresKey), ['unknown']);
  final preview = run.log.captureExport();
  _expectSharedEvents(
    await share.deliver(preview, reason: 'Before the account ends'),
    old: true,
  );
  final pendingFile = await share.holdWritten(preview);
  final auth = run.authKey;
  void observe(_DurableBoundary phase) =>
      snapshots.putIfAbsent(phase, () => run.disk);
  bool isIsolation(String? value) => value?.contains('"clearing":true') == true;

  final w = Completer<void>(), j = Completer<void>(), drop = Completer<void>();
  var reachedW = false,
      reachedJ = false,
      markerDeletes = 0,
      markerReadbacks = 0;
  run.secrets.onWrite = (key, value) async {
    if (key == _checkpointKey && isIsolation(value)) {
      observe(_DurableBoundary.isolationBeforeWrite);
      reachedW = true;
      await w.future;
    }
    if (key == auth && value == _retiredJournal) {
      observe(_DurableBoundary.journalBeforeWrite);
      reachedJ = true;
      await j.future;
    }
  };
  run.secrets.onRead = (key) async {
    final value = run.secrets.values[key];
    if (key == _checkpointKey && isIsolation(value)) {
      observe(_DurableBoundary.isolationWritten);
    }
    if (key == auth && value == _retiredJournal) {
      observe(_DurableBoundary.journalWritten);
      markerReadbacks++;
    } else if (key == auth && markerDeletes > 0 && value == null) {
      observe(_DurableBoundary.removalWritten);
    }
    return value;
  };
  run.prefs.beforeRemoval = (key) {
    if (key == _eventsKey) observe(_DurableBoundary.isolationVerified);
  };
  run.secrets.onDelete = (key) async {
    if (key != auth) return;
    observe(_DurableBoundary.removalBeforeWrite);
    markerDeletes++;
    await drop.future;
    if (deletion == _DeleteMarker.failsOnce && markerDeletes == 1) {
      throw StateError('Synthetic removal failed once');
    }
  };
  final ending = delete ? run.account.deleteAccount() : run.account.logout();
  await pumpEventQueue(times: 3);
  expect(run.remoteOperations, 1);
  expect(reachedW, isTrue);
  expect(preview.isCurrent(), isFalse);
  expect(await pendingFile.finish(), isNull);
  run.record(old: false);
  await pumpEventQueue(times: 3);
  _expectFreshOnly(run.log);

  if (order == _Order.wuj) {
    w.complete();
    await pumpEventQueue(times: 3);
    expect(run.prefs.values[_eventsKey], isNull);
  }
  run.remoteOutcome.complete();
  await pumpEventQueue(times: 3);
  expect(run.account.profile, isNull);
  expect(reachedJ, isTrue);
  if (order == _Order.uwj) {
    w.complete();
    await pumpEventQueue(times: 3);
    expect(run.prefs.values[_eventsKey], isNull);
  }
  j.complete();
  await pumpEventQueue(times: 3);
  expect(run.secrets.values[auth], _retiredJournal);
  expect(markerReadbacks, greaterThanOrEqualTo(1));
  observe(_DurableBoundary.journalVerified);
  expect(run.persistedOutcomes(_failuresKey), isNot(contains('notFound')));
  final image = run.disk;
  if (order == _Order.ujw) {
    expect(markerDeletes, 0);
    expect(run.persistedOutcomes(_failuresKey), ['unknown']);
    w.complete();
    await pumpEventQueue(times: 3);
  }
  expect(markerDeletes, 1);
  expect(run.prefs.values[_failuresKey], isNull);
  expect(run.log.clearInProgress, isTrue);

  if (deletion == _DeleteMarker.timeout) {
    warning.expire();
    await pumpEventQueue(times: 3);
    await ending;
    expect(run.log.clearFailed, isTrue);
    expect(run.secrets.values[auth], _retiredJournal);
    expect(run.prefs.values[_failuresKey], isNull);
  }
  drop.complete();
  await pumpEventQueue(times: 3);
  if (deletion == _DeleteMarker.failsOnce) {
    expect(run.log.clearFailed, isTrue);
    expect(run.secrets.values[auth], _retiredJournal);
    expect(run.prefs.values[_failuresKey], isNull);
    run.log.clear();
    await pumpEventQueue(times: 3);
    expect(markerDeletes, 2);
  }
  await ending;
  expect(run.remoteOperations, 1);
  expect(run.secrets.values[auth], isNull);
  expect(run.log.clearFailed || run.log.clearInProgress, isFalse);
  expect(run.persistedOutcomes(_eventsKey).whereType<String>(), ['notFound']);
  expect(run.persistedOutcomes(_failuresKey), ['notFound']);
  observe(_DurableBoundary.removalVerified);
  _expectFreshOnly(run.log);
  _expectSharedEvents(
    await share.deliver(
      run.log.captureExport(),
      reason: 'After marker release',
    ),
    old: false,
  );
  return image;
}

void _expectSharedEvents(Map document, {required bool old}) {
  final outcome = old ? 'unknown' : 'notFound';
  expect(
    (document['events'] as List)
        .cast<Map>()
        .map((row) => row['state'])
        .nonNulls,
    [old ? 'paused' : 'resumed'],
  );
  expect(
    (document['sendFailureEvents'] as List).cast<Map>().map(
      (row) => row['outcome'],
    ),
    [outcome],
  );
}

Future<void> _checkInterruptedWrites(
  Map<_DurableBoundary, DiagnosticDisk> snapshots, {
  required int history,
}) async {
  expect(snapshots.keys, unorderedEquals(_DurableBoundary.values));
  for (final (phase, image) in [
    for (final entry in snapshots.entries) (entry.key, entry.value),
  ]) {
    final auth = image.secrets.entries
        .where((entry) => entry.key.startsWith('account.v1.'))
        .firstOrNull
        ?.value;
    final table = jsonDecode(image.secrets[_checkpointKey] ?? '{}') as Map;
    final removed = !image.prefs.containsKey(_failuresKey);
    final marker =
        auth == _retiredJournal ||
        table['clearing'] == true ||
        table['cleared'] == true;
    final completed = phase == _DurableBoundary.removalVerified;
    final expected = completed
        ? ['notFound']
        // An interruption in front of both actual writes has no durable
        // evidence. The snapshot can still include the old, intact login.
        : marker || removed
        ? <String>[]
        : ['unknown'];
    final boot = _Harness(history: history, image: image);
    try {
      await boot.log.initialize();
      expect(
        _failures(boot.log).cast<Map>().map((row) => row['outcome']),
        expected,
        reason: '$phase retained failure log',
      );
      final events =
          (jsonDecode(boot.log.captureExport().document) as Map)['events']
              as List;
      expect(
        events.cast<Map>().map((row) => row['state']).nonNulls,
        expected.map((outcome) => outcome == 'unknown' ? 'paused' : 'resumed'),
        reason: '$phase retained ordinary log',
      );
      expect(boot.remoteOperations, 0, reason: '$phase no remote retry');
    } finally {
      await boot.close();
    }
  }
}

Future<void> _checkRecovery(
  DiagnosticDisk image, {
  required List<_Harness> runs,
  required bool accountFirst,
  required int history,
  required _Relog relog,
  required DiagnosticShareProbe share,
}) async {
  final run = _Harness(history: history, image: image, relog: relog);
  runs.add(run);
  final auth = run.authKey;
  final releaseClear = Completer<void>();
  var attemptedNewKey = false, recoveredMarkerDeletes = 0;
  run.secrets.onWrite = (key, value) async {
    if (key == _checkpointKey && value.contains('"clearing":true')) {
      await releaseClear.future;
    }
    if (relog == _Relog.writeFails &&
        key == auth &&
        value.contains('refreshToken')) {
      attemptedNewKey = true;
      throw StateError('Synthetic candidate credential write failed');
    }
  };
  run.secrets.onDelete = (key) async {
    if (key == auth) recoveredMarkerDeletes++;
  };
  if (accountFirst) await run.account.initialize();
  final initialized = run.log.initialize();
  await pumpEventQueue(times: 3);
  expect(_failures(run.log), isEmpty);
  if (!accountFirst) await run.account.initialize();
  await pumpEventQueue(times: 3);
  expect(run.secrets.values[auth], _retiredJournal);
  String? loginFailure;
  if (relog != _Relog.accepted) run.record(old: false);
  final candidate = relog == _Relog.none
      ? Future<void>.value()
      : run.signIn().onError<AccountException>((error, _) {
          loginFailure = error.code;
        });
  await pumpEventQueue(times: 3);
  await candidate;
  final accepted = relog == _Relog.accepted;
  expect(run.account.profile != null, accepted);
  expect(loginFailure != null, relog != _Relog.none && !accepted);
  expect(attemptedNewKey, relog == _Relog.writeFails);
  expect(run.persistedOutcomes(_failuresKey), isNot(contains('notFound')));
  if (accepted) run.record(old: false, signedIn: true);
  releaseClear.complete();
  await pumpEventQueue(times: 3);
  await initialized;
  await pumpEventQueue(times: 3);
  _expectFreshOnly(run.log);
  expect(run.log.clearFailed || run.log.clearInProgress, isFalse);
  expect(recoveredMarkerDeletes, accepted ? 0 : 1);
  expect(run.remoteOperations, 0);
  expect(
    run.secrets.values[auth],
    accepted ? contains('refreshToken') : isNull,
  );
  expect(run.persistedOutcomes(_failuresKey), ['notFound']);

  final nextBoot = _Harness(history: 0, image: run.disk);
  runs.add(nextBoot);
  await nextBoot.log.initialize();
  await pumpEventQueue(times: 3);
  _expectFreshOnly(nextBoot.log);
  _expectSharedEvents(
    await share.deliver(nextBoot.log.captureExport(), reason: 'After restart'),
    old: false,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a delayed release never removes a later login or exit journal', () {
    final warning = _WarningClock();
    return warning.run(() async {
      final releases = <Future<bool> Function()>[];
      final store = fixture.MemorySecretStore();
      var remoteLogoutCount = 0;
      final account = AccountRepository(
        config: _relay,
        store: store,
        retireDiagnostics: (event, {releaseLogin}) async {
          if (event == DiagnosticRetirement.endedLogin) {
            releases.add(releaseLogin!);
          }
          return true;
        },
        client: MockClient((request) async {
          if (fixture.isLogin(request)) {
            return fixture.response(fixture.tokens());
          }
          expect(request.url.path, '/v1/auth/logout');
          remoteLogoutCount++;
          return fixture.response({'ok': true});
        }),
      );
      addTearDown(account.dispose);
      Future<void> newLogin() =>
          account.login(username: 'account_a', password: 'synthetic password');

      await account.initialize();
      await newLogin();
      final auth = store.values.keys.single;
      final first = account.logout();
      await pumpEventQueue(times: 3);
      expect(releases, hasLength(1));
      expect(store.values[auth], _retiredJournal);
      warning.expireAccountWait();
      await first;

      await newLogin();
      final credentials = store.values[auth];
      expect(credentials, contains('refreshToken'));
      expect(await releases.first(), isFalse);
      expect(store.values[auth], credentials);

      final second = account.logout();
      await pumpEventQueue(times: 3);
      expect(releases, hasLength(2));
      expect(store.values[auth], _retiredJournal);
      expect(await releases.first(), isFalse);
      expect(store.values[auth], _retiredJournal);
      expect(await releases.last(), isTrue);
      await second;
      expect(store.values[auth], isNull);
      expect(remoteLogoutCount, 2);
    });
  });

  // This is group C from the bounded retirement model. W is the app's durable
  // isolation, U is the remote login outcome and J is its journal readback.
  for (final delete in [false, true]) {
    for (final history in [0, 1]) {
      for (final order in _Order.values) {
        for (final deletion in _DeleteMarker.values) {
          for (final accountFirst in [false, true]) {
            for (final relog in _Relog.values) {
              test('retirement delete=$delete h=$history $order $deletion '
                  'account-first=$accountFirst $relog', () {
                final warning = _WarningClock();
                return warning.run(() async {
                  final runs = <_Harness>[];
                  final share = DiagnosticShareProbe();
                  final snapshots = <_DurableBoundary, DiagnosticDisk>{};
                  addTearDown(share.close);
                  try {
                    final image = await _checkOriginal(
                      warning,
                      runs: runs,
                      delete: delete,
                      history: history,
                      order: order,
                      deletion: deletion,
                      share: share,
                      snapshots: snapshots,
                    );
                    await _checkInterruptedWrites(snapshots, history: history);
                    await _checkRecovery(
                      image,
                      runs: runs,
                      accountFirst: accountFirst,
                      history: history,
                      relog: relog,
                      share: share,
                    );
                  } finally {
                    for (final run in runs) {
                      await run.close();
                    }
                  }
                });
              });
            }
          }
        }
      }
    }
  }
}
