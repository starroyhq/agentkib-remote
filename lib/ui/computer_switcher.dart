import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'status_tag.dart';
import 'tokens.dart';

/// The state of the current computer as the switcher reports it.
enum ComputerConnection {
  online(StatusTone.completed),
  connecting(StatusTone.running),
  pairing(StatusTone.waiting),
  offline(StatusTone.neutral),

  /// The computer ended this device's access; pairing again needs a scan.
  revoked(StatusTone.neutral);

  const ComputerConnection(this.tone);
  final StatusTone tone;
  String label(BuildContext context) {
    final s = context.strings;
    return switch (this) {
      online => s.online,
      connecting => s.connecting,
      pairing => s.awaitingPairing,
      offline => s.offline,
      revoked => s.revoked,
    };
  }
}

/// The capsule under a tab's large title naming the current computer and
/// its state. [onPressed] opens the computer switcher. The glass is the
/// package's surface; the capsule is 36 high inside a 48 touch target.
class ComputerSwitcher extends StatefulWidget {
  const ComputerSwitcher({
    super.key,
    required this.name,
    required this.connection,
    this.onPressed,
  });
  final String name;
  final ComputerConnection connection;
  final VoidCallback? onPressed;

  @override
  State<ComputerSwitcher> createState() => _ComputerSwitcherState();
}

class _ComputerSwitcherState extends State<ComputerSwitcher> {
  /// Height of the capsule at the default text size; larger text grows it.
  static const height = 36.0;
  bool _pressed = false;

  void _press(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context), s = context.strings;
    final state = widget.connection.label(context);
    final enabled = widget.onPressed != null;
    final style = AppText.rowSubtitle.copyWith(fontSize: 14);
    final capsule = LayoutBuilder(
      builder: (context, constraints) => LiquidGlassSurface(
        // A capsule: the surface takes a radius, not a stadium shape.
        radius: height / 2,
        style: LiquidGlassSurfaceStyle.control,
        child: AnimatedContainer(
          duration: reduceMotionOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 120),
          color: _pressed
              ? colors.textPrimary.withValues(alpha: .08)
              : Colors.transparent,
          constraints: const BoxConstraints(minHeight: height),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusMark(
                widget.connection.tone,
                size: 8,
                spinning: widget.connection == ComputerConnection.connecting,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(
                    fontWeight: FontWeight.w600,
                    color: enabled ? colors.textPrimary : colors.textTertiary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              // The name takes the free width first. The state keeps at most a
              // third of the capsule, so neither leaves a gap nor overflows.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth.isFinite
                      ? constraints.maxWidth / 3
                      : double.infinity,
                ),
                child: Text(
                  '· $state',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(
                    color: enabled ? colors.textSecondary : colors.textTertiary,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.keyboard_arrow_down,
                size: AppIconSize.tiny,
                color: enabled ? colors.textSecondary : colors.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      enabled: enabled,
      label: '${widget.name}, $state',
      hint: s.switchComputer,
      excludeSemantics: true,
      onTap: widget.onPressed,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        onTapDown: enabled ? (_) => _press(true) : null,
        onTapUp: enabled ? (_) => _press(false) : null,
        onTapCancel: enabled ? () => _press(false) : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            widthFactor: 1,
            heightFactor: 1,
            child: capsule,
          ),
        ),
      ),
    );
  }
}
