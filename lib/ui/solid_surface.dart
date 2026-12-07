import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'app_theme.dart';

/// A fully opaque canvas for reading, editing or confirming an action.
class AppSolidSurface extends StatelessWidget {
  const AppSolidSurface({
    super.key,
    required this.radius,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.allowGlassControls = false,
  });

  final double radius;
  final Widget child;
  final EdgeInsetsGeometry padding;
  final bool allowGlassControls;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final highContrast = MediaQuery.highContrastOf(context);
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(
          color: highContrast ? colors.textPrimary : colors.separator,
          width: highContrast ? 1.25 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: padding,
        child: allowGlassControls
            ? child
            : LiquidGlassTheme(
                data: LiquidGlassTheme.of(
                  context,
                ).copyWith(mode: LiquidGlassMode.opaque),
                child: child,
              ),
      ),
    );
  }
}

/// A filled action for use in a solid panel or inside a glass control surface.
class AppSolidButton extends StatelessWidget {
  const AppSolidButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.id,
    this.icon,
    this.primary = false,
    this.onLongPress,
    this.longPressSemanticLabel,
  });

  final String label;
  final String? id, longPressSemanticLabel;
  final IconData? icon;
  final bool primary;
  final VoidCallback? onPressed, onLongPress;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final style = FilledButton.styleFrom(
      backgroundColor: primary ? colors.prominent : colors.surface2,
      foregroundColor: primary ? colors.onProminent : colors.textPrimary,
      disabledBackgroundColor: colors.surface2,
      disabledForegroundColor: colors.textTertiary,
      side: MediaQuery.highContrastOf(context)
          ? BorderSide(
              color: primary && onPressed != null
                  ? colors.prominent
                  : colors.textPrimary,
              width: 1.25,
            )
          : null,
    );
    return Semantics(
      identifier: id,
      onLongPressHint: longPressSemanticLabel,
      child: icon == null
          ? FilledButton(
              style: style,
              onPressed: onPressed,
              onLongPress: onLongPress,
              child: Text(label),
            )
          : FilledButton.icon(
              style: style,
              onPressed: onPressed,
              onLongPress: onLongPress,
              icon: Icon(icon),
              label: Text(label),
            ),
    );
  }
}
