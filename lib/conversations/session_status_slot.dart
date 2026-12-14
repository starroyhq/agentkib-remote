import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/strings.dart';
import '../ui/activity_indicator.dart';
import '../ui/app_theme.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';
import 'conversation_controls.dart';
import 'queue_pause_guard.dart';
import 'usage_limit_notice.dart';

const _queueResumeActionKey = ValueKey('slot-b-queue-resume');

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
    this.guardScope,
    this.displayedGeneration,
    this.liveGeneration,
  });

  final Key? key;
  final String label;
  final VoidCallback? onPressed;
  final SessionStatusActionStyle style;
  final bool destructive;

  /// Optional scope identifier for [QueuePauseActionGuard]; changing it clears
  /// any tracked pointer state so protection never leaks across sessions.
  final String? guardScope;

  /// Pause-batch generation represented by the painted action button.
  final int? displayedGeneration;

  /// Live getter returning the current pause-batch generation.
  final int Function()? liveGeneration;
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

  /// Recovery for a background writer that the host can stop.
  factory SessionStatusSlotData.occupiedProcessEscape({
    required AppLocalizations strings,
    String? scopePill,
    VoidCallback? onEndProcess,
    VoidCallback? onForkContinue,
    bool busy = false,
  }) => SessionStatusSlotData(
    slotKey: const ValueKey('session-status-slot-b'),
    placement: SessionStatusPlacement.composerDock,
    tone: SessionStatusTone.red,
    icon: Icons.error_outline,
    title: strings.statusSlotOccupied,
    pill: scopePill,
    busy: busy,
    actions: [
      SessionStatusAction(
        key: const ValueKey('slot-b-end-process'),
        label: strings.statusSlotEndProcess,
        style: SessionStatusActionStyle.secondary,
        destructive: true,
        onPressed: onEndProcess,
      ),
      if (onForkContinue != null)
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

  SessionStatusAction? get queueResumeAction {
    for (final action in actions) {
      if (action.key == _queueResumeActionKey) return action;
    }
    return null;
  }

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

    final amber = AmberStatusSlotPalette.resolve(context);
    return switch (tone) {
      SessionStatusTone.amber => _SlotPalette(
        bg: amber.bg,
        border: amber.border,
        fg: amber.fg,
        pillBg: amber.pillBg,
        primaryBg: dark ? colors.waiting.main : colors.waiting.text,
        primaryFg: dark ? colors.onProminent : colors.surface,
        destructiveFg: destructiveFg,
        destructiveBorder: destructiveBorder,
      ),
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
            child: Center(child: AppActivityIndicator(size: 14)),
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

    final semantic =
        data.semanticLabel ??
        [
          displayTitle,
          if (data.pill != null && data.pill!.isNotEmpty) data.pill!,
        ].join(', ');

    final semanticTitleBlock = Semantics(
      container: true,
      liveRegion: true,
      label: semantic,
      excludeSemantics: true,
      child: titleBlock,
    );

    final actionWidgets = [
      for (final action in data.actions)
        _SlotActionButton(
          key: action.key == null ? null : ObjectKey(action.key),
          action: action,
          palette: palette,
          compact: isTop,
        ),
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
                  semanticTitleBlock,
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
                                  child: semanticTitleBlock,
                                ),
                              ),
                            )
                          : semanticTitleBlock,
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

    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: KeyedSubtree(
        key: data.slotKey,
        child: Material(type: MaterialType.transparency, child: content),
      ),
    );
  }
}

class _SlotActionButton extends StatefulWidget {
  const _SlotActionButton({
    super.key,
    required this.action,
    required this.palette,
    required this.compact,
  });

  final SessionStatusAction action;
  final _SlotPalette palette;
  final bool compact;

  @override
  State<_SlotActionButton> createState() => _SlotActionButtonState();
}

class _SlotActionButtonState extends State<_SlotActionButton> {
  final QueuePauseActionGuard _guard = QueuePauseActionGuard();
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(onKeyEvent: _handleKeyEvent);
  }

  @override
  void didUpdateWidget(_SlotActionButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.action.key != widget.action.key ||
        oldWidget.action.guardScope != widget.action.guardScope) {
      _guard.reset();
    }
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _activate({required bool fromPointer}) {
    final onPressed = widget.action.onPressed;
    if (onPressed == null) return;
    if (!_guard.allowActivation(
      ready: true,
      displayedGeneration: widget.action.displayedGeneration,
      liveGeneration: widget.action.liveGeneration?.call(),
      fromPointer: fromPointer,
    )) {
      return;
    }
    onPressed();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!isQueueResumeActivationKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent || event.synthesized) {
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    _activate(fromPointer: false);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final action = widget.action;
    final palette = widget.palette;
    final compact = widget.compact;
    final enabled = action.onPressed != null;
    final isPrimary = action.style == SessionStatusActionStyle.primary;
    final colors = AppColors.of(context);
    final bg = !enabled
        ? colors.surface2
        : isPrimary
        ? palette.primaryBg
        : Color.alphaBlend(palette.pillBg.withValues(alpha: 0.45), palette.bg);
    final fg = !enabled
        ? colors.textTertiary
        : isPrimary
        ? palette.primaryFg
        : (action.destructive ? palette.destructiveFg : palette.fg);
    final borderColor = !enabled
        ? colors.textTertiary
        : (action.destructive ? palette.destructiveBorder : palette.border);

    final capsule = Container(
      constraints: BoxConstraints(minHeight: compact ? 26 : 28),
      padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 11, vertical: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: enabled && isPrimary
            ? null
            : Border.all(color: borderColor, width: 1),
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

    // Keep the >= 44x44 pt hit area around the compact capsule.
    final hitArea = ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      child: Padding(
        padding: compact
            ? const EdgeInsets.fromLTRB(2, 5, 2, 13)
            : const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
        child: Center(widthFactor: 1, heightFactor: 1, child: capsule),
      ),
    );

    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      label: action.label,
      onTap: enabled ? () => _activate(fromPointer: false) : null,
      excludeSemantics: true,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) => _guard.handlePointerDown(
          event,
          ready: enabled,
          displayedGeneration: action.displayedGeneration,
          liveGeneration: action.liveGeneration?.call(),
        ),
        onPointerUp: (event) => _guard.handlePointerUp(
          event,
          liveGeneration: action.liveGeneration?.call(),
        ),
        onPointerCancel: _guard.handlePointerCancel,
        child: InkWell(
          key: action.key,
          focusNode: _focusNode,
          onTap: enabled ? () => _activate(fromPointer: true) : null,
          borderRadius: BorderRadius.circular(AppRadius.xl),
          child: hitArea,
        ),
      ),
    );
  }
}

enum SessionConnectionStatus { connecting, interrupted, computerOffline }

/// Actionable connection and delegation states share the composer capsule.
SessionStatusSlotData? resolveConversationActionStatus({
  required AppLocalizations strings,
  required bool offline,
  String? computerName,
  VoidCallback? onRetryConnection,
  SessionOrchestration? orchestration,
  bool canResumeDelegation = false,
  bool resumingDelegation = false,
  VoidCallback? onResumeDelegation,
}) {
  if (offline) {
    final name = computerName?.trim();
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-a'),
      placement: SessionStatusPlacement.composerDock,
      tone: SessionStatusTone.muted,
      icon: Icons.cloud_off_outlined,
      title: name != null && name.isNotEmpty
          ? strings.statusSlotComputerOfflineNamed(name)
          : strings.statusSlotComputerOffline,
      actions: [
        SessionStatusAction(
          key: const ValueKey('slot-a-retry-connection'),
          label: strings.offlineRetryShort,
          onPressed: onRetryConnection,
        ),
      ],
    );
  }

  if (orchestration != null &&
      orchestration.isLead &&
      orchestration.paused &&
      !orchestration.recovering &&
      (canResumeDelegation || resumingDelegation)) {
    final reports = orchestration.reports;
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-a'),
      placement: SessionStatusPlacement.composerDock,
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

const _loginRequiredPauseReasons = {
  'devin-login-required',
  'antigravity-login-required',
  'claude-login-required',
  'codex-login-required',
  'dsh-login-required',
  'login-required',
  'auth-required',
  'unauthenticated',
};

String? _specialPauseReasonTitle({
  required AppLocalizations strings,
  required ConversationControls controls,
  required LiveState? live,
  required Locale? locale,
}) {
  if (controls.resumeQueueFailed) return strings.statusSlotResumeFailed;
  final reason = controls.pausedQueueReason;
  if (reason == null) return null;
  if (_loginRequiredPauseReasons.contains(reason)) {
    return strings.notSignedIn;
  }
  if (reason == 'usage-limit') {
    final continueAt = live?.usageLimit?.continueAt;
    if (continueAt != null && locale != null) {
      return strings.usageLimitWaiting(usageLimitTime(locale, continueAt));
    }
    return strings.usageLimited;
  }
  return null;
}

/// Slot B shows session availability and a paused queue with its resume action.
SessionStatusSlotData? resolveComposerStatusSlot({
  required AppLocalizations strings,
  required ConversationController controller,
  required ConversationControls controls,
  SessionOrchestration? orchestration,
  required bool hasActiveRequestCard,
  bool composerReplaced = false,
  bool writerRestart = false,
  Locale? locale,
  required ValueChanged<int> onResumeSchedule,
  required VoidCallback onTakeOver,
  required ValueChanged<int> onEndProcess,
  required ValueChanged<int> onRecoveryFork,
}) {
  if (!controller.valid) return null;
  final live = controller.live;
  if (controller.loading || hasActiveRequestCard) return null;

  if (!writerRestart) {
    final busy = controller.endingOwnedProcess;
    final revision = live?.revision;
    if (revision != null &&
        !controller.connectionRestoring &&
        (busy || controller.canEndOwnedProcess)) {
      final canFork =
          !busy &&
          controller.capabilities?.allows('recovery-fork') == true &&
          controls.allowed('fork', revision: revision);
      return SessionStatusSlotData.occupiedProcessEscape(
        strings: strings,
        scopePill: strings.statusSlotBackgroundProcess,
        busy: busy,
        onEndProcess: busy ? null : () => onEndProcess(revision),
        onForkContinue: canFork ? () => onRecoveryFork(revision) : null,
      );
    }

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
  }

  final paused = controls.isQueuePaused;
  final resuming = controls.resumingQueue && controls.hasQueueResumeAccess;
  if (!paused && !resuming) return null;

  final hasPending = controls.hasPendingQueue;
  final reason = controls.pausedQueueReason;
  if (hasPending == false && reason != 'scheduled-input-unconfirmed') {
    return null;
  }

  if (controls.stopPausesQueue) {
    if (!composerReplaced) {
      // Composer is visible and stably owns queue recovery regardless of draft
      // content or running state. Slot B renders at most a reason-only hint
      // and never a duplicate Resume button.
      final reasonTitle = _specialPauseReasonTitle(
        strings: strings,
        controls: controls,
        live: live,
        locale: locale,
      );
      if (reasonTitle == null) return null;
      return SessionStatusSlotData(
        slotKey: const ValueKey('session-status-slot-b'),
        placement: SessionStatusPlacement.composerDock,
        tone: SessionStatusTone.amber,
        icon: Icons.error_outline,
        title: reasonTitle,
      );
    }
    // Composer is replaced (readOnly or writerRestart): keep the sole Resume
    // button in Slot B only while the queue is resumable (or resuming).
    final canResume = controls.isQueueResumable;
    if (!canResume && !resuming) return null;
    final failed = canResume && controls.resumeQueueFailed;
    final pendingCount = hasPending == true ? controls.pendingQueue.length : 0;
    final pauseGeneration = controls.queuePauseGeneration;
    return SessionStatusSlotData(
      slotKey: const ValueKey('session-status-slot-b'),
      placement: SessionStatusPlacement.composerDock,
      tone: resuming
          ? SessionStatusTone.blue
          : failed
          ? SessionStatusTone.red
          : SessionStatusTone.amber,
      icon: Icons.pause_circle_outline,
      title: failed
          ? strings.statusSlotResumeFailed
          : strings.statusSlotQueuePaused,
      busyTitle: strings.statusSlotResuming,
      pill: pendingCount > 0
          ? strings.statusSlotPendingQueueCount(pendingCount)
          : null,
      busy: resuming,
      actions: [
        SessionStatusAction(
          key: _queueResumeActionKey,
          label: failed ? strings.retry : strings.resume,
          style: SessionStatusActionStyle.primary,
          guardScope: controller.session.id,
          displayedGeneration: pauseGeneration,
          liveGeneration: () => controls.queuePauseGeneration,
          onPressed: canResume
              ? () => onResumeSchedule(pauseGeneration)
              : null,
        ),
      ],
    );
  }

  // Compatibility fallback for older hosts without stop-pauses-queue.
  final schedule = controls.schedule;
  if (schedule == null || !schedule.paused || schedule.requiresReconcile) {
    return null;
  }
  if (controls.isScheduledQuotaContinuation) return null;
  final canResume = controls.canResumeSchedule;
  if (!canResume && !resuming) return null;
  final pendingCount = hasPending == true ? controls.pendingQueue.length : 0;
  final pauseGeneration = controls.queuePauseGeneration;
  return SessionStatusSlotData(
    slotKey: const ValueKey('session-status-slot-b'),
    placement: SessionStatusPlacement.composerDock,
    tone: resuming ? SessionStatusTone.blue : SessionStatusTone.amber,
    icon: Icons.pause_circle_outline,
    title: strings.statusSlotQueuePaused,
    busyTitle: strings.statusSlotResuming,
    pill: pendingCount > 0
        ? strings.statusSlotPendingQueueCount(pendingCount)
        : null,
    busy: resuming,
    actions: [
      SessionStatusAction(
        key: _queueResumeActionKey,
        label: strings.resume,
        style: SessionStatusActionStyle.primary,
        guardScope: controller.session.id,
        displayedGeneration: pauseGeneration,
        liveGeneration: () => controls.queuePauseGeneration,
        onPressed: canResume
            ? () => onResumeSchedule(pauseGeneration)
            : null,
      ),
    ],
  );
}
