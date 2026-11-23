import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'app_theme.dart';
import 'status_tag.dart';
import 'tokens.dart';

OverlayEntry? _shown;

/// Shows [message] in a glass capsule at the top of the screen for a few
/// seconds, such as "Connected to Studio" or "Copied". A newer toast
/// replaces the one on screen. Screen readers announce the message.
void showAppToast(
  BuildContext context,
  String message, {
  IconData icon = Icons.check_circle_outline,
  bool success = true,
  Duration duration = const Duration(milliseconds: 2400),
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  showAppToastOn(
    overlay,
    message,
    icon: icon,
    success: success,
    duration: duration,
  );
}

/// Shows a toast in [overlay], which a caller looks up before an await whose
/// result it reports, as its own context may be gone by then.
void showAppToastOn(
  OverlayState overlay,
  String message, {
  IconData icon = Icons.check_circle_outline,
  bool success = true,
  Duration duration = const Duration(milliseconds: 2400),
}) {
  if (!overlay.mounted) return;
  // A toast whose overlay went away is no longer mounted; leave it.
  if (_shown case final previous? when previous.mounted) previous.remove();
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => LiquidGlassOverlayGuard(
      child: _Toast(
        message: message,
        icon: icon,
        success: success,
        duration: duration,
        onDone: () {
          if (identical(_shown, entry)) _shown = null;
          if (entry.mounted) entry.remove();
        },
      ),
    ),
  );
  _shown = entry;
  overlay.insert(entry);
}

class _Toast extends StatefulWidget {
  const _Toast({
    required this.message,
    required this.icon,
    required this.success,
    required this.duration,
    required this.onDone,
  });
  final String message;
  final IconData icon;
  final bool success;
  final Duration duration;
  final VoidCallback onDone;

  @override
  State<_Toast> createState() => _ToastState();
}

class _ToastState extends State<_Toast> with SingleTickerProviderStateMixin {
  late final controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Timer? timer;

  @override
  void initState() {
    super.initState();
    controller.forward();
    timer = Timer(widget.duration, () async {
      if (!mounted) return;
      await controller.reverse();
      widget.onDone();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final still = reduceMotionOf(context);
    final curve = CurvedAnimation(parent: controller, curve: Curves.easeOut);
    final toast = LiquidGlassSurface(
      radius: AppRadius.xl,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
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
        ],
      ),
    );
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.gutter,
            8,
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
                child: FadeTransition(
                  opacity: curve,
                  child: still
                      ? toast
                      : SlideTransition(
                          position: Tween(
                            begin: const Offset(0, -.4),
                            end: Offset.zero,
                          ).animate(curve),
                          child: toast,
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
