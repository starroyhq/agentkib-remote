import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'app_theme.dart';
import 'editor_popup.dart';
import 'tokens.dart';

/// One row of a [showPopoverMenu].
class PopoverMenuItem<T> {
  const PopoverMenuItem({
    required this.value,
    required this.label,
    this.icon,
    this.subtitle,
    this.trailing,
    this.enabled = true,
    this.reason,
    this.destructive = false,
    this.selected = false,
    this.id,
  });

  final T value;
  final String label;
  final IconData? icon;

  /// A second line saying what the row does.
  final String? subtitle;

  /// A short value at the end of the row, such as a count.
  final String? trailing;
  final bool enabled;

  /// Why a disabled row is unavailable. Rows of a section that share a
  /// reason show it once, below the section.
  final String? reason;
  final bool destructive;
  final bool selected;

  /// A stable key for tests and accessibility tooling.
  final String? id;
}

/// Shows [sections] of rows in a glass popover next to [anchorContext] and
/// returns the chosen value, or null when dismissed. Unlike
/// `LiquidGlassMenuButton`, rows can carry a subtitle, a trailing value and
/// the reason a row is unavailable, and sections are separated by a line.
Future<T?> showPopoverMenu<T>(
  BuildContext context, {
  required BuildContext anchorContext,
  required List<List<PopoverMenuItem<T>>> sections,
  String? semanticLabel,
  double width = 300,
  bool preserveEditorFocus = false,
}) {
  if (LiquidGlassTheme.modeOf(context) == LiquidGlassMode.native) {
    return _showNativeMenu(context, anchorContext, sections, semanticLabel);
  }
  Widget menu(BuildContext context) => _PopoverMenu<T>(
    sections: [
      for (final section in sections)
        if (section.isNotEmpty) section,
    ],
  );
  if (preserveEditorFocus || EditorPopupScope.preservesFocusOf(context)) {
    return showEditorPopup<T>(
      context,
      anchorContext: anchorContext,
      semanticLabel: semanticLabel,
      width: width,
      builder: menu,
    );
  }
  return showLiquidGlassPopover<T>(
    context: context,
    anchorContext: anchorContext,
    width: width,
    fitContent: true,
    semanticLabel: semanticLabel,
    builder: menu,
  );
}

/// On iOS 26 and later the rows are the system menu, which emerges from the
/// glass button the person pressed and keeps the keyboard of a focused field.
/// A row's reason or subtitle is its second line, followed by its trailing
/// value; sections are separated.
Future<T?> _showNativeMenu<T>(
  BuildContext context,
  BuildContext anchorContext,
  List<List<PopoverMenuItem<T>>> sections,
  String? semanticLabel,
) async {
  final rows = <PopoverMenuItem<T>>[];
  LiquidGlassMenuItem<int> entry(PopoverMenuItem<T> item) {
    rows.add(item);
    final detail = [
      if (!item.enabled && item.reason != null)
        item.reason!
      else if (item.subtitle != null)
        item.subtitle!,
      ?item.trailing,
    ];
    return LiquidGlassMenuItem<int>(
      value: rows.length - 1,
      label: item.label,
      icon: item.icon,
      subtitle: detail.isEmpty ? null : detail.join(' · '),
      enabled: item.enabled,
      destructive: item.destructive,
      selected: item.selected,
    );
  }

  final groups = [
    for (final section in sections)
      if (section.isNotEmpty) section,
  ];
  final items = groups.length == 1
      ? [for (final item in groups.single) entry(item)]
      : [
          for (final (index, section) in groups.indexed)
            LiquidGlassMenuItem<int>(
              value: -1 - index,
              label: '',
              inline: true,
              children: [for (final item in section) entry(item)],
            ),
        ];
  final chosen = await showLiquidGlassMenu<int>(
    context: context,
    anchorContext: anchorContext,
    items: items,
    semanticLabel: semanticLabel,
  );
  return chosen == null || chosen < 0 ? null : rows[chosen].value;
}

class _PopoverMenu<T> extends StatelessWidget {
  const _PopoverMenu({required this.sections});
  final List<List<PopoverMenuItem<T>>> sections;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Material(
      type: MaterialType.transparency,
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, section) in sections.indexed) ...[
              if (index > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  child: Divider(height: 1, color: colors.separator),
                ),
              for (final item in section) _PopoverMenuRow<T>(item: item),
              for (final reason in {
                for (final item in section)
                  if (!item.enabled && item.reason != null) item.reason!,
              })
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                  child: Row(
                    children: [
                      Icon(
                        Icons.lock_outline,
                        size: AppIconSize.tiny,
                        color: colors.textTertiary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          reason,
                          style: AppText.meta.copyWith(
                            color: colors.textTertiary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PopoverMenuRow<T> extends StatelessWidget {
  const _PopoverMenuRow({required this.item});
  final PopoverMenuItem<T> item;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final color = !item.enabled
        ? colors.textTertiary
        : item.destructive
        ? colors.failed.main
        : colors.textPrimary;
    return Semantics(
      button: true,
      enabled: item.enabled,
      selected: item.selected,
      excludeSemantics: true,
      label: [item.label, ?item.trailing].join(', '),
      hint: item.enabled ? item.subtitle : item.reason ?? item.subtitle,
      onTap: item.enabled ? () => Navigator.pop(context, item.value) : null,
      child: InkWell(
        key: item.id == null ? null : ValueKey<String>(item.id!),
        onTap: item.enabled ? () => Navigator.pop(context, item.value) : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                if (item.icon != null) ...[
                  Icon(item.icon, size: AppIconSize.small, color: color),
                  const SizedBox(width: 14),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.label,
                        style: AppText.rowTitle.copyWith(color: color),
                      ),
                      if (item.subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          item.subtitle!,
                          style: AppText.rowSubtitle.copyWith(
                            color: item.enabled
                                ? colors.textSecondary
                                : colors.textTertiary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (item.trailing != null) ...[
                  const SizedBox(width: 12),
                  Text(
                    item.trailing!,
                    style: AppText.rowSubtitle.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
                if (item.selected) ...[
                  const SizedBox(width: 12),
                  Icon(Icons.check, size: AppIconSize.small, color: color),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
