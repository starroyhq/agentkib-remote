import 'package:agentkib_client/agentkib_client.dart';

import '../ui/approval_card.dart';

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

  /// A grant beyond this one request, which needs a separate confirmation.
  bool get broad => role == ApprovalDecisionRole.allowBroad;

  /// A refusal of this request and nothing more, which the app may label
  /// itself. Other refusals, such as one that also stops the turn, keep the
  /// computer's label.
  bool get plainDeny {
    if (role != ApprovalDecisionRole.deny) return false;
    final native = nativeDecision;
    final name =
        decision ??
        (native is String
            ? native
            : native is Map && native.length == 1
            ? native.keys.single
            : null);
    return const {'decline', 'deny', 'reject'}.contains(name);
  }
}

/// The decisions of [approval] that the app may send, grouped by what they
/// do. Native options need the computer's extended approval grant; without
/// it an approval that only offers native options cannot be decided here.
class ApprovalChoices {
  ApprovalChoices._(this.once, this.broader, this.deny);

  factory ApprovalChoices.of(Approval approval, {required bool extended}) {
    final all = <ApprovalChoice>[];
    if (approval.decisionOptions.isNotEmpty) {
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
    return ApprovalChoices._(
      all.where((v) => v.role == ApprovalDecisionRole.allow).firstOrNull,
      all.where((v) => v.broad).toList(),
      all.where((v) => v.role == ApprovalDecisionRole.deny).toList(),
    );
  }

  /// The one-time grant, which a card may send directly.
  final ApprovalChoice? once;

  /// Grants beyond this request; each is sent only after confirmation.
  final List<ApprovalChoice> broader;
  final List<ApprovalChoice> deny;

  bool get isEmpty => once == null && broader.isEmpty && deny.isEmpty;
}

/// One file an approval would change.
class ApprovalFileChange {
  const ApprovalFileChange(this.path, this.kind);
  final String path;

  /// `add`, `delete`, `update` or another value the computer reports.
  final String? kind;
}

/// The files listed in an approval's `changes`, as a map from path to change
/// or a list of changes with a `path`. Other shapes give no files.
List<ApprovalFileChange> approvalFileChanges(Approval approval) {
  String? kind(Object? change) {
    if (change is! Map) return null;
    final value = change['type'] ?? change['kind'];
    return value is String && value.isNotEmpty ? value : null;
  }

  final changes = approval.changes;
  if (changes is Map) {
    return [
      for (final entry in changes.entries)
        if (entry.key is String && (entry.key as String).isNotEmpty)
          ApprovalFileChange(entry.key as String, kind(entry.value)),
    ];
  }
  if (changes is List) {
    return [
      for (final change in changes)
        if (change is Map &&
            change['path'] is String &&
            (change['path'] as String).isNotEmpty)
          ApprovalFileChange(change['path'] as String, kind(change)),
    ];
  }
  return const [];
}
