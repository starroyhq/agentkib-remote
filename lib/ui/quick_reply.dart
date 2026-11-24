import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'tokens.dart';

/// One quick reply: a capsule that fills its text into the composer. The
/// visible capsule is shorter than the 48-point target around it.
class QuickReplyChip extends StatelessWidget {
  const QuickReplyChip({super.key, required this.text, this.onPressed});
  final String text;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Semantics(
      button: true,
      enabled: onPressed != null,
      onTap: onPressed,
      hint: onPressed == null ? null : context.strings.quickReplyFillHint,
      excludeSemantics: true,
      label: text,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Center(
          child: Material(
            color: colors.surface,
            shape: StadiumBorder(side: BorderSide(color: colors.separator)),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: ConstrainedBox(
                // A long reply stays one line and ends with an ellipsis.
                constraints: const BoxConstraints(minHeight: 40, maxWidth: 240),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 9,
                  ),
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.rowTitle.copyWith(
                      fontWeight: FontWeight.w500,
                      color: onPressed == null
                          ? colors.textTertiary
                          : colors.textPrimary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The row of quick replies above the composer: the replies scroll
/// sideways and the edit button stays at the end.
class QuickReplyBar extends StatelessWidget {
  const QuickReplyBar({
    super.key,
    required this.replies,
    this.onSelected,
    this.onEdit,
  });
  final List<String> replies;
  final ValueChanged<String>? onSelected;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    return Row(
      key: const ValueKey('quick-replies'),
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsetsDirectional.only(start: 4, end: 8),
            child: Row(
              children: [
                for (var i = 0; i < replies.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  QuickReplyChip(
                    key: ValueKey(('quick-reply', i)),
                    text: replies[i],
                    onPressed: onSelected == null
                        ? null
                        : () => onSelected!(replies[i]),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(width: 4),
        Tooltip(
          message: s.quickRepliesEdit,
          child: LiquidGlassButton.icon(
            key: const ValueKey('quick-replies-edit'),
            id: 'quick-replies-edit',
            icon: Icons.edit_outlined,
            sfSymbol: 'pencil',
            semanticLabel: s.quickRepliesEdit,
            onPressed: onEdit,
          ),
        ),
      ],
    );
  }
}

/// A quick reply in the editor: remove at the start, drag handle at the
/// end. [index] is its place in the reorderable list.
class QuickReplyEditRow extends StatelessWidget {
  const QuickReplyEditRow({
    super.key,
    required this.text,
    required this.index,
    required this.onRemove,
  });
  final String text;
  final int index;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Row(
        children: [
          IconButton(
            onPressed: onRemove,
            tooltip: s.quickReplyRemove(text),
            icon: Icon(
              Icons.remove_circle_outline,
              color: colors.failed.main,
              semanticLabel: s.quickReplyRemove(text),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                text,
                style: AppText.rowTitle.copyWith(
                  fontWeight: FontWeight.w400,
                  fontSize: 17,
                  color: colors.textPrimary,
                ),
              ),
            ),
          ),
          ReorderableDragStartListener(
            index: index,
            child: Semantics(
              label: s.quickReplyMove(text),
              child: SizedBox.square(
                dimension: 48,
                child: Icon(
                  Icons.drag_handle,
                  size: AppIconSize.regular,
                  color: colors.textTertiary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
