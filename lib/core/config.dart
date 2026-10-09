import 'package:flutter/foundation.dart';

class AppConfig {
  AppConfig({
    required this.apiOrigin,
    required this.accountOrigin,
    required this.clientId,
    required this.callback,
    this.development = false,
  }) {
    for (final uri in [apiOrigin, accountOrigin]) {
      final local =
          development &&
          uri.scheme == 'http' &&
          ['localhost', '127.0.0.1', '10.0.2.2'].contains(uri.host);
      if (uri.host.isEmpty ||
          (!local && uri.scheme != 'https') ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          (uri.path.isNotEmpty && uri.path != '/')) {
        throw ArgumentError('Invalid account origin');
      }
    }
  }
  final Uri apiOrigin;
  final Uri accountOrigin;
  final String clientId;
  final Uri callback;
  final bool development;

  factory AppConfig.environment() {
    const dev = bool.fromEnvironment('AGENTKIB_DEV');
    const flavor = String.fromEnvironment('FLUTTER_APP_FLAVOR');
    if (flavor.isNotEmpty &&
        (!['dev', 'prod'].contains(flavor) || dev != (flavor == 'dev'))) {
      throw StateError(
        'Build flavor and AGENTKIB_DEV must identify the same environment.',
      );
    }
    final platform = defaultTargetPlatform == TargetPlatform.iOS
        ? 'ios'
        : 'android';
    return AppConfig(
      apiOrigin: Uri.parse(
        const String.fromEnvironment(
          'AGENTKIB_API_ORIGIN',
          defaultValue: 'https://api.agentkib.com',
        ),
      ),
      accountOrigin: Uri.parse(
        const String.fromEnvironment(
          'AGENTKIB_ACCOUNT_ORIGIN',
          defaultValue: 'https://account.agentkib.com',
        ),
      ),
      clientId: 'agentkib-mobile-$platform${dev ? '-dev' : ''}',
      callback: Uri.parse(
        'com.agentkib.mobile${dev ? '.dev' : ''}://auth/callback',
      ),
      development: dev,
    );
  }
}
