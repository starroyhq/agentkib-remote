import 'package:agentkib_remote/account/account_strings.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('platform configuration selects the registered remote client', () {
    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      debugDefaultTargetPlatformOverride = platform;
      final config = AppConfig.environment();
      final suffix = config.development ? '-dev' : '';
      final name = platform == TargetPlatform.iOS ? 'ios' : 'android';
      expect(config.clientId, 'agentkib-remote-$name$suffix');
    }
  });

  test('session list recognizes new and legacy client identities', () {
    final strings = lookupAppLocalizations(const Locale('en'));
    for (final family in ['remote', 'mobile']) {
      for (final suffix in ['', '-dev']) {
        for (final platform in ['ios', 'android']) {
          expect(
            strings.sessionClient({
              'kind': 'mobile',
              'clientId': 'agentkib-$family-$platform$suffix',
            }),
            platform == 'ios' ? 'iOS app' : 'Android app',
          );
        }
      }
    }
    expect(
      strings.sessionClient({
        'kind': 'mobile',
        'clientId': 'unregistered-client',
      }),
      strings.unknown,
    );
  });
}
