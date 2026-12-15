import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/diagnostics_screen.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/push/push_controller.dart';
import 'package:agentkib_remote/push/push_diagnostic.dart';
import 'package:agentkib_remote/push/push_platform.dart';
import 'package:agentkib_remote/push/push_provider.dart';
import 'package:agentkib_remote/ui/settings_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PrivateError {
  @override
  String toString() =>
      throw StateError('Diagnostic code must not stringify errors');
}

List<Map<String, dynamic>> events(AppDiagnostics log) =>
    (log.snapshot()['events'] as List).cast<Map<String, dynamic>>();

const _persistedEvents = 'diagnostics.events.v1';
const _persistedSendFailures = 'diagnostics.sendFailures.v1';

Future<void> pumpDiagnostics(
  WidgetTester tester,
  AppDiagnostics log, {
  DiagnosticShare? share,
  Future<List<HostRateDiagnostic>> Function()? loadHostRates,
  Future<PushDiagnosticsSnapshot?> Function()? loadPush,
  Locale locale = const Locale('en'),
  DiagnosticPushStatus push = (
    registered: false,
    startToken: false,
    liveActivities: false,
  ),
  List<Override> overrides = const [],
}) => tester.pumpWidget(
  ProviderScope(
    overrides: [
      ...overrides,
      if (overrides.isEmpty)
        diagnosticPushStatusProvider.overrideWithValue(push),
      diagnosticsProvider.overrideWithValue(log),
      diagnosticPushExportProvider.overrideWithValue(
        loadPush ?? () async => null,
      ),
      diagnosticHostRatesProvider.overrideWithValue(
        loadHostRates ?? () async => const [],
      ),
    ],
    child: MaterialApp(
      locale: locale,
      supportedLocales: const [
        Locale('en'),
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        Locale('ja'),
      ],
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: DiagnosticsScreen(share: share),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const buildInfoChannel = MethodChannel('ai.agentkib.remote/build-info');

  test(
    'diagnostic export uses the actual installed version and build',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(buildInfoChannel, (call) async {
        expect(call.method, 'read');
        return {'appVersion': '1.0.0', 'buildNumber': '21'};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(buildInfoChannel, null),
      );
      final log = AppDiagnostics(
        buildInfo: DiagnosticBuildInfo(
          appVersion: '0.9.0',
          buildNumber: '12',
          appSha: 'a' * 40,
          system: DiagnosticSystem.ios,
        ),
      );
      addTearDown(log.dispose);
      await log.readInstalledBuildInfo();

      final build = (jsonDecode(log.exportJson()) as Map)['build'] as Map;
      expect(build['appVersion'], '1.0.0');
      expect(build['buildNumber'], '21');
      expect(build['appSha'], 'a' * 40);
      expect(build['system'], 'ios');
    },
  );

  test(
    'invalid or unavailable package metadata keeps the validated fallback',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(
        () => messenger.setMockMethodCallHandler(buildInfoChannel, null),
      );
      final log = AppDiagnostics(
        buildInfo: DiagnosticBuildInfo(appVersion: '1.0.0', buildNumber: '12'),
      );
      addTearDown(log.dispose);
      await log.readInstalledBuildInfo();
      expect(log.buildInfo.appVersion, '1.0.0');
      expect(log.buildInfo.buildNumber, '12');

      messenger.setMockMethodCallHandler(buildInfoChannel, (_) async {
        return {'appVersion': '/private/fixture/path', 'buildNumber': '21'};
      });
      await log.readInstalledBuildInfo();
      expect(log.buildInfo.appVersion, '1.0.0');
      expect(log.buildInfo.buildNumber, '21');
      expect(log.exportJson(), isNot(contains('/private/fixture/path')));
    },
  );

  testWidgets('preview and clear work with only retained send failures', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 12, 5);
    SharedPreferences.setMockInitialValues({
      _persistedSendFailures: jsonEncode([
        {
          'at': now.toIso8601String(),
          'kind': 'receipt',
          'operation': 'send',
          'outcome': 'unknown',
        },
      ]),
    });
    final store = await SharedPreferences.getInstance();
    final log = AppDiagnostics(loadStore: () async => store, now: () => now);
    addTearDown(log.dispose);
    await log.initialize();
    expect(log.length, 0);
    await pumpDiagnostics(tester, log);
    await tester.tap(find.byKey(const Key('diagnostics-preview')));
    await tester.pumpAndSettle();
    final document = tester
        .widget<SelectableText>(find.byKey(const Key('diagnostics-json')))
        .data!;
    expect((jsonDecode(document) as Map)['sendFailureEvents'], hasLength(1));
    expect(find.textContaining('24 h / 128 KiB'), findsOneWidget);
    Navigator.of(
      tester.element(find.byKey(const Key('diagnostics-json'))),
    ).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('diagnostics-clear')));
    await tester.pumpAndSettle();
    expect(store.containsKey(_persistedSendFailures), isFalse);
    expect(log.hasEvents, isFalse);
  });

  test(
    'request diagnostics persist registered codes and fixed categories only',
    () async {
      const secret = 'private-body-token-key';
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final first = AppDiagnostics(loadStore: () async => store);
      addTearDown(first.dispose);
      await first.initialize();
      first.recordError(
        const ApiException(
          'stale_state',
          statusCode: 409,
          controlOutcome: 'not-dispatched',
          reason: 'send-admission-revision-unavailable',
        ),
        request: DiagnosticRequest.send,
        source: DiagnosticErrorSource.conversation,
      );
      first.recordError(
        const ApiException(
          'stale_state',
          statusCode: 409,
          controlOutcome: 'not-dispatched',
          reason: secret,
        ),
        request: DiagnosticRequest.send,
        source: DiagnosticErrorSource.conversation,
      );
      first.recordError(
        const ApiException(secret, statusCode: 409),
        request: DiagnosticRequest.access,
        source: DiagnosticErrorSource.host,
      );
      await Future<void>.delayed(Duration.zero);
      final second = AppDiagnostics(loadStore: () async => store);
      addTearDown(second.dispose);
      await second.initialize();
      final [send, sendWithoutKnownReason, access] = events(second);
      expect(send['request'], 'send');
      expect(send['code'], 'send-admission-revision-unavailable');
      expect(send['httpStatus'], 409);
      expect(sendWithoutKnownReason['code'], 'stale_state');
      expect(access['request'], 'access');
      expect(access.containsKey('code'), isFalse);
      expect(access['httpStatus'], 409);
      expect(second.exportJson(), isNot(contains(secret)));
    },
  );

  test('only a definite send refusal replaces the top-level code', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final log = AppDiagnostics(loadStore: () async => store);
    addTearDown(log.dispose);
    await log.initialize();
    log.recordError(
      const ApiException(
        'outcome_unknown',
        statusCode: 504,
        controlOutcome: 'unknown',
        reason: 'runtime_read_timeout',
      ),
      request: DiagnosticRequest.send,
      source: DiagnosticErrorSource.conversation,
    );
    log.recordError(
      const ApiException(
        'stale_state',
        statusCode: 409,
        controlOutcome: 'not-dispatched',
        reason: 'turn-interleaved',
      ),
      request: DiagnosticRequest.steer,
      source: DiagnosticErrorSource.conversation,
    );
    expect(events(log).map((event) => event['code']), [
      'outcome_unknown',
      'stale_state',
    ]);
  });

  testWidgets('recent failures use only the status and optional HTTP code', (
    tester,
  ) async {
    final log = AppDiagnostics()
      ..recordError(const ApiException('stale_state', statusCode: 409))
      ..recordError(const ApiException('unregistered'));
    addTearDown(log.dispose);
    await pumpDiagnostics(tester, log);
    await tester.scrollUntilVisible(
      find.byKey(const Key('diagnostics-events')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Failed'), findsOneWidget);
    expect(find.text('Failed · HTTP 409'), findsOneWidget);
    expect(find.text('Error category'), findsNothing);
  });

  testWidgets('push export sanitizes native observations and keeps statuses', (
    tester,
  ) async {
    final log = AppDiagnostics();
    addTearDown(log.dispose);
    final at = DateTime.utc(2026, 12, 2);
    final rows = LiveActivityDiagnostic.fromPlatform({
      'start': {
        'outcome': 'observed',
        'atMs': at.millisecondsSinceEpoch,
        'title': 'private-transcript',
      },
      'end': {'outcome': 'dismissed', 'atMs': at.millisecondsSinceEpoch},
      'updateToken': {
        'outcome': 'failed',
        'atMs': at.millisecondsSinceEpoch,
        'httpStatus': 403,
        'token': 'private-token',
      },
      'removal': {'outcome': 'private-key', 'atMs': at.millisecondsSinceEpoch},
      'computerId': 'private-computer',
    });
    String? document;
    var reads = 0;
    await pumpDiagnostics(
      tester,
      log,
      loadPush: () async {
        ++reads;
        return PushDiagnosticsSnapshot(
          registrationConfirmed: true,
          startTokenOnPhone: true,
          liveActivitiesAllowed: true,
          relayStartToken: PushDiagnosticRecord(
            PushDiagnosticOutcome.absent,
            at,
          ),
          registration: PushDiagnosticRecord(
            PushDiagnosticOutcome.accepted,
            at,
            liveActivity: true,
          ),
          computerSubscription: PushDiagnosticRecord(
            PushDiagnosticOutcome.failed,
            at,
            httpStatus: 409,
          ),
          activity: rows,
        );
      },
      share: (value, _) async {
        document = value;
        return DiagnosticShareOutcome.completed;
      },
    );
    await tester.pumpAndSettle();
    expect(reads, 0);
    await tester.tap(find.byKey(const Key('export-diagnostics')));
    await tester.pumpAndSettle();
    expect(reads, 1);
    final push = (jsonDecode(document!) as Map)['push'] as Map;
    expect(push['relayStartToken'], {
      'outcome': 'absent',
      'at': at.toIso8601String(),
    });
    expect(push['registration']['liveActivity'], isTrue);
    expect(push['computerSubscription']['httpStatus'], 409);
    expect(push['activity']['start']['outcome'], 'observed');
    expect(push['activity']['end']['outcome'], 'dismissed');
    expect(push['activity']['updateToken']['httpStatus'], 403);
    expect(push['activity']['removal'], isNull);
    expect(document, isNot(contains('private-')));
  });

  test(
    'ordinary startup restores only the latest 200 anonymized events',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final time = DateTime.utc(2026, 11, 25, 12);
      final first = AppDiagnostics(
        loadStore: () async => store,
        now: () => time,
      );
      addTearDown(first.dispose);
      await first.initialize();
      for (var index = 0; index < AppDiagnostics.capacity; index++) {
        first.recordConnection(
          hostKey: 'https://private.example/device/$index',
          sessionKey: 'private-session-$index',
          state: DiagnosticConnectionState.ready,
        );
      }
      await Future<void>.delayed(Duration.zero);
      final old = events(first);
      expect(store.getString(_persistedEvents), isNot(contains('private')));

      final second = AppDiagnostics(
        loadStore: () async => store,
        now: () => time.add(const Duration(seconds: 1)),
      );
      addTearDown(second.dispose);
      // Flutter's early errors must survive asynchronous startup restore.
      second.recordError(
        const ApiException(
          'raw secret',
          statusCode: 429,
          requestId: 'secret-id',
        ),
        source: DiagnosticErrorSource.host,
      );
      await second.initialize();
      expect(second.length, AppDiagnostics.capacity);
      final restored = events(second);
      expect(restored.first, old[1]);
      expect(restored.last, containsPair('code', 'rate_limited'));
      expect(restored.last, containsPair('httpStatus', 429));
      expect(second.exportJson(), isNot(contains('secret')));
      expect(second.exportJson(), isNot(contains('private')));
    },
  );

  test(
    'startup revalidates persisted data and clear wins any restore race',
    () async {
      const private = 'https://private.example/path?token=private';
      final at = DateTime.utc(2026, 11, 25, 12).toIso8601String();
      SharedPreferences.setMockInitialValues({
        _persistedEvents: jsonEncode([
          {
            'at': at,
            'kind': 'connection',
            'state': 'disconnected',
            'reason': private,
            'code': 'stream_rate_limited',
            'httpStatus': 429,
            'retryDelayMs': 500,
            'phase': 'headers',
            'wasReady': false,
            'computer': private,
            'session': 'session-aaaaaaaaaaaaaaaa',
            'transportCategory': private,
            'capabilities': {'send': true, 'cookie': private},
            'unexpected': private,
          },
          {'at': at, 'kind': 'error', 'source': private, 'category': 'unknown'},
          {'at': private, 'kind': 'lifecycle', 'state': 'resumed'},
        ]),
      });
      final store = await SharedPreferences.getInstance();
      final safe = AppDiagnostics(loadStore: () async => store);
      addTearDown(safe.dispose);
      await safe.initialize();
      expect(events(safe), [
        {
          'at': at,
          'kind': 'connection',
          'state': 'disconnected',
          'reason': 'rateLimited',
          'code': 'stream_rate_limited',
          'httpStatus': 429,
          'retryDelayMs': 500,
          'phase': 'headers',
          'wasReady': false,
          'capabilities': {'send': true},
        },
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(store.getString(_persistedEvents), isNot(contains('private')));

      final pendingStore = Completer<SharedPreferences>();
      final cleared = AppDiagnostics(loadStore: () => pendingStore.future);
      addTearDown(cleared.dispose);
      final restore = cleared.initialize();
      cleared.clear();
      pendingStore.complete(store);
      await restore;
      await Future<void>.delayed(Duration.zero);
      expect(cleared.length, 0);
      expect(store.containsKey(_persistedEvents), isFalse);
    },
  );

  test(
    'rate limits are distinct from stream capacity and real unknown errors',
    () {
      final log = AppDiagnostics();
      addTearDown(log.dispose);
      for (final failure in const [
        ApiException('arbitrary throttling message', statusCode: 429),
        ApiException('rate_limited'),
        ApiException('stream_rate_limited', statusCode: 429),
        ApiException('stream_limit', statusCode: 429),
        ApiException('arbitrary server failure', statusCode: 503),
        ApiException('outcome_unknown', controlOutcome: 'unknown'),
      ]) {
        log.recordError(failure, source: DiagnosticErrorSource.host);
      }
      expect(events(log).map((value) => value['category']), [
        'rateLimited',
        'rateLimited',
        'rateLimited',
        'protocol',
        'unknown',
        'outcomeUnknown',
      ]);
      expect(events(log).map((value) => value['code']), [
        'rate_limited',
        'rate_limited',
        'stream_rate_limited',
        'stream_limit',
        null,
        'outcome_unknown',
      ]);
      expect(log.exportJson(), isNot(contains('arbitrary')));
    },
  );

  test('a local request budget pause records no HTTP response status', () {
    final log = AppDiagnostics();
    addTearDown(log.dispose);
    log.recordError(
      const ApiException('request_budget_paused'),
      source: DiagnosticErrorSource.host,
    );
    final localPause = events(log).single;
    expect(localPause, containsPair('code', 'request_budget_paused'));
    expect(localPause, containsPair('category', 'rateLimited'));
    expect(localPause, isNot(contains('httpStatus')));
  });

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

  test('only known connection codes and timestamps are retained', () {
    const secret = 'connection_failed/private.example?token=hidden';
    final log = AppDiagnostics(now: () => DateTime.utc(2026, 11, 24, 8, 42));
    addTearDown(log.dispose);
    log
      ..recordConnection(
        hostKey: secret,
        sessionKey: secret,
        state: DiagnosticConnectionState.disconnected,
        reason: DiagnosticDisconnectReason.fromWire('stream_connect_timeout'),
      )
      ..recordError(
        TimeoutException('request_timeout'),
        hostKey: secret,
        source: DiagnosticErrorSource.conversation,
      )
      ..recordError(
        const ApiException('outcome_unknown', requestId: secret),
        hostKey: secret,
        source: DiagnosticErrorSource.conversation,
      )
      ..recordError(
        const ApiException('send_unavailable'),
        hostKey: secret,
        source: DiagnosticErrorSource.conversation,
      )
      ..recordError(
        const ApiException(secret),
        hostKey: secret,
        source: DiagnosticErrorSource.conversation,
      );
    expect(events(log).map((event) => event['code']), [
      'stream_connect_timeout',
      'request_timeout',
      'outcome_unknown',
      'send_unavailable',
      null,
    ]);
    expect(events(log).first['at'], '2026-11-24T08:42:00.000Z');
    expect(events(log).first['reason'], 'connectTimeout');
    expect(events(log)[2]['category'], 'outcomeUnknown');
    expect(log.exportJson(), isNot(contains(secret)));
    expect(log.exportJson(), isNot(contains('requestId')));
  });

  test('stream disconnect details only retain typed, bounded facts', () {
    const secret = 'https://private.example/sse?credential=hidden';
    final log = AppDiagnostics(now: () => DateTime.utc(2026, 11, 24, 8, 42));
    addTearDown(log.dispose);
    log
      ..recordStreamDisconnect(
        hostKey: secret,
        sessionKey: secret,
        event: const HostEvent(
          type: 'disconnected',
          data: {'reason': secret, 'message': secret},
          streamDisconnect: StreamDisconnectDetails(
            reason: 'stream_permission_unavailable',
            phase: StreamDisconnectPhase.headers,
            wasReady: false,
            httpStatus: 403,
            transportCategory: ConnectionRouteFailureCategory.authorization,
            retryDelayMs: 2000,
          ),
        ),
      )
      ..recordStreamDisconnect(
        hostKey: secret,
        event: const HostEvent(
          type: 'disconnected',
          streamDisconnect: StreamDisconnectDetails(
            reason: secret,
            phase: StreamDisconnectPhase.close,
            wasReady: true,
            httpStatus: 600,
            retryDelayMs: 300001,
          ),
        ),
      )
      ..recordStreamDisconnect(
        hostKey: secret,
        event: const HostEvent(
          type: 'unavailable',
          data: {
            'reason': 'stream_unavailable',
            'phase': secret,
            'wasReady': true,
            'httpStatus': 418,
            'transportCategory': secret,
            'retryDelayMs': 16000,
          },
        ),
      );
    final events0 = events(log);
    expect(events0[0], containsPair('at', '2026-11-24T08:42:00.000Z'));
    expect(events0[0], containsPair('code', 'stream_permission_unavailable'));
    expect(events0[0], containsPair('phase', 'headers'));
    expect(events0[0], containsPair('wasReady', false));
    expect(events0[0], containsPair('httpStatus', 403));
    expect(events0[0], containsPair('transportCategory', 'authorization'));
    expect(events0[0], containsPair('retryDelayMs', 2000));
    expect(events0[1]['request'], 'catalogStream');
    expect(events0[1].keys.toSet(), {
      'at',
      'kind',
      'computer',
      'state',
      'request',
      'phase',
      'wasReady',
    });
    expect(events0[2].keys.toSet(), {
      'at',
      'kind',
      'computer',
      'state',
      'request',
      'reason',
      'code',
    });
    expect(events0[2]['code'], 'stream_unavailable');
    expect(log.exportJson(), isNot(contains(secret)));
  });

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
      DiagnosticDisconnectReason.fromWire('stream_limit'),
      DiagnosticDisconnectReason.streamLimit,
    );
    expect(
      DiagnosticDisconnectReason.fromWire('stream_rate_limited'),
      DiagnosticDisconnectReason.rateLimited,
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
      final strings = lookupAppLocalizations(locale);
      expect(find.text(strings.diagnostics), findsOneWidget);
      expect(find.text(strings.exportDiagnostics), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final locale in const [
    Locale('en'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    Locale('ja'),
  ]) {
    testWidgets('push rows show only presence for $locale', (tester) async {
      final log = AppDiagnostics();
      addTearDown(log.dispose);
      await pumpDiagnostics(
        tester,
        log,
        locale: locale,
        push: (registered: true, startToken: false, liveActivities: true),
      );
      await tester.pumpAndSettle();
      final s = lookupAppLocalizations(locale);
      final group = find.byKey(const Key('diagnostics-push'));
      String valueOf(String label) => tester
          .widget<SettingsRow>(
            find.ancestor(
              of: find.descendant(of: group, matching: find.text(label)),
              matching: find.byType(SettingsRow),
            ),
          )
          .value!;
      expect(valueOf(s.diagnosticPushRegistration), s.diagnosticPresent);
      expect(valueOf(s.diagnosticActivityStartToken), s.diagnosticAbsent);
      expect(valueOf(s.diagnosticLiveActivityPermission), s.diagnosticPresent);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'push rows follow the controller and never show or export a token',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final log = AppDiagnostics();
      addTearDown(log.dispose);
      final platform = _PushPlatform();
      final preferences = Preferences(loadStore: SharedPreferences.getInstance);
      await preferences.initialize();
      final push = PushController(
        platform: platform,
        preferences: preferences,
        accountId: () => 'owner',
        register: (_) async => '11111111-1111-4111-8111-111111111111',
        unregister: () async {},
        computer: () => null,
        apiOrigin: Uri.parse('https://api.example.test'),
      );
      // The provider scope owns and disposes the controller.
      String? shared;
      await pumpDiagnostics(
        tester,
        log,
        overrides: [pushProvider.overrideWith((ref) => push)],
        share: (document, _) async {
          shared = document;
          return DiagnosticShareOutcome.cancelled;
        },
      );
      await tester.pumpAndSettle();
      final group = find.byKey(const Key('diagnostics-push'));
      expect(
        find.descendant(of: group, matching: find.text('No')),
        findsNWidgets(3),
      );

      await tester.runAsync(push.sync);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: group, matching: find.text('Yes')),
        findsNWidgets(3),
      );
      expect(find.textContaining(_PushPlatform.startToken), findsNothing);
      expect(find.textContaining(_PushPlatform.alertToken), findsNothing);
      await tester.tap(find.byKey(const Key('export-diagnostics')));
      await tester.pumpAndSettle();
      expect(shared, isNot(contains(_PushPlatform.startToken)));
      expect(shared, isNot(contains(_PushPlatform.alertToken)));
      expect(shared, isNot(contains(_PushPlatform.reportKey)));
      await tester.pumpWidget(const SizedBox());
    },
  );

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
    'export asks for device rates once and strips the host identifier',
    (tester) async {
      final log = AppDiagnostics()
        ..recordLifecycle(DiagnosticLifecycleState.resumed);
      addTearDown(log.dispose);
      const hostAlias = 'device-00000000-0000-4000-8000-000000000000';
      final rates = HostRateDiagnostic.parse([
        {
          'deviceId': hostAlias,
          'category': 'catalog',
          'requests': 181,
          'rejected': 1,
          'address': 'https://example.invalid',
        },
      ]);
      final pending = Completer<List<HostRateDiagnostic>>();
      var reads = 0;
      String? shared;
      await pumpDiagnostics(
        tester,
        log,
        loadHostRates: () {
          reads++;
          return pending.future;
        },
        share: (document, _) async {
          shared = document;
          return DiagnosticShareOutcome.cancelled;
        },
      );
      await tester.pumpAndSettle();
      expect(reads, 0);
      final export = find.byKey(const Key('export-diagnostics'));
      await tester.tap(export);
      await tester.pump();
      await tester.tap(export);
      expect(reads, 1);
      expect(shared, isNull);
      pending.complete(rates);
      await tester.pumpAndSettle();
      final json = jsonDecode(shared!) as Map;
      expect(json['events'], hasLength(1));
      final entries = json['hostRateDiagnostics'] as List;
      expect(entries.single, {
        'deviceId': matches(RegExp(r'^device-[a-f0-9]{16}$')),
        'category': 'catalog',
        'requests': 181,
        'rejected': 1,
      });
      expect(shared, isNot(contains(hostAlias)));
      expect(shared, isNot(contains('example.invalid')));
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final (failure, status) in [
    (TimeoutException('private text'), null),
    (const ApiException('private text', statusCode: 429), 'rate_limited'),
    (const ApiException('request_budget_paused'), 'budget_paused'),
  ]) {
    testWidgets('host statistics failure $status keeps local diagnostics', (
      tester,
    ) async {
      final log = AppDiagnostics()
        ..recordLifecycle(DiagnosticLifecycleState.resumed);
      addTearDown(log.dispose);
      String? shared;
      await pumpDiagnostics(
        tester,
        log,
        loadHostRates: () async => throw failure,
        share: (document, _) async {
          shared = document;
          return DiagnosticShareOutcome.cancelled;
        },
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('export-diagnostics')));
      await tester.pumpAndSettle();
      final json = jsonDecode(shared!) as Map;
      expect(json['events'], hasLength(1));
      expect(json, isNot(contains('hostRateDiagnostics')));
      expect(json['hostRateDiagnosticsStatus'], status);
      expect(shared, isNot(contains('private text')));
      expect(log.length, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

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

  testWidgets('build hashes and the old default version stay off the screen', (
    tester,
  ) async {
    final log = AppDiagnostics(
      buildInfo: DiagnosticBuildInfo(
        appVersion: '1.0.0',
        buildNumber: '10',
        appSha: 'a' * 40,
        componentSha: 'b' * 64,
      ),
    );
    addTearDown(log.dispose);
    await pumpDiagnostics(tester, log);
    await tester.pumpAndSettle();
    expect(find.textContaining('a' * 7), findsNothing);
    expect(find.textContaining('b' * 16), findsNothing);
    expect(find.textContaining('SHA-256'), findsNothing);
    expect(find.text('1.0.0 (10)'), findsOneWidget);
    // The export keeps both.
    expect(log.exportJson(), contains('a' * 40));
    expect(log.exportJson(), contains('b' * 64));

    final s = lookupAppLocalizations(const Locale('en'));
    final unset = DiagnosticBuildInfo.environment();
    expect(unset.appVersion, isNot('0.2.1'));
    expect(
      appVersionLabel(DiagnosticBuildInfo(appVersion: '', buildNumber: ''), s),
      s.unknown,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('every recent connection error names its kind', (tester) async {
    final log = AppDiagnostics(now: () => DateTime(2026, 11, 24, 8, 42, 9))
      ..recordConnection(
        hostKey: 'synthetic',
        state: DiagnosticConnectionState.disconnected,
        reason: DiagnosticDisconnectReason.fromWire('stream_closed'),
      )
      ..recordConnection(
        hostKey: 'synthetic',
        state: DiagnosticConnectionState.unavailable,
        reason: DiagnosticDisconnectReason.fromWire('stream_connection_failed'),
      )
      ..recordError(
        const ApiException('stream_invalid_event'),
        source: DiagnosticErrorSource.conversation,
      );
    addTearDown(log.dispose);
    await pumpDiagnostics(tester, log);
    await tester.pumpAndSettle();
    final recent = find.byKey(const Key('diagnostics-connection-errors'));
    for (final word in [
      'Connection lost',
      'Connection failed',
      'Invalid data',
    ]) {
      expect(
        find.descendant(of: recent, matching: find.text(word)),
        findsOneWidget,
        reason: word,
      );
    }
    expect(
      find.descendant(of: recent, matching: find.text('Failed')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the latest safe connection codes and times are visible', (
    tester,
  ) async {
    final at = DateTime(2026, 11, 24, 8, 42, 9);
    final log = AppDiagnostics(now: () => at)
      ..recordConnection(
        hostKey: 'private.example',
        state: DiagnosticConnectionState.disconnected,
        reason: DiagnosticDisconnectReason.fromWire('stream_idle_timeout'),
      )
      ..recordError(
        const ApiException('stream_recovery_failed'),
        source: DiagnosticErrorSource.conversation,
      )
      ..recordError(
        const ApiException('private.example?token=secret'),
        source: DiagnosticErrorSource.conversation,
      );
    addTearDown(log.dispose);
    await pumpDiagnostics(tester, log);
    await tester.pumpAndSettle();
    final recent = find.byKey(const Key('diagnostics-connection-errors'));
    expect(recent, findsOneWidget);
    expect(
      find.descendant(
        of: recent,
        matching: find.text('Recent connection errors'),
      ),
      findsOneWidget,
    );
    final newest = find.descendant(
      of: recent,
      matching: find.text('Connection lost'),
    );
    final older = find.descendant(
      of: recent,
      matching: find.text('Request timed out'),
    );
    expect(tester.getTopLeft(newest).dy, lessThan(tester.getTopLeft(older).dy));
    expect(
      find.descendant(
        of: recent,
        matching: find.text('stream_recovery_failed'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: recent, matching: find.text('stream_idle_timeout')),
      findsNothing,
    );
    expect(
      find.descendant(of: recent, matching: find.text('08:42:09')),
      findsNWidgets(2),
    );
    expect(find.textContaining('private.example'), findsNothing);
    expect(find.textContaining('token=secret'), findsNothing);
  });

  testWidgets('connection reason details wrap on a narrow diagnostics page', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final log = AppDiagnostics(now: () => DateTime(2026, 11, 24, 8, 42, 9))
      ..recordStreamDisconnect(
        hostKey: 'synthetic',
        event: const HostEvent(
          type: 'disconnected',
          streamDisconnect: StreamDisconnectDetails(
            reason: 'stream_connection_failed',
            phase: StreamDisconnectPhase.firstFrame,
            wasReady: false,
            httpStatus: 200,
            transportCategory: ConnectionRouteFailureCategory.network,
            retryDelayMs: 2000,
          ),
        ),
      )
      ..recordStreamDisconnect(
        hostKey: 'synthetic',
        event: const HostEvent(
          type: 'disconnected',
          streamDisconnect: StreamDisconnectDetails(
            reason: 'route_changed',
            phase: StreamDisconnectPhase.routeChange,
            wasReady: false,
            retryDelayMs: 0,
          ),
        ),
      );
    addTearDown(log.dispose);
    await pumpDiagnostics(tester, log);
    await tester.pumpAndSettle();
    final recent = find.byKey(const Key('diagnostics-connection-errors'));
    expect(recent, findsOneWidget);
    expect(
      find.descendant(of: recent, matching: find.text('Connection failed')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: recent,
        matching: find.text('stream_connection_failed'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: recent, matching: find.text('route_changed')),
      findsNothing,
    );
    final details = find.text(
      '08:42:09 · Phase firstFrame · Before ready · HTTP 200 · '
      'Transport network · Retry in 2000 ms',
    );
    expect(details, findsOneWidget);
    await tester.ensureVisible(details);
    await tester.pumpAndSettle();
    expect(details.hitTestable(), findsOneWidget);
    expect(tester.widget<Text>(details).maxLines, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'event sample localizes status and time; JSON retains the full export',
    (tester) async {
      final at = DateTime.utc(2026, 10, 18, 7, 5, 9);
      final log = AppDiagnostics(now: () => at)
        ..recordConnection(
          hostKey: 'synthetic-host',
          state: DiagnosticConnectionState.connecting,
        )
        ..recordLifecycle(DiagnosticLifecycleState.resumed)
        ..recordLifecycle(DiagnosticLifecycleState.paused)
        ..recordReceipt(
          hostKey: 'synthetic-host',
          operation: DiagnosticOperation.approve,
          outcome: DiagnosticReceiptOutcome.accepted,
        )
        ..recordConnection(
          hostKey: 'synthetic-host',
          state: DiagnosticConnectionState.disconnected,
          reason: DiagnosticDisconnectReason.idleTimeout,
        )
        ..recordError(
          const ApiException('request_timeout'),
          source: DiagnosticErrorSource.host,
        )
        ..recordConnection(
          hostKey: 'synthetic-host',
          state: DiagnosticConnectionState.resumed,
        );
      addTearDown(log.dispose);
      await pumpDiagnostics(tester, log);
      await tester.pumpAndSettle();
      final local = at.toLocal();
      String two(int value) => value.toString().padLeft(2, '0');
      final recentEvents = find.byKey(const Key('diagnostics-events'));
      await tester.scrollUntilVisible(
        recentEvents,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Recent events · Latest 5 of 7'), findsOneWidget);
      expect(find.text('Connection restored'), findsOneWidget);
      expect(find.text('Offline'), findsOneWidget);
      expect(
        find.descendant(
          of: recentEvents,
          matching: find.text('Request timed out'),
        ),
        findsOneWidget,
      );
      expect(find.text('Error category'), findsNothing);
      expect(find.text('Accepted by computer'), findsOneWidget);
      expect(find.text('Moved to background'), findsOneWidget);
      expect(find.text('Returned to foreground'), findsNothing);
      expect(find.textContaining('idleTimeout'), findsNothing);
      expect(
        find.descendant(
          of: recentEvents,
          matching: find.text(
            '${two(local.hour)}:${two(local.minute)}:${two(local.second)}',
          ),
        ),
        findsNWidgets(5),
      );
      // Pseudonymous ids stay in the export.
      expect(find.textContaining('computer-'), findsNothing);
      await tester.tap(find.byKey(const Key('diagnostics-preview')));
      await tester.pumpAndSettle();
      final document = tester
          .widget<SelectableText>(find.byKey(const Key('diagnostics-json')))
          .data!;
      final preview = (jsonDecode(document) as Map)['events'] as List;
      final exported = (jsonDecode(log.exportJson()) as Map)['events'] as List;
      final previewNumbers = preview.map((row) => (row as Map)['computer']);
      final exportNumbers = exported.map((row) => (row as Map)['computer']);
      expect(preview, hasLength(7));
      expect(previewNumbers.whereType<String>().toSet(), hasLength(1));
      expect(exportNumbers.whereType<String>().toSet(), hasLength(1));
      expect(previewNumbers, isNot(exportNumbers));
      expect(
        preview.map((row) => Map.of(row as Map)..remove('computer')),
        exported.map((row) => Map.of(row as Map)..remove('computer')),
      );
      expect(document, contains('idleTimeout'));
      Navigator.of(
        tester.element(find.byKey(const Key('diagnostics-json'))),
      ).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('diagnostics-clear')));
      await tester.pumpAndSettle();
      expect(log.length, 0);
      expect(
        find.text('No events recorded in this account scope'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<LiquidGlassButton>(
              find.byKey(const Key('diagnostics-clear')),
            )
            .onPressed,
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('export completion shows no SnackBar', (tester) async {
    final log = AppDiagnostics()
      ..recordLifecycle(DiagnosticLifecycleState.resumed);
    addTearDown(log.dispose);
    await pumpDiagnostics(
      tester,
      log,
      share: (_, _) async => DiagnosticShareOutcome.completed,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('export-diagnostics')));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byKey(const Key('diagnostics-export-error')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'export error records only category and displays localized in-place failure with retry',
    (tester) async {
      final log = AppDiagnostics();
      addTearDown(log.dispose);
      var shouldFail = true;
      await pumpDiagnostics(
        tester,
        log,
        share: (_, _) async {
          if (shouldFail) {
            throw PlatformException(
              code: 'secret-token',
              message: '/Users/private',
            );
          }
          return DiagnosticShareOutcome.completed;
        },
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('export-diagnostics')));
      await tester.pumpAndSettle();
      expect(events(log).single['category'], 'platform');
      expect(events(log).single['source'], 'export');
      expect(log.exportJson(), isNot(contains('secret-token')));
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byKey(const Key('diagnostics-export-error')), findsOneWidget);
      expect(find.text('Unable to open sharing. Try again'), findsOneWidget);
      shouldFail = false;
      await tester.tap(find.byKey(const Key('diagnostics-export-retry')));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byKey(const Key('diagnostics-export-error')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

/// Synthetic tokens only.
class _PushPlatform implements PushPlatform {
  static const alertToken = 'a1a1a1a1fixturealert';
  static const startToken = 'b2b2b2b2fixturestart';
  static const reportKey = 'c3c3c3c3fixturereport';

  @override
  Future<PushDeviceState?> state() async => const PushDeviceState(
    permission: 'granted',
    environment: 'development',
    bundleId: 'ai.agentkib.remote.dev',
    reportKey: reportKey,
    alertToken: alertToken,
    activityStartToken: startToken,
    liveActivitiesSupported: true,
    liveActivitiesEnabled: true,
  );
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<void> configureReporter({
    required Uri apiOrigin,
    required String registration,
  }) async {}
  @override
  Future<void> signedOut() async {}
  @override
  Future<void> setVisible({String? device, String? sessionId}) async {}
  @override
  Future<PushOpen?> takeOpen() async => null;
  @override
  Future<PushApprovalAction?> takeApproval() async => null;
  @override
  Future<void> finishApproval(String deliveryId, {required bool open}) async {}
  @override
  Stream<PushEvent> get events => const Stream.empty();
}
