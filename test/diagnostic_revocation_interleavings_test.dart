import 'dart:async';
import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:crypto/crypto.dart';
import 'package:agentkib_remote/core/diagnostic_revocation_facts.dart';
import 'package:agentkib_remote/core/diagnostic_revocation_reconciler.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'account_repository_test.dart' as fixture;
import 'account_repository_test.dart' show MemorySecretStore;
import 'support/diagnostic_terminal.dart';

Iterable<List<String>> _interleave(List<List<String>> operations) sync* {
  if (operations.every((events) => events.isEmpty)) {
    yield const [];
    return;
  }
  for (var index = 0; index < operations.length; index++) {
    if (operations[index].isEmpty) continue;
    final remaining = [...operations]..[index] = operations[index].sublist(1);
    for (final suffix in _interleave(remaining)) {
      yield [operations[index].first, ...suffix];
    }
  }
}

// Enumerate possible historical sets directly. The scenario's actual old
// device ID is known by the fixture, but the phone only has its old count.
Iterable<Set<String>> _possibleHistory(
  Set<String> candidates,
  int count,
) sync* {
  if (count == 0) {
    yield {};
    return;
  }
  final remaining = candidates.toList();
  while (remaining.length >= count) {
    final head = remaining.removeAt(0);
    for (final suffix in _possibleHistory(remaining.toSet(), count - 1)) {
      yield {head, ...suffix};
    }
  }
}

Iterable<Set<String>> _subsets(Set<String> values) sync* {
  for (var size = 0; size <= values.length; size++) {
    yield* _possibleHistory(values, size);
  }
}

DiagnosticDirectoryFact _directory(
  int request,
  Map<String, bool> rows, {
  bool complete = true,
  bool bound = true,
}) => DiagnosticDirectoryFact(
  request: request,
  rows: rows,
  complete: complete,
  compatibleRelay: true,
  bound: bound,
  mayBind: bound,
  comparisonLost: () {},
  checkpointEstablished: () {},
);

const _old = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _local = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _independent = 'cccccccccccccccccccccccccccccccc';
const _later = 'dddddddddddddddddddddddddddddddd';

class _HeldRequest<T> {
  final requested = Completer<void>();
  final response = Completer<http.Response>();
  late Future<T> settled;

  Future<http.Response> receive() {
    requested.complete();
    return response.future;
  }
}

class _AppEvidence {
  _AppEvidence(DiagnosticDisk image, {required bool delayInitialRead})
    : prefs = DiagnosticPreferences(image.prefs),
      secret = MemorySecretStore()..values.addAll(image.secrets) {
    final initialCheckpoint = secret.values[_checkpoint];
    secret.onRead = (key) async {
      if (key != _checkpoint) return secret.values[key];
      if (!entered.isCompleted && delayInitialRead) {
        entered.complete();
        await initial.future;
        return initialCheckpoint;
      }
      lastCheckpointRead = secret.values[key];
      return lastCheckpointRead;
    };
    app = AppDiagnostics(
      now: () => now,
      loadStore: () async => prefs,
      secretStore: secret,
      loadDiagnosticLogin: () =>
          AccountRepository.readDiagnosticLoginContinuity(secret, _relay),
    );
    account = AccountRepository(
      config: _relay,
      store: secret,
      retireDiagnostics: app.retireAccountDiagnostics,
      client: MockClient((request) async {
        return switch ((request.method, request.url.path)) {
          ('GET', '/v1/account') => fixture.response(fixture.account()),
          ('GET', '/v1/account/devices') => _reading!.receive(),
          ('POST', '/v1/auth/reauth') => fixture.response({'ok': true}),
          ('DELETE', '/v1/account/devices/$_local') => _revoking!.receive(),
          _ => throw StateError('Unexpected synthetic account request'),
        };
      }),
    );
    account.setDiagnosticRevocationHandlers(
      observeFact: (fact) {
        reconciler.accept(fact, _position);
        final confirmation = app.applyAccountRevocation(fact);
        if (fact is DiagnosticRevokeCompletion) _receiptArrived!.complete();
        return confirmation;
      },
      isRetired: app.isAccountDeviceRetired,
    );
  }

  static const _checkpoint = 'diagnostics.computerAliases.v1';
  static const _events = 'diagnostics.events.v1';
  static const _failures = 'diagnostics.sendFailures.v1';
  static final _relay = AppConfig(
    apiOrigin: Uri.https('api.agentkib.com'),
    accountOrigin: Uri.https('account.agentkib.com'),
    clientId: 'agentkib-remote-ios',
  );
  static final _credentialKey =
      'account.v1.${sha256.convert(utf8.encode('${_relay.apiOrigin}|${_relay.clientId}'))}';
  static final _epoch = DateTime.utc(2026);
  final reconciler = DiagnosticRevocationReconciler();
  final DiagnosticPreferences prefs;
  final MemorySecretStore secret;
  final initial = Completer<void>();
  final entered = Completer<void>();
  late final AppDiagnostics app;
  late final AccountRepository account;
  late final Future<void> _restore;
  _HeldRequest<List<AccountDevice>>? _reading;
  _HeldRequest<Map<String, Object?>>? _revoking;
  Completer<void>? _receiptArrived;
  bool receiptReturned = false;
  int _position = 0;
  DateTime now = _epoch;
  String? lastCheckpointRead;
  final _records = <int>[];
  final _pendingShares = <PendingDiagnosticShare>[];

  static Future<_AppEvidence> start(int history) async {
    final evidence = _AppEvidence((
      prefs: {},
      secrets: {
        _credentialKey: jsonEncode({
          ...fixture.tokens(),
          'accessExpiresAt': DateTime.now()
              .add(const Duration(days: 1))
              .millisecondsSinceEpoch,
          'diagnosticCheckpointBound': true,
        }),
        _checkpoint: jsonEncode({
          'version': 1,
          'cleared': true,
          if (history > 0) 'revokedCount': history,
        }),
      },
    ), delayInitialRead: true);
    evidence._restore = evidence.app.initialize();
    await evidence.entered.future;
    await evidence.account.initialize();
    expect(evidence.account.profile?.id, 'account_a');
    expect(evidence.account.diagnosticCheckpointBound, isTrue);
    return evidence;
  }

  void observeActive(String id, int position) {
    final fact = DiagnosticDeviceActive(id);
    reconciler.accept(fact, position);
    app.applyAccountRevocation(fact);
  }

  Future<void> startDirectory() async {
    final request = _reading = _HeldRequest<List<AccountDevice>>();
    request.settled = account.devices();
    await request.requested.future;
  }

  Future<void> admitDirectory(
    Map<String, bool> rows,
    int position, {
    bool complete = true,
  }) async {
    _position = position;
    final request = _reading!;
    request.response.complete(
      fixture.response({
        'devices': [
          for (final entry in rows.entries)
            {'deviceId': entry.key, 'revoked': entry.value},
        ],
      }, complete ? 200 : 206),
    );
    final devices = await request.settled;
    expect({for (final device in devices) device.id: device.revoked}, rows);
    _reading = null;
  }

  Future<void> readDirectory(
    Map<String, bool> rows,
    int position, {
    bool complete = true,
  }) async {
    await startDirectory();
    await admitDirectory(rows, position, complete: complete);
  }

  Future<void> failDirectory() async {
    await startDirectory();
    final request = _reading!;
    final failed = expectLater(
      request.settled,
      throwsA(isA<AccountException>().having((e) => e.status, 'status', 503)),
    );
    request.response.complete(
      fixture.response({'error': 'service_unavailable'}, 503),
    );
    await failed;
    _reading = null;
  }

  Future<void> dispatchRevoke(int position) async {
    expect(
      await account.reauthenticate(password: 'synthetic password'),
      isTrue,
    );
    _position = position;
    _receiptArrived = Completer<void>();
    final request = _revoking = _HeldRequest<Map<String, Object?>>();
    request.settled = account.revokeDevice(_local).then((reply) {
      receiptReturned = true;
      return reply;
    });
    await request.requested.future;
  }

  Future<void> receiveRevoke(int position) async {
    _position = position;
    _revoking!.response.complete(fixture.response({'revoked': true}));
    await _receiptArrived!.future;
  }

  Future<void> confirmRevoke(String reason) async {
    expect(await _revoking!.settled, {'revoked': true});
    expect(account.isDeviceRevocationConfirmed(_local), isTrue);
    expect(account.diagnosticRevocationUnconfirmed, isFalse, reason: reason);
    _revoking = null;
  }

  Future<void> finishInitialRead(int count) async {
    reconciler.restoreHistory(count);
    if (!initial.isCompleted) initial.complete();
    await _restore;
  }

  // No wall-clock sleeps or repeated request retries are needed. All test
  // persistence operations are memory-backed; drain the queued microtasks.
  Future<void> flush() => pumpEventQueue(times: 2);

  static String _time(int position) =>
      _epoch.add(Duration(seconds: position)).toIso8601String();

  void record(int position) {
    _records.add(position);
    now = DateTime.parse(_time(position));
    app.recordLifecycle(DiagnosticLifecycleState.resumed);
    app.recordReceipt(
      hostKey: 'https://computer.example.test',
      operation: DiagnosticOperation.send,
      outcome: DiagnosticReceiptOutcome.unknown,
    );
  }

  Iterable<String> expectedAfter(int cut) =>
      _records.where((position) => position >= cut).map(_time);

  void expectContents(int cut, String reason) => _expectContents(
    jsonDecode(app.captureExport().document) as Map,
    expectedAfter(cut),
    reason,
  );

  DiagnosticDisk get disk =>
      (prefs: Map.of(prefs.values), secrets: Map.of(secret.values));

  void expectDurable(int checkpoint, int cut, String reason) {
    final raw = secret.values[_checkpoint];
    expect(raw, isNotNull, reason: reason);
    expect(lastCheckpointRead, raw, reason: '$reason checkpoint readback');
    expect(
      (jsonDecode(raw!) as Map)['revokedCount'] ?? 0,
      checkpoint,
      reason: '$reason on-disk count',
    );
    expect(
      account.diagnosticCheckpointBound,
      (jsonDecode(secret.values[_credentialKey]!)
              as Map)['diagnosticCheckpointBound'] ==
          true,
      reason: '$reason continuous login checkpoint readback',
    );
    _expectContents(
      {
        'events': jsonDecode(prefs.getString(_events) ?? '[]'),
        'sendFailureEvents': jsonDecode(prefs.getString(_failures) ?? '[]'),
      },
      expectedAfter(cut),
      '$reason on disk',
    );
  }

  Future<void> expectCold({
    required Iterable<String> beforeDirectory,
    required Iterable<String> afterDirectory,
    required Map<String, bool> directory,
    bool complete = true,
    required String reason,
    DiagnosticDisk? image,
  }) async {
    final boot = _AppEvidence(image ?? disk, delayInitialRead: false)
      ..now = now;
    try {
      boot._restore = boot.app.initialize();
      await boot._restore;
      await boot.account.initialize();
      expect(boot.account.profile?.id, 'account_a', reason: reason);
      await boot.failDirectory();
      _expectContents(
        jsonDecode(boot.app.captureExport().document) as Map,
        beforeDirectory,
        '$reason 503 and cold import',
      );
      await boot.readDirectory(directory, 1, complete: complete);
      await boot.flush();
      _expectContents(
        jsonDecode(boot.app.captureExport().document) as Map,
        afterDirectory,
        '$reason cold directory reconciliation',
      );
    } finally {
      await boot.close();
    }
  }

  Future<PendingDiagnosticShare> holdShare(
    DiagnosticShareProbe probe,
    DiagnosticExport output,
  ) async {
    final held = await probe.holdWritten(output);
    _pendingShares.add(held);
    return held;
  }

  Future<void> close() async {
    if (!initial.isCompleted) initial.complete();
    if (_reading case final read? when !read.response.isCompleted) {
      read.response.complete(fixture.response({'devices': []}));
    }
    if (_revoking case final revoke? when !revoke.response.isCompleted) {
      revoke.response.complete(fixture.response({'revoked': true}));
    }
    await _restore;
    for (final share in _pendingShares) {
      await share.finish();
    }
    await flush();
    account.dispose();
    app.dispose();
  }
}

void _expectContents(Map document, Iterable<String> expected, String reason) {
  final rows = (document['events'] as List).cast<Map>();
  final failures = (document['sendFailureEvents'] as List? ?? []).cast<Map>();
  expect(
    rows.where((row) => row['kind'] == 'lifecycle').map((row) => row['at']),
    expected,
    reason: '$reason lifecycle',
  );
  expect(
    rows.where((row) => row['kind'] == 'receipt').map((row) => row['at']),
    expected,
    reason: '$reason receipts',
  );
  expect(
    failures.map((row) => row['at']),
    expected,
    reason: '$reason send failure copies',
  );
}

Future<void> _withAppEvidence(
  int count,
  Future<void> Function(_AppEvidence) inspect,
) async {
  final evidence = await _AppEvidence.start(count);
  try {
    await inspect(evidence);
  } finally {
    await evidence.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('the no-clear criterion agrees with all 1625 credible inputs', () {
    const devices = {_old, _local, _independent, _later};
    var cases = 0;
    for (final observed in _subsets(devices)) {
      for (final provenNew in _subsets(observed)) {
        final possibleOld = observed.difference(provenNew);
        for (final covered in _subsets(observed)) {
          for (var count = 0; count <= possibleOld.length; count++) {
            final expected = _possibleHistory(
              possibleOld,
              count,
            ).every((old) => covered.containsAll(observed.difference(old)));
            expect(
              DiagnosticRevocationReconciler.allNewCovered(
                count,
                observed,
                provenNew,
                covered,
              ),
              expected,
              reason: 'Y=$observed V=$provenNew W=$covered h=$count',
            );
            cases++;
          }
        }
      }
    }
    expect(cases, 1625);
  });

  test('a repeated successful revoke does not become independent evidence', () {
    final reconciler = DiagnosticRevocationReconciler()..restoreHistory(1);
    reconciler.accept(_directory(1, {_local: false}, complete: false), 1);
    final first = Object();
    reconciler.accept(DiagnosticRevokeDispatch(first, _local), 2);
    reconciler.accept(
      DiagnosticRevokeCompletion(
        first,
        _local,
        1,
        DiagnosticRevokeOutcome.confirmed,
      ),
      3,
    );
    reconciler.accept(
      _directory(2, {_local: true}, complete: false, bound: false),
      4,
    );
    final repeated = Object();
    reconciler.accept(DiagnosticRevokeDispatch(repeated, _local), 5);
    reconciler.accept(
      DiagnosticRevokeCompletion(
        repeated,
        _local,
        2,
        DiagnosticRevokeOutcome.confirmed,
      ),
      6,
    );
    reconciler.accept(
      _directory(3, {_old: true, _local: true}, complete: false, bound: false),
      8,
    );
    expect(reconciler.state.cut, 5);
    reconciler.accept(
      _directory(
        4,
        {_old: true, _local: true, _later: true},
        complete: false,
        bound: false,
      ),
      9,
    );
    expect(reconciler.state.cut, 9);
  });

  test('later stale positives cannot repair an earlier raw count rollback', () {
    final reconciler = DiagnosticRevocationReconciler();
    reconciler.accept(_directory(1, {_local: false}), 1);
    final operation = Object();
    reconciler.accept(DiagnosticRevokeDispatch(operation, _local), 2);
    reconciler.accept(
      DiagnosticRevokeCompletion(
        operation,
        _local,
        2,
        DiagnosticRevokeOutcome.confirmed,
      ),
      3,
    );
    reconciler.accept(_directory(2, {_local: false, _independent: true}), 4);

    reconciler.restoreHistory(1);
    expect(reconciler.state.cut, 4);
    expect(reconciler.state.isolatePreviousBoot, isTrue);
    expect(reconciler.state.settledCount, isNull);
  });

  for (final directoryFirst in [true, false]) {
    test('count crash images follow durable evidence: directory first '
        '$directoryFirst', () async {
      await _withAppEvidence(0, (evidence) async {
        await evidence.finishInitialRead(0);
        await evidence.readDirectory({_local: false}, 1);
        await evidence.dispatchRevoke(2);
        evidence.record(2);
        await evidence.flush();
        evidence.expectDurable(0, 2, 'before settlement');

        final startingWrite = Completer<DiagnosticDisk>();
        final readingWrittenValue = Completer<DiagnosticDisk>();
        final write = Completer<void>();
        final readback = Completer<void>();
        final read = evidence.secret.onRead!;
        evidence.secret.onWrite = (key, value) async {
          if (key == _AppEvidence._checkpoint &&
              (jsonDecode(value) as Map)['revokedCount'] == 1 &&
              !startingWrite.isCompleted) {
            startingWrite.complete(evidence.disk);
            await write.future;
          }
        };
        evidence.secret.onRead = (key) async {
          final value = evidence.secret.values[key];
          if (key == _AppEvidence._checkpoint &&
              (jsonDecode(value ?? '{}') as Map)['revokedCount'] == 1 &&
              !readingWrittenValue.isCompleted) {
            readingWrittenValue.complete(evidence.disk);
            await readback.future;
          }
          return read(key);
        };

        final confirmed = {_local: true};
        try {
          if (directoryFirst) await evidence.readDirectory(confirmed, 3);
          await evidence.receiveRevoke(4);
          if (!directoryFirst) await evidence.readDirectory(confirmed, 5);
          final beforeWrite = await startingWrite.future;
          expect(evidence.receiptReturned, isFalse);
          write.complete();
          final written = await readingWrittenValue.future;
          expect(evidence.receiptReturned, isFalse);

          final retained = evidence.expectedAfter(2).toList();
          await evidence.expectCold(
            image: beforeWrite,
            beforeDirectory: retained,
            afterDirectory: [],
            directory: confirmed,
            reason: 'unwritten count can still be advanced after a 503',
          );
          await evidence.expectCold(
            image: written,
            beforeDirectory: retained,
            afterDirectory: retained,
            directory: confirmed,
            reason: 'next process verifies the physically written count',
          );

          readback.complete();
          await evidence.confirmRevoke('verified same count');
          await evidence.flush();
          evidence.expectDurable(1, 2, 'verified count');
          await evidence.expectCold(
            beforeDirectory: retained,
            afterDirectory: retained,
            directory: confirmed,
            reason: 'verified count remains settled after restart',
          );
        } finally {
          if (!write.isCompleted) write.complete();
          if (!readback.isCompleted) readback.complete();
        }
      });
    });
  }

  test(
    'complete directory and local revoke converge in all 2240 histories',
    () async {
      final share = DiagnosticShareProbe();
      addTearDown(share.close);
      var histories = 0;
      var staleAfterReceipt = 0;
      for (final events in _interleave(const [
        ['G', 'S', 'D'],
        ['P', 'T', 'R'],
        ['I'],
      ])) {
        final at = {for (var i = 0; i < events.length; i++) events[i]: i + 1};
        final showsLocalRevoke = at['T']! < at['S']!;
        final stale = !showsLocalRevoke && at['R']! < at['D']!;
        for (final oldCount in [0, 1]) {
          for (final priorActive in [false, true]) {
            for (final includesIndependent in [false, true]) {
              for (final laterRevoke in [false, true]) {
                final reason =
                    '${events.join()} old=$oldCount active=$priorActive '
                    'X=$includesIndependent C=$laterRevoke';
                await _withAppEvidence(oldCount, (evidence) async {
                  final reconciler = evidence.reconciler;
                  if (priorActive) evidence.observeActive(_local, 0);
                  final rawRevoked = {
                    if (oldCount == 1) _old,
                    if (showsLocalRevoke) _local,
                    if (includesIndependent) _independent,
                  };
                  final possibilities = _possibleHistory(
                    rawRevoked.difference({if (priorActive) _local}),
                    oldCount,
                  ).toList();
                  expect(possibilities, isNotEmpty, reason: reason);
                  final needsIndependentCut = possibilities.any(
                    (old) => rawRevoked.difference({...old, _local}).isNotEmpty,
                  );
                  final dispatch = at['P']!;
                  final directory = at['D']!;
                  final expectedCut =
                      needsIndependentCut && directory > dispatch
                      ? directory
                      : dispatch;
                  evidence.record(0);
                  final beforeDispatch = evidence.app.captureExport();
                  _expectContents(
                    await share.deliver(beforeDispatch, reason: reason),
                    evidence.expectedAfter(0),
                    '$reason share before revocation',
                  );
                  final pendingBeforeDispatch = await evidence.holdShare(
                    share,
                    beforeDispatch,
                  );
                  PendingDiagnosticShare? pendingAfterDispatch;
                  DiagnosticExport? afterDispatch;
                  List<String>? afterDispatchContents;
                  var localCommitted = false;
                  Map<String, bool>? raw;
                  for (final event in events) {
                    switch (event) {
                      case 'G':
                        await evidence.startDirectory();
                      case 'S':
                        // S and T are private to the synthetic relay. All the
                        // phone observes is a GET reply or DELETE result.
                        raw = <String, bool>{
                          if (oldCount == 1) _old: true,
                          _local: localCommitted,
                          _independent: includesIndependent,
                          _later: false,
                        };
                      case 'D':
                        await evidence.admitDirectory(raw!, directory);
                        if (needsIndependentCut && directory > dispatch) {
                          expect(
                            reconciler.state.cut >= directory ||
                                (reconciler.state.frozenThrough ?? -1) >=
                                    directory,
                            isTrue,
                            reason: reason,
                          );
                          expect(
                            afterDispatch!.isCurrent(),
                            isFalse,
                            reason: reason,
                          );
                          expect(
                            await pendingAfterDispatch!.finish(),
                            isNull,
                            reason: '$reason pre-observation file',
                          );
                          evidence.expectContents(directory, reason);
                        }
                      case 'P':
                        await evidence.dispatchRevoke(dispatch);
                        expect(
                          await pendingBeforeDispatch.finish(),
                          isNull,
                          reason: '$reason pre-dispatch file',
                        );
                      case 'T':
                        localCommitted = true;
                      case 'R':
                        await evidence.receiveRevoke(at['R']!);
                      case 'I':
                        await evidence.finishInitialRead(oldCount);
                    }
                    evidence.record(at[event]!);
                    if (event == 'P') {
                      final output = afterDispatch = evidence.app
                          .captureExport();
                      afterDispatchContents = evidence
                          .expectedAfter(dispatch)
                          .toList();
                      pendingAfterDispatch = await evidence.holdShare(
                        share,
                        output,
                      );
                    }
                  }
                  await evidence.confirmRevoke(reason);
                  expect(reconciler.state.cut, expectedCut, reason: reason);
                  expect(
                    reconciler.state.frozenThrough,
                    isNull,
                    reason: reason,
                  );
                  expect(
                    afterDispatch!.isCurrent(),
                    expectedCut == dispatch,
                    reason: reason,
                  );
                  final held = await pendingAfterDispatch!.finish();
                  if (expectedCut == dispatch) {
                    _expectContents(
                      held!,
                      afterDispatchContents!,
                      '$reason after dispatch',
                    );
                  } else {
                    expect(held, isNull, reason: reason);
                  }
                  evidence.expectContents(expectedCut, reason);

                  const nextPosition = 9;
                  final confirmed = {
                    if (oldCount == 1) _old: true,
                    _local: true,
                    _independent: includesIndependent,
                    _later: laterRevoke,
                  };
                  final confirmedTotal =
                      oldCount + 1 + (includesIndependent ? 1 : 0);
                  if (stale) staleAfterReceipt++;
                  expect(
                    reconciler.state.settledCount,
                    stale ? null : confirmedTotal,
                    reason: reason,
                  );
                  await evidence.flush();
                  final beforeRefresh = evidence
                      .expectedAfter(expectedCut)
                      .toList();
                  evidence.expectDurable(
                    stale ? oldCount : confirmedTotal,
                    expectedCut,
                    reason,
                  );
                  await evidence.expectCold(
                    beforeDirectory: beforeRefresh,
                    afterDirectory: stale || laterRevoke ? [] : beforeRefresh,
                    directory: confirmed,
                    reason: '$reason before refresh',
                  );

                  final previousFile = await evidence.holdShare(
                    share,
                    evidence.app.captureExport(),
                  );
                  await evidence.readDirectory(confirmed, nextPosition);
                  final afterRefresh = laterRevoke ? nextPosition : expectedCut;
                  expect(reconciler.state.cut, afterRefresh, reason: reason);
                  expect(
                    reconciler.state.settledCount,
                    confirmedTotal + (laterRevoke ? 1 : 0),
                    reason: reason,
                  );
                  final file = await previousFile.finish();
                  if (laterRevoke) {
                    expect(file, isNull, reason: '$reason file before C');
                  } else {
                    _expectContents(
                      file!,
                      beforeRefresh,
                      '$reason stable file',
                    );
                  }

                  evidence.record(nextPosition);
                  await evidence.failDirectory();
                  await evidence.readDirectory(confirmed, nextPosition + 2);
                  expect(reconciler.state.cut, afterRefresh, reason: reason);
                  evidence.expectContents(afterRefresh, reason);
                  final afterContents = evidence
                      .expectedAfter(afterRefresh)
                      .toList();
                  _expectContents(
                    await share.deliver(
                      evidence.app.captureExport(),
                      reason: reason,
                    ),
                    afterContents,
                    '$reason fresh export',
                  );
                  await evidence.flush();
                  evidence.expectDurable(
                    confirmedTotal + (laterRevoke ? 1 : 0),
                    afterRefresh,
                    reason,
                  );
                  await evidence.expectCold(
                    beforeDirectory: afterContents,
                    afterDirectory: afterContents,
                    directory: confirmed,
                    reason: '$reason after refresh',
                  );
                });
                histories++;
              }
            }
          }
        }
      }
      expect(histories, 2240);
      expect(staleAfterReceipt, 336);
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'partial directory and independent device converge in all 288 histories',
    () async {
      final share = DiagnosticShareProbe();
      addTearDown(share.close);
      var histories = 0;
      for (final prefix in const [
        ['fullActive'],
        ['partialActive'],
        ['fullAbsent', 'partialActive'],
        ['fullAbsent', 'partialAbsent'],
      ]) {
        final steps = [...prefix, 'L', 'E'];
        for (var initial = 0; initial <= steps.length; initial++) {
          final events = [...steps]..insert(initial, 'I');
          for (final complete in [false, true]) {
            for (final revoked in [false, true]) {
              for (final local in [false, true]) {
                for (final oldCount in [0, 1]) {
                  final reason =
                      '${events.join(',')} complete=$complete revoked=$revoked '
                      'local=$local old=$oldCount';
                  await _withAppEvidence(oldCount, (evidence) async {
                    final reconciler = evidence.reconciler;
                    final finalRows = {
                      if (oldCount == 1) _old: true,
                      _local: local,
                      _independent: revoked,
                    };
                    var compatible = true;
                    var dispatch = -1;
                    var heldPreview = -1;
                    var observation = -1;
                    DiagnosticExport? beforeRevoke;
                    PendingDiagnosticShare? heldFile;
                    Iterable<String>? heldContents;
                    evidence.record(0);
                    for (var i = 0; i < events.length; i++) {
                      final position = 4 * (i + 1);
                      final event = events[i];
                      switch (event) {
                        case 'I':
                          await evidence.finishInitialRead(oldCount);
                        case 'L':
                          if (local) {
                            dispatch = position - 2;
                            await evidence.dispatchRevoke(dispatch);
                            await evidence.receiveRevoke(position - 1);
                          }
                          if (prefix.length == 1) {
                            evidence.observeActive(_independent, position - 1);
                          }
                          heldPreview = position;
                        case 'E':
                          observation = position;
                          await evidence.readDirectory(
                            finalRows,
                            position,
                            complete: complete,
                          );
                          if (revoked) {
                            expect(
                              reconciler.state.cut >= heldPreview ||
                                  (reconciler.state.frozenThrough ?? -1) >=
                                      heldPreview,
                              isTrue,
                              reason: reason,
                            );
                            expect(
                              beforeRevoke!.isCurrent(),
                              isFalse,
                              reason: reason,
                            );
                            expect(
                              await heldFile!.finish(),
                              isNull,
                              reason: reason,
                            );
                            evidence.expectContents(observation, reason);
                          }
                          compatible &= complete;
                        default:
                          final full = event.startsWith('full');
                          await evidence.readDirectory(
                            {
                              if (oldCount == 1) _old: true,
                              _local: false,
                              if (event.endsWith('Active')) _independent: false,
                            },
                            position,
                            complete: full,
                          );
                          compatible &= full;
                      }
                      evidence.record(position);
                      if (event == 'L') {
                        final output = beforeRevoke = evidence.app
                            .captureExport();
                        final firstDirectory = 4 * (initial == 0 ? 2 : 1);
                        final firstVisible =
                            !local && oldCount > 0 && i < initial
                            ? firstDirectory
                            : dispatch;
                        heldContents = evidence
                            .expectedAfter(firstVisible)
                            .toList();
                        _expectContents(
                          await share.deliver(output, reason: reason),
                          heldContents,
                          '$reason share before new evidence',
                        );
                        heldFile = await evidence.holdShare(share, output);
                      }
                    }
                    if (local) await evidence.confirmRevoke(reason);
                    final cut = revoked ? observation : dispatch;
                    expect(reconciler.state.cut, cut, reason: reason);
                    expect(beforeRevoke!.isCurrent(), !revoked, reason: reason);
                    final handedOff = await heldFile!.finish();
                    if (revoked) {
                      expect(handedOff, isNull, reason: reason);
                    } else {
                      _expectContents(
                        handedOff!,
                        heldContents!,
                        '$reason unaffected share',
                      );
                    }
                    evidence.expectContents(cut, reason);
                    expect(
                      reconciler.state.frozenThrough,
                      isNull,
                      reason: reason,
                    );
                    final expectedCount =
                        oldCount + (local ? 1 : 0) + (revoked ? 1 : 0);
                    expect(
                      reconciler.state.settledCount,
                      compatible ? expectedCount : null,
                      reason: reason,
                    );
                    await evidence.failDirectory();
                    await evidence.readDirectory(
                      finalRows,
                      4 * (events.length + 2),
                      complete: complete,
                    );
                    expect(reconciler.state.cut, cut, reason: reason);
                    evidence.expectContents(cut, reason);
                    final expectedContents = evidence
                        .expectedAfter(cut)
                        .toList();
                    _expectContents(
                      await share.deliver(
                        evidence.app.captureExport(),
                        reason: reason,
                      ),
                      expectedContents,
                      '$reason regenerated payload',
                    );
                    await evidence.flush();
                    evidence.expectDurable(
                      compatible ? expectedCount : 0,
                      cut,
                      reason,
                    );
                    // An incomplete directory cannot authorize cross-start
                    // comparison. The same-boot payload above still survives.
                    await evidence.expectCold(
                      beforeDirectory: compatible ? expectedContents : [],
                      afterDirectory: compatible ? expectedContents : [],
                      directory: finalRows,
                      complete: complete,
                      reason: reason,
                    );
                  });
                  histories++;
                }
              }
            }
          }
        }
      }
      expect(histories, 288);
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
