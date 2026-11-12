import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/push/push_controller.dart';
import 'package:agentkib_remote/push/push_platform.dart';
import 'package:agentkib_remote/push/push_provider.dart';
import 'package:agentkib_remote/push/push_settings.dart';
import 'package:agentkib_remote/ui/settings_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/ui_harness.dart';

class _Platform implements PushPlatform {
  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PushDeviceState _device({
  String permission = 'granted',
  bool supported = true,
  bool enabled = true,
}) => PushDeviceState(
  permission: permission,
  environment: 'production',
  bundleId: 'ai.agentkib.remote',
  liveActivitiesSupported: supported,
  liveActivitiesEnabled: enabled,
);

Future<PushController> _pump(
  WidgetTester tester, {
  required PushDeviceState device,
  Object? error,
  Locale locale = const Locale('en'),
  Size size = const Size(390, 844),
  double textScale = 1,
}) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = Preferences();
  await preferences.initialize();
  final push =
      PushController(
          platform: _Platform(),
          preferences: preferences,
          accountId: () => 'owner',
          register: (_) async => '',
          unregister: () async {},
          computer: () => null,
          apiOrigin: Uri.parse('https://api.example.test'),
        )
        ..device = device
        ..error = error;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      // A new scope each time: the providers own and dispose these.
      key: UniqueKey(),
      overrides: [
        preferencesProvider.overrideWith((ref) => preferences),
        pushProvider.overrideWith((ref) => push),
      ],
      child: MaterialApp(
        locale: locale,
        supportedLocales: appLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: Column(children: [PushAlertsRow(), PushLiveActivityRow()]),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return push;
}

SettingsRow _row(WidgetTester tester, String key) =>
    tester.widget<SettingsRow>(find.byKey(ValueKey(key)));

void main() {
  testWidgets('both are on by default and say what they do', (tester) async {
    await _pump(tester, device: _device());
    expect(
      _row(tester, 'account-push-alerts').subtitle,
      'When a session needs you or ends',
    );
    expect(
      _row(tester, 'account-push-live-activity').subtitle,
      'On the Lock Screen and in the Dynamic Island while sessions run',
    );
  });

  testWidgets('say when iOS has them off or cannot start them', (tester) async {
    await _pump(
      tester,
      device: _device(permission: 'denied', supported: false),
    );
    expect(
      _row(tester, 'account-push-alerts').subtitle,
      'Turned off in iOS Settings. Turn this on to open Settings',
    );
    expect(
      _row(tester, 'account-push-live-activity').subtitle,
      'Requires iOS 17.2 or later',
    );
    await _pump(tester, device: _device(enabled: false));
    expect(
      _row(tester, 'account-push-live-activity').subtitle,
      'Turned off in iOS Settings',
    );
  });

  testWidgets('say when the relay has no notifications yet', (tester) async {
    await _pump(
      tester,
      device: _device(),
      error: const AccountException('push_unavailable', status: 503),
    );
    expect(
      _row(tester, 'account-push-alerts').subtitle,
      "Notifications aren't available yet",
    );
  });

  testWidgets('fit at 320 points with large text in every language', (
    tester,
  ) async {
    for (final locale in appLocales) {
      await _pump(
        tester,
        device: _device(permission: 'denied', supported: false),
        locale: locale,
        size: const Size(320, 640),
        textScale: 1.8,
      );
      expect(tester.takeException(), isNull, reason: '$locale');
    }
  });
}
