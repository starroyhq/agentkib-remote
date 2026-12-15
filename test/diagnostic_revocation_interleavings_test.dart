import 'dart:async';
import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/diagnostic_revocation_facts.dart';
import 'package:agentkib_remote/core/diagnostic_revocation_reconciler.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_repository_test.dart' show MemorySecretStore;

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

const _old = 'historical';
const _local = 'local';
const _independent = 'independent';
const _later = 'later';

class _AppEvidence {
  _AppEvidence(
    this.reconciler,
    this.app,
    this._clock,
    this._initial,
    this._read,
  );

  static const _checkpoint = 'diagnostics.computerAliases.v1';
  static final _epoch = DateTime.utc(2026);
  final DiagnosticRevocationReconciler reconciler;
  final AppDiagnostics app;
  final void Function(DateTime) _clock;
  final Completer<void> _initial;
  final Future<void> _read;
  final _records = <int>[];

  static Future<_AppEvidence> start(int history) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final checkpoint = jsonEncode({
      'version': 1,
      'cleared': true,
      if (history > 0) 'revokedCount': history,
    });
    final secret = MemorySecretStore()..values[_checkpoint] = checkpoint;
    final initial = Completer<void>();
    final entered = Completer<void>();
    secret.onRead = (key) async {
      if (key == _checkpoint && !entered.isCompleted) {
        entered.complete();
        await initial.future;
        return checkpoint;
      }
      return secret.values[key];
    };
    var now = _epoch;
    final app = AppDiagnostics(
      now: () => now,
      loadStore: () async => preferences,
      secretStore: secret,
      loadDiagnosticLogin: () async => DiagnosticStoredLogin.continuous,
    );
    final restore = app.initialize();
    await entered.future;
    return _AppEvidence(
      DiagnosticRevocationReconciler(),
      app,
      (time) => now = time,
      initial,
      restore,
    );
  }

  void accept(DiagnosticRevocationFact fact, int position) {
    reconciler.accept(fact, position);
    app.applyAccountRevocation(fact);
  }

  Future<void> finishInitialRead(int count) async {
    reconciler.restoreHistory(count);
    if (!_initial.isCompleted) _initial.complete();
    await _read;
  }

  String _time(int position) =>
      _epoch.add(Duration(seconds: position)).toIso8601String();

  void record(int position) {
    _records.add(position);
    _clock(DateTime.parse(_time(position)));
    app.recordLifecycle(DiagnosticLifecycleState.resumed);
    app.recordReceipt(
      hostKey: 'https://computer.example.test',
      operation: DiagnosticOperation.send,
      outcome: DiagnosticReceiptOutcome.unknown,
    );
  }

  void expectContents(int cut, String reason) {
    final data = jsonDecode(app.captureExport().document) as Map;
    final expected = _records.where((position) => position >= cut).map(_time);
    final rows = (data['events'] as List).cast<Map>();
    final failures = (data['sendFailureEvents'] as List? ?? []).cast<Map>();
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

  Future<void> close() async {
    if (!_initial.isCompleted) _initial.complete();
    await _read;
    // Drain storage microtasks before the next case resets mock preferences.
    await Future<void>.delayed(Duration.zero);
    app.dispose();
  }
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

  test(
    'complete directory and local revoke converge in all 2240 histories',
    () async {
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
                  final operation = Object();
                  if (priorActive) {
                    evidence.accept(const DiagnosticDeviceActive(_local), 0);
                  }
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
                  DiagnosticExport? afterDispatch;
                  for (final event in events) {
                    switch (event) {
                      case 'D':
                        evidence.accept(
                          _directory(1, {
                            _old: oldCount == 1,
                            _local: showsLocalRevoke,
                            _independent: includesIndependent,
                            _later: false,
                          }),
                          directory,
                        );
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
                          evidence.expectContents(directory, reason);
                        }
                      case 'P':
                        evidence.accept(
                          DiagnosticRevokeDispatch(operation, _local),
                          dispatch,
                        );
                      case 'R':
                        evidence.accept(
                          DiagnosticRevokeCompletion(
                            operation,
                            _local,
                            at['G']! < at['R']! ? 1 : 0,
                            DiagnosticRevokeOutcome.confirmed,
                          ),
                          at['R']!,
                        );
                      case 'I':
                        await evidence.finishInitialRead(oldCount);
                    }
                    evidence.record(at[event]!);
                    if (event == 'P') {
                      afterDispatch = evidence.app.captureExport();
                    }
                  }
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
                  evidence.expectContents(expectedCut, reason);
                  final confirmedTotal =
                      oldCount + 1 + (includesIndependent ? 1 : 0);
                  if (stale) {
                    staleAfterReceipt++;
                    expect(
                      reconciler.state.settledCount,
                      isNull,
                      reason: reason,
                    );
                  } else {
                    expect(
                      reconciler.state.settledCount,
                      confirmedTotal,
                      reason: reason,
                    );
                  }

                  const nextPosition = 9;
                  final confirmed = {
                    _old: oldCount == 1,
                    _local: true,
                    _independent: includesIndependent,
                    _later: laterRevoke,
                  };
                  final beforeRefresh = evidence.app.captureExport();
                  evidence.accept(_directory(2, confirmed), nextPosition);
                  final afterRefresh = laterRevoke ? nextPosition : expectedCut;
                  expect(reconciler.state.cut, afterRefresh, reason: reason);
                  expect(
                    reconciler.state.settledCount,
                    confirmedTotal + (laterRevoke ? 1 : 0),
                    reason: reason,
                  );
                  expect(
                    beforeRefresh.isCurrent(),
                    !laterRevoke,
                    reason: reason,
                  );
                  evidence.record(nextPosition);
                  evidence.accept(_directory(3, confirmed), nextPosition + 2);
                  expect(reconciler.state.cut, afterRefresh, reason: reason);
                  evidence.expectContents(afterRefresh, reason);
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
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'partial directory and independent device converge in all 288 histories',
    () async {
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
                    var request = 0;
                    var compatible = true;
                    var dispatch = -1;
                    var heldPreview = -1;
                    var observation = -1;
                    DiagnosticExport? beforeRevoke;
                    evidence.record(0);
                    for (var i = 0; i < events.length; i++) {
                      final position = 4 * (i + 1);
                      final event = events[i];
                      switch (event) {
                        case 'I':
                          await evidence.finishInitialRead(oldCount);
                        case 'L':
                          if (local) {
                            final operation = Object();
                            dispatch = position - 2;
                            evidence.accept(
                              DiagnosticRevokeDispatch(operation, _local),
                              dispatch,
                            );
                            evidence.accept(
                              DiagnosticRevokeCompletion(
                                operation,
                                _local,
                                request,
                                DiagnosticRevokeOutcome.confirmed,
                              ),
                              position - 1,
                            );
                          }
                          if (prefix.length == 1) {
                            evidence.accept(
                              const DiagnosticDeviceActive(_independent),
                              position - 1,
                            );
                          }
                          heldPreview = position;
                        case 'E':
                          observation = position;
                          evidence.accept(
                            _directory(
                              ++request,
                              {
                                _old: oldCount == 1,
                                _local: local,
                                _independent: revoked,
                              },
                              complete: complete,
                              bound: compatible,
                            ),
                            position,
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
                            evidence.expectContents(observation, reason);
                          }
                          compatible &= complete;
                        default:
                          final full = event.startsWith('full');
                          evidence.accept(
                            _directory(
                              ++request,
                              {
                                _old: oldCount == 1,
                                _local: false,
                                if (event.endsWith('Active'))
                                  _independent: false,
                              },
                              complete: full,
                              bound: compatible,
                            ),
                            position,
                          );
                          compatible &= full;
                      }
                      evidence.record(position);
                      if (event == 'L') {
                        beforeRevoke = evidence.app.captureExport();
                      }
                    }
                    final cut = revoked ? observation : dispatch;
                    expect(reconciler.state.cut, cut, reason: reason);
                    expect(beforeRevoke!.isCurrent(), !revoked, reason: reason);
                    evidence.expectContents(cut, reason);
                    expect(
                      reconciler.state.frozenThrough,
                      isNull,
                      reason: reason,
                    );
                    expect(
                      reconciler.state.settledCount,
                      compatible
                          ? oldCount + (local ? 1 : 0) + (revoked ? 1 : 0)
                          : null,
                      reason: reason,
                    );
                    // The same directory must not advance the cut; a failed read
                    // admits no fact at all between the two successful reads.
                    evidence.accept(
                      _directory(
                        ++request,
                        {
                          _old: oldCount == 1,
                          _local: local,
                          _independent: revoked,
                        },
                        complete: complete,
                        bound: compatible,
                      ),
                      4 * (events.length + 2),
                    );
                    expect(reconciler.state.cut, cut, reason: reason);
                    evidence.expectContents(cut, reason);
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
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
