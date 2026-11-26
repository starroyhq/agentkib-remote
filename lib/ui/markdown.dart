import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'tokens.dart';

/// Sizes each Markdown table column so header cells never wrap onto multiple
/// lines, normal cells keep their natural width instead of collapsing into
/// single-character strips, and very long body cells cap at [_maxWidth] so
/// wide 4–6 column tables scroll comfortably on phones.
///
/// Subclassing [IntrinsicColumnWidth] preserves `flutter_markdown_plus`'s
/// built-in horizontal [SingleChildScrollView] wrapper around the table.
class _BoundedTableColumnWidth extends IntrinsicColumnWidth {
  const _BoundedTableColumnWidth();

  static const double _maxWidth = 220;

  @override
  double maxIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) {
    if (cells.isEmpty) return 0;
    final raw = super.maxIntrinsicWidth(cells, containerWidth);
    final headerWidth = cells.first.getMaxIntrinsicWidth(double.infinity);
    final floor = math.max(
      headerWidth,
      super.minIntrinsicWidth(cells, containerWidth),
    );
    if (raw <= _maxWidth) return math.max(raw, floor);
    return math.max(_maxWidth, floor);
  }
}

/// The one Markdown style of the app, used for conversation text and for file
/// previews so the same document looks the same in both.
MarkdownStyleSheet appMarkdownStyle(BuildContext context) {
  final theme = Theme.of(context), colors = theme.colorScheme;
  final body = theme.textTheme.bodyLarge?.copyWith(
    fontSize: kChatFontSize,
    height: 1.55,
  );
  TextStyle? heading(double size) =>
      body?.copyWith(fontSize: size, fontWeight: FontWeight.w600, height: 1.3);
  // Code text and its block share one fill. The fill belongs to the text span,
  // so a different block colour would show as ragged per-line stripes.
  final codeFill = colors.surfaceContainerHigh;
  return MarkdownStyleSheet.fromTheme(theme).copyWith(
    p: body,
    listBullet: body,
    blockSpacing: 16,
    a: body?.copyWith(
      color: colors.onSurface,
      decoration: TextDecoration.underline,
      decorationColor: colors.onSurfaceVariant,
    ),
    h1: heading(22),
    h2: heading(20),
    h3: heading(kChatFontSize + 1),
    h4: heading(kChatFontSize),
    h5: heading(kChatFontSize),
    h6: heading(kChatFontSize),
    code: appMono.copyWith(
      fontSize: 14,
      color: colors.onSurface,
      backgroundColor: codeFill,
    ),
    codeblockPadding: const EdgeInsets.all(12),
    codeblockDecoration: BoxDecoration(
      color: codeFill,
      borderRadius: BorderRadius.circular(AppRadius.sm),
    ),
    blockquoteDecoration: BoxDecoration(
      color: colors.surfaceContainer,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      border: Border(left: BorderSide(color: colors.outline, width: 3)),
    ),
    tableHead: body?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      height: 1.35,
      color: colors.onSurface,
    ),
    tableBody: body?.copyWith(
      fontSize: 13,
      height: 1.45,
      color: colors.onSurface,
    ),
    tableHeadAlign: TextAlign.start,
    tableColumnWidth: const _BoundedTableColumnWidth(),
    tableHeadCellsPadding: const EdgeInsets.symmetric(
      horizontal: 12,
      vertical: 9,
    ),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    tableHeadCellsDecoration: BoxDecoration(
      color: colors.surfaceContainerHigh,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(AppRadius.sm),
      ),
    ),
    tableCellsDecoration: BoxDecoration(color: colors.surfaceContainerLow),
    tableBorder: TableBorder.all(
      color: colors.outlineVariant,
      borderRadius: BorderRadius.circular(AppRadius.sm),
    ),
    tableScrollbarThumbVisibility: false,
  );
}
