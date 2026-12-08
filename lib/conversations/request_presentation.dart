import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/approval_card.dart';
import 'approval_choices.dart';
import 'conversation_controller.dart';

ApprovalChoices choicesForApproval(
  ConversationController c,
  Approval request,
) => ApprovalChoices.of(
  request,
  extended: c.host.access?.device?.extendedApproval == true,
  interaction: c.approvalInteraction(request),
  authoritative: c.hasInteractionContract,
);

RequestCardState approvalCardState(
  ConversationController c,
  Approval request,
  ApprovalChoices choices,
) {
  if (c.approvalChecking(request)) return RequestCardState.checking;
  if (c.approvalHandledElsewhere(request)) {
    return RequestCardState.handledElsewhere;
  }
  if (c.approvalExpired(request) ||
      c.approvalResolved(request) ||
      c.valid && c.live != null && !c.approvalPending(request)) {
    return RequestCardState.expired;
  }
  if (c.approvalOffered(request) && choices.canDecide) {
    return c.approvalNotDelivered(request)
        ? RequestCardState.notDelivered
        : RequestCardState.pending;
  }
  return RequestCardState.readOnly;
}

RequestCardState questionCardState(
  ConversationController c,
  UserQuestionRequest request,
) {
  if (c.questionChecking(request)) return RequestCardState.checking;
  if (c.questionHandledElsewhere(request)) {
    return RequestCardState.handledElsewhere;
  }
  if (c.questionExpired(request) ||
      c.questionResolved(request) ||
      c.valid && c.live != null && !c.questionPending(request)) {
    return RequestCardState.expired;
  }
  if (c.questionOffered(request)) {
    return c.questionNotDelivered(request)
        ? RequestCardState.notDelivered
        : RequestCardState.pending;
  }
  return RequestCardState.readOnly;
}

String? interactionSummary(PendingInteraction? interaction) {
  final summary = interaction?.summary;
  return summary == null || summary.trim().isEmpty ? null : '“$summary”';
}

String? interactionOperation(PendingInteraction? interaction) {
  final command = interaction?.command;
  if (command is String && command.isNotEmpty) return command;
  if (command is List && command.isNotEmpty) return jsonEncode(command);
  if (interaction?.parameters case final parameters?) {
    return const JsonEncoder.withIndent('  ').convert(parameters);
  }
  return null;
}

String? interactionRiskLabel(AppLocalizations s, PendingInteraction? request) =>
    switch (request?.risk?.level) {
      InteractionRiskLevel.high => s.riskHigh,
      InteractionRiskLevel.fileModification => s.riskFileModification,
      InteractionRiskLevel.low => s.riskLow,
      null => null,
    };

String? interactionRiskReason(
  AppLocalizations s,
  PendingInteraction? request,
) => switch (request?.risk?.reason) {
  'deletion' => s.riskDeletion,
  'network' => s.riskNetwork,
  'dependency-install' => s.riskDependencyInstall,
  'outside-workspace' => s.riskOutsideWorkspace,
  'git-push' => s.riskGitPush,
  'unknown-operation' => s.riskUnknownOperation,
  'unknown-workspace' => s.riskUnknownWorkspace,
  'workspace-write' => s.riskWorkspaceWrite,
  'read-only' => s.riskReadOnly,
  'test' => s.riskTest,
  'static-check' => s.riskStaticCheck,
  'question' => s.riskQuestion,
  _ => null,
};

Widget? interactionRiskTag(BuildContext context, PendingInteraction? request) {
  final s = context.strings;
  final label = interactionRiskLabel(s, request);
  if (label == null) return null;
  final tag = ApprovalRiskTag(
    label: label,
    highRisk: request?.risk?.level == InteractionRiskLevel.high,
  );
  final reason = interactionRiskReason(s, request);
  return reason == null ? tag : Tooltip(message: reason, child: tag);
}
