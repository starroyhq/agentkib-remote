import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'motion_visibility.dart';
import 'status_tag.dart' show StatusMarkClock;

/// App-owned indeterminate spinner that draws the 12-spoke fallback geometry
/// in Flutter without creating a UIKit status view and steps at 12 fps via
/// [StatusMarkClock], pausing immediately whenever invisible, covered,
/// backgrounded, or in reduced-motion mode.
class AppActivityIndicator extends StatefulWidget {
  const AppActivityIndicator({
    super.key,
    this.size = 44,
    this.style = LiquidGlassActivityIndicatorStyle.medium,
    this.color,
    this.semanticLabel,
  }) : assert(size > 0 && size < double.infinity);

  final double size;
  final LiquidGlassActivityIndicatorStyle style;
  final Color? color;
  final String? semanticLabel;

  @override
  State<AppActivityIndicator> createState() => _AppActivityIndicatorState();
}

class _AppActivityIndicatorState extends State<AppActivityIndicator> {
  final _token = Object();
  bool _subscribed = false;

  void _sync(bool active) {
    if (active == _subscribed) return;
    _subscribed = active;
    if (active) {
      StatusMarkClock.subscribe(_token);
    } else {
      StatusMarkClock.unsubscribe(_token);
    }
  }

  @override
  void dispose() {
    _sync(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final glass = LiquidGlassTheme.of(context);
    final foreground =
        widget.color ??
        glass.colors.foreground ??
        Theme.of(context).colorScheme.onSurface;
    final radius =
        (widget.style == LiquidGlassActivityIndicatorStyle.large ? 14.0 : 10.0)
            .clamp(0.0, widget.size / 2);
    return Semantics(
      label: widget.semanticLabel,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: widget.size,
          child: Center(
            child: MotionVisibility(
              onActiveChanged: _sync,
              builder: (context, active) => RepaintBoundary(
                child: CustomPaint(
                  size: Size.square(radius * 2),
                  painter: _SteppedActivityPainter(
                    step: active ? StatusMarkClock.phase : null,
                    color: foreground,
                    animating: active,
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

class _SteppedActivityPainter extends CustomPainter {
  const _SteppedActivityPainter({
    required this.step,
    required this.color,
    required this.animating,
  }) : super(repaint: step);

  final ValueListenable<int>? step;
  final Color color;
  final bool animating;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.shortestSide / 2;
    final phase = animating ? (step?.value ?? 0) % 12 : 0;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = radius * .16;
    final center = size.center(Offset.zero);
    for (var i = 0; i < 12; i++) {
      final distance = (phase - i) % 12;
      final opacity = animating ? 1 - distance / 14 : (i < 9 ? .65 : .16);
      paint.color = color.withValues(alpha: color.a * opacity);
      final angle = i * math.pi / 6 - math.pi / 2;
      final direction = Offset(math.cos(angle), math.sin(angle));
      canvas.drawLine(
        center + direction * radius * .5,
        center + direction * radius * .86,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SteppedActivityPainter oldDelegate) =>
      color != oldDelegate.color ||
      animating != oldDelegate.animating ||
      step != oldDelegate.step;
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
