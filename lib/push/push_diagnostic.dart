/// Fixed observations only. This type never accepts identifiers or payloads.
enum PushDiagnosticOutcome {
  accepted,
  failed,
  disabled,
  present,
  absent,
  unavailable,
  observed,
  alreadyActive,
  ended,
  dismissed,
}

final class PushDiagnosticRecord {
  const PushDiagnosticRecord(
    this.outcome,
    this.at, {
    this.httpStatus,
    this.liveActivity,
  });

  final PushDiagnosticOutcome outcome;
  final DateTime at;
  final int? httpStatus;
  final bool? liveActivity;

  Map<String, Object> toJson() => {
    'outcome': outcome.name,
    'at': at.toUtc().toIso8601String(),
    if (httpStatus case final int status when status >= 100 && status <= 599)
      'httpStatus': status,
    if (liveActivity case final bool value) 'liveActivity': value,
  };
}

enum LiveActivityDiagnostic {
  updateToken,
  removal,
  start,
  end;

  static Map<LiveActivityDiagnostic, PushDiagnosticRecord> fromPlatform(
    Object? value,
  ) {
    if (value is! Map) return const {};
    return {
      for (final step in values)
        if (step._decode(value[step.name]) case final PushDiagnosticRecord row)
          step: row,
    };
  }

  PushDiagnosticRecord? _decode(Object? value) {
    if (value is! Map) return null;
    final allowed = switch (this) {
      start => [
        PushDiagnosticOutcome.observed,
        PushDiagnosticOutcome.alreadyActive,
      ],
      end => [PushDiagnosticOutcome.ended, PushDiagnosticOutcome.dismissed],
      updateToken || removal => [
        PushDiagnosticOutcome.accepted,
        PushDiagnosticOutcome.failed,
        PushDiagnosticOutcome.unavailable,
      ],
    };
    final outcome = allowed
        .where((outcome) => outcome.name == value['outcome'])
        .firstOrNull;
    final millis = value['atMs'];
    if (outcome == null ||
        millis is! int ||
        millis <= 0 ||
        millis > 8640000000000000) {
      return null;
    }
    final status = value['httpStatus'];
    return PushDiagnosticRecord(
      outcome,
      DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true),
      httpStatus: (this == updateToken || this == removal) && status is int
          ? status
          : null,
    );
  }
}

final class PushDiagnosticsSnapshot {
  const PushDiagnosticsSnapshot({
    required this.registrationConfirmed,
    required this.startTokenOnPhone,
    required this.liveActivitiesAllowed,
    this.relayStartToken,
    this.registration,
    this.computerSubscription,
    this.activity = const {},
  });

  final bool registrationConfirmed, startTokenOnPhone, liveActivitiesAllowed;
  final PushDiagnosticRecord? relayStartToken,
      registration,
      computerSubscription;
  final Map<LiveActivityDiagnostic, PushDiagnosticRecord> activity;

  Map<String, Object> toJson() => {
    'registrationConfirmed': registrationConfirmed,
    'startTokenOnPhone': startTokenOnPhone,
    'liveActivitiesAllowed': liveActivitiesAllowed,
    if (relayStartToken case final PushDiagnosticRecord row)
      'relayStartToken': row.toJson(),
    if (registration case final PushDiagnosticRecord row)
      'registration': row.toJson(),
    if (computerSubscription case final PushDiagnosticRecord row)
      'computerSubscription': row.toJson(),
    if (activity.isNotEmpty)
      'activity': {
        for (final entry in activity.entries)
          entry.key.name: entry.value.toJson(),
      },
  };
}
