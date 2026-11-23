import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/account_scope.dart';
import 'package:agentkib_remote/account/account_screen.dart';
import 'package:agentkib_remote/account/account_strings.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/fakes.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

class _Account extends AccountRepository {
  _Account()
    : super(
        config: AppConfig(
          apiOrigin: Uri.https('api.example.test'),
          accountOrigin: Uri.https('account.example.test'),
          clientId: 'agentkib-remote-ios',
        ),
        store: MemorySecrets(),
      ) {
    change('account_a');
  }
  int identity = 0, reauthCalls = 0;
  Future<List<Json>>? list;
  @override
  int get identityGeneration => identity;
  void change(String? id) {
    ++identity;
    profile = id == null
        ? null
        : AccountProfile(
            id: id,
            username: id,
            deviceCount: 0,
            deviceLimit: 3,
            totpEnabled: false,
          );
    notifyListeners();
  }

  @override
  Future<List<Json>> sessions() async =>
      list ??
      [
        {
          'id': 'session-a',
          'kind': 'mobile',
          'clientId': 'agentkib-remote-ios-dev',
          'createdAt': 1000,
          'expiresAt': 2000,
          'current': true,
        },
      ];
  @override
  Future<bool> reauthenticate({
    required String password,
    String? totp,
    String? recoveryCode,
  }) async {
    ++reauthCalls;
    return true;
  }
}

class _AsyncHost extends FakeHostClient {
  _AsyncHost(super.connection);
  int accessReads = 0;
  Completer<Access>? accessRead;
  Completer<void>? drain;
  Completer<Access>? cancellation;
  @override
  Future<Access> access() async {
    ++accessReads;
    return accessRead?.future ?? identity!;
  }

  @override
  Future<void> closeAndWait() async {
    close();
    await drain?.future;
    await super.closeAndWait();
  }

  @override
  Future<Access> cancelPairing() async => cancellation!.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'late preferences initialization never overwrites a new selection',
    () async {
      SharedPreferences.setMockInitialValues({
        'theme': 'light',
        'language': 'ja',
      });
      final store = await SharedPreferences.getInstance(),
          load = Completer<SharedPreferences>();
      final prefs = Preferences(loadStore: () => load.future);
      final initialization = prefs.initialize();
      final update = prefs.update(theme: ThemeMode.dark, language: 'zh-Hant');
      expect(prefs.theme, ThemeMode.dark);
      load.complete(store);
      await initialization;
      await update;
      expect(prefs.theme, ThemeMode.dark);
      expect(prefs.locale?.toLanguageTag(), 'zh-Hant');
      expect(store.getString('theme'), 'dark');
      prefs.dispose();
    },
  );
  test(
    'preferences initialization and persistence may finish after disposal',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance(),
          load = Completer<SharedPreferences>();
      final prefs = Preferences(loadStore: () => load.future);
      var notifications = 0;
      prefs.addListener(() => notifications++);
      final initialization = prefs.initialize(),
          update = prefs.update(sendWhileRunning: 'queue');
      prefs.dispose();
      load.complete(store);
      await initialization;
      await update;
      expect(notifications, 1);
      expect(store.getString('sendWhileRunning'), 'queue');
    },
  );
  test('host refresh shares one in-flight access read', () async {
    late _AsyncHost client;
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = _AsyncHost(connection),
    );
    await host.connect('https://one.example.test');
    client.accessRead = Completer<Access>();
    final first = host.refresh(), second = host.refresh();
    expect(client.accessReads, 1);
    client.accessRead!.complete(approvedAccess());
    await Future.wait([first, second]);
    expect(host.catalog, isNotNull);
    host.dispose();
  });
  test('rapid reconnects all wait for retired host storage to drain', () async {
    final clients = <_AsyncHost>[];
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        final client = _AsyncHost(connection);
        clients.add(client);
        return client;
      },
    );
    await host.connect('https://one.example.test');
    clients.single.drain = Completer<void>();
    final second = host.connect('https://two.example.test');
    final third = host.connect('https://three.example.test');
    expect(clients, hasLength(1));
    expect(host.access, isNull);
    clients.first.drain!.complete();
    await Future.wait([second, third]);
    expect(clients, hasLength(2));
    expect(host.current?.address, 'https://three.example.test');
    host.dispose();
  });
  test(
    'cancelled pairing cannot be revived by a late approved access read',
    () async {
      late _AsyncHost client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) {
          client = _AsyncHost(connection)
            ..identity = Access.fromJson({'status': 'pending'});
          return client;
        },
      );
      await host.connect('https://one.example.test');
      client.accessRead = Completer<Access>();
      client.cancellation = Completer<Access>();
      final poll = host.refresh();
      final cancellation = host.cancelPairing();
      client.accessRead!.complete(approvedAccess());
      await poll;
      expect(host.access?.status, 'pending');
      expect(host.catalog, isNull);
      client.cancellation!.complete(Access.fromJson({'status': 'unpaired'}));
      await cancellation;
      expect(host.client, isNull);
      expect(host.access, isNull);
      expect(host.saved, isEmpty);
      host.dispose();
    },
  );
  test(
    'late same-host logout does not remove the new saved authorization',
    () async {
      final clients = <_AsyncHost>[];
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) {
          final client = _AsyncHost(connection);
          clients.add(client);
          return client;
        },
      );
      await host.connect('https://one.example.test');
      final reply = Completer<void>();
      clients.first.onLogout = () => reply.future;
      final logout = host.endAccess();
      await host.connect('https://one.example.test');
      reply.complete();
      await logout;
      expect(host.saved.single.address, 'https://one.example.test');
      expect(host.access?.approved, isTrue);
      host.dispose();
    },
  );
  test('account identity is invalid after same-account re-login', () {
    final account = _Account();
    final own = AccountIdentity(account);
    expect(own.valid, isTrue);
    account.change('account_a');
    expect(own.valid, isFalse);
    expect(() => own.check(), throwsA(isA<AccountException>()));
    account.dispose();
  });
  test(
    'session and audit labels match the backend values in every app locale',
    () {
      for (final locale in [
        const Locale('en'),
        const Locale('zh'),
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        const Locale('ja'),
      ]) {
        final s = lookupAppLocalizations(locale);
        expect(
          s.sessionClient({
            'kind': 'mobile',
            'clientId': 'agentkib-remote-android-dev',
          }),
          contains('Android'),
        );
        expect(s.accountEvent('device_revoked'), isNot('event_device_revoked'));
        expect(s.accountEvent('future-type'), s.unknown);
      }
    },
  );
  testWidgets(
    'account session snapshots disappear immediately when identity changes',
    (tester) async {
      final account = _Account()
        ..list = Future.value([
          {
            'id': 'session-a',
            'kind': 'mobile',
            'clientId': 'agentkib-remote-ios-dev',
            'createdAt': 1000,
            'expiresAt': 2000,
            'current': true,
          },
          {
            'id': 'session-b',
            'kind': 'web',
            'createdAt': 1000,
            'expiresAt': 2000,
            'current': false,
          },
        ]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [accountProvider.overrideWith((ref) => account)],
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: AccountListScreen(sessions: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('iOS app'), findsOneWidget);
      expect(find.text('Current'), findsOneWidget);
      // This device's own session cannot revoke itself here.
      expect(
        find.byKey(const ValueKey('session-revoke-session-a')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('session-revoke-session-b')),
        findsOneWidget,
      );
      account.change('account_b');
      await tester.pump();
      expect(find.text('iOS app'), findsNothing);
      expect(find.text('Please sign in again'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('session-revoke-session-b')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('sensitive dialog content is removed on account invalidation', (
    tester,
  ) async {
    final account = _Account();
    final identity = AccountIdentity(account);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => accountInputDialog(
                context,
                identity,
                'Set up',
                const [InputField('code', 'Code')],
                message: 'synthetic-setup-key',
              ),
              child: const Text('Show'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();
    expect(find.text('synthetic-setup-key'), findsOneWidget);
    account.change(null);
    await tester.pumpAndSettle();
    expect(find.text('synthetic-setup-key'), findsNothing);
    expect(find.text('Please sign in again'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    account.dispose();
  });
}
