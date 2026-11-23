import 'package:agentkib_remote/ui/toast.dart';
import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/strings.dart';
import '../ui/common.dart';
import 'advanced_screen.dart';
import 'conversation_controller.dart';

/// The actions of a conversation beyond sending: settings, goal, queue,
/// rename, archive and fork, and verifying an execution AgentKib runs. The
/// conversation's "More" menu and its sheets share one instance per
/// conversation page.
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
      advancedActionAvailable(c, action, readRevision: revision);

  /// The catalog's current entry, which reflects a rename or an archive.
  SessionSummary get session =>
      c.host.catalog?.sessions
          .where((item) => item.id == c.session.id)
          .firstOrNull ??
      c.session;

  bool get queueReadable =>
      c.session.agent == 'codex' ||
      [
        'queue-list',
        'queue-add',
        'queue-resume',
        'queue-pause',
      ].any((key) => c.capabilities?.allows(key) == true);

  bool get goalReadable =>
      c.session.agent == 'codex' ||
      ['goal', 'goal-set', 'goal-pause', 'goal-resume', 'goal-clear'].any(has);

  bool get settingsReadable =>
      c.session.agent == 'codex' || has('settings-state') || has('settings');

  bool pendingItem(QueueItem item) =>
      item.status == 'pending' &&
      (c.session.agent == 'codex' || item.json['status'] == 'pending');
  List<QueueItem> get pendingQueue =>
      queue?.items.where(pendingItem).toList() ?? const [];
  bool get queueFresh =>
      queueRevision != null && queueRevision == c.live?.revision;

  bool get managed =>
      c.live?.executionMode == 'codex-managed' ||
      c.live?.executionMode == 'claude-managed' && c.live?.status != 'released';

  /// Why [action] cannot be used, when the reason is lasting: the computer
  /// has not granted the permission or does not offer the action. Busy or
  /// changing states return null; the row is simply disabled until they pass.
  String? unavailableReason(AppLocalizations s, String action) {
    final device = c.host.access?.device;
    final permission = {'rename', 'archive', 'unarchive'}.contains(action)
        ? device?.organize
        : action == 'fork'
        ? device?.manage == true && device?.organize == true
        : action == 'settings'
        ? device?.settings
        : device?.advancedControl;
    if (permission != true || c.host.access?.experimentalEnabled != true) {
      return s.enableOnComputer;
    }
    if (c.capabilities?.sessionId == c.session.id &&
        c.capabilities?.allows(action) != true) {
      return s.unsupported;
    }
    return null;
  }

  void _changed() {
    if (_disposed) return;
    if (!c.valid) {
      ++_epoch;
      queue = null;
      queueRevision = null;
      inspection = null;
      managedReconciled = null;
    }
    // A queue changed elsewhere, or by an agent that reports its queue after
    // the action that changed it, raises the revision after this page read
    // it; reading it again keeps the shown queue current instead of stale.
    if (c.queueChanges != _queueChanges) {
      _queueChanges = c.queueChanges;
      if (queue != null && c.valid) unawaited(load(capabilities: false));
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
        final revision = c.live?.revision;
        final result = await c.client.sessionQueue(
          c.session.id,
          agent: c.session.agent,
        );
        if (_disposed || current != _epoch || !c.valid) return;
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
      showAppToast(context, context.strings.accepted);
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
        action == 'steer' && c.live?.turnId != readTurn) {
      showAppToast(context, context.strings.staleDraft, success: false);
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
