import 'package:flutter/widgets.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

class AppActivityIndicator extends StatelessWidget {
  const AppActivityIndicator({
    super.key,
    this.size = 44,
    this.style = LiquidGlassActivityIndicatorStyle.medium,
    this.color,
  });

  final double size;
  final LiquidGlassActivityIndicatorStyle style;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final indicator = LiquidGlassActivityIndicator(
      size: size,
      style: style,
      color: color,
    );
    if (LiquidGlassTheme.modeOf(context) != LiquidGlassMode.native) {
      return indicator;
    }
    // Loading indicators disappear while iOS is rendering the next frame.
    // Use the package's Flutter renderer until our engine includes the
    // platform-view disposal fix (flutter/flutter#196287 and #197025).
    return LiquidGlassTheme(
      data: LiquidGlassTheme.of(
        context,
      ).copyWith(mode: LiquidGlassMode.fallback),
      child: indicator,
    );
  }
}
