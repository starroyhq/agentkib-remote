import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/duo_layout.dart';
import '../ui/tokens.dart';

/// Occupies the composer's place while the computer still holds a write fence.
class ComposerWriterLock extends StatelessWidget {
  const ComposerWriterLock({
    super.key,
    required this.readOnly,
    this.draftText = '',
    this.draftItems = const [],
    this.onEndProcess,
    this.onFork,
  });

  final bool readOnly;
  final String draftText;
  final List<String> draftItems;
  final VoidCallback? onEndProcess, onFork;

  Future<void> _showDraft(BuildContext context, BuildContext anchor) =>
      showPaneAwarePopover<void>(
        context: context,
        anchorContext: anchor,
        width: MediaQuery.sizeOf(context).width.clamp(200.0, 360.0) - 32,
        maxHeight: 160,
        semanticLabel: context.strings.writerLockDraftSaved,
        builder: (context) => Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 140),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(4),
                    child: Text(
                      [
                        if (draftText.trim().isNotEmpty) draftText,
                        ...draftItems,
                      ].join('\n'),
                    ),
                  ),
                ),
              ),
              if (draftText.trim().isNotEmpty)
                TextButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: draftText));
                    if (context.mounted) Navigator.of(context).pop();
                  },
                  child: Text(context.strings.copy),
                ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final tone = readOnly ? colors.textSecondary : colors.failed.text;
    final radius = BorderRadius.circular(AppRadius.xl);
    final actionStyle = TextButton.styleFrom(
      backgroundColor: colors.surface,
      foregroundColor: colors.textPrimary,
    );
    return Material(
      color: readOnly
          ? colors.surface2
          : Color.alphaBlend(
              colors.failed.main.withValues(alpha: .12),
              colors.surface,
            ),
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(
          color: readOnly
              ? colors.separator
              : colors.failed.main.withValues(alpha: .35),
        ),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 50),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
          child: Align(
            child: SizedBox(
              width: double.infinity,
              child: Wrap(
                spacing: 8,
                alignment: readOnly
                    ? WrapAlignment.center
                    : WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        readOnly
                            ? Icons.visibility_outlined
                            : Icons.lock_outline,
                        color: tone,
                        size: AppIconSize.tiny,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          readOnly
                              ? s.statusSlotViewOnly
                              : s.writeLockedRestartComputer,
                          style: AppText.rowSubtitle.copyWith(
                            color: tone,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!readOnly) ...[
                    if (draftText.trim().isNotEmpty || draftItems.isNotEmpty)
                      Builder(
                        builder: (anchor) => TextButton.icon(
                          key: const ValueKey('writer-lock-draft'),
                          icon: const Icon(
                            Icons.description_outlined,
                            size: 14,
                          ),
                          label: Text(s.writerLockDraftSaved),
                          onPressed: () => _showDraft(context, anchor),
                        ),
                      ),
                    if (onEndProcess != null)
                      TextButton(
                        key: const ValueKey('writer-lock-end-process'),
                        onPressed: onEndProcess,
                        style: actionStyle,
                        child: Text(s.writerLockEndProcess),
                      ),
                    if (onFork != null)
                      TextButton(
                        key: const ValueKey('writer-lock-fork'),
                        onPressed: onFork,
                        style: actionStyle,
                        child: Text(s.writerLockFork),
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
