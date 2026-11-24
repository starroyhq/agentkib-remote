import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';
import 'composer_strings.dart';
import 'conversation_controller.dart';

/// The context usage a conversation reports. It keeps the newest report, and
/// treats the report from before a compaction as stale until a newer one
/// arrives. The conversation page keeps one, so the status band and the
/// "More" menu show the same report.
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
  /// to show.
  String? summary(AppLocalizations s, ConversationController controller) {
    final value = status(controller);
    return value == 'unavailable' || value == 'compacting'
        ? null
        : value == 'ready'
        ? s.contextPercent(percent!.round())
        : contextReport(s, value);
  }
}

String contextReport(AppLocalizations s, String key) => switch (key) {
  'ready' => s.contextReportReady,
  'stale' => s.contextReportStale,
  'pending' => s.contextReportPending,
  'compacting' => s.contextReportCompacting,
  'offline' => s.contextReportOffline,
  'tokens' => s.contextReportTokens,
  _ => s.contextReportUnavailable,
};

/// The context usage report, kept current while it is open.
Future<void> showContextUsage(
  BuildContext context,
  ConversationController controller,
  ContextUsageWatch usage,
) => showLiquidGlassAlert<bool>(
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
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            contextReport(s, usage.status(controller)),
            textAlign: TextAlign.center,
          ),
          if (!controller.connected && authorized)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                contextReport(s, 'offline'),
                textAlign: TextAlign.center,
              ),
            ),
          if (authorized && percent != null) ...[
            const SizedBox(height: 16),
            Text(contextReport(s, 'tokens'), textAlign: TextAlign.center),
            Text(
              '${usage.usage!.usedTokens} / ${usage.usage!.contextWindow} (${percent.round()}%)',
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: percent / 100),
          ],
          if (authorized && usage.usage?.reason != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: SelectableText(
                usage.usage!.reason!,
                textAlign: TextAlign.center,
              ),
            ),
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
    this.usage,
    this.onOpenRequests,
  });
  final ConversationController controller;

  /// The page's context usage, shared with its menu; without it the band
  /// keeps its own.
  final ContextUsageWatch? usage;
  final VoidCallback? onOpenRequests;

  /// How long loading or connecting lasts before the band says so.
  static const settleDelay = Duration(seconds: 1);

  @override
  State<ConversationStatusStrip> createState() =>
      _ConversationStatusStripState();
}

class _ConversationStatusStripState extends State<ConversationStatusStrip>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  final _ownUsage = ContextUsageWatch();

  /// Whether this conversation has been connected while the strip was
  /// shown. Before that, a missing connection is still being made rather
  /// than lost.
  bool _wasConnected = false;

  /// The passing state the band waits on before it shows it, and whether
  /// it has lasted [ConversationStatusStrip.settleDelay].
  String? _passing;
  bool _passingShown = false;
  Timer? _passingTimer;

  ConversationController get controller => widget.controller;
  ContextUsageWatch get usage => widget.usage ?? _ownUsage;

  @override
  void initState() {
    super.initState();
    controller.addListener(_changed);
    _observe();
  }

  @override
  void didUpdateWidget(ConversationStatusStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_changed);
      controller.addListener(_changed);
      _wasConnected = false;
      _observe();
    }
  }

  @override
  void dispose() {
    _passingTimer?.cancel();
    controller.removeListener(_changed);
    super.dispose();
  }

  bool get _lost =>
      _wasConnected &&
      (controller.suspended ||
          !controller.connected ||
          controller.client.routeState == ConnectionRouteState.recovering);

  void _observe() {
    if (controller.connected) _wasConnected = true;
    usage.observe(controller);
    final availability = controller.composerAvailability;
    final passing = switch (availability) {
      ComposerAvailability.loading => 'loading',
      ComposerAvailability.reconnecting => 'connection',
      ComposerAvailability.verifying when _lost => 'connection',
      _ => null,
    };
    if (passing == _passing) return;
    _passing = passing;
    _passingShown = false;
    _passingTimer?.cancel();
    _passingTimer = passing == null
        ? null
        : Timer(ConversationStatusStrip.settleDelay, () {
            if (mounted) setState(() => _passingShown = true);
          });
  }

  void _changed() {
    _observe();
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
    if (controller.relayConnectionInterrupted && _passingShown) {
      return (StatusTone.neutral, s.connectionRestoring, null, true, null);
    }
    final context0 = usage.summary(s, controller);
    final usageTap = usage.status(controller) == 'unavailable'
        ? null
        : () => showContextUsage(context, controller, usage);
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
    final terminalIdle =
        live?.executionLocation == 'terminal' && live?.status == 'idle';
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
    // An operation to verify blocks every control, so it comes first; a
    // request waiting for the person comes next, even when this device may
    // approve but not send. A lost connection is said first, after a second:
    // the verify card already asks for the check, and it cannot finish until
    // the computer is reachable again.
    return switch (availability) {
      ComposerAvailability.verifying when _lost =>
        _passingShown
            ? (
                StatusTone.neutral,
                s.connectionRestoring,
                s.draftKept,
                true,
                null,
              )
            : null,
      ComposerAvailability.verifying => (
        StatusTone.verify,
        s.statusVerify,
        s.draftKept,
        null,
        null,
      ),
      _ when live?.approvals.isNotEmpty == true => (
        StatusTone.waiting,
        s.composerAwaitingApproval,
        context0,
        null,
        widget.onOpenRequests,
      ),
      _ when live?.questions.isNotEmpty == true => (
        StatusTone.waiting,
        s.composerAwaitingAnswer,
        context0,
        null,
        widget.onOpenRequests,
      ),
      ComposerAvailability.reconnecting ||
      ComposerAvailability.loading when !_passingShown => null,
      ComposerAvailability.reconnecting when !_wasConnected => (
        StatusTone.neutral,
        s.connecting,
        null,
        false,
        null,
      ),
      ComposerAvailability.reconnecting => (
        StatusTone.neutral,
        s.connectionRestoring,
        s.draftKept,
        true,
        null,
      ),
      ComposerAvailability.loading => (
        StatusTone.neutral,
        s.loading,
        null,
        true,
        null,
      ),
      ComposerAvailability.compacting => (
        StatusTone.running,
        s.compacting,
        null,
        null,
        usageTap,
      ),
      _ when live?.status == 'running' || live?.externalTurn?.running == true =>
        (StatusTone.running, s.conversationWorking, null, null, null),
      // Native ownership by itself is not evidence of ongoing work.
      _ when elsewhere => null,
      // The agent's own app runs it and this device follows; while it is idle
      // the band says where it runs, as for a connected terminal. A reason
      // the host gives for not taking messages comes first.
      _ when following && live?.status == 'idle' && hostReason == null => (
        StatusTone.neutral,
        s.connectedIn(agent),
        context0,
        false,
        usageTap,
      ),
      // A connected terminal has the conversation; while it is idle the band
      // says where it runs, as on the desktop.
      ComposerAvailability.ready ||
      ComposerAvailability.unavailable ||
      ComposerAvailability.readOnlyProtocol ||
      ComposerAvailability.readOnlyHost ||
      ComposerAvailability.readOnlyPermission when terminalIdle => (
        StatusTone.neutral,
        s.terminalConnected,
        context0,
        false,
        usageTap,
      ),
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
            : (StatusTone.running, s.running, context0, null, usageTap),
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
    final Widget band;
    if (shown case (
      final tone,
      final label,
      final detail,
      final spinning,
      final onTap,
    )) {
      final colors = AppColors.of(context);
      band = Semantics(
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
      band = const SizedBox(width: double.infinity);
    }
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
