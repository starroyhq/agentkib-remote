import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'agent_identity.dart';
import 'app_theme.dart';
import 'form_fields.dart';
import 'status_tag.dart';
import 'tokens.dart';

/// Whether a pending request can still be acted on from this device.
enum RequestCardState { pending, readOnly, expired, checking }

class RequestCardHeader extends StatelessWidget {
  const RequestCardHeader({
    super.key,
    required this.state,
    required this.awaitingLabel,
    this.statusLabel,
    this.agent,
    this.title,
    this.subtitle,
  });

  final RequestCardState state;
  final String awaitingLabel;
  final String? statusLabel, agent, title, subtitle;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final (status, label) = switch (state) {
      RequestCardState.pending => (AppStatus.waiting, awaitingLabel),
      RequestCardState.readOnly => (AppStatus.idle, s.readOnly),
      RequestCardState.expired => (AppStatus.idle, s.requestExpired),
      RequestCardState.checking => (AppStatus.verify, s.statusVerify),
    };
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          if (agent != null) ...[
            SizedBox.square(
              dimension: 32,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: colors.separator),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Center(
                  child: Semantics(
                    label: agentName(agent),
                    child: AgentMark(agent: agent),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null)
                  Text(
                    title!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.rowTitle.copyWith(color: colors.textPrimary),
                  ),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text(
                      subtitle!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.meta.copyWith(color: colors.textSecondary),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * .45),
            child: StatusTag(status, label: statusLabel ?? label),
          ),
        ],
      ),
    );
  }
}

class RequestCardNotice extends StatelessWidget {
  const RequestCardNotice({
    super.key,
    required this.state,
    this.message,
    this.onCheck,
  });

  final RequestCardState state;
  final String? message;
  final VoidCallback? onCheck;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    return switch (state) {
      RequestCardState.pending || RequestCardState.readOnly =>
        message == null
            ? const SizedBox.shrink()
            : Text(
                message!,
                style: AppText.rowSubtitle.copyWith(
                  color: AppColors.of(context).textSecondary,
                ),
              ),
      RequestCardState.expired => InlineNotice(
        key: const ValueKey('request-expired'),
        icon: Icons.schedule,
        text: message ?? s.staleRevision,
      ),
      RequestCardState.checking => Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          OutcomeBanner(message: message ?? s.pendingHint),
          if (onCheck != null)
            TextButton(
              key: const ValueKey('request-check'),
              onPressed: onCheck,
              child: Text(s.reconcile),
            ),
        ],
      ),
    };
  }
}

/// Amber-tinted footer bar inside a terminal-occupied approval or question card
/// (aligned with desktop PR #397 and U16/U68): terminal icon + takeover button
/// (dimmed when disabled; optional [reason] omitted under U68).
class TerminalHandoverBar extends StatelessWidget {
  const TerminalHandoverBar({
    super.key,
    this.reason,
    this.onHandover,
  });

  final String? reason;
  final VoidCallback? onHandover;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final enabled = onHandover != null;
    final icon = Icon(
      Icons.terminal,
      size: AppIconSize.tiny,
      color: colors.waiting.text,
    );
    final button = OutlinedButton(
      key: const ValueKey('card-terminal-handover'),
      onPressed: onHandover,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 38),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        backgroundColor: enabled ? colors.surface : Colors.transparent,
        foregroundColor: enabled ? colors.textPrimary : colors.textTertiary,
        side: BorderSide(
          color: enabled
              ? colors.waiting.main.withValues(alpha: 0.45)
              : colors.waiting.main.withValues(alpha: 0.25),
        ),
      ),
      child: Text(s.endTerminalAndTakeOver),
    );
    final text = reason?.trim();
    return DecoratedBox(
      key: const ValueKey('card-terminal-handover-bar'),
      decoration: BoxDecoration(
        color: colors.waiting.soft,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.waiting.main.withValues(alpha: 0.35)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: text == null || text.isEmpty
            ? Row(
                children: [
                  icon,
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: button,
                    ),
                  ),
                ],
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final label = Text(
                    text,
                    key: const ValueKey('card-terminal-handover-reason'),
                    style: AppText.meta.copyWith(
                      color: colors.waiting.text,
                    ),
                  );
                  final inline =
                      constraints.maxWidth >= 380 &&
                      MediaQuery.textScalerOf(context).scale(1) <= 1.2;
                  if (inline) {
                    return Row(
                      children: [
                        icon,
                        const SizedBox(width: 8),
                        Expanded(child: label),
                        const SizedBox(width: 10),
                        button,
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: icon,
                          ),
                          const SizedBox(width: 8),
                          Expanded(child: label),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: button,
                      ),
                    ],
                  );
                },
              ),
      ),
    );
  }
}
