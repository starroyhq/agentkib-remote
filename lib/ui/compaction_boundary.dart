import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'tokens.dart';

/// Minimal horizontal dashed divider for a `compaction-boundary` timeline
/// event, matching desktop P0-6: centered compact pill showing
/// "已压缩上下文 · HH:MM（自动）" / "（手动）" (omitting the trigger when
/// `unknown` or absent).
class CompactionBoundaryDivider extends StatelessWidget {
  const CompactionBoundaryDivider({super.key, required this.item});

  final ConversationItem item;

  static String formatLabel(AppLocalizations s, ConversationItem item) {
    final time = item.timestamp == null ? null : _clockTime(item.timestamp!);
    final base = time == null
        ? s.compactionBoundaryLabel
        : '${s.compactionBoundaryLabel} · $time';
    final trigger = switch (item.compactionTrigger) {
      'auto' => s.compactionTriggerAuto,
      'manual' => s.compactionTriggerManual,
      _ => null,
    };
    return trigger == null
        ? base
        : s.compactionBoundaryWithTrigger(base, trigger);
  }

  static String _clockTime(DateTime timestamp) {
    final local = timestamp.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final label = formatLabel(s, item);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Semantics(
        key: ValueKey('compaction-boundary:${item.id}'),
        container: true,
        label: label,
        excludeSemantics: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxPillWidth = constraints.maxWidth.isFinite
                ? (constraints.maxWidth * 0.84).clamp(160.0, 420.0)
                : 320.0;
            return Row(
              children: [
                Expanded(child: _DashedRule(color: colors.separator)),
                const SizedBox(width: 10),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxPillWidth),
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: colors.surface,
                      shape: StadiumBorder(
                        side: BorderSide(color: colors.separator),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.swap_horiz,
                            size: 14,
                            color: colors.textTertiary,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: AppText.meta.copyWith(
                                color: colors.textSecondary,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(child: _DashedRule(color: colors.separator)),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DashedRule extends StatelessWidget {
  const _DashedRule({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 1,
    child: CustomPaint(painter: _DashedRulePainter(color)),
  );
}

class _DashedRulePainter extends CustomPainter {
  const _DashedRulePainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    const dash = 4.0;
    const gap = 3.0;
    final y = size.height / 2;
    var x = 0.0;
    while (x < size.width) {
      final end = (x + dash).clamp(0.0, size.width);
      canvas.drawLine(Offset(x, y), Offset(end, y), paint);
      x += dash + gap;
    }
  }

  @override
  bool shouldRepaint(_DashedRulePainter oldDelegate) =>
      oldDelegate.color != color;
}
