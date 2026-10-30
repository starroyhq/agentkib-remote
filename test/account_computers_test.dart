import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/about_screen.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/account_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/computer_details_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _Account extends AccountRepository {
  _Account() : super(config: AppConfig.environment(), store: MemorySecrets());
  @override
  Future<List<AccountDevice>> devices() async => [];
}

class _Client extends FakeHostClient {
  _Client(super.connection);
  int logouts = 0;
  @override
  Future<void> logout() async {
    logouts++;
    await super.logout();
  }
}

Future<({HostRepository host, _Client? client})> _mount(
  WidgetTester tester, {
  bool signedIn = true,
  bool connected = true,
  Access? access,
  double scale = 1,
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final secrets = MemorySecrets();
  _Client? client;
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) {
      final next = _Client(connection);
      if (access != null) next.identity = access;
      return client = next;
    },
  );
  if (connected) {
    await host.connect('https://synthetic.example.test', name: 'Studio');
  }
  final account = _Account();
  if (signedIn) {
    account.profile = const AccountProfile(
      id: 'synthetic',
      username: 'tester',
      deviceCount: 1,
      deviceLimit: 5,
      totpEnabled: true,
    );
  }
  final preferences = Preferences()
    ..locale = const Locale('en')
    ..reduceTransparency = true
    ..reduceMotion = true;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        accountProvider.overrideWith((_) => account),
        preferencesProvider.overrideWith((_) => preferences),
        hostProvider.overrideWith((_) => host),
      ],
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Account').last);
  await tester.pumpAndSettle();
  expect(find.byType(AccountScreen), findsOneWidget);
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  return (host: host, client: client);
}

Future<void> _scrollTo(WidgetTester tester, Finder target, Type page) async {
  await tester.scrollUntilVisible(
    target,
    200,
    scrollable: find
        .descendant(of: find.byType(page), matching: find.byType(Scrollable))
        .first,
  );
  // Built within the cache extent is not yet on screen.
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Me groups the account, computers, preferences and support', (
    tester,
  ) async {
    await _mount(tester);
    expect(find.text('tester'), findsOneWidget);
    expect(find.text('AgentKib account · Signed in'), findsOneWidget);
    expect(find.text('1 / 5'), findsOneWidget);
    expect(find.text('Studio'), findsOneWidget);
    expect(find.text('Online · Current'), findsOneWidget);
    expect(find.text('Two-step verification on'), findsOneWidget);
    for (final header in ['Preferences', 'Support']) {
      await _scrollTo(tester, find.text(header), AccountScreen);
    }
    await _scrollTo(
      tester,
      find.byKey(const ValueKey('account-about')),
      AccountScreen,
    );
    await tester.tap(find.byKey(const ValueKey('account-about')));
    await tester.pumpAndSettle();
    expect(find.byType(AboutScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signed out, Me offers sign-in and keeps preferences', (
    tester,
  ) async {
    await _mount(tester, signedIn: false, connected: false);
    expect(find.text('Not signed in'), findsOneWidget);
    expect(find.text('Sign in / Create account'), findsOneWidget);
    expect(find.byKey(const ValueKey('account-no-computer')), findsOneWidget);
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.byKey(const ValueKey('account-logout')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('computer details list permissions from the computer', (
    tester,
  ) async {
    final access = Access.fromJson({
      ...approvedAccess().json,
      'device': {
        'id': 'phone',
        'name': 'Test phone',
        'send': true,
        'approve': true,
        'files': true,
        'attachments': false,
        'manage': false,
        'extendedApproval': false,
      },
    });
    final mounted = await _mount(tester, access: access);
    await tester.tap(find.byKey(const ValueKey('account-current-computer')));
    await tester.pumpAndSettle();
    expect(find.byType(ComputerDetailsScreen), findsOneWidget);
    expect(find.text('Computer details'), findsOneWidget);
    expect(find.text('https://synthetic.example.test'), findsOneWidget);
    expect(find.text('Test phone'), findsOneWidget);
    final semantics = tester.ensureSemantics();
    expect(
      find.bySemanticsLabel('View conversations, Allowed'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Attachments, Not allowed'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Wider approvals, Not allowed'),
      findsOneWidget,
    );
    semantics.dispose();
    expect(find.text('Approvals can only be allowed once'), findsOneWidget);

    // Ending access is apart, confirmed and logs this device out.
    await _scrollTo(
      tester,
      find.byKey(const ValueKey('computer-end-access')),
      ComputerDetailsScreen,
    );
    await tester.tap(find.byKey(const ValueKey('computer-end-access')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(mounted.client!.logouts, 1);
    expect(mounted.host.current, isNull);
    expect(find.byType(ComputerDetailsScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disconnecting keeps the pairing to reconnect later', (
    tester,
  ) async {
    final mounted = await _mount(tester);
    await tester.tap(find.byKey(const ValueKey('account-current-computer')));
    await tester.pumpAndSettle();
    await _scrollTo(
      tester,
      find.byKey(const ValueKey('computer-disconnect')),
      ComputerDetailsScreen,
    );
    await tester.tap(find.byKey(const ValueKey('computer-disconnect')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(mounted.host.current, isNull);
    expect(mounted.client!.logouts, 0);
    expect(mounted.host.saved.map((v) => v.name), ['Studio']);
    expect(tester.takeException(), isNull);
  });

  for (final page in ['me', 'details']) {
    testWidgets('$page fits a narrow screen with large text', (tester) async {
      await _mount(tester, size: const Size(320, 720), scale: 1.8);
      if (page == 'details') {
        final row = find.byKey(const ValueKey('account-current-computer'));
        await _scrollTo(tester, row, AccountScreen);
        await tester.tap(row);
        await tester.pumpAndSettle();
      }
      final scrollable = find
          .descendant(
            of: find.byType(
              page == 'me' ? AccountScreen : ComputerDetailsScreen,
            ),
            matching: find.byType(Scrollable),
          )
          .first;
      for (var i = 0; i < 6; i++) {
        await tester.drag(scrollable, const Offset(0, -400));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('the appearance segments change the theme', (tester) async {
    await _mount(tester);
    final control = find.byKey(const ValueKey('account-appearance'));
    await _scrollTo(tester, control, AccountScreen);
    tester.widget<LiquidGlassSegmentedControl<ThemeMode>>(control).onChanged!(
      ThemeMode.dark,
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(AccountScreen));
    expect(Theme.of(context).brightness, Brightness.dark);
    expect(tester.takeException(), isNull);
  });
}
