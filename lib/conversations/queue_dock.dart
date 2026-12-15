import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/status_tag.dart' show reduceMotionOf;
import '../ui/toast.dart';
import '../ui/tokens.dart';
import 'advanced_strings.dart';
import 'conversation_controls.dart';
import 'queue_item_preview.dart';
import 'session_status_slot.dart' show SessionStatusAction;

const double _queueStateActionWidth = 44;

/// Queued items directly above the composer, with per-item steer/move-up,
/// edit and remove actions. Unavailable controls stay silently dimmed (U16).
class QueueDock extends StatefulWidget {
  const QueueDock({
    super.key,
    required this.controls,
    required this.maxListHeight,
    this.schedulePaused = false,
    this.scheduleResumeAction,
  });

  final ConversationControls controls;
  final double maxListHeight;

  final bool schedulePaused;

  /// The same schedule action the composer status slot resolves for the host.
  final SessionStatusAction? scheduleResumeAction;

  @override
  State<QueueDock> createState() => _QueueDockState();
}

class _QueueDockState extends State<QueueDock> {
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

  Future<void> _deleteItem(SessionQueue queue, QueueItem item) async {
    final s = context.strings;
    final confirmed = await confirmAction(
      context,
      s.remove,
      s.deleteQueueHint,
      destructive: true,
      confirmLabel: s.remove,
    );
    if (!confirmed || !mounted) return;
    final result = await controls.runQueue(
      context,
      queue,
      'queue-delete',
      parameters: {'queuedSubmissionId': item.id},
    );
    if (result?.accepted == true &&
        mounted &&
        !item.containsAttachments &&
        item.text.trim().isNotEmpty &&
        controls.allowed('queue-add')) {
      showAppToast(
        context,
        s.queueItemRemoved,
        actionLabel: s.undo,
        onAction: () {
          if (!mounted || !controls.c.valid || !controls.allowed('queue-add')) {
            return;
          }
          unawaited(
            controls.run(
              context,
              'queue-add',
              parameters: {'text': item.text},
            ),
          );
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = controls.queue;
    if (q == null || !controls.queueHasVisibleItems) {
      return const SizedBox.shrink();
    }
    final items = q.items;

    final s = context.strings, colors = AppColors.of(context);
    final fresh = controls.queueFresh;
    bool can(String action) =>
        fresh && controls.allowed(action, revision: controls.queueRevision);
    final paused = q.paused || q.requiresResume;
    final scheduleResume = widget.scheduleResumeAction;
    final canResumeQueue =
        paused &&
        !widget.schedulePaused &&
        items.any(controls.pendingItem) &&
        can('queue-resume');
    final retry = controls.canRetryQueueRead;
    final showResume = scheduleResume != null || canResumeQueue;
    final stateActions = <Widget>[
      if (!showResume &&
          !paused &&
          controls.queueOffers('start') &&
          controls.c.live?.status == 'idle')
        _queueDockAction(
          context,
          key: const ValueKey('queue-dock-start'),
          icon: Icons.play_arrow,
          tooltip: s.start,
          onPressed: can('queue-start')
              ? () => controls.runQueue(context, q, 'queue-start')
              : null,
        ),
      if (retry)
        _queueDockAction(
          context,
          key: const ValueKey('queue-dock-retry'),
          icon: Icons.refresh,
          tooltip: s.retry,
          onPressed: () => controls.load(capabilities: false),
        )
      else if (showResume)
        _queueDockAction(
          context,
          key: const ValueKey('queue-dock-resume'),
          icon: Icons.play_arrow,
          tooltip: s.resumeQueue,
          onPressed: scheduleResume != null
              ? scheduleResume.onPressed
              : () => controls.runQueue(context, q, 'queue-resume'),
        )
      else if (!paused && controls.queueOffers('pause'))
        _queueDockAction(
          context,
          key: const ValueKey('queue-dock-pause'),
          icon: Icons.pause,
          tooltip: s.pauseQueue,
          onPressed: can('queue-pause')
              ? () => controls.runQueue(context, q, 'queue-pause')
              : null,
        ),
    ];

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
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: widget.maxListHeight),
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (index, item) in items.indexed) ...[
                    if (index > 0)
                      Divider(
                        height: 1,
                        indent: 12,
                        endIndent: 12,
                        color: colors.separator,
                      ),
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: _QueueDockItem(
                              key: ValueKey('queue-dock-item-${item.id}'),
                              item: item,
                              index: index,
                              controls: controls,
                              queue: q,
                              can: can,
                              onDelete: () => unawaited(_deleteItem(q, item)),
                            ),
                          ),
                          SizedBox(
                            width: _queueStateActionWidth * stateActions.length,
                            child: index == 0
                                ? Row(
                                    children: [
                                      for (final action in stateActions)
                                        Expanded(child: action),
                                    ],
                                  )
                                : null,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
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

Widget _queueDockAction(
  BuildContext context, {
  required Key key,
  required IconData icon,
  required String tooltip,
  required VoidCallback? onPressed,
  bool destructive = false,
  double minWidth = 38,
}) {
  final colors = AppColors.of(context);
  return IconButton(
    key: key,
    tooltip: tooltip,
    onPressed: onPressed,
    padding: EdgeInsets.zero,
    style: IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    constraints: BoxConstraints(minWidth: minWidth, minHeight: 44),
    color: destructive ? colors.failed.main : colors.textSecondary,
    disabledColor: colors.textTertiary.withValues(alpha: .55),
    icon: Icon(icon, size: 17),
  );
}

class _QueueDockItem extends StatelessWidget {
  const _QueueDockItem({
    super.key,
    required this.item,
    required this.index,
    required this.controls,
    required this.queue,
    required this.can,
    required this.onDelete,
  });

  final QueueItem item;
  final int index;
  final ConversationControls controls;
  final SessionQueue queue;
  final bool Function(String) can;
  final VoidCallback onDelete;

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
            'dispatched' => null,
            'unknown' => s.statusVerify,
            _ => s.advancedStatus(item.status),
          };
    final preview = queueItemPreview(item.text);
    final displayText = preview.isNotEmpty || !item.containsAttachments
        ? preview
        : s.permAttachments;

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 0, 4),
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
            Icon(Icons.attach_file, size: 14, color: colors.textSecondary),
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
            _queueDockAction(
              context,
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
            _queueDockAction(
              context,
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
          _queueDockAction(
            context,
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
          _queueDockAction(
            context,
            key: ValueKey('queue-dock-delete-${item.id}'),
            icon: Icons.close,
            tooltip: s.remove,
            destructive: true,
            minWidth: 44,
            onPressed: canDelete ? onDelete : null,
          ),
        ],
      ),
    );
  }
}
