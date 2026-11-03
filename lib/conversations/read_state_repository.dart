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
  ReadStateRepository(this.host, {int Function()? accountGeneration})
    : _accountGeneration = accountGeneration ?? (() => 0) {
    host.addListener(_sync);
    _lastAccount = _accountGeneration();
    _sync();
  }
  final HostRepository host;
  final int Function() _accountGeneration;
  final _states = <String, ConversationReadState>{};
  final _errors = <String, Object>{};
  final _unsupported = <String>{};
  final _reads = <String, Future<ConversationReadState?>>{};
  final _revisions = <String, int>{};
  final _observed = <String, int>{};
  final _attempted = <(String, String, String?)>{};
  Object? _identity;
  ConversationCatalog? _catalog;
  ConversationCatalog? _blockedCatalog;
  int? _lastAccount;
  Timer? _timer;
  bool _disposed = false;

  Object get _scope => (
    host.generation,
    host.current?.address,
    host.access?.bootId,
    host.access?.device?.id,
    _accountGeneration(),
  );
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

  void reset({bool requireFreshCatalog = true}) {
    _states.clear();
    _errors.clear();
    _unsupported.clear();
    _reads.clear();
    _revisions.clear();
    _attempted.clear();
    _catalog = null;
    _blockedCatalog = requireFreshCatalog ? host.catalog : null;
    _lastAccount = _accountGeneration();
    _identity = _scope;
    if (!_disposed) notifyListeners();
  }

  void _sync() {
    if (_disposed) return;
    if (_identity != _scope) {
      reset(requireFreshCatalog: _lastAccount != _accountGeneration());
    }
    if (_blockedCatalog != null && identical(_blockedCatalog, host.catalog)) {
      return;
    }
    _blockedCatalog = null;
    if (!current) {
      var changed = false;
      // Disk directories contain only a safe stale projection. Retain that
      // knowledge on cold start, without turning it into an authorized read.
      for (final session
          in host.catalog?.sessions ?? const <SessionSummary>[]) {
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
    if (identical(_catalog, host.catalog)) return;
    _catalog = host.catalog;
    var changed = false;
    for (final session in host.catalog?.sessions ?? const <SessionSummary>[]) {
      try {
        final incoming = session.readState;
        if (incoming == null) continue;
        final old = _states[session.id];
        if (old == null) {
          _states[session.id] = incoming;
          changed = true;
        } else if (!sameJson(old.json, incoming.json)) {
          // A catalog request may have started before a visible ACK. Read back
          // independently rather than letting that old directory restore unread.
          unawaited(refresh(session.id));
        }
      } catch (error) {
        _errors[session.id] = error;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  Future<ConversationReadState?> refresh(String id, {bool force = false}) {
    if (!current || unsupported(id)) return Future.value(state(id));
    if (!force) {
      final flight = _reads[id];
      if (flight != null) return flight;
    }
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
        } else {
          _states[id] = next;
          _errors.remove(id);
        }
        _unsupported.remove(id);
      } catch (error) {
        if (!valid()) return state(id);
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

  Future<void> acknowledge(String id, ConversationReadState shown) async {
    final cached = state(id);
    if (!current ||
        !shown.current ||
        !shown.unread ||
        cached?.version != shown.version ||
        !cached!.current) {
      return;
    }
    final key = (id, shown.version!, shown.latestResult?.id);
    if (!_attempted.add(key)) return;
    final scope = _scope, client = host.client!;
    final revision = _revisions[id] = (_revisions[id] ?? 0) + 1;
    _reads.remove(id);
    bool valid() =>
        !_disposed &&
        scope == _scope &&
        current &&
        identical(client, host.client) &&
        _revisions[id] == revision;
    try {
      final next = await client.acknowledgeReadState(
        id,
        expectedVersion: shown.version!,
        seenResultId: shown.latestResult?.id,
      );
      if (!valid()) return;
      _states[id] = next;
      _errors.remove(id);
      notifyListeners();
    } catch (_) {
      if (!valid()) return;
      // Conflict, unknown transport outcome, and explicit failure all recover
      // with GET. Ordinary rebuilds and catalog notifications cannot replay it.
      await refresh(id, force: true);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    host.removeListener(_sync);
    super.dispose();
  }
}
