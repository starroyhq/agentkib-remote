import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/development_transport.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  AppConfig resolve({
    bool dev = true,
    String flavor = 'dev',
    bool debugBuild = true,
    bool deviceDebug = true,
    TargetPlatform platform = TargetPlatform.iOS,
    String? apiOrigin,
    String? accountOrigin,
    String testCa = '',
  }) => AppConfig.fromBuild(
    dev: dev,
    flavor: flavor,
    debugBuild: debugBuild,
    deviceDebug: deviceDebug,
    targetPlatform: platform,
    apiOrigin: apiOrigin,
    accountOrigin: accountOrigin,
    testCaPemBase64: testCa,
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    test(
      'device debug uses official service with matching client on $platform',
      () {
        final config = resolve(platform: platform);
        expect(config.apiOrigin.toString(), 'https://api.agentkib.com');
        expect(config.accountOrigin.toString(), 'https://account.agentkib.com');
        expect(config.development, isFalse);
        expect(
          config.clientId,
          'agentkib-remote-${platform == TargetPlatform.iOS ? 'ios' : 'android'}',
        );
        final repository = AccountRepository(
          config: config,
          store: MemorySecrets(),
        );
        repository.dispose();
        expect(
          developmentSecurityContext(development: config.development),
          isNull,
        );
      },
    );
  }

  test('device debug rejects non-Debug build modes', () {
    expect(() => resolve(debugBuild: false), throwsStateError);
  });

  test('device debug requires both dev identity and explicit dev flavor', () {
    for (final build in [
      (dev: false, flavor: 'prod'),
      (dev: false, flavor: 'dev'),
      (dev: true, flavor: 'prod'),
      (dev: true, flavor: ''),
      (dev: true, flavor: 'other'),
    ]) {
      expect(
        () => resolve(dev: build.dev, flavor: build.flavor),
        throwsStateError,
      );
    }
  });

  test(
    'device debug rejects origin overrides even when they name official services',
    () {
      for (final origin in [
        '',
        'https://127.0.0.1:8444',
        'https://api.agentkib.com',
      ]) {
        expect(() => resolve(apiOrigin: origin), throwsStateError);
      }
      for (final origin in [
        '',
        'https://127.0.0.1:8443',
        'https://account.agentkib.com',
      ]) {
        expect(() => resolve(accountOrigin: origin), throwsStateError);
      }
    },
  );

  test('device debug rejects additional TLS trust', () {
    expect(() => resolve(testCa: 'synthetic-ca'), throwsStateError);
  });

  test(
    'ordinary dev still uses explicit local service origins and dev client',
    () {
      final config = resolve(
        deviceDebug: false,
        apiOrigin: 'http://127.0.0.1:8444',
        accountOrigin: 'https://account.synthetic.example.test',
      );
      expect(config.development, isTrue);
      expect(config.clientId, 'agentkib-remote-ios-dev');
      expect(config.apiOrigin.toString(), 'http://127.0.0.1:8444');
      expect(
        config.accountOrigin.toString(),
        'https://account.synthetic.example.test',
      );
      final repository = AccountRepository(
        config: config,
        store: MemorySecrets(),
      );
      repository.dispose();
    },
  );

  test('ordinary production remains valid in Debug and release builds', () {
    for (final debug in [false, true]) {
      final config = resolve(
        dev: false,
        flavor: 'prod',
        debugBuild: debug,
        deviceDebug: false,
      );
      expect(config.development, isFalse);
      expect(config.clientId, 'agentkib-remote-ios');
      expect(config.apiOrigin.toString(), 'https://api.agentkib.com');
    }
  });

  test(
    'ordinary custom origins retain existing validation and environment checks',
    () {
      for (final origin in [
        'http://example.test',
        'https://user@example.test',
        'https://example.test/path',
        '',
      ]) {
        expect(
          () => resolve(deviceDebug: false, apiOrigin: origin),
          throwsArgumentError,
        );
      }
      expect(
        () => resolve(deviceDebug: false, dev: true, flavor: 'prod'),
        throwsStateError,
      );
      expect(
        () => resolve(deviceDebug: false, dev: false, flavor: 'dev'),
        throwsStateError,
      );
      expect(
        resolve(deviceDebug: false, dev: false, flavor: '').development,
        isFalse,
      );
    },
  );
}
