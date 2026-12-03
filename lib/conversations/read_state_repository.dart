import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../hosts/host_repository.dart';

class ConversationReviewLaunch {
  const ConversationReviewLaunch(this.session, this.readState);
  final SessionSummary session;
  final ConversationReadState readState;
}

/// Outcome of a single reading acknowledgement attempt.
enum ReadAckOutcome {
  /// The host confirmed the session as read.
  acknowledged,

  /// A transient refusal before mutation (e.g. rate limit, busy, timeout) or
  /// a host response still reporting unread/unconfirmable. Does not consume
  /// this result's auto-ack opportunity.
  retryable,

  /// The host rejected the stale version with 409 conflict and fresh state was
  /// read back.
  conflict,

  /// The write outcome is unknown or permanently rejected; never replay the
  /// write automatically.
  uncertain,

  /// Preconditions were not met or the attempt was already deduplicated.
  ignored,
}

/// Outcome of a manual mark-read / mark-unread action.
enum ReadMarkOutcome {
  /// Host confirmed the requested read/unread status.
  updated,

  /// Host returned 409 `read_state_conflict` and fresh state was loaded back.
  conflict,

  /// Write outcome was unknown or failed; fresh state was loaded back without
  /// replaying the POST.
  uncertain,

  /// The user's write was explicitly refused by the request budget.
  rateLimited,

  /// Preconditions (capability, verified status, or version) were not met.
  ignored,
}

bool _isReadStateRateLimit(Object error) =>
    error is ApiException &&
    (error.statusCode == 429 ||
        error.code == 'request_budget_paused' ||
        error.code == 'rate_limited');

/// Transient read-side errors that may be retried with backoff.
bool isTemporaryReadStateError(Object error) {
  if (error is TimeoutException) return true;
  if (error is ApiException) {
    return const {0, 408, 429, 500, 502, 503, 504}.contains(error.statusCode) ||
        const {
          'connection_failed',
          'network_unknown',
          'request_timeout',
          'timeout',
          'rate_limited',
          'operation_busy',
          'request_budget_paused',
          'read_state_unavailable',
        }.contains(error.code) ||
        (error.statusCode == 409 && error.code == 'operation_busy');
  }
  return false;
}

/// Transient refusal before the host applied a read-state update. Never
/// matches an unknown control outcome.
bool isRetryableReadStateUpdateError(Object error) {
  if (error is! ApiException || error.outcomeUnknown) return false;
  return error.statusCode == 429 ||
      error.code == 'rate_limited' ||
      error.code == 'operation_busy' ||
      error.code == 'request_budget_paused' ||
      const {408, 502, 503, 504}.contains(error.statusCode) ||
      (error.controlOutcome == 'not-dispatched' &&
          isTemporaryReadStateError(error));
}

final readStateProvider = ChangeNotifierProvider((ref) {
  final account = ref.read(accountProvider);
  final repository = ReadStateRepository(
    ref.read(hostProvider),
    accountGeneration: () => account.identityGeneration,
  );
  ref.listen(
    accountProvider.select((value) => value.identityGeneration),
    (_, _) => repository.reset(),
  );
  return repository;
});

/// Shared, memory-only projection. The host/native provider owns durable cursors;
/// a directory cache, background history read or failed ACK cannot mark read.
class ReadStateRepository extends ChangeNotifier {
  ReadStateRepository(
    this.host, {
    int Function()? accountGeneration,
    this.reuseWindow = defaultReuseWindow,
    DateTime Function()? now,
  }) : _accountGeneration = accountGeneration ?? (() => 0),
       _now = now ?? DateTime.now {
    host.addListener(_sync);
    _lastAccount = _accountGeneration();
    _sync();
  }

  /// Short window during which a current read-state snapshot is reused rather
  /// than issuing repeated GETs (aligned with desktop REUSE_MS = 350ms).
  static const defaultReuseWindow = Duration(milliseconds: 350);

  final HostRepository host;
  final int Function() _accountGeneration;
  final Duration reuseWindow;
  final DateTime Function() _now;
  final _states = <String, ConversationReadState>{};
  final _errors = <String, Object>{};
  final _unsupported = <String>{};
  final _reads = <String, Future<ConversationReadState?>>{};
  final _queuedForce = <String, Future<ConversationReadState?>>{};
  final _lastReadAt = <String, DateTime>{};
  final _revisions = <String, int>{};
  final _localWrites = <String, ({int? through, bool uncertain})>{};
  final _readBackQueue = <String>{};
  final _readingBack = <(Object, String)>{};
  final _observed = <String, int>{};
  final _attempted = <(String, String, String?)>{};
  Object? _identity;
  ConversationCatalog? _catalog;
  ConversationCatalog? _blockedCatalog;
  int? _lastAccount;
  Timer? _timer, _readBackPause;
  bool _disposed = false;

  Object get _scope => (
    host.generation,
    host.current?.address,
    host.access?.bootId,
    host.access?.device?.id,
    _accountGeneration(),
  );
  /// Identifies the host, device, boot and account used to verify visibility.
  Object get scopeIdentity => _scope;

  bool get current =>
      !_disposed &&
      host.isForeground &&
      host.access?.approved == true &&
      host.client != null &&
      !host.catalogIsStale &&
      !host.catalogIsCached &&
      !identical(host.catalog, _blockedCatalog) &&
      host.routeState != ConnectionRouteState.recovering;
  bool get supported =>
      host.access?.readStateVersion == 1 || _states.isNotEmpty;
  bool get supportsManualMark =>
      current && host.access?.supportsReadStateMark == true;

  /// Whether manual mark-read / mark-unread is available for [session].
  bool supportsSessionMark(SessionSummary session) =>
      supportsManualMark &&
      !unsupported(session.id) &&
      (readStateMarkAgents.contains(session.agent) ||
          _states.containsKey(session.id) ||
          session.readState != null);
  bool get hasUnsupported => !supported || _unsupported.isNotEmpty;
  bool get hasFallback =>
      _states.values.any((state) => state.source == 'agentkib');
  bool get hasUnconfirmed =>
      _errors.isNotEmpty || _states.values.any((state) => !state.current);
  ConversationReadState? state(String id) => _states[id];
  Object? error(String id) => _errors[id];
  bool unsupported(String id) => _unsupported.contains(id) || !supported;

  List<SessionSummary> get unreadSessions =>
      [
        for (final session
            in host.catalog?.sessions ?? const <SessionSummary>[])
          if (isSessionVisible(session) &&
              !session.archived &&
              !host.isSessionExcluded(session.id) &&
              state(session.id)?.unread == true)
            session,
      ]..sort(
        (a, b) =>
            (state(b.id)?.latestResult?.completedAt ??
                    b.updatedAt ??
                    DateTime(1970))
                .compareTo(
                  state(a.id)?.latestResult?.completedAt ??
                      a.updatedAt ??
                      DateTime(1970),
                ),
      );

  VoidCallback observe(String id) {
    // Each caller is a new conversation route, including a second route over
    // a covered instance of the same conversation. Fresh visibility is still
    // required by that page before it can acknowledge.
    allowVisibleRetry(id);
    _observed[id] = (_observed[id] ?? 0) + 1;
    _timer ??= Timer.periodic(const Duration(seconds: 5), (_) {
      if (current) {
        for (final id in _observed.keys.toList()) {
          unawaited(refresh(id));
        }
      }
    });
    if (supported && current) unawaited(refresh(id));
    return () {
      final count = (_observed[id] ?? 1) - 1;
      if (count <= 0) {
        _observed.remove(id);
      } else {
        _observed[id] = count;
      }
      if (_observed.isEmpty) {
        _timer?.cancel();
        _timer = null;
      }
    };
  }

  /// Only a new visible entry or explicit refresh may grant another attempt.
  /// Ordinary rebuilds and background GETs never call this.
  void allowVisibleRetry(String id) {
    _attempted.removeWhere((attempt) => attempt.$1 == id);
  }

  void _markFresh(String id) {
    if (_disposed || reuseWindow <= Duration.zero) {
      _lastReadAt.remove(id);
      return;
    }
    _lastReadAt[id] = _now();
  }

  void _invalidateFresh(String id) {
    _lastReadAt.remove(id);
  }

  void _clearFresh() {
    _lastReadAt.clear();
  }

  bool _isFresh(String id) {
    final readAt = _lastReadAt[id];
    if (readAt == null || reuseWindow <= Duration.zero) return false;
    final age = _now().difference(readAt);
    return !age.isNegative && age < reuseWindow;
  }

  void reset({bool requireFreshCatalog = true}) {
    _states.clear();
    _errors.clear();
    _unsupported.clear();
    _reads.clear();
    _queuedForce.clear();
    _clearFresh();
    _revisions.clear();
    _localWrites.clear();
    _readBackQueue.clear();
    _readBackPause?.cancel();
    _readBackPause = null;
    _attempted.clear();
    _catalog = null;
    _blockedCatalog = requireFreshCatalog ? host.catalogReadSnapshot : null;
    _lastAccount = _accountGeneration();
    _identity = _scope;
    if (!_disposed) notifyListeners();
  }

  void _sync() {
    if (_disposed) return;
    if (_identity != _scope) {
      reset(requireFreshCatalog: _lastAccount != _accountGeneration());
    }
    final snapshot = host.catalogReadSnapshot;
    if (_blockedCatalog != null && identical(_blockedCatalog, snapshot)) {
      return;
    }
    _blockedCatalog = null;
    if (!current) {
      _clearFresh();
      var changed = false;
      // Disk directories contain only a safe stale projection. Retain that
      // knowledge on cold start, without turning it into an authorized read.
      for (final session in snapshot?.sessions ?? const <SessionSummary>[]) {
        if (_states.containsKey(session.id)) continue;
        try {
          final incoming = session.readState;
          if (incoming != null) {
            _states[session.id] = incoming.stale;
            changed = true;
          }
        } catch (error) {
          _errors[session.id] = error;
          changed = true;
        }
      }
      for (final id in _states.keys.toList()) {
        if (_states[id]!.freshness != 'stale') {
          _states[id] = _states[id]!.stale;
          changed = true;
        }
      }
      if (changed) notifyListeners();
      return;
    }
    if (identical(_catalog, snapshot)) {
      _drainReadBacks();
      return;
    }
    _catalog = snapshot;
    final order = host.catalogRequestOrder;
    var changed = false;
    for (final session in snapshot?.sessions ?? const <SessionSummary>[]) {
      final id = session.id;
      try {
        final incoming = session.readState;
        final old = _states[id];
        if (_localWrites[id] case final write?) {
          if (write.uncertain) {
            _queueReadBack(id);
            continue;
          }
          if (write.through == null ||
              order == null ||
              order <= write.through!) {
            if (incoming != null &&
                !sameJson(old?.stale.json, incoming.stale.json)) {
              _queueReadBack(id);
            }
            continue;
          }
          _localWrites.remove(id);
          _readBackQueue.remove(id);
        }
        if (incoming == null || sameJson(old?.json, incoming.json)) continue;
        // An older detail GET must not overwrite a newly installed catalog row.
        if (_reads.containsKey(id)) _revisions[id] = (_revisions[id] ?? 0) + 1;
        _states[id] = incoming.status == 'unknown' && old?.unread == true
            ? old!.stale
            : incoming;
        _errors.remove(id);
        _invalidateFresh(id);
        changed = true;
      } catch (error) {
        _errors[id] = error;
        changed = true;
      }
    }
    // Unknown writes to a still-open session can outlive its catalog row.
    for (final id in _localWrites.keys) {
      if (_localWrites[id]!.uncertain) _queueReadBack(id);
    }
    if (changed) notifyListeners();
    _drainReadBacks();
  }

  void _queueReadBack(String id) {
    if (!host.isSessionExcluded(id) && !_readingBack.contains((_scope, id))) {
      _readBackQueue.add(id);
    }
  }

  void _pauseReadBacks() {
    if (_readBackPause != null) return;
    final remaining = host.client?.requestBackoffRemaining ?? Duration.zero;
    _readBackPause = Timer(
      remaining > Duration.zero ? remaining : const Duration(seconds: 1),
      () {
        _readBackPause = null;
        _drainReadBacks();
      },
    );
  }

  void _drainReadBacks() {
    if (!current || _readBackPause != null || _readBackQueue.isEmpty) return;
    if (host.client!.requestBackoffRemaining > Duration.zero) {
      _pauseReadBacks();
      return;
    }
    while (_readingBack.length < 2 && _readBackQueue.isNotEmpty) {
      final ready = _readBackQueue.where(
        (id) => _localWrites[id]?.through != null,
      );
      final id =
          ready.where(_observed.containsKey).firstOrNull ?? ready.firstOrNull;
      if (id == null) return;
      _readBackQueue.remove(id);
      if (host.isSessionExcluded(id) || unsupported(id)) continue;
      final key = (_scope, id);
      _readingBack.add(key);
      _invalidateFresh(id);
      unawaited(
        (_reads[id] ?? _startRead(id)).whenComplete(() {
          _readingBack.remove(key);
          _drainReadBacks();
        }),
      );
    }
  }

  bool _finishLocalWrite(
    String id,
    Object scope,
    int revision, {
    bool uncertain = false,
  }) {
    if (_disposed || scope != _scope || _revisions[id] != revision) {
      return false;
    }
    _localWrites[id] = (
      through: host.catalogReadsStarted,
      uncertain: uncertain,
    );
    return current;
  }

  /// Ensures at most one in-flight `readState` GET per session at a time, and
  /// reuses a recent current result within [reuseWindow] unless [force] is true.
  /// Forced reads serialize after any in-flight read instead of overlapping it.
  Future<ConversationReadState?> refresh(String id, {bool force = false}) {
    final write = _localWrites[id];
    if (!current ||
        unsupported(id) ||
        (write != null && write.through == null)) {
      return Future.value(state(id));
    }
    final inflight = _reads[id];
    if (!force) {
      if (inflight != null) return inflight;
      final cached = _states[id];
      if (_isFresh(id) &&
          cached != null &&
          cached.current &&
          _errors[id] == null) {
        return Future.value(cached);
      }
      return _startRead(id);
    }
    if (inflight != null) {
      final queued = _queuedForce[id];
      if (queued != null) return queued;
      final scope = _scope;
      late final Future<ConversationReadState?> next;
      next = inflight.then(
        (_) => _runQueuedForce(id, scope),
        onError: (_) => _runQueuedForce(id, scope),
      );
      _queuedForce[id] = next;
      return next.whenComplete(() {
        if (identical(_queuedForce[id], next)) _queuedForce.remove(id);
      });
    }
    return _startRead(id);
  }

  Future<ConversationReadState?> _runQueuedForce(String id, Object scope) {
    if (_disposed || scope != _scope || !current || unsupported(id)) {
      return Future.value(state(id));
    }
    return _reads[id] ?? _startRead(id);
  }

  Future<ConversationReadState?> _startRead(String id) {
    final scope = _scope, client = host.client!;
    final revision = _revisions[id] = (_revisions[id] ?? 0) + 1;
    bool valid() =>
        !_disposed &&
        scope == _scope &&
        current &&
        identical(client, host.client) &&
        _revisions[id] == revision;
    final operation = () async {
      try {
        final next = await client.readState(id);
        if (!valid()) return state(id);
        final previous = _states[id];
        if (next.status == 'unknown' && previous?.unread == true) {
          // Last-known unread is display-only; never switch providers or ACK
          // a cached version while the authoritative source is uncertain.
          _states[id] = previous!.stale;
          _errors[id] = const ApiException('read_state_unavailable');
          _invalidateFresh(id);
        } else {
          _states[id] = next;
          if (_localWrites[id]?.uncertain == true && next.current) {
            _localWrites[id] = (
              through: host.catalogReadsStarted,
              uncertain: false,
            );
          }
          _errors.remove(id);
          if (next.current && next.canAcknowledge) {
            _markFresh(id);
          } else {
            _invalidateFresh(id);
          }
        }
        _unsupported.remove(id);
      } catch (error) {
        if (!valid()) return state(id);
        _invalidateFresh(id);
        if (_readingBack.contains((scope, id)) &&
            _isReadStateRateLimit(error)) {
          _readBackQueue.add(id);
          _pauseReadBacks();
          return state(id);
        }
        if (error is ApiException &&
            error.statusCode == 404 &&
            {'read_state_unsupported', 'not_found'}.contains(error.code)) {
          _unsupported.add(id);
          if (_states[id] case final old?) _states[id] = old.stale;
        } else {
          _errors[id] = error;
          if (_states[id] case final old?) _states[id] = old.stale;
        }
      }
      if (valid()) notifyListeners();
      return state(id);
    }();
    _reads[id] = operation;
    return operation.whenComplete(() {
      if (identical(_reads[id], operation)) _reads.remove(id);
    });
  }

  Future<ReadAckOutcome> acknowledge(
    String id,
    ConversationReadState shown,
  ) async {
    final cached = state(id);
    if (!current ||
        !shown.canAutoAcknowledge ||
        cached?.version != shown.version ||
        !cached!.canAutoAcknowledge) {
      return ReadAckOutcome.ignored;
    }
    final key = (id, shown.version!, shown.latestResult?.id);
    if (!_attempted.add(key)) return ReadAckOutcome.ignored;
    final scope = _scope, client = host.client!;
    final revision = _revisions[id] = (_revisions[id] ?? 0) + 1;
    _invalidateFresh(id);
    _reads.remove(id);
    _queuedForce.remove(id);
    final previousWrite = _localWrites[id];
    _localWrites[id] = (through: null, uncertain: false);
    try {
      final next = await client.acknowledgeReadState(
        id,
        expectedVersion: shown.version!,
        seenResultId: shown.latestResult?.id,
      );
      if (!_finishLocalWrite(id, scope, revision)) {
        if (!_disposed && scope == _scope && _revisions[id] == revision) {
          _states[id] = next.stale;
        }
        return ReadAckOutcome.ignored;
      }
      _states[id] = next;
      _errors.remove(id);
      if (next.unread) {
        // Host did not settle to read (e.g. canAcknowledge: false / stale).
        // Keep the opportunity open for backoff retry while still visible.
        _attempted.remove(key);
        _invalidateFresh(id);
        notifyListeners();
        return ReadAckOutcome.retryable;
      }
      if (next.current) _markFresh(id);
      notifyListeners();
      return ReadAckOutcome.acknowledged;
    } catch (error) {
      final retryable = isRetryableReadStateUpdateError(error);
      if (!_finishLocalWrite(id, scope, revision, uncertain: !retryable)) {
        return ReadAckOutcome.ignored;
      }
      if (retryable) {
        if (previousWrite == null || previousWrite.through == null) {
          _localWrites.remove(id);
        } else {
          _localWrites[id] = previousWrite;
        }
        // Transient refusal before host mutation (rate limit, busy, timeout):
        // do not consume this result's auto-ack opportunity.
        _attempted.remove(key);
        _errors[id] = error;
        _invalidateFresh(id);
        notifyListeners();
        return ReadAckOutcome.retryable;
      }
      final conflict =
          error is ApiException &&
          !error.outcomeUnknown &&
          error.statusCode == 409 &&
          error.code == 'read_state_conflict';
      // Conflict, unknown transport outcome, and non-retryable failure recover
      // with GET. Unknown outcomes never replay the write automatically.
      await refresh(id, force: true);
      return conflict ? ReadAckOutcome.conflict : ReadAckOutcome.uncertain;
    } finally {
      _drainReadBacks();
    }
  }

  /// Explicitly marks [id] as `'read'` or `'unread'` using [shown]'s verified
  /// version. On `read_state_conflict` or uncertain transport outcome, reloads
  /// current state via GET and never replays the POST.
  Future<ReadMarkOutcome> mark(
    String id, {
    required String mark,
    ConversationReadState? shown,
  }) async {
    final target = shown ?? state(id);
    if (!supportsManualMark ||
        target == null ||
        !target.canManualMark ||
        target.version == null) {
      return ReadMarkOutcome.ignored;
    }
    final scope = _scope, client = host.client!;
    final revision = _revisions[id] = (_revisions[id] ?? 0) + 1;
    _invalidateFresh(id);
    _reads.remove(id);
    _queuedForce.remove(id);
    final previousWrite = _localWrites[id];
    _localWrites[id] = (through: null, uncertain: false);
    try {
      final next = await client.markReadState(
        id,
        expectedVersion: target.version!,
        seenResultId: target.latestResult?.id,
        mark: mark,
      );
      if (!_finishLocalWrite(id, scope, revision)) {
        if (!_disposed && scope == _scope && _revisions[id] == revision) {
          _states[id] = next.stale;
        }
        return ReadMarkOutcome.ignored;
      }
      _states[id] = next;
      _errors.remove(id);
      if (next.unread) {
        allowVisibleRetry(id);
      }
      if (next.current) {
        _markFresh(id);
      } else {
        _invalidateFresh(id);
      }
      notifyListeners();
      return ReadMarkOutcome.updated;
    } catch (error) {
      final limited =
          _isReadStateRateLimit(error) &&
          !(error is ApiException && error.outcomeUnknown);
      if (!_finishLocalWrite(id, scope, revision, uncertain: !limited)) {
        return ReadMarkOutcome.ignored;
      }
      if (limited) {
        if (previousWrite == null || previousWrite.through == null) {
          _localWrites.remove(id);
        } else {
          _localWrites[id] = previousWrite;
        }
        return ReadMarkOutcome.rateLimited;
      }
      final conflict =
          error is ApiException &&
          !error.outcomeUnknown &&
          error.statusCode == 409 &&
          error.code == 'read_state_conflict';
      await refresh(id, force: true);
      return conflict ? ReadMarkOutcome.conflict : ReadMarkOutcome.uncertain;
    } finally {
      _drainReadBacks();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _readBackPause?.cancel();
    _clearFresh();
    host.removeListener(_sync);
    super.dispose();
  }
}
