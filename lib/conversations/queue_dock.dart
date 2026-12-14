import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/status_tag.dart' show reduceMotionOf;
import '../ui/tokens.dart';
import 'advanced_strings.dart';
import 'conversation_controls.dart';
import 'queue_item_preview.dart';
import 'queue_pause_guard.dart';
import 'session_status_slot.dart' show SessionStatusAction;

const double _queueStateActionWidth = 40;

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
  final QueuePauseActionGuard _resumeGuard = QueuePauseActionGuard();
  late final FocusNode _resumeFocusNode;
  VoidCallback? _activeResumeCallback;
  int? _activeResumeDisplayedGeneration;
  int Function()? _activeResumeLiveGeneration;
  bool _rebuildScheduled = false;

  ConversationControls get controls => widget.controls;

  @override
  void initState() {
    super.initState();
    _resumeFocusNode = FocusNode(onKeyEvent: _handleResumeKeyEvent);
    controls.addListener(_onControlsChanged);
  }

  @override
  void didUpdateWidget(QueueDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controls != widget.controls) {
      oldWidget.controls.removeListener(_onControlsChanged);
      widget.controls.addListener(_onControlsChanged);
      _resumeGuard.reset();
    }
  }

  @override
  void dispose() {
    controls.removeListener(_onControlsChanged);
    _resumeFocusNode.dispose();
    super.dispose();
  }

  void _activateResume({required bool fromPointer}) {
    final callback = _activeResumeCallback;
    if (callback == null) return;
    if (!_resumeGuard.allowActivation(
      ready: true,
      displayedGeneration: _activeResumeDisplayedGeneration,
      liveGeneration: _activeResumeLiveGeneration?.call(),
      fromPointer: fromPointer,
    )) {
      return;
    }
    callback();
  }

  KeyEventResult _handleResumeKeyEvent(FocusNode node, KeyEvent event) =>
      handleQueueResumeKeyEvent(
        event,
        onActivate: () => _activateResume(fromPointer: false),
      );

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
    final q = controls.queue;
    final hasRows = q != null && controls.queueHasVisibleItems;
    final retry = controls.canRetryQueueRead;
    if (!hasRows) {
      if (!controls.stopPausesQueue || !retry) {
        return const SizedBox.shrink();
      }
      return _buildReadRetryFallback(context);
    }
    final items = q.items;

    final s = context.strings, colors = AppColors.of(context);
    final fresh = controls.queueFresh;
    bool can(String action) =>
        fresh && controls.allowed(action, revision: controls.queueRevision);
    final paused = q.paused || q.requiresResume;
    final pausedVisual = controls.isQueuePausedVisual;
    final palette = InlineQueuePalette.resolve(context, paused: pausedVisual);
    final hideWholeQueueToggle = controls.stopPausesQueue;
    final scheduleResume = widget.scheduleResumeAction;
    final canResumeQueue =
        !hideWholeQueueToggle &&
        paused &&
        !widget.schedulePaused &&
        items.any(controls.pendingItem) &&
        can('queue-resume');
    final showResume =
        !hideWholeQueueToggle && (scheduleResume != null || canResumeQueue);
    final int? resumeDisplayedGeneration;
    final int Function()? resumeLiveGeneration;
    final VoidCallback? resumeCallback;
    if (!retry && showResume) {
      final displayed =
          scheduleResume?.displayedGeneration ??
          controls.legacyResumeGeneration;
      final sessionId = scheduleResume?.guardScope ?? controls.c.session.id;
      resumeDisplayedGeneration = displayed;
      resumeLiveGeneration =
          scheduleResume?.liveGeneration ??
          () => controls.legacyResumeGeneration;
      resumeCallback = scheduleResume != null
          ? scheduleResume.onPressed
          : () => controls.resumeLegacyQueue(
              context,
              q,
              expectedSessionId: sessionId,
              expectedGeneration: displayed,
            );
    } else {
      resumeDisplayedGeneration = null;
      resumeLiveGeneration = null;
      resumeCallback = null;
    }
    _activeResumeDisplayedGeneration = resumeDisplayedGeneration;
    _activeResumeLiveGeneration = resumeLiveGeneration;
    _activeResumeCallback = resumeCallback;
    final resumeEnabled = resumeCallback != null;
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
          semanticLabel: _readFailure(context),
          onPressed: () => controls.load(capabilities: false),
        )
      else if (showResume)
        Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) => _resumeGuard.handlePointerDown(
            event,
            ready: resumeEnabled,
            displayedGeneration: resumeDisplayedGeneration,
            liveGeneration: resumeLiveGeneration?.call(),
          ),
          onPointerUp: (event) => _resumeGuard.handlePointerUp(
            event,
            liveGeneration: resumeLiveGeneration?.call(),
          ),
          onPointerCancel: _resumeGuard.handlePointerCancel,
          child: QueueResumeSemanticsTarget(
            scope: scheduleResume?.guardScope ?? controls.c.session.id,
            generation: resumeDisplayedGeneration,
            enabled: resumeEnabled,
            label: s.resumeQueue,
            onTap: resumeEnabled
                ? () => _activateResume(fromPointer: false)
                : null,
            child: _queueDockAction(
              context,
              key: const ValueKey('queue-dock-resume'),
              focusNode: _resumeFocusNode,
              icon: Icons.play_arrow,
              tooltip: s.resumeQueue,
              onPressed: resumeEnabled
                  ? () => _activateResume(fromPointer: true)
                  : null,
            ),
          ),
        )
      else if (!hideWholeQueueToggle &&
          !paused &&
          controls.queueOffers('pause'))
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

    final listContent = Material(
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
                    color: palette.divider,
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
                          pausedVisual: pausedVisual,
                          palette: palette,
                        ),
                      ),
                      if (stateActions.isNotEmpty)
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
    );

    final card = DecoratedBox(
      key: const ValueKey('queue-dock'),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: palette.border,
          width: palette.borderWidth,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: pausedVisual
            ? Stack(
                children: [
                  listContent,
                  PositionedDirectional(
                    start: 0,
                    top: 0,
                    bottom: 0,
                    width: palette.pausedBarWidth,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        key: const ValueKey('queue-dock-paused-bar'),
                        decoration: BoxDecoration(color: palette.pausedBar),
                      ),
                    ),
                  ),
                ],
              )
            : listContent,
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

  String _readFailure(BuildContext context) {
    final error = controls.error;
    final s = context.strings;
    return error == null ? s.requestFailed : s.errorText(error);
  }

  Widget _buildReadRetryFallback(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final highContrast = MediaQuery.highContrastOf(context);
    final message = _readFailure(context);
    final card = DecoratedBox(
      key: const ValueKey('queue-dock'),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: highContrast ? colors.textPrimary : colors.separator,
          width: highContrast ? 1.25 : 1.0,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 6, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  message,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.rowSubtitle.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
              _queueDockAction(
                context,
                key: const ValueKey('queue-dock-retry'),
                icon: Icons.refresh,
                tooltip: s.retry,
                onPressed: () => controls.load(capabilities: false),
              ),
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

Widget _queueDockAction(
  BuildContext context, {
  required Key key,
  required IconData icon,
  required String tooltip,
  required VoidCallback? onPressed,
  FocusNode? focusNode,
  String? semanticLabel,
  bool destructive = false,
}) {
  final colors = AppColors.of(context);
  return IconButton(
    key: key,
    focusNode: focusNode,
    tooltip: tooltip,
    onPressed: onPressed,
    visualDensity: VisualDensity.compact,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
    color: destructive ? colors.failed.main : colors.textSecondary,
    disabledColor: colors.textTertiary.withValues(alpha: .55),
    icon: Icon(icon, size: 17, semanticLabel: semanticLabel),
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
    required this.pausedVisual,
    required this.palette,
  });

  final QueueItem item;
  final int index;
  final ConversationControls controls;
  final SessionQueue queue;
  final bool Function(String) can;
  final bool pausedVisual;
  final InlineQueuePalette palette;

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
      padding: EdgeInsetsDirectional.fromSTEB(
        pausedVisual ? 14 : 12,
        4,
        0,
        4,
      ),
      child: Row(
        children: [
          ExcludeSemantics(
            child: Container(
              key: ValueKey('queue-dock-index-$index'),
              width: 20,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: palette.indexBg,
                shape: BoxShape.circle,
                border: palette.indexBorder,
              ),
              child: Text(
                '${index + 1}',
                style: AppText.meta.copyWith(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: palette.indexFg,
                  fontFeatures: const [FontFeature.tabularFigures()],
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
