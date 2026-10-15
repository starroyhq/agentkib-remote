import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'app_theme.dart';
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
    final shown = value == null ? null : choices[value];
    return LayoutBuilder(
      builder: (context, constraints) => LiquidGlassMenuButton<T>(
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
              child: Opacity(
                opacity: open == null ? .48 : 1,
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
                                          color: colors.onSurfaceVariant,
                                        ),
                              ),
                              if (shown != null)
                                Text(
                                  shown,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyLarge,
                                ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.unfold_more,
                          size: AppIconSize.small,
                          color: colors.onSurfaceVariant,
                        ),
                      ],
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
  });
  final String label;
  final T? value;
  final Map<T, String> choices;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final shown = value == null ? null : choices[value];
    return LayoutBuilder(
      builder: (context, constraints) => LiquidGlassMenuButton<T>(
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
          child: InkWell(
            onTap: open,
            child: Opacity(
              opacity: open == null ? .48 : 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 12, 8),
                  child: Row(
                    children: [
                      Text(
                        label,
                        style: AppText.rowTitle.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          shown ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: AppText.rowTitle.copyWith(
                            fontWeight: FontWeight.w400,
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.unfold_more,
                        size: AppIconSize.small,
                        color: colors.textTertiary,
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
