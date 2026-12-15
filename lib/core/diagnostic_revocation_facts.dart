/// In-process evidence from the account's current, admitted connection.
/// Account device IDs and request positions are never serialized.
sealed class DiagnosticRevocationFact {
  const DiagnosticRevocationFact();
}

/// One HTTP response at admission time. Only explicit, unambiguous rows are
/// included. The callbacks update the originating login's credential proof.
final class DiagnosticDirectoryFact extends DiagnosticRevocationFact {
  DiagnosticDirectoryFact({
    required this.request,
    required Map<String, bool> rows,
    required this.complete,
    required this.compatibleRelay,
    required this.bound,
    required this.mayBind,
    required this.comparisonLost,
    required this.checkpointEstablished,
  }) : rows = Map.unmodifiable(rows);

  final int request;
  final Map<String, bool> rows;
  final bool complete, compatibleRelay, bound, mayBind;
  final void Function() comparisonLost, checkpointEstablished;
}

final class DiagnosticRevokeDispatch extends DiagnosticRevocationFact {
  const DiagnosticRevokeDispatch(this.operation, this.deviceId);

  final Object operation;
  final String deviceId;
}

enum DiagnosticRevokeOutcome { confirmed, unknown, refused }

final class DiagnosticRevokeCompletion extends DiagnosticRevocationFact {
  const DiagnosticRevokeCompletion(
    this.operation,
    this.deviceId,
    this.readsStarted,
    this.outcome,
  );

  final Object operation;
  final String deviceId;
  final int readsStarted;
  final DiagnosticRevokeOutcome outcome;
}

/// The approved connection proved the matching broker account device.
final class DiagnosticDeviceActive extends DiagnosticRevocationFact {
  const DiagnosticDeviceActive(this.deviceId);

  final String deviceId;
}
