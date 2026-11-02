import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/auth_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/fakes.dart';

Finder field(String name) => find.byKey(ValueKey('auth-$name'));

Future<void> enter(WidgetTester tester, String name, String value) async {
  await tester.ensureVisible(field(name));
  await tester.enterText(field(name), value);
  await tester.pumpAndSettle();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'native account route, keyboard, themes and signup confirmation',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final secrets = MemorySecrets();
      final preferences = Preferences()..locale = const Locale('en');
      final hosts = HostRepository(secrets);
      var signupCount = 0;
      final requests = <http.Request>[];
      final repository = AccountRepository(
        config: AppConfig(
          apiOrigin: Uri.https('api.example.test'),
          accountOrigin: Uri.https('account.example.test'),
          clientId: 'agentkib-remote-ios-dev',
          development: true,
        ),
        store: secrets,
        client: MockClient((request) async {
          requests.add(request);
          Object data;
          if (request.url.path.endsWith('/config')) {
            data = {
              'nativePasswordAuth': true,
              'signup': {'enabled': true, 'requiresCode': false},
            };
          } else if (request.url.path.endsWith('/signup')) {
            signupCount++;
            data = {
              'accessToken': 'a' * 43,
              'refreshToken': 'r' * 43,
              'expiresIn': 600,
              'account': {
                'id': 'device-account',
                'username': 'device_test',
                'deviceCount': 0,
                'deviceLimit': 3,
                'totpEnabled': false,
              },
              'recoveryCodes': List.generate(
                10,
                (i) => i.toRadixString(16).padLeft(32, '0'),
              ),
            };
          } else if (request.url.path.endsWith('/devices')) {
            data = {'devices': <Object>[]};
          } else {
            throw StateError('Unexpected synthetic account request');
          }
          return http.Response(jsonEncode(data), 200);
        }),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            secretStoreProvider.overrideWithValue(secrets),
            accountProvider.overrideWith((ref) => repository),
            hostProvider.overrideWith((ref) => hosts),
            preferencesProvider.overrideWith((ref) => preferences),
          ],
          child: const AgentKibApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('onboarding-login')));
      await tester.pumpAndSettle();
      expect(find.byType(AccountAuthenticationScreen), findsOneWidget);
      for (
        var attempt = 0;
        attempt < 50 && field('username').evaluate().isEmpty;
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        field('username'),
        findsOneWidget,
        reason: 'Native auth config must load before entering credentials',
      );
      await enter(tester, 'username', 'device_test');
      await enter(tester, 'password', 'Synthetic device input 823!');
      await preferences.update(theme: ThemeMode.dark);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextFormField>(field('password'))
            .controller!
            .text
            .isNotEmpty,
        true,
      );
      await preferences.update(theme: ThemeMode.light);
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.ensureVisible(field('mode-signup'));
      await tester.tap(field('mode-signup'));
      await tester.pumpAndSettle();
      await enter(tester, 'password', 'Synthetic device input 823!');
      await enter(tester, 'confirm-password', 'Synthetic device input 823!');
      expect(field('signup-code'), findsNothing);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.ensureVisible(field('submit'));
      // UIKit hit testing needs a real device/XCTest input. Invoke the public
      // action here; this suite validates platform composition and route state.
      tester.widget<LiquidGlassButton>(field('submit')).onPressed!();
      await tester.pumpAndSettle();
      expect(signupCount, 1);
      expect(requests.every((r) => r.url.host == 'api.example.test'), true);
      final signup = requests.singleWhere(
        (r) => r.url.path.endsWith('/signup'),
      );
      final input = jsonDecode(signup.body) as Map;
      expect(input['username'], 'device_test');
      expect(input.containsKey('totp'), false);
      expect(input.containsKey('signupCode'), false);
      expect(field('recovery-codes'), findsOneWidget);
      // The codes sheet covers the form, whose secrets are already wiped.
      expect(
        tester.widget<TextFormField>(field('password')).controller!.text,
        isEmpty,
      );
      expect(
        tester.widget<LiquidGlassButton>(field('finish')).onPressed,
        isNull,
      );
      await tester.ensureVisible(field('recovery-confirm'));
      await tester.tap(field('recovery-confirm'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(field('finish'));
      tester.widget<LiquidGlassButton>(field('finish')).onPressed!();
      await tester.pumpAndSettle();
      expect(find.byType(AccountAuthenticationScreen), findsNothing);
      expect(signupCount, 1);
      expect(repository.profile?.username, 'device_test');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
