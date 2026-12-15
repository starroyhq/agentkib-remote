import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const _tableKey = 'diagnostics.computerAliases.v1';
const _cleared = '{"version":1,"cleared":true}';
const _eventsKey = 'diagnostics.events.v1';
const _failuresKey = 'diagnostics.sendFailures.v1';
const _login = (accountId: 'synthetic-account', sessionId: 'synthetic-login');
const _newLogin = (accountId: 'synthetic-account', sessionId: 'another-login');
const _pairedPhone = 'synthetic-pairing-device';

class _Secrets extends MemorySecrets {
  bool rejectWrites = false;
  bool rejectDeletion = false;

  @override
  Future<void> write(String key, String value) {
    if (rejectWrites) throw StateError('write refused');
    return super.write(key, value);
  }

  @override
  Future<void> delete(String key) {
    if (rejectDeletion) throw StateError('deletion refused');
    return super.delete(key);
  }
}

class _PausedPreferences implements SharedPreferences {
  _PausedPreferences(this.store, {this.pauseKey});

  final SharedPreferences store;
  final String? pauseKey;
  final writeStarted = Completer<void>(), resume = Completer<void>();
  bool paused = false;

  @override
  Object? get(String key) => store.get(key);

  @override
  String? getString(String key) => store.getString(key);

  @override
  Future<bool> remove(String key) => store.remove(key);

  @override
  Future<void> reload() => store.reload();

  @override
  Future<bool> setString(String key, String value) async {
    if (paused &&
        (pauseKey == null || pauseKey == key) &&
        !writeStarted.isCompleted) {
      writeStarted.complete();
      await resume.future;
    }
    return store.setString(key, value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<Map<String, Object?>> _rows(String document, [String list = 'events']) =>
    ((jsonDecode(document) as Map)[list] as List).cast<Map<String, Object?>>();

List<String> _numbers(String document, [String list = 'events']) => _rows(
  document,
  list,
).map((row) => row['computer']).whereType<String>().toList();

List<String> _localNumbers(AppDiagnostics log) =>
    (log.snapshot()['events'] as List)
        .map((row) => (row as Map)['computer'])
        .whereType<String>()
        .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late SharedPreferences preferences;
  late _Secrets secrets;
  final openLogs = <AppDiagnostics>{};

  void closeLog(AppDiagnostics log) {
    if (openLogs.remove(log)) log.dispose();
  }

  setUp(() async {
    now = DateTime.utc(2026, 12, 15, 8);
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    secrets = _Secrets();
  });

  AppDiagnostics log() {
    final log = AppDiagnostics(
      now: () => now,
      loadStore: () async => preferences,
      secretStore: secrets,
    );
    openLogs.add(log);
    addTearDown(() => closeLog(log));
    return log;
  }

  FakeHostClient host(String name, [String device = _pairedPhone]) {
    final host = FakeHostClient(
      HostConnection.https(Uri.parse('https://$name.example')),
    )..identity = approvedAccess(device);
    addTearDown(host.close);
    return host;
  }

  DiagnosticComputerScope verify(
    AppDiagnostics log,
    FakeHostClient host, {
    ({String accountId, String sessionId})? login = _login,
    int? attempt,
  }) => log.verifyComputer(
    host,
    deviceId: host.identity!.device!.id,
    login: login,
    attemptId: attempt,
  )!;

  void route(
    AppDiagnostics log,
    FakeHostClient host, [
    DiagnosticComputerScope? scope,
    bool lan = false,
  ]) {
    log.recordRoute(
      hostKey: host.connection.baseUri.origin,
      route: lan ? ConnectionRouteState.lan : ConnectionRouteState.public,
      computer: scope,
    );
  }

  void failure(
    AppDiagnostics log,
    FakeHostClient host,
    DiagnosticComputerScope scope,
  ) => log.recordReceipt(
    hostKey: host.connection.baseUri.origin,
    sessionKey: 'private-synthetic-session',
    operation: DiagnosticOperation.send,
    outcome: DiagnosticReceiptOutcome.unknown,
    computer: scope,
  );

  void attempt(
    AppDiagnostics log,
    FakeHostClient host,
    int id, {
    DiagnosticComputerScope? scope,
  }) => log.recordConnectionAttempt(
    attemptId: id,
    hostKey: host.connection.baseUri.origin,
    channel: DiagnosticConnectionChannel.host,
    state: scope == null
        ? DiagnosticConnectionState.connecting
        : DiagnosticConnectionState.connected,
    phase: StreamDisconnectPhase.connect,
    route: ConnectionRouteState.public,
    elapsedMs: 0,
    computer: scope,
    verifyStart: scope != null,
  );

  test(
    'two cold restarts and route changes join only the proven pairing',
    () async {
      final a = host('mac-a'), b = host('mac-b');
      final first = log();
      await first.initialize();
      final a1 = verify(first, a);
      route(first, a, a1);
      route(first, b, verify(first, b));
      failure(first, a, a1);
      first.recordLifecycle(DiagnosticLifecycleState.paused);
      await pumpEventQueue();
      final firstNumber = _localNumbers(first).first;
      closeLog(first);

      now = now.add(const Duration(hours: 2));
      final second = log();
      await second.initialize();
      final secondClient = host('mac-a')
        ..identity = Access.fromJson({
          ...approvedAccess(_pairedPhone).json,
          'bootId': 'restarted-host',
        });
      route(second, secondClient, verify(second, secondClient), true);
      final secondNumber = _localNumbers(second).last;
      expect(secondNumber, isNot(firstNumber));
      await pumpEventQueue();
      closeLog(second);

      now = now.add(const Duration(hours: 2));
      final third = log();
      await third.initialize();
      final thirdClient = host('mac-a');
      route(third, thirdClient, verify(third, thirdClient));
      expect(
        _localNumbers(third).last,
        isNot(anyOf(firstNumber, secondNumber)),
      );
      third.suspendComputer(thirdClient);
      final preview = third.captureExport().document;
      final share = third.captureExport().document;
      final [firstA, oldB, sendA, lanA, latestA] = _numbers(preview);
      expect([sendA, lanA, latestA], everyElement(firstA));
      expect(oldB, isNot(firstA));
      expect(_numbers(preview, 'sendFailureEvents'), [firstA]);
      expect(
        _numbers(share).toSet().intersection(_numbers(preview).toSet()),
        isEmpty,
      );
      expect(
        _rows(preview).singleWhere((row) => row['kind'] == 'lifecycle'),
        isNot(contains('computer')),
      );
      expect(
        _rows(preview).where((row) => row['session'] != null).single['session'],
        _rows(share).where((row) => row['session'] != null).single['session'],
      );
      await pumpEventQueue();
      final table = secrets.values[_tableKey]!;
      for (final raw in [
        'mac-a.example',
        _login.accountId,
        _login.sessionId,
        _pairedPhone,
        'private-synthetic-session',
        'restarted-host',
        firstNumber,
        secondNumber,
      ]) {
        expect(preview, isNot(contains(raw)));
        if (raw != firstNumber && raw != secondNumber) {
          expect(table, isNot(contains(raw)));
        }
      }
      expect(preferences.getString(_eventsKey), isNot(contains('"nonce"')));
      expect(preferences.getString(_failuresKey), isNot(contains('"scope"')));
    },
  );

  test(
    'only a matching, same-generation access attempt can adopt its start',
    () async {
      final a = host('mac-a'), b = host('mac-b');
      final current = log();
      final early = current.nextConnectionAttempt();
      attempt(current, a, early);
      await current.initialize();
      final accepted = current.nextConnectionAttempt();
      final other = current.nextConnectionAttempt();
      final foreign = current.nextConnectionAttempt();
      attempt(current, a, accepted);
      attempt(current, a, other);
      attempt(current, b, foreign);
      expect(_localNumbers(current).toSet(), hasLength(4));
      final scope = verify(current, a, attempt: early);
      attempt(current, a, accepted, scope: scope);
      attempt(current, a, foreign, scope: scope);
      final [
        earlyNumber,
        acceptedNumber,
        otherNumber,
        foreignNumber,
        done,
        later,
      ] = _numbers(
        current.exportJson(),
      );
      expect([done, later], everyElement(acceptedNumber));
      expect({
        earlyNumber,
        acceptedNumber,
        otherNumber,
        foreignNumber,
      }, hasLength(4));
      final starts = _rows(
        current.exportJson(),
      ).take(4).map((row) => row['attempt']);
      expect(starts.toSet(), hasLength(4));
      final oldAttemptId = starts.first;
      await pumpEventQueue();
      closeLog(current);

      final restarted = log();
      await restarted.initialize();
      attempt(restarted, a, restarted.nextConnectionAttempt());
      expect(
        _rows(restarted.exportJson()).last['attempt'],
        isNot(oldAttemptId),
      );
    },
  );

  test(
    'cold offline and same-origin different device or login do not join',
    () async {
      final a = host('mac-a'), first = log();
      await first.initialize();
      final a1 = verify(first, a, login: null);
      route(first, a, a1);
      await pumpEventQueue();
      closeLog(first);

      final middle = log();
      await middle.initialize();
      route(middle, a);
      expect(_numbers(middle.exportJson()).toSet(), hasLength(2));
      route(middle, a, verify(middle, a));
      expect(_numbers(middle.exportJson()).toSet(), hasLength(3));
      await pumpEventQueue();
      closeLog(middle);

      final latest = log();
      await latest.initialize();
      final otherDevice = host('mac-a', 'replacement-pairing');
      route(latest, otherDevice, verify(latest, otherDevice));
      route(latest, a, verify(latest, a, login: _newLogin));
      final routes = _rows(
        latest.exportJson(),
      ).where((row) => row['kind'] == 'route');
      expect(routes.map((row) => row['computer']).toSet(), hasLength(5));
    },
  );

  test(
    'unchanged host rotates at the fixed UTC boundary and retires a preview',
    () async {
      final a = host('mac-a'), first = log(), start = now;
      await first.initialize();
      final id = first.nextConnectionAttempt();
      attempt(first, a, id);
      now = start.add(const Duration(seconds: 3));
      attempt(first, a, id, scope: verify(first, a));
      await pumpEventQueue();
      closeLog(first);

      final latest = log();
      now = start
          .add(const Duration(hours: 24))
          .subtract(const Duration(microseconds: 1));
      await latest.initialize();
      final scope = verify(latest, a);
      route(latest, a, scope);
      final preview = latest.captureExport();
      expect(preview.isCurrent(), isTrue);
      expect(_numbers(preview.document).toSet(), hasLength(1));
      now = start.add(const Duration(hours: 24));
      expect(preview.isCurrent(), isFalse);
      route(latest, a, scope);
      expect(_numbers(latest.exportJson()).toSet(), hasLength(3));
      await pumpEventQueue();
      final saved = jsonDecode(secrets.values[_tableKey]!) as Map;
      expect(
        (saved['groups'] as List).single['startedAt'],
        now.toIso8601String(),
      );
    },
  );

  testWidgets(
    'timer expires the secured table without another event or export',
    (tester) async {
      final a = host('mac-a'), current = log();
      await current.initialize();
      route(current, a, verify(current, a));
      await tester.pump();
      expect(secrets.values[_tableKey], isNotNull);
      now = now.add(const Duration(hours: 24));
      await tester.pump(const Duration(hours: 24));
      await tester.pump();
      expect(secrets.values[_tableKey], isNull);
      expect(_localNumbers(current), hasLength(1));
    },
  );

  test(
    'a time rollback retires the old window in memory and from storage',
    () async {
      final a = host('mac-a'), first = log();
      await first.initialize();
      route(first, a, verify(first, a));
      await pumpEventQueue();
      closeLog(first);
      now = now.add(const Duration(hours: 1));
      final latest = log();
      await latest.initialize();
      final scope = verify(latest, a);
      route(latest, a, scope);
      final preview = latest.captureExport();
      expect(_numbers(preview.document).toSet(), hasLength(1));
      now = now.subtract(const Duration(minutes: 10));
      expect(preview.isCurrent(), isFalse);
      expect(_numbers(latest.exportJson()).toSet(), hasLength(2));
      await pumpEventQueue();
      expect(secrets.values[_tableKey], isNull);
    },
  );

  test(
    'a member referenced only by the retained failure can still be joined',
    () async {
      final a = host('mac-a'), first = log();
      await first.initialize();
      failure(first, a, verify(first, a));
      for (var index = 0; index < AppDiagnostics.capacity; index++) {
        first.recordLifecycle(DiagnosticLifecycleState.paused);
      }
      expect(_localNumbers(first), isEmpty);
      await pumpEventQueue();
      expect(secrets.values[_tableKey], isNotNull);
      closeLog(first);
      final latest = log();
      await latest.initialize();
      route(latest, a, verify(latest, a));
      final output = latest.exportJson();
      expect(_numbers(output, 'sendFailureEvents'), _numbers(output));
    },
  );

  test('a downgrade or torn log write does not attest an old table', () async {
    final a = host('mac-a'), first = log();
    await first.initialize();
    route(first, a, verify(first, a));
    await pumpEventQueue();
    final stored = preferences.getString(_eventsKey)!;
    closeLog(first);
    // The older version can rewrite its event buffer while leaving the
    // secure key that it does not know about entirely untouched.
    expect(await preferences.setString(_eventsKey, '$stored\n'), isTrue);
    final latest = log();
    await latest.initialize();
    route(latest, a, verify(latest, a));
    expect(_numbers(latest.exportJson()).toSet(), hasLength(2));
  });

  test(
    'a replacement during secure restore cannot reactivate the old table',
    () async {
      final a = host('mac-a'), first = log();
      await first.initialize();
      route(first, a, verify(first, a));
      await pumpEventQueue();
      final oldTable = secrets.values[_tableKey];
      closeLog(first);

      final began = Completer<void>(), release = Completer<String?>();
      secrets.beforeRead = (key) {
        if (key == _tableKey && !began.isCompleted) {
          began.complete();
          return release.future;
        }
        return Future.value(secrets.values[key]);
      };
      final latest = log();
      final restoring = latest.initialize();
      await began.future;
      latest.invalidateComputer(a.connection.baseUri.origin);
      final replacement = verify(latest, a);
      release.complete(oldTable);
      await restoring;
      route(latest, a, replacement);
      final routes = _rows(
        latest.exportJson(),
      ).where((row) => row['kind'] == 'route');
      expect(routes.map((row) => row['computer']).toSet(), hasLength(2));
    },
  );

  test(
    'unreadable secure storage quarantines old logs and keeps new diagnostics',
    () async {
      final a = host('mac-a'), first = log();
      await first.initialize();
      route(first, a, verify(first, a));
      await pumpEventQueue();
      final previous = preferences.getString(_eventsKey);
      closeLog(first);
      secrets.beforeRead = (_) =>
          throw StateError('secure storage unavailable');
      final latest = log();
      await latest.initialize();
      expect(latest.hasEvents, isFalse);
      route(latest, a, verify(latest, a));
      expect(_numbers(latest.captureExport().document), hasLength(1));
      await pumpEventQueue();
      expect(preferences.getString(_eventsKey), previous);
    },
  );

  test(
    'same-address replacement retires old handles and preserves verified peers',
    () async {
      final a = host('mac-a'), b = host('mac-b'), current = log();
      await current.initialize();
      final old = verify(current, a);
      final other = verify(current, b);
      route(current, a, old);
      route(current, b, other);
      final preview = current.captureExport();
      current.invalidateComputer(a.connection.baseUri.origin);
      expect(preview.isCurrent(), isFalse);
      final replacement = verify(current, a);
      route(current, a, replacement);
      route(current, a, old);
      route(current, b, other);
      final [firstA, firstB, _, latestA, latestB] = _numbers(
        current.exportJson(),
      );
      expect(latestA, isNot(firstA));
      expect(firstB, latestB);
    },
  );

  test(
    'clear overtakes a delayed write and invalidates an existing export',
    () async {
      final a = host('mac-a'), current = log();
      await current.initialize();
      final began = Completer<void>(), release = Completer<void>();
      secrets.beforeWrite = (_, value) async {
        if (value.contains('"groups"') && !began.isCompleted) {
          began.complete();
          await release.future;
        }
      };
      route(current, a, verify(current, a));
      final unverified = current.captureComputer(host('unverified'));
      final previouslyVerified = current.captureComputer(a);
      final output = current.captureExport();
      await began.future;
      current.clear();
      expect(output.isCurrent(), isFalse);
      expect(current.clearInProgress, isTrue);
      route(current, a, previouslyVerified);
      route(current, host('unverified'), unverified);
      current.recordLifecycle(DiagnosticLifecycleState.resumed);
      release.complete();
      await pumpEventQueue();
      expect(current.clearInProgress, isFalse);
      expect(current.clearFailed, isFalse);
      final fence = jsonDecode(secrets.values[_tableKey]!) as Map;
      expect(fence['afterClear'], isTrue);
      expect(fence['groups'], isEmpty);
      expect(_rows(current.exportJson()).single['kind'], 'lifecycle');
      expect(preferences.getString(_eventsKey), isNot(contains('computer-')));
    },
  );

  test(
    'failed secure erase stays retryable and cannot rejoin erased logs',
    () async {
      final a = host('mac-a'), first = log();
      await first.initialize();
      failure(first, a, verify(first, a));
      await pumpEventQueue();
      final oldTable = secrets.values[_tableKey]!;
      secrets.rejectWrites = secrets.rejectDeletion = true;
      first.clear();
      await pumpEventQueue();
      expect(first.clearFailed, isTrue);
      expect(first.canClear, isTrue);
      expect(first.hasEvents, isFalse);
      expect(secrets.values[_tableKey], oldTable);
      expect(preferences.get(_eventsKey), isNull);
      expect(preferences.get(_failuresKey), isNull);
      closeLog(first);

      final latest = log();
      await latest.initialize();
      route(latest, a, verify(latest, a));
      expect(_numbers(latest.exportJson()), hasLength(1));
      await pumpEventQueue();
      secrets.rejectWrites = secrets.rejectDeletion = false;
      latest.clear();
      await pumpEventQueue();
      expect(latest.clearFailed, isFalse);
      expect(secrets.values[_tableKey], _cleared);
    },
  );

  test(
    'confirmed clear tombstone prevents cold restoration of both logs',
    () async {
      final a = host('mac-a'), first = log();
      await first.initialize();
      failure(first, a, verify(first, a));
      await pumpEventQueue();
      closeLog(first);
      secrets.values[_tableKey] = '{"version":1,"clearing":true}';
      final latest = log();
      await latest.initialize();
      expect(latest.hasEvents, isFalse);
      await pumpEventQueue();
      expect(preferences.get(_eventsKey), isNull);
      expect(preferences.get(_failuresKey), isNull);
      expect(secrets.values[_tableKey], _cleared);
    },
  );

  test(
    'cleared preference rows resurfacing after reboot stay quarantined',
    () async {
      final a = host('mac-a'), first = log();
      await first.initialize();
      failure(first, a, verify(first, a));
      await pumpEventQueue();
      final oldEvents = preferences.getString(_eventsKey)!;
      final oldFailures = preferences.getString(_failuresKey)!;
      first.clear();
      await pumpEventQueue();
      expect(first.clearFailed, isFalse);
      expect(secrets.values[_tableKey], _cleared);
      first.recordLifecycle(DiagnosticLifecycleState.resumed);
      await pumpEventQueue();
      closeLog(first);
      final next = log();
      await next.initialize();
      expect(_rows(next.exportJson()).single['kind'], 'lifecycle');
      await pumpEventQueue();
      closeLog(next);

      // UserDefaults can return success before it flushes changes to disk.
      expect(await preferences.setString(_eventsKey, oldEvents), isTrue);
      expect(await preferences.setString(_failuresKey, oldFailures), isTrue);
      final restarted = log();
      await restarted.initialize();
      expect(restarted.hasEvents, isFalse);
      expect(restarted.canClear, isTrue);
      route(restarted, a, verify(restarted, a));
      expect(_numbers(restarted.exportJson()), hasLength(1));
      await pumpEventQueue();
      expect(preferences.getString(_eventsKey), oldEvents);
      expect(preferences.getString(_failuresKey), oldFailures);
    },
  );

  test(
    're-pair retires the secure table ahead of a stalled preference write',
    () async {
      final a = host('mac-a'), storage = _PausedPreferences(preferences);
      final current = AppDiagnostics(
        now: () => now,
        loadStore: () async => storage,
        secretStore: secrets,
      );
      addTearDown(current.dispose);
      await current.initialize();
      final scope = verify(current, a);
      route(current, a, scope);
      await pumpEventQueue();
      expect(secrets.values[_tableKey], contains('"groups"'));
      storage.paused = true;
      route(current, a, scope, true);
      await storage.writeStarted.future;
      try {
        await current.invalidateBeforePairing(a.connection.baseUri.origin);
        expect(secrets.values[_tableKey], isNot(contains('"groups"')));
        expect(storage.resume.isCompleted, isFalse);
      } finally {
        storage.resume.complete();
      }
      await pumpEventQueue();
    },
  );

  test(
    'unknown or truncated secure data cannot open retained preferences',
    () async {
      final a = host('mac-a'), first = log();
      await first.initialize();
      failure(first, a, verify(first, a));
      await pumpEventQueue();
      closeLog(first);
      final prior = preferences.getString(_eventsKey);
      for (final value in [
        '{"version":2,"cleared":true}',
        '{"version":1,"after',
      ]) {
        secrets.values[_tableKey] = value;
        final latest = log();
        await latest.initialize();
        expect(latest.hasEvents, isFalse);
        expect(latest.canClear, isTrue);
        await pumpEventQueue();
        expect(preferences.getString(_eventsKey), prior);
        closeLog(latest);
      }
    },
  );

  test('only whole oldest groups are evicted from the 16 KiB table', () async {
    final current = log();
    await current.initialize();
    final [oldest, ...others] = List.generate(
      72,
      (index) => host('mac-$index'),
    );
    route(current, oldest, verify(current, oldest));
    for (final a in others) {
      now = now.add(const Duration(seconds: 1));
      route(current, a, verify(current, a));
    }
    await pumpEventQueue();
    final saved = secrets.values[_tableKey]!;
    final groups = (jsonDecode(saved) as Map)['groups'] as List;
    expect(utf8.encode(saved).length, lessThanOrEqualTo(16 * 1024));
    expect(groups, isNotEmpty);
    expect(groups.length, lessThan(72));
    expect(saved, isNot(contains(_localNumbers(current).first)));
    expect(saved, contains(_localNumbers(current).last));
    expect(_rows(current.exportJson()), hasLength(72));
  });

  test('a cold same-address replacement retires A before B then A', () async {
    final a = host('primary', 'phone-a');
    final replacement = host('primary', 'phone-b');
    final other = host('peer', 'other-phone');

    for (final current in [a, replacement, a]) {
      final process = log();
      await process.initialize();
      route(process, other, verify(process, other));
      route(process, current, verify(process, current), true);
      await pumpEventQueue();
      final routes = _rows(
        process.exportJson(),
      ).where((row) => row['kind'] == 'route');
      final primary = routes.where((row) => row['state'] == 'lan');
      final peer = routes.where((row) => row['state'] == 'public');
      expect(
        primary.map((row) => row['computer']).toSet(),
        hasLength(primary.length),
      );
      expect(peer.map((row) => row['computer']).toSet(), hasLength(1));
      now = now.add(const Duration(minutes: 10));
      closeLog(process);
    }
  });

  test(
    'clear fences the two logs while an older preference write is stalled',
    () async {
      final a = host('mac-a'), storage = _PausedPreferences(preferences);
      final current = AppDiagnostics(
        now: () => now,
        loadStore: () async => storage,
        secretStore: secrets,
      );
      addTearDown(current.dispose);
      await current.initialize();
      final scope = verify(current, a);
      failure(current, a, scope);
      await pumpEventQueue();
      expect(secrets.values[_tableKey], contains('"groups"'));

      storage.paused = true;
      route(current, a, scope, true);
      await storage.writeStarted.future;
      final persisted = {
        _eventsKey: preferences.getString(_eventsKey)!,
        _failuresKey: preferences.getString(_failuresKey)!,
      };
      late _Secrets afterCrash;
      try {
        current.clear();
        await pumpEventQueue();
        expect(secrets.values[_tableKey], '{"version":1,"clearing":true}');
        expect(current.clearInProgress, isTrue);
        expect(storage.resume.isCompleted, isFalse);
        afterCrash = _Secrets()..values.addAll(secrets.values);
      } finally {
        storage.resume.complete();
      }
      await pumpEventQueue();

      SharedPreferences.setMockInitialValues(persisted);
      preferences = await SharedPreferences.getInstance();
      secrets = afterCrash;
      final restarted = log();
      await restarted.initialize();
      expect(restarted.hasEvents, isFalse);
      expect(_rows(restarted.exportJson()), isEmpty);
      await pumpEventQueue();
      expect(secrets.values[_tableKey], _cleared);
    },
  );

  test(
    'resuming a durable clear keeps startup events and current pairing proof',
    () async {
      final old = log(), oldHost = host('mac-old');
      await old.initialize();
      failure(old, oldHost, verify(old, oldHost));
      await pumpEventQueue();
      expect(preferences.getString(_eventsKey), isNotNull);
      expect(preferences.getString(_failuresKey), isNotNull);
      closeLog(old);

      secrets.values[_tableKey] = '{"version":1,"clearing":true}';
      now = now.add(const Duration(minutes: 1));
      final markerRead = Completer<void>(), releaseRead = Completer<void>();
      secrets.beforeRead = (key) async {
        if (key == _tableKey && !markerRead.isCompleted) {
          markerRead.complete();
          await releaseRead.future;
        }
        return secrets.values[key];
      };

      final current = log(), currentHost = host('mac-current');
      final restored = current.initialize();
      await markerRead.future;
      current.recordError(StateError('synthetic startup error'));
      current.recordLifecycle(DiagnosticLifecycleState.resumed);
      final scope = verify(current, currentHost);
      failure(current, currentHost, scope);
      final preview = current.captureExport();
      final generation = current.generation;
      releaseRead.complete();
      await restored;
      await pumpEventQueue();

      expect(current.generation, generation);
      expect(current.computerScope(currentHost), same(scope));
      expect(preview.isCurrent(), isTrue);
      expect(current.clearFailed, isFalse);
      final document = current.exportJson();
      final events = _rows(document);
      expect(events.map((row) => row['kind']), [
        'error',
        'lifecycle',
        'receipt',
      ]);
      expect(
        events.map((row) => row['at']),
        everyElement(now.toIso8601String()),
      );
      final failures = _rows(document, 'sendFailureEvents');
      expect(failures, [events.last]);
      expect(jsonDecode(preferences.getString(_eventsKey)!), hasLength(3));
      expect(jsonDecode(preferences.getString(_failuresKey)!), hasLength(1));
      expect(secrets.values[_tableKey], contains('"afterClear":true'));
      closeLog(current);

      final reopened = log();
      await reopened.initialize();
      expect(_rows(reopened.exportJson()).map((row) => row['kind']), [
        'error',
        'lifecycle',
        'receipt',
      ]);
      expect(_rows(reopened.exportJson(), 'sendFailureEvents'), hasLength(1));
    },
  );

  test(
    'explicit clear supersedes a resumed storage clear while it is finishing',
    () async {
      secrets.values[_tableKey] = '{"version":1,"clearing":true}';
      final markerWrite = Completer<void>(), releaseWrite = Completer<void>();
      secrets.beforeWrite = (key, value) async {
        if (key == _tableKey && value == _cleared && !markerWrite.isCompleted) {
          markerWrite.complete();
          await releaseWrite.future;
        }
      };

      final current = log();
      current.recordLifecycle(DiagnosticLifecycleState.paused);
      final oldPreview = current.captureExport();
      final generation = current.generation;
      await current.initialize();
      await markerWrite.future;
      try {
        expect(oldPreview.isCurrent(), isTrue);
        expect(current.length, 1);
        current.clear();
        expect(current.generation, generation + 1);
        expect(oldPreview.isCurrent(), isFalse);
        current.recordLifecycle(DiagnosticLifecycleState.resumed);
      } finally {
        releaseWrite.complete();
      }
      final newPreview = current.captureExport();
      await pumpEventQueue();

      expect(current.clearInProgress, isFalse);
      expect(current.clearFailed, isFalse);
      expect(newPreview.isCurrent(), isTrue);
      expect(_rows(current.exportJson()).single['state'], 'resumed');
      final persisted = jsonDecode(preferences.getString(_eventsKey)!) as List;
      expect((persisted.single as Map)['state'], 'resumed');
    },
  );

  testWidgets(
    'waiting for a stalled clear allows a retry without an old completion',
    (tester) async {
      final a = host('mac-a'), storage = _PausedPreferences(preferences);
      final current = AppDiagnostics(
        now: () => now,
        loadStore: () async => storage,
        secretStore: secrets,
      );
      addTearDown(current.dispose);
      current.addListener(() {});
      await current.initialize();
      final scope = verify(current, a);
      route(current, a, scope);
      await tester.pump();
      storage.paused = true;
      route(current, a, scope, true);
      await tester.pump();
      expect(storage.writeStarted.isCompleted, isTrue);
      try {
        current.clear();
        await tester.pump(const Duration(seconds: 5));
        expect(current.clearInProgress, isFalse);
        expect(current.clearFailed, isTrue);
        expect(current.canClear, isTrue);
        expect(secrets.values[_tableKey], '{"version":1,"clearing":true}');
        current.clear();
        expect(current.clearInProgress, isTrue);
        current.recordLifecycle(DiagnosticLifecycleState.resumed);
      } finally {
        storage.resume.complete();
      }
      await tester.pump();
      expect(current.clearInProgress, isFalse);
      expect(current.clearFailed, isFalse);
      expect(_rows(current.exportJson()).single['state'], 'resumed');
      expect(preferences.getString(_eventsKey), contains('resumed'));
    },
  );

  test(
    'a revoke confirmed behind a stalled log write preserves the next boot',
    () async {
      final storage = _PausedPreferences(preferences), a = host('mac-a');
      final current = AppDiagnostics(
        now: () => now,
        loadStore: () async => storage,
        secretStore: secrets,
      );
      addTearDown(current.dispose);
      await current.initialize();
      current.observeRevocations((
        revokedCount: 1,
        firstDirectory: true,
        needsClear: true,
      ));
      await pumpEventQueue();
      final scope = verify(current, a);
      failure(current, a, scope);
      await pumpEventQueue();
      final persisted = {
        _eventsKey: preferences.getString(_eventsKey)!,
        _failuresKey: preferences.getString(_failuresKey)!,
      };

      storage.paused = true;
      route(current, a, scope);
      await storage.writeStarted.future;
      late _Secrets afterCrash;
      try {
        current.clear(); // The authorized local revoke has been dispatched.
        await pumpEventQueue();
        expect(jsonDecode(secrets.values[_tableKey]!), {
          'version': 1,
          'clearing': true,
          'revokedCount': 1,
        });
        current.observeRevocations((
          revokedCount: 2,
          firstDirectory: false,
          needsClear: false,
        ));
        await pumpEventQueue();
        expect(current.clearInProgress, isTrue);
        expect(storage.resume.isCompleted, isFalse);
        afterCrash = _Secrets()..values.addAll(secrets.values);
      } finally {
        storage.resume.complete();
      }
      await pumpEventQueue();

      SharedPreferences.setMockInitialValues(persisted);
      preferences = await SharedPreferences.getInstance();
      secrets = afterCrash;
      final markerRead = Completer<void>(), releaseRead = Completer<void>();
      secrets.beforeRead = (key) async {
        if (key == _tableKey && !markerRead.isCompleted) {
          markerRead.complete();
          await releaseRead.future;
        }
        return secrets.values[key];
      };
      final restarted = log(), restored = restarted.initialize();
      await markerRead.future;
      restarted.recordError(StateError('synthetic startup error'));
      final earlyPreview = restarted.captureExport();
      restarted.observeRevocations((
        revokedCount: 2,
        firstDirectory: true,
        needsClear: true,
      ));
      releaseRead.complete();
      await restored;
      await pumpEventQueue();

      expect(earlyPreview.isCurrent(), isTrue);
      expect(_rows(restarted.exportJson()).single['kind'], 'error');
      expect(restarted.exportJson(), isNot(contains('sendFailureEvents')));
      expect(restarted.clearFailed, isFalse);
    },
  );

  for (final (partialWrite, rejectCheckpoint) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    test(
      'a confirmed revoke advances the saved checkpoint behind later log '
      'writes (partial log: $partialWrite, rejected write: $rejectCheckpoint)',
      () async {
        final storage = _PausedPreferences(
          preferences,
          pauseKey: partialWrite ? _failuresKey : null,
        );
        final savedHost = host('mac-after-clear');
        final current = AppDiagnostics(
          now: () => now,
          loadStore: () async => storage,
          secretStore: secrets,
        );
        addTearDown(current.dispose);
        await current.initialize();
        current.observeRevocations((
          revokedCount: 1,
          firstDirectory: true,
          needsClear: true,
        ));
        await pumpEventQueue();
        current.clear(); // A second local revoke has been dispatched.
        await pumpEventQueue();
        final scope = verify(current, savedHost);
        failure(current, savedHost, scope);
        await pumpEventQueue();
        final previous = jsonDecode(secrets.values[_tableKey]!) as Map;
        expect(previous['afterClear'], isTrue);
        expect(previous['revokedCount'], 1);
        final preview = current.captureExport();
        final previousEvents = preferences.getString(_eventsKey);

        storage.paused = true;
        if (partialWrite) {
          failure(current, savedHost, scope);
        } else {
          route(current, savedHost, scope);
        }
        await storage.writeStarted.future;
        late _Secrets afterCrash;
        final persisted = {
          _eventsKey: preferences.getString(_eventsKey)!,
          _failuresKey: preferences.getString(_failuresKey)!,
        };
        var refused = false;
        secrets.beforeWrite = (key, value) async {
          if (rejectCheckpoint && !refused && key == _tableKey) {
            refused = true;
            throw StateError('unconfirmed checkpoint write');
          }
        };
        try {
          expect(persisted[_eventsKey] == previousEvents, !partialWrite);
          current.observeRevocations((
            revokedCount: 2,
            firstDirectory: false,
            needsClear: false,
          ));
          await pumpEventQueue();
          expect(preview.isCurrent(), isTrue);
          expect(storage.resume.isCompleted, isFalse);
          afterCrash = _Secrets()..values.addAll(secrets.values);
        } finally {
          storage.resume.complete();
        }
        await pumpEventQueue();

        expect(refused, rejectCheckpoint);
        if (rejectCheckpoint) {
          expect(jsonDecode(afterCrash.values[_tableKey]!), previous);
          final latest = jsonDecode(secrets.values[_tableKey]!) as Map;
          expect(latest['revokedCount'], 2);
          expect(latest['continuity'], isNot(previous['continuity']));
          return;
        }
        expect(jsonDecode(afterCrash.values[_tableKey]!), {
          ...previous,
          'revokedCount': 2,
        });
        SharedPreferences.setMockInitialValues(persisted);
        preferences = await SharedPreferences.getInstance();
        secrets = afterCrash;
        final restarted = log();
        await restarted.initialize();
        final restored = restarted.captureExport();
        if (partialWrite) {
          expect(restarted.hasEvents, isFalse);
          return;
        }
        expect(_rows(restored.document, 'sendFailureEvents'), hasLength(1));

        restarted.observeRevocations((
          revokedCount: 2,
          firstDirectory: true,
          needsClear: true,
        ));
        await pumpEventQueue();
        expect(restored.isCurrent(), isTrue);
        expect(
          _rows(restarted.exportJson(), 'sendFailureEvents'),
          hasLength(1),
        );
      },
    );
  }

  test('a larger revocation count only evicts the oldest whole group', () async {
    const maxBytes = 16 * 1024;
    String member(int index) =>
        'computer-${index.toRadixString(16).padLeft(16, '0')}';
    final events = jsonEncode([
      for (var index = 0; index < 60; index++)
        {
          'at': now.toIso8601String(),
          'kind': 'route',
          'computer': member(index),
          'state': ConnectionRouteState.public.name,
        },
    ]);
    final start = now.subtract(const Duration(hours: 1));
    Map<String, Object> group(int index) {
      // One longer timestamp pair brings the prior checkpoint to exactly 16 KiB.
      final startedAt = start.add(Duration(microseconds: index == 1 ? 1 : 0));
      return {
        'startedAt': startedAt.toIso8601String(),
        'expiresAt': startedAt.add(const Duration(days: 1)).toIso8601String(),
        'nonce': index.toRadixString(16).padLeft(64, '0'),
        'scope': '1' * 64,
        'members': [member(index)],
      };
    }

    final groups = List.generate(60, group);
    final previous = {
      'version': 1,
      'afterClear': true,
      'checkedAt': now.toIso8601String(),
      'continuity': sha256
          .convert(utf8.encode(jsonEncode([events, null])))
          .toString(),
      'groups': groups,
      'revokedCount': 9,
    };
    final oldCheckpoint = jsonEncode(previous);
    expect(utf8.encode(oldCheckpoint).length, maxBytes);
    secrets.values[_tableKey] = oldCheckpoint;
    SharedPreferences.setMockInitialValues({_eventsKey: events});
    preferences = await SharedPreferences.getInstance();

    final storage = _PausedPreferences(preferences);
    final current = AppDiagnostics(
      now: () => now,
      loadStore: () async => storage,
      secretStore: secrets,
    );
    addTearDown(current.dispose);
    await current.initialize();
    await pumpEventQueue();
    expect(current.length, 60);
    expect(secrets.values[_tableKey], oldCheckpoint);
    storage.paused = true;
    current.recordLifecycle(DiagnosticLifecycleState.paused);
    await storage.writeStarted.future;
    try {
      current.observeRevocations((
        revokedCount: 10,
        firstDirectory: false,
        needsClear: false,
      ));
      await pumpEventQueue();
      final saved = secrets.values[_tableKey]!;
      expect(utf8.encode(saved).length, lessThanOrEqualTo(maxBytes));
      expect(jsonDecode(saved), {
        ...previous,
        'groups': groups.skip(1).toList(),
        'revokedCount': 10,
      });
      expect(current.length, 61);
    } finally {
      storage.resume.complete();
    }
    await pumpEventQueue();
  });

  test(
    'a clear before the initial preference read preserves the directory checkpoint',
    () async {
      final first = log(), a = host('mac-before-clear');
      await first.initialize();
      first.observeRevocations((
        revokedCount: 1,
        firstDirectory: true,
        needsClear: true,
      ));
      await pumpEventQueue();
      failure(first, a, verify(first, a));
      await pumpEventQueue();
      expect(jsonDecode(secrets.values[_tableKey]!)['revokedCount'], 1);
      expect(preferences.getString(_failuresKey), isNotNull);
      closeLog(first);

      final released = Completer<SharedPreferences>();
      final current = AppDiagnostics(
        now: () => now,
        loadStore: () => released.future,
        secretStore: secrets,
      );
      addTearDown(current.dispose);
      final restored = current.initialize();
      try {
        current.clear();
        await pumpEventQueue();
        expect(current.clearInProgress, isTrue);
        expect(jsonDecode(secrets.values[_tableKey]!), {
          'version': 1,
          'clearing': true,
          'revokedCount': 1,
        });
      } finally {
        released.complete(preferences);
      }
      current.recordError(StateError('synthetic startup error'));
      final preview = current.captureExport();
      await restored;
      await pumpEventQueue();
      expect(current.clearFailed, isFalse);

      current.observeRevocations((
        revokedCount: 1,
        firstDirectory: true,
        needsClear: true,
      ));
      await pumpEventQueue();
      expect(preview.isCurrent(), isTrue);
      expect(_rows(current.exportJson()).single['kind'], 'error');
      expect(current.exportJson(), isNot(contains('sendFailureEvents')));
    },
  );

  test(
    'an early login boundary writes zero without borrowing the old count',
    () async {
      secrets.values[_tableKey] =
          '{"version":1,"cleared":true,"revokedCount":1}';
      final oldestRead = Completer<String?>();
      // If the new login's clear tries to recover the old count, it cannot
      // complete until that read is released.
      secrets.beforeRead = (key) async {
        final value = secrets.values[key];
        if (value?.contains('"revokedCount"') == true) return oldestRead.future;
        return value;
      };
      final preferencesReady = Completer<SharedPreferences>();
      final current = AppDiagnostics(
        now: () => now,
        loadStore: () => preferencesReady.future,
        secretStore: secrets,
      );
      addTearDown(current.dispose);
      final restored = current.initialize();
      try {
        current.resetRevocationCheckpoint();
        current.clear();
        await pumpEventQueue();
        expect(jsonDecode(secrets.values[_tableKey]!), {
          'version': 1,
          'clearing': true,
        });
      } finally {
        oldestRead.complete(null);
        preferencesReady.complete(preferences);
      }
      await restored;
      await pumpEventQueue();
      expect(current.clearFailed, isFalse);
      expect(secrets.values[_tableKey], _cleared);
    },
  );

  for (final loginReplaced in [false, true]) {
    test(
      'an early clear respects the login boundary (replacement: $loginReplaced)',
      () async {
        const oldCheckpoint = '{"version":1,"cleared":true,"revokedCount":1}';
        secrets.values[_tableKey] = oldCheckpoint;
        final firstRead = Completer<void>(), finishRead = Completer<String?>();
        secrets.beforeRead = (key) async {
          if (key == _tableKey && !firstRead.isCompleted) {
            firstRead.complete();
            return finishRead.future;
          }
          return secrets.values[key];
        };
        final writes = <String>[];
        secrets.beforeWrite = (key, value) async {
          if (key == _tableKey) writes.add(value);
        };
        final preferencesReady = Completer<SharedPreferences>();
        final current = AppDiagnostics(
          now: () => now,
          loadStore: () => preferencesReady.future,
          secretStore: secrets,
        );
        addTearDown(current.dispose);
        final restored = current.initialize();
        try {
          current.clear();
          await firstRead.future;
          current.recordError(StateError('synthetic error after dispatch'));
          final snapshot = current.captureExport();
          final generation = current.generation;
          current.resetRevocationCheckpoint();
          if (loginReplaced) current.clear();
          finishRead.complete(oldCheckpoint);
          await pumpEventQueue();

          expect(writes, ['{"version":1,"clearing":true}']);
          expect(current.clearInProgress, isTrue);
          expect(current.generation, generation + (loginReplaced ? 1 : 0));
          expect(snapshot.isCurrent(), !loginReplaced);
        } finally {
          preferencesReady.complete(preferences);
        }
        await restored;
        await pumpEventQueue();
        expect(current.clearFailed, isFalse);
        if (loginReplaced) {
          expect(secrets.values[_tableKey], _cleared);
        } else {
          final checkpoint = jsonDecode(secrets.values[_tableKey]!) as Map;
          expect(checkpoint['afterClear'], isTrue);
          expect(checkpoint.containsKey('revokedCount'), isFalse);
          expect(_rows(current.exportJson()).single['kind'], 'error');
        }
      },
    );
  }
}
