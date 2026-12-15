import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/diagnostics_screen.dart';
import 'package:agentkib_remote/push/push_diagnostic.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostics_test.dart' show pumpDiagnostics;

const _preview = Key('diagnostics-preview');
const _json = Key('diagnostics-json');
const _export = Key('export-diagnostics');
const _clear = Key('diagnostics-clear');
const _sendFailureWindow = Duration(hours: 24);
const _nearExpiry = Duration(seconds: 10);
final _failureAt = DateTime.utc(2026, 12, 15, 12);

void _recordUngroupedFailure(
  AppDiagnostics log, [
  DiagnosticReceiptOutcome outcome = DiagnosticReceiptOutcome.unknown,
]) => log.recordReceipt(
  hostKey: 'https://synthetic.example',
  operation: DiagnosticOperation.send,
  outcome: outcome,
);

void _fillRecentEvents(AppDiagnostics log) {
  for (var index = 0; index < AppDiagnostics.capacity; index++) {
    log.recordLifecycle(DiagnosticLifecycleState.resumed);
  }
}

List<Object?> _failureOutcomes(String document) {
  final json = jsonDecode(document) as Map<String, Object?>;
  final failures = json['sendFailureEvents'] as List<Object?>? ?? const [];
  return failures
      .map((failure) => (failure as Map<String, Object?>)['outcome'])
      .toList();
}

class _ExpiringOutput extends AppDiagnostics {
  int captures = 0;
  int currentWindow = 0;

  @override
  DiagnosticExport captureExport({
    List<HostRateDiagnostic> hostRateDiagnostics = const [],
    DiagnosticHostRatesStatus? hostRateStatus,
    PushDiagnosticsSnapshot? pushDiagnostics,
  }) {
    final window = currentWindow;
    return (
      document: '{"syntheticCapture":${++captures}}',
      isCurrent: () => currentWindow == window,
      timeUntilExpiry: () => null,
    );
  }

  void expireWindow() {
    currentWindow++;
    notifyListeners();
  }
}

class _ClearWithRetry extends AppDiagnostics {
  @override
  bool canClear = true;
  @override
  bool clearInProgress = false;
  @override
  bool clearFailed = false;

  @override
  void clear() {
    clearInProgress = true;
    clearFailed = false;
    notifyListeners();
  }

  void complete({required bool success}) {
    clearInProgress = false;
    clearFailed = !success;
    canClear = !success;
    notifyListeners();
  }
}

void main() {
  test('only snapshots that captured the failure expire at its deadline', () {
    var now = _failureAt;
    final log = AppDiagnostics(now: () => now);
    addTearDown(log.dispose);
    log.recordLifecycle(DiagnosticLifecycleState.resumed);
    final ordinary = log.captureExport();
    _recordUngroupedFailure(log);
    final withFailure = log.captureExport();
    final expiry = _failureAt.add(_sendFailureWindow);

    now = expiry.subtract(const Duration(microseconds: 1));
    expect(withFailure.isCurrent(), isTrue);
    now = expiry;
    expect(withFailure.isCurrent(), isFalse);
    expect(ordinary.isCurrent(), isTrue);
    expect(_failureOutcomes(log.exportJson()), isEmpty);
  });

  testWidgets('preview withdraws the captured document on expiry or clear', (
    tester,
  ) async {
    final log = _ExpiringOutput();
    addTearDown(log.dispose);
    await pumpDiagnostics(tester, log);
    await tester.tap(find.byKey(_preview));
    await tester.pumpAndSettle();
    final json = find.byKey(_json);
    expect(tester.widget<SelectableText>(json).data, '{"syntheticCapture":1}');

    log.recordLifecycle(DiagnosticLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(log.captures, 1);
    expect(tester.widget<SelectableText>(json).data, '{"syntheticCapture":1}');

    log.expireWindow();
    await tester.pumpAndSettle();
    expect(json, findsNothing);
    expect(find.text('Preview expired'), findsOneWidget);
    expect(log.captures, 1);

    final preview = find.text('Preview expired');
    Navigator.of(tester.element(preview)).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_preview));
    await tester.pumpAndSettle();
    expect(tester.widget<SelectableText>(json).data, '{"syntheticCapture":2}');

    log.clear();
    await tester.pumpAndSettle();
    expect(json, findsNothing);
    expect(find.text('Preview expired'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('clear invalidates a share still collecting host rates', (
    tester,
  ) async {
    final log = AppDiagnostics();
    addTearDown(log.dispose);
    final rates = Completer<List<HostRateDiagnostic>>();
    var reads = 0;
    var shares = 0;
    await pumpDiagnostics(
      tester,
      log,
      loadHostRates: () {
        reads++;
        return rates.future;
      },
      share: (_, _) async {
        shares++;
        return DiagnosticShareOutcome.completed;
      },
    );
    await tester.tap(find.byKey(_export));
    await tester.pump();
    expect(reads, 1);
    expect(log.hasEvents, isFalse);

    final generation = log.generation;
    await tester.tap(find.byKey(_clear));
    await tester.pump();
    expect(log.generation, greaterThan(generation));
    rates.complete(const []);
    await tester.pumpAndSettle();
    expect(shares, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the oldest captured send failure expires an idle preview', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    var now = _failureAt;
    final log = AppDiagnostics(loadStore: () async => store, now: () => now);
    final expiry = _failureAt.add(_sendFailureWindow);
    try {
      await log.initialize();
      _recordUngroupedFailure(log);
      now = now.add(const Duration(hours: 1));
      _recordUngroupedFailure(log, DiagnosticReceiptOutcome.notDispatched);
      _fillRecentEvents(log);
      expect(
        log.snapshot()['events'],
        everyElement(containsPair('kind', 'lifecycle')),
      );

      now = expiry.subtract(_nearExpiry);
      await pumpDiagnostics(tester, log);
      await tester.tap(find.byKey(_preview));
      await tester.pumpAndSettle();
      final json = find.byKey(_json);
      expect(_failureOutcomes(tester.widget<SelectableText>(json).data!), [
        'unknown',
        'notDispatched',
      ]);

      now = expiry;
      await tester.pump(_nearExpiry);
      await tester.pumpAndSettle();
      expect(json, findsNothing);
      final expired = find.text('Preview expired');
      expect(expired, findsOneWidget);

      Navigator.of(tester.element(expired)).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_preview));
      await tester.pumpAndSettle();
      expect(_failureOutcomes(tester.widget<SelectableText>(json).data!), [
        'notDispatched',
      ]);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      log.dispose();
    }
  });

  testWidgets(
    'a memory-only preview keeps its captured expiry after eviction',
    (tester) async {
      var now = _failureAt;
      final log = AppDiagnostics(now: () => now);
      final expiry = _failureAt.add(_sendFailureWindow);
      try {
        _recordUngroupedFailure(log);
        _fillRecentEvents(log);
        now = expiry.subtract(_nearExpiry);
        await pumpDiagnostics(tester, log);
        await tester.tap(find.byKey(_preview));
        await tester.pumpAndSettle();
        final json = find.byKey(_json);
        expect(_failureOutcomes(tester.widget<SelectableText>(json).data!), [
          'unknown',
        ]);

        for (var index = 0; index < 1200; index++) {
          _recordUngroupedFailure(log, DiagnosticReceiptOutcome.notDispatched);
        }
        expect(_failureOutcomes(log.exportJson()), isNot(contains('unknown')));
        await tester.pump();
        expect(_failureOutcomes(tester.widget<SelectableText>(json).data!), [
          'unknown',
        ]);

        now = expiry;
        await tester.pump(_nearExpiry);
        expect(json, findsNothing);
        expect(find.text('Preview expired'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        log.dispose();
      }
    },
  );

  testWidgets('an expired send failure copy never reaches system sharing', (
    tester,
  ) async {
    const path = MethodChannel('plugins.flutter.io/path_provider');
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger = tester.binding.defaultBinaryMessenger;
    var now = _failureAt;
    final log = AppDiagnostics(now: () => now);
    addTearDown(log.dispose);
    _recordUngroupedFailure(log);
    _fillRecentEvents(log);
    final expiry = _failureAt.add(_sendFailureWindow);
    now = expiry.subtract(_nearExpiry);
    final captured = log.captureExport();
    expect(_failureOutcomes(captured.document), ['unknown']);
    expect(captured.isCurrent(), isTrue);
    final directory = Directory.systemTemp.createTempSync(
      'agentkib-diagnostic-share-test-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    addTearDown(() {
      messenger.setMockMethodCallHandler(path, null);
      messenger.setMockMethodCallHandler(share, null);
    });
    var shareCalls = 0;
    messenger.setMockMethodCallHandler(share, (call) async {
      shareCalls++;
      return null;
    });
    await pumpDiagnostics(tester, log);
    late Completer<String> reply;
    late Future<void> preparingShare;
    await tester.runAsync(() async {
      final requestedPath = Completer<void>();
      reply = Completer<String>();
      messenger.setMockMethodCallHandler(path, (call) async {
        expect(call.method, 'getTemporaryDirectory');
        requestedPath.complete();
        return reply.future;
      });
      final button = tester.widget<LiquidGlassButton>(find.byKey(_export));
      preparingShare = (button.onPressed! as Future<void> Function())();
      await requestedPath.future.timeout(const Duration(seconds: 3));
    });

    now = expiry;
    await tester.runAsync(() async {
      reply.complete(directory.path);
      await preparingShare;
    });
    await tester.pumpAndSettle();
    expect(shareCalls, 0);
    expect(directory.listSync(), isEmpty);
    expect(captured.isCurrent(), isFalse);
    expect(_failureOutcomes(log.exportJson()), isEmpty);
    expect(find.byKey(const Key('diagnostics-export-error')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'incomplete clear stays visible and retryable with empty events',
    (tester) async {
      final log = _ClearWithRetry();
      addTearDown(log.dispose);
      await pumpDiagnostics(tester, log);
      final clear = find.byKey(_clear);
      expect(log.hasEvents, isFalse);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(find.text('Clearing diagnostics…'), findsOneWidget);
      expect(tester.widget<LiquidGlassButton>(clear).onPressed, isNull);

      log.complete(success: false);
      await tester.pumpAndSettle();
      expect(find.text('Clearing incomplete'), findsOneWidget);
      expect(tester.widget<LiquidGlassButton>(clear).label, 'Retry clearing');
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(find.text('Clearing diagnostics…'), findsOneWidget);

      log.complete(success: true);
      await tester.pumpAndSettle();
      expect(find.text('Clearing incomplete'), findsNothing);
      expect(tester.widget<LiquidGlassButton>(clear).onPressed, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
