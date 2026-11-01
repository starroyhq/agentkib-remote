import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/status_strip.dart';
import 'composer_strings.dart';
import 'conversation_controller.dart';

/// The band under a conversation's header: what the conversation is doing,
/// what it is waiting for, and how much of the context window is in use. It
/// is always shown, at one height, so a change of state never moves the
/// conversation below it.
///
/// It replaces the composer's status line and the context usage button.
/// Waiting for an approval or an answer is amber and opens [onOpenRequests];
/// otherwise a tap shows the context usage report. Only states the computer
/// reports are shown: the current step is the running tool call or context
/// compaction, never a guess. A conversation that another client holds, such
/// as the Codex app, says so, with the turn it runs when the computer can
/// tell; one in a connected terminal says that while it is idle.
class ConversationStatusStrip extends StatefulWidget {
  const ConversationStatusStrip({
    super.key,
    required this.controller,
    this.onOpenRequests,
  });
  final ConversationController controller;
  final VoidCallback? onOpenRequests;

  @override
  State<ConversationStatusStrip> createState() =>
      _ConversationStatusStripState();
}

class _ConversationStatusStripState extends State<ConversationStatusStrip> {
  ContextUsage? usage, afterCompaction;
  LiveState? blockedLive;
  bool compacting = false;

  /// Whether this conversation has been connected while the strip was
  /// shown. Before that, a missing connection is still being made rather
  /// than lost.
  bool _wasConnected = false;

  ConversationController get controller => widget.controller;
  bool get authorized =>
      controller.valid &&
      controller.host.access?.device?.accessMode == 'full' &&
      controller.host.access?.device?.advancedControl == true;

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
    controller.removeListener(_changed);
    super.dispose();
  }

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

  /// Keeps the newest usage report, and treats the report from before a
  /// compaction as stale until a newer one arrives.
  void _observe() {
    if (controller.connected) _wasConnected = true;
    final live = controller.live;
    if (!authorized) {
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

  void _changed() {
    _observe();
    if (mounted) setState(() {});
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

  String get usageStatus => !authorized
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

  String _report(AppLocalizations s, String key) => switch (key) {
    'ready' => s.contextReportReady,
    'stale' => s.contextReportStale,
    'pending' => s.contextReportPending,
    'compacting' => s.contextReportCompacting,
    'offline' => s.contextReportOffline,
    'tokens' => s.contextReportTokens,
    _ => s.contextReportUnavailable,
  };

  /// The context usage report, kept current while it is open.
  void _details() => showLiquidGlassAlert<bool>(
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
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_report(s, usageStatus), textAlign: TextAlign.center),
            if (!controller.connected && authorized)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_report(s, 'offline'), textAlign: TextAlign.center),
              ),
            if (authorized && percent != null) ...[
              const SizedBox(height: 16),
              Text(_report(s, 'tokens'), textAlign: TextAlign.center),
              Text(
                '${usage!.usedTokens} / ${usage!.contextWindow} (${percent!.round()}%)',
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: percent! / 100),
            ],
            if (authorized && usage?.reason != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: SelectableText(
                  usage!.reason!,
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

  /// The reasons a client outside AgentKib holds a conversation.
  static const _heldElsewhere = {
    'codex-owner-busy',
    'claude-owner-busy',
    'claude-background-session-running',
    'owner-opened-elsewhere',
  };

  /// The tool call running now: its command or name, from the conversation
  /// itself.
  String? get _currentStep {
    final last = controller.items.lastOrNull;
    if (last == null ||
        last.toolName == null && !last.kind.contains('tool') ||
        !{
          'running',
          'in_progress',
          'inProgress',
          'pending',
        }.contains(last.toolStatus)) {
      return null;
    }
    final line = last.content.trim().split('\n').first.trim();
    return line.isNotEmpty ? line : last.toolName;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    if (!controller.valid) return const SizedBox.shrink();
    final live = controller.live;
    final status = usageStatus;
    final context0 = status == 'unavailable' || status == 'compacting'
        ? null
        : status == 'ready'
        ? s.contextPercent(percent!.round())
        : _report(s, status);
    final usageTap = status == 'unavailable' ? null : _details;
    final availability = controller.composerAvailability;
    final agent = agentName(controller.session.agent);
    final elsewhere =
        live != null &&
        (live.executionLocation == 'external' ||
            _heldElsewhere.contains(live.ownershipReason));
    final terminalIdle =
        live?.executionLocation == 'terminal' && live?.status == 'idle';
    // A lost connection is said first: the verify card already asks for the
    // check, and it cannot finish until the computer is reachable again.
    final lost =
        _wasConnected &&
        (controller.suspended ||
            !controller.connected ||
            controller.client.routeState == ConnectionRouteState.recovering);
    // An operation to verify blocks every control, so it comes first; a
    // request waiting for the person comes next, even when this device may
    // approve but not send.
    final (tone, label, detail, spinning, onTap) = switch (availability) {
      ComposerAvailability.verifying when lost => (
        StatusTone.neutral,
        s.connectionRestoring,
        s.draftKept,
        true,
        null,
      ),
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
      // The Codex app or another client holds the conversation. Its turn
      // shows as running when the computer can tell; otherwise the band says
      // how to continue here.
      _ when elsewhere && live.externalTurn?.running == true => (
        StatusTone.running,
        s.runningIn(agent),
        null,
        null,
        null,
      ),
      _ when elsewhere => (
        StatusTone.neutral,
        s.inUseIn(agent),
        s.quitToContinue(agent),
        false,
        null,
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
      ComposerAvailability.compacting => (
        StatusTone.running,
        s.running,
        s.compacting,
        null,
        usageTap,
      ),
      ComposerAvailability.running => (
        StatusTone.running,
        s.running,
        [?_currentStep, ?context0].join(' · '),
        null,
        usageTap,
      ),
      ComposerAvailability.submitting ||
      ComposerAvailability.resolving ||
      ComposerAvailability.uploading => (
        StatusTone.running,
        s.composerStatus(availability),
        context0,
        null,
        usageTap,
      ),
      ComposerAvailability.ready => (
        StatusTone.neutral,
        s.statusIdle,
        context0,
        false,
        usageTap,
      ),
      // The composer says why it is read-only; the band keeps showing how
      // the conversation is doing.
      ComposerAvailability.readOnlyProtocol ||
      ComposerAvailability.readOnlyHost ||
      ComposerAvailability.readOnlyPermission =>
        controller.live?.status == 'idle' || controller.live == null
            ? (StatusTone.neutral, s.statusIdle, context0, false, usageTap)
            : (StatusTone.running, s.running, context0, null, usageTap),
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
    return StatusStrip(
      key: const ValueKey('conversation-status'),
      tone: tone,
      label: label,
      detail: detail == null || detail.isEmpty ? null : detail,
      spinning: spinning,
      onTap: onTap,
      // The band stays while the state changes, at one height, so the
      // conversation never moves under the reader.
      minHeight: 48,
    );
  }
}
