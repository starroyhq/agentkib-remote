import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'tokens.dart';

/// The round mark at the start of a card's heading.
class _Mark extends StatelessWidget {
  const _Mark({required this.icon, required this.colors});
  final IconData icon;
  final StatusColors colors;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 40,
    child: DecoratedBox(
      decoration: BoxDecoration(color: colors.soft, shape: BoxShape.circle),
      child: Icon(icon, size: AppIconSize.small, color: colors.main),
    ),
  );
}

/// The heading of a card at the end of a conversation: a mark, a title and
/// a quieter line below it.
class _Heading extends StatelessWidget {
  const _Heading({required this.mark, required this.title, this.subtitle});
  final Widget mark;
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Row(
      children: [
        mark,
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: AppText.rowTitle.copyWith(
                  fontSize: 17,
                  color: colors.textPrimary,
                ),
              ),
              if (subtitle != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    subtitle!,
                    style: AppText.rowSubtitle.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// What a finished turn did, below the agent's last message: how long it
/// took and the files it changed, with [onArchive] and [onViewChanges].
/// Each part shows only when the caller has it; the card never restates
/// the agent's summary.
class TurnSummaryCard extends StatelessWidget {
  const TurnSummaryCard({
    super.key,
    required this.title,
    required this.completed,
    this.subtitle,
    this.changes,
    this.additions,
    this.deletions,
    this.onArchive,
    this.onViewChanges,
  });

  /// Such as "Turn complete · took 12 min".
  final String title;

  /// Whether the computer reported the turn as successful. Without that
  /// report the mark stays neutral.
  final bool completed;

  /// Such as "Codex · Today 14:32".
  final String? subtitle;

  /// Such as "Changed 4 files"; null hides the row.
  final String? changes;

  /// Added and removed lines, shown together when both are known.
  final int? additions, deletions;
  final VoidCallback? onArchive, onViewChanges;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final status = completed ? colors.completed : colors.neutral;
    return Card(
      key: const ValueKey('turn-summary'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Heading(
              mark: _Mark(
                icon: completed ? Icons.check : Icons.flag_outlined,
                colors: status,
              ),
              title: title,
              subtitle: subtitle,
            ),
            if (changes != null)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surface2,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.difference_outlined,
                          size: AppIconSize.small,
                          color: colors.textSecondary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            changes!,
                            style: AppText.rowTitle.copyWith(
                              fontWeight: FontWeight.w500,
                              color: colors.textPrimary,
                            ),
                          ),
                        ),
                        if (additions != null && deletions != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            '+$additions',
                            style: appMono.copyWith(
                              fontSize: 14,
                              color: colors.completed.text,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '−$deletions',
                            style: appMono.copyWith(
                              fontSize: 14,
                              color: colors.failed.text,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            if (onArchive != null || onViewChanges != null)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 8,
                  overflowSpacing: 8,
                  overflowAlignment: OverflowBarAlignment.end,
                  children: [
                    if (onArchive != null)
                      OutlinedButton(
                        key: const ValueKey('turn-archive'),
                        onPressed: onArchive,
                        child: Text(s.archive),
                      ),
                    if (onViewChanges != null)
                      FilledButton(
                        key: const ValueKey('turn-changes'),
                        onPressed: onViewChanges,
                        child: Text(s.viewChanges),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A failed step at the end of a conversation: what failed, the last lines
/// of its output when the computer passed any on, the full log, and a way
/// to ask the agent to fix it. There is deliberately no retry: running the
/// step again would look like replaying it.
class FailureCard extends StatelessWidget {
  const FailureCard({
    super.key,
    required this.title,
    this.subtitle,
    this.output = const [],
    this.onViewLog,
    this.onFix,
  });

  /// Such as "Command failed".
  final String title;

  /// Such as "Exit code 1 · Today 13:02".
  final String? subtitle;

  /// Up to the last three lines of the step's output; empty hides the box.
  final List<String> output;
  final VoidCallback? onViewLog, onFix;

  static final _errorLine = RegExp(
    r'\b(error|fatal|failed|failure)\b',
    caseSensitive: false,
  );

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return Card(
      key: const ValueKey('turn-failure'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Heading(
              mark: _Mark(icon: Icons.close, colors: colors.failed),
              title: title,
              subtitle: subtitle,
            ),
            if (output.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surface2,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          s.outputLastLines(output.length),
                          style: AppText.meta.copyWith(
                            color: colors.textTertiary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        for (final line in output)
                          Text(
                            line,
                            style: appMono.copyWith(
                              fontSize: 13,
                              height: 1.45,
                              color: _errorLine.hasMatch(line)
                                  ? colors.failed.text
                                  : colors.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            if (onViewLog != null || onFix != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: OverflowBar(
                  alignment: onViewLog == null
                      ? MainAxisAlignment.end
                      : MainAxisAlignment.spaceBetween,
                  overflowSpacing: 8,
                  overflowAlignment: OverflowBarAlignment.end,
                  children: [
                    if (onViewLog != null)
                      TextButton(
                        key: const ValueKey('turn-failure-log'),
                        onPressed: onViewLog,
                        style: TextButton.styleFrom(
                          foregroundColor: colors.textSecondary,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(child: Text(s.viewFullLog)),
                            const SizedBox(width: 2),
                            const Icon(
                              Icons.chevron_right,
                              size: AppIconSize.tiny,
                            ),
                          ],
                        ),
                      ),
                    if (onFix != null)
                      FilledButton.icon(
                        key: const ValueKey('turn-failure-fix'),
                        onPressed: onFix,
                        icon: const Icon(
                          Icons.auto_fix_high,
                          size: AppIconSize.small,
                        ),
                        label: Text(s.askAgentToFix),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
