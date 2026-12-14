import 'package:flutter/widgets.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'motion_visibility.dart';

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
  Widget build(BuildContext context) => MotionVisibility(
    builder: (context, active) => TickerMode(
      enabled: active,
      child: _flutterStatusIndicator(
        context,
        LiquidGlassActivityIndicator(size: size, style: style, color: color),
      ),
    ),
  );
}

class AppProgressView extends StatelessWidget {
  const AppProgressView({
    super.key,
    required this.progress,
    this.height = 4,
    this.color,
    this.trackColor,
    this.semanticLabel,
    this.semanticValue,
  });

  final double progress;
  final double height;
  final Color? color;
  final Color? trackColor;
  final String? semanticLabel;
  final String? semanticValue;

  @override
  Widget build(BuildContext context) => _flutterStatusIndicator(
    context,
    LiquidGlassProgressView(
      progress: progress,
      height: height,
      color: color,
      trackColor: trackColor,
      semanticLabel: semanticLabel,
      semanticValue: semanticValue,
    ),
  );
}

Widget _flutterStatusIndicator(BuildContext context, Widget indicator) {
  if (LiquidGlassTheme.modeOf(context) != LiquidGlassMode.native) {
    return indicator;
  }
  // Spinners and progress bars share one UIKit platform view. Re-enable it
  // after the pinned engine includes the platform-view disposal fixes
  // (flutter/flutter#196287 and #197025).
  return LiquidGlassTheme(
    data: LiquidGlassTheme.of(context).copyWith(mode: LiquidGlassMode.fallback),
    child: indicator,
  );
}
