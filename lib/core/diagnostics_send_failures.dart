part of 'diagnostics.dart';

typedef _DiagnosticSendFailure = ({
  DateTime at,
  String json,
  int bytes,
  String? computer,
  bool restored,
});

class _DiagnosticSendFailures {
  static const maxBytes = 128 * 1024;
  static const _retention = Duration(hours: 24);
  final _entries = Queue<_DiagnosticSendFailure>();
  // For a nonempty JSON array, charge one delimiter per row and one final byte.
  int _bytes = 1;

  bool get isEmpty => _entries.isEmpty;

  Iterable<String> get computers =>
      _entries.map((entry) => entry.computer).nonNulls;

  static bool includes(Map<String, Object> event) => switch (event) {
    {'kind': 'error', 'request': 'send'} => true,
    {
      'kind': 'receipt',
      'operation': 'send',
      'outcome': 'unknown' || 'notDispatched' || 'notFound',
    } =>
      true,
    _ => false,
  };

  String? get encoded =>
      isEmpty ? null : '[${_entries.map((entry) => entry.json).join(',')}]';

  DateTime? get nextExpiry {
    DateTime? oldest;
    for (final entry in _entries) {
      if (oldest == null || entry.at.isBefore(oldest)) oldest = entry.at;
    }
    return oldest?.add(_retention);
  }

  void add(Map<String, Object> event, DateTime at, {bool restored = false}) {
    final json = jsonEncode(event);
    _append((
      at: at,
      json: json,
      bytes: utf8.encode(json).length + 1,
      computer: event['computer'] as String?,
      restored: restored,
    ));
  }

  void _append(_DiagnosticSendFailure entry) {
    if (entry.bytes + 1 > maxBytes) return;
    while (_bytes + entry.bytes > maxBytes) {
      _bytes -= _entries.removeFirst().bytes;
    }
    _entries.addLast(entry);
    _bytes += entry.bytes;
  }

  void restore(Iterable<Map<String, Object>> stored, DateTime now) {
    final early = _entries.toList(growable: false);
    clear();
    for (final event in stored.where(includes)) {
      final at = DateTime.parse(event['at'] as String);
      if (_withinRetention(at, now)) add(event, at, restored: true);
    }
    for (final entry in early) {
      if (_withinRetention(entry.at, now)) _append(entry);
    }
  }

  bool expire(DateTime now) {
    final count = _entries.length;
    _entries.removeWhere((entry) {
      if (_withinRetention(entry.at, now)) return false;
      _bytes -= entry.bytes;
      return true;
    });
    return count != _entries.length;
  }

  bool discardRestored() {
    final count = _entries.length;
    _entries.removeWhere((entry) {
      if (!entry.restored) return false;
      _bytes -= entry.bytes;
      return true;
    });
    return _entries.length != count;
  }

  bool _withinRetention(DateTime at, DateTime now) =>
      !at.isAfter(now) && at.isAfter(now.subtract(_retention));

  void clear() {
    _entries.clear();
    _bytes = 1;
  }
}
