import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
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
  _PausedPreferences(this.store);

  final SharedPreferences store;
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
    if (paused && !writeStarted.isCompleted) {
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
}
