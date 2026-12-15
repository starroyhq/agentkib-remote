import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../account/account_repository.dart';
import 'config.dart';
import 'diagnostics.dart';
import 'secret_store.dart';
import 'preferences.dart';
import 'development_transport.dart';

final configProvider = Provider((ref) => AppConfig.environment());
final secretStoreProvider = Provider<SecretStore>(
  (ref) => const PlatformSecretStore(),
);
final accountProvider = ChangeNotifierProvider((ref) {
  final config = ref.watch(configProvider);
  final diagnostics = ref.read(diagnosticsProvider);
  final repository = AccountRepository(
    config: config,
    store: ref.watch(secretStoreProvider),
    client: createDevelopmentHttpClient(development: config.development),
    retireDiagnostics: diagnostics.retireAccountDiagnostics,
    observeStoredLogin: diagnostics.observeAccountStoredLogin,
  );
  ref.onDispose(
    diagnostics.attachDiagnosticLoginReader(
      repository.retryDiagnosticLoginRead,
    ),
  );
  unawaited(repository.initialize());
  return repository;
});
final preferencesProvider = ChangeNotifierProvider((ref) {
  final preferences = Preferences();
  unawaited(preferences.initialize());
  return preferences;
});
