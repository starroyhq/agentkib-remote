import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'tokens.dart';

/// A grouped list: rows on one rounded card, separated by hairlines that
/// start at the row text, with an optional [header] above the card and a
/// [footer] that explains it below.
class AppGroup extends StatelessWidget {
  const AppGroup({
    super.key,
    required this.children,
    this.header,
    this.footer,
    this.separatorIndent = 0,
  });
  final List<Widget> children;
  final String? header, footer;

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
        side: MediaQuery.highContrastOf(context)
            ? BorderSide(color: colors.textSecondary, width: 1.25)
            : BorderSide.none,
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
    if (header == null && footer == null) return card;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (header != null)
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
        if (footer != null)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 14, 0),
            child: Text(
              footer!,
              style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
            ),
          ),
      ],
    );
  }
}

/// A section heading such as "Needs you" with an optional count after it in
/// the tertiary text colour.
class AppSectionTitle extends StatelessWidget {
  const AppSectionTitle(this.title, {super.key, this.count});
  final String title;

  /// Shown after the title, such as "30+" when more results can be loaded.
  final String? count;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 10),
      child: Semantics(
        header: true,
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: title),
              if (count != null)
                TextSpan(
                  text: '  $count',
                  style: TextStyle(color: colors.textTertiary),
                ),
            ],
          ),
          style: AppText.sectionTitle.copyWith(color: colors.textPrimary),
        ),
      ),
    );
  }
}
