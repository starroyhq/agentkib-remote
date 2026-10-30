import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'status_tag.dart';
import 'tokens.dart';

/// One computer in a list: its mark, name, a status dot with the state and
/// a detail such as "Current" or when it was last seen, and an optional
/// hint below. A [selected] row is the current computer. [trailing] ends
/// the row, such as a chevron or a menu; without it a selected row shows a
/// check mark.
class ComputerRow extends StatelessWidget {
  const ComputerRow({
    super.key,
    required this.name,
    required this.tone,
    required this.state,
    this.detail,
    this.hint,
    this.selected = false,
    this.icon = Icons.laptop_mac_outlined,
    this.trailing,
    this.onTap,
  });
  final String name, state;
  final StatusTone tone;
  final String? detail, hint;
  final bool selected;
  final IconData icon;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// Separator indent of an `AppGroup` of these rows: the text's start.
  static const double textInset = 14 + 40 + 12;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 10, 12),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 40,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surface2,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Icon(
                  icon,
                  size: AppIconSize.small,
                  color: colors.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.rowTitle.copyWith(
                      color: onTap == null && !selected
                          ? colors.textSecondary
                          : colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      StatusMark(tone),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          detail == null ? state : '$state · $detail',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.rowSubtitle.copyWith(
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (hint != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        hint!,
                        style: AppText.meta.copyWith(
                          color: colors.textTertiary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (trailing != null)
              trailing!
            else if (selected)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 4),
                child: Icon(
                  Icons.check,
                  size: AppIconSize.small,
                  color: colors.textPrimary,
                ),
              ),
          ],
        ),
      ),
    );
    return MergeSemantics(
      child: Semantics(
        selected: selected,
        button: onTap != null,
        child: onTap == null ? row : InkWell(onTap: onTap, child: row),
      ),
    );
  }
}
