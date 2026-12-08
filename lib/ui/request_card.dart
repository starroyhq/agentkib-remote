import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'agent_identity.dart';
import 'app_theme.dart';
import 'form_fields.dart';
import 'status_tag.dart';
import 'tokens.dart';

/// Whether a pending request can still be acted on from this device.
enum RequestCardState {
  pending,
  readOnly,
  expired,
  handledElsewhere,
  notDelivered,
  checking,
}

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
    final (status, label, tagKey) = switch (state) {
      RequestCardState.pending || RequestCardState.notDelivered => (
        AppStatus.waiting,
        awaitingLabel,
        null,
      ),
      RequestCardState.readOnly => (AppStatus.idle, s.readOnly, null),
      RequestCardState.expired => (
        AppStatus.idle,
        s.requestExpired,
        const ValueKey('request-expired'),
      ),
      RequestCardState.handledElsewhere => (
        AppStatus.idle,
        s.questionHandledElsewhere,
        const ValueKey('request-handled-elsewhere'),
      ),
      RequestCardState.checking => (AppStatus.verify, s.statusVerify, null),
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
            child: StatusTag(
              status,
              key: tagKey,
              label: statusLabel ?? label,
            ),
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
      RequestCardState.pending ||
      RequestCardState.readOnly ||
      RequestCardState.notDelivered =>
        message == null
            ? const SizedBox.shrink()
            : Text(
                message!,
                style: AppText.rowSubtitle.copyWith(
                  color: AppColors.of(context).textSecondary,
                ),
              ),
      RequestCardState.expired || RequestCardState.handledElsewhere =>
        message == null
            ? const SizedBox.shrink()
            : InlineNotice(icon: Icons.schedule, text: message!),
      RequestCardState.checking => OutcomeBanner(
        message: message ?? s.statusChecking,
      ),
    };
  }
}

/// Amber-tinted footer bar inside a terminal-occupied approval or question card
/// (aligned with desktop PR #397 and U16/U68): terminal icon + takeover button
/// (dimmed when disabled).
class TerminalHandoverBar extends StatelessWidget {
  const TerminalHandoverBar({
    super.key,
    this.onHandover,
  });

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
    return DecoratedBox(
      key: const ValueKey('card-terminal-handover-bar'),
      decoration: BoxDecoration(
        color: colors.waiting.soft,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.waiting.main.withValues(alpha: 0.35)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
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
        ),
      ),
    );
  }
}
