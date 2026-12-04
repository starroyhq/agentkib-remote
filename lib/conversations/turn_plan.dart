import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/activity_indicator.dart';
import '../ui/app_theme.dart';
import '../ui/group.dart';
import '../ui/sheets.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';

TurnPlanProgress? turnPlanFor(ConversationController controller) {
  final live = controller.live;
  if (!controller.valid ||
      controller.connectionRestoring ||
      live == null ||
      live.sessionId != controller.session.id) {
    return null;
  }
  return TurnPlanProgress.fromLive(
    controller.capabilities,
    live,
    historyTurnId: controller.items.lastOrNull?.turnId,
  );
}

/// Shown inline on the trailing side of the status strip only when the current
/// turn reports a live plan.
String? _planTurn(ConversationController controller) =>
    controller.live?.turnId ??
    controller.live?.completedTurnId ??
    controller.items.lastOrNull?.turnId;

class TurnPlanButton extends StatelessWidget {
  const TurnPlanButton({super.key, required this.controller, this.plan});
  final ConversationController controller;
  final TurnPlanProgress? plan;

  @override
  Widget build(BuildContext context) {
    final plan = this.plan;
    if (plan == null) return const SizedBox.shrink();
    final s = context.strings;
    final colors = AppColors.of(context);
    final label = plan.truncated
        ? s.planChip
        : s.turnPlanProgress(plan.completed, plan.steps.length);
    void open() => _showPlan(context, controller);
    return Semantics(
      key: const ValueKey('turn-plan-progress'),
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: open,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: open,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: Padding(
            padding: const EdgeInsets.only(left: 8, top: 8, bottom: 8),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _showPlan(
  BuildContext context,
  ConversationController controller,
) async {
  if (turnPlanFor(controller) == null) return;
  final turnId = _planTurn(controller);
  final s = context.strings;
  await showAppSheet<void>(
    context,
    title: s.planChip,
    builder: (_) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final plan = _planTurn(controller) == turnId
            ? turnPlanFor(controller)
            : null;
        return AppSheetPage(
          title: s.planChip,
          actions: [
            LiquidGlassAction(
              id: 'turn-plan-close',
              label: s.close,
              onPressed: () => Navigator.pop(context),
            ),
          ],
          children: [if (plan != null) _PlanChecklist(plan: plan)],
        );
      },
    ),
  );
}

class _PlanChecklist extends StatelessWidget {
  const _PlanChecklist({required this.plan});
  final TurnPlanProgress plan;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final completed = s.turnPlanCompleted(plan.completed, plan.steps.length);
    return Column(
      key: const ValueKey('turn-plan-checklist'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (plan.truncated)
          Text(s.truncated, style: AppText.rowSubtitle)
        else ...[
          Text(completed, style: AppText.rowTitle),
          const SizedBox(height: 10),
          AppProgressView(
            progress: (plan.completed / plan.steps.length).clamp(0.0, 1.0),
            height: 6,
            semanticLabel: completed,
            color: colors.running.main,
          ),
        ],
        const SizedBox(height: 14),
        AppGroup(
          separatorIndent: 44,
          children: [
            for (final step in plan.steps)
              _PlanStepRow(step: step, current: step.id == plan.currentStepId),
          ],
        ),
      ],
    );
  }
}

class _PlanStepRow extends StatelessWidget {
  const _PlanStepRow({required this.step, required this.current});
  final TurnPlanStep step;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final (icon, tone, label) = switch (step.status) {
      TurnPlanStatus.completed => (
        Icons.check_circle_outline,
        StatusTone.completed,
        s.completed,
      ),
      TurnPlanStatus.inProgress => (
        Icons.timelapse,
        StatusTone.running,
        s.inProgress,
      ),
      TurnPlanStatus.pending => (
        Icons.radio_button_unchecked,
        StatusTone.neutral,
        s.pending,
      ),
    };
    return Semantics(
      label: '${step.text}, $label',
      selected: current ? true : null,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            if (step.status == TurnPlanStatus.inProgress)
              SizedBox(
                width: AppIconSize.small,
                child: Center(child: StatusMark(tone, size: 12)),
              )
            else
              Icon(
                icon,
                size: AppIconSize.small,
                color: colors.status(tone).main,
              ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    step.text,
                    style: AppText.rowTitle.copyWith(
                      color: colors.textPrimary,
                      fontWeight: current ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  if (current || step.status == TurnPlanStatus.inProgress)
                    Text(
                      label,
                      style: AppText.meta.copyWith(
                        color: colors.status(tone).text,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
