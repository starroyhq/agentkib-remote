import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';
import 'conversation_screen.dart' show ConversationScreen, SafeMarkdown;
import 'file_references.dart';
import 'turn_summary.dart';
import 'worker_display_name.dart';

/// U56 #4 threshold: Worker replies with at most 6 lines AND at most 320
/// Unicode scalar characters render in full directly without folding.
/// Longer replies fold to 4 lines with an in-place expand/collapse control.
const int kWorkerReplyDirectMaxLines = 6;
const int kWorkerReplyDirectMaxChars = 320;
const int kWorkerReplyCollapsedLines = 4;

/// Max number of non-urgent parts shown expanded in a multi-part batch before
/// folding the tail under "展开其余 M 条汇报".
const int kWorkerReportBatchVisibleNormal = 4;

bool shouldFoldWorkerReply(String reply) {
  final trimmed = reply.trimRight();
  if (trimmed.isEmpty) return false;
  final lines = '\n'.allMatches(trimmed).length + 1;
  return lines > kWorkerReplyDirectMaxLines ||
      trimmed.runes.length > kWorkerReplyDirectMaxChars;
}

/// Renders structured `worker_reports` deliveries on a Lead conversation
/// `user-message` as iOS-native left-aligned report cards rather than
/// right-aligned user bubbles (U56 #3).
class WorkerReportCard extends StatelessWidget {
  const WorkerReportCard({
    super.key,
    required this.item,
    required this.report,
    this.controller,
    this.catalog,
    this.teamMembers,
    this.onOpenWorker,
  });

  final ConversationItem item;
  final WorkerReportView report;
  final ConversationController? controller;
  final ConversationCatalog? catalog;
  final List<WorkerDisplayEntry>? teamMembers;
  final ValueChanged<SessionSummary>? onOpenWorker;

  ConversationCatalog? get _effectiveCatalog =>
      catalog ?? controller?.host.catalog;

  /// Resolves the navigation target for "查看会话" / "立即处理".
  ///
  /// Title lookup intentionally includes metadata-only visible rows, whereas
  /// opening a conversation requires `session.readable`, matching the sidebar
  /// and [ConversationConnectionGate].
  SessionSummary? _resolveWorkerSession(
    String workerSessionId,
    VisibleCatalogSessionIndex sessionIndex,
  ) {
    final session = sessionIndex.resolve(workerSessionId);
    return session != null && session.readable ? session : null;
  }

  /// Collects same-source disambiguation roles and current-team peers for a
  /// single-part report card.
  ///
  /// - Batch cards compare only within their own parts and never call this.
  /// - Unresolved or non-team reporters (e.g. historical cards from removed
  ///   workers) do not participate in team disambiguation.
  /// - When panel [teamMembers] (or [ConversationController.projectAgentTeamMembers])
  ///   are loaded, both this card's member and every peer compare using the
  ///   panel's authoritative roster and current roles.
  /// - Otherwise, the roster comes from visible catalog rows whose canonicalized
  ///   `orchestration.leadId` matches this Lead, and BOTH sides' roles come
  ///   strictly from each member's latest report on this page. Members without
  ///   role evidence on this page do not participate.
  ({
    bool participate,
    String? subjectRoleLabel,
    List<WorkerDisplayEntry> peers,
  })
  _singleCardDisambiguationContext(
    WorkerReportPart part,
    VisibleCatalogSessionIndex sessionIndex,
  ) {
    final partSession = sessionIndex.resolve(part.workerSessionId);
    if (partSession == null) {
      return (
        participate: false,
        subjectRoleLabel: part.workerRoleLabel,
        peers: const [],
      );
    }

    final loadedTeam = teamMembers ?? controller?.projectAgentTeamMembers;
    if (loadedTeam != null) {
      WorkerDisplayEntry? subjectMember;
      final peers = <WorkerDisplayEntry>[];
      for (final member in loadedTeam) {
        final memberSession = sessionIndex.resolve(member.sessionId);
        if (memberSession == null) continue;
        if (memberSession.id == partSession.id) {
          subjectMember ??= member;
        } else {
          peers.add(member);
        }
      }
      if (subjectMember == null) {
        return (
          participate: false,
          subjectRoleLabel: part.workerRoleLabel,
          peers: const [],
        );
      }
      return (
        participate: true,
        subjectRoleLabel: subjectMember.roleLabel,
        peers: peers,
      );
    }

    final rawLeadId = controller?.session.id;
    final canonicalLeadId =
        (rawLeadId != null && rawLeadId.isNotEmpty
            ? sessionIndex.canonicalId(rawLeadId)
            : null) ??
        (partSession.orchestration?.isWorker == true
            ? sessionIndex.canonicalId(partSession.orchestration!.leadId)
            : null);
    if (canonicalLeadId == null || canonicalLeadId.isEmpty) {
      return (
        participate: false,
        subjectRoleLabel: part.workerRoleLabel,
        peers: const [],
      );
    }

    final teamSessions = <SessionSummary>[
      for (final session in sessionIndex.sessions)
        if (session.orchestration?.isWorker == true &&
            sessionIndex.canonicalId(session.orchestration?.leadId) ==
                canonicalLeadId)
          session,
    ];
    final inCurrentTeam = teamSessions.any((s) => s.id == partSession.id);
    if (!inCurrentTeam) {
      return (
        participate: false,
        subjectRoleLabel: part.workerRoleLabel,
        peers: const [],
      );
    }

    final latestRoleByCanonicalId =
        <String, ({DateTime? time, String? roleLabel})>{};
    final transcriptItems = controller?.items;
    if (transcriptItems != null) {
      for (final transcriptItem in transcriptItems) {
        final siblingReport = transcriptItem.workerReports;
        if (siblingReport == null) continue;
        for (final siblingPart in siblingReport.parts) {
          final siblingSession = sessionIndex.resolve(
            siblingPart.workerSessionId,
          );
          if (siblingSession == null) continue;
          final candidateTime =
              siblingPart.occurredAt ?? transcriptItem.timestamp;
          final existing = latestRoleByCanonicalId[siblingSession.id];
          final shouldReplace = switch ((existing?.time, candidateTime)) {
            _ when existing == null => true,
            (final prev?, final next?) => !next.isBefore(prev),
            (null, _?) => true,
            (_?, null) => false,
            (null, null) => true,
          };
          if (shouldReplace) {
            latestRoleByCanonicalId[siblingSession.id] = (
              time: candidateTime,
              roleLabel: siblingPart.workerRoleLabel,
            );
          }
        }
      }
    }

    if (!latestRoleByCanonicalId.containsKey(partSession.id)) {
      return (
        participate: false,
        subjectRoleLabel: part.workerRoleLabel,
        peers: const [],
      );
    }

    return (
      participate: true,
      subjectRoleLabel: latestRoleByCanonicalId[partSession.id]?.roleLabel,
      peers: [
        for (final member in teamSessions)
          if (member.id != partSession.id &&
              latestRoleByCanonicalId.containsKey(member.id))
            (
              sessionId: member.id,
              fallbackName: member.orchestration?.name ?? '',
              roleLabel: latestRoleByCanonicalId[member.id]?.roleLabel,
            ),
      ],
    );
  }

  void _openWorker(BuildContext context, SessionSummary session) {
    if (onOpenWorker != null) {
      onOpenWorker!(session);
      return;
    }
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.push(
        '/conversation/${Uri.encodeComponent(session.id)}',
        extra: session,
      );
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ConversationScreen(session: session),
      ),
    );
  }

  Widget _buildMarkdown(BuildContext context, String text) {
    final c = controller;
    final canOpenFiles = c != null && c.host.access?.device?.files == true;
    return SafeMarkdown(
      text,
      onOpenFile: canOpenFiles
          ? (reference) => openFileReference(context, c, reference)
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (c == null) return _buildCard(context);
    return ListenableBuilder(
      listenable: Listenable.merge([c.host, c]),
      builder: (context, _) => _buildCard(context),
    );
  }

  Widget _buildCard(BuildContext context) {
    final parts = report.parts;
    if (parts.isEmpty) return const SizedBox.shrink();
    final sessionIndex = VisibleCatalogSessionIndex.fromCatalog(
      catalog: _effectiveCatalog,
      host: controller?.host,
    );
    final List<WorkerDisplayInfo> displays;
    if (parts.length == 1) {
      final part = parts.single;
      final disambiguation = _singleCardDisambiguationContext(
        part,
        sessionIndex,
      );
      final rawDisplay = resolveWorkerDisplayGroup(
        [
          (
            sessionId: part.workerSessionId,
            fallbackName: part.workerName,
            roleLabel: disambiguation.participate
                ? disambiguation.subjectRoleLabel
                : part.workerRoleLabel,
          ),
        ],
        contextEntries: disambiguation.participate
            ? disambiguation.peers
            : const <WorkerDisplayEntry>[],
        strings: context.strings,
        sessionIndex: sessionIndex,
      ).single;
      displays = [
        (
          displayName: rawDisplay.displayName,
          baseName: rawDisplay.baseName,
          disambiguator: rawDisplay.disambiguator,
          visibleRoleLabel: deduplicateWorkerRoleLabel(
            part.workerRoleLabel,
            rawDisplay.baseName,
          ),
        ),
      ];
    } else {
      displays = resolveWorkerDisplayGroup(
        [
          for (final part in parts)
            (
              sessionId: part.workerSessionId,
              fallbackName: part.workerName,
              roleLabel: part.workerRoleLabel,
            ),
        ],
        strings: context.strings,
        sessionIndex: sessionIndex,
      );
    }
    final resolved = [
      for (var i = 0; i < parts.length; i++)
        (part: parts[i], display: displays[i]),
    ];
    return Padding(
      key: ValueKey('worker-report:${item.id}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: resolved.length == 1
          ? _SingleWorkerReportCard(
              part: resolved.single.part,
              display: resolved.single.display,
              omittedDetails: report.omittedDetails,
              targetSession: _resolveWorkerSession(
                resolved.single.part.workerSessionId,
                sessionIndex,
              ),
              onOpenSession: (session) => _openWorker(context, session),
              markdownBuilder: (text) => _buildMarkdown(context, text),
            )
          : _BatchWorkerReportCard(
              parts: resolved,
              omittedDetails: report.omittedDetails,
              resolveSession: (id) => _resolveWorkerSession(id, sessionIndex),
              onOpenSession: (session) => _openWorker(context, session),
              markdownBuilder: (text) => _buildMarkdown(context, text),
            ),
    );
  }
}

typedef _PartPresentation = ({
  AppStatus status,
  String badge,
  String? detail,
  String? hint,
});

_PartPresentation _presentPart(AppLocalizations s, WorkerReportPart part) {
  final duration = part.durationMs == null
      ? null
      : turnDuration(s, Duration(milliseconds: part.durationMs!));
  final reason = _readableReason(s, part.reasonCode);
  switch (part.kind) {
    case 'turn-ended':
      final (status, badge) = switch (part.outcome) {
        'completed' => (AppStatus.completed, s.completed),
        'failed' => (AppStatus.failed, s.failed),
        'cancelled' => (AppStatus.idle, s.workerReportBadgeCancelled),
        _ => (AppStatus.idle, s.workerReportBadgeEnded),
      };
      return (status: status, badge: badge, detail: null, hint: null);

    case 'waiting-approval':
      final badge = part.requiresUser
          ? s.workerReportBadgeNeedsApproval
          : part.delegable == true
          ? s.workerReportBadgeApprovalDelegable
          : s.awaitingApproval;
      return (
        status: AppStatus.waiting,
        badge: badge,
        detail: null,
        hint: part.delegable == true ? s.workerReportDelegableHint : null,
      );

    case 'waiting-question':
      final badge = part.requiresUser
          ? s.workerReportBadgeNeedsAnswer
          : part.delegable == true
          ? s.workerReportBadgeQuestionDelegable
          : s.awaitingAnswer;
      return (
        status: AppStatus.waiting,
        badge: badge,
        detail: null,
        hint: part.delegable == true ? s.workerReportDelegableHint : null,
      );

    case 'stalled':
      return (
        status: AppStatus.waiting,
        badge: s.workerReportBadgeStalled,
        detail: duration == null ? null : s.workerReportStalledDetail(duration),
        hint: null,
      );

    case 'long-command':
      return (
        status: AppStatus.waiting,
        badge: s.workerReportBadgeLongCommand,
        detail: duration == null
            ? null
            : s.workerReportLongCommandDetail(duration),
        hint: null,
      );

    case 'restart-user-only':
      return (
        status: AppStatus.waiting,
        badge: s.workerReportBadgeRestartUserOnly,
        detail: s.workerReportRestartUserOnlyDetail,
        hint: null,
      );

    case 'restart-rate-limit':
      final retry = part.retryAt == null
          ? null
          : s.workerReportRetryAfter(_clockTime(part.retryAt!));
      return (
        status: AppStatus.failed,
        badge: s.workerReportBadgeRestartRateLimit,
        detail: s.workerReportRestartRateLimitDetail,
        hint: retry,
      );

    case 'restart-result':
      return switch (part.outcome) {
        'accepted' => (
          status: AppStatus.completed,
          badge: s.workerReportBadgeRestartAccepted,
          detail: null,
          hint: null,
        ),
        'not-dispatched' => (
          status: AppStatus.failed,
          badge: s.workerReportBadgeRestartRefused,
          detail: reason ?? s.workerReportRestartRefusedDetail,
          hint: null,
        ),
        'unconfirmed-control' => (
          status: AppStatus.verify,
          badge: s.workerReportBadgeControlUnconfirmed,
          detail: s.workerReportControlUnconfirmedDetail,
          hint: null,
        ),
        _ => (
          status: AppStatus.verify,
          badge: s.workerReportBadgeRestartUnknown,
          detail: s.workerReportRestartUnknownDetail,
          hint: null,
        ),
      };

    case 'offline':
      final detail = [
        if (duration != null) s.workerReportOfflineDetail(duration),
        ?reason,
      ].join(' ');
      return (
        status: part.requiresUser ? AppStatus.failed : AppStatus.waiting,
        badge: part.requiresUser
            ? s.workerReportBadgeOfflineUser
            : s.workerReportBadgeOfflineTemporary,
        detail: detail.isEmpty ? null : detail,
        hint: part.requiresUser ? s.workerReportOfflineUserHint : null,
      );

    case 'recovered':
      return (
        status: AppStatus.completed,
        badge: s.workerReportBadgeRecovered,
        detail: s.workerReportRecoveredDetail,
        hint: null,
      );

    case 'usage-limit':
      final autoAt = part.autoContinueAt;
      final resetAt = part.resetAt;
      final detail = autoAt != null
          ? s.workerReportUsageLimitAutoContinue(_clockTime(autoAt))
          : resetAt != null
          ? s.workerReportUsageLimitReset(_clockTime(resetAt))
          : part.requiresUser
          ? s.workerReportUsageLimitNeedsUser
          : s.workerReportUsageLimitUnscheduled;
      final hint =
          autoAt != null && resetAt != null && !autoAt.isAtSameMomentAs(resetAt)
          ? s.workerReportUsageLimitReset(_clockTime(resetAt))
          : null;
      return (
        status: AppStatus.waiting,
        badge: part.requiresUser
            ? s.workerReportBadgeUsageLimitUser
            : s.workerReportBadgeUsageLimit,
        detail: detail,
        hint: hint,
      );

    case 'interrupted-by-quit':
      final cause = part.interruptedBy == 'upgrade'
          ? s.workerReportInterruptedByUpgrade
          : s.workerReportInterruptedByQuit;
      return switch (part.outcome) {
        'continued' => (
          status: AppStatus.completed,
          badge: s.workerReportBadgeInterruptedContinued,
          detail: '$cause ${s.workerReportInterruptedContinuedSuffix}',
          hint: null,
        ),
        'not-continued' => (
          status: AppStatus.idle,
          badge: s.workerReportBadgeInterruptedStopped,
          detail: '$cause ${s.workerReportInterruptedNotContinuedSuffix}',
          hint: null,
        ),
        _ => (
          status: AppStatus.verify,
          badge: s.workerReportBadgeInterruptedUnknown,
          detail: '$cause ${s.workerReportInterruptedUnknownSuffix}',
          hint: null,
        ),
      };

    case 'deferred-send':
      if (part.outcome == 'sent') {
        return (
          status: AppStatus.completed,
          badge: s.workerReportBadgeDeferredSent,
          detail: part.interveningExternalTurns
              ? s.workerReportDeferredInterveningDetail
              : s.workerReportDeferredSentDetail,
          hint: null,
        );
      }
      return (
        status: AppStatus.failed,
        badge: s.workerReportBadgeDeferredRefused,
        detail: reason == null
            ? s.workerReportDeferredRefusedDetail
            : '${s.workerReportDeferredRefusedDetail} · $reason',
        hint: null,
      );

    case 'user-intervention':
      return (
        status: AppStatus.idle,
        badge: s.workerReportBadgeUserIntervention,
        detail: part.operation == 'stop'
            ? s.workerReportUserInterventionStop
            : s.workerReportUserInterventionSend,
        hint: null,
      );

    default:
      return (
        status: part.requiresUser ? AppStatus.waiting : AppStatus.idle,
        badge: part.kind,
        detail: reason,
        hint: null,
      );
  }
}

String? _readableReason(AppLocalizations s, String? code) {
  if (code == null || code.trim().isEmpty) return null;
  final mapped = s.hostReasonText(code);
  if (mapped != null) return mapped;
  return switch (code) {
    'worker-restart-user-only' ||
    'worker-restart-rate-limit' ||
    'worker-restart-outcome-unknown' ||
    'control-outcome-unconfirmed' ||
    'reset-unknown' => null,
    _ => code,
  };
}

String _clockTime(DateTime timestamp) {
  final local = timestamp.toLocal();
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '$hh:$mm';
}

String _metaLine(AppLocalizations s, WorkerReportPart part) => [
  agentName(part.agent),
  if (part.durationMs != null && part.kind == 'turn-ended')
    turnDuration(s, Duration(milliseconds: part.durationMs!)),
  if (part.occurredAt != null) _clockTime(part.occurredAt!),
].join(' · ');

String? _compactSummary(
  AppLocalizations s,
  WorkerReportPart part,
  _PartPresentation presentation,
) {
  if (part.waitingItems.isNotEmpty) {
    return part.waitingItems.first.summary;
  }
  final reply = part.reply?.trim();
  if (reply != null && reply.isNotEmpty) {
    for (final line in reply.split('\n')) {
      final clean = line.trim();
      if (clean.isNotEmpty) return clean;
    }
  }
  return presentation.detail ?? presentation.hint;
}

typedef _ResolvedReportPart = ({
  WorkerReportPart part,
  WorkerDisplayInfo display,
});

class _SingleWorkerReportCard extends StatelessWidget {
  const _SingleWorkerReportCard({
    required this.part,
    required this.display,
    required this.omittedDetails,
    required this.targetSession,
    required this.onOpenSession,
    required this.markdownBuilder,
  });

  final WorkerReportPart part;
  final WorkerDisplayInfo display;
  final bool omittedDetails;
  final SessionSummary? targetSession;
  final ValueChanged<SessionSummary> onOpenSession;
  final Widget Function(String text) markdownBuilder;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final info = _presentPart(s, part);
    final tone = colors.status(info.status.tone);
    final borderColor = part.requiresUser
        ? tone.main.withValues(alpha: 0.4)
        : colors.separator;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: borderColor),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PartHeaderRow(
              part: part,
              display: display,
              status: info.status,
              badge: info.badge,
            ),
            _PartDetailBody(
              part: part,
              presentation: info,
              markdownBuilder: markdownBuilder,
            ),
            if (targetSession != null) ...[
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: _OpenWorkerAction(
                  requiresUser: part.requiresUser,
                  verify: info.status == AppStatus.verify,
                  tone: tone,
                  onTap: () => onOpenSession(targetSession!),
                ),
              ),
            ],
            if (omittedDetails) ...[
              const SizedBox(height: 8),
              Text(
                s.workerReportOmittedDetails,
                style: AppText.meta.copyWith(color: colors.textSecondary),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BatchWorkerReportCard extends StatefulWidget {
  const _BatchWorkerReportCard({
    required this.parts,
    required this.omittedDetails,
    required this.resolveSession,
    required this.onOpenSession,
    required this.markdownBuilder,
  });

  final List<_ResolvedReportPart> parts;
  final bool omittedDetails;
  final SessionSummary? Function(String workerSessionId) resolveSession;
  final ValueChanged<SessionSummary> onOpenSession;
  final Widget Function(String text) markdownBuilder;

  @override
  State<_BatchWorkerReportCard> createState() => _BatchWorkerReportCardState();
}

class _BatchWorkerReportCardState extends State<_BatchWorkerReportCard> {
  final _expandedNormal = <int>{};
  bool _showAllNormal = false;

  static int _compareTime(_ResolvedReportPart a, _ResolvedReportPart b) {
    final ta = a.part.occurredAt;
    final tb = b.part.occurredAt;
    if (ta == null && tb == null) return 0;
    if (ta == null) return 1;
    if (tb == null) return -1;
    return ta.compareTo(tb);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final all = widget.parts;
    final urgent = [for (final p in all) if (p.part.requiresUser) p]
      ..sort(_compareTime);
    final normal = [for (final p in all) if (!p.part.requiresUser) p]
      ..sort(_compareTime);
    final completedCount = normal
        .where(
          (p) => p.part.kind == 'turn-ended' && p.part.outcome == 'completed',
        )
        .length;
    final failedCount = normal
        .where(
          (p) =>
              (p.part.kind == 'turn-ended' && p.part.outcome == 'failed') ||
              (p.part.kind == 'deferred-send' && p.part.outcome == 'refused') ||
              (p.part.kind == 'restart-result' &&
                  p.part.outcome == 'not-dispatched'),
        )
        .length;
    final otherCount = normal.length - completedCount - failedCount;
    final hiddenCount = _showAllNormal ||
            normal.length <= kWorkerReportBatchVisibleNormal
        ? 0
        : normal.length - kWorkerReportBatchVisibleNormal;
    final visibleNormal = hiddenCount == 0
        ? normal
        : normal.take(kWorkerReportBatchVisibleNormal).toList();

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: urgent.isNotEmpty
              ? colors.waiting.main.withValues(alpha: 0.4)
              : colors.separator,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.hub_outlined,
                  size: AppIconSize.tiny,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    s.workerReportsBatchTitle(all.length),
                    style: AppText.rowTitle.copyWith(color: colors.textPrimary),
                  ),
                ),
              ],
            ),
            if (urgent.isNotEmpty ||
                failedCount > 0 ||
                completedCount > 0 ||
                otherCount > 0) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (urgent.isNotEmpty)
                    StatusTag(
                      AppStatus.waiting,
                      label: s.workerReportNeedsActionCount(urgent.length),
                    ),
                  if (failedCount > 0)
                    StatusTag(
                      AppStatus.failed,
                      label: s.workerReportFailedCount(failedCount),
                      mark: false,
                    ),
                  if (completedCount > 0)
                    StatusTag(
                      AppStatus.completed,
                      label: s.workerReportCompletedCount(completedCount),
                      mark: false,
                    ),
                  if (otherCount > 0)
                    StatusTag(
                      AppStatus.idle,
                      label: s.workerReportOtherCount(otherCount),
                      mark: false,
                    ),
                ],
              ),
            ],
            for (final entry in urgent) ...[
              const SizedBox(height: 10),
              _UrgentBatchPart(
                part: entry.part,
                display: entry.display,
                targetSession: widget.resolveSession(
                  entry.part.workerSessionId,
                ),
                onOpenSession: widget.onOpenSession,
                markdownBuilder: widget.markdownBuilder,
              ),
            ],
            if (visibleNormal.isNotEmpty) ...[
              const SizedBox(height: 10),
              Divider(height: 1, color: colors.separator),
              for (final (index, entry) in visibleNormal.indexed) ...[
                if (index > 0) Divider(height: 1, color: colors.separator),
                _CompactBatchRow(
                  part: entry.part,
                  display: entry.display,
                  expanded: _expandedNormal.contains(index),
                  onToggle: () => setState(() {
                    if (!_expandedNormal.add(index)) {
                      _expandedNormal.remove(index);
                    }
                  }),
                  targetSession: widget.resolveSession(
                    entry.part.workerSessionId,
                  ),
                  onOpenSession: widget.onOpenSession,
                  markdownBuilder: widget.markdownBuilder,
                ),
              ],
            ],
            if (normal.length > kWorkerReportBatchVisibleNormal) ...[
              Divider(height: 1, color: colors.separator),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('worker-report-batch-toggle'),
                  onPressed: () =>
                      setState(() => _showAllNormal = !_showAllNormal),
                  style: TextButton.styleFrom(
                    foregroundColor: colors.textSecondary,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                  icon: Icon(
                    _showAllNormal
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: AppIconSize.tiny,
                  ),
                  label: Text(
                    _showAllNormal
                        ? s.workerReportHideMoreBatch
                        : s.workerReportShowMoreBatch(hiddenCount),
                  ),
                ),
              ),
            ],
            if (widget.omittedDetails) ...[
              const SizedBox(height: 6),
              Text(
                s.workerReportOmittedDetails,
                style: AppText.meta.copyWith(color: colors.textSecondary),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _UrgentBatchPart extends StatelessWidget {
  const _UrgentBatchPart({
    required this.part,
    required this.display,
    required this.targetSession,
    required this.onOpenSession,
    required this.markdownBuilder,
  });

  final WorkerReportPart part;
  final WorkerDisplayInfo display;
  final SessionSummary? targetSession;
  final ValueChanged<SessionSummary> onOpenSession;
  final Widget Function(String text) markdownBuilder;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final info = _presentPart(s, part);
    final tone = colors.status(info.status.tone);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      key: ValueKey('worker-report-urgent:${part.workerSessionId}:${part.kind}'),
      decoration: BoxDecoration(
        // Dark waiting.soft is already a 16% translucent tint; lifting its alpha
        // to 0.45 makes it an opaque muddy yellow. Keep the soft token directly
        // in dark mode and soften the opaque light-mode swatch.
        color: dark ? tone.soft : tone.soft.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: tone.main.withValues(alpha: 0.3)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PartHeaderRow(
              part: part,
              display: display,
              status: info.status,
              badge: info.badge,
            ),
            _PartDetailBody(
              part: part,
              presentation: info,
              markdownBuilder: markdownBuilder,
            ),
            if (targetSession != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: _OpenWorkerAction(
                  requiresUser: true,
                  tone: tone,
                  onTap: () => onOpenSession(targetSession!),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CompactBatchRow extends StatelessWidget {
  const _CompactBatchRow({
    required this.part,
    required this.display,
    required this.expanded,
    required this.onToggle,
    required this.targetSession,
    required this.onOpenSession,
    required this.markdownBuilder,
  });

  final WorkerReportPart part;
  final WorkerDisplayInfo display;
  final bool expanded;
  final VoidCallback onToggle;
  final SessionSummary? targetSession;
  final ValueChanged<SessionSummary> onOpenSession;
  final Widget Function(String text) markdownBuilder;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final info = _presentPart(s, part);
    final summary = _compactSummary(s, part, info);
    final duration = part.durationMs == null
        ? null
        : turnDuration(s, Duration(milliseconds: part.durationMs!));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          type: MaterialType.transparency,
          child: Semantics(
            button: true,
            expanded: expanded,
            child: InkWell(
              onTap: onToggle,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          AgentMark(agent: part.agent, size: 16),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: WorkerDisplayNameText(
                                    info: display,
                                    style: AppText.rowTitle.copyWith(
                                      fontSize: 14,
                                      color: colors.textPrimary,
                                    ),
                                  ),
                                ),
                                if (display.visibleRoleLabel case final role?) ...[
                                  const SizedBox(width: 6),
                                  _WorkerRoleChip(
                                    label: role,
                                    workerSessionId: part.workerSessionId,
                                    compact: true,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          StatusTag(
                            info.status,
                            label: info.badge,
                            mark: false,
                          ),
                          if (duration != null) ...[
                            const SizedBox(width: 6),
                            Text(
                              duration,
                              style: AppText.meta.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ],
                          const SizedBox(width: 2),
                          Icon(
                            expanded
                                ? Icons.keyboard_arrow_up
                                : Icons.keyboard_arrow_down,
                            size: AppIconSize.tiny,
                            color: colors.textTertiary,
                          ),
                        ],
                      ),
                      if (!expanded && summary != null) ...[
                        const SizedBox(height: 3),
                        Padding(
                          padding: const EdgeInsetsDirectional.only(start: 22),
                          child: Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.rowSubtitle.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (expanded) ...[
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 22, bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _PartDetailBody(
                  part: part,
                  presentation: info,
                  markdownBuilder: markdownBuilder,
                ),
                if (targetSession != null) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: _OpenWorkerAction(
                      requiresUser: part.requiresUser,
                      verify: info.status == AppStatus.verify,
                      tone: colors.status(info.status.tone),
                      onTap: () => onOpenSession(targetSession!),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _PartHeaderRow extends StatelessWidget {
  const _PartHeaderRow({
    required this.part,
    required this.display,
    required this.status,
    required this.badge,
  });

  final WorkerReportPart part;
  final WorkerDisplayInfo display;
  final AppStatus status;
  final String badge;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final meta = _metaLine(s, part);
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: AgentMark(agent: part.agent, size: 20),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: WorkerDisplayNameText(
                        info: display,
                        style: AppText.rowTitle.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                    if (display.visibleRoleLabel case final role?) ...[
                      const SizedBox(width: 6),
                      _WorkerRoleChip(
                        label: role,
                        workerSessionId: part.workerSessionId,
                      ),
                    ],
                  ],
                ),
                if (meta.isNotEmpty)
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.meta.copyWith(color: colors.textSecondary),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: constraints.maxWidth.isFinite
                  ? constraints.maxWidth * 0.48
                  : 180,
            ),
            child: StatusTag(status, label: badge),
          ),
        ],
      ),
    );
  }
}

class _PartDetailBody extends StatelessWidget {
  const _PartDetailBody({
    required this.part,
    required this.presentation,
    required this.markdownBuilder,
  });

  final WorkerReportPart part;
  final _PartPresentation presentation;
  final Widget Function(String text) markdownBuilder;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final reply = part.reply?.trimRight();
    final hasReply = reply != null && reply.trim().isNotEmpty;
    final hasItems = part.waitingItems.isNotEmpty;
    final hasDetail = presentation.detail != null;
    final hasHint = presentation.hint != null;
    if (!hasReply && !hasItems && !hasDetail && !hasHint) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasItems) ...[
          const SizedBox(height: 10),
          for (final (idx, waiting) in part.waitingItems.indexed) ...[
            if (idx > 0) const SizedBox(height: 6),
            _WaitingItemRow(item: waiting),
          ],
        ],
        if (hasDetail) ...[
          const SizedBox(height: 10),
          Text(
            presentation.detail!,
            style: AppText.rowSubtitle.copyWith(
              color: colors.textPrimary,
            ),
          ),
        ],
        if (hasReply) ...[
          const SizedBox(height: 10),
          _WorkerReplyBody(
            reply: reply,
            replyTruncated: part.replyTruncated,
            markdownBuilder: markdownBuilder,
          ),
        ],
        if (hasHint) ...[
          const SizedBox(height: 6),
          Text(
            presentation.hint!,
            style: AppText.meta.copyWith(
              color: colors.textSecondary,
            ),
          ),
        ],
      ],
    );
  }
}

class _WaitingItemRow extends StatelessWidget {
  const _WaitingItemRow({required this.item});

  final WorkerReportWaitingItem item;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final icon = switch (item.kind) {
      'command' => Icons.terminal,
      'file-change' => Icons.description_outlined,
      'question' => Icons.help_outline,
      _ => Icons.build_outlined,
    };
    final isCommand = item.kind == 'command';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: colors.surface2,
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(icon, size: 15, color: colors.textSecondary),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SelectableText(
                  item.summary,
                  style: isCommand
                      ? appMono.copyWith(
                          fontSize: 12.5,
                          height: 1.45,
                          color: colors.textPrimary,
                        )
                      : AppText.rowSubtitle.copyWith(
                          fontWeight: FontWeight.w500,
                          color: colors.textPrimary,
                        ),
                ),
              ),
            ],
          ),
          if (item.detail case final detail? when detail.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 23),
              child: SelectableText(
                detail.trim(),
                style: appMono.copyWith(
                  fontSize: 11.5,
                  height: 1.45,
                  color: colors.textSecondary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _WorkerReplyBody extends StatefulWidget {
  const _WorkerReplyBody({
    required this.reply,
    required this.replyTruncated,
    required this.markdownBuilder,
  });

  final String reply;
  final bool replyTruncated;
  final Widget Function(String text) markdownBuilder;

  @override
  State<_WorkerReplyBody> createState() => _WorkerReplyBodyState();
}

class _WorkerReplyBodyState extends State<_WorkerReplyBody> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final foldable = shouldFoldWorkerReply(widget.reply);
    final showFull = !foldable || _expanded;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showFull)
          widget.markdownBuilder(widget.reply)
        else
          Text(
            widget.reply,
            key: const ValueKey('worker-reply-collapsed'),
            maxLines: kWorkerReplyCollapsedLines,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              height: 1.45,
              color: colors.textPrimary,
            ),
          ),
        if (foldable)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('worker-reply-toggle'),
              onPressed: () => setState(() => _expanded = !_expanded),
              style: TextButton.styleFrom(
                foregroundColor: colors.textSecondary,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: const Size(48, 36),
              ),
              icon: Icon(
                _expanded
                    ? Icons.keyboard_arrow_up
                    : Icons.keyboard_arrow_down,
                size: AppIconSize.tiny,
              ),
              label: Text(
                _expanded
                    ? s.workerReportCollapseReply
                    : s.workerReportExpandReply,
              ),
            ),
          ),
        if (widget.replyTruncated)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              s.workerReportReplyTruncated,
              style: AppText.meta.copyWith(color: colors.textSecondary),
            ),
          ),
      ],
    );
  }
}

class _WorkerRoleChip extends StatelessWidget {
  const _WorkerRoleChip({
    required this.label,
    required this.workerSessionId,
    this.compact = false,
  });

  final String label;
  final String workerSessionId;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: compact ? 110 : 160),
      child: DecoratedBox(
        key: ValueKey('worker-report-role:$workerSessionId'),
        decoration: BoxDecoration(
          color: colors.running.soft,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(
            color: colors.running.main.withValues(alpha: 0.25),
          ),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 5 : 6,
            vertical: compact ? 1 : 2,
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.tag.copyWith(
              fontSize: compact ? 10.5 : 11,
              color: colors.running.text,
            ),
          ),
        ),
      ),
    );
  }
}

class _OpenWorkerAction extends StatelessWidget {
  const _OpenWorkerAction({
    required this.requiresUser,
    this.verify = false,
    required this.tone,
    required this.onTap,
  });

  final bool requiresUser;
  final bool verify;
  final StatusColors tone;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final label = requiresUser
        ? s.workerReportHandleNow
        : s.workerReportOpenSession;
    return TextButton(
      key: ValueKey(
        requiresUser ? 'worker-report-handle' : 'worker-report-open',
      ),
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: requiresUser || verify
            ? tone.text
            : colors.textSecondary,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        minimumSize: const Size(48, 38),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label),
          const SizedBox(width: 4),
          const Icon(Icons.arrow_forward, size: 15),
        ],
      ),
    );
  }
}
