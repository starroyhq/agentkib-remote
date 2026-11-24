import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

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
    this.files = const [],
    this.checks = const [],
    this.partial = false,
    this.showArchive = false,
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
  final List<TurnSummaryFile> files;
  final List<TurnSummaryCheck> checks;
  final bool partial, showArchive;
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
            if (changes != null) ...[
              const SizedBox(height: 14),
              _ChangedFiles(
                label: changes!,
                files: files,
                additions: additions,
                deletions: deletions,
              ),
            ],
            if (checks.isNotEmpty) ...[
              const SizedBox(height: 14),
              _TurnChecks(checks: checks),
            ],
            if (partial)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  s.truncated,
                  style: AppText.meta.copyWith(color: colors.textSecondary),
                ),
              ),
            const SizedBox(height: 12),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 8,
              overflowSpacing: 8,
              overflowAlignment: OverflowBarAlignment.end,
              children: [
                if (showArchive)
                  LiquidGlassButton(
                    key: const ValueKey('turn-archive'),
                    id: 'turn-archive',
                    onPressed: onArchive,
                    label: s.archive,
                  ),
                LiquidGlassButton(
                  key: const ValueKey('turn-changes'),
                  id: 'turn-changes',
                  onPressed: onViewChanges,
                  label: s.viewChanges,
                  prominent: true,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ChangedFiles extends StatelessWidget {
  const _ChangedFiles({
    required this.label,
    required this.files,
    this.additions,
    this.deletions,
  });
  final String label;
  final List<TurnSummaryFile> files;
  final int? additions, deletions;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final heading = Row(
      children: [
        Icon(
          Icons.difference_outlined,
          size: AppIconSize.tiny,
          color: colors.textSecondary,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: AppText.rowTitle.copyWith(fontWeight: FontWeight.w500),
          ),
        ),
        if (additions != null || deletions != null)
          Flexible(
            child: _LineCounts(additions: additions, deletions: deletions),
          ),
      ],
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: ColoredBox(
        color: colors.surface2,
        child: files.isEmpty
            ? Padding(padding: const EdgeInsets.all(12), child: heading)
            : ExpansionTile(
                key: const ValueKey('turn-summary-files'),
                shape: const Border(),
                collapsedShape: const Border(),
                title: heading,
                tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                children: [
                  for (final file in files)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(file.path, style: AppText.rowSubtitle),
                          ),
                          if (file.additions != null || file.deletions != null)
                            Flexible(
                              child: _LineCounts(
                                additions: file.additions,
                                deletions: file.deletions,
                              ),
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

class _LineCounts extends StatelessWidget {
  const _LineCounts({this.additions, this.deletions});
  final int? additions, deletions;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 8),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        children: [
          if (additions != null)
            Text(
              '+$additions',
              style: appMono.copyWith(
                fontSize: 13,
                color: colors.completed.text,
              ),
            ),
          if (deletions != null)
            Text(
              '−$deletions',
              style: appMono.copyWith(fontSize: 13, color: colors.failed.text),
            ),
        ],
      ),
    );
  }
}

class _TurnChecks extends StatelessWidget {
  const _TurnChecks({required this.checks});
  final List<TurnSummaryCheck> checks;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(s.turnChecks, style: AppText.rowTitle),
        ),
        const SizedBox(height: 4),
        for (final check in checks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Text(check.name, style: AppText.rowSubtitle)),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    switch (check.status) {
                      TurnCheckStatus.passed => s.turnCheckPassed,
                      TurnCheckStatus.failed => s.failed,
                      TurnCheckStatus.unknown => s.turnCheckUnknown,
                    },
                    textAlign: TextAlign.end,
                    style: AppText.rowSubtitle.copyWith(
                      color: switch (check.status) {
                        TurnCheckStatus.passed => colors.completed.text,
                        TurnCheckStatus.failed => colors.failed.text,
                        TurnCheckStatus.unknown => colors.textSecondary,
                      },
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

/// A failed step at the end of a conversation: what failed, the last lines
/// of its output when the computer passed any on, the full log, and a way
/// to ask the agent to fix it. There is deliberately no retry: running the
/// step again would look like replaying it.
class FailureCard extends StatelessWidget {
  const FailureCard({
    super.key,
    required this.title,
    this.subtitle,
    this.command,
    this.output = const [],
    this.onViewLog,
    this.onFix,
  });

  /// Such as "Command failed".
  final String title;

  /// Such as "Exit code 1 · Today 13:02".
  final String? subtitle;

  /// The command independently recorded by the terminal tool.
  final String? command;

  /// Up to the last three lines of the step's output.
  final List<String> output;
  final VoidCallback? onViewLog, onFix;

  static final _errorLine = RegExp(
    r'\b(error|fatal|failed|failure)\b',
    caseSensitive: false,
  );

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final command = this.command;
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
            if (command?.isNotEmpty == true || output.isNotEmpty)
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
                        if (command != null && command.isNotEmpty) ...[
                          Text(
                            '\$ $command',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: appMono.copyWith(
                              color: colors.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (output.isNotEmpty) const SizedBox(height: 8),
                        ],
                        if (output.isNotEmpty) ...[
                          Text(
                            s.outputLastLines(output.length),
                            style: AppText.meta.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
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
                  LiquidGlassButton(
                    key: const ValueKey('turn-failure-fix'),
                    id: 'turn-failure-fix',
                    onPressed: onFix,
                    icon: Icons.auto_fix_high,
                    sfSymbol: 'wand.and.stars',
                    iconSize: AppIconSize.tiny,
                    label: s.askAgentToFix,
                    prominent: true,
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
