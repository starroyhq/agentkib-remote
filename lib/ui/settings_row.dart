import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'app_theme.dart';
import 'tokens.dart';

/// One row of a settings group: an icon, a label with an optional
/// explanation, then a value, a control or a chevron. Chevrons mark rows that
/// open another page, see [chevron].
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.label,
    this.icon,
    this.subtitle,
    this.detail,
    this.value,
    this.trailing,
    this.onTap,
    this.destructive = false,
    this.disabled = false,
    this.chevron,
  });

  /// A row whose trailing control is a glass switch labelled by [label].
  SettingsRow.toggle({
    super.key,
    required this.label,
    required bool selected,
    required ValueChanged<bool>? onChanged,
    this.icon,
    this.subtitle,
  }) : detail = null,
       value = null,
       onTap = null,
       destructive = false,
       disabled = false,
       chevron = false,
       trailing = LiquidGlassSwitch(
         value: selected,
         onChanged: onChanged,
         semanticLabel: label,
       );

  final String label;
  final IconData? icon;
  final String? subtitle;

  /// Optional second line below [subtitle], e.g. task title and last report time
  /// underneath a Worker's model summary.
  final String? detail;

  /// Current value shown before the chevron, such as the language.
  final String? value;

  /// A control at the trailing edge, such as a switch or segmented control.
  final Widget? trailing;
  final VoidCallback? onTap;

  /// Colours the label as a risk, for actions such as signing out.
  final bool destructive;
  final bool disabled;

  /// Shows the chevron of a row that opens another page. By default a row
  /// with [onTap], no [trailing] control and not [destructive] has one; pass
  /// false for an action such as disconnecting.
  final bool? chevron;

  /// Separator indent of an `AppGroup` of rows with icons: the label's start.
  static const double textInset = 14 + 20 + 12;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final foreground = disabled
        ? colors.textTertiary
        : destructive
        ? colors.failed.main
        : colors.textPrimary;
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: AppIconSize.small, color: foreground),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: AppText.rowTitle.copyWith(
                      fontWeight: FontWeight.w400,
                      color: foreground,
                    ),
                  ),
                  if (subtitle != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        subtitle!,
                        style: AppText.meta.copyWith(
                          height: 1.4,
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                  if (detail != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        detail!,
                        style: AppText.meta.copyWith(
                          height: 1.4,
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (value != null) ...[
              const SizedBox(width: 12),
              // A long value yields to the label, which keeps over half.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * .45,
                ),
                child: Text(
                  value!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: AppText.rowTitle.copyWith(
                    fontWeight: FontWeight.w400,
                    color: colors.textSecondary,
                  ),
                ),
              ),
            ],
            if (trailing != null) ...[const SizedBox(width: 12), trailing!],
            if (chevron ??
                trailing == null && onTap != null && !destructive) ...[
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right,
                size: AppIconSize.tiny,
                color: colors.textTertiary,
              ),
            ],
          ],
        ),
      ),
    );
    final body = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: row,
    );
    if (disabled) {
      return Semantics(button: true, enabled: false, child: body);
    }
    if (onTap == null) return body;
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: InkWell(onTap: onTap, child: body),
      ),
    );
  }
}
