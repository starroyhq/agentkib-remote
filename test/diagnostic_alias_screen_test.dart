import 'dart:async';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/diagnostics_screen.dart';
import 'package:agentkib_remote/push/push_diagnostic.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

import 'diagnostics_test.dart' show pumpDiagnostics;

const _preview = Key('diagnostics-preview');
const _json = Key('diagnostics-json');
const _export = Key('export-diagnostics');
const _clear = Key('diagnostics-clear');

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

  testWidgets('expiry before writing the file prevents system sharing', (
    tester,
  ) async {
    const path = MethodChannel('plugins.flutter.io/path_provider');
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger = tester.binding.defaultBinaryMessenger;
    final log = _ExpiringOutput();
    addTearDown(log.dispose);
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

    expect(log.captures, 1);
    log.expireWindow();
    await tester.runAsync(() async {
      reply.complete(directory.path);
      await preparingShare;
    });
    await tester.pumpAndSettle();
    expect(shareCalls, 0);
    expect(directory.listSync(), isEmpty);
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
