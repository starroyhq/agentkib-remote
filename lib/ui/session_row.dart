import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'agent_identity.dart';
import 'app_theme.dart';
import 'folder_mark.dart';
import 'status_tag.dart';
import 'tokens.dart';

/// One conversation in a list: the agent mark, a title of at most two lines,
/// an optional status, a detail line and a meta line with context usage. Show
/// only the statuses the computer reports; leave [status] null otherwise.
class SessionRow extends StatelessWidget {
  const SessionRow({
    super.key,
    required this.title,
    required this.agent,
    this.status,
    this.statusLabel,
    this.pinnedLabel,
    this.subtitle,
    this.meta,
    this.contextPercent,
    this.onTap,
    this.onLongPress,
    this.trailing,
    this.unread = false,
    this.unreadDotKey,
    this.worktreeName,
    this.worktreeDeleted = false,
    this.worktreeLabel,
    this.delegation,
    this.delegationLabel,
    this.delegationLead = false,
    this.selected = false,
    this.errorText,
    this.onRetry,
  });
  final String title;

  /// Agent ID; its readable name is part of the row's semantic label.
  final String? agent;
  final AppStatus? status;

  /// Replaces the status's default label, such as "Awaiting approval".
  final String? statusLabel;

  /// Accessible label for a host-reported pin.
  final String? pinnedLabel;

  /// One line below the title, such as the current step.
  final String? subtitle;

  /// One line of details, such as the branch and the time.
  final String? meta;

  /// Context window used, 0–100. Hidden when null.
  final int? contextPercent;
  final VoidCallback? onTap;

  /// Optional long-press action, such as opening the row's action menu.
  final VoidCallback? onLongPress;

  /// Whether the host currently reports this conversation as unread.
  final bool unread;
  final Key? unreadDotKey;

  /// A control at the row's trailing edge, such as a per-row menu. It keeps
  /// its own hit area and semantics, apart from the row's tap.
  final Widget? trailing;

  /// The git worktree a conversation runs in, shown before the meta line.
  /// Null when the conversation is not in a linked worktree.
  final String? worktreeName;

  /// Greys the worktree mark when its folder is gone.
  final bool worktreeDeleted;

  /// The worktree mark's tooltip and accessible name; the status is spelled
  /// out here, never conveyed by colour alone.
  final String? worktreeLabel;

  /// A Project Agent, or a Worker one directs: the mark's short text, shown
  /// before the meta line. Null for other conversations.
  final String? delegation;

  /// The delegation mark's tooltip and accessible name, such as the Project
  /// Agent a Worker works for.
  final String? delegationLabel;

  /// Whether [delegation] marks a Project Agent rather than a Worker.
  final bool delegationLead;
  final bool selected;

  /// Short in-place failure text for an action on this row, cleared on recovery.
  final String? errorText;

  /// Optional retry action paired with [errorText] when the failure is safe to retry.
  final VoidCallback? onRetry;

  /// Separator indent of an `AppGroup` of these rows: the text's start.
  static const double textInset = 16 + 32 + 12;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final percent = contextPercent?.clamp(0, 100);
    final row = MergeSemantics(
      child: Semantics(
        button: onTap != null,
        selected: selected ? true : null,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The agent is read after the title, below.
                SizedBox.square(
                  dimension: 32,
                  child: Center(
                    child: ExcludeSemantics(child: AgentMark(agent: agent)),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LayoutBuilder(
                        builder: (context, constraints) => Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (unread) ...[
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: SizedBox.square(
                                  key: unreadDotKey,
                                  dimension: 7,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: colors.running.main,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            Expanded(
                              child: Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: AppText.rowTitle.copyWith(
                                  color: colors.textPrimary,
                                ),
                              ),
                            ),
                            if (pinnedLabel != null) ...[
                              const SizedBox(width: 6),
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Icon(
                                  Icons.push_pin_outlined,
                                  size: AppIconSize.tiny,
                                  color: colors.textSecondary,
                                  semanticLabel: pinnedLabel,
                                ),
                              ),
                            ],
                            if (status != null) ...[
                              const SizedBox(width: 8),
                              // A long label yields to the title, which keeps
                              // at least half of the row.
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: constraints.maxWidth * .45,
                                ),
                                child: StatusTag(status!, label: statusLabel),
                              ),
                            ],
                          ],
                        ),
                      ),
                      // Read after the title, so a row is found by what it
                      // is called.
                      Semantics(
                        label: agentName(agent),
                        child: const SizedBox.shrink(),
                      ),
                      if (subtitle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.rowSubtitle.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      if (meta != null ||
                          percent != null ||
                          worktreeName != null ||
                          delegation != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (delegation != null)
                                _DelegationMark(
                                  text: delegation!,
                                  label: delegationLabel,
                                  lead: delegationLead,
                                ),
                              if (worktreeName != null)
                                _WorktreeMark(
                                  name: worktreeName!,
                                  deleted: worktreeDeleted,
                                  label: worktreeLabel,
                                ),
                              if (meta != null)
                                Text(
                                  meta!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppText.meta.copyWith(
                                    color: colors.textSecondary,
                                  ),
                                ),
                              if (percent != null) ContextUsageMeter(percent),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final content = selected ? Ink(color: colors.separator, child: row) : row;
    if (trailing == null && errorText == null) return content;
    final top = trailing == null
        ? content
        : Row(
            children: [
              Expanded(child: content),
              trailing!,
            ],
          );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        top,
        if (errorText != null)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(textInset, 0, 12, 10),
            child: Semantics(
              liveRegion: true,
              child: Row(
                children: [
                  Icon(
                    Icons.error_outline,
                    size: AppIconSize.tiny,
                    color: colors.failed.main,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      errorText!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.meta.copyWith(color: colors.failed.text),
                    ),
                  ),
                  if (onRetry != null) ...[
                    const SizedBox(width: 6),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: onRetry,
                      child: Text(context.strings.retry),
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// The git worktree a conversation runs in: a small tree mark and the name,
/// greyed when the folder is gone. The status is in [label], read by screen
/// readers and shown on hover, never carried by colour alone.
class _WorktreeMark extends StatelessWidget {
  const _WorktreeMark({required this.name, required this.deleted, this.label});
  final String name;
  final bool deleted;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final color = deleted ? colors.textTertiary : colors.textSecondary;
    final mark = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.account_tree_outlined, size: AppIconSize.tiny, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.meta.copyWith(color: color),
          ),
        ),
      ],
    );
    return Semantics(
      label: label ?? name,
      excludeSemantics: true,
      child: label == null ? mark : Tooltip(message: label!, child: mark),
    );
  }
}

/// A Project Agent, or a Worker one directs: a small mark and a short text,
/// with the fuller [label] read by screen readers and shown on hover.
class _DelegationMark extends StatelessWidget {
  const _DelegationMark({required this.text, required this.lead, this.label});
  final String text;
  final String? label;
  final bool lead;

  @override
  Widget build(BuildContext context) {
    final color = AppColors.of(context).textSecondary;
    final mark = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          lead ? Icons.hub_outlined : Icons.subdirectory_arrow_right,
          size: AppIconSize.tiny,
          color: color,
        ),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.meta.copyWith(color: color),
          ),
        ),
      ],
    );
    return Semantics(
      label: label ?? text,
      excludeSemantics: true,
      child: label == null ? mark : Tooltip(message: label!, child: mark),
    );
  }
}

/// A small context-window bar and its percentage, for rows and strips.
class ContextUsageMeter extends StatelessWidget {
  const ContextUsageMeter(this.percent, {super.key});

  /// Context window used, 0–100.
  final int percent;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 36,
          height: 4,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: colors.separator,
              shape: const StadiumBorder(),
            ),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FractionallySizedBox(
                widthFactor: percent.clamp(0, 100) / 100,
                heightFactor: 1,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: colors.running.main,
                    shape: const StadiumBorder(),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            context.strings.contextPercent(percent),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.meta.copyWith(color: colors.textSecondary),
          ),
        ),
      ],
    );
  }
}

/// The heading of one workspace in a conversation list: a folder mark, the
/// name and how many conversations it holds. With [onToggle], tapping the
/// heading folds or unfolds the group.
class WorkspaceGroupHeader extends StatelessWidget {
  const WorkspaceGroupHeader({
    super.key,
    required this.name,
    this.count,
    this.worktreeCount,
    this.isWorktreeGroup = false,
    this.expanded = true,
    this.onToggle,
    this.toggleKey,
    this.running = 0,
    this.waiting = 0,
  });
  final String name;
  final int? count;

  /// How many of the group's conversations run now, and how many wait for
  /// the person. Shown beside the count, also while the group is folded.
  final int running, waiting;

  /// How many distinct git worktrees this group's conversations ran in. Shown
  /// next to the count when above zero.
  final int? worktreeCount;

  /// The group itself is a linked git worktree with no known primary checkout.
  final bool isWorktreeGroup;

  /// Whether the group's conversations are shown. Drawn only with [onToggle].
  final bool expanded;

  /// Folds or unfolds the group. Leave null for a heading that cannot fold.
  final VoidCallback? onToggle;

  /// Identifies the fold control, for tests and UI automation.
  final Key? toggleKey;

  /// From the heading's leading edge to the folder mark.
  static const double headingInset = 12;
  static const double folderSize = 18;

  /// The rounded highlight of the heading and of the rows below it, as on
  /// the desktop directory.
  static const double radius = 12;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context), s = context.strings;
    final total = count;
    final countLabel = total == null ? null : s.sessionCount(total);
    final worktreeNote = isWorktreeGroup
        ? s.worktreeGroup
        : (worktreeCount != null && worktreeCount! > 0)
        ? s.worktreeCount(worktreeCount!)
        : null;
    final waitingLabel = waiting > 0 ? s.groupWaiting(waiting) : null;
    final runningLabel = running > 0 ? s.groupRunning(running) : null;
    final semanticLabel = [
      name,
      ?countLabel,
      ?worktreeNote,
      ?waitingLabel,
      ?runningLabel,
    ].join(', ');
    final foldable = onToggle != null;
    // Like the desktop directory: the folder opens and closes with the group,
    // the name leads and the count ends the heading.
    final heading = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: headingInset,
          vertical: 8,
        ),
        child: Semantics(
          header: true,
          label: semanticLabel,
          excludeSemantics: true,
          child: Row(
            children: [
              FolderMark(
                open: foldable && expanded,
                size: folderSize,
                color: colors.textPrimary,
              ),
              const SizedBox(width: 10),
              // What runs and what waits follows the name, on the next line
              // when there is no room, and stays in sight while the group is
              // folded.
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.rowTitle.copyWith(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: colors.textPrimary,
                            ),
                          ),
                        ),
                        if (worktreeNote != null) ...[
                          const SizedBox(width: 8),
                          Icon(
                            Icons.account_tree_outlined,
                            size: AppIconSize.tiny,
                            color: colors.textSecondary,
                          ),
                          const SizedBox(width: 3),
                          Flexible(
                            child: Text(
                              worktreeNote,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.meta.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (waitingLabel != null)
                      StatusTag(AppStatus.waiting, label: waitingLabel),
                    if (runningLabel != null)
                      StatusTag(AppStatus.running, label: runningLabel),
                  ],
                ),
              ),
              // At the end, as on the desktop.
              if (total != null) ...[
                const SizedBox(width: 12),
                Text(
                  '$total',
                  style: AppText.rowTitle.copyWith(
                    fontSize: 16,
                    fontWeight: FontWeight.w400,
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return foldable
        // The whole heading folds the group, with a rounded highlight as on
        // the desktop.
        ? Semantics(
            container: true,
            button: true,
            expanded: expanded,
            child: InkWell(
              key: toggleKey,
              onTap: onToggle,
              borderRadius: BorderRadius.circular(radius),
              child: heading,
            ),
          )
        : heading;
  }
}

/// The conversations of one workspace, hung under its heading as in the
/// desktop directory: indented behind a guide line that starts under the
/// folder, as flat rows with a rounded highlight.
class WorkspaceGroupBody extends StatelessWidget {
  const WorkspaceGroupBody({super.key, required this.children});
  final List<Widget> children;

  /// From the group's leading edge to the guide line, under the folder.
  static const double guideInset =
      WorkspaceGroupHeader.headingInset + WorkspaceGroupHeader.folderSize / 2;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: guideInset),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: BorderDirectional(start: BorderSide(color: colors.separator)),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 6, bottom: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final child in children)
                // The row's own highlight takes the rounded shape.
                ClipRRect(
                  borderRadius: BorderRadius.circular(
                    WorkspaceGroupHeader.radius,
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: child,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Trailing "Show more" / "Show less" toggle inside [WorkspaceGroupBody] when
/// a project has more sessions than the default visible window (P17).
///
/// While collapsed, surfaces a summary status mark on the trailing edge when
/// hidden sessions are waiting for the user (amber, prioritised) or actively
/// running (blue ring). Ordinary unread sessions do not light the mark.
class ProjectSessionOverflowRow extends StatelessWidget {
  const ProjectSessionOverflowRow({
    super.key,
    required this.expanded,
    required this.onToggle,
    this.waiting = 0,
    this.running = 0,
  });

  final bool expanded;
  final VoidCallback onToggle;
  final int waiting;
  final int running;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context), s = context.strings;
    final label = expanded ? s.showFewerSessions : s.showMoreSessions;
    final waitingLabel = !expanded && waiting > 0
        ? s.groupWaiting(waiting)
        : null;
    final runningLabel = !expanded && running > 0
        ? s.groupRunning(running)
        : null;
    final semanticLabel = [label, ?waitingLabel, ?runningLabel].join(', ');
    final StatusTone? indicatorTone = expanded
        ? null
        : waiting > 0
        ? StatusTone.waiting
        : running > 0
        ? StatusTone.running
        : null;
    return Semantics(
      container: true,
      button: true,
      expanded: expanded,
      label: semanticLabel,
      excludeSemantics: true,
      child: InkWell(
        onTap: onToggle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.rowSubtitle.copyWith(
                      fontWeight: FontWeight.w500,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
                if (indicatorTone != null) ...[
                  const SizedBox(width: 8),
                  StatusMark(indicatorTone, size: 7),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
