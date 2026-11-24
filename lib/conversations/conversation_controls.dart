import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:go_router/go_router.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/form_fields.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'advanced_screen.dart';
import 'conversation_controller.dart';

/// The actions of a conversation beyond sending: settings, goal, queue,
/// rename, archive, fork and execution ownership. The conversation's "More"
/// menu and its sheets share one instance per conversation page.
///
/// Every action is checked again immediately before dispatch
/// ([advancedActionAvailable]) and carries the revision it was read at.
/// Nothing here retries an action whose outcome is unknown.
class ConversationControls extends ChangeNotifier {
  ConversationControls(this.c) : _queueChanges = c.queueChanges {
    c.addListener(_changed);
  }

  final ConversationController c;
  SessionQueue? queue;
  int? queueRevision;
  Object? error, inspection;
  bool? managedReconciled;
  bool loading = false;
  int _epoch = 0;
  int _queueChanges;
  bool _disposed = false;

  bool get supported =>
      AgentKibClient.controlledAgents.contains(c.session.agent);
  bool has(String feature) =>
      c.capabilities?.features.containsKey(feature) == true;
  bool allowed(String action, {int? revision}) =>
      (!action.startsWith('queue-') ||
          queueReadable && queueOffers(action.substring('queue-'.length))) &&
      advancedActionAvailable(c, action, readRevision: revision);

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
  bool get queueFresh =>
      queueReadable &&
      !loading &&
      error == null &&
      queueRevision != null &&
      queueRevision == c.live?.revision;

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
  bool get terminalClaude =>
      c.session.agent == 'claude-code' && c.live?.isTerminalClaude == true;
  bool get legacyOwnershipVisible =>
      c.session.agent != 'claude-code' || c.live != null && !terminalClaude;
  bool get terminalHandoverReady =>
      terminalClaude &&
      c.live?.remoteTerminalHandoverAvailable == true &&
      c.canControl &&
      c.host.access?.device?.send == true &&
      c.host.access?.device?.advancedControl == true;
  bool get manageReady =>
      legacyOwnershipVisible &&
      c.canControl &&
      c.host.access?.experimentalEnabled == true &&
      c.host.access?.device?.manage == true &&
      (!has(managed ? 'release' : 'adopt') ||
          c.capabilities?.allows(managed ? 'release' : 'adopt') == true) &&
      c.live?.activity != 'compacting';

  void _changed() {
    if (_disposed) return;
    if (!c.valid) {
      ++_epoch;
      queue = null;
      queueRevision = null;
      loading = false;
      inspection = null;
      managedReconciled = null;
    }
    if (!queueReadable && queue != null) {
      ++_epoch;
      queue = null;
      queueRevision = null;
      loading = false;
    }
    // Queue invalidation can arrive at the same live revision. Stop accepting
    // actions on the previous snapshot while its replacement is in flight.
    if (c.queueChanges != _queueChanges) {
      _queueChanges = c.queueChanges;
      queueRevision = null;
      if (queue != null && queueReadable) unawaited(load(capabilities: false));
    }
    notifyListeners();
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
    final current = ++_epoch;
    loading = true;
    error = null;
    _notify();
    try {
      if (capabilities) await c.refreshCapabilities();
      if (_disposed || current != _epoch || !c.valid) return;
      if (queueReadable) {
        final revision = c.live?.revision, changes = c.queueChanges;
        final result = await c.client.sessionQueue(
          c.session.id,
          agent: c.session.agent,
        );
        if (_disposed || current != _epoch || !queueReadable) return;
        if (changes != c.queueChanges) {
          await load(capabilities: false);
          return;
        }
        if (result.sessionId != null && result.sessionId != c.session.id) {
          queue = null;
          queueRevision = null;
          throw const ApiException('invalid_response');
        }
        queue = result;
        queueRevision = c.live?.revision == revision ? revision : null;
      }
    } catch (e) {
      if (!_disposed && current == _epoch && c.valid) error = e;
    } finally {
      if (!_disposed && current == _epoch) {
        loading = false;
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
  }) async {
    if (!allowed(action, revision: revision)) return null;
    final result = await perform(
      context,
      () => c.run((ctx) {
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
    );
    if (!context.mounted || _disposed || !c.valid || result == null) {
      return null;
    }
    if (result.accepted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.strings.accepted)));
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
  }) async {
    if (!identical(snapshot, queue) || !queueFresh) {
      _showStaleQueue(context);
      return;
    }
    await run(context, action, parameters: parameters, revision: queueRevision);
  }

  void _showStaleQueue(BuildContext context) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.strings.staleDraft)));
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
      ),
    ]);
    if (!context.mounted ||
        values == null ||
        !c.valid ||
        readRevision == null) {
      return;
    }
    if (!allowed(action, revision: readRevision) ||
        action == 'steer' && c.live?.turnId != readTurn ||
        item != null && (!identical(readQueue, queue) || !queueFresh)) {
      _showStaleQueue(context);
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
  }) async {
    await showSessionSettings(
      context,
      c,
      preserveEditorFocus: preserveEditorFocus,
    );
    if (context.mounted) await load();
  }

  Future<void> openGoal(BuildContext context) async {
    await showGoalSheet(context, c);
    if (context.mounted) await load();
  }

  /// Takes over execution from the original client, or releases it back,
  /// after the person confirms the handoff.
  Future<void> manage(BuildContext context) async {
    if (!manageReady) return;
    final release = managed, revision = c.live!.revision;
    final options = await perform(
      context,
      () => c.client.managedOptions(agent: c.session.agent),
    );
    if (!context.mounted || !c.valid || options == null) return;
    if (!options.available) {
      error = const ApiException('operation_unavailable');
      _notify();
      return;
    }
    ManagedInspection? state;
    if (!release && c.session.agent == 'claude-code') {
      state = await perform(
        context,
        () => c.client.managedInspect(c.session.id, agent: c.session.agent),
      );
      if (!context.mounted || !c.valid || state == null) return;
      if (state.sessionId != c.session.id ||
          state.handoffFingerprint?.isNotEmpty != true) {
        error = const ApiException('operation_unavailable');
        _notify();
        return;
      }
    }
    if (!context.mounted) return;
    final s = context.strings;
    final bool confirmed;
    if (release) {
      confirmed = await confirmAction(context, s.release, s.releaseHint);
    } else {
      confirmed = await confirmTakeover(context);
    }
    if (!context.mounted ||
        !confirmed ||
        !manageReady ||
        c.live?.revision != revision ||
        managed != release) {
      return;
    }
    final result = await perform(
      context,
      () => c.run(
        (ctx) => c.client.managedAction(
          release ? 'release' : 'adopt',
          agent: c.session.agent,
          sessionId: c.session.id,
          expectedRevision: revision,
          handoffConfirmed: !release,
          handoffFingerprint: state?.handoffFingerprint,
        ),
      ),
    );
    if (context.mounted && c.valid && result != null) {
      await c.initialize();
      if (context.mounted) await load();
    }
  }

  Future<void> handoverTerminal(BuildContext context) async {
    final live = c.live, bootId = c.host.access?.bootId;
    if (live == null || !terminalHandoverReady) return;
    final s = context.strings;
    if (!await confirmAction(
          context,
          s.terminalHandover,
          s.terminalHandoverConfirmation,
          destructive: true,
        ) ||
        !context.mounted ||
        !terminalHandoverReady ||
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
    if (context.mounted && c.valid && result?.accepted == true) {
      await c.initialize();
    }
  }

  /// Asks the computer whether a managed execution it could not confirm
  /// has finished. Nothing is sent again.
  Future<void> reconcileManaged(BuildContext context) async {
    if (!c.valid ||
        c.acting ||
        !managed ||
        c.host.access?.device?.manage != true ||
        c.host.access?.experimentalEnabled != true ||
        !c.client.supportsControl) {
      return;
    }
    final result = await perform(context, c.reconcileManaged);
    if (!context.mounted || !c.valid || result == null) return;
    managedReconciled = result.json['reconciled'] == true;
    _notify();
    await load();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_epoch;
    c.removeListener(_changed);
    super.dispose();
  }
}

/// Asks before taking over execution: what taking over means, and the
/// handoff the person confirms by ticking it before "Take control" works.
Future<bool> confirmTakeover(BuildContext context) async =>
    await showAppSheet<bool>(
      context,
      title: context.strings.adopt,
      builder: (_) => const _TakeoverSheet(),
    ) ??
    false;

class _TakeoverSheet extends StatefulWidget {
  const _TakeoverSheet();

  @override
  State<_TakeoverSheet> createState() => _TakeoverSheetState();
}

class _TakeoverSheetState extends State<_TakeoverSheet> {
  bool _confirmed = false;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return AppSheetPage(
      actions: [
        LiquidGlassAction(
          id: 'takeover-cancel',
          label: s.cancel,
          onPressed: () => Navigator.pop(context, false),
        ),
        LiquidGlassAction(
          id: 'takeover-confirm',
          label: s.adopt,
          onPressed: _confirmed ? () => Navigator.pop(context, true) : null,
        ),
      ],
      children: [
        AppSheetHeader(icon: Icons.pan_tool_outlined, title: s.adopt),
        const SizedBox(height: 14),
        Text(
          s.adoptHint,
          style: AppText.rowTitle.copyWith(
            fontWeight: FontWeight.w400,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          child: AppCheckRow(
            key: const ValueKey('takeover-check'),
            value: _confirmed,
            label: s.handoffConfirm,
            onChanged: (value) => setState(() => _confirmed = value),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
