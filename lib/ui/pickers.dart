import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'app_theme.dart';
import 'menu_icons.dart';
import 'tokens.dart';

/// A form field that picks one of several values from a glass menu.
///
/// It looks like the app's filled text fields: a small label above the chosen
/// value. [choices] keeps its insertion order. A null [onChanged] disables it.
class AppPickerField<T extends Object> extends StatelessWidget {
  const AppPickerField({
    super.key,
    required this.label,
    required this.value,
    required this.choices,
    required this.onChanged,
  });
  final String label;
  final T? value;
  final Map<T, String> choices;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final disabled = AppColors.of(context).textTertiary;
    final shown = value == null ? null : choices[value];
    return LayoutBuilder(
      builder: (context, constraints) => _PickerMenu<T>(
        semanticLabel: label,
        enabled: onChanged != null,
        onSelected: onChanged,
        width: constraints.maxWidth.isFinite
            ? constraints.maxWidth.clamp(200, 420)
            : 300,
        items: [
          for (final entry in choices.entries)
            LiquidGlassMenuItem<T>(
              value: entry.key,
              label: entry.value,
              selected: entry.key == value,
            ),
        ],
        builder: (context, open) => Semantics(
          button: true,
          enabled: open != null,
          label: shown == null ? label : '$label, $shown',
          excludeSemantics: true,
          onTap: open,
          child: Material(
            color: colors.surfaceContainer,
            borderRadius: BorderRadius.circular(AppRadius.md),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.md),
              onTap: open,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Like a text field: the label shrinks above
                            // the value once something is chosen.
                            Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  (shown == null
                                          ? theme.textTheme.bodyLarge
                                          : theme.textTheme.bodySmall)
                                      ?.copyWith(
                                        color: open == null
                                            ? disabled
                                            : colors.onSurfaceVariant,
                                      ),
                            ),
                            if (shown != null)
                              Text(
                                shown,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  color: open == null ? disabled : null,
                                ),
                              ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.unfold_more,
                        size: AppIconSize.small,
                        color: open == null
                            ? disabled
                            : colors.onSurfaceVariant,
                      ),
                    ],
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

/// A row of a grouped list that picks one value from a glass menu: the
/// label at the start, the chosen value and an unfold mark at the end. Same
/// menu as [AppPickerField]; a null [onChanged] disables it.
class AppPickerRow<T extends Object> extends StatelessWidget {
  const AppPickerRow({
    super.key,
    required this.label,
    required this.value,
    required this.choices,
    required this.onChanged,
    this.icon,
    this.wrapValue = false,
    this.disabledChoices = const {},
    this.riskyChoices = const {},
  });
  final String label;
  final T? value;
  final Map<T, String> choices;
  final ValueChanged<T>? onChanged;
  final bool wrapValue;

  /// Leads the row like a `SettingsRow` icon, for groups that mix both.
  final IconData? icon;

  /// Choice keys shown dimmed and unselectable without a reason line (U16/U68).
  final Set<T> disabledChoices;

  /// Choice keys styled with the risky accent when enabled.
  final Set<T> riskyChoices;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final shown = value == null ? null : choices[value];
    final showValueRisky =
        onChanged != null && value != null && riskyChoices.contains(value);
    return LayoutBuilder(
      builder: (context, constraints) => _PickerMenu<T>(
        semanticLabel: label,
        enabled: onChanged != null,
        onSelected: onChanged,
        width: constraints.maxWidth.isFinite
            ? constraints.maxWidth.clamp(200, 420)
            : 300,
        items: [
          for (final entry in choices.entries)
            () {
              final enabled = !disabledChoices.contains(entry.key);
              final showRisky = enabled && riskyChoices.contains(entry.key);
              return LiquidGlassMenuItem<T>(
                value: entry.key,
                label: entry.value,
                icon: showRisky ? Icons.warning_amber_rounded : null,
                iconPng: showRisky
                    ? riskyMenuIconPng(colors.waiting.main)
                    : null,
                enabled: enabled,
                selected: entry.key == value,
              );
            }(),
        ],
        builder: (context, open) => Semantics(
          button: true,
          enabled: open != null,
          label: shown == null ? label : '$label, $shown',
          excludeSemantics: true,
          onTap: open,
          child: InkWell(
            onTap: open,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  icon == null ? 16 : 14,
                  8,
                  12,
                  8,
                ),
                child: _PickerRowLayout(
                  // When the label leaves too little room for the value,
                  // as with large text on a narrow screen, the value goes
                  // under the label instead of squeezing both.
                  stacked: _stacked(context, constraints, shown),
                  icon: icon == null
                      ? null
                      : Icon(
                          icon,
                          size: AppIconSize.small,
                          color: open == null
                              ? colors.textTertiary
                              : colors.textPrimary,
                        ),
                  label: Text(
                    label,
                    style: AppText.rowTitle.copyWith(
                      // Among `SettingsRow`s, which lead with an icon too,
                      // the label has their regular weight.
                      fontWeight: icon == null ? null : FontWeight.w400,
                      color: open == null
                          ? colors.textTertiary
                          : colors.textPrimary,
                    ),
                  ),
                  value: Text(
                    shown ?? '',
                    maxLines: wrapValue ? null : 1,
                    overflow: wrapValue
                        ? TextOverflow.clip
                        : TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: AppText.rowTitle.copyWith(
                      fontWeight: FontWeight.w400,
                      color: open == null
                          ? colors.textTertiary
                          : showValueRisky
                          ? colors.waiting.main
                          : colors.textSecondary,
                    ),
                  ),
                  mark: Icon(
                    Icons.unfold_more,
                    size: AppIconSize.small,
                    color: colors.textTertiary,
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

/// Opens an adaptive native menu (or planar fallback on older systems) without
/// disrupting active text focus.
class _PickerMenu<T extends Object> extends StatefulWidget {
  const _PickerMenu({
    required this.semanticLabel,
    required this.enabled,
    required this.onSelected,
    required this.width,
    required this.items,
    required this.builder,
  });

  final String semanticLabel;
  final bool enabled;
  final ValueChanged<T>? onSelected;
  final double width;
  final List<LiquidGlassMenuItem<T>> items;
  final Widget Function(BuildContext, VoidCallback?) builder;

  @override
  State<_PickerMenu<T>> createState() => _PickerMenuState<T>();
}

class _PickerMenuState<T extends Object> extends State<_PickerMenu<T>> {
  bool _opening = false;

  Future<void> _open() async {
    if (_opening || !widget.enabled || widget.items.isEmpty) return;
    setState(() => _opening = true);
    try {
      final selected = await showLiquidGlassMenu<T>(
        context: context,
        anchorContext: context,
        semanticLabel: widget.semanticLabel,
        width: widget.width,
        fitContent: true,
        items: widget.items,
      );
      if (mounted && selected != null && widget.enabled) {
        widget.onSelected?.call(selected);
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, widget.enabled && !_opening ? _open : null);
}

extension on AppPickerRow {
  bool _stacked(
    BuildContext context,
    BoxConstraints constraints,
    String? shown,
  ) {
    if (!constraints.maxWidth.isFinite) return false;
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: AppText.rowTitle.copyWith(
          fontWeight: icon == null ? null : FontWeight.w400,
        ),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final labelWidth = painter.width;
    var valueWidth = shown == null || shown.isEmpty ? 0.0 : 72.0;
    if (wrapValue && valueWidth > 0) {
      painter.text = TextSpan(text: shown, style: AppText.rowTitle);
      painter.layout();
      valueWidth = painter.width;
    }
    painter.dispose();
    // Padding, the icon, the gap and the unfold mark.
    final fixed = (icon == null ? 16 : 14 + 20 + 12) + 12 + 12 + 4 + 20;
    // The value keeps at least a short word's width beside the label.
    return labelWidth + fixed + valueWidth > constraints.maxWidth;
  }
}

/// The label, then the value and the unfold mark at the end; [stacked], the
/// value line goes below the label.
class _PickerRowLayout extends StatelessWidget {
  const _PickerRowLayout({
    required this.stacked,
    required this.icon,
    required this.label,
    required this.value,
    required this.mark,
  });
  final bool stacked;
  final Widget? icon;
  final Widget label, value, mark;

  @override
  Widget build(BuildContext context) {
    final lead = [
      if (icon != null) ...[icon!, const SizedBox(width: 12)],
    ];
    final end = [const SizedBox(width: 4), mark];
    return stacked
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  ...lead,
                  Expanded(child: label),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(child: value),
                  ...end,
                ],
              ),
            ],
          )
        : Row(
            children: [
              ...lead,
              label,
              const SizedBox(width: 12),
              Expanded(child: value),
              ...end,
            ],
          );
  }
}
