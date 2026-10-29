import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../conversations/approval_choices.dart';
import '../conversations/conversation_controller.dart';
import '../core/session_visibility.dart';
import '../hosts/host_repository.dart';
import '../ui/approval_card.dart' show ApprovalDecisionRole;

/// What the person just decided on the inbox, shown briefly once the
/// computer has accepted it.
enum InboxOutcome { allowed, denied, answered }

class InboxDone {
  const InboxDone(this.session, this.outcome, this.scope);
  final SessionSummary session;
  final InboxOutcome outcome;

  /// The scope of an allowed approval, null for a plain decision.
  final String? scope;
}

/// The approvals and questions waiting on the current computer.
///
/// Each waiting conversation in the catalog gets a [ConversationController]
/// without history, so every decision and answer goes through the same
/// control path as the conversation itself: request IDs, the boot ID, the
/// expected revision and the pending-control store. Nothing here retries a
/// control; an unknown outcome leaves a pending control to verify.
///
/// At most [limit] conversations are followed, newest first. Each costs one
/// live read, one capability read, one pending reconciliation and one event
/// stream. The set follows the catalog, which the computer invalidates when
/// controls change; resuming the app and pulling to refresh reload them.
///
/// The catalog marks a waiting conversation only when the computer observes
/// it live, and current computers leave the mark out altogether. Without it
/// the inbox checks the newest readable conversations itself, within the
/// same [limit]: a checked conversation counts and shows only once its live
/// state holds an approval or a question.
class InboxController extends ChangeNotifier with WidgetsBindingObserver {
  InboxController(this.host) {
    host.addListener(_sync);
    WidgetsBinding.instance.addObserver(this);
    _sync();
  }

  static const limit = 6;
  static const doneDuration = Duration(seconds: 3);

  final HostRepository host;
  final _sessions = <String, ConversationController>{};
  final _done = <Object, InboxDone>{};
  final _doneTimers = <Object, Timer>{};
  int? _generation;
  int _waiting = 0;

  /// Followed conversations the computer did not report on.
  final _checking = <String>{};
  bool _unreported = false;
  bool _foreground = true;
  bool _disposed = false;

  /// Conversations being followed, in catalog order (newest first).
  List<ConversationController> get sessions => _sessions.values.toList();

  /// Waiting conversations beyond [limit], handled from the conversation.
  int get overflow => _waiting > limit ? _waiting - limit : 0;

  /// The computer did not report whether some conversations wait for you, so
  /// only the newest of them are checked.
  bool get unreported => _unreported;

  /// Whether [controller] follows a conversation only to check it.
  bool checking(ConversationController controller) =>
      _checking.contains(controller.session.id);

  /// Conversations whose live state holds an open approval or question, for
  /// lists that cannot rely on the catalog's mark.
  Set<String> get waitingSessionIds => {
    for (final c in _sessions.values)
      if (_hasOpenRequest(c)) c.session.id,
  };

  bool _hasOpenRequest(ConversationController c) {
    bool open(Object requestId) =>
        !_done.containsKey((c.session.id, requestId));
    final live = c.live;
    return live != null &&
        (live.approvals.any((v) => open(v.requestId)) ||
            live.questions.any((v) => open(v.requestId)));
  }

  /// Whether there is anything to show under "Needs you".
  bool get hasItems =>
      _done.isNotEmpty ||
      host.pending.isNotEmpty ||
      overflow > 0 ||
      _sessions.values.any(
        (c) => c.live == null
            // A conversation that was only being checked is not waiting.
            ? c.error != null && !checking(c)
            : c.live!.approvals.isNotEmpty || c.live!.questions.isNotEmpty,
      );

  /// A followed conversation is still loading its live state.
  bool get loading =>
      _sessions.values.any((c) => c.live == null && c.error == null);

  /// Decisions accepted in the last few seconds, keyed by their request.
  Map<Object, InboxDone> get done => Map.unmodifiable(_done);

  /// Approvals, questions and operations to verify. A conversation counts
  /// once until its live state has loaded, and so does each one beyond
  /// [limit]. A decision the computer has accepted no longer counts, even
  /// before its live state drops the request.
  int get count =>
      host.pending.length +
      _sessions.values.fold<int>(0, (sum, c) {
        final live = c.live;
        if (live == null) {
          return sum + (c.valid && c.error == null && !checking(c) ? 1 : 0);
        }
        bool open(Object requestId) =>
            !_done.containsKey((c.session.id, requestId));
        return sum +
            live.approvals.where((v) => open(v.requestId)).length +
            live.questions.where((v) => open(v.requestId)).length;
      }) +
      overflow;

  void _sync() {
    if (_disposed) return;
    if (_generation != host.generation ||
        host.access?.approved != true ||
        host.catalogIsStale) {
      _generation = host.generation;
      _clear();
    }
    if (host.access?.approved != true ||
        host.client == null ||
        host.catalogIsStale) {
      _notify();
      return;
    }
    int newest(SessionSummary a, SessionSummary b) =>
        (b.updatedAt ?? DateTime(1970)).compareTo(
          a.updatedAt ?? DateTime(1970),
        );
    final visible = (host.catalog?.sessions ?? const <SessionSummary>[]).where(
      (v) => isSessionVisible(v) && !host.isSessionExcluded(v.id),
    );
    final waiting = visible.where((v) => v.pendingInteraction).toList()
      ..sort(newest);
    final unreported =
        visible
            .where(
              (v) => !v.reportsPendingInteraction && v.readable && !v.archived,
            )
            .toList()
          ..sort(newest);
    _waiting = waiting.length;
    _unreported = unreported.isNotEmpty;
    final followed = [...waiting, ...unreported].take(limit);
    final keep = {for (final v in followed) v.id: v};
    _checking
      ..clear()
      ..addAll([
        for (final v in followed)
          if (!v.reportsPendingInteraction) v.id,
      ]);
    for (final id in _sessions.keys.toList()) {
      if (!keep.containsKey(id) || !_sessions[id]!.valid) {
        _sessions.remove(id)!
          ..removeListener(_notify)
          ..dispose();
      }
    }
    final next = <String, ConversationController>{};
    for (final entry in keep.entries) {
      var controller = _sessions[entry.key];
      if (controller == null) {
        controller = ConversationController(
          host,
          entry.value,
          loadHistory: false,
        )..addListener(_notify);
        if (_foreground) unawaited(controller.initialize());
      }
      next[entry.key] = controller;
    }
    _sessions
      ..clear()
      ..addAll(next);
    _notify();
  }

  void _clear() {
    for (final controller in _sessions.values) {
      controller
        ..removeListener(_notify)
        ..dispose();
    }
    _sessions.clear();
    for (final timer in _doneTimers.values) {
      timer.cancel();
    }
    _doneTimers.clear();
    _done.clear();
    _waiting = 0;
    _checking.clear();
    _unreported = false;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Like the conversation page: streams stop while the app is hidden, and
  /// coming back recovers each conversation through
  /// [ConversationController.resume], which waits for the host to restore
  /// its route before reading the live state again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _foreground = false;
      for (final controller in _sessions.values) {
        controller.suspend();
      }
    } else if (state == AppLifecycleState.resumed && !_foreground) {
      _foreground = true;
      for (final controller in _sessions.values.toList()) {
        if (controller.valid) unawaited(controller.resume());
      }
    }
  }

  Future<void> _reload() async {
    for (final controller in _sessions.values.toList()) {
      if (controller.valid) unawaited(controller.initialize());
    }
  }

  /// Reloads the catalog, then every followed conversation.
  Future<void> refresh() async {
    await host.refresh();
    if (_disposed) return;
    await _reload();
  }

  /// Sends [choice] for [approval] through [controller]. Callers confirm a
  /// broad grant first; [ApprovalChoice.broad] marks it confirmed here.
  Future<ControlResult> approve(
    ConversationController controller,
    Approval approval,
    ApprovalChoice choice,
  ) => _control(
    controller,
    approval.requestId,
    choice.role == ApprovalDecisionRole.deny
        ? InboxOutcome.denied
        : InboxOutcome.allowed,
    choice.scope,
    () => controller.approve(
      approval,
      decision: choice.decision,
      nativeDecision: choice.nativeDecision,
      confirmExtendedScope: choice.broad,
    ),
  );

  Future<ControlResult> answer(
    ConversationController controller,
    UserQuestionRequest question,
    Map<String, List<String>> answers,
  ) => _control(
    controller,
    question.requestId,
    InboxOutcome.answered,
    null,
    () => controller.answer(question, answers),
  );

  Future<ControlResult> _control(
    ConversationController controller,
    Object requestId,
    InboxOutcome outcome,
    String? scope,
    Future<ControlResult> Function() action,
  ) async {
    final generation = host.generation;
    try {
      final result = await action();
      if (!_disposed &&
          generation == host.generation &&
          controller.valid &&
          result.accepted) {
        final key = (controller.session.id, requestId);
        _doneTimers.remove(key)?.cancel();
        _done[key] = InboxDone(controller.session, outcome, scope);
        _doneTimers[key] = Timer(doneDuration, () {
          _doneTimers.remove(key);
          if (_done.remove(key) != null) _notify();
        });
        _notify();
      }
      return result;
    } finally {
      // An unknown outcome is recorded by the client; show it to verify.
      if (!_disposed && generation == host.generation) {
        unawaited(host.refreshPending().catchError((Object _) {}));
      }
    }
  }

  /// Checks the receipts of operations whose outcome is unknown, then
  /// reloads the followed conversations. Nothing is sent again.
  Future<void> verify() async {
    await host.reconcile();
    if (!_disposed) await _reload();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _clear();
    _disposed = true;
    host.removeListener(_sync);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

final inboxProvider = ChangeNotifierProvider<InboxController>((ref) {
  final controller = InboxController(ref.watch(hostProvider.notifier));
  return controller;
});
