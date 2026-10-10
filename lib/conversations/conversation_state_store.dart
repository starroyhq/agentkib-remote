import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/providers.dart';
import '../hosts/host_repository.dart';
import 'conversation_controller.dart';

final conversationStateProvider = Provider((ref) {
  final store = ConversationStateStore(ref.read(hostProvider));
  ref.listen(accountProvider.select((value) => value.identityGeneration), (
    previous,
    next,
  ) {
    if (previous != next) store.clear();
  });
  ref.onDispose(store.dispose);
  return store;
});

/// Process-local only. Credentials and pending request identities retain their
/// existing storage; message bodies and resolved references never go to disk.
class ConversationStateStore {
  ConversationStateStore(this.host) {
    host.addListener(_hostChanged);
  }
  final HostRepository host;
  final _states = <String, ConversationController>{};
  final _recent = <String>[];
  final _attached = <ConversationController>{};
  bool _disposed = false;

  ConversationController acquire(SessionSummary session) {
    _hostChanged();
    final key = '${session.agent}:${session.id}';
    final controller = _states.putIfAbsent(
      key,
      () => ConversationController(host, session),
    );
    // Protect the new state before release triggers history eviction.
    _recent
      ..remove(key)
      ..add(key);
    _attached.add(controller);
    // Only a visible conversation owns a stream.
    for (final previous in _attached.toList()) {
      if (!identical(previous, controller)) release(previous);
    }
    _trimHistory();
    return controller;
  }

  void release(ConversationController controller) {
    if (_disposed) return;
    _attached.remove(controller);
    if (controller.valid) {
      controller.suspend();
    } else {
      controller.dispose();
    }
    _trimHistory();
  }

  void _trimHistory() {
    final keep = _recent.reversed.take(5).toSet();
    for (final entry in _states.entries.toList()) {
      if (keep.contains(entry.key) || _attached.contains(entry.value)) continue;
      entry.value.evictHistory();
      if (!entry.value.hasDraft &&
          !entry.value.hasUncertainSend &&
          entry.value.pending.isEmpty &&
          !entry.value.acting) {
        _states.remove(entry.key);
        _recent.remove(entry.key);
        entry.value.dispose();
      }
    }
  }

  void _hostChanged() {
    if (_disposed) return;
    for (final entry in _states.entries.toList()) {
      if (!entry.value.valid) {
        _states.remove(entry.key);
        _recent.remove(entry.key);
        // The visible page must observe invalidation before its notifier is
        // disposed. Keep its final invalid projection until page release.
        if (!_attached.contains(entry.value)) entry.value.dispose();
      }
    }
  }

  void clear() {
    final states = {..._states.values, ..._attached};
    _states.clear();
    _recent.clear();
    for (final state in states) {
      state.invalidate();
      if (!_attached.contains(state)) state.dispose();
    }
  }

  void dispose() {
    _disposed = true;
    host.removeListener(_hostChanged);
    for (final state in {..._states.values, ..._attached}) {
      state.dispose();
    }
    _states.clear();
    _attached.clear();
  }
}
