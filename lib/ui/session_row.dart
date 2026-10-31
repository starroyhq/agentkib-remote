import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'agent_identity.dart';
import 'app_theme.dart';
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
    this.subtitle,
    this.meta,
    this.contextPercent,
    this.onTap,
    this.trailing,
    this.worktreeName,
    this.worktreeDeleted = false,
    this.worktreeLabel,
  });
  final String title;

  /// Agent ID; its readable name is part of the row's semantic label.
  final String? agent;
  final AppStatus? status;

  /// Replaces the status's default label, such as "Awaiting approval".
  final String? statusLabel;

  /// One line below the title, such as the current step.
  final String? subtitle;

  /// One line of details, such as the branch and the time.
  final String? meta;

  /// Context window used, 0–100. Hidden when null.
  final int? contextPercent;
  final VoidCallback? onTap;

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

  /// Separator indent of an `AppGroup` of these rows: the text's start.
  static const double textInset = 16 + 32 + 12;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final percent = contextPercent?.clamp(0, 100);
    final row = MergeSemantics(
      child: Semantics(
        button: onTap != null,
        child: InkWell(
          onTap: onTap,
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
                          worktreeName != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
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
    if (trailing == null) return row;
    // The menu keeps its own hit area and semantics, apart from the row's
    // tap, so opening it never opens the conversation.
    return Row(
      children: [
        Expanded(child: row),
        trailing!,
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
            style: AppText.meta.copyWith(color: colors.textTertiary),
          ),
        ),
      ],
    );
  }
}

/// The heading of one workspace in a conversation list: a folder mark, the
/// name, how many conversations it holds and, when the computer grants file
/// access, a link to its files. With [onToggle], tapping the heading folds or
/// unfolds the group.
class WorkspaceGroupHeader extends StatelessWidget {
  const WorkspaceGroupHeader({
    super.key,
    required this.name,
    this.count,
    this.onFiles,
    this.filesKey,
    this.worktreeCount,
    this.isWorktreeGroup = false,
    this.expanded = true,
    this.onToggle,
    this.toggleKey,
  });
  final String name;
  final int? count;

  /// How many distinct git worktrees this group's conversations ran in. Shown
  /// next to the count when above zero.
  final int? worktreeCount;

  /// The group itself is a linked git worktree with no known primary checkout.
  final bool isWorktreeGroup;

  /// Opens the workspace's files. Leave null when files are not granted.
  final VoidCallback? onFiles;

  /// Identifies the files entry, for tests and UI automation.
  final Key? filesKey;

  /// Whether the group's conversations are shown. Drawn only with [onToggle].
  final bool expanded;

  /// Folds or unfolds the group. Leave null for a heading that cannot fold.
  final VoidCallback? onToggle;

  /// Identifies the fold control, for tests and UI automation.
  final Key? toggleKey;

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
    final semanticLabel = [name, ?countLabel, ?worktreeNote].join(', ');
    final foldable = onToggle != null;
    final heading = Row(
      children: [
        if (foldable) ...[
          Icon(
            expanded ? Icons.expand_more : Icons.chevron_right,
            size: AppIconSize.tiny,
            color: colors.textTertiary,
          ),
          const SizedBox(width: 4),
        ],
        Icon(
          foldable && expanded
              ? Icons.folder_open_outlined
              : Icons.folder_outlined,
          size: AppIconSize.tiny,
          color: colors.textSecondary,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            header: true,
            label: semanticLabel,
            excludeSemantics: true,
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.groupTitle.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                ),
                if (total != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    '$total',
                    style: AppText.groupTitle.copyWith(
                      color: colors.textTertiary,
                    ),
                  ),
                ],
                if (worktreeNote != null) ...[
                  const SizedBox(width: 8),
                  Icon(
                    Icons.account_tree_outlined,
                    size: AppIconSize.tiny,
                    color: colors.textTertiary,
                  ),
                  const SizedBox(width: 3),
                  Flexible(
                    child: Text(
                      worktreeNote,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.meta.copyWith(color: colors.textTertiary),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 4),
        child: Row(
          children: [
            Expanded(
              child: foldable
                  // The whole heading folds the group; the files link stays
                  // its own control.
                  ? Semantics(
                      container: true,
                      button: true,
                      expanded: expanded,
                      child: InkWell(
                        key: toggleKey,
                        onTap: onToggle,
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: heading,
                        ),
                      ),
                    )
                  : heading,
            ),
            if (onFiles != null)
              Semantics(
                label: s.files,
                button: true,
                excludeSemantics: true,
                child: TextButton(
                  key: filesKey,
                  onPressed: onFiles,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        s.filesShort,
                        style: TextStyle(color: colors.textPrimary),
                      ),
                      const SizedBox(width: 3),
                      Icon(
                        Icons.chevron_right,
                        size: AppIconSize.tiny,
                        color: colors.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
