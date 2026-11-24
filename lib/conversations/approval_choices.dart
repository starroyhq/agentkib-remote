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

  final bool canUseInteraction;
  bool get available =>
      canUseInteraction && (interactionDecision?.available ?? true);

  /// A grant beyond this one request, which needs a separate confirmation.
  bool get broad =>
      interactionDecision?.expandsScope ??
      role == ApprovalDecisionRole.allowBroad;

  /// A refusal of this request and nothing more, which the app may label
  /// itself. Other refusals, such as one that also stops the turn, keep the
  /// computer's label.
  bool get plainDeny {
    if (role != ApprovalDecisionRole.deny) return false;
    if (interactionDecision != null) {
      return interactionDecision?.kind == InteractionDecisionKind.deny &&
          interactionDecision?.scope == InteractionScope.once;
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
/// do. A host projection specifies availability for each decision. Older hosts
/// use their existing extended approval grant for native decision options.
class ApprovalChoices {
  ApprovalChoices._(this.once, this.broader, this.deny, this.native);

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
        all.add(
          ApprovalChoice._(
            id: decision.id,
            label: decision.label,
            role: switch (decision.kind) {
              InteractionDecisionKind.deny ||
              InteractionDecisionKind.cancel => ApprovalDecisionRole.deny,
              InteractionDecisionKind.allow
                  when scope == InteractionScope.once =>
                ApprovalDecisionRole.allow,
              InteractionDecisionKind.allow when decision.expandsScope =>
                ApprovalDecisionRole.allowBroad,
              _ => ApprovalDecisionRole.native,
            },
            scope: scope.name,
            interactionDecision: decision,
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
      all.where((v) => v.role == ApprovalDecisionRole.allowBroad).toList(),
      [...deny.where((v) => v.available), ...deny.where((v) => !v.available)],
      all.where((v) => v.role == ApprovalDecisionRole.native).toList(),
    );
  }

  /// The one-time grant, which a card may send directly.
  final ApprovalChoice? once;

  /// Grants beyond this request; each is sent only after confirmation.
  final List<ApprovalChoice> broader;
  final List<ApprovalChoice> deny, native;

  bool get isEmpty =>
      once == null && broader.isEmpty && deny.isEmpty && native.isEmpty;
  bool get canDecide =>
      [?once, ...broader, ...deny, ...native].any((v) => v.available);
}
