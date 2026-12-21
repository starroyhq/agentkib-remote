import 'dart:convert';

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
import 'package:agentkib_remote/ui/chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

class _Account extends AccountRepository {
  _Account([this.computers = const []])
    : super(config: AppConfig.environment(), store: MemorySecrets());
  final List<AccountDevice> computers;
  @override
  Future<List<AccountDevice>> devices() async => computers;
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
  AccountRepository? accountRepository,
  String address = 'https://synthetic.example.test',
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
    await host.connect(address, name: 'Studio');
  }
  final account = accountRepository ?? _Account();
  if (signedIn && account.profile == null) {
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
  testWidgets('connecting from Me keeps the cloud name out of local storage', (
    tester,
  ) async {
    const id = '0123456789abcdef0123456789abcdef';
    const domain = '$id.control.remote.agentkib.com';
    final account = _Account([
      AccountDevice.fromJson({
        'deviceId': id,
        'controlHost': domain,
        'name': 'Account Studio',
        'online': true,
      }),
    ]);
    final mounted = await _mount(
      tester,
      connected: false,
      accountRepository: account,
    );
    await tester.tap(find.text('Account Studio'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(mounted.host.current!.address, 'https://$domain');
    expect(mounted.host.current!.name, domain);
    expect(mounted.host.saved.single.name, domain);
    expect(tester.takeException(), isNull);
  });

  testWidgets('paired cloud computer can be renamed from Me and details', (
    tester,
  ) async {
    const id = '0123456789abcdef0123456789abcdef';
    const address = 'https://$id.control.remote.agentkib.com';
    var cloudName = 'Cloud Studio', patches = 0;
    var loseNextPatch = false;
    final account = AccountRepository(
      config: AppConfig.environment(),
      store: MemorySecrets(),
      client: MockClient((request) async {
        final descriptor = {
          'deviceId': id,
          'controlHost': '$id.control.remote.agentkib.com',
          'name': cloudName,
          'online': true,
        };
        Object value;
        if (request.url.path == '/v1/auth/native/login') {
          value = {
            'accessToken': 'a' * 43,
            'refreshToken': 'r' * 43,
            'expiresIn': 600,
            'account': {
              'id': 'synthetic',
              'username': 'tester',
              'deviceCount': 1,
              'deviceLimit': 3,
              'totpEnabled': false,
            },
          };
        } else if (request.method == 'PATCH') {
          patches++;
          cloudName = '${(jsonDecode(request.body) as Map)['name']} (2)';
          if (loseNextPatch) {
            loseNextPatch = false;
            throw http.ClientException('Synthetic lost rename response');
          }
          value = {...descriptor, 'name': cloudName};
        } else if (request.url.path == '/v1/account') {
          value = {
            'id': 'synthetic',
            'username': 'tester',
            'deviceCount': 1,
            'deviceLimit': 3,
            'totpEnabled': false,
          };
        } else {
          value = {
            'devices': [descriptor],
          };
        }
        return http.Response(
          jsonEncode(value),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    await account.login(username: 'tester', password: 'Synthetic phrase 749!');
    final mounted = await _mount(
      tester,
      accountRepository: account,
      address: address,
    );
    expect(find.text('Cloud Studio'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('rename-computer-$id')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Work');
    await tester.tap(find.text('Confirm').last);
    await tester.pumpAndSettle();
    expect(find.text('Work (2)'), findsOneWidget);
    expect(mounted.host.current!.name, 'Studio');
    expect(mounted.host.saved.single.name, 'Studio');
    loseNextPatch = true;
    await tester.tap(find.byKey(const ValueKey('rename-computer-$id')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Unconfirmed');
    await tester.tap(find.text('Confirm').last);
    await tester.pumpAndSettle();
    expect(account.uncertain, isTrue);
    await account.devices();
    await tester.pumpAndSettle();
    expect(find.text('Unconfirmed (2)'), findsOneWidget);
    expect(account.uncertain, isTrue);
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('rename-computer-$id')))
          .onPressed,
      isNull,
    );
    await tester.drag(find.byType(ListView).first, const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(account.uncertain, isFalse);
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('rename-computer-$id')))
          .onPressed,
      isNotNull,
    );
    expect(patches, 2);
    loseNextPatch = true;
    await tester.tap(find.byKey(const ValueKey('rename-computer-$id')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Read back');
    await tester.tap(find.text('Confirm').last);
    await tester.pumpAndSettle();
    expect(account.uncertain, isTrue);
    await tester.tap(find.byKey(const ValueKey('error-refresh')).first);
    await tester.pumpAndSettle();
    expect(account.uncertain, isFalse);
    expect(find.text('Read back (2)'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('rename-computer-$id')))
          .onPressed,
      isNotNull,
    );
    expect(patches, 3);
    await tester.tap(find.byKey(const ValueKey('account-current-computer')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Computer name'));
    await tester.tap(find.text('Computer name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Desk');
    await tester.tap(find.text('Confirm').last);
    await tester.pumpAndSettle();
    expect(find.text('Desk (2)'), findsWidgets);
    expect(patches, 4);
    await account.forgetLocalLogin();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Account').last);
    await tester.pumpAndSettle();
    expect(find.text('Desk (2)'), findsNothing);
    expect(find.text('Studio'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Me opens separate account and settings pages', (tester) async {
    await _mount(tester);
    final profile = find.byKey(const ValueKey('account-profile'));
    expect(find.text('tester'), findsOneWidget);
    expect(find.text('Studio'), findsOneWidget);
    expect(find.text('Online · Current'), findsOneWidget);
    expect(find.byKey(const ValueKey('account-security')), findsNothing);
    expect(find.byKey(const ValueKey('account-appearance')), findsNothing);

    await tester.tap(profile);
    await tester.pumpAndSettle();
    expect(find.byType(AccountDetailScreen), findsOneWidget);
    expect(find.text('Two-step verification on'), findsOneWidget);
    expect(find.byKey(const ValueKey('account-logout')), findsOneWidget);
    expect(find.text('Studio'), findsNothing);

    await Navigator.of(
      tester.element(find.byType(AccountDetailScreen)),
    ).maybePop();
    await tester.pumpAndSettle();
    final settings = find.byKey(const ValueKey('account-settings'));
    await _scrollTo(tester, settings, AccountScreen);
    await tester.tap(settings);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('account-appearance')), findsOneWidget);
    expect(find.byKey(const ValueKey('account-security')), findsNothing);
    final about = find.byKey(const ValueKey('account-about'));
    await _scrollTo(tester, about, SettingsScreen);
    await tester.tap(about);
    await tester.pumpAndSettle();
    expect(find.byType(AboutScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signed out Me can open the privacy policy in settings', (
    tester,
  ) async {
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    final launched = <String>[];
    messenger.setMockMethodCallHandler(launcher, (call) async {
      if (call.method != 'launch') return false;
      launched.add(call.arguments['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    await _mount(tester, signedIn: false, connected: false);
    expect(find.text('Not signed in'), findsOneWidget);
    expect(find.text('Sign in / Create account'), findsOneWidget);
    expect(find.byKey(const ValueKey('account-no-computer')), findsOneWidget);
    expect(find.byKey(const ValueKey('account-profile')), findsNothing);
    final settings = find.byKey(const ValueKey('account-settings'));
    await _scrollTo(tester, settings, AccountScreen);
    await tester.tap(settings);
    await tester.pumpAndSettle();
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.byKey(const ValueKey('account-logout')), findsNothing);
    final privacyPolicy = find.byKey(const ValueKey('account-privacy-policy'));
    await _scrollTo(tester, privacyPolicy, SettingsScreen);
    expect(find.text('Privacy policy'), findsOneWidget);
    await tester.tap(privacyPolicy);
    await tester.pumpAndSettle();
    expect(launched, ['https://agentkib.com/privacy']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('account page clears previous details when the account changes', (
    tester,
  ) async {
    final account = _Account();
    await _mount(tester, accountRepository: account);
    await tester.tap(find.byKey(const ValueKey('account-profile')));
    await tester.pumpAndSettle();
    expect(find.text('tester'), findsOneWidget);
    await account.forgetLocalLogin();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-security')), findsNothing);
    expect(find.byKey(const ValueKey('account-logout')), findsNothing);
    expect(find.text('tester'), findsNothing);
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
    // The name heads the page once; the header does not repeat it.
    expect(
      find.descendant(
        of: find.byType(AppPageHeader),
        matching: find.textContaining('Studio'),
      ),
      findsNothing,
    );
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
    expect(find.text('Approvals can only be allowed once'), findsNothing);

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

  for (final (page, widget, entry) in [
    ('me', AccountScreen, null),
    ('details', ComputerDetailsScreen, 'account-current-computer'),
    ('account', AccountDetailScreen, 'account-profile'),
    ('settings', SettingsScreen, 'account-settings'),
  ]) {
    testWidgets('$page fits a narrow screen with large text', (tester) async {
      await _mount(tester, size: const Size(320, 720), scale: 1.8);
      if (entry != null) {
        final row = find.byKey(ValueKey(entry));
        await _scrollTo(tester, row, AccountScreen);
        await tester.tap(row);
        await tester.pumpAndSettle();
      }
      final scrollable = find
          .descendant(
            of: find.byType(widget),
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
    final settings = find.byKey(const ValueKey('account-settings'));
    await _scrollTo(tester, settings, AccountScreen);
    await tester.tap(settings);
    await tester.pumpAndSettle();
    final control = find.byKey(const ValueKey('account-appearance'));
    await _scrollTo(tester, control, SettingsScreen);
    tester.widget<LiquidGlassSegmentedControl<ThemeMode>>(control).onChanged!(
      ThemeMode.dark,
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(SettingsScreen));
    expect(Theme.of(context).brightness, Brightness.dark);
    expect(tester.takeException(), isNull);
  });
}
