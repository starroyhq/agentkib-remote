import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'status_tag.dart';
import 'tokens.dart';

/// One signed-in session of the account: the client's icon on a tile, its
/// name with an optional "Current" tag, lines such as when it was created and
/// when it expires, and an action such as "Revoke" at the trailing edge.
class LoginSessionRow extends StatelessWidget {
  const LoginSessionRow({
    super.key,
    required this.icon,
    required this.title,
    this.currentLabel,
    this.lines = const [],
    this.action,
  });
  final IconData icon;
  final String title;

  /// Marks the session this device uses, which cannot revoke itself here.
  final String? currentLabel;
  final List<String> lines;
  final Widget? action;

  /// Separator indent of an `AppGroup` of these rows: the title's start.
  static const double textInset = 16 + 44 + 14;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 12),
      child: Row(
        children: [
          ExcludeSemantics(
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: colors.surface2,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Icon(
                icon,
                size: AppIconSize.regular,
                color: colors.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        title,
                        style: AppText.rowTitle.copyWith(
                          fontSize: 16,
                          color: colors.textPrimary,
                        ),
                      ),
                      if (currentLabel != null)
                        StatusTag(
                          AppStatus.idle,
                          label: currentLabel,
                          mark: false,
                        ),
                    ],
                  ),
                  for (final line in lines)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        line,
                        style: AppText.rowSubtitle.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (action != null) ...[const SizedBox(width: 8), action!],
        ],
      ),
    );
  }
}

/// One account event: an icon in a circle, what happened, where it came
/// from, and the time. A [warning], such as a replayed token, colours its
/// icon and title red.
class ActivityRow extends StatelessWidget {
  const ActivityRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.time,
    this.warning = false,
  });
  final IconData icon;
  final String title;
  final String? subtitle, time;
  final bool warning;

  /// Separator indent of an `AppGroup` of these rows: the title's start.
  static const double textInset = 16 + 36 + 14;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // A localized 12-hour time can consume the entire row at large
            // text sizes. Stack it before it can squeeze out the event title.
            final inlineTime =
                constraints.maxWidth >= 300 &&
                MediaQuery.textScalerOf(context).scale(13) <= 13 * 1.3;
            final timestamp = time == null
                ? null
                : Text(
                    time!,
                    style: AppText.rowSubtitle.copyWith(
                      color: colors.textTertiary,
                    ),
                  );
            return Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: warning ? colors.failed.soft : colors.surface2,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    icon,
                    size: AppIconSize.small,
                    color: warning ? colors.failed.main : colors.textPrimary,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: AppText.rowTitle.copyWith(
                          fontSize: 16,
                          fontWeight: warning
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: warning
                              ? colors.failed.text
                              : colors.textPrimary,
                        ),
                      ),
                      if (subtitle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.rowSubtitle.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      if (timestamp != null && !inlineTime)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: timestamp,
                        ),
                    ],
                  ),
                ),
                if (timestamp != null && inlineTime) ...[
                  const SizedBox(width: 12),
                  timestamp,
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
