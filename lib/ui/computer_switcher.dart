import 'dart:async';

import 'package:flutter/material.dart';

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
/// its state. [onPressed] opens the computer switcher. The capsule is 36
/// high inside a 48 touch target.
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

  /// How long a background connection attempt runs before the capsule says
  /// so. Most attempts end sooner, and flashing "Connecting" before "Online"
  /// or "Offline" reads as a glitch.
  static const connectingDelay = Duration(seconds: 1);

  /// The state on show: the previous one while an attempt is young, null
  /// before any state has been shown.
  ComputerConnection? _shown;
  Timer? _connecting;

  @override
  void initState() {
    super.initState();
    _follow(widget.connection);
  }

  @override
  void didUpdateWidget(ComputerSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.connection != widget.connection) _follow(widget.connection);
  }

  void _follow(ComputerConnection connection) {
    if (connection != ComputerConnection.connecting) {
      _connecting?.cancel();
      _connecting = null;
      _shown = connection;
      return;
    }
    _connecting ??= Timer(connectingDelay, () {
      if (mounted) setState(() => _shown = ComputerConnection.connecting);
    });
  }

  @override
  void dispose() {
    _connecting?.cancel();
    super.dispose();
  }

  void _press(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context), s = context.strings;
    final shown = _shown;
    final state = shown?.label(context);
    final enabled = widget.onPressed != null;
    final style = AppText.rowSubtitle.copyWith(fontSize: 14);
    final capsule = LayoutBuilder(
      // Under the large title the switcher sits in the content layer, so it
      // is a solid capsule: Apple keeps Liquid Glass for the controls that
      // float above content.
      builder: (context, constraints) => DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.surface,
          shape: const StadiumBorder(),
        ),
        child: AnimatedContainer(
          clipBehavior: Clip.antiAlias,
          decoration: ShapeDecoration(
            color: _pressed
                ? colors.textPrimary.withValues(alpha: .08)
                : Colors.transparent,
            shape: const StadiumBorder(),
          ),
          duration: reduceMotionOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 120),
          constraints: const BoxConstraints(minHeight: height),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusMark(
                shown?.tone ?? StatusTone.neutral,
                size: 8,
                spinning: shown == ComputerConnection.connecting,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
              ),
              // The name takes the free width first. The state keeps at most a
              // third of the capsule, so neither leaves a gap nor overflows.
              if (state != null) ...[
                const SizedBox(width: 6),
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
                    style: style.copyWith(color: colors.textSecondary),
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Icon(
                Icons.keyboard_arrow_down,
                size: AppIconSize.tiny,
                color: colors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      enabled: enabled,
      label: state == null ? widget.name : '${widget.name}, $state',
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
            child: Opacity(opacity: enabled ? 1 : .48, child: capsule),
          ),
        ),
      ),
    );
  }
}
