import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:crypto/crypto.dart';

import '../core/secret_store.dart';

class CatalogSnapshot {
  const CatalogSnapshot({
    required this.catalog,
    required this.fetchedAt,
    required this.bootId,
    required this.deviceId,
  });

  final ConversationCatalog catalog;
  final DateTime fetchedAt;
  final String bootId, deviceId;
}

/// An optional, per-host directory cache. This never stores conversation bodies
/// or projects live access and permissions from a previous connection.
///
/// Keep one instance for all host operations. Calls are serialized so removal
/// follows an already pending write; the caller fences stale network results
/// before calling [write]. Cache failures never fail a host connection.
class CatalogSnapshotStore {
  CatalogSnapshotStore(this.store);

  final SecretStore store;
  static const maxBytes = 2 * 1024 * 1024;
  static const maxEntries = 10000;
  static const _version = 1;
  Future<void> _operations = Future<void>.value();

  String _key(String address) {
    _string(address, maxLength: 2048, required: true);
    return 'host.catalog.snapshot.${sha256.convert(utf8.encode(address))}';
  }

  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _operations.then((_) => action());
    _operations = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<CatalogSnapshot?> read(String normalizedAddress) =>
      _serialized(() async {
        try {
          final value = await store.read(_key(normalizedAddress));
          if (value == null ||
              value.length > maxBytes ||
              utf8.encode(value).length > maxBytes) {
            return null;
          }
          final record = _object(jsonDecode(value));
          if (record['version'] is! int ||
              record['version'] != _version ||
              record['address'] != normalizedAddress) {
            return null;
          }
          final bootId = _string(record['bootId'], required: true)!;
          final deviceId = _string(record['deviceId'], required: true)!;
          final fetchedAt = _date(record['fetchedAt']);
          if (fetchedAt == null) return null;
          return CatalogSnapshot(
            catalog: ConversationCatalog.fromJson(
              _catalog(_object(record['catalog'])),
            ),
            fetchedAt: fetchedAt,
            bootId: bootId,
            deviceId: deviceId,
          );
        } catch (_) {
          return null;
        }
      });

  Future<void> write(
    String normalizedAddress,
    ConversationCatalog catalog, {
    required Access access,
    DateTime? fetchedAt,
  }) => _serialized(() async {
    try {
      final key = _key(normalizedAddress);
      if (!access.approved) return;
      final bootId = _string(access.bootId, required: true)!;
      final deviceId = _string(access.device?.id, required: true)!;
      final value = jsonEncode({
        'version': _version,
        'address': normalizedAddress,
        'bootId': bootId,
        'deviceId': deviceId,
        'fetchedAt': (fetchedAt ?? DateTime.now()).toUtc().toIso8601String(),
        'catalog': _catalog(catalog.json),
      });
      // Reject the whole replacement: silently truncating can change directory
      // identity or hide conversations while appearing to be a complete cache.
      if (value.length > maxBytes || utf8.encode(value).length > maxBytes) {
        return;
      }
      await store.write(key, value);
    } catch (_) {
      // A directory cache is disposable and must not affect the live catalog.
    }
  });

  Future<void> remove(String normalizedAddress) =>
      _serialized(() => _remove(normalizedAddress));

  Future<void> clear(Iterable<String> addresses) {
    final selected = addresses.toSet();
    return _serialized(() async {
      for (final address in selected) {
        await _remove(address);
      }
    });
  }

  Future<void> _remove(String address) async {
    try {
      await store.delete(_key(address));
    } catch (_) {
      // Continue clearing other hosts even if this storage entry is unavailable.
    }
  }

  static JsonMap _catalog(JsonMap source) {
    final sessions = _list(source['sessions']);
    final workspaces = source.containsKey('workspaces')
        ? _list(source['workspaces'])
        : const <Object?>[];
    if (sessions.length + workspaces.length > maxEntries) {
      throw const FormatException('Catalog snapshot has too many entries');
    }
    return {
      'sessions': [for (final value in sessions) ?_session(_object(value))],
      if (source.containsKey('workspaces'))
        'workspaces': [
          for (final value in workspaces) _workspace(_object(value)),
        ],
    };
  }

  static JsonMap? _session(JsonMap source) {
    final origin = _string(source['origin'], maxLength: 128);
    if (origin == 'auxiliary' || origin == 'execution') return null;
    final result = <String, Object?>{
      'id': _string(source['id'], required: true),
      'pendingInteraction': false,
    };
    for (final entry in const {
      'workspace_id': 512,
      'title': 4096,
      'agent': 128,
      'availability': 128,
      'git_branch': 1024,
      'forked_from_session_id': 512,
      'spawned_by_session_id': 512,
    }.entries) {
      final value = _string(source[entry.key], maxLength: entry.value);
      if (value != null) result[entry.key] = value;
    }
    if (origin != null) result['origin'] = origin;
    if (source['readState'] != null) {
      final state = ConversationReadState.fromJson(
        _object(source['readState']),
      );
      final first = state.firstUnread, latest = state.latestResult;
      result['readState'] = {
        'source': state.source,
        'status': state.status,
        'freshness': 'stale',
        'version': state.version,
        'firstUnread': first == null
            ? null
            : first['type'] == 'threadStart'
            ? {'type': 'threadStart'}
            : {
                'type': 'result',
                'resultId': first['resultId'],
                'turnId': first['turnId'],
              },
        'latestResult': latest == null
            ? null
            : {
                'id': latest.id,
                'turnId': latest.turnId,
                'itemId': latest.itemId,
                'outcome': latest.outcome,
                'completedAt': latest.json['completedAt'],
              },
      };
    }
    if (source['archived'] case final value?) {
      if (value is! bool) {
        throw const FormatException('Invalid snapshot archived flag');
      }
      result['archived'] = value;
    }
    if (source['message_count'] case final value?) {
      if (value is! int || value < 0 || value > 9007199254740991) {
        throw const FormatException('Invalid snapshot message count');
      }
      result['message_count'] = value;
    }
    for (final key in const ['created_at', 'updated_at']) {
      if (source[key] case final value?) {
        if (_date(value) == null) {
          throw const FormatException('Invalid snapshot date');
        }
        result[key] = value;
      }
    }
    return result;
  }

  static JsonMap _workspace(JsonMap source) => {
    'id': _string(source['id'], required: true),
    'name': ?_string(source['name'], maxLength: 1024),
  };

  static JsonMap _object(Object? value) {
    if (value is! JsonMap) {
      throw const FormatException('Invalid catalog snapshot object');
    }
    return value;
  }

  static List<Object?> _list(Object? value) {
    if (value is! List<Object?>) {
      throw const FormatException('Invalid catalog snapshot list');
    }
    return value;
  }

  static String? _string(
    Object? value, {
    int maxLength = 512,
    bool required = false,
  }) {
    if (value == null && !required) return null;
    if (value is! String ||
        value.length > maxLength ||
        required && value.trim().isEmpty) {
      throw const FormatException('Invalid catalog snapshot string');
    }
    return value;
  }

  static DateTime? _date(Object? value) {
    if (value is int) {
      return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
    }
    if (value is! String || value.length > 64) return null;
    return DateTime.tryParse(value)?.toUtc();
  }
}
