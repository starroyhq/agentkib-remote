import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/computers_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/computer_row.dart';
import 'package:agentkib_remote/ui/group.dart';
import 'package:agentkib_remote/ui/settings_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

class _TestAccount extends AccountRepository {
  _TestAccount({bool signedIn = false, this.list = const []})
    : super(config: AppConfig.environment(), store: MemorySecrets()) {
    if (signedIn) {
      profile = AccountProfile(
        id: 'acct-1',
        username: 'tester',
        deviceCount: list.length,
        deviceLimit: 5,
        totpEnabled: true,
      );
    }
  }
  final List<AccountDevice> list;
  @override
  Future<List<AccountDevice>> devices() async => list;
}

void main() {
  testWidgets('P1-4 ComputersScreen uses AppGroup, SettingsRow, and ComputerRow with zero legacy ListTiles', (
    tester,
  ) async {
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (conn, _, _) => FakeHostClient(conn),
    );
    await host.connect('https://macbook.example.test', name: 'MacBook Pro');
    host.saved.add(
      const SavedHost(
        address: 'https://office.example.test',
        name: 'Office Mac',
        authorized: true,
      ),
    );
    final account = _TestAccount(
      signedIn: true,
      list: const [
        AccountDevice(
          id: 'd1',
          controlHost: 'studio.remote.agentkib.com',
          online: true,
          revoked: false,
          lastSeenAt: '2026-11-27T01:40:00Z',
          name: 'Mac Studio',
          renamable: true,
        ),
      ],
    );
    final prefs = Preferences()..locale = const Locale('zh');
    final router = GoRouter(
      initialLocation: ComputersScreen.path,
      routes: [
        GoRoute(
          path: ComputersScreen.path,
          builder: (_, _) => const ComputersScreen(),
        ),
        GoRoute(path: '/account/computer', builder: (_, _) => const Scaffold()),
        GoRoute(path: '/inbox', builder: (_, _) => const Scaffold()),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hostProvider.overrideWith((_) => host),
          accountProvider.overrideWith((_) => account),
          preferencesProvider.overrideWith((_) => prefs),
        ],
        child: MaterialApp.router(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(AppGroup), findsNWidgets(3));
    expect(find.byType(ComputerRow), findsNWidgets(3));
    expect(find.text('MacBook Pro'), findsOneWidget);
    expect(find.text('Mac Studio'), findsOneWidget);
    expect(find.text('Office Mac'), findsOneWidget);
  });

  testWidgets('P1-4 ComputersScreen onboarding uses AppGroup + SettingsRow and omits empty refresh button', (
    tester,
  ) async {
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (conn, _, _) => FakeHostClient(conn),
    );
    final account = _TestAccount(signedIn: true, list: const []);
    final prefs = Preferences()..locale = const Locale('zh');
    final router = GoRouter(
      initialLocation: ComputersScreen.path,
      routes: [
        GoRoute(
          path: ComputersScreen.path,
          builder: (_, _) => const ComputersScreen(),
        ),
        GoRoute(path: '/inbox', builder: (_, _) => const Scaffold()),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hostProvider.overrideWith((_) => host),
          accountProvider.overrideWith((_) => account),
          preferencesProvider.overrideWith((_) => prefs),
        ],
        child: MaterialApp.router(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(AppGroup), findsNWidgets(2));
    expect(find.byType(SettingsRow), findsNWidgets(2));
    expect(find.byIcon(Icons.refresh), findsNothing);
  });
}
