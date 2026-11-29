import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';
import 'conversation_controls.dart';

/// Semantic tone of a session status slot (NEON-D6 / NEON-31).
enum SessionStatusTone { amber, red, blue, muted }

/// Visual placement of a status slot on [ConversationScreen].
enum SessionStatusPlacement {
  /// Slot A: full-width single-line environment bar directly below the header.
  topBar,

  /// Slot B: rounded dock bar directly above the chat composer.
  composerDock,
}

/// Visual emphasis of an action button inside a status slot.
enum SessionStatusActionStyle { primary, secondary }

/// One inline action inside [SessionStatusSlot].
///
/// Leaving [onPressed] null renders the control silently dimmed (U16) with no
/// explanatory tooltip or prose (U68).
@immutable
class SessionStatusAction {
  const SessionStatusAction({
    this.key,
    required this.label,
    this.onPressed,
    this.style = SessionStatusActionStyle.primary,
    this.destructive = false,
  });

  final Key? key;
  final String label;
  final VoidCallback? onPressed;
  final SessionStatusActionStyle style;
  final bool destructive;
}

/// Immutable display model for one single-line status slot.
@immutable
class SessionStatusSlotData {
  const SessionStatusSlotData({
    this.slotKey,
    required this.placement,
    required this.tone,
    required this.icon,
    required this.title,
    this.busyTitle,
    this.pill,
    this.busy = false,
    this.actions = const [],
    this.semanticLabel,
  }) : assert(actions.length <= 2, 'Status slots hold at most two actions');

  /// Ready-to-bind Slot B factory for reconcile failure / unavailable states
  /// with dual escape-hatch actions (`结束进程` + `另开分叉继续`, prepared for
  /// backend PR #504).
  factory SessionStatusSlotData.reconcileEscape({
    required AppLocalizations strings,
    bool unavailable = false,
    String? scopePill,
    VoidCallback? onEndProcess,
    VoidCallback? onForkContinue,
  }) => SessionStatusSlotData(
    slotKey: const ValueKey('session-status-slot-b'),
    placement: SessionStatusPlacement.composerDock,
    tone: SessionStatusTone.red,
    icon: Icons.error_outline,
    title: unavailable
        ? strings.statusSlotReconcileUnavailable
        : strings.statusSlotReconcileFailed,
    pill: scopePill,
    actions: [
      SessionStatusAction(
        key: const ValueKey('slot-b-end-process'),
        label: strings.statusSlotEndProcess,
        style: SessionStatusActionStyle.secondary,
        destructive: true,
        onPressed: onEndProcess,
      ),
      SessionStatusAction(
        key: const ValueKey('slot-b-fork-continue'),
        label: strings.statusSlotForkContinue,
        style: SessionStatusActionStyle.primary,
        onPressed: onForkContinue,
      ),
    ],
  );

  final Key? slotKey;
  final SessionStatusPlacement placement;
  final SessionStatusTone tone;
  final IconData icon;
  final String title;
  final String? busyTitle;
  final String? pill;
  final bool busy;
  final List<SessionStatusAction> actions;
  final String? semanticLabel;
}

@immutable
class _SlotPalette {
  const _SlotPalette({
    required this.bg,
    required this.border,
    required this.fg,
    required this.pillBg,
    required this.primaryBg,
    required this.primaryFg,
    required this.destructiveFg,
    required this.destructiveBorder,
  });

  final Color bg;
  final Color border;
  final Color fg;
  final Color pillBg;
  final Color primaryBg;
  final Color primaryFg;
  final Color destructiveFg;
  final Color destructiveBorder;

  static _SlotPalette resolve(SessionStatusTone tone, BuildContext context) {
    final colors = AppColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final destructiveFg = colors.failed.text;
    final destructiveBorder = colors.failed.main.withValues(
      alpha: dark ? 0.50 : 0.45,
    );
    _SlotPalette tinted(StatusColors status) {
      final bg = Color.alphaBlend(
        dark
            ? status.main.withValues(alpha: 0.14)
            : status.soft.withValues(alpha: 0.72),
        colors.surface,
      );
      return _SlotPalette(
        bg: bg,
        border: status.main.withValues(alpha: dark ? 0.42 : 0.44),
        fg: status.text,
        pillBg: dark
            ? Color.alphaBlend(status.soft, colors.surface)
            : status.soft,
        primaryBg: dark ? status.main : status.text,
        primaryFg: dark ? colors.onProminent : colors.surface,
        destructiveFg: destructiveFg,
        destructiveBorder: destructiveBorder,
      );
    }

    return switch (tone) {
      SessionStatusTone.amber => tinted(colors.waiting),
      SessionStatusTone.red => tinted(colors.failed),
      SessionStatusTone.blue => tinted(colors.running),
      SessionStatusTone.muted => _SlotPalette(
        bg: dark ? colors.surface : colors.surface2,
        border: colors.separator,
        fg: colors.neutral.text,
        pillBg: colors.neutral.soft,
        primaryBg: colors.prominent,
        primaryFg: colors.onProminent,
        destructiveFg: destructiveFg,
        destructiveBorder: destructiveBorder,
      ),
    };
  }
}

/// Fixed single-line status slot for Slot A (top environment bar) and Slot B
/// (above-composer dock bar).
///
/// Honors U44 (<300 ms silent, 300 ms+ native spinner), U16 (silent dimming of
/// disabled actions), U68 (zero explanatory prose), and accessible 44 pt tap
/// targets around compact 28 pt capsule controls.
class SessionStatusSlot extends StatefulWidget {
  const SessionStatusSlot({
    super.key,
    required this.data,
    this.spinnerDelay = const Duration(milliseconds: 300),
  });

  final SessionStatusSlotData data;
  final Duration spinnerDelay;

  @override
  State<SessionStatusSlot> createState() => _SessionStatusSlotState();
}

class _SessionStatusSlotState extends State<SessionStatusSlot> {
  Timer? _busyTimer;
  bool _showSpinner = false;

  @override
  void initState() {
    super.initState();
    _syncBusyTimer();
  }

  @override
  void didUpdateWidget(SessionStatusSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data.busy != widget.data.busy ||
        oldWidget.spinnerDelay != widget.spinnerDelay) {
      _syncBusyTimer();
    }
  }

  @override
  void dispose() {
    _busyTimer?.cancel();
    super.dispose();
  }

  void _syncBusyTimer() {
    _busyTimer?.cancel();
    _busyTimer = null;
    if (!widget.data.busy) {
      _showSpinner = false;
      return;
    }
    if (widget.spinnerDelay <= Duration.zero) {
      _showSpinner = true;
      return;
    }
    _showSpinner = false;
    _busyTimer = Timer(widget.spinnerDelay, () {
      if (mounted && widget.data.busy) {
        setState(() => _showSpinner = true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final palette = _SlotPalette.resolve(data.tone, context);
    final isTop = data.placement == SessionStatusPlacement.topBar;
    final displayTitle = _showSpinner && data.busyTitle != null
        ? data.busyTitle!
        : data.title;
    final decoration = isTop
        ? BoxDecoration(
            color: palette.bg,
            border: Border(
              bottom: BorderSide(color: palette.border, width: 0.75),
            ),
          )
        : BoxDecoration(
            color: palette.bg,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: palette.border, width: 1),
          );

    final leading = _showSpinner
        ? const SizedBox(
            key: ValueKey('status-slot-spinner'),
            width: 15,
            height: 15,
            child: Center(child: LiquidGlassActivityIndicator(size: 14)),
          )
        : Icon(data.icon, size: isTop ? 14 : 15, color: palette.fg);

    final titleBlock = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        leading,
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            displayTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.rowSubtitle.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: palette.fg,
              height: 1.25,
            ),
          ),
        ),
        if (data.pill != null && data.pill!.isNotEmpty) ...[
          const SizedBox(width: 6),
          Flexible(
            flex: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: palette.pillBg,
                borderRadius: BorderRadius.circular(AppRadius.xl),
              ),
              child: Text(
                data.pill!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.meta.copyWith(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: palette.fg,
                  height: 1.2,
                ),
              ),
            ),
          ),
        ],
      ],
    );

    final actionWidgets = [
      for (final action in data.actions)
        _SlotActionButton(action: action, palette: palette, compact: isTop),
    ];

    final content = LayoutBuilder(
      builder: (context, constraints) {
        final scaledFont = MediaQuery.textScalerOf(context).scale(13);
        final stackActions =
            actionWidgets.length >= 2 &&
            (constraints.maxWidth < 340 || scaledFont > 16);
        if (stackActions) {
          return DecoratedBox(
            decoration: decoration,
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                isTop ? 14 : 12,
                6,
                isTop ? 10 : 8,
                4,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  titleBlock,
                  const SizedBox(height: 2),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Wrap(
                      spacing: 4,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: actionWidgets,
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        // Keep the visual bar height at 36 pt (top) / 40 pt (bottom) while
        // giving every button a genuine >= 44x44 pt hit-testable area inside
        // the slot's own RenderBox bounds (D6 §2.3).
        return Stack(
          children: [
            Positioned.fill(
              top: isTop ? 0 : 2,
              bottom: isTop ? 8 : 2,
              child: DecoratedBox(decoration: decoration),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  isTop ? 14 : 12,
                  0,
                  actionWidgets.isEmpty ? (isTop ? 14 : 12) : 6,
                  0,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: isTop
                          ? Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 36,
                                ),
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: titleBlock,
                                ),
                              ),
                            )
                          : titleBlock,
                    ),
                    if (actionWidgets.isNotEmpty) const SizedBox(width: 6),
                    for (var i = 0; i < actionWidgets.length; i++) ...[
                      if (i > 0) const SizedBox(width: 4),
                      actionWidgets[i],
                    ],
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );

    final semantic =
        data.semanticLabel ??
        [
          displayTitle,
          if (data.pill != null && data.pill!.isNotEmpty) data.pill!,
        ].join(', ');

    return Semantics(
      container: true,
      liveRegion: true,
      label: semantic,
      child: KeyedSubtree(
        key: data.slotKey,
        child: Material(type: MaterialType.transparency, child: content),
      ),
    );
  }
}

class _SlotActionButton extends StatelessWidget {
  const _SlotActionButton({
    required this.action,
    required this.palette,
    required this.compact,
  });

  final SessionStatusAction action;
  final _SlotPalette palette;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final enabled = action.onPressed != null;
    final isPrimary = action.style == SessionStatusActionStyle.primary;
    final bg = isPrimary
        ? palette.primaryBg
        : palette.pillBg.withValues(alpha: 0.45);
    final fg = isPrimary
        ? palette.primaryFg
        : (action.destructive ? palette.destructiveFg : palette.fg);
    final borderColor = isPrimary
        ? Colors.transparent
        : (action.destructive ? palette.destructiveBorder : palette.border);

    final capsule = Container(
      constraints: BoxConstraints(minHeight: compact ? 26 : 28),
      padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 11, vertical: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: isPrimary ? null : Border.all(color: borderColor, width: 1),
      ),
      child: Text(
        action.label,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: AppText.meta.copyWith(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: fg,
          height: 1.15,
        ),
      ),
    );

    // Maintain a >= 44x44 pt accessible tap region (D6 §2.3) around the
    // compact 26/28 pt capsule while keeping disabled controls silently dimmed
    // at 0.36 (light) / 0.32 (dark) (D6 §2.4 / U16).
    final dark = Theme.of(context).brightness == Brightness.dark;
    final disabledOpacity = dark ? 0.32 : 0.36;
    final visual = enabled
        ? capsule
        : Opacity(opacity: disabledOpacity, child: capsule);
    final hitArea = ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      child: Padding(
        padding: compact
            ? const EdgeInsets.fromLTRB(2, 5, 2, 13)
            : const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
        child: Center(widthFactor: 1, heightFactor: 1, child: visual),
      ),
    );

    return Semantics(
      button: true,
      enabled: enabled,
      label: action.label,
      excludeSemantics: true,
      child: InkWell(
        key: action.key,
        onTap: action.onPressed,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        child: hitArea,
      ),
    );
  }
}

/// Resolves Slot A (top environment bar) with strict single-row priority:
/// 1. Computer offline / reconnecting (`电脑离线` + `重试连接`)
/// 2. Project Agent delegation paused (`委派已暂停` + `[N 条汇报]` + `恢复`)
SessionStatusSlotData? resolveTopStatusSlot({
  required AppLocalizations strings,
  required bool valid,
  required bool offline,
  required bool reconnecting,
  String? computerName,
  VoidCallback? onRetryConnection,
  SessionOrchestration? orchestration,
  required bool canResumeDelegation,
  required bool resumingDelegation,
  VoidCallback? onResumeDelegation,
}) {
  if (!valid) return null;
  if (offline || reconnecting) {
    final trimmedName = computerName?.trim();
    final title = trimmedName != null && trimmedName.isNotEmpty
        ? strings.statusSlotComputerOfflineNamed(trimmedName)
        : strings.statusSlotComputerOffline;
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-a'),
      placement: SessionStatusPlacement.topBar,
      tone: reconnecting ? SessionStatusTone.blue : SessionStatusTone.muted,
      icon: Icons.cloud_off_outlined,
      title: title,
      busyTitle: strings.statusSlotReconnecting,
      busy: reconnecting,
      actions: reconnecting
          ? const []
          : [
              SessionStatusAction(
                key: const ValueKey('slot-a-retry-connection'),
                label: strings.retryConnection,
                style: SessionStatusActionStyle.secondary,
                onPressed: onRetryConnection,
              ),
            ],
    );
  }

  if (orchestration != null &&
      orchestration.isLead &&
      orchestration.paused &&
      !orchestration.recovering) {
    final reports = orchestration.reports;
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-a'),
      placement: SessionStatusPlacement.topBar,
      tone: resumingDelegation
          ? SessionStatusTone.blue
          : SessionStatusTone.amber,
      icon: Icons.pause_circle_outline,
      title: strings.delegationPaused,
      busyTitle: strings.statusSlotResuming,
      pill: reports > 0 ? strings.statusSlotPendingReportsCount(reports) : null,
      busy: resumingDelegation,
      actions: [
        SessionStatusAction(
          key: const ValueKey('slot-a-delegation-resume'),
          label: strings.resume,
          style: SessionStatusActionStyle.primary,
          onPressed: canResumeDelegation && !resumingDelegation
              ? onResumeDelegation
              : null,
        ),
      ],
    );
  }

  return null;
}

const _externalOccupiedReasons = {
  'codex-owner-busy',
  'claude-owner-busy',
  'claude-background-session-running',
  'owner-opened-elsewhere',
};

const _unconfirmedOutcomeReasons = {
  'control-outcome-unconfirmed',
  'reconcile-required',
  'turn-outcome-unknown',
};

/// Resolves Slot B (above-composer dock bar) with strict single-row priority:
/// 1. Reconcile (`核对中` / `核对失败` / `结果未确认 [队列] + 核对`, merging turn
///    & queue reconcile into one bar)
/// 2. Session unavailable / ownership (`占用中`, `未连接`, `仅可查看`,
///    `版本不兼容` — mobile U35 compliant, never `交回终端` / `连接终端`)
/// 3. Queue paused (`排队已暂停` + optional count pill + 2-char `恢复`,
///    yielding to `UsageLimitNotice` auto-continue when scheduled)
SessionStatusSlotData? resolveComposerStatusSlot({
  required AppLocalizations strings,
  required ConversationController controller,
  required ConversationControls controls,
  SessionOrchestration? orchestration,
  required bool hasActiveRequestCard,
  required bool usageLimitTakesPriority,
  required VoidCallback onReconcile,
  required VoidCallback onResumeSchedule,
  required VoidCallback onTakeOver,
}) {
  if (!controller.valid) return null;
  final live = controller.live;
  final schedule = controls.schedule;
  final scheduleRequiresReconcile =
      schedule?.paused == true && schedule!.requiresReconcile;
  final schedulePaused =
      schedule?.paused == true && !schedule!.requiresReconcile;
  final liveUnconfirmed = _unconfirmedOutcomeReasons.contains(live?.reason);
  final needsReconcile = scheduleRequiresReconcile || liveUnconfirmed;
  final scopePill = scheduleRequiresReconcile
      ? strings.statusSlotScopeQueue
      : null;

  // Priority 1: Reconcile in progress stays visible even while post-reconcile
  // initialize() reloads live/history state, preventing slot flicker.
  if (controls.reconcilingManaged) {
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-b'),
      placement: SessionStatusPlacement.composerDock,
      tone: SessionStatusTone.blue,
      icon: Icons.sync,
      title: strings.statusSlotReconciling,
      busyTitle: strings.statusSlotReconciling,
      pill: scopePill,
      busy: true,
    );
  }

  if (controller.loading) return null;

  if (needsReconcile && controls.managedReconciled == false) {
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-b'),
      placement: SessionStatusPlacement.composerDock,
      tone: SessionStatusTone.red,
      icon: Icons.error_outline,
      title: strings.statusSlotReconcileFailed,
      pill: scopePill,
      actions: [
        SessionStatusAction(
          key: const ValueKey('slot-b-reconcile'),
          label: strings.statusSlotRetryReconcile,
          style: SessionStatusActionStyle.primary,
          onPressed: controls.canReconcileManaged ? onReconcile : null,
        ),
      ],
    );
  }

  if (needsReconcile) {
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-b'),
      placement: SessionStatusPlacement.composerDock,
      tone: SessionStatusTone.amber,
      icon: Icons.warning_amber_rounded,
      title: strings.statusSlotOutcomeUnconfirmed,
      pill: scopePill,
      actions: [
        SessionStatusAction(
          key: const ValueKey('slot-b-reconcile'),
          label: strings.statusSlotReconcile,
          style: SessionStatusActionStyle.primary,
          onPressed: controls.canReconcileManaged ? onReconcile : null,
        ),
      ],
    );
  }

  // Do not stack Slot B beneath an open approval, question, or passive verify
  // card.
  if (hasActiveRequestCard) return null;

  // Priority 2: Mobile-safe session unavailable / ownership states (U35).
  // No persistent manual "Refresh" button lives in Slot B: occupancy and
  // disconnected states refresh automatically on foreground resume, stream
  // reconnect, and host state pushes.
  final availability = controller.composerAvailability;
  if (controls.terminalClaude &&
      !controller.canSend &&
      live?.status != 'running' &&
      !controller.connectionRestoring) {
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-b'),
      placement: SessionStatusPlacement.composerDock,
      tone: SessionStatusTone.muted,
      icon: Icons.desktop_mac_outlined,
      title: strings.statusSlotOccupied,
      actions: [
        SessionStatusAction(
          key: const ValueKey('slot-b-takeover'),
          label: strings.statusSlotTakeOver,
          style: SessionStatusActionStyle.primary,
          onPressed: controls.terminalHandoverReady && !controller.acting
              ? onTakeOver
              : null,
        ),
      ],
    );
  }

  final externalHeld =
      live != null &&
      !live.followsExternalTurn &&
      !controller.canSend &&
      (live.executionLocation == 'external' ||
          _externalOccupiedReasons.contains(live.ownershipReason));
  if (externalHeld && !controller.connectionRestoring) {
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-b'),
      placement: SessionStatusPlacement.composerDock,
      tone: SessionStatusTone.muted,
      icon: Icons.desktop_mac_outlined,
      title: strings.statusSlotOccupied,
    );
  }

  if (availability == ComposerAvailability.unavailable &&
      !controller.connectionRestoring) {
    final capabilities =
        controller.capabilities?.sessionId == controller.session.id
        ? controller.capabilities
        : null;
    final reason =
        live?.reason ??
        capabilities?.features['send']?.reason ??
        capabilities?.reason;
    switch (reason) {
      case 'dsh-version-unsupported' ||
          'cli-version-unsupported' ||
          'protocol-incompatible':
        return SessionStatusSlotData(
          slotKey: const ValueKey('session-status-slot-b'),
          placement: SessionStatusPlacement.composerDock,
          tone: SessionStatusTone.red,
          icon: Icons.error_outline,
          title: strings.statusSlotIncompatibleVersion,
        );
      case 'dsh-runtime-offline' || 'runtime-offline' || 'provider-offline':
        return SessionStatusSlotData(
          slotKey: const ValueKey('session-status-slot-b'),
          placement: SessionStatusPlacement.composerDock,
          tone: SessionStatusTone.muted,
          icon: Icons.link_off,
          title: strings.statusSlotNotConnected,
        );
      case 'dsh-session-controller-unavailable' || 'read-only' || 'view-only':
        return SessionStatusSlotData(
          slotKey: const ValueKey('session-status-slot-b'),
          placement: SessionStatusPlacement.composerDock,
          tone: SessionStatusTone.muted,
          icon: Icons.visibility_outlined,
          title: strings.statusSlotViewOnly,
        );
      default:
        break;
    }
  }

  // Priority 3: Queue paused (PR #514), yielding to UsageLimitNotice when an
  // automatic continue is already scheduled.
  if (schedulePaused && !usageLimitTakesPriority) {
    final pendingCount = controls.pendingQueue.length;
    final reports = orchestration != null && orchestration.isLead
        ? orchestration.reports
        : 0;
    final pill = pendingCount > 0
        ? strings.statusSlotPendingQueueCount(pendingCount)
        : (reports > 0 ? strings.statusSlotPendingReportsCount(reports) : null);
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-b'),
      placement: SessionStatusPlacement.composerDock,
      tone: controls.resumingQueue
          ? SessionStatusTone.blue
          : SessionStatusTone.amber,
      icon: Icons.pause_circle_outline,
      title: strings.statusSlotQueuePaused,
      busyTitle: strings.statusSlotResuming,
      pill: pill,
      busy: controls.resumingQueue,
      actions: [
        SessionStatusAction(
          key: const ValueKey('slot-b-queue-resume'),
          label: strings.resume,
          style: SessionStatusActionStyle.primary,
          onPressed: controls.canResumeSchedule ? onResumeSchedule : null,
        ),
      ],
    );
  }

  return null;
}
