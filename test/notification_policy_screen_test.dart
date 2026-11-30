import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/push/notification_policy_screen.dart';
import 'package:agentkib_remote/ui/settings_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _PolicyClient extends FakeHostClient {
  _PolicyClient(
    String address, {
    bool supported = true,
    int? policyVersion,
    this.writable = true,
    bool initialWorkerResults = false,
  }) : _workerResults = initialWorkerResults,
       super(HostRepository.connection(address)) {
    final version = supported ? (policyVersion ?? 1) : null;
    identity = Access.fromJson({
      ...approvedAccess().json,
      'pushPolicyVersion': ?version,
    });
  }

  final bool writable;
  bool quiet = true;
  bool loseResponse = false;
  Object? writeFailure;
  int reads = 0;
  final writes = <JsonMap>[];
  bool _workerResults;
  final _categories = <String, Object?>{
    'approval': true,
    'question': true,
    'completed': false,
    'failed': true,
  };

  @override
  bool get canUpdateNotificationPolicy => writable;

  NotificationPolicy get _policy => NotificationPolicy.fromJson({
    'enabled': true,
    'categories': _categories,
    'onlyAway': true,
    if (quiet) 'quietHours': {'start': '22:00', 'end': '08:00'},
    if (identity?.pushPolicyVersion == 2) 'workerResults': _workerResults,
  });

  @override
  Future<NotificationPolicy> notificationPolicy() async {
    reads++;
    return _policy;
  }

  @override
  Future<NotificationPolicy> updateNotificationPolicy(
    NotificationPolicyPatch patch,
  ) async {
    final body = patch.toJson();
    writes.add(body);
    if (writeFailure case final failure?) {
      throw failure;
    }
    if (body.containsKey('categories')) {
      _categories.addAll(jsonObject(body['categories']));
    }
    if (body['workerResults'] case final bool value) {
      _workerResults = value;
    }
    if (loseResponse) {
      throw const ApiException('connection_failed', controlOutcome: 'unknown');
    }
    return _policy;
  }
}

class _PolicyHosts extends HostRepository {
  _PolicyHosts(this.clients) : super(MemorySecrets()) {
    saved = [
      for (final (address, name, _) in clients)
        SavedHost(address: address, name: name),
    ];
  }

  final List<(String, String, _PolicyClient)> clients;

  @override
  Future<void> connect(String address, {String? name}) async {
    final (_, title, selected) = clients.firstWhere(
      (value) => value.$1 == address,
    );
    current = SavedHost(address: address, name: title);
    client = selected;
    access = selected.accessState;
    generation++;
    notifyListeners();
  }
}

Finder _toggle(String id) => find.descendant(
  of: find.byKey(ValueKey(id)),
  matching: find.byType(LiquidGlassSwitch),
);

Future<void> _open(
  WidgetTester tester,
  _PolicyHosts host, {
  Locale locale = const Locale('en'),
}) async {
  await tester.binding.setSurfaceSize(const Size(402, 950));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await host.connect(host.saved.first.address);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [hostProvider.overrideWith((_) => host)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const NotificationPolicyScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets(
      'quiet hours show no time range while off ($locale)',
      (tester) async {
        const mac = 'https://mac.example.test';
        final client = _PolicyClient(mac)..quiet = false;
        await _open(
          tester,
          _PolicyHosts([(mac, 'Current Mac', client)]),
          locale: locale,
        );
        final s = lookupAppLocalizations(locale);
        expect(find.text(s.notificationPolicyQuietHours), findsOneWidget);
        expect(find.text(s.notificationPolicyQuietRange), findsNothing);
        expect(find.text(s.notificationPolicyQuietStart), findsNothing);
        expect(find.text('—'), findsNothing);
        expect(
          tester
              .widget<LiquidGlassSwitch>(_toggle('host-notifications-quiet'))
              .value,
          isFalse,
        );
      },
    );
  }

  testWidgets(
    'ready, old, and read-only computers have independent policy controls',
    (tester) async {
      const mac = 'https://mac.example.test', old = 'https://old.example.test';
      const read = 'https://read.example.test';
      final writable = _PolicyClient(mac);
      final legacy = _PolicyClient(old, supported: false);
      final readOnly = _PolicyClient(read, writable: false);
      final host = _PolicyHosts([
        (mac, 'Current Mac', writable),
        (old, 'Older Mac', legacy),
        (read, 'Viewer Mac', readOnly),
      ]);
      await _open(tester, host);
      final approval = _toggle('host-notification-approval');
      expect(tester.widget<LiquidGlassSwitch>(approval).value, isTrue);
      expect(tester.widget<LiquidGlassSwitch>(approval).onChanged, isNotNull);
      expect(find.text('22:00'), findsOneWidget);
      expect(find.text('08:00'), findsOneWidget);

      Future<void> select(String address) async {
        final row = find.byKey(ValueKey(('notification-computer', address)));
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pumpAndSettle();
      }

      await select(old);
      expect(legacy.reads, 0);
      expect(tester.widget<LiquidGlassSwitch>(approval).onChanged, isNull);
      await select(read);
      expect(readOnly.reads, 1);
      expect(tester.widget<LiquidGlassSwitch>(approval).value, isTrue);
      expect(tester.widget<LiquidGlassSwitch>(approval).onChanged, isNull);
      expect(writable.writes, isEmpty);
    },
  );

  testWidgets(
    'lost response reads back the same computer without repeating a write',
    (tester) async {
      const mac = 'https://mac.example.test';
      final client = _PolicyClient(mac)..loseResponse = true;
      await _open(tester, _PolicyHosts([(mac, 'Current Mac', client)]));
      final approval = _toggle('host-notification-approval');
      await tester.tap(approval);
      await tester.pumpAndSettle();
      expect(client.writes, [
        {
          'categories': {'approval': false},
        },
      ]);
      expect(client.reads, 2);
      expect(tester.widget<LiquidGlassSwitch>(approval).value, isFalse);
    },
  );

  testWidgets(
    'v2 host shows Worker results toggle with default off, round-trip patch, no subtitle, and hides on v1/legacy hosts',
    (tester) async {
      const v2 = 'https://v2.example.test',
          v1 = 'https://v1.example.test',
          old = 'https://old.example.test',
          ro = 'https://ro.example.test';
      final clientV2 = _PolicyClient(v2, policyVersion: 2);
      final clientV1 = _PolicyClient(v1, policyVersion: 1);
      final clientOld = _PolicyClient(old, supported: false);
      final clientRo = _PolicyClient(
        ro,
        policyVersion: 2,
        writable: false,
        initialWorkerResults: true,
      );
      final host = _PolicyHosts([
        (v2, 'New Mac', clientV2),
        (v1, 'V1 Mac', clientV1),
        (old, 'Old Mac', clientOld),
        (ro, 'Viewer V2 Mac', clientRo),
      ]);
      await _open(tester, host, locale: const Locale('zh'));

      final workerRowFinder = find.byKey(
        const ValueKey('host-notification-worker-results'),
      );
      expect(workerRowFinder, findsOneWidget);
      final workerRow = tester.widget<SettingsRow>(workerRowFinder);
      expect(workerRow.label, 'Worker 的结果');
      expect(workerRow.subtitle, isNull);
      final workerSwitch = _toggle('host-notification-worker-results');
      expect(tester.widget<LiquidGlassSwitch>(workerSwitch).value, isFalse);
      expect(tester.widget<LiquidGlassSwitch>(workerSwitch).onChanged, isNotNull);

      // Placed near completed / failed rows.
      expect(
        tester.getTopLeft(workerRowFinder).dy,
        greaterThan(
          tester.getTopLeft(find.byKey(const ValueKey('host-notification-failed'))).dy,
        ),
      );

      // Toggle ON -> sends only workerResults: true, updates immediately.
      await tester.tap(workerSwitch);
      await tester.pumpAndSettle();
      expect(clientV2.writes, [
        {'workerResults': true},
      ]);
      expect(tester.widget<LiquidGlassSwitch>(workerSwitch).value, isTrue);

      // Toggle OFF -> sends only workerResults: false.
      await tester.tap(workerSwitch);
      await tester.pumpAndSettle();
      expect(clientV2.writes, [
        {'workerResults': true},
        {'workerResults': false},
      ]);
      expect(tester.widget<LiquidGlassSwitch>(workerSwitch).value, isFalse);

      Future<void> select(String address) async {
        final row = find.byKey(ValueKey(('notification-computer', address)));
        await tester.ensureVisible(row);
        await tester.tap(row);
        await tester.pumpAndSettle();
      }

      // v1 host keeps existing controls and omits Worker results.
      await select(v1);
      expect(workerRowFinder, findsNothing);
      expect(
        tester.widget<LiquidGlassSwitch>(_toggle('host-notification-failed')).onChanged,
        isNotNull,
      );

      // Legacy host omits Worker results and stays unavailable.
      await select(old);
      expect(workerRowFinder, findsNothing);
      expect(clientOld.reads, 0);

      // Read-only v2 host shows Worker results disabled with host value.
      await select(ro);
      expect(workerRowFinder, findsOneWidget);
      expect(tester.widget<LiquidGlassSwitch>(workerSwitch).value, isTrue);
      expect(tester.widget<LiquidGlassSwitch>(workerSwitch).onChanged, isNull);
    },
  );

  testWidgets('save failure on Worker results keeps previous state and surfaces error', (
    tester,
  ) async {
    const v2 = 'https://v2.example.test';
    final client = _PolicyClient(v2, policyVersion: 2)
      ..writeFailure = const ApiException('network_failed');
    await _open(tester, _PolicyHosts([(v2, 'New Mac', client)]));
    final workerSwitch = _toggle('host-notification-worker-results');
    expect(tester.widget<LiquidGlassSwitch>(workerSwitch).value, isFalse);

    await tester.tap(workerSwitch);
    await tester.pumpAndSettle();
    expect(client.writes, [
      {'workerResults': true},
    ]);
    expect(tester.widget<LiquidGlassSwitch>(workerSwitch).value, isFalse);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
  });
}
