import 'package:flutter/material.dart';

import 'status_tag.dart' show reduceMotionOf;

/// Unfolds and folds [child] by sliding its height and fading it, as the
/// desktop directory does (180 ms, easing out both ways), or at once when
/// motion is reduced. A folded child is not built, read or tapped.
class FoldTransition extends StatefulWidget {
  const FoldTransition({super.key, required this.open, required this.child});
  final bool open;
  final Widget child;

  static const duration = Duration(milliseconds: 180);

  @override
  State<FoldTransition> createState() => _FoldTransitionState();
}

class _FoldTransitionState extends State<FoldTransition>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: FoldTransition.duration,
    value: widget.open ? 1 : 0,
  )..addStatusListener((_) => setState(() {}));
  late final _curve = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeOut.flipped,
  );

  @override
  void didUpdateWidget(FoldTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open == oldWidget.open) return;
    if (reduceMotionOf(context)) {
      _controller.value = widget.open ? 1 : 0;
    } else if (widget.open) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller.isDismissed) return const SizedBox.shrink();
    // While folding, the rows are on their way out.
    final folding = !widget.open;
    return IgnorePointer(
      ignoring: folding,
      child: ExcludeSemantics(
        excluding: folding,
        child: SizeTransition(
          sizeFactor: _curve,
          axisAlignment: -1,
          child: FadeTransition(opacity: _curve, child: widget.child),
        ),
      ),
    );
  }
}
