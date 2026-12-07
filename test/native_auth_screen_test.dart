import 'package:agentkib_remote/ui/solid_surface.dart';
import 'dart:async';
import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/auth_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/form_fields.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';
import 'support/glass_back.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

const _password = 'isolated native password 902';
final _codes = List.generate(10, (i) => i.toRadixString(16).padLeft(32, '0'));
final _config = AppConfig(
  apiOrigin: Uri.parse('https://api.example.test'),
  accountOrigin: Uri.parse('https://account.example.test'),
  clientId: 'agentkib-remote-ios',
);

http.Response _response(Object value, [int status = 200]) => http.Response(
  jsonEncode(value),
  status,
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

/// What the last sign-in returned: true when the person chose to scan.
bool? _signInResult;

Future<AccountRepository> _mount(
  WidgetTester tester, {
  FutureOr<http.Response> Function(http.Request)? handler,
  NativeAuthConfig policy = const NativeAuthConfig(signupEnabled: true),
  bool legacyRequiresCode = false,
  Object? configError,
  Locale locale = const Locale('en'),
  ThemeMode theme = ThemeMode.light,
}) async {
  final repository = AccountRepository(
    config: _config,
    store: MemorySecrets(),
    client: MockClient((request) async {
      if (request.url.path.endsWith('/config')) {
        if (configError != null) return _response({'error': configError}, 404);
        return _response({
          'nativePasswordAuth': true,
          'signup': {
            'enabled': policy.signupEnabled,
            'requiresCode': legacyRequiresCode,
          },
        });
      }
      if (handler != null) return await handler(request);
      throw StateError('Unexpected request');
    }),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [accountProvider.overrideWith((ref) => repository)],
      child: MaterialApp(
        locale: locale,
        supportedLocales: const [
          Locale('en'),
          Locale('zh'),
          Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
          Locale('ja'),
        ],
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        themeMode: theme,
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        builder: (_, child) => LiquidGlassTheme(
          data: const LiquidGlassThemeData(
            reduceMotion: true,
            reduceTransparency: true,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const ValueKey('open-auth'),
              onPressed: () async =>
                  _signInResult = await openAccountAuthentication(context),
              child: const Text('ORIGINAL PAGE'),
            ),
          ),
        ),
      ),
    ),
  );
  _signInResult = null;
  await tester.tap(find.byKey(const ValueKey('open-auth')));
  await tester.pumpAndSettle();
  return repository;
}

Finder _key(String key) => find.byKey(ValueKey('auth-$key'));
Future<void> _tap(WidgetTester tester, String key, {bool settle = true}) async {
  await tester.ensureVisible(_key(key));
  // Let a relayout from the last edit, such as a cleared field error, land
  // before the tap position is measured.
  await tester.pump();
  await tester.tap(_key(key));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Future<void> _enter(WidgetTester tester, String key, String value) async {
  await tester.ensureVisible(_key(key));
  await tester.enterText(_key(key), value);
  await tester.pump();
}

Future<void> _credentials(WidgetTester tester) async {
  await _enter(tester, 'username', 'native_user');
  await _enter(tester, 'password', _password);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('connecting without an account leaves sign-in for the scan', (
    tester,
  ) async {
    final s = lookupAppLocalizations(const Locale('en'));
    await _mount(tester);
    expect(find.text(s.noSignInNeeded), findsNothing);
    expect(find.text(s.scanConnect), findsOneWidget);
    await _tap(tester, 'scan');
    expect(find.byType(AccountAuthenticationScreen), findsNothing);
    expect(_signInResult, isTrue);
  });

  testWidgets('only signing in offers the scan, and back is not a scan', (
    tester,
  ) async {
    await _mount(tester);
    await _tap(tester, 'mode-signup');
    expect(_key('scan'), findsNothing);
    await _tap(tester, 'mode-login');
    await _tap(tester, 'mode-reset');
    expect(_key('scan'), findsNothing);
    await _tap(tester, 'mode-login');
    expect(_key('scan'), findsOneWidget);
    await tapGlassBack(tester);
    await tester.pumpAndSettle();
    expect(find.byType(AccountAuthenticationScreen), findsNothing);
    expect(_signInResult, isFalse);
  });

  testWidgets('login validates input and permits no second factor', (
    tester,
  ) async {
    final requests = <Map<String, Object?>>[];
    await _mount(
      tester,
      handler: (request) {
        requests.add(
          Map<String, Object?>.from(jsonDecode(request.body) as Map),
        );
        return _response(_tokens());
      },
    );
    await _tap(tester, 'submit');
    expect(requests, isEmpty);
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).fieldRequired),
      findsOneWidget,
    );
    await _credentials(tester);
    await _tap(tester, 'submit');
    expect(requests.single, {
      'clientId': _config.clientId,
      'username': 'native_user',
      'password': _password,
    });
    expect(find.text('ORIGINAL PAGE'), findsOneWidget);
    expect(find.byType(AccountAuthenticationScreen), findsNothing);
  });

  testWidgets('TOTP appears only after the password is verified', (
    tester,
  ) async {
    final requests = <Map<String, Object?>>[];
    final repository = await _mount(
      tester,
      handler: (request) {
        final sent = Map<String, Object?>.from(jsonDecode(request.body) as Map);
        requests.add(sent);
        if (requests.length == 1) {
          return _response({
            'requiresTotp': true,
            'challengeToken': 'c' * 43,
            'expiresIn': 300,
          });
        }
        return _response(_tokens());
      },
    );
    expect(_key('totp'), findsNothing);
    expect(_key('recovery'), findsNothing);
    expect(_key('factor'), findsNothing);
    await _credentials(tester);
    await _tap(tester, 'submit');
    expect(repository.profile, isNull);
    expect(_key('password'), findsNothing);
    expect(_key('username'), findsNothing);
    expect(_key('recovery'), findsNothing);
    expect(_key('totp'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.descendant(of: _key('totp'), matching: find.byType(TextField)),
          )
          .autofocus,
      isTrue,
    );
    expect(requests.single.keys.toSet(), {'clientId', 'username', 'password'});
    await _enter(tester, 'totp', '123456');
    await _tap(tester, 'submit');
    expect(requests.last, {
      'clientId': _config.clientId,
      'challengeToken': 'c' * 43,
      'totp': '123456',
    });
    expect(repository.profile, isNotNull);
    expect(find.byType(AccountAuthenticationScreen), findsNothing);
  });

  testWidgets('an unexpected factor error cannot silently reveal step two', (
    tester,
  ) async {
    await _mount(
      tester,
      handler: (_) => _response({'error': 'invalid_totp'}, 401),
    );
    await _credentials(tester);
    await _tap(tester, 'submit');
    expect(_key('totp'), findsNothing);
    expect(_key('password'), findsOneWidget);
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).totpRejected),
      findsOneWidget,
    );
  });

  testWidgets('wrong TOTP stays on step two and only a new action retries', (
    tester,
  ) async {
    var calls = 0;
    await _mount(
      tester,
      handler: (_) {
        ++calls;
        return calls == 1
            ? _response({
                'requiresTotp': true,
                'challengeToken': 'c' * 43,
                'expiresIn': 300,
              })
            : calls == 2
            ? _response({'error': 'invalid_totp'}, 401)
            : _response(_tokens());
      },
    );
    await _credentials(tester);
    await _tap(tester, 'submit');
    await _enter(tester, 'totp', '123456');
    await _tap(tester, 'submit');
    expect(_key('totp'), findsOneWidget);
    expect(
      tester.widget<TextFormField>(_key('totp')).controller!.text,
      isEmpty,
    );
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).totpRejected),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));
    expect(calls, 2);
    await _enter(tester, 'totp', '654321');
    await _tap(tester, 'submit');
    expect(calls, 3);
    expect(find.byType(AccountAuthenticationScreen), findsNothing);
  });

  testWidgets('back from TOTP discards proof and cannot reuse the password', (
    tester,
  ) async {
    var calls = 0;
    final repository = await _mount(
      tester,
      handler: (_) {
        ++calls;
        return _response({
          'requiresTotp': true,
          'challengeToken': 'c' * 43,
          'expiresIn': 300,
        });
      },
    );
    await _credentials(tester);
    await _tap(tester, 'submit');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_key('totp'), findsNothing);
    expect(repository.needsLoginVerification, isFalse);
    expect(
      tester.widget<TextFormField>(_key('password')).controller!.text,
      isEmpty,
    );
    await _tap(tester, 'submit');
    expect(calls, 1);
    await _tap(tester, 'mode-reset');
    expect(_key('recovery'), findsOneWidget);
  });

  testWidgets('unknown TOTP completion withdraws proof without replay', (
    tester,
  ) async {
    var calls = 0;
    final repository = await _mount(
      tester,
      handler: (_) {
        ++calls;
        if (calls == 1) {
          return _response({
            'requiresTotp': true,
            'challengeToken': 'c' * 43,
            'expiresIn': 300,
          });
        }
        throw http.ClientException('synthetic lost completion');
      },
    );
    await _credentials(tester);
    await _tap(tester, 'submit');
    await _enter(tester, 'totp', '123456');
    await _tap(tester, 'submit');
    expect(repository.needsLoginVerification, isFalse);
    expect(_key('totp'), findsNothing);
    expect(_key('submit'), findsNothing);
    expect(_key('password'), findsNothing);
    final en = lookupAppLocalizations(const Locale('en'));
    expect(find.text(en.loginUnknown), findsOneWidget);
    expect(find.text(en.signInAgain), findsOneWidget);
    expect(_key('sign-in-again'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    expect(calls, 2);
    expect(repository.profile, isNull);

    // Tapping "Sign in again" returns cleanly to the password step with empty
    // secrets and no verification-code resubmit path.
    await _tap(tester, 'sign-in-again');
    expect(_key('totp'), findsNothing);
    expect(_key('password'), findsOneWidget);
    expect(
      tester.widget<TextFormField>(_key('password')).controller!.text,
      isEmpty,
    );
    expect(
      tester.widget<TextFormField>(_key('username')).controller!.text,
      'native_user',
    );
    expect(calls, 2);
  });

  testWidgets('expired TOTP returns to the first step and clears the code', (
    tester,
  ) async {
    final repository = await _mount(
      tester,
      handler: (_) => _response({
        'requiresTotp': true,
        'challengeToken': 'c' * 43,
        'expiresIn': 300,
      }),
    );
    await _credentials(tester);
    await _tap(tester, 'submit');
    await _enter(tester, 'totp', '123456');
    await tester.pump(const Duration(minutes: 5));
    await tester.pumpAndSettle();
    expect(repository.needsLoginVerification, isFalse);
    expect(_key('totp'), findsNothing);
    expect(_key('password'), findsOneWidget);
    expect(
      find.text(
        lookupAppLocalizations(const Locale('en')).loginVerificationExpired,
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'pending login dispatches once and back cancels its late result',
    (tester) async {
      var calls = 0;
      final result = Completer<http.Response>();
      final repository = await _mount(
        tester,
        handler: (request) {
          calls++;
          return result.future;
        },
      );
      await _credentials(tester);
      await _tap(tester, 'submit', settle: false);
      expect(
        tester.widget<LiquidGlassButton>(_key('submit')).onPressed,
        isNull,
      );
      await tester.tap(_key('submit'));
      await tester.pump();
      expect(calls, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      result.complete(_response(_tokens()));
      await tester.pumpAndSettle();
      expect(repository.profile, isNull);
      expect(find.text('ORIGINAL PAGE'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'signup validates confirmation and requires recovery-code acknowledgement',
    (tester) async {
      var calls = 0;
      final repository = await _mount(
        tester,
        handler: (request) {
          expect(request.url.path, '/v1/auth/native/signup');
          calls++;
          return _response({..._tokens(), 'recoveryCodes': _codes});
        },
      );
      await _tap(tester, 'mode-signup');
      await _credentials(tester);
      await _enter(tester, 'confirm-password', 'different password');
      await _tap(tester, 'submit');
      expect(calls, 0);
      expect(
        find.text(lookupAppLocalizations(const Locale('en')).passwordMismatch),
        findsOneWidget,
      );
      await _enter(tester, 'confirm-password', _password);
      await _tap(tester, 'submit');
      expect(calls, 1);
      expect(repository.profile, isNotNull);
      expect(_key('recovery-codes'), findsOneWidget);
      expect(
        tester.widget<AppSolidButton>(_key('finish')).onPressed,
        isNull,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_key('recovery-codes'), findsOneWidget);
      await _tap(tester, 'recovery-confirm');
      await _tap(tester, 'finish');
      expect(find.byType(AccountAuthenticationScreen), findsNothing);
      expect(repository.profile, isNotNull);
    },
  );

  testWidgets('registration codes ignore taps outside their sheet', (
    tester,
  ) async {
    await _mount(
      tester,
      handler: (request) => _response({..._tokens(), 'recoveryCodes': _codes}),
    );
    await _tap(tester, 'mode-signup');
    await _credentials(tester);
    await _enter(tester, 'confirm-password', _password);
    await _tap(tester, 'submit');
    expect(_key('recovery-codes'), findsOneWidget);
    expect(
      find.text(
        lookupAppLocalizations(const Locale('en')).registrationCodesHint,
      ),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(_key('recovery-codes'), findsOneWidget);
    expect(find.byType(AccountAuthenticationScreen), findsOneWidget);
  });

  testWidgets('a rejected username shows at its field and clears on edit', (
    tester,
  ) async {
    final s = lookupAppLocalizations(const Locale('en'));
    var calls = 0;
    await _mount(
      tester,
      handler: (request) {
        calls++;
        return _response({'error': 'username_unavailable'}, 409);
      },
    );
    await _tap(tester, 'mode-signup');
    await _credentials(tester);
    await _enter(tester, 'confirm-password', _password);
    await _tap(tester, 'submit');
    expect(calls, 1);
    final field = find.ancestor(
      of: _key('username'),
      matching: find.byType(AppTextField),
    );
    expect(
      find.descendant(of: field, matching: find.text(s.usernameError)),
      findsOneWidget,
    );
    // The format hint stays below the error.
    expect(
      find.descendant(of: field, matching: find.text(s.usernameHint)),
      findsOneWidget,
    );
    expect(find.byType(ErrorNotice), findsNothing);
    await _enter(tester, 'username', 'native_user_2');
    expect(find.text(s.usernameError), findsNothing);
    expect(calls, 1);
  });

  testWidgets(
    'removing the app cancels pending authentication without a disposal notification',
    (tester) async {
      final response = Completer<http.Response>();
      final repository = await _mount(tester, handler: (_) => response.future);
      await _credentials(tester);
      await _tap(tester, 'submit', settle: false);
      await tester.pumpWidget(const SizedBox.shrink());
      response.complete(_response(_tokens()));
      await tester.pumpAndSettle();
      expect(repository.profile, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('account invalidation discards the registration codes', (
    tester,
  ) async {
    final repository = await _mount(
      tester,
      handler: (request) {
        if (request.url.path == '/v1/auth/logout') {
          return _response({'ok': true});
        }
        return _response({..._tokens(), 'recoveryCodes': _codes});
      },
    );
    await _tap(tester, 'mode-signup');
    await _credentials(tester);
    await _enter(tester, 'confirm-password', _password);
    await _tap(tester, 'submit');
    expect(_key('recovery-codes'), findsOneWidget);
    await repository.logout();
    await tester.pumpAndSettle();
    expect(_key('recovery-codes'), findsNothing);
    expect(_key('mode-signup'), findsOneWidget);
    expect(
      find.text(
        lookupAppLocalizations(const Locale('en')).authenticationRequired,
      ),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('ORIGINAL PAGE'), findsOneWidget);
  });

  for (final mode in ['signup', 'reset']) {
    testWidgets(
      'unknown $mode result clears secrets and cannot be resubmitted',
      (tester) async {
        var calls = 0;
        await _mount(
          tester,
          handler: (request) {
            calls++;
            throw http.ClientException('synthetic transport failure');
          },
        );
        await _tap(tester, 'mode-$mode');
        await _credentials(tester);
        await _enter(tester, 'confirm-password', _password);
        if (mode == 'reset') await _enter(tester, 'recovery', 'r' * 43);
        await _tap(tester, 'submit');
        expect(calls, 1);
        final en = lookupAppLocalizations(const Locale('en'));
        // Safe-path screen removes the submit button and form completely so
        // signup or recovery-code reset cannot be resubmitted.
        expect(_key('submit'), findsNothing);
        expect(_key('password'), findsNothing);
        expect(_key('confirm-password'), findsNothing);
        expect(_key('recovery'), findsNothing);
        expect(find.text(en.goToSignIn), findsOneWidget);
        expect(
          tester.getRect(_key('mode-login')).bottom,
          lessThanOrEqualTo(
            tester.view.physicalSize.height / tester.view.devicePixelRatio,
          ),
        );
        expect(
          find.descendant(
            of: find.byType(OutcomeBanner),
            matching: find.text(
              mode == 'signup' ? en.signupUnknown : en.resetUnknown,
            ),
          ),
          findsOneWidget,
        );
        await _tap(tester, 'mode-login');
        expect(_key('confirm-password'), findsNothing);
        expect(_key('password'), findsOneWidget);
        expect(
          tester.widget<TextFormField>(_key('password')).controller!.text,
          isEmpty,
        );
        expect(
          tester.widget<TextFormField>(_key('username')).controller!.text,
          'native_user',
        );
        expect(calls, 1);
      },
    );
  }

  testWidgets('password reset returns to native login without signing in', (
    tester,
  ) async {
    final repository = await _mount(
      tester,
      handler: (request) {
        expect(request.url.path, '/v1/auth/native/reset');
        final body = jsonDecode(request.body) as Map;
        expect(body['recoveryCode'], 'r' * 32);
        expect(body['password'], _password);
        return _response({'ok': true});
      },
    );
    await _tap(tester, 'mode-reset');
    await _credentials(tester);
    await _enter(tester, 'confirm-password', _password);
    await _enter(tester, 'recovery', 'r' * 32);
    await _tap(tester, 'submit');
    expect(repository.profile, isNull);
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).resetDone),
      findsOneWidget,
    );
    expect(
      tester.widget<TextFormField>(_key('password')).controller!.text,
      isEmpty,
    );
    expect(_key('mode-signup'), findsOneWidget);
  });

  testWidgets(
    'registration accepts username and password without an invitation field',
    (tester) async {
      Map<String, Object?>? sent;
      await _mount(
        tester,
        handler: (request) {
          sent = Map<String, Object?>.from(jsonDecode(request.body) as Map);
          return _response({..._tokens(), 'recoveryCodes': _codes});
        },
      );
      await _tap(tester, 'mode-signup');
      expect(_key('signup-code'), findsNothing);
      await _credentials(tester);
      await _enter(tester, 'confirm-password', _password);
      await _tap(tester, 'submit');
      expect(sent?.containsKey('signupCode'), isFalse);
    },
  );

  testWidgets('legacy code-required service only shows an update notice', (
    tester,
  ) async {
    var calls = 0;
    await _mount(
      tester,
      legacyRequiresCode: true,
      handler: (_) {
        calls++;
        return _response({});
      },
    );
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).serviceUpdate),
      findsOneWidget,
    );
    expect(_key('signup-code'), findsNothing);
    expect(_key('mode-signup'), findsNothing);
    expect(_key('submit'), findsNothing);
    expect(calls, 0);
  });

  testWidgets('closed registration still permits login and password reset', (
    tester,
  ) async {
    await _mount(tester, policy: const NativeAuthConfig(signupEnabled: false));
    expect(_key('mode-signup'), findsNothing);
    expect(_key('mode-reset'), findsOneWidget);
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).signupDisabled),
      findsOneWidget,
    );
  });

  testWidgets(
    'old service shows a native upgrade notice instead of a web login',
    (tester) async {
      await _mount(tester, configError: 'not_found');
      expect(
        find.text(lookupAppLocalizations(const Locale('en')).serviceUpdate),
        findsOneWidget,
      );
      expect(_key('password'), findsNothing);
      expect(find.byType(AccountAuthenticationScreen), findsOneWidget);
    },
  );

  testWidgets('HTTP 429 displays rate-limit guidance without retrying login', (
    tester,
  ) async {
    var calls = 0;
    final repository = await _mount(
      tester,
      handler: (request) {
        calls++;
        return _response({'error': 'Rate limit exceeded'}, 429);
      },
    );
    await _credentials(tester);
    await _tap(tester, 'submit');
    expect(repository.error, 'request_failed');
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).rateError),
      findsOneWidget,
    );
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).requestError),
      findsNothing,
    );
    await tester.pump(const Duration(seconds: 30));
    expect(calls, 1);
    expect(repository.profile, isNull);
  });

  for (final locale in [
    const Locale('en'),
    const Locale('zh'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    const Locale('ja'),
  ]) {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'native form fits ${locale.toLanguageTag()} ${theme.name} with keyboard and large text',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = 1.6;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await _mount(
            tester,
            locale: locale,
            theme: theme,
            handler: (_) => _response({
              'requiresTotp': true,
              'challengeToken': 'c' * 43,
              'expiresIn': 300,
            }),
          );
          await _credentials(tester);
          final passwordField = tester.widget<TextField>(
            find.descendant(
              of: _key('password'),
              matching: find.byType(TextField),
            ),
          );
          expect(passwordField.obscureText, isTrue);
          expect(passwordField.autofillHints, contains(AutofillHints.password));
          tester.view.viewInsets = const FakeViewPadding(bottom: 310);
          await tester.pumpAndSettle();
          await tester.ensureVisible(_key('submit'));
          expect(
            tester.getBottomLeft(_key('submit')).dy,
            lessThanOrEqualTo(534),
          );
          expect(tester.takeException(), isNull);
          await _tap(tester, 'submit');
          expect(_key('totp'), findsOneWidget);
          expect(_key('recovery'), findsNothing);
          expect(_key('password'), findsNothing);
          await tester.ensureVisible(_key('submit'));
          expect(
            tester.getBottomLeft(_key('submit')).dy,
            lessThanOrEqualTo(534),
          );
          expect(tester.takeException(), isNull);
          await _tap(tester, 'mode-login');
          tester.view.resetViewInsets();
          await tester.pumpAndSettle();
          await _tap(tester, 'mode-signup');
          await tester.ensureVisible(_key('confirm-password'));
          expect(_key('signup-code'), findsNothing);
          expect(tester.takeException(), isNull);
          await _tap(tester, 'mode-login');
          await _tap(tester, 'mode-reset');
          await tester.ensureVisible(_key('recovery'));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
