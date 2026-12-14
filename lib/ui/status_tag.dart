import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'motion_visibility.dart';
import 'tokens.dart';

export 'motion_visibility.dart' show reduceMotionOf;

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
        color: color,
        strokeWidth: ring / 6,
      ),
    );
  }
}

/// Shared low-frequency stepped phase clock for ambient spinning indicators
/// ([StatusMark] rings and [AppActivityIndicator] spinners).
///
/// One timer drives all visible indicators across the app in unison at
/// 12 steps per second (one 360-degree turn per second, within the 12-24 fps
/// power budget), pauses synchronously whenever the app leaves
/// [AppLifecycleState.resumed], and cancels immediately when no indicator is
/// actively visible.
abstract final class StatusMarkClock {
  static const int stepsPerTurn = 12;
  static const Duration stepInterval = Duration(microseconds: 83333);

  static final _phase = ValueNotifier<int>(0);
  static final _subscribers = <Object>{};
  static final _lifecycleObserver = _ClockLifecycleObserver();
  static bool _observingLifecycle = false;
  static AppLifecycleState? _lifecycleState;
  static Timer? _timer;

  static ValueListenable<int> get phase => _phase;

  @visibleForTesting
  static int get activeCount => _subscribers.length;

  @visibleForTesting
  static bool get isRunning => _timer != null;

  static bool get _lifecycleActive =>
      _lifecycleState == null || _lifecycleState == AppLifecycleState.resumed;

  static void subscribe(Object token) {
    if (!_subscribers.add(token)) return;
    if (!_observingLifecycle) {
      _observingLifecycle = true;
      _lifecycleState = WidgetsBinding.instance.lifecycleState;
      WidgetsBinding.instance.addObserver(_lifecycleObserver);
    }
    _syncTimer();
  }

  static void unsubscribe(Object token) {
    if (!_subscribers.remove(token)) return;
    if (_subscribers.isEmpty) {
      _stopTimer();
      if (_observingLifecycle) {
        _observingLifecycle = false;
        WidgetsBinding.instance.removeObserver(_lifecycleObserver);
      }
    }
  }

  static void _onLifecycleChanged(AppLifecycleState state) {
    _lifecycleState = state;
    _syncTimer();
  }

  static void _syncTimer() {
    if (_subscribers.isEmpty || !_lifecycleActive) {
      _stopTimer();
      return;
    }
    _timer ??= Timer.periodic(stepInterval, (_) {
      _phase.value = (_phase.value + 1) % stepsPerTurn;
    });
  }

  static void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }
}

class _ClockLifecycleObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    StatusMarkClock._onLifecycleChanged(state);
  }
}

/// Three-quarter circular arc used by [StatusMark] for in-progress states.
class StatusMarkRing extends StatelessWidget {
  const StatusMarkRing({
    super.key,
    required this.color,
    required this.strokeWidth,
    this.step,
  });

  final Color color;
  final double strokeWidth;
  final ValueListenable<int>? step;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      painter: _StatusMarkRingPainter(
        color: color,
        strokeWidth: strokeWidth,
        step: step,
      ),
    ),
  );
}

class _StatusMarkRingPainter extends CustomPainter {
  const _StatusMarkRingPainter({
    required this.color,
    required this.strokeWidth,
    this.step,
  }) : super(repaint: step);

  final Color color;
  final double strokeWidth;
  final ValueListenable<int>? step;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    final startAngle =
        -math.pi / 2 +
        ((step?.value ?? 0) % StatusMarkClock.stepsPerTurn) *
            (2 * math.pi / StatusMarkClock.stepsPerTurn);
    canvas.drawArc(
      rect.deflate(strokeWidth / 2),
      startAngle,
      math.pi * 1.5,
      false,
      paint,
    );
  }

  @override
  bool shouldRepaint(_StatusMarkRingPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.step != step;
}

/// Drives a [StatusMarkRing] from [StatusMarkClock] only while visible,
/// uncovered, in the foreground, and not in reduced-motion mode.
class _Turning extends StatefulWidget {
  const _Turning({
    required this.still,
    required this.color,
    required this.strokeWidth,
  });
  final bool still;
  final Color color;
  final double strokeWidth;

  @override
  State<_Turning> createState() => _TurningState();
}

class _TurningState extends State<_Turning> {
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
  Widget build(BuildContext context) => MotionVisibility(
    enabled: !widget.still,
    onActiveChanged: _sync,
    builder: (context, active) => StatusMarkRing(
      color: widget.color,
      strokeWidth: widget.strokeWidth,
      step: active ? StatusMarkClock.phase : null,
    ),
  );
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
