import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../inbox/approval_sheet.dart';
import '../ui/approval_card.dart';
import '../ui/common.dart';
import '../ui/question_card.dart';
import 'approval_choices.dart';
import 'conversation_controller.dart';
import 'interaction_screen.dart' show answerElsewhereText, showQuestionSheet;
import 'request_presentation.dart';

/// Shared approval content and actions for the inbox and the conversation.
class ApprovalPrompt extends StatelessWidget {
  const ApprovalPrompt({
    super.key,
    required this.controller,
    required this.approval,
    required this.title,
    required this.subtitle,
    required this.onDecide,
    this.showRequest = false,
  });
  final ConversationController controller;
  final Approval approval;
  final String title, subtitle;
  final bool showRequest;
  final Future<void> Function(ApprovalChoice choice) onDecide;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final interaction = controller.approvalInteraction(approval);
    final choices = choicesForApproval(controller, approval);
    final once = choices.once;
    final state = approvalCardState(controller, approval, choices);
    final active =
        state == RequestCardState.pending &&
        controller.approvalCurrent(approval);
    void decide(ApprovalChoice choice) async {
      if (choice.needsConfirmation &&
          !await confirmBroadGrant(context, choice)) {
        return;
      }
      if (context.mounted) await onDecide(choice);
    }

    return ApprovalCard(
      approval: approval,
      agent: controller.session.agent,
      title: title,
      subtitle: interaction?.toolName ?? subtitle,
      supported: approvalRenderable(approval),
      showRequest: showRequest,
      unsupportedText: answerElsewhereText(s, controller),
      state: state,
      stateMessage: switch (state) {
        RequestCardState.pending when choices.requiresVerification =>
          s.approvalVerificationRequired,
        RequestCardState.readOnly =>
          answerElsewhereText(s, controller) ??
              (!approvalRenderable(approval)
                  ? s.unsupported
                  : choices.requiresVerification
                  ? s.approvalVerificationRequired
                  : choices.isEmpty &&
                        approval.decisionOptions.isNotEmpty &&
                        !controller.hasInteractionContract
                  ? s.extendedRequired
                  : s.approvalReadOnly),
        _ => null,
      },
      explanation: interactionSummary(interaction),
      operation: approvalFileChanges(approval).isEmpty
          ? interactionOperation(interaction)
          : null,
      workingDirectory: interaction?.cwd,
      risk: interactionRiskTag(context, interaction),
      decisions: [
        for (final deny in showRequest ? choices.deny : choices.deny.take(1))
          ApprovalDecision(
            approvalChoiceLabel(context, deny),
            ApprovalDecisionRole.deny,
            active && deny.available ? () => decide(deny) : null,
          ),
        if (once != null)
          ApprovalDecision(
            s.allowOnce,
            ApprovalDecisionRole.allow,
            active && once.available ? () => decide(once) : null,
          ),
        if (showRequest)
          for (final grant in choices.broader)
            ApprovalDecision(
              grant.label ?? approvalChoiceLabel(context, grant),
              ApprovalDecisionRole.allowBroad,
              active && grant.available ? () => decide(grant) : null,
            ),
      ],
      onCheck: state == RequestCardState.checking && !controller.acting
          ? () => perform(context, controller.verifyInteraction)
          : null,
      onMoreOptions: showRequest
          ? null
          : () async {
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

/// Shared inline question and detailed answer form. The selected decision is
/// tied to the snapshot the person saw, including when the sheet is open.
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
  final Future<void> Function(
    Map<String, List<String>> answers,
    InteractionDecision? decision,
  )
  onAnswer;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final state = questionCardState(controller, question);
    final interaction = controller.questionInteraction(question);
    final decision = controller.questionDecision(question);
    Future<void> showDetails() async {
      final answers = await showQuestionSheet(
        context,
        controller: controller,
        request: question,
        decision: decision,
      );
      if (answers != null && context.mounted) await onAnswer(answers, decision);
    }

    return QuestionCard(
      key: ValueKey((
        question.requestId,
        question.turnId,
        interaction?.binding.runtimeBootId,
        interaction?.binding.revision,
      )),
      request: question,
      agent: controller.session.agent,
      title: title,
      subtitle: subtitle,
      state: state,
      enabled:
          state == RequestCardState.pending &&
          controller.questionCurrent(question),
      supported: questionRenderable(question),
      unsupportedText: answerElsewhereText(s, controller),
      stateMessage: state == RequestCardState.readOnly
          ? answerElsewhereText(s, controller) ?? s.questionReadOnly
          : null,
      explanation: interactionSummary(interaction),
      risk: interactionRiskTag(context, interaction),
      onSubmit: (answers) => onAnswer(answers, decision),
      onCustomAnswer: state == RequestCardState.pending ? showDetails : null,
      onDetails:
          state == RequestCardState.readOnly ||
              state == RequestCardState.expired
          ? showDetails
          : null,
      onCheck: state == RequestCardState.checking && !controller.acting
          ? () => perform(context, controller.verifyInteraction)
          : null,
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
