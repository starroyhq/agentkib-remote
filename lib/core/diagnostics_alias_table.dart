part of 'diagnostics.dart';

typedef _DiagnosticPairingIdentity = ({
  String origin,
  String deviceId,
  ({String accountId, String sessionId})? login,
});

class _DiagnosticAliasGroup {
  _DiagnosticAliasGroup._({
    required this.startedAt,
    required this.expiresAt,
    required String nonce,
    required String scope,
    required this.members,
    this.verified,
  }) : _nonce = nonce,
       _scope = scope;

  factory _DiagnosticAliasGroup.newWindow(
    _DiagnosticPairingIdentity identity,
    DateTime startedAt,
  ) {
    final start = startedAt.toUtc();
    final nonce = AppDiagnostics._newSalt()
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return _DiagnosticAliasGroup._(
      startedAt: start,
      expiresAt: start.add(_DiagnosticAliasTable.retention),
      nonce: nonce,
      scope: _scopeFor(nonce, identity),
      members: {},
      verified: identity,
    );
  }

  final DateTime startedAt, expiresAt;
  final String _nonce, _scope;
  final Set<String> members;

  // Only a fresh authorization check can populate this process's evidence.
  _DiagnosticPairingIdentity? verified;
  String? processAlias;

  static String _scopeFor(String nonce, _DiagnosticPairingIdentity identity) {
    final key = [
      for (var i = 0; i < nonce.length; i += 2)
        int.parse(nonce.substring(i, i + 2), radix: 16),
    ];
    final tuple = jsonEncode([
      'agentkib/diagnostics/computer-pairing/v1',
      identity.origin,
      identity.login?.accountId,
      identity.login?.sessionId,
      identity.deviceId,
    ]);
    return Hmac(sha256, key).convert(utf8.encode(tuple)).toString();
  }

  bool matches(_DiagnosticPairingIdentity identity) {
    final scope = _scopeFor(_nonce, identity);
    var difference = 0;
    for (var i = 0; i < _scope.length; i++) {
      difference |= _scope.codeUnitAt(i) ^ scope.codeUnitAt(i);
    }
    return difference == 0;
  }

  Map<String, Object> _toJson() => {
    'startedAt': startedAt.toIso8601String(),
    'expiresAt': expiresAt.toIso8601String(),
    'nonce': _nonce,
    'scope': _scope,
    'members': members.toList(),
  };
}

class _DiagnosticAliasTable {
  static const storageKey = 'diagnostics.computerAliases.v1';
  static const tombstone = '{"version":1,"clearing":true}';
  static const _clearFencePrefix = '{"version":1,"afterClear":true,';
  static const retention = Duration(hours: 24);
  static const maxBytes = 16 * 1024;

  final List<_DiagnosticAliasGroup> groups = [];
  DateTime? _lastCheckedAt;

  static final _hexDigest = RegExp(r'^[a-f0-9]{64}$');

  static bool _isDigest(Object? value) =>
      value is String && value.length == 64 && _hexDigest.hasMatch(value);

  static bool _isAlias(Object? value) =>
      value is String &&
      value.length == 25 &&
      AppDiagnostics._storedComputer.hasMatch(value);

  static bool hasClearFence(String value) =>
      value.startsWith(_clearFencePrefix);

  static bool isUnfencedTable(String value) =>
      !hasClearFence(value) && isTable(value);

  static bool isTable(String value) => _readTable(value) != null;

  static ({DateTime checkedAt, String continuity, _DiagnosticAliasTable table})?
  _readTable(String value) {
    if (value.length > maxBytes) return null;
    try {
      final data = jsonDecode(value);
      if (data is! Map<String, Object?>) return null;
      final at = _utcTime(data['checkedAt']);
      final checksum = data['continuity'];
      if (at == null || checksum is! String) return null;
      final table = decode(value, now: at, continuity: checksum);
      return table == null
          ? null
          : (checkedAt: at, continuity: checksum, table: table);
    } on FormatException {
      return null;
    }
  }

  /// Keeps the original clock and log digest when a larger checkpoint field
  /// requires evicting an older group.
  static String? fitClearFence(String value, int reservedBytes) {
    if (!hasClearFence(value)) return null;
    final saved = _readTable(value);
    if (saved == null) return null;
    if (utf8.encode(value).length + reservedBytes <= maxBytes) return value;
    return saved.table.encode(
      now: saved.checkedAt,
      continuity: saved.continuity,
      afterClear: true,
      reservedBytes: reservedBytes,
    );
  }

  static bool matchesClearFence(String value, String continuity) {
    if (!hasClearFence(value) || value.length > maxBytes) return false;
    try {
      final header = jsonDecode(value);
      return header is Map<String, Object?> &&
          header['version'] == 1 &&
          header['afterClear'] == true &&
          header['continuity'] == continuity;
    } on FormatException {
      return false;
    }
  }

  static DateTime? _utcTime(Object? value) {
    if (value is! String || value.length > 30) return null;
    final time = DateTime.tryParse(value);
    return time != null && time.isUtc && time.toIso8601String() == value
        ? time
        : null;
  }

  static _DiagnosticAliasTable? decode(
    String raw, {
    required DateTime now,
    required String continuity,
  }) {
    if (raw.length > maxBytes || utf8.encode(raw).length > maxBytes) {
      return null;
    }
    try {
      final value = jsonDecode(raw);
      if (value is! Map<String, Object?> ||
          value.length != (hasClearFence(raw) ? 5 : 4) ||
          value['version'] is! int ||
          value['version'] != 1 ||
          !_isDigest(continuity) ||
          value['continuity'] != continuity ||
          value['groups'] is! List<Object?>) {
        return null;
      }
      final checkedAt = _utcTime(value['checkedAt']);
      if (checkedAt == null || checkedAt.isAfter(now)) return null;
      final table = _DiagnosticAliasTable().._lastCheckedAt = now.toUtc();
      final aliases = <String>{}, nonces = <String>{};
      for (final group in value['groups'] as List<Object?>) {
        if (group is! Map<String, Object?> || group.length != 5) return null;
        final start = _utcTime(group['startedAt']);
        final expiry = _utcTime(group['expiresAt']);
        final nonce = group['nonce'], scope = group['scope'];
        final rows = group['members'];
        if (start == null ||
            expiry == null ||
            start.isAfter(checkedAt) ||
            !checkedAt.isBefore(expiry) ||
            expiry.difference(start) != retention ||
            !_isDigest(nonce) ||
            !_isDigest(scope) ||
            !nonces.add(nonce as String) ||
            rows is! List<Object?> ||
            rows.isEmpty) {
          return null;
        }
        final members = <String>{};
        for (final row in rows) {
          if (!_isAlias(row) || !aliases.add(row as String)) return null;
          members.add(row);
        }
        if (now.isBefore(expiry)) {
          table.groups.add(
            _DiagnosticAliasGroup._(
              startedAt: start,
              expiresAt: expiry,
              nonce: nonce,
              scope: scope as String,
              members: members,
            ),
          );
        }
      }
      // JSON decoding accepts duplicate object keys. Only our compact encoding
      // can serve as saved evidence.
      return jsonEncode(value) == raw ? table : null;
    } on Object {
      return null;
    }
  }

  bool _acceptTime(DateTime now) {
    final previous = _lastCheckedAt;
    _lastCheckedAt = now.toUtc();
    if ((previous == null || !now.isBefore(previous)) &&
        !groups.any((group) => group.startedAt.isAfter(now))) {
      return true;
    }
    groups.clear();
    return false;
  }

  bool prune(DateTime now, Set<String> retained) {
    final count = groups.length;
    if (!_acceptTime(now)) return count != 0;
    var changed = false;
    groups.removeWhere((group) {
      if (!now.isBefore(group.expiresAt)) return true;
      final members = group.members.length;
      group.members.retainAll(retained);
      changed = changed || members != group.members.length;
      return group.members.isEmpty;
    });
    return changed || count != groups.length;
  }

  DateTime? get nextExpiry {
    DateTime? earliest;
    for (final group in groups) {
      if (earliest == null || group.expiresAt.isBefore(earliest)) {
        earliest = group.expiresAt;
      }
    }
    return earliest;
  }

  String? encode({
    required DateTime now,
    required String continuity,
    bool afterClear = false,
    int reservedBytes = 0,
  }) {
    if (!_acceptTime(now) || !_isDigest(continuity)) return null;
    groups.removeWhere(
      (group) => !now.isBefore(group.expiresAt) || group.members.isEmpty,
    );
    final aliases = <String>{};
    for (final group in groups) {
      if (group.members.any(
        (alias) => !_isAlias(alias) || !aliases.add(alias),
      )) {
        groups.clear();
        return null;
      }
    }
    while (groups.isNotEmpty || afterClear) {
      final raw = jsonEncode({
        'version': 1,
        if (afterClear) 'afterClear': true,
        'checkedAt': now.toUtc().toIso8601String(),
        'continuity': continuity,
        'groups': groups.map((group) => group._toJson()).toList(),
      });
      if (utf8.encode(raw).length <= maxBytes - reservedBytes) return raw;
      var oldest = 0;
      for (var i = 1; i < groups.length; i++) {
        if (groups[i].startedAt.isBefore(groups[oldest].startedAt)) oldest = i;
      }
      groups.removeAt(oldest);
    }
    return null;
  }
}
