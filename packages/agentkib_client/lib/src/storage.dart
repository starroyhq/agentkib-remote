import 'models.dart';

/// Implement this using OS secure storage. Values must never be logged.
abstract interface class CredentialStore {
  Future<HostCredentials?> read(String hostKey);
  Future<void> write(String hostKey, HostCredentials? credentials);
}

class HostCredentials {
  HostCredentials({
    this.bearerToken = '',
    List<StoredCookie> cookies = const [],
    this.directHint,
  }) : cookies = List.unmodifiable(cookies);
  factory HostCredentials.fromJson(JsonMap json) => HostCredentials(
    bearerToken: json['bearerToken'] as String? ?? '',
    cookies: (json['cookies'] as List? ?? const [])
        .map((v) => StoredCookie.fromJson(jsonObject(v)))
        .toList(),
    directHint: DirectConnectionHint.parse(json['directHint']),
  );
  final String bearerToken;
  final List<StoredCookie> cookies;
  final DirectConnectionHint? directHint;
  JsonMap toJson() => {
    'bearerToken': bearerToken,
    'cookies': cookies.map((v) => v.toJson()).toList(),
    if (directHint != null) 'directHint': directHint!.toJson(),
  };
  @override
  String toString() => 'HostCredentials(<redacted>)';
}

/// A previously authenticated locator, never a saved grant or permission.
/// The next process must revalidate TLS and obtain a fresh /access response.
class DirectConnectionHint {
  const DirectConnectionHint({required this.info, required this.deviceId});
  final DirectConnectionInfo info;
  final String deviceId;

  static DirectConnectionHint? parse(Object? value) {
    try {
      final data = jsonObject(value);
      final device = data['deviceId'];
      if (data['version'] != 1 ||
          device is! String ||
          device.isEmpty ||
          device.length > 256) {
        return null;
      }
      return DirectConnectionHint(
        info: DirectConnectionInfo.fromJson(jsonObject(data['connection'])),
        deviceId: device,
      );
    } on FormatException {
      return null;
    }
  }

  JsonMap toJson() => {
    'version': 1,
    'deviceId': deviceId,
    'connection': info.toJson(),
  };
}

class StoredCookie {
  const StoredCookie({
    required this.name,
    required this.value,
    required this.host,
    this.path = '/',
    this.secure = true,
    this.expiresAt,
  });
  factory StoredCookie.fromJson(JsonMap value) => StoredCookie(
    name: value['name'] as String,
    value: value['value'] as String,
    host: value['host'] as String,
    path: value['path'] as String? ?? '/',
    secure: value['secure'] == true,
    expiresAt: dateValue(value['expiresAt']),
  );
  final String name, value, host, path;
  final bool secure;
  final DateTime? expiresAt;
  bool matches(Uri uri, DateTime now) =>
      uri.host == host &&
      (!secure || uri.scheme == 'https') &&
      (expiresAt == null || expiresAt!.isAfter(now)) &&
      (uri.path == path ||
          uri.path.startsWith(path.endsWith('/') ? path : '$path/'));
  JsonMap toJson() => {
    'name': name,
    'value': value,
    'host': host,
    'path': path,
    'secure': secure,
    if (expiresAt != null) 'expiresAt': expiresAt!.millisecondsSinceEpoch,
  };
  @override
  String toString() => 'StoredCookie(<redacted>)';
}

class MemoryCredentialStore implements CredentialStore {
  final Map<String, HostCredentials> _values = {};
  @override
  Future<HostCredentials?> read(String hostKey) async => _values[hostKey];
  @override
  Future<void> write(String hostKey, HostCredentials? credentials) async {
    if (credentials == null) {
      _values.remove(hostKey);
    } else {
      _values[hostKey] = credentials;
    }
  }
}

class PendingControl {
  const PendingControl({
    required this.requestId,
    required this.kind,
    this.sessionId,
    this.workspaceId,
    this.agent,
  });
  factory PendingControl.fromJson(JsonMap value) {
    final result = PendingControl(
      requestId: value['requestId'] as String,
      kind: value['kind'] as String,
      sessionId: value['sessionId'] as String?,
      workspaceId: value['workspaceId'] as String?,
      agent: value['agent'] as String?,
    );
    if (!RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch(result.requestId) ||
        (result.sessionId == null && result.workspaceId == null) ||
        (result.sessionId != null &&
            (result.sessionId!.isEmpty || result.sessionId!.length > 256)) ||
        (result.workspaceId != null &&
            (result.workspaceId!.isEmpty ||
                result.workspaceId!.length > 256)) ||
        // The agents the client controls (AgentKibClient.controlledAgents). One
        // an entry names that is missing here makes every later read of the
        // pending store throw, which blocks all controls on that computer.
        (result.agent != null &&
            !{
              'codex',
              'claude-code',
              'deepseek-harness',
              'devin',
            }.contains(result.agent)) ||
        !{
          'send',
          'stop',
          'approve',
          'answer',
          'create',
          'adopt',
          'release',
          'reconcile',
          'resume',
          'inspect',
          'steer',
          'queue-add',
          'queue-update',
          'queue-delete',
          'queue-steer',
          'queue-reorder',
          'queue-start',
          'queue-pause',
          'queue-resume',
          'rename',
          'archive',
          'unarchive',
          'fork',
          'settings',
          'goal-set',
          'goal-pause',
          'goal-resume',
          'goal-clear',
          'compact',
          'terminals-clean',
          'usage-limit-cancel',
          'usage-limit-continue',
        }.contains(result.kind)) {
      throw const FormatException('Invalid pending identity');
    }
    return result;
  }
  final String requestId, kind;
  final String? sessionId, workspaceId, agent;
  JsonMap toJson() => {
    'requestId': requestId,
    'kind': kind,
    if (sessionId != null) 'sessionId': sessionId,
    if (workspaceId != null) 'workspaceId': workspaceId,
    if (agent != null) 'agent': agent,
  };
}

/// Store only command identities, never text, answers, tokens or approval inputs.
abstract interface class PendingControlStore {
  Future<List<PendingControl>> read(String scope);
  Future<void> write(String scope, List<PendingControl> entries);
}

class MemoryPendingControlStore implements PendingControlStore {
  final Map<String, List<PendingControl>> _values = {};
  @override
  Future<List<PendingControl>> read(String scope) async =>
      List.unmodifiable(_values[scope] ?? const []);
  @override
  Future<void> write(String scope, List<PendingControl> entries) async =>
      _values[scope] = List.unmodifiable(entries);
}
