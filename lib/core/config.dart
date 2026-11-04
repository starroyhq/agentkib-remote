import 'package:flutter/foundation.dart';

class AppConfig {
  AppConfig({
    required this.apiOrigin,
    required this.accountOrigin,
    required this.clientId,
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

  /// The account service environment, independent of the installed app's
  /// bundle/keychain identity. Device debug retains a dev app installation
  /// while explicitly using the official account service and normal TLS.
  final bool development;

  factory AppConfig.environment() => AppConfig.fromBuild(
    dev: const bool.fromEnvironment('AGENTKIB_DEV'),
    flavor: const String.fromEnvironment('FLUTTER_APP_FLAVOR'),
    deviceDebug: const bool.fromEnvironment('AGENTKIB_DEVICE_DEBUG'),
    debugBuild: kDebugMode,
    targetPlatform: defaultTargetPlatform,
    apiOrigin: const bool.hasEnvironment('AGENTKIB_API_ORIGIN')
        ? const String.fromEnvironment('AGENTKIB_API_ORIGIN')
        : null,
    accountOrigin: const bool.hasEnvironment('AGENTKIB_ACCOUNT_ORIGIN')
        ? const String.fromEnvironment('AGENTKIB_ACCOUNT_ORIGIN')
        : null,
    testCaPemBase64: const String.fromEnvironment(
      'AGENTKIB_TEST_CA_PEM_BASE64',
    ),
  );

  /// Resolves explicit build inputs; runtime callers use [AppConfig.environment]
  /// so the Debug restriction comes from Flutter's compiled build mode.
  factory AppConfig.fromBuild({
    required bool dev,
    required String flavor,
    required bool debugBuild,
    required TargetPlatform targetPlatform,
    bool deviceDebug = false,
    String? apiOrigin,
    String? accountOrigin,
    String testCaPemBase64 = '',
  }) {
    if (flavor.isNotEmpty &&
        (!['dev', 'prod'].contains(flavor) || dev != (flavor == 'dev'))) {
      throw StateError(
        'Build flavor and AGENTKIB_DEV must identify the same environment.',
      );
    }
    if (deviceDebug) {
      if (!debugBuild || !dev || flavor != 'dev') {
        throw StateError(
          'Device debug requires the dev flavor in a Debug build.',
        );
      }
      if (apiOrigin != null ||
          accountOrigin != null ||
          testCaPemBase64.isNotEmpty) {
        throw StateError(
          'Device debug cannot override official account origins or TLS trust.',
        );
      }
    }
    final serviceDevelopment = dev && !deviceDebug;
    final platform = targetPlatform == TargetPlatform.iOS ? 'ios' : 'android';
    return AppConfig(
      apiOrigin: Uri.parse(apiOrigin ?? 'https://api.agentkib.com'),
      accountOrigin: Uri.parse(accountOrigin ?? 'https://account.agentkib.com'),
      clientId: 'agentkib-remote-$platform${serviceDevelopment ? '-dev' : ''}',
      development: serviceDevelopment,
    );
  }
}
