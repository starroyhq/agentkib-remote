part of 'diagnostics.dart';

/// The secure table is committed after the event lists. Its checksum ties it
/// to the exact persisted lists so a partial write or an older app rewriting
/// the logs cannot validate a leftover table.
class _DiagnosticAliasStorage {
  _DiagnosticAliasStorage(this._secrets);

  static const cleared = '{"version":1,"cleared":true}';
  static const _aliasesRetired = '{"version":1,"retired":true}';
  static const _key = _DiagnosticAliasTable.storageKey;
  static final _revocationSuffix = RegExp(r',"revokedCount":([1-9][0-9]*)}$');
  final SecretStore? _secrets;
  String? events, failures, aliases;
  int revokedCount = 0;
  bool ready = false;
  bool intactLogs = false;
  bool guardClearedLogs = false;
  bool _logsAccessible = false;
  bool _checkpointWriteUnconfirmed = false;
  int _pendingSecureOperations = 0;
  Future<void> _secureTail = Future.value();

  bool get logsAccessible => _secrets == null || _logsAccessible;
  bool get canCompareRevocations =>
      ready &&
      guardClearedLogs &&
      (_logsAccessible ||
          aliases == _DiagnosticAliasTable.tombstone ||
          aliases == cleared);
  // A fresh ordinary save can retry a failed metadata-only write. Grouping
  // still requires a verified secure value.
  bool get canSaveAliases => ready || _checkpointWriteUnconfirmed;
  bool get mayContainAliases =>
      _secrets != null &&
      (_pendingSecureOperations != 0 ||
          !ready ||
          !_logsAccessible ||
          aliases != null && aliases != cleared && aliases != _aliasesRetired);

  static String continuity(String? events, String? failures) =>
      sha256.convert(utf8.encode(jsonEncode([events, failures]))).toString();

  static String revocationField(int count) =>
      count == 0 ? '' : ',"revokedCount":$count';

  Future<String?> _readCheckpoint(SecretStore secrets) =>
      secrets.read(_key).timeout(const Duration(seconds: 2));

  // The relay keeps all revoked devices in this account's complete directory.
  // Its cumulative count acknowledges a clear without saving device IDs.
  static (String?, int) _splitCheckpoint(String? value) {
    if (value == null || value.length > _DiagnosticAliasTable.maxBytes) {
      return (value, 0);
    }
    final suffix = _revocationSuffix.firstMatch(value);
    if (suffix == null) return (value, 0);
    final count = int.tryParse(suffix.group(1)!);
    if (count == null || count < 1) return (value, 0);
    final checkpoint = '${value.substring(0, suffix.start)}}';
    if (checkpoint == _DiagnosticAliasTable.tombstone ||
        checkpoint == cleared ||
        _DiagnosticAliasTable.hasClearFence(checkpoint) &&
            _DiagnosticAliasTable.isTable(checkpoint)) {
      return (checkpoint, count);
    }
    return (value, 0);
  }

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
        final (saved, count) = _splitCheckpoint(await _readCheckpoint(secrets));
        aliases = saved;
        ready = true;
        _checkpointWriteUnconfirmed = false;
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
        // A verified clear marker can acknowledge the directory even when a
        // partial preference write cannot be restored.
        revokedCount =
            _logsAccessible ||
                saved == _DiagnosticAliasTable.tombstone ||
                saved == cleared
            ? count
            : 0;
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

  Future<bool> writeAliases(
    String? value, {
    required bool retiring,
    required int revokedCount,
  }) => _secure(
    () => _writeAliases(value, retiring: retiring, revokedCount: revokedCount),
  );

  Future<bool> _writeAliases(
    String? value, {
    required bool retiring,
    required int revokedCount,
  }) async {
    final secrets = _secrets;
    if (secrets == null) return true;
    final count = guardClearedLogs ? revokedCount : 0;
    if (value == null) {
      if (guardClearedLogs) {
        return (ready && aliases == cleared && this.revokedCount == count) ||
            await _writeVerified(secrets, cleared, revokedCount: count);
      }
      if (ready && (aliases == null || aliases == _aliasesRetired)) return true;
      return _removeAliases(secrets);
    }
    final countChanged = this.revokedCount != count;
    if (ready && aliases == value && !countChanged && !retiring) return true;
    // Ordinary checkpoints can be dropped after a crash. An invalidation
    // cannot rely on an Android SharedPreferences cache readback.
    return _writeVerified(
      secrets,
      value,
      durable: retiring || countChanged,
      revokedCount: count,
    );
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
    return _writeVerified(
      secrets,
      checkpoint ?? cleared,
      revokedCount: revokedCount,
    );
  });

  Future<bool> _writeVerified(
    SecretStore secrets,
    String value, {
    bool durable = true,
    int revokedCount = 0,
  }) async {
    final encoded = revokedCount == 0
        ? value
        : '${value.substring(0, value.length - 1)}${revocationField(revokedCount)}}';
    if (utf8.encode(encoded).length > _DiagnosticAliasTable.maxBytes) {
      return false;
    }
    try {
      if (durable && secrets is PlatformSecretStore) {
        await secrets.writeDurably(_key, encoded);
      } else {
        await secrets.write(_key, encoded);
      }
      if (await secrets.read(_key) == encoded) {
        aliases = value;
        this.revokedCount = revokedCount;
        ready = true;
        _checkpointWriteUnconfirmed = false;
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
        revokedCount = 0;
        ready = true;
        _checkpointWriteUnconfirmed = false;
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
    final saved = await _writeVerified(
      secrets,
      cleared,
      revokedCount: revokedCount,
    );
    if (saved) guardClearedLogs = true;
    return saved;
  }

  // The secure lane can invalidate the old logs even if a preference write
  // ahead of their physical removal has stopped making progress.
  Future<bool> beginClear({
    required int? Function() readRevokedCount,
    required bool Function() isCurrent,
  }) => _secure(() async {
    if (!isCurrent()) return false;
    final secrets = _secrets;
    if (secrets == null) return true;
    final count = readRevokedCount() ?? await _countBeforeClear(secrets);
    // A newer clear may belong to a login that has already reset this count.
    if (!isCurrent()) return false;
    final marked = await _writeVerified(
      secrets,
      _DiagnosticAliasTable.tombstone,
      revokedCount: readRevokedCount() ?? count,
    );
    if (marked) {
      guardClearedLogs = true;
      _logsAccessible = false;
    }
    return marked;
  });

  Future<int> _countBeforeClear(SecretStore secrets) async {
    if (ready) return revokedCount;
    try {
      // An early manual clear can precede preference restoration. Carry over
      // only the secure checkpoint count, never its groups or log access.
      final (_, count) = _splitCheckpoint(await _readCheckpoint(secrets));
      return count;
    } catch (_) {
      return 0;
    }
  }

  /// A directory can settle a local revoke while ordinary writes are blocked.
  /// Keep the last confirmed digest rather than hashing an in-flight pair.
  Future<bool> acknowledgeRevocations(int count, bool Function() isCurrent) =>
      _secure(() async {
        final secrets = _secrets, marker = aliases;
        if (secrets == null ||
            marker == null ||
            !isCurrent() ||
            !canSaveAliases) {
          return false;
        }
        if (ready && count == revokedCount && guardClearedLogs) return true;
        final checkpoint =
            marker == _DiagnosticAliasTable.tombstone || marker == cleared
            ? marker
            : _logsAccessible
            ? _DiagnosticAliasTable.fitClearFence(
                marker,
                revocationField(count).length,
              )
            : null;
        if (checkpoint != null) {
          _checkpointWriteUnconfirmed = !await _writeVerified(
            secrets,
            checkpoint,
            revokedCount: count,
          );
          return !_checkpointWriteUnconfirmed;
        }
        return false;
      });

  Future<bool> finishClear(
    SharedPreferences store,
    Future<bool> fence,
    bool Function() isCurrent, {
    required int? Function() readRevokedCount,
    void Function()? onIsolationConfirmed,
  }) async {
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
      final count = readRevokedCount() ?? revokedCount;
      if (!logsCleared) {
        if (!marked) {
          final retired = await _writeVerified(
            secrets,
            _DiagnosticAliasTable.tombstone,
            revokedCount: count,
          );
          if (retired) {
            guardClearedLogs = true;
            _logsAccessible = false;
            if (isCurrent()) onIsolationConfirmed?.call();
          }
        }
        return false;
      }
      final confirmed = await _writeVerified(
        secrets,
        cleared,
        revokedCount: count,
      );
      guardClearedLogs = confirmed || marked;
      _logsAccessible = confirmed;
      return confirmed;
    });
  }
}
