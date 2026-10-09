import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:native_liquid_glass/native_liquid_glass.dart' as native;

import 'theme.dart';

/// A bounded glass background. Text, editing and gestures remain in Flutter.
///
/// Keep these surfaces on navigation and floating controls. Large scrolling
/// regions need a solid background to keep reading contrast and raster cost stable.
class KibGlassSurface extends StatelessWidget {
  const KibGlassSurface({
    super.key,
    required this.child,
    this.radius = 24,
    this.padding = EdgeInsets.zero,
    this.tint,
  }) : assert(radius >= 0);

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mode = KibGlassTheme.modeOf(context);
    final dark = theme.brightness == Brightness.dark;
    final borderRadius = BorderRadius.circular(radius);
    final content = Padding(padding: padding, child: child);
    if (mode == KibGlassMode.native) {
      return native.LiquidGlassContainer(
        config: native.LiquidGlassConfig(
          cornerRadius: radius,
          tint: tint,
          backgroundColor: theme.colorScheme.surface.withValues(alpha: .35),
        ),
        child: content,
      );
    }
    if (mode == KibGlassMode.opaque) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: borderRadius,
          border: Border.all(color: theme.colorScheme.outline),
        ),
        child: content,
      );
    }
    // An intentionally bounded optical approximation: blurred backdrop,
    // translucent tint and a diagonal highlight. No claim of native refraction.
    final base = tint ?? theme.colorScheme.surface;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? .22 : .08),
            blurRadius: 18,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(
            sigmaX: KibGlassTheme.of(context).blurSigma,
            sigmaY: KibGlassTheme.of(context).blurSigma,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: borderRadius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.alphaBlend(
                    Colors.white.withValues(alpha: dark ? .10 : .40),
                    base.withValues(alpha: .76),
                  ),
                  base.withValues(alpha: dark ? .78 : .66),
                  base.withValues(alpha: .86),
                ],
                stops: const [0, .48, 1],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: dark ? .17 : .70),
                width: .8,
              ),
            ),
            child: content,
          ),
        ),
      ),
    );
  }
}
