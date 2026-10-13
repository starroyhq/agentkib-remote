import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'tokens.dart';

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
    tableHeadAlign: TextAlign.start,
    tableCellsPadding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    tableBorder: TableBorder.all(
      color: colors.outlineVariant,
      borderRadius: BorderRadius.circular(AppRadius.sm),
    ),
  );
}
