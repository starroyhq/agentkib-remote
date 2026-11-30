import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'tokens.dart';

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

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final command = this.command?.trim();
    final hasSubtitle = subtitle != null && subtitle!.isNotEmpty;
    final hasCommand = command != null && command.isNotEmpty;
    final metaStyle = AppText.meta.copyWith(color: colors.textSecondary);
    return Card(
      key: const ValueKey('turn-failure'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: LayoutBuilder(
          builder: (context, constraints) => Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: constraints.maxWidth),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox.square(
                      dimension: 28,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.failed.soft,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.close,
                          size: AppIconSize.tiny,
                          color: colors.failed.main,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.rowTitle.copyWith(
                              color: colors.textPrimary,
                            ),
                          ),
                          if (hasSubtitle)
                            Text(
                              subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: metaStyle,
                            ),
                          if (hasCommand)
                            Text(
                              '\$ $command',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: appMono.copyWith(
                                fontSize: 12,
                                color: colors.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (onViewLog != null)
                    TextButton(
                      key: const ValueKey('turn-failure-log'),
                      onPressed: onViewLog,
                      style: TextButton.styleFrom(
                        foregroundColor: colors.textSecondary,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(44, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(s.viewFullLog),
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
            ],
          ),
        ),
      ),
    );
  }
}
