import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/account_screen.dart';
import 'package:agentkib_remote/account/auth_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

const _password = 'isolated native password 902';
final _codes = List.generate(10, (i) => i.toRadixString(16).padLeft(32, '0'));

http.Response _response(Object value) => http.Response(
  jsonEncode(value),
  200,
  headers: {'content-type': 'application/json'},
);

Map<String, Object?> _tokens() => {
  'accessToken': 'a' * 43,
  'refreshToken': 'r' * 43,
  'expiresIn': 600,
  'account': {
    'id': 'native-user',
    'username': 'native_user',
    'deviceCount': 0,
    'deviceLimit': 3,
    'totpEnabled': false,
  },
};

Future<({AccountRepository account, HostRepository host, GoRouter router})>
_mount(
  WidgetTester tester, {
  bool signedIn = false,
  bool paired = false,
  bool rejectLogin = false,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final secrets = MemorySecrets();
  final account = AccountRepository(
    config: AppConfig(
      apiOrigin: Uri.parse('https://api.example.test'),
      accountOrigin: Uri.parse('https://account.example.test'),
      clientId: 'agentkib-remote-ios',
    ),
    store: secrets,
    client: MockClient((request) async {
      return switch (request.url.path) {
        '/v1/auth/native/config' => _response({
          'nativePasswordAuth': true,
          'signup': {'enabled': true, 'requiresCode': false},
        }),
        '/v1/auth/native/login' =>
          rejectLogin
              ? http.Response(
                  jsonEncode({'error': 'invalid_credentials'}),
                  401,
                  headers: {'content-type': 'application/json'},
                )
              : _response(_tokens()),
        '/v1/auth/native/reset' => _response({'ok': true}),
        '/v1/auth/native/signup' => _response({
          ..._tokens(),
          'recoveryCodes': _codes,
        }),
        '/v1/account/devices' => _response({'devices': <Object>[]}),
        _ => throw StateError('Unexpected synthetic request'),
      };
    }),
  );
  if (signedIn) {
    await account.login(username: 'native_user', password: _password);
  }
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) => FakeHostClient(connection),
  );
  if (paired) {
    await host.connect('https://paired.example.test', name: 'Paired computer');
  }
  final preferences = Preferences()
    ..locale = const Locale('en')
    ..reduceTransparency = true
    ..reduceMotion = true;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        accountProvider.overrideWith((_) => account),
        hostProvider.overrideWith((_) => host),
        preferencesProvider.overrideWith((_) => preferences),
        secretStoreProvider.overrideWithValue(secrets),
      ],
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  final router = GoRouter.of(tester.element(find.byType(InboxScreen)));
  return (account: account, host: host, router: router);
}

Finder _key(String key) => find.byKey(ValueKey('auth-$key'));

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(_key(key));
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String key, String value) async {
  await tester.ensureVisible(_key(key));
  await tester.enterText(_key(key), value);
  await tester.pump();
}

Future<void> _openAccountAuth(WidgetTester tester) async {
  await tester.tap(find.text('Account').last);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Sign in / Create account'));
  await tester.pumpAndSettle();
  expect(find.byType(AccountAuthenticationScreen), findsOneWidget);
}

void main() {
  testWidgets('a failed sign-in retains an independent paired directory', (
    tester,
  ) async {
    final app = await _mount(tester, paired: true, rejectLogin: true);
    final generation = app.host.generation, catalog = app.host.catalog;
    final store = app.host.store as MemorySecrets;
    final snapshots = Map.fromEntries(
      store.values.entries.where(
        (entry) => entry.key.startsWith('host.catalog.snapshot.'),
      ),
    );
    expect(snapshots, isNotEmpty);
    await _openAccountAuth(tester);
    await _enter(tester, 'username', 'native_user');
    await _enter(tester, 'password', _password);
    await _tap(tester, 'submit');
    expect(app.account.error, 'invalid_credentials');
    expect(app.account.profile, isNull);
    expect(app.host.generation, generation);
    expect(app.host.current?.name, 'Paired computer');
    expect(app.host.catalog, same(catalog));
    expect(
      Map.fromEntries(
        store.values.entries.where(
          (entry) => entry.key.startsWith('host.catalog.snapshot.'),
        ),
      ),
      snapshots,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a signed-out password reset preserves the paired directory', (
    tester,
  ) async {
    final app = await _mount(tester, paired: true);
    final generation = app.host.generation, catalog = app.host.catalog;
    await app.account.resetPassword(
      username: 'native_user',
      password: _password,
      recoveryCode: _codes.first,
    );
    await tester.pumpAndSettle();
    expect(app.account.profile, isNull);
    expect(app.host.generation, generation);
    expect(app.host.current?.name, 'Paired computer');
    expect(app.host.catalog, same(catalog));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('sign-in from Account returns to Account in the full app', (
    tester,
  ) async {
    final app = await _mount(tester);
    await _openAccountAuth(tester);
    await _enter(tester, 'username', 'native_user');
    await _enter(tester, 'password', _password);
    await _tap(tester, 'submit');
    expect(app.router.routeInformationProvider.value.uri.path, '/account');
    expect(find.byType(AccountAuthenticationScreen), findsNothing);
    expect(find.byType(AccountScreen), findsOneWidget);
    expect(find.text('native_user'), findsOneWidget);
    expect(app.host.generation, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('registration retains recovery codes until confirmation', (
    tester,
  ) async {
    final app = await _mount(tester);
    await _openAccountAuth(tester);
    await _tap(tester, 'mode-signup');
    await _enter(tester, 'username', 'native_user');
    await _enter(tester, 'password', _password);
    await _enter(tester, 'confirm-password', _password);
    await _tap(tester, 'submit');
    await tester.pump(const Duration(seconds: 1));
    expect(app.account.profile?.username, 'native_user');
    expect(_key('recovery-codes'), findsOneWidget);
    expect(app.router.routeInformationProvider.value.uri.path, '/account');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_key('recovery-codes'), findsOneWidget);
    await _tap(tester, 'recovery-confirm');
    await _tap(tester, 'finish');
    expect(find.byType(AccountAuthenticationScreen), findsNothing);
    expect(find.byType(AccountScreen), findsOneWidget);
    expect(app.router.routeInformationProvider.value.uri.path, '/account');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an ended identity still disconnects and returns to Inbox', (
    tester,
  ) async {
    final app = await _mount(tester, signedIn: true);
    await tester.tap(find.text('Account').last);
    await tester.pumpAndSettle();
    app.host.current = const SavedHost(
      address: 'https://synthetic.example.test',
      name: 'Synthetic computer',
    );
    await app.account.forgetLocalLogin();
    await tester.pumpAndSettle();
    expect(app.host.current, isNull);
    expect(app.host.generation, 1);
    expect(app.router.routeInformationProvider.value.uri.path, '/inbox');
    expect(find.byType(InboxScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a queued old-identity redirect cannot override a new login', (
    tester,
  ) async {
    final app = await _mount(tester, signedIn: true);
    await tester.tap(find.text('Account').last);
    await tester.pumpAndSettle();
    await app.account.forgetLocalLogin();
    await app.account.login(username: 'native_user', password: _password);
    await tester.pumpAndSettle();
    expect(app.account.profile?.username, 'native_user');
    expect(app.router.routeInformationProvider.value.uri.path, '/account');
    expect(find.byType(AccountScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
