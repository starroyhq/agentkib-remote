import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../ui/app_theme.dart';
import '../ui/status_tag.dart' show reduceMotionOf;
import '../ui/tokens.dart';

/// Semantic tone for the compact Slot B outcome bar above the composer.
enum OutcomeStatusTone { amber, blue, muted, red }

/// Visual emphasis for an inline action button inside [OutcomeStatusSlot].
enum OutcomeStatusActionStyle { primary, secondary }

/// One compact inline action inside [OutcomeStatusSlot].
///
/// When [onPressed] is null the control stays in place silently dimmed (U16)
/// with no explanatory tooltip or copy (U68).
@immutable
class OutcomeStatusAction {
  const OutcomeStatusAction({
    this.key,
    required this.label,
    this.onPressed,
    this.style = OutcomeStatusActionStyle.primary,
  });

  final Key? key;
  final String label;
  final VoidCallback? onPressed;
  final OutcomeStatusActionStyle style;
}

@immutable
class _OutcomeSlotPalette {
  const _OutcomeSlotPalette({
    required this.bg,
    required this.border,
    required this.fg,
    required this.dot,
    required this.pillBg,
    required this.primaryBg,
    required this.primaryFg,
    required this.secondaryBg,
    required this.secondaryBorder,
  });

  final Color bg;
  final Color border;
  final Color fg;
  final Color dot;
  final Color pillBg;
  final Color primaryBg;
  final Color primaryFg;
  final Color secondaryBg;
  final Color secondaryBorder;

  static _OutcomeSlotPalette resolve(
    OutcomeStatusTone tone,
    BuildContext context,
  ) {
    final colors = AppColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    _OutcomeSlotPalette tinted(StatusColors status) {
      final bg = Color.alphaBlend(
        dark
            ? status.main.withValues(alpha: 0.14)
            : status.soft.withValues(alpha: 0.72),
        colors.surface,
      );
      final pillBg = dark
          ? Color.alphaBlend(status.soft, colors.surface)
          : status.soft;
      return _OutcomeSlotPalette(
        bg: bg,
        border: status.main.withValues(alpha: dark ? 0.42 : 0.44),
        fg: status.text,
        dot: status.main,
        pillBg: pillBg,
        primaryBg: dark ? status.main : status.text,
        primaryFg: dark ? colors.onProminent : colors.surface,
        secondaryBg: pillBg.withValues(alpha: dark ? 0.50 : 0.55),
        secondaryBorder: status.main.withValues(alpha: dark ? 0.42 : 0.44),
      );
    }

    return switch (tone) {
      OutcomeStatusTone.amber => tinted(colors.waiting),
      OutcomeStatusTone.blue => tinted(colors.running),
      OutcomeStatusTone.red => tinted(colors.failed),
      OutcomeStatusTone.muted => _OutcomeSlotPalette(
        bg: dark ? colors.surface : colors.surface2,
        border: colors.separator,
        fg: colors.textPrimary,
        dot: colors.neutral.main,
        pillBg: colors.neutral.soft,
        primaryBg: colors.prominent,
        primaryFg: colors.onProminent,
        secondaryBg: dark ? colors.surface2 : colors.surface,
        secondaryBorder: colors.separator,
      ),
    };
  }
}

/// Fixed-height single-line Slot B status dock placed directly above the
/// composer for concise send-outcome states (`待核对`, `未发送`).
///
/// Honors U44 (<300 ms silent, 300 ms+ native spinner), U16 (silent dimming of
/// disabled buttons), U68 (short status word only, zero prose), and >= 44×40 pt
/// tap targets around compact 28 pt capsules.
class OutcomeStatusSlot extends StatefulWidget {
  const OutcomeStatusSlot({
    super.key,
    required this.tone,
    required this.title,
    this.busy = false,
    this.actions = const [],
    this.spinnerDelay = const Duration(milliseconds: 300),
  });

  final OutcomeStatusTone tone;
  final String title;
  final bool busy;
  final List<OutcomeStatusAction> actions;
  final Duration spinnerDelay;

  @override
  State<OutcomeStatusSlot> createState() => _OutcomeStatusSlotState();
}

class _OutcomeStatusSlotState extends State<OutcomeStatusSlot> {
  Timer? _busyTimer;
  bool _showSpinner = false;

  @override
  void initState() {
    super.initState();
    _syncBusyTimer();
  }

  @override
  void didUpdateWidget(OutcomeStatusSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.busy != widget.busy ||
        oldWidget.spinnerDelay != widget.spinnerDelay) {
      _syncBusyTimer();
    }
  }

  @override
  void dispose() {
    _busyTimer?.cancel();
    super.dispose();
  }

  void _syncBusyTimer() {
    _busyTimer?.cancel();
    _busyTimer = null;
    if (!widget.busy) {
      _showSpinner = false;
      return;
    }
    if (widget.spinnerDelay <= Duration.zero) {
      _showSpinner = true;
      return;
    }
    _showSpinner = false;
    _busyTimer = Timer(widget.spinnerDelay, () {
      if (mounted && widget.busy) {
        setState(() => _showSpinner = true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = _OutcomeSlotPalette.resolve(widget.tone, context);
    final reducedMotion = reduceMotionOf(context);
    final Widget leading = _showSpinner
        ? SizedBox(
            key: const ValueKey('outcome-slot-spinner'),
            width: 14,
            height: 14,
            child: Center(
              child: reducedMotion
                  ? Icon(Icons.sync, size: 13, color: palette.dot)
                  : const LiquidGlassActivityIndicator(size: 13),
            ),
          )
        : Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: palette.dot,
              shape: BoxShape.circle,
            ),
          );

    final titleBlock = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        leading,
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            widget.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.rowSubtitle.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: palette.fg,
              height: 1.25,
            ),
          ),
        ),
      ],
    );

    final actionWidgets = [
      for (final action in widget.actions)
        _OutcomeActionButton(action: action, palette: palette),
    ];

    final content = LayoutBuilder(
      builder: (context, constraints) {
        final scaledFont = MediaQuery.textScalerOf(context).scale(13);
        final stackActions =
            actionWidgets.length >= 2 &&
            (constraints.maxWidth < 320 || scaledFont > 16);
        if (stackActions) {
          return DecoratedBox(
            decoration: BoxDecoration(
              color: palette.bg,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: palette.border, width: 1),
            ),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 8, 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  titleBlock,
                  const SizedBox(height: 2),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Wrap(
                      spacing: 4,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: actionWidgets,
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        // Keep the visual pill height at 40 pt while expanding the transparent
        // hit-testable container to 44 pt so every action meets D6 §2.3
        // (>= 44x44 pt) without shifting visual spacing.
        return Stack(
          children: [
            Positioned.fill(
              top: 2,
              bottom: 2,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.bg,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: palette.border, width: 1),
                ),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  12,
                  0,
                  actionWidgets.isEmpty ? 12 : 6,
                  0,
                ),
                child: Row(
                  children: [
                    Expanded(child: titleBlock),
                    if (actionWidgets.isNotEmpty) const SizedBox(width: 6),
                    for (var i = 0; i < actionWidgets.length; i++) ...[
                      if (i > 0) const SizedBox(width: 4),
                      actionWidgets[i],
                    ],
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );

    return Semantics(
      container: true,
      liveRegion: true,
      label: widget.title,
      child: Material(type: MaterialType.transparency, child: content),
    );
  }
}

class _OutcomeActionButton extends StatelessWidget {
  const _OutcomeActionButton({required this.action, required this.palette});

  final OutcomeStatusAction action;
  final _OutcomeSlotPalette palette;

  @override
  Widget build(BuildContext context) {
    final enabled = action.onPressed != null;
    final isPrimary = action.style == OutcomeStatusActionStyle.primary;
    final bg = isPrimary ? palette.primaryBg : palette.secondaryBg;
    final fg = isPrimary ? palette.primaryFg : palette.fg;

    final capsule = Container(
      constraints: const BoxConstraints(minHeight: 28),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: isPrimary
            ? null
            : Border.all(color: palette.secondaryBorder, width: 1),
      ),
      child: Text(
        action.label,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: AppText.meta.copyWith(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: fg,
          height: 1.15,
        ),
      ),
    );

    // Maintain a >= 44x44 pt accessible tap region (D6 §2.3) around the
    // compact 28 pt capsule while keeping disabled controls silently dimmed at
    // 0.36 (light) / 0.32 (dark) (D6 §2.4 / U16).
    final dark = Theme.of(context).brightness == Brightness.dark;
    final disabledOpacity = dark ? 0.32 : 0.36;
    final visual = enabled
        ? capsule
        : Opacity(opacity: disabledOpacity, child: capsule);
    final hitArea = ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
        child: Center(widthFactor: 1, heightFactor: 1, child: visual),
      ),
    );

    return Semantics(
      button: true,
      enabled: enabled,
      label: action.label,
      excludeSemantics: true,
      child: InkWell(
        key: action.key,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        onTap: action.onPressed,
        child: hitArea,
      ),
    );
  }
}
