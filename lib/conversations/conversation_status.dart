import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/activity_indicator.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/duo_layout.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';
import 'composer_strings.dart';
import 'conversation_controller.dart';
import 'request_prompts.dart' show activeLiveQuestions;
import 'turn_plan.dart';

/// The context usage a conversation reports. It keeps the newest report, and
/// treats the report from before a compaction as stale until a newer one
/// arrives. The conversation and its Details page share one observer.
class ContextUsageWatch {
  ContextUsage? usage, afterCompaction;
  LiveState? blockedLive;
  bool compacting = false;

  /// Whether this device may read the conversation's context usage.
  static bool authorized(ConversationController controller) =>
      controller.valid &&
      controller.host.access?.device?.accessMode == 'full' &&
      controller.host.access?.device?.advancedControl == true;

  bool _newer(ContextUsage next, ContextUsage old) =>
      next.reportGeneration != null &&
          (old.reportGeneration == null ||
              next.reportGeneration! > old.reportGeneration!) ||
      next.reportGeneration == old.reportGeneration &&
          next.reportId != null &&
          (old.reportId == null || next.reportId! > old.reportId!) ||
      next.reportId == null &&
          old.reportId == null &&
          next.json['updatedAt'] != null &&
          next.json['updatedAt'] != old.json['updatedAt'];

  /// Takes the conversation's latest report, unless it is older than the one
  /// kept.
  void observe(ConversationController controller) {
    final live = controller.live;
    if (!authorized(controller)) {
      usage = afterCompaction = null;
      compacting = false;
      blockedLive = live;
      return;
    }
    if (identical(blockedLive, live)) return;
    final next = controller.effectiveUsage;
    if (next != null) {
      final previous = usage;
      final olderGeneration =
          previous?.reportGeneration != null &&
          (next.reportGeneration == null ||
              next.reportGeneration! < previous!.reportGeneration!);
      final olderReport =
          next.reportGeneration == previous?.reportGeneration &&
          next.reportId != null &&
          previous?.reportId != null &&
          next.reportId! < previous!.reportId!;
      if (olderGeneration || olderReport) return;
      usage = next;
      compacting = live?.activity == 'compacting';
      if (compacting) {
        afterCompaction ??= next;
      } else if (afterCompaction != null &&
          next.state != 'pending' &&
          next.state != 'stale' &&
          _newer(next, afterCompaction!)) {
        afterCompaction = null;
      }
    } else {
      compacting = live?.activity == 'compacting';
    }
  }

  double? get percent {
    final used = usage?.usedTokens, total = usage?.contextWindow;
    if (usage == null ||
        (!usage!.available && !{'pending', 'stale'}.contains(usage!.state)) ||
        used == null ||
        used < 0 ||
        total == null ||
        total <= 0) {
      return null;
    }
    return (used / total * 100).clamp(0, 100);
  }

  /// `ready`, `stale`, `pending`, `compacting` or `unavailable`.
  String status(ConversationController controller) => !authorized(controller)
      ? 'unavailable'
      : compacting
      ? 'compacting'
      : !controller.connected || afterCompaction != null
      ? 'stale'
      : {'pending', 'stale', 'unavailable'}.contains(usage?.state)
      ? usage!.state!
      : percent != null && (usage?.state == null || usage?.state == 'ready')
      ? 'ready'
      : 'unavailable';

  /// The short form, such as "Context 42%", or null when there is nothing
  /// to show. Shows the latest known percentage without recency prose (U68).
  String? summary(AppLocalizations s, ConversationController controller) {
    final value = status(controller);
    if (value == 'unavailable' || value == 'compacting') return null;
    if (percent != null) return s.contextPercent(percent!.round());
    return null;
  }
}

/// The context usage report, kept current while it is open. Shows only values
/// (or compacting state) without recency/freshness explanations (U68).
Future<void> showContextUsage(
  BuildContext context,
  ConversationController controller,
  ContextUsageWatch usage,
) => showPaneAwareAlert<bool>(
  context: context,
  title: Text(context.strings.contextUsage),
  semanticLabel: context.strings.contextUsage,
  content: ListenableBuilder(
    listenable: controller,
    builder: (dialogContext, _) {
      final s = dialogContext.strings;
      if (!controller.valid) {
        return Text(s.hostChanged, textAlign: TextAlign.center);
      }
      usage.observe(controller);
      final authorized = ContextUsageWatch.authorized(controller);
      final percent = usage.percent;
      final state = usage.status(controller);
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state == 'compacting')
            Text(s.compacting, textAlign: TextAlign.center),
          if (authorized && percent != null) ...[
            if (state == 'compacting') const SizedBox(height: 12),
            Text(
              '${usage.usage!.usedTokens} / ${usage.usage!.contextWindow} (${percent.round()}%)',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            AppProgressView(
              progress: (percent / 100).clamp(0.0, 1.0),
              height: 6,
              semanticLabel: s.contextUsage,
              semanticValue: '${percent.round()}%',
            ),
          ] else if (state != 'compacting')
            const Text('—', textAlign: TextAlign.center),
        ],
      );
    },
  ),
  actions: [
    LiquidGlassAlertAction(
      value: false,
      label: MaterialLocalizations.of(context).closeButtonLabel,
      cancel: true,
    ),
  ],
);

/// A lightweight status at the transcript's end, scrolling with its messages.
/// Loading/connecting wait a second; only verified work displays as working.
/// Approval and question states still open [onOpenRequests].
class ConversationStatusStrip extends StatefulWidget {
  const ConversationStatusStrip({
    super.key,
    required this.controller,
    this.onOpenRequests,
  });
  final ConversationController controller;

  final VoidCallback? onOpenRequests;

  /// How long a disconnection lasts before the header shows a quiet status dot
  /// (aligned with desktop `#378`: silent under 2s, amber dot after 2s).
  static const settleDelay = Duration(seconds: 2);

  @override
  State<ConversationStatusStrip> createState() =>
      _ConversationStatusStripState();
}

class _ConversationStatusStripState extends State<ConversationStatusStrip>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  /// Whether this conversation has been connected while the strip was
  /// shown. Before that, a missing connection is still being made rather
  /// than lost.
  bool _wasConnected = false;
  bool _disconnectPending = false;
  bool _showDisconnectStatus = false;
  Timer? _disconnectTimer;

  ConversationController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_changed);
    _observeDisconnect();
  }

  @override
  void didUpdateWidget(ConversationStatusStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_changed);
      controller.addListener(_changed);
      _wasConnected = false;
      _disconnectPending = false;
      _showDisconnectStatus = false;
      _disconnectTimer?.cancel();
      _disconnectTimer = null;
      _observeDisconnect();
    }
  }

  @override
  void dispose() {
    _disconnectTimer?.cancel();
    controller.removeListener(_changed);
    super.dispose();
  }

  bool get _lost =>
      controller.connectionRestoring &&
      (_wasConnected ||
          controller.client.routeState == ConnectionRouteState.recovering);

  bool get _disconnected =>
      controller.valid &&
      controller.shouldReportConnectionLoss &&
      (controller.relayConnectionInterrupted ||
          controller.composerAvailability ==
              ComposerAvailability.reconnecting ||
          _lost);

  void _observeDisconnect() {
    if (controller.connected) _wasConnected = true;
    final disconnected = _disconnected;
    if (disconnected == _disconnectPending) return;
    _disconnectPending = disconnected;
    _showDisconnectStatus = false;
    _disconnectTimer?.cancel();
    _disconnectTimer = disconnected
        ? Timer(ConversationStatusStrip.settleDelay, () {
            if (mounted) setState(() => _showDisconnectStatus = true);
          })
        : null;
  }

  void _changed() {
    _observeDisconnect();
    if (mounted) setState(() {});
  }

  /// The reasons a client outside AgentKib holds a conversation.
  static const _heldElsewhere = {
    'codex-owner-busy',
    'claude-owner-busy',
    'claude-background-session-running',
    'owner-opened-elsewhere',
  };

  /// What the band says now, or null when it is not shown.
  (StatusTone, String, String?, bool?, VoidCallback?)? _content(
    AppLocalizations s,
  ) {
    final live = controller.live;
    if (controller.relaySendFailure case final error?) {
      final reason = switch (error.code) {
        'send_unavailable' => s.unavailable,
        'control_not_ready' || 'stale_revision' => s.staleRevision,
        'connection_failed' ||
        'network_unknown' ||
        'request_timeout' ||
        'timeout' ||
        'request_failed' ||
        'response_unknown' => s.computerConnectionUnavailable,
        _ => s.errorText(error),
      };
      return (StatusTone.neutral, s.relaySendUnavailable, reason, false, null);
    }
    if (controller.relayConnectionInterrupted) {
      return _showDisconnectStatus
          ? (
              StatusTone.neutral,
              _wasConnected ? s.reconnectingShort : s.connecting,
              null,
              true,
              null,
            )
          : null;
    }
    final availability = controller.composerAvailability;
    final agent = agentName(controller.session.agent);
    // Following the agent's own app is not being held elsewhere: this device
    // can send, answer and stop.
    final following = live?.followsExternalTurn == true;
    final elsewhere =
        live != null &&
        !following &&
        (live.executionLocation == 'external' ||
            _heldElsewhere.contains(live.ownershipReason));
    // As on the Web: the live state's reason, else why sending is not offered.
    final capabilities =
        controller.capabilities?.sessionId == controller.session.id
        ? controller.capabilities
        : null;
    final reason =
        live?.reason ??
        capabilities?.features['send']?.reason ??
        capabilities?.reason;
    final terminalClaude =
        controller.session.agent == 'claude-code' &&
        live?.isTerminalClaude == true;
    final hostReason =
        availability == ComposerAvailability.unavailable &&
            !(terminalClaude && reason == 'open-in-original-client')
        ? _hostReason(s, agent, reason)
        : null;
    final readOnly = {
      ComposerAvailability.readOnlyProtocol,
      ComposerAvailability.readOnlyHost,
      ComposerAvailability.readOnlyPermission,
    }.contains(availability);
    final activeQuestions = activeLiveQuestions(controller);
    // A connection loss supersedes old live state and shows a single short
    // status word in the strip after settleDelay, clearing automatically on
    // recovery (no explanatory prose, U68).
    return switch (availability) {
      _ when _lost =>
        _showDisconnectStatus
            ? (
                StatusTone.neutral,
                _wasConnected ? s.reconnectingShort : s.connecting,
                null,
                true,
                null,
              )
            : null,
      _ when live?.approvals.isNotEmpty == true => (
        StatusTone.waiting,
        s.composerAwaitingApproval,
        null,
        null,
        widget.onOpenRequests,
      ),
      _ when activeQuestions.isNotEmpty => (
        StatusTone.waiting,
        s.composerAwaitingAnswer,
        null,
        null,
        widget.onOpenRequests,
      ),
      ComposerAvailability.reconnecting =>
        _showDisconnectStatus
            ? (
                StatusTone.neutral,
                _wasConnected ? s.reconnectingShort : s.connecting,
                null,
                true,
                null,
              )
            : null,
      ComposerAvailability.loading => null,
      ComposerAvailability.compacting => (
        StatusTone.running,
        s.compacting,
        null,
        null,
        null,
      ),
      _ when live?.status == 'running' || live?.externalTurn?.running == true =>
        (StatusTone.running, s.conversationWorking, null, null, null),
      // The restart hint already owns the header and composer replacement.
      _ when controller.writerRestartRequired => null,
      // Native ownership by itself is not evidence of ongoing work.
      _ when elsewhere => null,
      // A Devin turn that ended without running leaves the session idle and
      // sendable, so the composer is not the place that says why; as on the
      // desktop the band shows the reason.
      ComposerAvailability.ready
          when live?.executionMode == 'devin-print' &&
              live?.status == 'idle' &&
              s.hostReasonText(live?.reason) != null =>
        (
          StatusTone.neutral,
          s.hostReasonText(live?.reason)!,
          null,
          false,
          null,
        ),
      // Idle, running here, or sending: the composer's button shows it.
      ComposerAvailability.ready ||
      ComposerAvailability.running ||
      ComposerAvailability.submitting ||
      ComposerAvailability.resolving ||
      ComposerAvailability.uploading => null,
      // A read-only conversation has no composer button, so the band says
      // when it runs.
      _ when readOnly =>
        live == null || live.status == 'idle'
            ? null
            : (StatusTone.running, s.running, null, null, null),
      // AgentKib does not control this agent: the conversation is only read.
      ComposerAvailability.unavailable
          when !AgentKibClient.controlledAgents.contains(
            controller.session.agent,
          ) =>
        (StatusTone.neutral, s.statusSlotViewOnly, null, false, null),
      // The host reports why this session cannot receive messages.
      _ when hostReason != null => (
        StatusTone.neutral,
        hostReason.$1,
        hostReason.$2,
        false,
        null,
      ),
      _ => (
        availability == ComposerAvailability.invalidAttachments
            ? StatusTone.failed
            : StatusTone.neutral,
        s.composerStatus(availability),
        null,
        false,
        null,
      ),
    };
  }

  /// Why the conversation cannot take messages now.
  static (String, String?)? _hostReason(
    AppLocalizations s,
    String agent,
    String? reason,
  ) => switch (reason) {
    'dsh-runtime-offline' => (s.agentNotConnected(agent), null),
    'dsh-runtime-ambiguous' => (s.agentAmbiguous(agent), null),
    'dsh-session-controller-unavailable' => (s.agentViewOnly(agent), null),
    // AgentKib would start DeepSeek Harness itself, but not this version.
    'dsh-version-unsupported' => (s.dshVersionUnsupported, null),
    _ => switch (s.hostReasonText(reason)) {
      final text? => (text, null),
      null => null,
    },
  };

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final shown = controller.valid ? _content(context.strings) : null;
    final Widget status;
    if (shown case (
      final tone,
      final label,
      final detail,
      final spinning,
      final onTap,
    )) {
      final colors = AppColors.of(context);
      status = Semantics(
        key: const ValueKey('conversation-status'),
        liveRegion: true,
        button: onTap != null,
        label: detail == null || detail.isEmpty ? label : '$label, $detail',
        excludeSemantics: true,
        onTap: onTap,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: onTap == null ? 8 : 12),
              child: Row(
                children: [
                  StatusMark(tone, size: 6, spinning: spinning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 3,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          label,
                          style: AppText.rowSubtitle.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                        if (detail != null && detail.isNotEmpty) ...[
                          Text(
                            '·',
                            style: AppText.rowSubtitle.copyWith(
                              color: colors.textTertiary,
                            ),
                          ),
                          Text(
                            detail,
                            style: AppText.rowSubtitle.copyWith(
                              color: colors.textTertiary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } else {
      status = const SizedBox(width: double.infinity);
    }
    final plan = turnPlanFor(controller);
    final showPlan =
        controller.valid && !controller.connectionRestoring && plan != null;
    final band = showPlan
        ? LayoutBuilder(
            builder: (context, constraints) {
              final maxPlanWidth = constraints.maxWidth.isFinite
                  ? constraints.maxWidth * 0.45
                  : double.infinity;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: status),
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxPlanWidth),
                    child: TurnPlanButton(controller: controller, plan: plan),
                  ),
                ],
              );
            },
          )
        : status;
    // A zero-length AnimatedSize finishes inside its own layout, which Flutter
    // rejects; with reduced motion the band simply appears.
    if (MediaQuery.disableAnimationsOf(context)) return band;
    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      alignment: Alignment.topCenter,
      child: band,
    );
  }
}
