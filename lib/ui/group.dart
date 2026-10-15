import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'tokens.dart';

/// A grouped list: rows on one rounded card, separated by hairlines that
/// start at the row text, with an optional [header] above the card.
class AppGroup extends StatelessWidget {
  const AppGroup({
    super.key,
    required this.children,
    this.header,
    this.separatorIndent = 0,
  });
  final List<Widget> children;
  final String? header;

  /// Where separators start, from the card's leading edge. Rows publish the
  /// value that lines up with their text, such as `SessionRow.textInset`.
  final double separatorIndent;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final card = Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1 / MediaQuery.devicePixelRatioOf(context),
                indent: separatorIndent,
                color: colors.separator,
              ),
            children[i],
          ],
        ],
      ),
    );
    if (header == null) return card;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 14, 8),
          child: Semantics(
            header: true,
            child: Text(
              header!,
              style: AppText.rowSubtitle.copyWith(
                fontWeight: FontWeight.w600,
                color: colors.textSecondary,
              ),
            ),
          ),
        ),
        card,
      ],
    );
  }
}
