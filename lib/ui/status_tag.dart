import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'tokens.dart';

/// A status that a row, card or strip reports. Colour never stands alone:
/// every status has a label, and [StatusTag] always shows it.
enum AppStatus {
  waiting(StatusTone.waiting),
  running(StatusTone.running),
  completed(StatusTone.completed),
  failed(StatusTone.failed),
  verify(StatusTone.verify),
  idle(StatusTone.neutral),
  offline(StatusTone.neutral);

  const AppStatus(this.tone);

  /// The colour family in [AppColors].
  final StatusTone tone;

  /// The default label, such as "Needs you" or "Running".
  String label(BuildContext context) {
    final s = context.strings;
    return switch (this) {
      waiting => s.statusWaiting,
      running => s.running,
      completed => s.completed,
      failed => s.failed,
      verify => s.statusVerify,
      idle => s.statusIdle,
      offline => s.offline,
    };
  }
}

/// Whether moving decorations should hold still: the app preference and the
/// system setting both count.
bool reduceMotionOf(BuildContext context) =>
    LiquidGlassTheme.of(context).reduceMotion ||
    MediaQuery.disableAnimationsOf(context);

/// The mark before a status label: a dot, or a turning ring for work in
/// progress. The ring holds still when motion is reduced.
class StatusMark extends StatelessWidget {
  const StatusMark(this.tone, {super.key, this.size = 6, bool? spinning})
    : spinning = spinning ?? tone == StatusTone.running;
  final StatusTone tone;

  /// Diameter of the dot. The ring is half again as large, as in the design.
  final double size;

  /// Draws the ring instead of the dot; by default only while running.
  final bool spinning;

  @override
  Widget build(BuildContext context) {
    final color = AppColors.of(context).status(tone).main;
    if (!spinning) {
      return SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
      );
    }
    final ring = size * 1.5;
    return SizedBox.square(
      dimension: ring,
      child: _Turning(
        still: reduceMotionOf(context),
        // A three-quarter ring keeps one shape while it turns, drawn directly
        // without a Material progress indicator.
        child: StatusMarkRing(color: color, strokeWidth: ring / 6),
      ),
    );
  }
}

/// Three-quarter circular arc used by [StatusMark] for in-progress states.
class StatusMarkRing extends StatelessWidget {
  const StatusMarkRing({
    super.key,
    required this.color,
    required this.strokeWidth,
  });

  final Color color;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _StatusMarkRingPainter(color: color, strokeWidth: strokeWidth),
  );
}

class _StatusMarkRingPainter extends CustomPainter {
  const _StatusMarkRingPainter({
    required this.color,
    required this.strokeWidth,
  });

  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      rect.deflate(strokeWidth / 2),
      -math.pi / 2,
      math.pi * 1.5,
      false,
      paint,
    );
  }

  @override
  bool shouldRepaint(_StatusMarkRingPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.strokeWidth != strokeWidth;
}

/// Turns [child] once a second unless [still].
class _Turning extends StatefulWidget {
  const _Turning({required this.still, required this.child});
  final bool still;
  final Widget child;

  @override
  State<_Turning> createState() => _TurningState();
}

class _TurningState extends State<_Turning>
    with SingleTickerProviderStateMixin {
  late final _turns = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  @override
  void initState() {
    super.initState();
    if (!widget.still) _turns.repeat();
  }

  @override
  void didUpdateWidget(_Turning oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.still) {
      _turns.stop();
    } else if (!_turns.isAnimating) {
      _turns.repeat();
    }
  }

  @override
  void dispose() {
    _turns.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RotationTransition(turns: _turns, child: widget.child);
}

/// A capsule with a status mark and its label, coloured by the status
/// tokens. [label] replaces the default text, for example "Awaiting
/// approval" for [AppStatus.waiting]. The label is the semantic label too.
/// Without [mark] the capsule is a plain label, such as "Current".
/// [spinning] false keeps a running status as a dot, for something in
/// progress that is not working at this moment, such as an active goal.
class StatusTag extends StatelessWidget {
  const StatusTag(
    this.status, {
    super.key,
    this.label,
    this.mark = true,
    this.spinning,
  });
  final AppStatus status;
  final String? label;
  final bool mark;
  final bool? spinning;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context).status(status.tone);
    final text = label ?? status.label(context);
    return Semantics(
      container: true,
      label: text,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.soft,
          shape: const StadiumBorder(),
        ),
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(mark ? 7 : 8, 3, 8, 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (mark) ...[
                StatusMark(status.tone, spinning: spinning),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.tag.copyWith(color: colors.text),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
