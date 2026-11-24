import 'package:agentkib_client/agentkib_client.dart';

import '../ui/approval_card.dart';

export '../ui/approval_file_changes.dart'
    show ApprovalFileChange, approvalFileChanges;

/// One decision the app can send for an approval: a native decision option
/// (with its scope) or one of the approval's available decision strings.
class ApprovalChoice {
  const ApprovalChoice._({
    required this.id,
    required this.label,
    required this.role,
    this.scope,
    this.decision,
    this.nativeDecision,
    this.interactionDecision,
    this.requiresVerification = false,
    this.canUseInteraction = true,
  });

  final String id;

  /// The computer's label, or null when the app supplies one.
  final String? label;
  final ApprovalDecisionRole role;

  /// `once`, `session`, `persistent` or another value from the computer;
  /// null for a plain decision string.
  final String? scope;
  final String? decision;
  final Object? nativeDecision;
  final InteractionDecision? interactionDecision;

  final bool requiresVerification, canUseInteraction;
  bool get available =>
      canUseInteraction &&
      !requiresVerification &&
      (interactionDecision?.available ?? true);

  /// A grant beyond this one request, which needs a separate confirmation.
  bool get broad => role == ApprovalDecisionRole.allowBroad;
  bool get needsConfirmation =>
      broad ||
      interactionDecision?.verification == InteractionVerification.confirmation;

  /// A refusal of this request and nothing more, which the app may label
  /// itself. Other refusals, such as one that also stops the turn, keep the
  /// computer's label.
  bool get plainDeny {
    if (role != ApprovalDecisionRole.deny) return false;
    if (interactionDecision != null) {
      return interactionDecision?.kind == InteractionDecisionKind.deny;
    }
    final native = nativeDecision;
    final name =
        decision ??
        (native is String
            ? native
            : native is Map && native.length == 1
            ? native.keys.single
            : null);
    return const {'decline', 'deny', 'reject', 'reject_once'}.contains(name);
  }
}

/// The decisions of [approval] that the app may send, grouped by what they
/// do. Native options need the computer's extended approval grant; without
/// it an approval that only offers native options cannot be decided here.
class ApprovalChoices {
  ApprovalChoices._(this.once, this.broader, this.deny);

  factory ApprovalChoices.of(
    Approval approval, {
    required bool extended,
    PendingInteraction? interaction,
    bool authoritative = false,
  }) {
    final all = <ApprovalChoice>[];
    if (interaction != null || authoritative) {
      for (final decision
          in interaction?.decisions ?? const <InteractionDecision>[]) {
        if (decision.kind == InteractionDecisionKind.answer) continue;
        final scope = decision.scope;
        if (!extended &&
            (scope != InteractionScope.once ||
                decision.verification ==
                    InteractionVerification.confirmation)) {
          continue;
        }
        all.add(
          ApprovalChoice._(
            id: decision.id,
            label: null,
            role: decision.kind != InteractionDecisionKind.allow
                ? ApprovalDecisionRole.deny
                : scope == InteractionScope.once
                ? ApprovalDecisionRole.allow
                : ApprovalDecisionRole.allowBroad,
            scope: scope.name,
            interactionDecision: decision,
            requiresVerification:
                decision.verification ==
                    InteractionVerification.deviceUserVerification ||
                (decision.kind == InteractionDecisionKind.allow &&
                    interaction?.risk?.level == InteractionRiskLevel.high),
            canUseInteraction: authoritative,
          ),
        );
      }
    } else if (approval.decisionOptions.isNotEmpty) {
      if (extended) {
        for (final option in approval.decisionOptions) {
          all.add(
            ApprovalChoice._(
              id: option.id,
              label: option.label,
              role: approvalOptionRole(option),
              scope: option.scope,
              nativeDecision: option.decision,
            ),
          );
        }
      }
    } else {
      for (final decision in approval.availableDecisions) {
        all.add(
          ApprovalChoice._(
            id: decision,
            label: approval.options
                .where((v) => v.optionId == decision)
                .firstOrNull
                ?.name,
            role: approvalDecisionRole(approval, decision),
            decision: decision,
          ),
        );
      }
    }
    final once = all.where((v) => v.role == ApprovalDecisionRole.allow);
    final deny = all.where((v) => v.role == ApprovalDecisionRole.deny);
    return ApprovalChoices._(
      once.where((v) => v.available).firstOrNull ?? once.firstOrNull,
      all.where((v) => v.broad).toList(),
      [...deny.where((v) => v.available), ...deny.where((v) => !v.available)],
    );
  }

  /// The one-time grant, which a card may send directly.
  final ApprovalChoice? once;

  /// Grants beyond this request; each is sent only after confirmation.
  final List<ApprovalChoice> broader;
  final List<ApprovalChoice> deny;

  bool get isEmpty => once == null && broader.isEmpty && deny.isEmpty;
  bool get canDecide => [?once, ...broader, ...deny].any((v) => v.available);
  bool get requiresVerification =>
      [?once, ...broader, ...deny].any((v) => v.requiresVerification);
}
