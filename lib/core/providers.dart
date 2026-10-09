import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../account/account_repository.dart';
import 'config.dart';
import 'secret_store.dart';
import 'preferences.dart';

final configProvider = Provider((ref) => AppConfig.environment());
final secretStoreProvider = Provider<SecretStore>((ref) => const PlatformSecretStore());
final accountProvider = ChangeNotifierProvider((ref) {
  final repository = AccountRepository(config: ref.watch(configProvider), store: ref.watch(secretStoreProvider));
  unawaited(repository.initialize());
  return repository;
});
final preferencesProvider = ChangeNotifierProvider((ref) {
  final preferences = Preferences();
  unawaited(preferences.initialize());
  return preferences;
});
