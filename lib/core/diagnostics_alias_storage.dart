part of 'diagnostics.dart';

/// The secure table is committed after the event lists. Its checksum ties it
/// to the exact persisted lists so a partial write or an older app rewriting
/// the logs cannot validate a leftover table.
class _DiagnosticAliasStorage {
  _DiagnosticAliasStorage(this._secrets);

  static const cleared = '{"version":1,"cleared":true}';
  static const _aliasesRetired = '{"version":1,"retired":true}';
  static const _key = _DiagnosticAliasTable.storageKey;
  final SecretStore? _secrets;
  String? events, failures, aliases;
  bool ready = false;
  bool intactLogs = false;
  bool guardClearedLogs = false;
  bool _logsAccessible = false;
  int _pendingSecureOperations = 0;
  Future<void> _secureTail = Future.value();

  bool get logsAccessible => _secrets == null || _logsAccessible;
  bool get mayContainAliases =>
      _secrets != null &&
      (_pendingSecureOperations != 0 ||
          !ready ||
          !_logsAccessible ||
          aliases != null && aliases != cleared && aliases != _aliasesRetired);

  static String continuity(String? events, String? failures) =>
      sha256.convert(utf8.encode(jsonEncode([events, failures]))).toString();

  Future<T> _secure<T>(Future<T> Function() operation) {
    _pendingSecureOperations++;
    final result = _secureTail.then((_) async {
      try {
        return await operation();
      } finally {
        _pendingSecureOperations--;
      }
    });
    _secureTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<void> read(SharedPreferences store) async {
    final savedEvents = store.get(AppDiagnostics._storageKey);
    final savedFailures = store.get(AppDiagnostics._sendFailureStorageKey);
    intactLogs =
        (savedEvents == null || savedEvents is String) &&
        (savedFailures == null || savedFailures is String);
    events = savedEvents is String ? savedEvents : null;
    failures = savedFailures is String ? savedFailures : null;
    final secrets = _secrets;
    if (secrets == null) return;
    await _secure(() async {
      try {
        aliases = await secrets.read(_key).timeout(const Duration(seconds: 2));
        ready = true;
        final saved = aliases;
        // An unreadable or unrecognized value could be a damaged clear fence.
        // Only a known unguarded table or a verified checkpoint can open the
        // previous preference logs.
        guardClearedLogs =
            saved != null &&
            saved != _aliasesRetired &&
            !_DiagnosticAliasTable.isUnfencedTable(saved);
        _logsAccessible =
            !guardClearedLogs ||
            saved == cleared && savedEvents == null && savedFailures == null ||
            saved != null &&
                intactLogs &&
                _DiagnosticAliasTable.matchesClearFence(
                  saved,
                  continuity(events, failures),
                );
      } catch (_) {
        // An inaccessible secure store is not evidence of pairing continuity.
      }
    });
  }

  Future<bool> writeLogs(
    SharedPreferences store,
    String? nextEvents,
    String? nextFailures,
  ) async {
    var ok = true;
    if (nextEvents != events) {
      if (await _writeLog(store, AppDiagnostics._storageKey, nextEvents)) {
        events = nextEvents;
      } else {
        ok = false;
      }
    }
    if (nextFailures != failures) {
      if (await _writeLog(
        store,
        AppDiagnostics._sendFailureStorageKey,
        nextFailures,
      )) {
        failures = nextFailures;
      } else {
        ok = false;
      }
    }
    return ok;
  }

  Future<bool> _writeLog(
    SharedPreferences store,
    String key,
    String? value,
  ) async {
    try {
      return value == null
          ? await store.remove(key)
          : await store.setString(key, value);
    } catch (_) {
      return false;
    }
  }

  Future<bool> writeAliases(String? value, {required bool retiring}) =>
      _secure(() => _writeAliases(value, retiring: retiring));

  Future<bool> _writeAliases(String? value, {required bool retiring}) async {
    final secrets = _secrets;
    if (secrets == null) return true;
    if (value == null) {
      if (guardClearedLogs) {
        return (ready && aliases == cleared) ||
            await _writeVerified(secrets, cleared);
      }
      if (ready && (aliases == null || aliases == _aliasesRetired)) return true;
      return _removeAliases(secrets);
    }
    if (ready && aliases == value && !retiring) return true;
    // Ordinary checkpoints can be dropped after a crash. An invalidation
    // cannot rely on an Android SharedPreferences cache readback.
    return _writeVerified(secrets, value, durable: retiring);
  }

  /// This barrier does not wait for a preference write already in progress.
  /// That write's old alias snapshot is fenced by the caller's new epoch.
  Future<bool> retireBeforePairing(DateTime now) => _secure(() async {
    final secrets = _secrets;
    if (secrets == null) return true;
    if (ready &&
        (aliases == null ||
            aliases == cleared ||
            aliases == _aliasesRetired ||
            aliases == _DiagnosticAliasTable.tombstone)) {
      return true;
    }
    if (!_logsAccessible) return _quarantine();
    if (!guardClearedLogs) return _writeVerified(secrets, _aliasesRetired);
    final checkpoint = _DiagnosticAliasTable().encode(
      now: now,
      continuity: continuity(events, failures),
      afterClear: true,
    );
    return _writeVerified(secrets, checkpoint ?? cleared);
  });

  Future<bool> _writeVerified(
    SecretStore secrets,
    String value, {
    bool durable = true,
  }) async {
    try {
      if (durable && secrets is PlatformSecretStore) {
        await secrets.writeDurably(_key, value);
      } else {
        await secrets.write(_key, value);
      }
      if (await secrets.read(_key) == value) {
        aliases = value;
        ready = true;
        return true;
      }
    } catch (_) {
      // A failed write or readback cannot establish a durable change.
    }
    ready = false;
    return false;
  }

  Future<bool> _removeAliases(SecretStore secrets) async {
    try {
      if (secrets is PlatformSecretStore) {
        await secrets.deleteDurably(_key);
      } else {
        await secrets.delete(_key);
      }
      if (await secrets.read(_key) == null) {
        aliases = null;
        ready = true;
        return true;
      }
    } catch (_) {
      // A verified, nonrestorable marker is also sufficient to erase a table.
    }
    return _writeVerified(secrets, _aliasesRetired);
  }

  Future<bool> quarantine() => _secure(_quarantine);

  Future<bool> _quarantine() async {
    final secrets = _secrets;
    if (secrets == null) return true;
    final saved = await _writeVerified(secrets, cleared);
    if (saved) guardClearedLogs = true;
    return saved;
  }

  // The secure lane can invalidate the old logs even if a preference write
  // ahead of their physical removal has stopped making progress.
  Future<bool> beginClear() => _secure(() async {
    final secrets = _secrets;
    if (secrets == null) return true;
    final marked = await _writeVerified(
      secrets,
      _DiagnosticAliasTable.tombstone,
    );
    if (marked) {
      guardClearedLogs = true;
      _logsAccessible = false;
    }
    return marked;
  });

  Future<bool> finishClear(
    SharedPreferences store,
    Future<bool> fence,
    bool Function() isCurrent,
  ) async {
    final marked = await fence;
    if (!isCurrent()) return false;
    final removedEvents = await _writeLog(
      store,
      AppDiagnostics._storageKey,
      null,
    );
    final removedFailures = await _writeLog(
      store,
      AppDiagnostics._sendFailureStorageKey,
      null,
    );
    var logsCleared = false;
    try {
      await store.reload();
      events = store.getString(AppDiagnostics._storageKey);
      failures = store.getString(AppDiagnostics._sendFailureStorageKey);
      logsCleared =
          removedEvents &&
          removedFailures &&
          events == null &&
          failures == null;
    } catch (_) {
      // The preferences instance alone may only reflect its own cache.
    }
    if (!isCurrent()) return false;
    // Leave the pending marker through a failed or interrupted log clear so
    // cold boot cannot restore those rows. New logs wait behind this barrier.
    final secrets = _secrets;
    if (secrets == null) return logsCleared;
    return _secure(() async {
      if (!isCurrent()) return false;
      if (!logsCleared) {
        if (!marked) {
          final retired = await _writeVerified(
            secrets,
            _DiagnosticAliasTable.tombstone,
          );
          if (retired) {
            guardClearedLogs = true;
            _logsAccessible = false;
          }
        }
        return false;
      }
      final confirmed = await _writeVerified(secrets, cleared);
      guardClearedLogs = confirmed || marked;
      _logsAccessible = confirmed;
      return confirmed;
    });
  }
}
