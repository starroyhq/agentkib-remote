import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:go_router/go_router.dart';

import '../core/strings.dart';
import '../ui/common.dart';
import '../ui/duo_layout.dart';
import 'advanced_screen.dart';
import 'conversation_controller.dart';
import 'new_conversation_screen.dart';
import 'conversation_menu.dart';
import 'conversation_status.dart';

/// Whether [c] is currently owned by a terminal Claude Code session.
bool isTerminalClaudeSession(ConversationController c) =>
    c.session.agent == 'claude-code' && c.live?.isTerminalClaude == true;

/// Whether this device can take over a terminal Claude Code session right now.
bool isTerminalHandoverReady(ConversationController c) =>
    isTerminalClaudeSession(c) &&
    c.live?.remoteTerminalHandoverAvailable == true &&
    c.canControl &&
    c.host.access?.device?.send == true &&
    c.host.access?.device?.advancedControl == true;

/// Availability of terminal takeover on [c]. Disabled state is shown by
/// dimming the button without extra explanatory prose (U16 / U68).
class TerminalHandoverAvailability {
  const TerminalHandoverAvailability({required this.canHandover});

  final bool canHandover;
}

TerminalHandoverAvailability terminalHandoverAvailability(
  ConversationController c,
) => TerminalHandoverAvailability(canHandover: isTerminalHandoverReady(c));

/// Shared destructive confirmation + handover-terminal dispatch used by both
/// conversation menus and terminal-occupied approval/question cards.
Future<void> confirmAndHandoverTerminal(
  BuildContext context,
  ConversationController c, {
  String? title,
}) async {
  final live = c.live, bootId = c.host.access?.bootId;
  if (live == null || !isTerminalHandoverReady(c)) return;
  final s = context.strings;
  if (!await confirmAction(
        context,
        title ?? s.terminalHandover,
        s.terminalHandoverConfirmation,
        destructive: true,
      ) ||
      !context.mounted ||
      !isTerminalHandoverReady(c) ||
      c.host.access?.bootId != bootId ||
      c.live?.revision != live.revision ||
      c.live?.turnId != live.turnId ||
      c.live?.json['runtimeBootId'] != live.json['runtimeBootId']) {
    return;
  }
  final result = await perform(
    context,
    () => c.commandAction(
      'handover-terminal',
      parameters: {'handoffConfirmed': true},
    ),
  );
  if (c.valid && result?.accepted == true) {
    await c.initialize();
  }
}

/// The actions of a conversation beyond sending: settings, goal, queue,
/// rename, archive, fork and execution ownership. The conversation's "More"
/// menu and its sheets share one instance per conversation page.
///
/// Every action is checked again immediately before dispatch
/// ([advancedActionAvailable]) and carries the revision it was read at.
/// Nothing here retries an action whose outcome is unknown.
class ConversationControls extends ChangeNotifier {
  ConversationControls(this.c) {
    _observedQueueReadKey = _queueReadKey;
    _observedLiveRevision = c.live?.revision;
    _syncQueuePauseGeneration();
    c.addListener(_changed);
  }

  final ConversationController c;
  SessionQueue? queue;
  int? queueRevision;
  Object? error, inspection;
  bool? managedReconciled;
  bool loading = false;
  bool reconcilingManaged = false;
  bool resumingQueue = false;
  bool staleAction = false;
  String? _resumeScope;
  bool _hadScheduleReconcile = false;
  int _queuePauseGeneration = 0;
  SessionQueue? _observedPendingSnapshot;
  bool _queuePauseObserved = false;
  int? _observedScheduleRevision;
  int _epoch = 0;
  late (int, int?, String?) _observedQueueReadKey;
  int? _observedLiveRevision;
  Timer? _quietQueueRead;
  bool _queueReadFailed = false;
  bool _disposed = false;

  static const _queueQuietPeriod = Duration(milliseconds: 400);

  // Queue/receipt invalidation and stream baselines advance queueChanges.
  // Live revisions also advance on output frames, which do not change the queue.
  (int, int?, String?) get _queueReadKey =>
      (c.queueChanges, schedule?.revision, c.live?.turnId);

  bool get supported =>
      AgentKibClient.controlledAgents.contains(c.session.agent);
  bool has(String feature) =>
      c.capabilities?.features.containsKey(feature) == true;
  bool allowed(String action, {int? revision}) =>
      (!action.startsWith('queue-') ||
          queueReadable && queueOffers(action.substring('queue-'.length))) &&
      advancedActionAvailable(c, action, readRevision: revision);

  bool _creatingConversation = false;

  bool get canCreateInWorkspace {
    final host = c.host;
    final session = c.session;
    return c.valid &&
        !_creatingConversation &&
        canCreateConversation(host) &&
        newSessionAgents.contains(session.agent) &&
        host.access?.disabledProviderIds.contains(session.agent) != true &&
        host.catalog?.workspaces?.any(
              (workspace) => workspace.id == session.workspaceId,
            ) ==
            true;
  }

  Future<void> createInWorkspace(BuildContext context) async {
    if (_disposed || !canCreateInWorkspace) return;
    _creatingConversation = true;
    notifyListeners();
    try {
      await createConversation(
        context,
        c.host,
        agent: c.session.agent,
        workspaceId: c.session.workspaceId,
      );
    } finally {
      _creatingConversation = false;
      if (!_disposed) notifyListeners();
    }
  }

  bool _headerMenuOpen = false;

  Future<void> openHeaderMenu(
    BuildContext context,
    BuildContext anchor, {
    required ContextUsageWatch usage,
  }) async {
    if (_headerMenuOpen || !c.valid) return;
    _headerMenuOpen = true;
    try {
      await showConversationMenu(
        context,
        anchorContext: anchor,
        controls: this,
        usage: usage,
      );
    } finally {
      _headerMenuOpen = false;
    }
  }

  /// The catalog's current entry, which reflects a rename or an archive.
  SessionSummary get session =>
      c.host.catalog?.sessions
          .where((item) => item.id == c.session.id)
          .firstOrNull ??
      c.session;

  SessionCapabilities? get _queueCapabilities {
    final capabilities = c.capabilities;
    return capabilities?.sessionId == c.session.id ? capabilities : null;
  }

  bool queueOffers(String action) {
    final capabilities = _queueCapabilities;
    if (capabilities == null) return false;
    final actions = capabilities.queueActions;
    if (actions != null) return actions.contains(action);
    // Only legacy hosts may offer resume through the feature flag alone.
    if (action == 'resume' && capabilities.stopPausesQueue) return false;
    return capabilities.features.containsKey('queue-$action') ||
        c.session.agent == 'codex' && {'list', 'start'}.contains(action);
  }

  bool get queueReadable {
    final capabilities = _queueCapabilities, access = c.host.access;
    if (!c.valid || capabilities == null || access?.approved != true) {
      return false;
    }
    final registered = capabilities.queueActions;
    if (registered != null && !registered.contains('list')) return false;
    final list = capabilities.features['queue-list'];
    final device = access?.device;
    if (device?.advancedControl != true) {
      // LAN Codex exposes only the sending device's own owner-wait item.
      return list?.available == true &&
          device?.send == true &&
          c.session.agent == 'codex' &&
          c.client.connection.isLan;
    }
    if (list != null) return list.available;
    // Earlier Codex hosts offered the read to approved advanced devices;
    // earlier managed hosts reported queue mutations before queue-list.
    return registered == null &&
        (c.session.agent == 'codex' ||
            [
              'queue-add',
              'queue-resume',
              'queue-pause',
            ].any(capabilities.allows));
  }

  bool get goalReadable =>
      c.session.agent == 'codex' ||
      ['goal', 'goal-set', 'goal-pause', 'goal-resume', 'goal-clear'].any(has);

  bool get settingsReadable =>
      c.session.agent == 'codex' || has('settings-state') || has('settings');

  bool pendingItem(QueueItem item) =>
      item.id.isNotEmpty && item.status == 'pending';

  List<QueueItem> get pendingQueue =>
      queueReadable ? queue?.items.where(pendingItem).toList() ?? const [] : [];
  bool get queueHasVisibleItems =>
      c.valid && queueReadable && queue?.items.isNotEmpty == true;

  bool get queueFresh =>
      queueReadable &&
      !loading &&
      error == null &&
      queueRevision != null &&
      queueRevision == c.live?.revision;

  bool get canRetryQueueRead {
    if (!_queueReadFailed ||
        loading ||
        !queueReadable ||
        !c.connected ||
        c.connectionRestoring ||
        c.writerRestartRequired ||
        c.live?.executionMode == 'claude-managed' &&
            c.live?.status == 'outcome-unknown') {
      return false;
    }
    return switch (error) {
      ApiException(code: 'queue_too_large') => false,
      ApiException(statusCode: 401 || 403) => false,
      _ => error != null,
    };
  }

  /// Null means this device could not verify the queue. An own-item LAN
  /// projection cannot establish that the session's queue is empty.
  bool? get hasPendingQueue {
    final snapshot = queue;
    if (snapshot == null ||
        c.host.access?.device?.advancedControl != true ||
        !queueFresh ||
        snapshot.json['available'] == false ||
        snapshot.json['data'] is! List) {
      return null;
    }
    if (snapshot.items.any((item) => item.status != 'dispatched')) return true;
    if (snapshot.json['complete'] == false ||
        snapshot.json['nextCursor'] != null) {
      return null;
    }
    return false;
  }

  bool _reorderable(QueueItem item) =>
      pendingItem(item) &&
      item.action('reorder')?.available != false &&
      // Legacy /codex/queue identifies owner-wait items through update.
      item.action('update')?.reason != 'codex-waiting-for-owner';

  List<String> moveUpOrder(SessionQueue snapshot, String id) {
    final ids = snapshot.items.where(_reorderable).map((v) => v.id).toList();
    final index = ids.indexOf(id);
    if (index <= 0) return const [];
    final above = ids[index - 1];
    ids[index - 1] = id;
    ids[index] = above;
    return ids;
  }

  bool queueItemAllows(QueueItem item, String action) {
    if (item.id.isEmpty) return false;
    final projected = item.action(action)?.available;
    return switch (action) {
      'delete' => projected ?? pendingItem(item),
      'update' =>
        pendingItem(item) && !item.containsAttachments && projected != false,
      // A managed queue requires a per-item grant; the native DSH bridge
      // reports the common steer capability for all its pending items.
      'steer' =>
        pendingItem(item) &&
            (projected ?? _queueCapabilities?.executionMode == 'dsh-follower'),
      _ => false,
    };
  }

  bool get managed =>
      c.live?.executionMode == 'codex-managed' ||
      c.live?.executionMode == 'claude-managed' && c.live?.status != 'released';
  bool get terminalClaude => isTerminalClaudeSession(c);
  bool get terminalHandoverReady => isTerminalHandoverReady(c);

  /// Whether the host advertises that a person-initiated stop also pauses this
  /// session's host-managed queue (`features["stop-pauses-queue"]`).
  /// Compatibility: Older hosts omit the stop-pauses-queue feature.
  bool get stopPausesQueue => _queueCapabilities?.stopPausesQueue == true;

  /// Latest queue schedule projection from live state or capabilities.
  SessionSchedule? get schedule =>
      resolveSessionSchedule(c.live, _queueCapabilities);

  String get _scheduleScope =>
      '${c.host.access?.bootId ?? ''}|${c.host.access?.device?.id ?? ''}|'
      '${c.session.id}|${schedule?.revision ?? ''}|${isQueuePaused ? 1 : 0}|'
      '${pausedQueueReason ?? ''}';

  /// Whether the last explicit `queue-resume` attempt for the current paused
  /// schedule/queue scope failed with a definite (non-unknown) error.
  bool get resumeQueueFailed =>
      !resumingQueue && _resumeScope != null && _resumeScope == _scheduleScope;

  /// Strictly monotonic, never-reused sequence number for the active paused
  /// queue batch across both scheduled and unscheduled (legacy) projections.
  ///
  /// Advances synchronously before any frame repaints whenever a verified
  /// snapshot confirms the pause ended, a new turn or schedule revision
  /// supersedes it, or the visible pending queue substantively changes (order,
  /// identity, text, attachments, completeness, or pagination cursor), while
  /// remaining stable across equivalent same-batch rereads.
  int get queuePauseGeneration => _queuePauseGeneration;

  void _syncQueuePauseGeneration() {
    var advanced = false;
    void advanceOnce() {
      if (!advanced) {
        _queuePauseGeneration++;
        advanced = true;
      }
    }

    final currentQueue = c.valid ? queue : null;
    final observedQueue = _observedPendingSnapshot;
    if (currentQueue == null) {
      if (observedQueue != null) {
        _observedPendingSnapshot = null;
        advanceOnce();
      }
    } else if (observedQueue == null) {
      if (_observedScheduleRevision != null && schedule == null) {
        advanceOnce();
      }
      _observedPendingSnapshot = currentQueue;
    } else if (!identical(observedQueue, currentQueue)) {
      if (!_sameObservedPendingContent(observedQueue, currentQueue)) {
        advanceOnce();
      }
      _observedPendingSnapshot = currentQueue;
    }

    if (!c.valid ||
        queuePauseEnded ||
        c.live?.status == 'running' ||
        c.live?.turnId != null) {
      if (_queuePauseObserved) {
        _queuePauseObserved = false;
        _observedScheduleRevision = null;
        advanceOnce();
      }
      return;
    }
    if (isQueuePaused) {
      final rev = schedule?.revision;
      if (_queuePauseObserved &&
          _observedScheduleRevision != null &&
          rev != null &&
          rev != _observedScheduleRevision) {
        advanceOnce();
      }
      _queuePauseObserved = true;
      if (rev != null) {
        _observedScheduleRevision = rev;
      }
    }
  }

  /// Only a verified snapshot can retire a pause. Temporary loss of actions
  /// (refresh, takeover or reconciliation) does not establish that it ended.
  bool get queuePauseEnded {
    if (schedule?.paused == false) return true;
    final pending = hasPendingQueue;
    if (pending == null) return false;
    final paused = schedule?.paused ?? (queue!.paused || queue!.requiresResume);
    return !paused ||
        (!pending && pausedQueueReason != 'scheduled-input-unconfirmed');
  }

  /// Whether the session's queue is currently paused (excluding released,
  /// reconciliation-blocked, or takeover-unconfirmed states).
  bool get isQueuePaused {
    final s = schedule;
    final live = c.live;
    final q = queue;
    final liveClearedSchedule =
        live != null &&
        live.json.containsKey('schedule') &&
        live.json['schedule'] == null;
    final paused = s != null
        ? s.paused
        : (q != null &&
              (q.paused || q.requiresResume) &&
              (!liveClearedSchedule || queueFresh));
    if (!paused) return false;
    if (s?.requiresReconcile == true) return false;
    if (s?.reason == 'released' || live?.status == 'released') return false;
    if (live?.leaseReason == 'takeover-unconfirmed') return false;
    return true;
  }

  /// Pause reason from the schedule or latest queue snapshot, if any.
  String? get pausedQueueReason => schedule?.reason ?? queue?.reason;

  /// Whether the queue is paused waiting on an armed automatic quota
  /// continuation (`usage-limit` with `continueAt != null`).
  bool get isScheduledQuotaContinuation =>
      pausedQueueReason == 'usage-limit' &&
      c.live?.usageLimit?.continueAt != null;

  /// Visual paused styling for [QueueDock]: active whenever the queue is
  /// paused (including armed `continueAt` quota wait).
  bool get isQueuePausedVisual => isQueuePaused;

  /// Whether this device currently holds approved advanced-control access for
  /// queue resumption (independent of in-flight `resumingQueue`).
  bool get hasQueueResumeAccess =>
      c.valid &&
      c.host.access?.approved == true &&
      c.host.access?.device?.advancedControl == true &&
      c.host.access?.experimentalEnabled == true;

  /// Single source of truth shared by [QueueDock], [ChatComposer], and Slot B
  /// deduplication for whether this session's paused queue is currently
  /// manually resumable by this device.
  ///
  /// Intentionally independent of draft content and active turn state so
  /// composer recovery ownership never flickers while typing or sending.
  bool get isQueueResumable {
    if (!isQueuePaused || isScheduledQuotaContinuation) return false;
    if (!hasQueueResumeAccess) return false;
    final reason = pausedQueueReason;
    final hasPending = hasPendingQueue;
    if (hasPending != true && reason != 'scheduled-input-unconfirmed') {
      return false;
    }
    return canResumeSchedule;
  }

  /// Whether this device may dispatch `managedAction('reconcile')` now.
  /// Requires a matching session capability snapshot (D6 §2.4): missing,
  /// cross-session, or empty-feature snapshots never enable reconciliation.
  /// Honors `capabilities.features['reconcile']` whenever declared, requires
  /// explicit declaration on `#514` schedule-capable hosts, and preserves
  /// compatibility only for older hosts that return non-empty matching-session
  /// capabilities without the newer `reconcile` / `schedule` fields.
  bool get canReconcileManaged {
    if (!c.valid ||
        c.acting ||
        reconcilingManaged ||
        !managed ||
        c.host.access?.device?.manage != true ||
        c.host.access?.experimentalEnabled != true ||
        !c.client.supportsControl) {
      return false;
    }
    final capabilities = _queueCapabilities;
    if (capabilities == null || capabilities.features.isEmpty) return false;
    if (capabilities.features.containsKey('reconcile')) {
      return capabilities.allows('reconcile');
    }
    if (schedule != null) return false;
    return true;
  }

  /// Whether this device may dispatch `queue-resume` against the current
  /// [LiveState.revision] for a paused schedule.
  bool get canResumeSchedule {
    if (resumingQueue || !isQueuePaused || isScheduledQuotaContinuation) {
      return false;
    }
    if (!queueOffers('resume')) return false;
    return advancedActionAvailable(
      c,
      'queue-resume',
      readRevision: c.live?.revision,
    );
  }

  void _changed() {
    if (_disposed) return;
    if (!c.valid) {
      ++_epoch;
      queue = null;
      queueRevision = null;
      loading = false;
      reconcilingManaged = false;
      resumingQueue = false;
      _resumeScope = null;
      inspection = null;
      managedReconciled = null;
      _hadScheduleReconcile = false;
    }
    final scheduleReconcile =
        schedule?.paused == true && schedule!.requiresReconcile;
    if (_hadScheduleReconcile &&
        !scheduleReconcile &&
        managedReconciled == false) {
      managedReconciled = null;
    }
    _hadScheduleReconcile = scheduleReconcile;
    if (!queueReadable && queue != null) {
      ++_epoch;
      queue = null;
      queueRevision = null;
      loading = false;
    }
    final key = _queueReadKey;
    final liveRevision = c.live?.revision;
    final revisionChanged = liveRevision != _observedLiveRevision;
    _observedLiveRevision = liveRevision;
    if (key != _observedQueueReadKey) {
      _observedQueueReadKey = key;
      queueRevision = null;
      _quietQueueRead?.cancel();
      if (queueReadable && c.connected && !loading) {
        unawaited(load(capabilities: false));
      }
    } else if (revisionChanged || !queueHasVisibleItems) {
      _scheduleQuietQueueRead();
    }
    _syncQueuePauseGeneration();
    notifyListeners();
  }

  bool get _needsQuietQueueRead =>
      !_disposed &&
      !loading &&
      error == null &&
      queueHasVisibleItems &&
      c.connected &&
      c.live != null &&
      queueRevision != c.live?.revision;

  void _scheduleQuietQueueRead() {
    _quietQueueRead?.cancel();
    if (!_needsQuietQueueRead) return;
    // Mutations still need the current live revision, even if only output
    // advanced it. Wait for a pause instead of reading on every frame.
    _quietQueueRead = Timer(_queueQuietPeriod, () {
      if (_needsQuietQueueRead) unawaited(load(capabilities: false));
    });
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Reads the capabilities and, when the conversation has one, the queue.
  /// The conversation page reads the capabilities itself and passes
  /// [capabilities] false when it only needs the queue.
  Future<void> load({bool capabilities = true}) async {
    if (_disposed || !c.valid || !supported || !c.client.supportsControl) {
      return;
    }
    _quietQueueRead?.cancel();
    final current = ++_epoch;
    loading = true;
    error = null;
    _queueReadFailed = false;
    staleAction = false;
    _notify();
    var readingQueue = false;
    try {
      if (capabilities) await c.refreshCapabilities();
      if (_disposed || current != _epoch || !c.valid) return;
      while (queueReadable) {
        final revision = c.live?.revision, key = _queueReadKey;
        readingQueue = true;
        final result = await c.client.sessionQueue(
          c.session.id,
          agent: c.session.agent,
        );
        if (_disposed || current != _epoch || !queueReadable) return;
        if (key != _queueReadKey) continue;
        if (result.sessionId != null && result.sessionId != c.session.id) {
          queue = null;
          queueRevision = null;
          throw const ApiException('invalid_response');
        }
        queue = result;
        queueRevision = revision == c.live?.revision ? revision : null;
        break;
      }
    } catch (e) {
      if (!_disposed && current == _epoch && c.valid) {
        error = e;
        _queueReadFailed = readingQueue;
      }
    } finally {
      if (!_disposed && current == _epoch) {
        loading = false;
        // A later pause can reuse the same reason without a schedule revision.
        // Retire even an in-flight attempt so a late failure cannot revive it.
        if (_resumeScope != null && queuePauseEnded) _resumeScope = null;
        _syncQueuePauseGeneration();
        _scheduleQuietQueueRead();
        _notify();
      }
    }
  }

  /// Sends [action] after checking it again. Rename, archive and fork reload
  /// the catalog; archiving returns to the list and forking opens the fork.
  Future<ControlResult?> run(
    BuildContext context,
    String action, {
    JsonMap parameters = const {},
    int? revision,
    bool composerCommand = false,
  }) async {
    if (!allowed(action, revision: revision)) return null;
    final run = composerCommand ? c.runComposerAction : c.run;
    final result = await perform(
      context,
      () => run((ctx) {
        if (revision != null && ctx.expectedRevision != revision) {
          throw const ApiException(
            'stale_revision',
            controlOutcome: 'not-dispatched',
          );
        }
        return c.client.sessionAction(
          action,
          ctx,
          agent: c.session.agent,
          parameters: parameters,
        );
      }),
      errorMessage: (e) => e is ApiException && e.outcomeUnknown
          ? null
          : context.strings.errorText(e),
    );
    if (!context.mounted || _disposed || !c.valid || result == null) {
      return null;
    }
    if (action == 'inspect') {
      inspection = result.context;
      _notify();
    }
    if ({'rename', 'archive', 'unarchive', 'fork'}.contains(action)) {
      await perform(context, c.host.refresh);
      if (!context.mounted || !c.valid) return result;
      if (action == 'archive') {
        context.go('/sessions');
        return result;
      }
      if (action == 'fork' &&
          result.sessionId != null &&
          result.sessionId != c.session.id) {
        final session = c.host.catalog?.sessions
            .where((item) => item.id == result.sessionId)
            .firstOrNull;
        context.go(
          '/conversation/${Uri.encodeComponent(result.sessionId!)}',
          extra: session,
        );
        return result;
      }
    }
    await load();
    return result;
  }

  /// Dispatches a queue action only against the snapshot the person saw.
  Future<void> runQueue(
    BuildContext context,
    SessionQueue snapshot,
    String action, {
    JsonMap parameters = const {},
    int? expectedPauseGeneration,
  }) async {
    if (expectedPauseGeneration != null &&
        expectedPauseGeneration != _queuePauseGeneration) {
      return;
    }
    if (!identical(snapshot, queue) || !queueFresh) {
      _showStaleQueue(context);
      return;
    }
    await run(context, action, parameters: parameters, revision: queueRevision);
  }

  /// Resumes a paused legacy queue (older host without `schedule`) from a
  /// button built against [snapshot]. Accepts an equivalent same-batch reread
  /// that completed before repaint, while rejecting batch switches, pending
  /// item changes, stale reads, or lost eligibility.
  Future<void> resumeLegacyQueue(
    BuildContext context,
    SessionQueue snapshot, {
    required String expectedSessionId,
    required int expectedGeneration,
  }) async {
    if (_disposed ||
        !c.valid ||
        c.session.id != expectedSessionId ||
        stopPausesQueue ||
        expectedGeneration != _queuePauseGeneration) {
      return;
    }
    final current = queue;
    final currentRevision = queueRevision;
    if (current == null ||
        !queueFresh ||
        currentRevision == null ||
        !(current.paused || current.requiresResume) ||
        !current.items.any(pendingItem)) {
      _showStaleQueue(context);
      return;
    }
    if (!identical(snapshot, current) &&
        !_samePendingQueueSnapshot(snapshot, current)) {
      _showStaleQueue(context);
      return;
    }
    final activeSchedule = schedule;
    if (activeSchedule != null) {
      if (!activeSchedule.paused || !canResumeSchedule) {
        _showStaleQueue(context);
        return;
      }
      await resumeSchedule(context, expectedPauseGeneration: expectedGeneration);
      return;
    }
    if (!allowed('queue-resume', revision: currentRevision)) {
      _showStaleQueue(context);
      return;
    }
    await run(context, 'queue-resume', revision: currentRevision);
  }

  bool _sameObservedPendingContent(SessionQueue a, SessionQueue b) {
    if (a.sessionId != b.sessionId ||
        a.paused != b.paused ||
        a.requiresResume != b.requiresResume ||
        a.reason != b.reason ||
        a.json['complete'] != b.json['complete'] ||
        a.json['nextCursor'] != b.json['nextCursor']) {
      return false;
    }
    final pendingA = a.items.where(pendingItem).toList();
    final pendingB = b.items.where(pendingItem).toList();
    if (pendingA.length != pendingB.length) return false;
    for (var i = 0; i < pendingA.length; i++) {
      final x = pendingA[i], y = pendingB[i];
      if (x.id != y.id ||
          x.status != y.status ||
          x.text != y.text ||
          x.hasAttachments != y.hasAttachments ||
          !listEquals(x.attachmentIds, y.attachmentIds)) {
        return false;
      }
    }
    return true;
  }

  bool _samePendingQueueSnapshot(SessionQueue a, SessionQueue b) =>
      _sameObservedPendingContent(a, b) && a.items.any(pendingItem);

  void clearStaleAction() {
    if (!staleAction) return;
    staleAction = false;
    _notify();
  }

  void _showStaleQueue(BuildContext context) {
    staleAction = true;
    _notify();
  }

  /// Asks for text, then sends [action] if the conversation did not change
  /// while the person was typing.
  Future<void> textAction(
    BuildContext context,
    String action,
    String label, {
    String initial = '',
    QueueItem? item,
  }) async {
    final readRevision = item == null ? c.live?.revision : queueRevision;
    final readQueue = item == null ? null : queue;
    final readTurn = c.live?.turnId;
    final values = await inputDialog(context, label, [
      InputField(
        'value',
        label,
        initial: initial,
        required: true,
        maxLength: action == 'rename' ? 200 : null,
        lines: action == 'rename' ? 1 : 4,
        canConfirm: item == null
            ? null
            : (value) {
                final text = value.trim();
                return text.isNotEmpty && c.fitsMessage(text);
              },
      ),
    ], validationChanges: item == null ? null : c);
    if (!context.mounted ||
        values == null ||
        !c.valid ||
        readRevision == null) {
      return;
    }
    if (!allowed(action, revision: readRevision) ||
        action == 'steer' && c.live?.turnId != readTurn ||
        item != null && (!identical(readQueue, queue) || !queueFresh)) {
      if (item != null) {
        _showStaleQueue(context);
      } else {
        await showPaneAwareAlert<void>(
          context: context,
          title: Text(label),
          content: Text(context.strings.staleDraft),
          semanticLabel: context.strings.staleDraft,
          actions: [
            LiquidGlassAlertAction<void>(
              value: null,
              label: context.strings.close,
              cancel: true,
            ),
          ],
        );
      }
      return;
    }
    await run(
      context,
      action,
      revision: readRevision,
      parameters: {
        action == 'rename' ? 'name' : 'text': values['value']!.trim(),
        if (item != null) 'queuedSubmissionId': item.id,
        if (action == 'steer') 'turnId': readTurn,
      },
    );
  }

  Future<void> rename(BuildContext context) => textAction(
    context,
    'rename',
    context.strings.rename,
    initial: session.title,
  );

  /// Archives after confirmation, or restores an archived conversation.
  Future<void> toggleArchive(BuildContext context) async {
    final s = context.strings;
    final action = session.archived ? 'unarchive' : 'archive';
    if (action == 'archive' &&
        !await confirmAction(context, s.archive, s.archiveHint)) {
      return;
    }
    if (context.mounted) await run(context, action);
  }

  Future<void> openSettings(
    BuildContext context, {
    bool preserveEditorFocus = false,
    SessionSettingsPanel? panel,
  }) async {
    await showSessionSettings(
      context,
      c,
      preserveEditorFocus: preserveEditorFocus,
      panel: panel,
    );
    if (context.mounted) await load();
  }

  Future<void> openGoal(BuildContext context) async {
    await showGoalSheet(context, c);
    if (context.mounted) await load();
  }

  /// Takes over execution from the original client, or releases it back,
  /// after the person confirms the handoff.
  Future<void> handoverTerminal(BuildContext context) =>
      confirmAndHandoverTerminal(context, c);

  /// Resumes a paused queue schedule using [LiveState.revision] (never
  /// [SessionSchedule.revision]). Unknown control outcomes are never replayed.
  Future<ControlResult?> resumeSchedule(
    BuildContext context, {
    int? expectedPauseGeneration,
  }) async {
    final revision = c.live?.revision;
    final inline = stopPausesQueue;
    if (revision == null || !(inline ? isQueueResumable : canResumeSchedule)) {
      return null;
    }
    if (expectedPauseGeneration != null &&
        expectedPauseGeneration != _queuePauseGeneration) {
      return null;
    }
    // If a compatibility host lost its schedule projection before repaint,
    // require a fresh paused pending queue before dispatching from an older
    // schedule-backed button closure.
    if (!inline && schedule == null) {
      final current = queue;
      if (current == null ||
          !queueFresh ||
          queueRevision != revision ||
          !(current.paused || current.requiresResume) ||
          !current.items.any(pendingItem)) {
        return null;
      }
    }
    _resumeScope = _scheduleScope;
    resumingQueue = true;
    _notify();
    var definiteFailure = false;
    try {
      final result = await perform(
        context,
        () => c.run(
          (ctx) {
            if (ctx.expectedRevision != revision) {
              throw const ApiException(
                'stale_revision',
                controlOutcome: 'not-dispatched',
              );
            }
            return c.client.sessionAction(
              'queue-resume',
              ctx,
              agent: c.session.agent,
            );
          },
          recordError: (e) => !inline || e is ApiException && e.outcomeUnknown,
        ),
        errorMessage: (e) {
          if (e is ApiException && e.outcomeUnknown) return null;
          definiteFailure = true;
          // Under P31 (stop-pauses-queue), Slot B renders the concise
          // "Resume failed" status instead of a blocking modal alert.
          return inline ? null : context.strings.errorText(e);
        },
      );
      if (!context.mounted || _disposed || !c.valid) {
        return null;
      }
      if (result == null) return null;
      if (!result.accepted) {
        definiteFailure = true;
        return result;
      }
      await load();
      return result;
    } finally {
      if (!_disposed) {
        if (!definiteFailure) _resumeScope = null;
        resumingQueue = false;
        _notify();
      }
    }
  }

  /// Asks the computer whether a managed execution it could not confirm
  /// has finished. Nothing is sent again.
  Future<void> reconcileManaged(BuildContext context) async {
    if (!canReconcileManaged) return;
    reconcilingManaged = true;
    managedReconciled = null;
    _notify();
    try {
      final result = await perform(context, c.reconcileManaged);
      if (!context.mounted || _disposed || !c.valid) return;
      if (result == null) {
        managedReconciled = false;
        _notify();
        return;
      }
      managedReconciled = result.json['reconciled'] == true;
      _notify();
      await load();
    } finally {
      if (!_disposed) {
        reconcilingManaged = false;
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _quietQueueRead?.cancel();
    ++_epoch;
    c.removeListener(_changed);
    super.dispose();
  }
}
