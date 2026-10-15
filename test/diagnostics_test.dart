import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/diagnostic_strings.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/diagnostics_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _PrivateError {
  @override
  String toString() =>
      throw StateError('Diagnostic code must not stringify errors');
}

List<Map<String, dynamic>> events(AppDiagnostics log) =>
    (log.snapshot()['events'] as List).cast<Map<String, dynamic>>();

Future<void> pumpDiagnostics(
  WidgetTester tester,
  AppDiagnostics log, {
  DiagnosticShare? share,
  Locale locale = const Locale('en'),
}) => tester.pumpWidget(
  ProviderScope(
    overrides: [diagnosticsProvider.overrideWithValue(log)],
    child: MaterialApp(
      locale: locale,
      supportedLocales: const [
        Locale('en'),
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        Locale('ja'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: DiagnosticsScreen(share: share),
    ),
  ),
);

void main() {
  test(
    'writes are synchronous, notifications coalesce and disposal fences pending updates',
    () async {
      final log = AppDiagnostics();
      var notifications = 0;
      log.addListener(() => notifications++);
      log.recordLifecycle(DiagnosticLifecycleState.resumed);
      log.recordError(_PrivateError());
      expect(log.length, 2);
      expect(events(log), hasLength(2));
      expect(notifications, 0);
      await Future<void>.value();
      expect(notifications, 1);
      log.clear();
      expect(log.length, 0);
      log.recordLifecycle(DiagnosticLifecycleState.paused);
      log.dispose();
      await Future<void>.value();
      expect(notifications, 1);
    },
  );

  test(
    'typed diagnostic fields cannot export credentials, paths or wire text',
    () {
      const private =
          'https://private.example/token?cookie=secret /Users/private/conversation';
      final log = AppDiagnostics(
        buildInfo: DiagnosticBuildInfo(
          appVersion: private,
          buildNumber: private,
          appSha: private,
          componentSha: private,
          systemVersion: private,
        ),
      );
      addTearDown(log.dispose);
      log.recordConnection(
        hostKey: private,
        sessionKey: private,
        state: DiagnosticConnectionState.disconnected,
        reason: DiagnosticDisconnectReason.fromWire(private),
        protocolVersion: -1,
        capabilities: DiagnosticCapabilities.fromAccess(
          Access.fromJson({
            'status': 'approved',
            'csrfToken': private,
            'bootId': private,
            'device': {
              'id': private,
              'name': private,
              'send': true,
              'extra': private,
            },
          }),
        ),
      );
      for (final error in <Object>[
        const ApiException(private),
        const AccountException(private),
        PlatformException(
          code: private,
          message: private,
          details: {'token': private},
        ),
        const FormatException(private),
        _PrivateError(),
      ]) {
        log.recordError(error, hostKey: private, sessionKey: private);
      }
      for (final category in ConnectionRouteFailureCategory.values) {
        log.recordRouteFailure(
          hostKey: private,
          failure: ConnectionRouteFailure(
            route: ConnectionRouteState.lan,
            stage: ConnectionRouteFailureStage.candidateProbe,
            category: category,
          ),
        );
      }
      log.recordReceipt(
        hostKey: private,
        operation: DiagnosticOperation.fromWire(private),
        outcome: DiagnosticReceiptOutcome.unknown,
      );
      final export = log.exportJson();
      for (final secret in [
        'private',
        'https://',
        'cookie',
        'token',
        '/Users/',
        'conversation',
      ]) {
        expect(export.contains(secret), isFalse, reason: secret);
      }
      expect(events(log).first.keys.toSet(), {
        'at',
        'kind',
        'computer',
        'session',
        'state',
        'capabilities',
      });
      expect(events(log).first['capabilities'], containsPair('send', true));
      expect(
        (log.snapshot()['build'] as Map).values.where((v) => v == 'unknown'),
        hasLength(6),
      );
      expect(events(log).last['operation'], 'other');
      final routeFailures = events(
        log,
      ).where((e) => e['kind'] == 'routeFailure');
      expect(
        routeFailures,
        hasLength(ConnectionRouteFailureCategory.values.length),
      );
      expect(routeFailures.first.keys.toSet(), {
        'at',
        'kind',
        'computer',
        'route',
        'stage',
        'category',
      });
      expect(routeFailures.first['category'], 'tls');
      expect(DiagnosticDisconnectReason.fromWire(private), isNull);
    },
  );

  test(
    'ring retains only 200 events and snapshots cannot poison saved fields',
    () {
      var time = DateTime.utc(2026);
      final log = AppDiagnostics(now: () => time);
      addTearDown(log.dispose);
      for (var i = 0; i < 250; i++) {
        time = DateTime.utc(2026).add(Duration(seconds: i));
        log.recordConnection(
          hostKey: 'synthetic-host-$i',
          sessionKey: 'synthetic-session-$i',
          state: DiagnosticConnectionState.ready,
        );
      }
      expect(log.length, 200);
      expect(
        events(log).first['at'],
        DateTime.utc(2026).add(const Duration(seconds: 50)).toIso8601String(),
      );
      final copy = events(log);
      copy.first['token'] = 'do-not-retain';
      copy.clear();
      expect(log.length, 200);
      expect(log.exportJson(), isNot(contains('do-not-retain')));
    },
  );

  test(
    'anonymous ids are stable within scope, separated by host, and rotate on clear',
    () {
      final log = AppDiagnostics();
      addTearDown(log.dispose);
      for (final host in ['one', 'one', 'two']) {
        log.recordConnection(
          hostKey: host,
          sessionKey: 'same-session',
          state: DiagnosticConnectionState.ready,
        );
      }
      final before = events(log);
      expect(before[0]['computer'], before[1]['computer']);
      expect(before[0]['session'], before[1]['session']);
      expect(before[0]['session'], isNot(before[2]['session']));
      expect(before[0]['computer'], matches(r'^computer-[a-f0-9]{16}$'));
      expect(before[0]['session'], matches(r'^session-[a-f0-9]{16}$'));
      final previousGeneration = log.generation;
      log.clear();
      expect(log.length, 0);
      expect(log.generation, previousGeneration + 1);
      log.recordConnection(
        hostKey: 'one',
        sessionKey: 'same-session',
        state: DiagnosticConnectionState.ready,
      );
      expect(events(log).single['computer'], isNot(before[0]['computer']));
    },
  );

  test('known errors and build identifiers use bounded safe values', () {
    expect(
      AppDiagnostics.classifyError(const ApiException('permission_denied')),
      DiagnosticErrorCategory.permission,
    );
    expect(
      AppDiagnostics.classifyError(
        const AccountException('authentication_required'),
      ),
      DiagnosticErrorCategory.authentication,
    );
    expect(
      AppDiagnostics.classifyError(TimeoutException('private')),
      DiagnosticErrorCategory.timeout,
    );
    expect(
      AppDiagnostics.classifyError(_PrivateError()),
      DiagnosticErrorCategory.unknown,
    );
    final build = DiagnosticBuildInfo(
      appVersion: '0.2.0',
      buildNumber: '12',
      appSha: 'a' * 40,
      componentSha: 'b' * 64,
      system: DiagnosticSystem.ios,
      systemVersion: '27.0',
    );
    expect(build.toJson(), containsPair('appSha', 'a' * 40));
    expect(build.toJson(), containsPair('componentSha', 'b' * 64));
    expect(DiagnosticBuildInfo(componentSha: 'b' * 40).componentSha, 'b' * 40);
    expect(build.toJson(), containsPair('systemVersion', '27.0'));
    expect(
      DiagnosticDisconnectReason.fromWire('stream_idle_timeout'),
      DiagnosticDisconnectReason.idleTimeout,
    );
    expect(
      DiagnosticOperation.fromWire('queue-add'),
      DiagnosticOperation.enqueue,
    );
    expect(
      DiagnosticOperation.fromWire('queue-reorder'),
      DiagnosticOperation.queue,
    );
  });

  for (final locale in const [
    Locale('en'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    Locale('ja'),
  ]) {
    testWidgets('diagnostic entry and actions are localized for $locale', (
      tester,
    ) async {
      final log = AppDiagnostics();
      addTearDown(log.dispose);
      await pumpDiagnostics(tester, log, locale: locale);
      await tester.pumpAndSettle();
      final strings = DiagnosticStrings(locale);
      expect(find.text(strings('diagnostics')), findsOneWidget);
      expect(find.text(strings('exportDiagnostics')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'export shares only after user action; cancellation keeps records',
    (tester) async {
      final log = AppDiagnostics()
        ..recordLifecycle(DiagnosticLifecycleState.resumed);
      addTearDown(log.dispose);
      var calls = 0;
      String? shared;
      await pumpDiagnostics(
        tester,
        log,
        share: (document, origin) async {
          calls++;
          shared = document;
          expect(origin.width, greaterThan(0));
          return DiagnosticShareOutcome.cancelled;
        },
      );
      await tester.pumpAndSettle();
      expect(calls, 0);
      await tester.tap(find.byKey(const Key('export-diagnostics')));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect((jsonDecode(shared!) as Map)['eventLimit'], 200);
      expect(log.length, 1);
      expect(find.text('Share action completed'), findsNothing);
      await tester.tap(find.byKey(const Key('export-diagnostics')));
      await tester.pumpAndSettle();
      expect(calls, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'export suppresses duplicate taps and ignores old-scope completion',
    (tester) async {
      final log = AppDiagnostics()
        ..recordLifecycle(DiagnosticLifecycleState.resumed);
      addTearDown(log.dispose);
      final pending = Completer<DiagnosticShareOutcome>();
      var calls = 0;
      await pumpDiagnostics(
        tester,
        log,
        share: (_, _) {
          calls++;
          return pending.future;
        },
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('export-diagnostics')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('export-diagnostics')));
      expect(calls, 1);
      log.clear();
      pending.complete(DiagnosticShareOutcome.completed);
      await tester.pumpAndSettle();
      expect(log.length, 0);
      expect(find.text('Share action completed'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'export error records only category and displays localized failure',
    (tester) async {
      final log = AppDiagnostics();
      addTearDown(log.dispose);
      await pumpDiagnostics(
        tester,
        log,
        share: (_, _) async => throw PlatformException(
          code: 'secret-token',
          message: '/Users/private',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('export-diagnostics')));
      await tester.pumpAndSettle();
      expect(events(log).single['category'], 'platform');
      expect(events(log).single['source'], 'export');
      expect(log.exportJson(), isNot(contains('secret-token')));
      expect(find.text('Unable to open sharing. Try again'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
