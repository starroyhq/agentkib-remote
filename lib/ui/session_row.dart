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

  /// Separator indent of an `AppGroup` of these rows: the text's start.
  static const double textInset = 16 + 32 + 12;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final percent = contextPercent?.clamp(0, 100);
    return MergeSemantics(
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
                      if (meta != null || percent != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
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
/// access, a link to its files.
class WorkspaceGroupHeader extends StatelessWidget {
  const WorkspaceGroupHeader({
    super.key,
    required this.name,
    this.count,
    this.onFiles,
    this.filesKey,
  });
  final String name;
  final int? count;

  /// Opens the workspace's files. Leave null when files are not granted.
  final VoidCallback? onFiles;

  /// Identifies the files entry, for tests and UI automation.
  final Key? filesKey;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context), s = context.strings;
    final total = count;
    final countLabel = total == null ? null : s.sessionCount(total);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 4),
        child: Row(
          children: [
            Icon(
              Icons.folder_outlined,
              size: AppIconSize.tiny,
              color: colors.textSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Semantics(
                header: true,
                label: countLabel == null ? name : '$name, $countLabel',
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
                  ],
                ),
              ),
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
