import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'status_tag.dart';
import 'tokens.dart';

/// A full-width band below a conversation's navigation bar: the run state on
/// the soft fill of its status family, then a [detail] such as context usage
/// or "Draft kept". With [onTap] it opens what the state refers to and is 48
/// high to keep the touch target.
class StatusStrip extends StatelessWidget {
  const StatusStrip({
    super.key,
    required this.tone,
    required this.label,
    this.detail,
    this.spinning,
    this.onTap,
    this.minHeight,
  });
  final StatusTone tone;
  final String label;
  final String? detail;

  /// Shows a turning ring instead of the dot, such as while reconnecting.
  /// Defaults to [tone] being [StatusTone.running].
  final bool? spinning;
  final VoidCallback? onTap;

  /// A fixed height for a band that stays while its state changes, so the
  /// content below it never moves. Defaults to 32, or 48 with [onTap].
  final double? minHeight;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final status = colors.status(tone);
    final style = AppText.rowSubtitle;
    return Semantics(
      container: true,
      liveRegion: true,
      button: onTap != null,
      label: detail == null ? label : '$label, $detail',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: status.soft,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: double.infinity,
              minHeight: minHeight ?? (onTap == null ? 32 : 48),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  StatusMark(tone, size: 7, spinning: spinning),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      style: style.copyWith(
                        fontWeight: FontWeight.w600,
                        color: status.text,
                      ),
                    ),
                  ),
                  if (detail != null) ...[
                    const SizedBox(width: 6),
                    Text(
                      '·',
                      style: style.copyWith(color: colors.textTertiary),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        detail!,
                        style: style.copyWith(color: colors.textSecondary),
                      ),
                    ),
                  ],
                  if (onTap != null) ...[
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right,
                      size: AppIconSize.tiny,
                      color: colors.textSecondary,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
