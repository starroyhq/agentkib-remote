import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../inbox/approval_sheet.dart';
import '../ui/approval_card.dart';
import '../ui/question_card.dart';
import 'approval_choices.dart';
import 'conversation_controller.dart';
import 'interaction_screen.dart' show answerElsewhereText, showQuestionSheet;

/// An approval as a card with the refusal and the one-time grant. "More
/// options" opens the approval sheet with the full request and broader
/// grants, which are confirmed there. [onDecide] sends the choice through
/// the conversation's control path; the inbox and the conversation page
/// each pass their own.
class ApprovalPrompt extends StatelessWidget {
  const ApprovalPrompt({
    super.key,
    required this.controller,
    required this.approval,
    required this.title,
    required this.subtitle,
    required this.onDecide,
  });
  final ConversationController controller;
  final Approval approval;
  final String title, subtitle;
  final Future<void> Function(ApprovalChoice choice) onDecide;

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
      title: title,
      subtitle: subtitle,
      supported: approvalRenderable(approval),
      unsupportedText: answerElsewhereText(s, controller),
      decisions: [
        if (deny != null)
          ApprovalDecision(
            approvalChoiceLabel(context, deny),
            ApprovalDecisionRole.deny,
            current ? () => onDecide(deny) : null,
          ),
        if (once != null)
          ApprovalDecision(
            s.allowOnce,
            ApprovalDecisionRole.allow,
            current ? () => onDecide(once) : null,
          ),
      ],
      onMoreOptions: () async {
        final choice = await showApprovalSheet(
          context,
          controller: controller,
          approval: approval,
        );
        if (choice != null && context.mounted) await onDecide(choice);
      },
    );
  }
}

/// A question as a card: choices answer in place, and a custom answer
/// opens the full answer sheet. [onAnswer] sends the answers.
class QuestionPrompt extends StatelessWidget {
  const QuestionPrompt({
    super.key,
    required this.controller,
    required this.question,
    required this.title,
    required this.subtitle,
    required this.onAnswer,
  });
  final ConversationController controller;
  final UserQuestionRequest question;
  final String title, subtitle;
  final Future<void> Function(Map<String, List<String>> answers) onAnswer;

  @override
  Widget build(BuildContext context) {
    final current = controller.questionCurrent(question);
    return QuestionCard(
      request: question,
      agent: controller.session.agent,
      title: title,
      subtitle: subtitle,
      enabled: current,
      supported: questionRenderable(question),
      unsupportedText: answerElsewhereText(context.strings, controller),
      onSubmit: onAnswer,
      onCustomAnswer: !current
          ? null
          : () async {
              final answers = await showQuestionSheet(
                context,
                controller: controller,
                request: question,
              );
              if (answers != null && context.mounted) await onAnswer(answers);
            },
    );
  }
}

/// What an approval asks for, as the title of its card in a conversation.
String approvalRequestTitle(AppLocalizations s, Approval approval) =>
    switch (approval.method) {
      'item/commandExecution/requestApproval' => s.requestCommand,
      'item/fileChange/requestApproval' => s.requestFileChange,
      _ => s.requestTool,
    };
