import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../conversations/approval_choices.dart';
import '../conversations/conversation_controller.dart';
import '../conversations/interaction_screen.dart' show showQuestionSheet;
import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/approval_card.dart';
import '../ui/common.dart';
import '../ui/question_card.dart';
import '../ui/tokens.dart';
import '../ui/verify_card.dart';
import 'approval_sheet.dart';
import 'inbox_controller.dart';

/// "Needs you": the approvals and questions of the followed conversations,
/// decisions the computer just accepted, and operations to verify.
class InboxItems extends StatelessWidget {
  const InboxItems({super.key, required this.inbox});
  final InboxController inbox;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final cards = <Widget>[];
    final done = inbox.done;
    for (final entry in done.entries) {
      cards.add(
        _DoneCard(key: ValueKey(('done', entry.key)), done: entry.value),
      );
    }
    for (final controller in inbox.sessions) {
      final live = controller.live;
      if (live == null) {
        if (controller.error != null && !controller.loading) {
          cards.add(
            _FailedCard(
              key: ValueKey(('failed', controller.session.id)),
              controller: controller,
            ),
          );
        }
        continue;
      }
      for (final approval in live.approvals) {
        if (done.containsKey((controller.session.id, approval.requestId))) {
          continue;
        }
        cards.add(
          _ApprovalItem(
            key: ValueKey((controller.session.id, approval.requestId)),
            inbox: inbox,
            controller: controller,
            approval: approval,
          ),
        );
      }
      for (final question in live.questions) {
        if (done.containsKey((controller.session.id, question.requestId))) {
          continue;
        }
        cards.add(
          _QuestionItem(
            key: ValueKey((controller.session.id, question.requestId)),
            inbox: inbox,
            controller: controller,
            question: question,
          ),
        );
      }
    }
    if (inbox.host.pending.isNotEmpty) {
      cards.add(
        VerifyCard(
          key: const ValueKey('inbox-verify'),
          onVerify: () => perform(context, inbox.verify),
        ),
      );
    }
    if (cards.isEmpty && inbox.overflow == 0) return const SizedBox.shrink();
    final count = inbox.count;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 10),
          child: Semantics(
            header: true,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: s('needsYou')),
                  if (count > 0)
                    TextSpan(
                      text: '  $count',
                      style: TextStyle(color: colors.textTertiary),
                    ),
                ],
              ),
              style: AppText.sectionTitle.copyWith(color: colors.textPrimary),
            ),
          ),
        ),
        for (final card in cards)
          Padding(padding: const EdgeInsets.only(bottom: 12), child: card),
        if (inbox.overflow > 0)
          Text(
            s('inboxOverflow').replaceAll('{n}', '${inbox.overflow}'),
            key: const ValueKey('inbox-overflow'),
            style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
          ),
      ],
    );
  }
}

String _title(ConversationController controller) =>
    controller.session.title.isEmpty
    ? controller.session.id
    : controller.session.title;

String _subtitle(BuildContext context, ConversationController c, String kind) {
  final time = c.session.updatedAt;
  return time == null
      ? kind
      : '$kind · ${displayTime(context, time.toIso8601String())}';
}

/// An approval on the inbox: the refusal and the one-time grant, with the
/// details and broader grants in the approval sheet.
class _ApprovalItem extends StatelessWidget {
  const _ApprovalItem({
    super.key,
    required this.inbox,
    required this.controller,
    required this.approval,
  });
  final InboxController inbox;
  final ConversationController controller;
  final Approval approval;

  Future<void> _send(BuildContext context, ApprovalChoice choice) =>
      perform(context, () => inbox.approve(controller, approval, choice));

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final current = controller.approvalCurrent(approval);
    final choices = ApprovalChoices.of(
      approval,
      extended: controller.host.access?.device?.extendedApproval == true,
    );
    final deny = choices.deny.firstOrNull, once = choices.once;
    return ApprovalCard(
      approval: approval,
      agent: controller.session.agent,
      title: _title(controller),
      subtitle: _subtitle(
        context,
        controller,
        approval.toolName ?? approval.method,
      ),
      supported: approvalRenderable(approval),
      decisions: [
        if (deny != null)
          ApprovalDecision(
            approvalChoiceLabel(context, deny),
            ApprovalDecisionRole.deny,
            current ? () => _send(context, deny) : null,
          ),
        if (once != null)
          ApprovalDecision(
            s('allowOnce'),
            ApprovalDecisionRole.allow,
            current ? () => _send(context, once) : null,
          ),
      ],
      onMoreOptions: () async {
        final choice = await showApprovalSheet(
          context,
          controller: controller,
          approval: approval,
        );
        if (choice != null && context.mounted) await _send(context, choice);
      },
    );
  }
}

class _QuestionItem extends StatelessWidget {
  const _QuestionItem({
    super.key,
    required this.inbox,
    required this.controller,
    required this.question,
  });
  final InboxController inbox;
  final ConversationController controller;
  final UserQuestionRequest question;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final current = controller.questionCurrent(question);
    Future<void> send(Map<String, List<String>> answers) =>
        perform(context, () => inbox.answer(controller, question, answers));
    return QuestionCard(
      request: question,
      agent: controller.session.agent,
      title: _title(controller),
      subtitle: _subtitle(context, controller, s('questionKind')),
      enabled: current,
      supported: questionRenderable(question),
      onSubmit: send,
      onCustomAnswer: !current
          ? null
          : () async {
              final answers = await showQuestionSheet(
                context,
                controller: controller,
                request: question,
              );
              if (answers != null && context.mounted) await send(answers);
            },
    );
  }
}

/// A decision the computer has accepted, shown briefly before it leaves.
class _DoneCard extends StatelessWidget {
  const _DoneCard({super.key, required this.done});
  final InboxDone done;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final status = done.outcome == InboxOutcome.denied
        ? colors.neutral
        : colors.completed;
    final title = switch (done.outcome) {
      InboxOutcome.allowed => s('doneAllowed'),
      InboxOutcome.denied => s('doneDenied'),
      InboxOutcome.answered => s('doneAnswered'),
    };
    final scope = switch (done.scope) {
      'session' => s('scopeSession'),
      'persistent' => s('scopePersistent'),
      _ => null,
    };
    final session = done.session.title.isEmpty
        ? done.session.id
        : done.session.title;
    return Semantics(
      liveRegion: true,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 32,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: status.soft,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    done.outcome == InboxOutcome.denied
                        ? Icons.block
                        : Icons.check,
                    size: 18,
                    color: status.main,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: AppText.rowTitle.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      scope == null ? session : '$session · $scope',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.meta.copyWith(color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                s('leavingSoon'),
                style: AppText.meta.copyWith(color: colors.textTertiary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FailedCard extends StatelessWidget {
  const _FailedCard({super.key, required this.controller});
  final ConversationController controller;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _title(controller),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.rowTitle.copyWith(color: colors.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s('inboxLoadFailed'),
                    style: AppText.meta.copyWith(color: colors.textSecondary),
                  ),
                ],
              ),
            ),
            OutlinedButton(
              onPressed: controller.valid ? controller.initialize : null,
              child: Text(s('refresh')),
            ),
          ],
        ),
      ),
    );
  }
}
