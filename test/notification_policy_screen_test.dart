import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/push/notification_policy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _PolicyClient extends FakeHostClient {
  _PolicyClient(String address, {bool supported = true, this.writable = true})
    : super(HostRepository.connection(address)) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      if (supported) 'pushPolicyVersion': 1,
    });
  }

  final bool writable;
  bool loseResponse = false;
  int reads = 0;
  final writes = <JsonMap>[];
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
    'quietHours': {'start': '22:00', 'end': '08:00'},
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
    _categories.addAll(jsonObject(body['categories']));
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

Future<void> _open(WidgetTester tester, _PolicyHosts host) async {
  await tester.binding.setSurfaceSize(const Size(402, 950));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await host.connect(host.saved.first.address);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [hostProvider.overrideWith((_) => host)],
      child: const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: NotificationPolicyScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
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
}
