import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../inbox/approval_sheet.dart';
import '../ui/approval_card.dart';
import '../ui/question_card.dart';
import '../ui/request_card.dart';
import 'approval_choices.dart';
import 'conversation_controller.dart';
import 'conversation_controls.dart';
import 'interaction_screen.dart' show showQuestionSheet;
import 'request_presentation.dart';

/// Shared approval content and actions for the inbox and the conversation.
class ApprovalPrompt extends StatelessWidget {
  const ApprovalPrompt({
    super.key,
    required this.controller,
    required this.approval,
    required this.onDecide,
    this.title,
    this.subtitle,
    this.showRequest = false,
    this.checkAutomatically = false,
  });
  final ConversationController controller;
  final Approval approval;
  final String? title, subtitle;
  final bool showRequest, checkAutomatically;
  final Future<void> Function(ApprovalChoice choice) onDecide;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final interaction = controller.approvalInteraction(approval);
    final choices = choicesForApproval(controller, approval);
    final once = choices.once;
    final state = approvalCardState(controller, approval, choices);
    final active =
        (state == RequestCardState.pending ||
            state == RequestCardState.notDelivered) &&
        controller.approvalCurrent(approval);
    final terminalOccupied =
        isTerminalClaudeSession(controller) &&
        (state == RequestCardState.readOnly ||
            !controller.approvalSupported(approval) &&
                state == RequestCardState.pending);
    final handover = terminalOccupied
        ? terminalHandoverAvailability(controller)
        : null;
    void decide(ApprovalChoice choice) async {
      if (choice.broad && !await confirmBroadGrant(context, choice)) {
        return;
      }
      if (context.mounted) await onDecide(choice);
    }

    final unconfirmed =
        state == RequestCardState.checking &&
        controller.approvalUnconfirmed(approval);
    return ApprovalCard(
      approval: approval,
      agent: controller.session.agent,
      title: title,
      subtitle: subtitle,
      statusLabel: terminalOccupied
          ? s.terminalOccupied
          : state == RequestCardState.checking
          ? (unconfirmed ? s.outcomeUnconfirmed : s.statusChecking)
          : null,
      supported: !terminalOccupied && controller.approvalSupported(approval),
      showRequest: showRequest,
      state: state,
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
            once.interactionDecision?.label ?? s.allowOnce,
            ApprovalDecisionRole.allow,
            active && once.available ? () => decide(once) : null,
          ),
        if (showRequest)
          for (final grant in [...choices.broader, ...choices.native])
            ApprovalDecision(
              grant.label ?? approvalChoiceLabel(context, grant),
              grant.role,
              active && grant.available ? () => decide(grant) : null,
            ),
      ],
      stateMessage: state == RequestCardState.checking
          ? (unconfirmed ? s.outcomeUnconfirmed : s.statusChecking)
          : null,
      onCheck: null,
      onMoreOptions: showRequest || state == RequestCardState.checking
          ? null
          : () async {
              final choice = await showApprovalSheet(
                context,
                controller: controller,
                approval: approval,
              );
              if (choice != null && context.mounted) await onDecide(choice);
            },
      footer: handover == null
          ? null
          : TerminalHandoverBar(
              onHandover: handover.canHandover
                  ? () => confirmAndHandoverTerminal(
                      context,
                      controller,
                      title: s.endTerminalAndTakeOver,
                    )
                  : null,
            ),
    );
  }
}

/// Whether [question] is a read-only observed `AskUserQuestion` emitted while
/// Claude Code is running in the computer's terminal.
bool isObservedTerminalQuestion(
  LiveState? live,
  UserQuestionRequest question,
) =>
    live?.isTerminalClaude == true &&
    !question.supported &&
    questionContentUsable(question);

/// Whether [items] already record an answered or closed questionnaire for
/// [question], so a read-only terminal observation does not linger in the dock.
bool isObservedQuestionRecordedInHistory(
  List<ConversationItem> items,
  UserQuestionRequest question,
) {
  final requestId = question.requestId.toString();
  return items.any(
    (event) =>
        event.id == requestId &&
        (event.turnId == null || event.turnId == question.turnId) &&
        (event.questionnaire?.status == 'answered' ||
            event.questionnaire?.status == 'closed'),
  );
}

/// Pending live approvals that still await a decision (excludes resolved,
/// dismissed, expired, and handled-elsewhere terminal requests).
List<Approval> activeLiveApprovals(ConversationController controller) {
  final live = controller.live;
  if (live == null) return const [];
  return [
    for (final approval in live.approvals)
      if (!controller.approvalResolved(approval) &&
          !controller.approvalDismissed(approval) &&
          !controller.approvalExpired(approval) &&
          !controller.approvalHandledElsewhere(approval))
        approval,
  ];
}

/// Pending live questions that still await an answer (excludes resolved,
/// dismissed, expired, handled-elsewhere terminal requests, and observed
/// terminal questions already recorded in history).
List<UserQuestionRequest> activeLiveQuestions(
  ConversationController controller,
) {
  final live = controller.live;
  if (live == null) return const [];
  return [
    for (final question in live.questions)
      if (!controller.questionResolved(question) &&
          !controller.questionDismissed(question) &&
          !controller.questionExpired(question) &&
          !controller.questionHandledElsewhere(question) &&
          !(isObservedTerminalQuestion(live, question) &&
              isObservedQuestionRecordedInHistory(controller.items, question)))
        question,
  ];
}

/// Historical `pending` questionnaire event IDs currently owned by the live
/// interaction dock (including 5s retained terminal cards), so the same
/// question is not shown twice.
Set<String> dockedPendingQuestionIds(ConversationController controller) {
  final live = controller.live;
  final items = controller.items;
  final questions = [
    ...activeLiveQuestions(controller),
    ...controller.retainedTerminalQuestions,
  ];
  if (live == null || questions.isEmpty || items.isEmpty) return const {};
  final docked = <String>{};
  for (final request in questions) {
    final observed = isObservedTerminalQuestion(live, request);
    if (!request.supported && !observed) continue;
    final requestId = request.requestId.toString();
    ConversationItem? exact;
    for (final event in items) {
      if (event.id == requestId &&
          (event.turnId == null || event.turnId == request.turnId) &&
          event.questionnaire != null) {
        exact = event;
        break;
      }
    }
    if (exact != null) {
      if (exact.questionnaire!.status == 'pending') docked.add(exact.id);
      continue;
    }
    if (!request.supported) continue;
    for (var i = items.length - 1; i >= 0; i--) {
      final event = items[i];
      final questionnaire = event.questionnaire;
      if (questionnaire != null &&
          questionnaire.status == 'pending' &&
          (event.turnId == null || event.turnId == request.turnId) &&
          request.questions.length == questionnaire.questions.length &&
          List.generate(
            request.questions.length,
            (index) =>
                request.questions[index].question ==
                questionnaire.questions[index].question,
          ).every((matched) => matched)) {
        docked.add(event.id);
        break;
      }
    }
  }
  return docked;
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
    this.checkAutomatically = false,
  });
  final ConversationController controller;
  final UserQuestionRequest question;
  final String title, subtitle;
  final bool checkAutomatically;
  final Future<void> Function(
    Map<String, List<String>> answers,
    InteractionDecision? decision, {
    Map<String, String>? answerNotes,
  })
  onAnswer;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final state = questionCardState(controller, question);
    // Terminal ownership and answerability are independent states (desktop #427):
    // if the host later marks a terminal question answerable, the card works
    // interactively without changing its layout or gating.
    final terminalOwned = isTerminalClaudeSession(controller);
    final answerable = questionContentUsable(question);
    final observed = isObservedTerminalQuestion(controller.live, question);
    final viewable =
        answerable ||
        ((terminalOwned || state == RequestCardState.readOnly) && observed);
    final canAnswerNow =
        (state == RequestCardState.pending ||
            state == RequestCardState.notDelivered) &&
        controller.questionCurrent(question) &&
        answerable;
    final allowAnswerNotes = canAnswerNow && controller.supportsAnswerNotes;
    final showTerminalHandover = terminalOwned && !canAnswerNow;
    final handover = showTerminalHandover
        ? terminalHandoverAvailability(controller)
        : null;
    final footer = handover == null
        ? null
        : TerminalHandoverBar(
            onHandover: handover.canHandover
                ? () => confirmAndHandoverTerminal(
                    context,
                    controller,
                    title: s.endTerminalAndTakeOver,
                  )
                : null,
          );
    final interaction = controller.questionInteraction(question);
    final decision = controller.questionDecision(question);
    Future<void> showDetails() async {
      final result = await showQuestionSheet(
        context,
        controller: controller,
        request: question,
        decision: decision,
      );
      if (result != null && context.mounted) {
        await onAnswer(
          result.answers,
          decision,
          answerNotes: result.answerNotes,
        );
      }
    }

    final unconfirmed =
        state == RequestCardState.checking &&
        controller.questionUnconfirmed(question);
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
      statusLabel: terminalOwned
          ? s.terminalOccupied
          : state == RequestCardState.checking
          ? (unconfirmed ? s.outcomeUnconfirmed : s.statusChecking)
          : null,
      state: state,
      enabled: canAnswerNow,
      supported: answerable,
      viewable: viewable,
      terminalOwned: terminalOwned,
      allowAnswerNotes: allowAnswerNotes,
      explanation: interactionSummary(interaction),
      risk: interactionRiskTag(context, interaction),
      onSubmitWithNotes: (answers, answerNotes) =>
          onAnswer(answers, decision, answerNotes: answerNotes),
      onSelectionChanged: () => controller.clearQuestionNotDelivered(question),
      onCustomAnswer: canAnswerNow ? showDetails : null,
      onDetails:
          !terminalOwned &&
              (state == RequestCardState.readOnly ||
                  state == RequestCardState.expired ||
                  state == RequestCardState.handledElsewhere)
          ? showDetails
          : null,
      stateMessage: state == RequestCardState.checking
          ? (unconfirmed ? s.outcomeUnconfirmed : s.statusChecking)
          : null,
      onCheck: null,
      footer: footer,
    );
  }
}
