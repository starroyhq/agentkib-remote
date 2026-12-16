import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'app_theme.dart';
import 'duo_layout.dart';
import 'motion_visibility.dart';
import 'solid_surface.dart';
import 'tokens.dart';

VoidCallback? _dismissShown;

/// Shows [message] in a solid capsule below the top controls for a few
/// seconds, such as "Connected to Studio" or "Copied". A newer toast
/// replaces the one on screen. Screen readers announce the message.
void showAppToast(
  BuildContext context,
  String message, {
  IconData icon = Icons.check_circle_outline,
  bool success = true,
  Duration? duration,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  final hasAction = actionLabel != null && onAction != null;
  final effectiveDuration =
      duration ??
      Duration(milliseconds: hasAction ? 4500 : 2400);
  // Share one single-shot dismissal gate between replacement and completion so
  // an entry whose removal is already queued can never be removed twice, while
  // still removing an inserted entry replaced before its first mount frame.
  _dismissShown?.call();
  late final OverlayEntry entry;
  var inserted = false;
  var removed = false;
  void dismiss() {
    if (!inserted || removed) return;
    removed = true;
    if (identical(_dismissShown, dismiss)) _dismissShown = null;
    entry.remove();
  }

  entry = OverlayEntry(
    builder: (_) => LiquidGlassOverlayGuard(
      child: _Toast(
        message: message,
        icon: icon,
        success: success,
        duration: effectiveDuration,
        actionLabel: hasAction ? actionLabel : null,
        onAction: hasAction ? onAction : null,
        onDone: dismiss,
      ),
    ),
  );
  overlay.insert(entry);
  inserted = true;
  _dismissShown = dismiss;
}

class _Toast extends StatefulWidget {
  const _Toast({
    required this.message,
    required this.icon,
    required this.success,
    required this.duration,
    required this.onDone,
    this.actionLabel,
    this.onAction,
  });
  final String message;
  final IconData icon;
  final bool success;
  final Duration duration;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback onDone;

  @override
  State<_Toast> createState() => _ToastState();
}

class _ToastState extends State<_Toast> with SingleTickerProviderStateMixin {
  late final controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  late final _curve = CurvedAnimation(
    parent: controller,
    curve: Curves.easeOut,
  );
  Timer? timer;
  bool _started = false;
  bool _exiting = false;
  bool _finished = false;
  bool _actionTriggered = false;

  void _triggerAction() {
    if (_actionTriggered || _finished) return;
    final action = widget.onAction;
    if (action == null) return;
    _actionTriggered = true;
    timer?.cancel();
    timer = null;
    action();
    _beginExit();
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    timer?.cancel();
    timer = null;
    if (mounted) widget.onDone();
  }

  void _beginExit() {
    if (!mounted || _exiting || _finished) return;
    _exiting = true;
    if (reduceMotionOf(context)) {
      _finish();
      return;
    }
    controller.reverse().whenCompleteOrCancel(() {
      if (!mounted || _finished) return;
      scheduleMicrotask(_finish);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = reduceMotionOf(context);
    if (!_started) {
      _started = true;
      if (still) {
        controller.value = 1;
      } else {
        controller.forward();
      }
      timer = Timer(widget.duration, _beginExit);
      return;
    }
    if (still) {
      if (_exiting) {
        if (controller.isAnimating) controller.stop();
        scheduleMicrotask(_finish);
      } else if (controller.isAnimating) {
        controller.value = 1;
      }
    }
  }

  @override
  void dispose() {
    _finished = true;
    timer?.cancel();
    _curve.dispose();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final still = reduceMotionOf(context);
    final hasAction = widget.actionLabel != null && widget.onAction != null;
    final toast = AppSolidSurface(
      radius: AppRadius.xl,
      padding: EdgeInsets.fromLTRB(
        20,
        hasAction ? 8 : 14,
        hasAction ? 10 : 20,
        hasAction ? 8 : 14,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            widget.icon,
            size: AppIconSize.small,
            color: widget.success
                ? colors.completed.main
                : colors.textSecondary,
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              widget.message,
              style: AppText.rowTitle.copyWith(
                fontSize: 16,
                color: colors.textPrimary,
              ),
            ),
          ),
          if (hasAction) ...[
            const SizedBox(width: 8),
            TextButton(
              key: const ValueKey('app-toast-action'),
              style: TextButton.styleFrom(
                foregroundColor: colors.prominent,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: _triggerAction,
              child: Text(
                widget.actionLabel!,
                style: AppText.rowTitle.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: colors.prominent,
                ),
              ),
            ),
          ],
        ],
      ),
    );
    final media = MediaQuery.of(context);
    final pane = DuoWindowLayout.of(context).modalPaneBounds;
    final toastBody = SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.gutter,
            72,
            AppSpace.gutter,
            0,
          ),
          child: Semantics(
            liveRegion: true,
            container: true,
            // The overlay has no Material above it to style the text.
            child: Material(
              type: MaterialType.transparency,
              child: IgnorePointer(
                ignoring: !hasAction,
                child: still
                    ? toast
                    : FadeTransition(
                        opacity: _curve,
                        child: SlideTransition(
                          position: Tween(
                            begin: const Offset(0, -.4),
                            end: Offset.zero,
                          ).animate(_curve),
                          child: toast,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
    if (pane == null) return toastBody;
    return Padding(
      padding: paneInsets(media.size, pane),
      child: MediaQuery(data: paneMediaQuery(media, pane), child: toastBody),
    );
  }
}
