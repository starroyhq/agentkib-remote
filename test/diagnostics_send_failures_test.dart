import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _recentKey = 'diagnostics.events.v1';
const _failuresKey = 'diagnostics.sendFailures.v1';
const _limit = 128 * 1024;
final _start = DateTime.utc(2026, 12, 5, 12);

List<Object?> _exportedFailures(AppDiagnostics log) =>
    (jsonDecode(log.exportJson()) as Map)['sendFailureEvents'] as List? ?? [];

void _expectRenumberedFailures(List stored, List exported) {
  List withoutComputer(List rows) => [
    for (final row in rows) Map.of(row as Map)..remove('computer'),
  ];
  expect(withoutComputer(exported), withoutComputer(stored));
  final storedNumbers = stored.map((row) => (row as Map)['computer']).toSet();
  final exportedNumbers = exported
      .map((row) => (row as Map)['computer'])
      .toSet();
  expect(exportedNumbers.single, matches(r'^computer-[0-9a-f]{16}$'));
  expect(exportedNumbers.single, isNot(isIn(storedNumbers)));
}

void _recordFailure(AppDiagnostics log) => log.recordError(
  const ApiException(
    'stale_state',
    statusCode: 409,
    controlOutcome: 'not-dispatched',
    reason: 'send-admission-revision-unavailable',
    requestId: 'private-request-id',
  ),
  source: DiagnosticErrorSource.conversation,
  request: DiagnosticRequest.send,
  hostKey: 'https://private.example',
  sessionKey: 'private-session',
);

void main() {
  testWidgets(
    'idle expiration removes persisted failures without opening export',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      var now = _start;
      final log = AppDiagnostics(loadStore: () async => store, now: () => now);
      addTearDown(log.dispose);
      await log.initialize();
      _recordFailure(log);
      await tester.pump();
      expect(store.containsKey(_failuresKey), isTrue);
      now = _start.add(const Duration(hours: 24));
      await tester.pump(const Duration(hours: 24));
      expect(store.containsKey(_failuresKey), isFalse);
    },
  );

  test(
    'send failures survive the recent window and expire after 24 hours',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      var now = _start;
      final log = AppDiagnostics(loadStore: () async => store, now: () => now);
      addTearDown(log.dispose);
      await log.initialize();
      _recordFailure(log);
      for (final outcome in DiagnosticReceiptOutcome.values) {
        log.recordReceipt(
          hostKey: 'https://private.example',
          operation: DiagnosticOperation.send,
          outcome: outcome,
        );
      }
      log.recordReceipt(
        hostKey: 'https://private.example',
        operation: DiagnosticOperation.steer,
        outcome: DiagnosticReceiptOutcome.unknown,
      );
      log.recordError(
        const ApiException('stale_state', statusCode: 409),
        request: DiagnosticRequest.access,
      );
      for (var i = 0; i < AppDiagnostics.capacity; i++) {
        log.recordLifecycle(DiagnosticLifecycleState.resumed);
      }
      await Future<void>.delayed(Duration.zero);
      expect(
        (log.snapshot()['events'] as List).first,
        containsPair('kind', 'lifecycle'),
      );
      final saved = store.getString(_failuresKey)!;
      expect(saved, isNot(contains('private')));
      expect(saved, contains('send-admission-revision-unavailable'));
      _expectRenumberedFailures(
        jsonDecode(saved) as List,
        _exportedFailures(log),
      );
      expect(
        _exportedFailures(
          log,
        ).skip(1).map((event) => (event as Map)['outcome']),
        ['notDispatched', 'unknown', 'notFound'],
      );
      now = _start.add(const Duration(hours: 24, microseconds: -1));
      final reopened = AppDiagnostics(
        loadStore: () async => store,
        now: () => now,
      );
      addTearDown(reopened.dispose);
      await reopened.initialize();
      expect(_exportedFailures(reopened), hasLength(4));
      now = _start.add(const Duration(hours: 24));
      expect(_exportedFailures(reopened), isEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(store.containsKey(_failuresKey), isFalse);
      expect(reopened.length, AppDiagnostics.capacity);
    },
  );

  test(
    'storage evicts the oldest send failures at the UTF-8 byte limit',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      var now = _start;
      final log = AppDiagnostics(loadStore: () async => store, now: () => now);
      addTearDown(log.dispose);
      await log.initialize();
      for (var i = 0; i < 900; i++) {
        now = _start.add(Duration(seconds: i));
        _recordFailure(log);
      }
      await Future<void>.delayed(Duration.zero);
      final data = store.getString(_failuresKey)!;
      final bytes = utf8.encode(data).length;
      expect(bytes, lessThanOrEqualTo(_limit));
      final saved = (jsonDecode(data) as List).cast<Map>();
      final firstBytes = utf8.encode(jsonEncode(saved.first)).length + 1;
      expect(bytes + firstBytes, greaterThan(_limit));
      expect(saved.first['at'], isNot(_start.toIso8601String()));
      expect(saved.last['at'], now.toIso8601String());
      _expectRenumberedFailures(saved, _exportedFailures(log));
    },
  );

  test(
    'a missing or corrupt send failure store leaves recent diagnostics usable',
    () async {
      final recent = {
        'at': _start.toIso8601String(),
        'kind': 'lifecycle',
        'state': 'resumed',
      };
      for (final invalid in [null, 'invalid JSON', '界' * _limit]) {
        SharedPreferences.setMockInitialValues({
          _recentKey: jsonEncode([recent]),
          _failuresKey: ?invalid,
        });
        final store = await SharedPreferences.getInstance();
        final log = AppDiagnostics(
          loadStore: () async => store,
          now: () => _start,
        );
        await log.initialize();
        expect(log.snapshot()['events'], [recent]);
        expect(_exportedFailures(log), isEmpty);
        await Future<void>.delayed(Duration.zero);
        expect(store.containsKey(_failuresKey), isFalse);
        log.dispose();
      }
    },
  );

  test(
    'restore sanitizes the send archive and clear wins before both reads',
    () async {
      final stored = {
        'at': _start.toIso8601String(),
        'kind': 'error',
        'request': 'send',
        'source': 'conversation',
        'category': 'unknown',
        'httpStatus': 409,
        'code': 'https://private.example/file',
        'computer': 'private-address',
        'message': 'private-body',
      };
      SharedPreferences.setMockInitialValues({
        _recentKey: jsonEncode([stored]),
        _failuresKey: jsonEncode([
          {
            ...stored,
            'at': _start.subtract(const Duration(hours: 25)).toIso8601String(),
          },
          {...stored, 'request': 'access'},
          stored,
        ]),
      });
      final store = await SharedPreferences.getInstance();
      final reopened = AppDiagnostics(
        loadStore: () async => store,
        now: () => _start,
      );
      addTearDown(reopened.dispose);
      // A send error recorded while startup is loading comes after disk rows.
      _recordFailure(reopened);
      await reopened.initialize();
      final [older, newer] = _exportedFailures(reopened).cast<Map>();
      expect(older['httpStatus'], 409);
      expect(older, isNot(contains('code')));
      expect(newer['code'], 'send-admission-revision-unavailable');
      expect(reopened.exportJson(), isNot(contains('private')));
      await Future<void>.delayed(Duration.zero);
      expect(store.getString(_failuresKey), isNot(contains('private')));

      final pending = Completer<SharedPreferences>();
      final cleared = AppDiagnostics(
        loadStore: () => pending.future,
        now: () => _start,
      );
      addTearDown(cleared.dispose);
      final restore = cleared.initialize();
      cleared.clear();
      pending.complete(store);
      await restore;
      await Future<void>.delayed(Duration.zero);
      expect(_exportedFailures(cleared), isEmpty);
      expect(cleared.hasEvents, isFalse);
      expect(store.containsKey(_recentKey), isFalse);
      expect(store.containsKey(_failuresKey), isFalse);
    },
  );
}
