import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/form_fields.dart';
import '../ui/status_tag.dart' show reduceMotionOf;
import '../ui/tokens.dart';
import '../ui/verify_card.dart';
import 'advanced_strings.dart';
import 'conversation_controls.dart';

/// Collapsible inline queue dock sitting directly above the chat composer.
///
/// Hidden when the queue is empty and not paused (and has no pending queue
/// verification). Expanding shows queued items with per-item steer/move-up,
/// edit and remove actions; unavailable controls stay silently dimmed (U16).
class QueueDock extends StatefulWidget {
  const QueueDock({
    super.key,
    required this.controls,
    this.initiallyExpanded = false,
    this.scheduleHandledBySlot = false,
  });

  final ConversationControls controls;
  final bool initiallyExpanded;

  /// When true, the session status slot below the dock already surfaces the
  /// host's paused/reconcile schedule state and primary action, so an empty
  /// paused dock hides completely and a non-empty dock avoids repeating the
  /// paused banner or duplicate resume action.
  final bool scheduleHandledBySlot;

  @override
  State<QueueDock> createState() => _QueueDockState();
}

class _QueueDockState extends State<QueueDock> {
  late bool _expanded = widget.initiallyExpanded;
  bool _rebuildScheduled = false;

  ConversationControls get controls => widget.controls;

  @override
  void initState() {
    super.initState();
    controls.addListener(_onControlsChanged);
  }

  @override
  void didUpdateWidget(QueueDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controls != widget.controls) {
      oldWidget.controls.removeListener(_onControlsChanged);
      widget.controls.addListener(_onControlsChanged);
    }
  }

  @override
  void dispose() {
    controls.removeListener(_onControlsChanged);
    super.dispose();
  }

  void _onControlsChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_rebuildScheduled) return;
      _rebuildScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _rebuildScheduled = false;
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = controls.c;
    final q = controls.queue;
    final items = q?.items ?? const <QueueItem>[];
    final paused = q?.paused == true || q?.requiresResume == true;
    final showPausedInDock = paused && !widget.scheduleHandledBySlot;
    final verifying = c.pending.any((item) => item.kind.startsWith('queue-'));
    if (!c.valid ||
        !controls.queueReadable ||
        q == null ||
        (items.isEmpty && !showPausedInDock && !verifying)) {
      return const SizedBox.shrink();
    }
    final s = context.strings, colors = AppColors.of(context);
    final fresh = controls.queueFresh;
    bool can(String action) =>
        fresh && controls.allowed(action, revision: controls.queueRevision);
    final stale = !fresh && !controls.loading && controls.error == null;
    final canExpand = items.isNotEmpty || verifying || stale;
    final expanded = _expanded && canExpand;
    final title = showPausedInDock
        ? (items.isEmpty
              ? s.queueDockPaused
              : s.queueDockPausedCount(items.length))
        : s.queueDockTitle(items.length);
    final dotColor = paused || verifying
        ? colors.waiting.main
        : colors.running.main;

    Widget? stateAction;
    if (showPausedInDock && controls.queueOffers('resume')) {
      stateAction = _DockStateButton(
        key: const ValueKey('queue-dock-resume'),
        label: s.resume,
        onPressed: can('queue-resume')
            ? () => controls.runQueue(context, q, 'queue-resume')
            : null,
      );
    } else if (!paused &&
        expanded &&
        items.isNotEmpty &&
        controls.queueOffers('pause')) {
      stateAction = _DockStateButton(
        key: const ValueKey('queue-dock-pause'),
        label: s.pause,
        onPressed: can('queue-pause')
            ? () => controls.runQueue(context, q, 'queue-pause')
            : null,
      );
    } else if (!paused &&
        items.isNotEmpty &&
        controls.queueOffers('start') &&
        c.live?.status == 'idle') {
      stateAction = _DockStateButton(
        key: const ValueKey('queue-dock-start'),
        label: s.start,
        onPressed: can('queue-start')
            ? () => controls.runQueue(context, q, 'queue-start')
            : null,
      );
    }

    final card = DecoratedBox(
      key: const ValueKey('queue-dock'),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.separator),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _DockHeader(
                title: title,
                dotColor: dotColor,
                expanded: expanded,
                canExpand: canExpand,
                stateAction: stateAction,
                onToggle: canExpand
                    ? () => setState(() => _expanded = !_expanded)
                    : null,
              ),
              if (expanded) ...[
                Divider(height: 1, color: colors.separator),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: SingleChildScrollView(
                    primary: false,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (verifying)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
                            child: VerifyCard(
                              key: const ValueKey('queue-verify'),
                              onVerify: c.acting
                                  ? null
                                  : () async {
                                      await perform(context, c.reconcile);
                                      if (context.mounted) {
                                        await controls.load();
                                      }
                                    },
                            ),
                          ),
                        if (stale)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
                            child: InlineNotice(
                              key: const ValueKey('queue-stale'),
                              tone: NoticeTone.warning,
                              text: s.staleDraft,
                              actionLabel: s.reloadDraft,
                              onAction: controls.loading
                                  ? null
                                  : controls.load,
                            ),
                          ),
                        for (final (index, item) in items.indexed) ...[
                          if (index > 0)
                            Divider(
                              height: 1,
                              indent: 12,
                              endIndent: 12,
                              color: colors.separator,
                            ),
                          _QueueDockItem(
                            key: ValueKey('queue-dock-item-${item.id}'),
                            item: item,
                            index: index,
                            controls: controls,
                            queue: q,
                            can: can,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (reduceMotionOf(context)) return card;
    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: card,
    );
  }
}

class _DockHeader extends StatelessWidget {
  const _DockHeader({
    required this.title,
    required this.dotColor,
    required this.expanded,
    required this.canExpand,
    this.stateAction,
    this.onToggle,
  });

  final String title;
  final Color dotColor;
  final bool expanded;
  final bool canExpand;
  final Widget? stateAction;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return Row(
      children: [
        Expanded(
          child: Semantics(
            button: canExpand,
            toggled: canExpand ? expanded : null,
            label: canExpand
                ? '$title, ${expanded ? s.queueDockCollapse : s.queueDockExpand}'
                : title,
            excludeSemantics: true,
            child: InkWell(
              key: const ValueKey('queue-dock-toggle'),
              onTap: onToggle,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 40),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 8, 8),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.rowSubtitle.copyWith(
                            fontWeight: FontWeight.w600,
                            color: colors.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        ?stateAction,
        if (canExpand)
          IconButton(
            key: const ValueKey('queue-dock-chevron'),
            tooltip: expanded ? s.queueDockCollapse : s.queueDockExpand,
            onPressed: onToggle,
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
            icon: Icon(
              expanded ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up,
              size: AppIconSize.small,
              color: colors.textSecondary,
            ),
          )
        else
          const SizedBox(width: 6),
      ],
    );
  }
}

class _DockStateButton extends StatelessWidget {
  const _DockStateButton({super.key, required this.label, this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: colors.textPrimary,
        disabledForegroundColor: colors.textTertiary,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        minimumSize: const Size(44, 36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: AppText.meta.copyWith(fontWeight: FontWeight.w600),
      ),
      child: Text(label),
    );
  }
}

class _QueueDockItem extends StatelessWidget {
  const _QueueDockItem({
    super.key,
    required this.item,
    required this.index,
    required this.controls,
    required this.queue,
    required this.can,
  });

  final QueueItem item;
  final int index;
  final ConversationControls controls;
  final SessionQueue queue;
  final bool Function(String) can;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final itemParameters = {'queuedSubmissionId': item.id};
    final offersSteer = controls.queueOffers('steer');
    final offersReorder = controls.queueOffers('reorder');
    final moveOrder = offersReorder && can('queue-reorder')
        ? controls.moveUpOrder(queue, item.id)
        : const <String>[];
    final canSteer =
        offersSteer &&
        can('queue-steer') &&
        controls.queueItemAllows(item, 'steer');
    final canEdit =
        can('queue-update') && controls.queueItemAllows(item, 'update');
    final canDelete =
        can('queue-delete') && controls.queueItemAllows(item, 'delete');
    final statusLabel = item.status == 'pending'
        ? null
        : switch (item.status) {
            'claimed' => s.running,
            'dispatched' || 'unknown' => s.statusVerify,
            _ => s.advancedStatus(item.status),
          };
    final displayText = item.text.isNotEmpty || !item.containsAttachments
        ? item.text
        : s.permAttachments;

    Widget actionButton({
      required Key key,
      required IconData icon,
      required String tooltip,
      required VoidCallback? onPressed,
      bool destructive = false,
    }) => IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
      color: destructive ? colors.failed.main : colors.textSecondary,
      disabledColor: colors.textTertiary.withValues(alpha: .55),
      icon: Icon(icon, size: 17),
    );

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 6, 4),
      child: Row(
        children: [
          ExcludeSemantics(
            child: Container(
              width: 20,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colors.surface2,
                shape: BoxShape.circle,
              ),
              child: Text(
                '${index + 1}',
                style: AppText.meta.copyWith(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: colors.textSecondary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (item.containsAttachments) ...[
            Icon(
              Icons.attach_file,
              size: 14,
              color: colors.textSecondary,
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  displayText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.rowSubtitle.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
                if (statusLabel != null)
                  Text(
                    statusLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.meta.copyWith(color: colors.textSecondary),
                  ),
              ],
            ),
          ),
          if (offersSteer)
            actionButton(
              key: ValueKey('queue-dock-steer-${item.id}'),
              icon: Icons.subdirectory_arrow_right,
              tooltip: s.steer,
              onPressed: canSteer
                  ? () => controls.runQueue(
                      context,
                      queue,
                      'queue-steer',
                      parameters: itemParameters,
                    )
                  : null,
            )
          else if (offersReorder && index > 0)
            actionButton(
              key: ValueKey('queue-dock-up-${item.id}'),
              icon: Icons.arrow_upward,
              tooltip: s.moveUp,
              onPressed: moveOrder.isNotEmpty
                  ? () => controls.runQueue(
                      context,
                      queue,
                      'queue-reorder',
                      parameters: {'queuedSubmissionIds': moveOrder},
                    )
                  : null,
            ),
          actionButton(
            key: ValueKey('queue-dock-edit-${item.id}'),
            icon: Icons.edit_outlined,
            tooltip: s.edit,
            onPressed: canEdit
                ? () => controls.textAction(
                    context,
                    'queue-update',
                    s.edit,
                    initial: item.text,
                    item: item,
                  )
                : null,
          ),
          actionButton(
            key: ValueKey('queue-dock-delete-${item.id}'),
            icon: Icons.close,
            tooltip: s.remove,
            destructive: true,
            onPressed: canDelete
                ? () => controls.runQueue(
                    context,
                    queue,
                    'queue-delete',
                    parameters: itemParameters,
                  )
                : null,
          ),
        ],
      ),
    );
  }
}
