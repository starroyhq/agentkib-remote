/// Confirmed usage of the account's shared monthly official relay allowance.
/// Failed or unsupported reads never turn into a zero-usage value.
class RelayUsage {
  const RelayUsage({
    required this.periodStart,
    required this.periodEnd,
    required this.limitBytes,
    required this.usedBytes,
    required this.remainingBytes,
    required this.exhausted,
    required this.updatedAt,
  });

  factory RelayUsage.fromJson(Map<String, Object?> value) {
    int number(String key) {
      final number = value[key];
      if (number is! int || number < 0 || number > 9007199254740991) {
        throw const FormatException('Invalid relay usage');
      }
      return number;
    }

    final start = number('periodStart'), end = number('periodEnd');
    final limit = number('limitBytes'), used = number('usedBytes');
    final remaining = number('remainingBytes'), updated = number('updatedAt');
    if (end <= start ||
        end > 8640000000000000 ||
        updated > 8640000000000000 ||
        limit == 0 ||
        updated < start ||
        remaining != (limit > used ? limit - used : 0) ||
        value['exhausted'] is! bool ||
        value['exhausted'] != (used >= limit)) {
      throw const FormatException('Invalid relay usage');
    }
    return RelayUsage(
      periodStart: DateTime.fromMillisecondsSinceEpoch(start, isUtc: true),
      periodEnd: DateTime.fromMillisecondsSinceEpoch(end, isUtc: true),
      limitBytes: limit,
      usedBytes: used,
      remainingBytes: remaining,
      exhausted: value['exhausted'] as bool,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updated, isUtc: true),
    );
  }

  final DateTime periodStart, periodEnd, updatedAt;
  final int limitBytes, usedBytes, remainingBytes;
  final bool exhausted;
  double get fraction => (usedBytes / limitBytes).clamp(0, 1);
}

/// A short-lived, one-use proof for one computer's current challenge. The
/// verifier travels to that computer; cloud account credentials never do.
class DeviceLoginProof {
  const DeviceLoginProof({
    required this.code,
    required this.codeVerifier,
    required this.hostChallenge,
    required this.redemptionId,
    required this.expiresAt,
  });

  final String code, codeVerifier, hostChallenge, redemptionId;
  final DateTime expiresAt;

  @override
  String toString() => 'DeviceLoginProof(<redacted>)';
}
