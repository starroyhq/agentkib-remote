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

/// Footer inside a terminal-occupied approval or question card offering direct
/// takeover from the terminal, or a U16-disabled button with one objective
/// reason when takeover is unavailable.
class TerminalHandoverBar extends StatelessWidget {
  const TerminalHandoverBar({
    super.key,
    required this.reason,
    required this.onHandover,
  });

  final String reason;
  final VoidCallback? onHandover;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 1, color: colors.separator),
        const SizedBox(height: 10),
        Text(
          reason,
          key: const ValueKey('card-terminal-handover-reason'),
          style: AppText.meta.copyWith(
            height: 1.45,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: OutlinedButton(
            key: const ValueKey('card-terminal-handover'),
            onPressed: onHandover,
            child: Text(s.endTerminalAndTakeOver),
          ),
        ),
      ],
    );
  }
}
