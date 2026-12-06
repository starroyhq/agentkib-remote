import 'package:agentkib_remote/ui/solid_surface.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/account_scope.dart';
import 'package:agentkib_remote/account/account_screen.dart';
import 'package:agentkib_remote/account/auth_screen.dart';
import 'package:agentkib_remote/account/recovery_codes_sheet.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/account_rows.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';
import 'support/sheet_actions.dart';
import 'support/ui_harness.dart';

const _password = 'synthetic password 931';
final _codes = List.generate(10, (i) => '${i}a'.padRight(32, 'b'));
final _en = lookupAppLocalizations(const Locale('en'));

/// A signed-in account whose requests are answered in memory.
class _Account extends AccountRepository {
  _Account({bool totp = false})
    : super(
        config: AppConfig(
          apiOrigin: Uri.https('api.example.test'),
          accountOrigin: Uri.https('account.example.test'),
          clientId: 'agentkib-remote-ios',
        ),
        store: MemorySecrets(),
      ) {
    profile = AccountProfile(
      id: 'account-a',
      username: 'synthetic_user',
      deviceCount: 1,
      deviceLimit: 3,
      totpEnabled: totp,
    );
  }
  int generation = 1;
  bool reauthRequired = false;
  final mutations = <(String, Json)>[];
  final reauths = <Map<String, String?>>[];
  Json Function(String path, Json body)? answer;
  List<Json> sessionList = [], eventList = [];

  @override
  int get identityGeneration => generation;

  @override
  bool get needsReauthentication => reauthRequired;

  /// Signs out elsewhere, ending this identity.
  void end() {
    ++generation;
    profile = null;
    notifyListeners();
  }

  @override
  Future<NativeAuthConfig> nativeAuthConfig() async =>
      const NativeAuthConfig(signupEnabled: true);

  @override
  Future<Json> mutate(
    String path, [
    Json body = const {},
    String method = 'POST',
  ]) async {
    mutations.add((path, body));
    return answer?.call(path, body) ?? {'ok': true};
  }

  @override
  Future<bool> reauthenticate({
    required String password,
    String? totp,
    String? recoveryCode,
  }) async {
    reauths.add({
      'password': password,
      'totp': totp,
      'recoveryCode': recoveryCode,
    });
    return true;
  }

  @override
  Future<void> refresh({bool includeDevices = false}) async {}

  @override
  Future<List<Json>> sessions() async => sessionList;

  @override
  Future<List<Json>> events() async => eventList;
}

Future<void> _pump(
  WidgetTester tester,
  _Account account,
  Widget home, {
  Locale locale = const Locale('en'),
  Size size = const Size(390, 844),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [accountProvider.overrideWith((ref) => account)],
      child: MaterialApp(
        theme: buildAppTheme(Brightness.light),
        locale: locale,
        supportedLocales: appLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (_, child) => LiquidGlassTheme(
          data: const LiquidGlassThemeData(
            reduceMotion: true,
            reduceTransparency: true,
          ),
          child: child!,
        ),
        home: home,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// A page with one button that runs [open].
Widget _launcher(Future<void> Function(BuildContext context) open) => Scaffold(
  body: Center(
    child: Builder(
      builder: (context) =>
          TextButton(onPressed: () => open(context), child: const Text('Open')),
    ),
  ),
);

Finder _key(String key) => find.byKey(ValueKey(key));

LiquidGlassButton _button(WidgetTester tester, String key) =>
    tester.widget<LiquidGlassButton>(_key(key));

Future<void> _verify(WidgetTester tester) async {
  // Large text can push the field below the sheet's visible content.
  final password = find.byKey(
    const ValueKey('reauth-password'),
    skipOffstage: false,
  );
  await tester.ensureVisible(password);
  await tester.pumpAndSettle();
  await tester.enterText(password, _password);
  final totp = _key('reauth-totp');
  if (totp.evaluate().isNotEmpty) {
    await tester.ensureVisible(totp);
    await tester.enterText(totp, '123456');
  }
  await tapSheetAction(tester, 'reauth-confirm');
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('activity time stays at the trailing edge with enough space', (
    tester,
  ) async {
    await pumpComponent(
      tester,
      const ActivityRow(
        icon: Icons.login,
        title: 'Signed in',
        time: '12:59 PM',
      ),
    );
    final title = tester.getRect(find.text('Signed in'));
    final time = tester.getRect(find.text('12:59 PM'));
    expect(tester.takeException(), isNull);
    expect(time.left, greaterThan(title.right));
    expect(time.center.dy, title.center.dy);
  });

  testWidgets(
    'recovery codes ignore the barrier, dragging and back until confirmed',
    (tester) async {
      final account = _Account();
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      bool? confirmed;
      final codes = List.of(_codes);
      await _pump(
        tester,
        account,
        _launcher(
          (context) async => confirmed = await showRecoveryCodesSheet(
            context,
            codes: codes,
            message: _en.recoveryHint,
            identity: AccountIdentity(account),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(_key('recovery-codes'), findsOneWidget);
      expect(find.text(_codes.first), findsOneWidget);
      expect(find.text(_codes.last), findsOneWidget);

      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      await tester.drag(_key('recovery-codes'), const Offset(0, 500));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_key('recovery-codes'), findsOneWidget);

      tester
          .widget<AppSolidButton>(
            find.byWidgetPredicate(
              (widget) => widget is AppSolidButton && widget.label == 'Copy',
            ),
          )
          .onPressed!();
      await tester.pump();
      expect(copied, _codes.join('\n'));

      expect(tester.widget<AppSolidButton>(_key('recovery-continue')).onPressed, isNull);
      await tester.tap(_key('recovery-confirm'));
      await tester.pumpAndSettle();
      tester.widget<AppSolidButton>(_key('recovery-continue')).onPressed!();
      await tester.pumpAndSettle();
      expect(_key('recovery-codes'), findsNothing);
      expect(confirmed, isTrue);
      expect(codes.every((code) => code.isEmpty), isTrue);
      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets('ending the account closes the codes without showing them', (
    tester,
  ) async {
    final account = _Account();
    bool? confirmed;
    await _pump(
      tester,
      account,
      _launcher(
        (context) async => confirmed = await showRecoveryCodesSheet(
          context,
          codes: List.of(_codes),
          message: _en.recoveryHint,
          identity: AccountIdentity(account),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text(_codes.first), findsOneWidget);
    account.end();
    await tester.pump();
    expect(find.text(_codes.first), findsNothing);
    await tester.pumpAndSettle();
    expect(_key('recovery-codes'), findsNothing);
    expect(confirmed, isFalse);
  });

  testWidgets(
    'regenerating codes confirms and verifies before showing new ones',
    (tester) async {
      final account = _Account()
        ..answer = (path, body) => path == '/v1/account/recovery-codes'
            ? {'recoveryCodes': List.of(_codes)}
            : {'ok': true};
      await _pump(
        tester,
        account,
        SecurityScreen(identity: AccountIdentity(account)),
      );
      expect(find.text('synthetic_user'), findsWidgets);
      expect(find.text(_en.regenerateHint), findsOneWidget);
      expect(find.text(_en.deleteHint), findsOneWidget);
      await tester.tap(_key('security-recovery'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_en.confirm));
      await tester.pumpAndSettle();
      expect(account.mutations, isEmpty);
      await _verify(tester);
      expect(account.reauths.single, {
        'password': _password,
        'totp': null,
        'recoveryCode': null,
      });
      expect(account.mutations.single.$1, '/v1/account/recovery-codes');
      expect(find.text(_en.recoveryHint), findsOneWidget);
      expect(find.text(_codes.first), findsOneWidget);
      await tester.tap(_key('recovery-confirm'));
      await tester.pumpAndSettle();
      tester.widget<AppSolidButton>(_key('recovery-continue')).onPressed!();
      await tester.pumpAndSettle();
      expect(find.text(_codes.first), findsNothing);
      expect(find.byType(SecurityScreen), findsOneWidget);
    },
  );

  testWidgets(
    'authenticator setup groups the key, copies it whole and sends six digits',
    (tester) async {
      const secret = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final account = _Account()
        ..answer = (path, body) => body['action'] == 'setup'
            ? {'secret': secret, 'uri': 'otpauth://totp/synthetic'}
            : {'ok': true};
      await _pump(
        tester,
        account,
        SecurityScreen(identity: AccountIdentity(account)),
      );
      expect(find.text(_en.enableTotp), findsOneWidget);
      await tester.tap(_key('security-totp'));
      await tester.pumpAndSettle();
      await _verify(tester);
      expect(
        find.text('ABCD EFGH IJKL MNOP QRST UVWX YZ23 4567'),
        findsOneWidget,
      );
      _button(tester, 'totp-copy').onPressed!();
      await tester.pump();
      expect(copied, secret);
      // The link opens another app; when none can, the sheet says so.
      final launched = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (call) async {
          launched.add('${(call.arguments as Map)['url']}');
          return false;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          null,
        ),
      );
      expect(find.text(_en.openInAuthenticator), findsOneWidget);
      tester.widget<AppSolidButton>(_key('totp-open')).onPressed!();
      await tester.pump();
      await tester.pump();
      expect(launched, ['otpauth://totp/synthetic']);
      expect(find.text(_en.noAuthenticatorApp), findsOneWidget);
      expect(sheetActionEnabled(tester, 'totp-confirm'), isFalse);
      await tester.enterText(_key('totp-code'), '12a3456');
      await tester.pump();
      expect(sheetActionEnabled(tester, 'totp-confirm'), isTrue);
      await tapSheetAction(tester, 'totp-confirm');
      await tester.pumpAndSettle();
      expect(account.mutations.map((m) => m.$2['action']), ['setup', 'enable']);
      expect(account.mutations.last.$2['code'], '123456');
      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets('only an otpauth link is offered to open', (tester) async {
    final account = _Account()
      ..answer = (path, body) => body['action'] == 'setup'
          ? {'secret': 'ABCDEFGH', 'uri': 'https://example.test/otp'}
          : {'ok': true};
    await _pump(
      tester,
      account,
      SecurityScreen(identity: AccountIdentity(account)),
    );
    await tester.tap(_key('security-totp'));
    await tester.pumpAndSettle();
    await _verify(tester);
    expect(find.text('ABCD EFGH'), findsOneWidget);
    expect(_key('totp-open'), findsNothing);
  });

  testWidgets(
    'an enabled authenticator shows its state and how to turn it off',
    (tester) async {
      final account = _Account(totp: true);
      await _pump(
        tester,
        account,
        SecurityScreen(identity: AccountIdentity(account)),
      );
      expect(find.text(_en.authenticatorApp), findsOneWidget);
      expect(find.text(_en.totpOn), findsOneWidget);
      expect(
        find.descendant(
          of: _key('security-totp'),
          matching: find.text(_en.disableTotp),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('verifying an account with 2FA requires TOTP without recovery', (
    tester,
  ) async {
    final account = _Account(totp: true);
    bool? verified;
    await _pump(
      tester,
      account,
      _launcher(
        (context) async => verified = await verifyAccount(context, account),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text(_en.reauthenticationRequired), findsOneWidget);
    await tester.tap(_key('reauth-confirm'));
    await tester.pumpAndSettle();
    expect(find.text(_en.fieldRequired), findsOneWidget);
    expect(account.reauths, isEmpty);
    await tester.enterText(_key('reauth-password'), _password);
    await tester.enterText(_key('reauth-totp'), '123456');
    expect(_key('reauth-factor'), findsNothing);
    expect(_key('reauth-recovery'), findsNothing);
    await tapSheetAction(tester, 'reauth-confirm');
    await tester.pumpAndSettle();
    expect(account.reauths.single, {
      'password': _password,
      'totp': '123456',
      'recoveryCode': null,
    });
    expect(verified, isTrue);
  });

  testWidgets('activity groups events by day and marks a replayed token', (
    tester,
  ) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final older = today.subtract(const Duration(days: 5, hours: -10));
    final account = _Account()
      ..eventList = [
        {
          'type': 'mobile_login',
          'at': today.add(const Duration(minutes: 2)).millisecondsSinceEpoch,
        },
        {
          'type': 'refresh_replay',
          'at': today.add(const Duration(minutes: 1)).millisecondsSinceEpoch,
        },
        {
          'type': 'password_changed',
          'at': today.subtract(const Duration(hours: 3)).millisecondsSinceEpoch,
        },
        {
          'type': 'device_claimed',
          'deviceId': 'd' * 32,
          'at': older.toUtc().toIso8601String(),
        },
      ];
    await _pump(tester, account, const AccountListScreen(sessions: false));
    const l10n = DefaultMaterialLocalizations();
    expect(find.text(_en.today), findsOneWidget);
    expect(find.text(_en.yesterday), findsOneWidget);
    expect(
      find.text(
        older.year == now.year
            ? l10n.formatShortMonthDay(older)
            : l10n.formatShortDate(older),
      ),
      findsOneWidget,
    );
    expect(find.text('d' * 32), findsOneWidget);
    final colors = AppColors.light;
    expect(
      tester.widget<Text>(find.text(_en.eventRefreshReplay)).style?.color,
      colors.failed.text,
    );
    expect(
      tester.widget<Text>(find.text(_en.eventMobileLogin)).style?.color,
      colors.textPrimary,
    );
  });

  for (final locale in appLocales) {
    testWidgets(
      'activity time wraps below the title at 320 wide and 1.8x in ${locale.toLanguageTag()}',
      (tester) async {
        final s = lookupAppLocalizations(locale);
        // Pin a wide 12-hour time rather than relying on the test host's
        // timezone or preferred time format to exercise the trailing column.
        const timestamp = '12:59:59 PM';
        await pumpComponent(
          tester,
          ActivityRow(
            icon: Icons.gpp_maybe_outlined,
            title: s.eventRefreshReplay,
            time: timestamp,
            warning: true,
          ),
          locale: locale,
          size: const Size(320, 640),
          textScale: 1.8,
        );
        final title = tester.getRect(find.text(s.eventRefreshReplay));
        final time = tester.getRect(find.text(timestamp));
        expect(tester.takeException(), isNull);
        expect(title.width, greaterThan(100));
        expect(time.left, title.left);
        expect(time.top, greaterThanOrEqualTo(title.bottom));
        expect(time.right, lessThanOrEqualTo(300));
      },
    );

    testWidgets(
      'sign-in forms fit 320 wide at 1.8x in ${locale.toLanguageTag()}',
      (tester) async {
        final account = _Account()..profile = null;
        await _pump(
          tester,
          account,
          const AccountAuthenticationScreen(),
          locale: locale,
          size: const Size(320, 640),
          textScale: 1.8,
        );
        expect(_key('auth-username'), findsOneWidget);
        expect(tester.takeException(), isNull);
        for (final mode in ['signup', 'login', 'reset']) {
          await tester.ensureVisible(_key('auth-mode-$mode'));
          await tester.tap(_key('auth-mode-$mode'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
        await tester.ensureVisible(_key('auth-submit'));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'security pages and sheets fit 320 wide at 1.8x in ${locale.toLanguageTag()}',
      (tester) async {
        final s = lookupAppLocalizations(locale);
        final account = _Account(totp: true)
          ..answer = ((path, body) => path == '/v1/account/recovery-codes'
              ? {'recoveryCodes': List.of(_codes)}
              : {'ok': true})
          ..sessionList = [
            {
              'id': 'session-a',
              'kind': 'mobile',
              'clientId': 'agentkib-remote-ios',
              'createdAt': 1000,
              'expiresAt': 2000,
              'current': true,
            },
            {
              'id': 'session-b',
              'kind': 'desktop',
              'createdAt': 1000,
              'expiresAt': 2000,
              'current': false,
            },
          ]
          ..eventList = [
            {'type': 'refresh_replay', 'at': 1000},
            {'type': 'device_claimed', 'deviceId': 'e' * 32, 'at': 2000},
          ];
        Future<void> page(Widget home) async {
          await _pump(
            tester,
            account,
            home,
            locale: locale,
            size: const Size(320, 640),
            textScale: 1.8,
          );
          expect(tester.takeException(), isNull);
        }

        await page(
          const AccountListScreen(key: ValueKey('sessions'), sessions: true),
        );
        expect(_key('session-revoke-session-b'), findsOneWidget);
        await page(
          const AccountListScreen(key: ValueKey('activity'), sessions: false),
        );
        expect(find.text(s.eventRefreshReplay), findsOneWidget);
        await page(SecurityScreen(identity: AccountIdentity(account)));
        await tester.scrollUntilVisible(
          _key('security-recovery'),
          120,
          scrollable: find
              .descendant(
                of: find.byType(SecurityScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(_key('security-recovery'));
        await tester.pumpAndSettle();
        await tester.tap(_key('security-recovery'));
        await tester.pumpAndSettle();
        // At large text the alert scrolls; its buttons may start below.
        await tester.ensureVisible(find.text(s.confirm));
        await tester.pumpAndSettle();
        await tester.tap(find.text(s.confirm));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('reauth-password'), skipOffstage: false),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await _verify(tester);
        expect(find.text(s.recoveryHint), findsOneWidget);
        // Codes wrap at this size, so the sheet scrolls to them.
        await tester.scrollUntilVisible(
          _key('recovery-codes'),
          200,
          scrollable: find
              .descendant(
                of: find.byType(AppSheetPage),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(_key('recovery-confirm'));
        await tester.tap(_key('recovery-confirm'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'expired account refresh shows concise status and routes Sign in again to auth screen',
    (tester) async {
      final account = _Account()..reauthRequired = true;
      final zh = lookupAppLocalizations(const Locale('zh'));
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: AccountScreen()),
          ),
        ],
      );
      addTearDown(router.dispose);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [accountProvider.overrideWith((ref) => account)],
          child: MaterialApp.router(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            supportedLocales: appLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('account-reauth-banner')),
        findsOneWidget,
      );
      expect(find.text(zh.accountRefreshSignInRequired), findsOneWidget);
      expect(find.text('登录已失效'), findsOneWidget);
      final button = find.byKey(const ValueKey('account-sign-in-again'));
      expect(button, findsOneWidget);
      expect(
        find.descendant(of: button, matching: find.text('重新登录')),
        findsOneWidget,
      );

      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(AccountAuthenticationScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('auth-password')), findsOneWidget);
    },
  );
}
