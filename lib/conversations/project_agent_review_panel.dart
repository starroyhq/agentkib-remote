import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/app_theme.dart';
import '../ui/group.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';
import 'worker_display_name.dart';

enum ReviewBadge {
  reviewing,
  fixing,
  waiting,
  paused,
  participating;

  String label(AppLocalizations s) => switch (this) {
    reviewing => s.projectAgentReviewing,
    fixing => s.projectAgentReviewFixing,
    waiting => s.projectAgentReviewWaiting,
    paused => s.projectAgentReviewPaused,
    participating => s.projectAgentReviewParticipant,
  };

  StatusTone get tone => switch (this) {
    reviewing || fixing => StatusTone.running,
    waiting => StatusTone.waiting,
    paused || participating => StatusTone.neutral,
  };
}

typedef _Participant = ({
  WorkerDisplayInfo display,
  String? id,
  bool active,
});

WorkerDisplayInfo _plainParticipantDisplay(String name) => (
  displayName: name,
  baseName: name,
  disambiguator: null,
  visibleRoleLabel: null,
);

class ProjectAgentReviewRow {
  ProjectAgentReviewRow(
    this.review, {
    String? authorId,
    String? reviewerId,
    WorkerDisplayInfo? authorDisplay,
    WorkerDisplayInfo? reviewerDisplay,
  }) : badge = switch (review.status) {
         'reviewing' => ReviewBadge.reviewing,
         'fixing' => ReviewBadge.fixing,
         'waiting-limit' => ReviewBadge.waiting,
         _ => ReviewBadge.paused,
       },
       _author = (
         display: authorDisplay ?? _plainParticipantDisplay(review.author),
         id: authorId,
         active:
             review.status == 'fixing' ||
             (review.status == 'waiting-limit' &&
                 review.author != review.reviewer &&
                 review.waitingFor == review.author),
       ),
       _reviewer = (
         display: reviewerDisplay ?? _plainParticipantDisplay(review.reviewer),
         id: reviewerId,
         active:
             review.status == 'reviewing' ||
             (review.status == 'waiting-limit' &&
                 review.author != review.reviewer &&
                 review.waitingFor == review.reviewer),
       );

  final ProjectAgentReview review;
  final ReviewBadge badge;
  final _Participant _author;
  final _Participant _reviewer;

  String get authorDisplayName => _author.display.displayName;
  String get reviewerDisplayName => _reviewer.display.displayName;
  String? get authorRoleLabel => _author.display.visibleRoleLabel;
  String? get reviewerRoleLabel => _reviewer.display.visibleRoleLabel;
}

class ProjectAgentReviewProjection {
  ProjectAgentReviewProjection(
    ProjectAgent lead, {
    AppLocalizations? strings,
    ConversationCatalog? catalog,
    HostRepository? host,
    SessionVisibilityFilter? isVisible,
    Map<String, WorkerDisplayInfo>? workerDisplay,
  }) {
    final sessionIndex = VisibleCatalogSessionIndex.fromCatalog(
      catalog: catalog,
      host: host,
      isVisible: isVisible,
    );
    final ids = <String, String?>{};
    final workerIdsByCanonical = <String, String>{};
    for (final worker in lead.workers) {
      ids[worker.name] = ids.containsKey(worker.name) ? null : worker.sessionId;
      final resolved = sessionIndex.resolve(worker.sessionId);
      if (resolved != null) {
        workerIdsByCanonical.putIfAbsent(resolved.id, () => worker.sessionId);
      }
    }

    final reviews = [...lead.reviews]
      ..sort((left, right) {
        final byTime = left.createdAt.compareTo(right.createdAt);
        return byTime != 0 ? byTime : left.exchange.compareTo(right.exchange);
      });

    // Review chips display each participant's deduplicated visible role label,
    // so disambiguation compares both resolved name and visible role across
    // active team members and review participants, appending a 4-char canonical
    // tail only when both name and role collide.
    final resolvedByKey = <String, WorkerDisplayInfo>{};
    if (strings != null) {
      final entries = <WorkerDisplayEntry>[];
      final entryKeys = <String>[];
      final seenKeys = <String>{};
      final roleByKey = <String, String?>{};
      for (final worker in lead.workers) {
        final workerId = worker.sessionId.trim();
        if (workerId.isNotEmpty) {
          roleByKey[workerId] = worker.role?.label;
        }
        final canonical = sessionIndex.resolve(workerId)?.id;
        if (canonical != null) {
          roleByKey[canonical] = worker.role?.label;
        }
      }
      void addEntry(
        String? sessionId,
        String fallbackName, {
        String? roleLabel,
      }) {
        final id = sessionId?.trim();
        if (id == null || id.isEmpty) return;
        final canonical = sessionIndex.resolve(id)?.id;
        final key = canonical ?? id;
        if (!seenKeys.add(key)) return;
        entries.add((
          sessionId: id,
          fallbackName: fallbackName,
          roleLabel: roleLabel ?? roleByKey[key] ?? roleByKey[id],
        ));
        entryKeys.add(key);
      }

      for (final worker in lead.workers) {
        addEntry(worker.sessionId, worker.name, roleLabel: worker.role?.label);
      }
      for (final review in reviews) {
        addEntry(review.authorSessionId ?? ids[review.author], review.author);
        addEntry(
          review.reviewerSessionId ?? ids[review.reviewer],
          review.reviewer,
        );
      }
      final resolved = resolveWorkerDisplayGroup(
        entries,
        strings: strings,
        sessionIndex: sessionIndex,
      );
      for (var i = 0; i < entries.length; i++) {
        resolvedByKey[entryKeys[i]] = resolved[i];
      }
    } else if (workerDisplay != null) {
      for (final entry in workerDisplay.entries) {
        resolvedByKey[entry.key] = entry.value;
      }
    }

    WorkerDisplayInfo participantDisplay(String? id, String fallbackName) {
      final cleanId = id?.trim();
      if (cleanId != null && cleanId.isNotEmpty) {
        final canonical = sessionIndex.resolve(cleanId)?.id;
        final info =
            (canonical == null ? null : resolvedByKey[canonical]) ??
            resolvedByKey[cleanId];
        if (info != null) return info;
      }
      return _plainParticipantDisplay(fallbackName);
    }

    for (final review in reviews) {
      final authorId = review.authorSessionId ?? ids[review.author];
      final reviewerId = review.reviewerSessionId ?? ids[review.reviewer];
      final row = ProjectAgentReviewRow(
        review,
        authorId: authorId,
        reviewerId: reviewerId,
        authorDisplay: participantDisplay(authorId, review.author),
        reviewerDisplay: participantDisplay(reviewerId, review.reviewer),
      );
      rows.add(row);
      for (final participant in [row._author, row._reviewer]) {
        final id = participant.id;
        if (id == null || id.isEmpty) continue;
        final canonical = sessionIndex.resolve(id)?.id;
        final targetIds = <String>{
          id,
          if (canonical != null && workerIdsByCanonical[canonical] != null)
            workerIdsByCanonical[canonical]!,
        };
        for (final targetId in targetIds) {
          if (participant.active &&
              (row.badge == ReviewBadge.reviewing ||
                  row.badge == ReviewBadge.fixing)) {
            workerBadges[targetId] = row.badge;
          } else {
            workerBadges.putIfAbsent(targetId, () => ReviewBadge.participating);
          }
        }
      }
    }
  }

  final rows = <ProjectAgentReviewRow>[];
  final workerBadges = <String, ReviewBadge>{};
}

class ProjectAgentReviews extends StatefulWidget {
  const ProjectAgentReviews({
    super.key,
    required this.rows,
    required this.open,
  });

  final List<ProjectAgentReviewRow> rows;
  final ValueChanged<String> open;

  @override
  State<ProjectAgentReviews> createState() => _ProjectAgentReviewsState();
}

class _ProjectAgentReviewsState extends State<ProjectAgentReviews> {
  static const _visibleCount = 5;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final rows = widget.rows;
    if (rows.isEmpty) return const SizedBox.shrink();
    final selected = _expanded ? rows : rows.take(_visibleCount);
    return AppGroup(
      header: s.projectAgentReviewsTitle,
      children: [
        for (final row in selected) _review(context, row),
        if (!_expanded && rows.length > _visibleCount)
          TextButton(
            onPressed: () => setState(() => _expanded = true),
            child: Text(s.projectAgentReviewsMore(rows.length - _visibleCount)),
          ),
      ],
    );
  }

  Widget _review(BuildContext context, ProjectAgentReviewRow row) {
    final colors = AppColors.of(context);
    final badge = row.badge;
    final tone = colors.status(badge.tone);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, limits) => Row(
              children: [
                StatusMark(
                  badge.tone,
                  size: badge.tone == StatusTone.running ? 5.33 : 8,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    row.review.subject,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.rowTitle,
                  ),
                ),
                if (row.review.round > 0)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 6),
                    child: Text(
                      '${row.review.round}/${row.review.maxRounds}',
                      style: AppText.rowSubtitle.copyWith(
                        color: colors.textSecondary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: limits.maxWidth * .45),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: tone.soft,
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      border: Border.all(
                        color: tone.main.withValues(alpha: .25),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      child: Text(
                        badge.label(context.strings),
                        style: AppText.rowSubtitle.copyWith(color: tone.text),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 4,
            children: [
              _participant(context, row._author, badge),
              Icon(
                Icons.swap_horiz,
                size: 15,
                color: colors.textSecondary,
              ),
              _participant(context, row._reviewer, badge),
            ],
          ),
        ],
      ),
    );
  }

  Widget _participant(BuildContext context, _Participant p, ReviewBadge badge) {
    final colors = AppColors.of(context);
    final tone = colors.status(p.active ? badge.tone : StatusTone.neutral);
    final id = p.id;
    final canOpen = id != null && id.isNotEmpty;
    final roleLabel = p.display.visibleRoleLabel;
    final nameRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (p.active) ...[
          StatusMark(badge.tone, size: 5, spinning: false),
          const SizedBox(width: 4),
        ],
        Flexible(
          child: WorkerDisplayNameText(
            info: p.display,
            style: AppText.rowSubtitle.copyWith(color: tone.text),
            disambiguatorColor: tone.text.withValues(alpha: 0.72),
          ),
        ),
      ],
    );
    final content = roleLabel == null
        ? nameRow
        : Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 5,
            runSpacing: 3,
            children: [
              nameRow,
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surface.withValues(alpha: 0.75),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: tone.main.withValues(alpha: 0.25)),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  child: Text(
                    roleLabel,
                    softWrap: true,
                    style: AppText.meta.copyWith(
                      fontSize: 11,
                      color: tone.text,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          );
    final label = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: content),
        if (canOpen) ...[
          const SizedBox(width: 2),
          Icon(Icons.chevron_right, size: 14, color: tone.text),
        ],
      ],
    );
    if (!canOpen) return label;
    final radius = BorderRadius.circular(AppRadius.sm);
    return InkWell(
      onTap: () => widget.open(id),
      borderRadius: radius,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          widthFactor: 1,
          child: Container(
            constraints: const BoxConstraints(minHeight: 30),
            decoration: BoxDecoration(color: tone.soft, borderRadius: radius),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: label,
          ),
        ),
      ),
    );
  }
}

class ProjectAgentNoticeRow extends StatefulWidget {
  const ProjectAgentNoticeRow({super.key, required this.notice, this.now});

  final ProjectAgentNotice? notice;
  final DateTime Function()? now;

  @override
  State<ProjectAgentNoticeRow> createState() => _ProjectAgentNoticeRowState();
}

class _ProjectAgentNoticeRowState extends State<ProjectAgentNoticeRow> {
  Timer? _timer;
  bool _expanded = false;
  DateTime get _now => widget.now?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(ProjectAgentNoticeRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.notice?.text != widget.notice?.text ||
        oldWidget.notice?.expiresAt != widget.notice?.expiresAt) {
      _expanded = false;
      _schedule();
    }
  }

  void _schedule() {
    _timer?.cancel();
    final remaining = widget.notice?.expiresAt.difference(_now);
    if (remaining == null || remaining <= Duration.zero) return;
    const interval = Duration(seconds: 30);
    _timer = Timer(remaining < interval ? remaining : interval, () {
      setState(() {});
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final notice = widget.notice;
    if (notice == null) return const SizedBox.shrink();
    final remaining = notice.expiresAt.difference(_now);
    if (remaining <= Duration.zero) return const SizedBox.shrink();
    final s = context.strings;
    final colors = AppColors.of(context);
    final hours = remaining.inHours;
    final minutes = remaining.inMinutes.remainder(60);
    final timeLabel = switch ((hours, minutes)) {
      (0, 0) => s.projectAgentNoticeEndingSoon,
      (0, _) => s.projectAgentNoticeMinutes(minutes),
      (_, 0) => s.projectAgentNoticeHours(hours),
      _ => s.projectAgentNoticeHoursMinutes(hours, minutes),
    };
    final style = AppText.rowSubtitle.copyWith(color: colors.textPrimary);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        color: colors.surface2,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final direction = Directionality.of(context);
            final painter =
                TextPainter(
                  text: TextSpan(text: notice.text, style: style),
                  textDirection: direction,
                  textScaler: MediaQuery.textScalerOf(context),
                  maxLines: 2,
                )..layout(
                  maxWidth: (constraints.maxWidth - 20)
                      .clamp(0, double.infinity)
                      .toDouble(),
                );
            final hasOverflow = painter.didExceedMaxLines;
            painter.dispose();
            return InkWell(
              onTap: hasOverflow
                  ? () => setState(() => _expanded = !_expanded)
                  : null,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      runSpacing: 3,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.campaign_outlined,
                              size: 15,
                              color: colors.textSecondary,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                s.projectAgentNoticeTitle,
                                style: style.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        Text(
                          timeLabel,
                          style: AppText.rowSubtitle.copyWith(
                            color: colors.textSecondary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      notice.text,
                      style: style,
                      maxLines: _expanded ? null : 2,
                      overflow: _expanded
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
