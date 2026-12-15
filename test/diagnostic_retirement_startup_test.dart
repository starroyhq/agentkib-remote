import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_repository_test.dart' as fixture;

const _events = 'diagnostics.events.v1';
const _failures = 'diagnostics.sendFailures.v1';
const _retired = '{"rotating":true,"diagnosticCheckpointBound":false}';
final _config = AppConfig(
  apiOrigin: Uri.https('api.agentkib.com'),
  accountOrigin: Uri.https('account.agentkib.com'),
  clientId: 'agentkib-remote-ios',
);
final _journal =
    'account.v1.${sha256.convert(utf8.encode('${_config.apiOrigin}|${_config.clientId}'))}';
final _now = DateTime.utc(2026, 12, 15, 13);

class _Startup {
  _Startup({
    required this.disk,
    required this.prefs,
    Set<int> failReads = const {},
  }) {
    disk.onRead = (key) async {
      if (key == _journal && failReads.contains(++reads)) {
        throw StateError('Temporary credential read failure');
      }
      return disk.values[key];
    };
    disk.onDelete = (key) async {
      if (key == _journal) removals++;
    };
    log = _newLog(disk, prefs);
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
  final SharedPreferences prefs;
  late final AppDiagnostics log;
  late final ProviderContainer container;
  int reads = 0, removals = 0, requests = 0;

  Future<AccountRepository> startAccount() async {
    final account = http.runWithClient(
      () => container.read(accountProvider),
      () => MockClient((_) async {
        requests++;
        throw StateError('No remote action on diagnostic recovery');
      }),
    );
    await pumpEventQueue();
    expect(account.restoring, isFalse);
    expect(account.profile, isNull);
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

  Future<void> expectCompleted() async {
    await pumpEventQueue();
    expect(disk.values[_journal], isNull);
    expect(removals, 1);
    expect(requests, 0);
    expect(log.clearInProgress, isFalse);
    expect(log.clearFailed, isFalse);
    expect(ordinaryDiskStates, ['resumed']);
    expect(failureDiskOutcomes, ['notFound']);
    expect(_exportedFailures(log), ['notFound']);

    // Reconstruct from just the two persistent stores.
    final nextPrefsImage = {
      for (final key in prefs.getKeys()) key: prefs.get(key)!,
    };
    SharedPreferences.setMockInitialValues(nextPrefsImage);
    final nextDisk = fixture.MemorySecretStore()..values.addAll(disk.values);
    final next = _newLog(nextDisk, await SharedPreferences.getInstance());
    addTearDown(next.dispose);
    await next.initialize();
    expect(_exportedFailures(next), ['notFound']);
    expect(next.exportJson(), contains('"state": "resumed"'));
    expect(next.exportJson(), isNot(contains('"state": "paused"')));
  }
}

AppDiagnostics _newLog(
  fixture.MemorySecretStore disk,
  SharedPreferences prefs,
) => AppDiagnostics(
  now: () => _now,
  loadStore: () async => prefs,
  secretStore: disk,
  loadDiagnosticLogin: () =>
      AccountRepository.readDiagnosticLoginContinuity(disk, _config),
);

List<Map> _storedRows(SharedPreferences prefs, String key) =>
    (jsonDecode(prefs.getString(key) ?? '[]') as List).cast<Map>();

Iterable<Object?> _exportedFailures(AppDiagnostics log) =>
    ((jsonDecode(log.exportJson()) as Map)['sendFailureEvents'] as List? ?? [])
        .map((row) => (row as Map)['outcome']);

Future<_Startup> _start({
  Set<int> failReads = const {},
  bool retired = true,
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
  SharedPreferences.setMockInitialValues({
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
    prefs: await SharedPreferences.getInstance(),
    failReads: failReads,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
      final run = await _start(failReads: {1}, retired: false);
      await run.log.initialize();
      run.recordFresh();
      await pumpEventQueue();
      expect(run.ordinaryDiskStates, isEmpty);
      expect(run.failureDiskOutcomes, isEmpty);
      expect(run.log.clearFailed, isTrue);
      run.log.clear();
      await pumpEventQueue();
      expect(run.log.clearFailed || run.log.clearInProgress, isFalse);
      expect(run.ordinaryDiskStates, ['resumed']);
      expect(run.failureDiskOutcomes, ['notFound']);
      expect(run.removals, 0);
      expect(run.requests, 0);
    },
  );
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
