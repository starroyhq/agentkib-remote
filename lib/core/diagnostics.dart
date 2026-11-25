import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../account/account_repository.dart';

enum DiagnosticSystem { ios, android, macos, windows, linux, fuchsia, unknown }

enum DiagnosticBuildMode { debug, profile, release }

enum DiagnosticEnvironment { development, production }

enum DiagnosticConnectionState {
  connecting,
  connected,
  ready,
  disconnected,
  unavailable,
  accessChanged,
  accessEnded,
  suspended,
  resumed,
  closed,
}

enum DiagnosticDisconnectReason {
  idleTimeout('stream_idle_timeout'),
  connectTimeout('stream_connect_timeout'),
  closed('stream_closed'),
  invalidEvent('stream_invalid_event'),
  unavailable('stream_unavailable'),
  connectionFailed('stream_connection_failed'),
  authenticationUnavailable('stream_authentication_unavailable'),
  permissionUnavailable('stream_permission_unavailable'),
  staleState('stream_stale_state'),
  recoveryFailed('stream_recovery_failed'),
  routeChanged('route_changed'),
  taskSummaryScopeChanged('task_summary_scope_changed'),

  /// 电脑以 HTTP 429 拒绝了事件流（流名额已满），客户端正在退避重试。
  streamLimit('stream_limit'),

  /// 电脑以 HTTP 429 拒绝了事件流，原因是这台设备每分钟的请求额度用完，
  /// 不是流名额；客户端同样退避重试。
  rateLimited('stream_rate_limited');

  const DiagnosticDisconnectReason(this.code);
  final String code;

  static DiagnosticDisconnectReason? fromWire(Object? reason) =>
      reason is String
      ? values.where((known) => known.code == reason).firstOrNull
      : null;
}

enum DiagnosticOperation {
  send,
  steer,
  enqueue,
  stop,
  approve,
  answer,
  settings,
  queue,
  goal,
  rename,
  archive,
  unarchive,
  fork,
  create,
  adopt,
  release,
  inspect,
  reconcile,
  other;

  static DiagnosticOperation fromWire(String? operation) => switch (operation) {
    'send' => send,
    'steer' => steer,
    'enqueue' || 'queue-add' => enqueue,
    'stop' => stop,
    'approve' => approve,
    'answer' => answer,
    'settings' => settings,
    'queue-update' ||
    'queue-delete' ||
    'queue-reorder' ||
    'queue-pause' ||
    'queue-resume' ||
    'queue-start' ||
    'queue-clear' => queue,
    'goal-set' || 'goal-clear' || 'goal-pause' || 'goal-resume' => goal,
    'rename' => rename,
    'archive' => archive,
    'unarchive' => unarchive,
    'fork' => fork,
    'create' => create,
    'adopt' => adopt,
    'release' => release,
    'inspect' => inspect,
    'reconcile' => reconcile,
    _ => other,
  };
}

enum DiagnosticReceiptOutcome {
  accepted,
  notDispatched,
  unknown,
  notFound,
  pending,
}

enum DiagnosticErrorSource {
  framework,
  platform,
  account,
  host,
  conversation,
  export,
}

enum DiagnosticErrorCategory {
  authentication,
  permission,
  timeout,
  network,
  tls,
  storage,
  invalidData,
  protocol,
  outcomeUnknown,
  cancelled,
  platform,
  programming,
  unknown,
}

enum DiagnosticLifecycleState { resumed, inactive, hidden, paused, detached }

final class DiagnosticBuildInfo {
  DiagnosticBuildInfo({
    String appVersion = '0.2.1',
    String buildNumber = '3',
    String appSha = '',
    String componentSha = '',
    this.system = DiagnosticSystem.unknown,
    String systemVersion = '',
    this.mode = DiagnosticBuildMode.debug,
    this.environment = DiagnosticEnvironment.development,
  }) : appVersion = _numericVersion(appVersion),
       buildNumber = RegExp(r'^\d{1,10}$').hasMatch(buildNumber)
           ? buildNumber
           : 'unknown',
       appSha = _sha(appSha),
       componentSha = _sha(componentSha),
       systemVersion = _numericVersion(systemVersion);

  factory DiagnosticBuildInfo.environment() => DiagnosticBuildInfo(
    appVersion: const String.fromEnvironment(
      'AGENTKIB_APP_VERSION',
      defaultValue: '0.2.1',
    ),
    buildNumber: const String.fromEnvironment(
      'AGENTKIB_BUILD_NUMBER',
      defaultValue: '3',
    ),
    appSha: const String.fromEnvironment('AGENTKIB_APP_SHA'),
    componentSha: const String.fromEnvironment('AGENTKIB_GLASS_SHA'),
    system: switch (defaultTargetPlatform) {
      TargetPlatform.iOS => DiagnosticSystem.ios,
      TargetPlatform.android => DiagnosticSystem.android,
      TargetPlatform.macOS => DiagnosticSystem.macos,
      TargetPlatform.windows => DiagnosticSystem.windows,
      TargetPlatform.linux => DiagnosticSystem.linux,
      TargetPlatform.fuchsia => DiagnosticSystem.fuchsia,
    },
    // Keep the numeric OS version only, never the device/build description.
    systemVersion:
        RegExp(
          r'\b\d+(?:\.\d+){0,3}\b',
        ).firstMatch(Platform.operatingSystemVersion)?.group(0) ??
        '',
    mode: kReleaseMode
        ? DiagnosticBuildMode.release
        : kProfileMode
        ? DiagnosticBuildMode.profile
        : DiagnosticBuildMode.debug,
    environment: const bool.fromEnvironment('AGENTKIB_DEV')
        ? DiagnosticEnvironment.development
        : DiagnosticEnvironment.production,
  );

  final String appVersion, buildNumber, appSha, componentSha, systemVersion;
  final DiagnosticSystem system;
  final DiagnosticBuildMode mode;
  final DiagnosticEnvironment environment;

  static String _numericVersion(String value) =>
      RegExp(r'^\d{1,4}(?:\.\d{1,4}){0,3}$').hasMatch(value)
      ? value
      : 'unknown';
  static String _sha(String value) =>
      RegExp(r'^(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{64})$').hasMatch(value)
      ? value.toLowerCase()
      : 'unknown';

  Map<String, Object> toJson() => {
    'appVersion': appVersion,
    'buildNumber': buildNumber,
    'appSha': appSha,
    'componentSha': componentSha,
    'system': system.name,
    'systemVersion': systemVersion,
    'mode': mode.name,
    'environment': environment.name,
  };
}

final class DiagnosticCapabilities {
  const DiagnosticCapabilities({
    this.send = false,
    this.approve = false,
    this.manage = false,
    this.files = false,
    this.attachments = false,
    this.advancedControl = false,
    this.organize = false,
    this.settings = false,
    this.extendedApproval = false,
    this.experimentalEnabled = false,
    this.historySearch = false,
  });

  factory DiagnosticCapabilities.fromAccess(Access access) =>
      DiagnosticCapabilities(
        send: access.device?.send == true,
        approve: access.device?.approve == true,
        manage: access.device?.manage == true,
        files: access.device?.files == true,
        attachments: access.device?.attachments == true,
        advancedControl: access.device?.advancedControl == true,
        organize: access.device?.organize == true,
        settings: access.device?.settings == true,
        extendedApproval: access.device?.extendedApproval == true,
        experimentalEnabled: access.experimentalEnabled,
        historySearch: access.historySearch,
      );

  final bool send,
      approve,
      manage,
      files,
      attachments,
      advancedControl,
      organize,
      settings,
      extendedApproval,
      experimentalEnabled,
      historySearch;

  Map<String, Object> toJson() => {
    'send': send,
    'approve': approve,
    'manage': manage,
    'files': files,
    'attachments': attachments,
    'advancedControl': advancedControl,
    'organize': organize,
    'settings': settings,
    'extendedApproval': extendedApproval,
    'experimentalEnabled': experimentalEnabled,
    'historySearch': historySearch,
  };
}

/// Diagnostic writes accept typed fields only. Exception messages, stack traces,
/// wire payloads and arbitrary field maps are deliberately not part of this API.
class AppDiagnostics extends ChangeNotifier {
  AppDiagnostics({DiagnosticBuildInfo? buildInfo, DateTime Function()? now})
    : buildInfo = buildInfo ?? DiagnosticBuildInfo.environment(),
      _now = now ?? DateTime.now;

  static const capacity = 200;
  final DiagnosticBuildInfo buildInfo;
  final DateTime Function() _now;
  final Queue<Map<String, Object>> _events = Queue();
  List<int> _salt = _newSalt();
  int _generation = 0;
  bool _notificationQueued = false;
  bool _disposed = false;
  int get generation => _generation;
  int get length => _events.length;

  static List<int> _newSalt() {
    final random = Random.secure();
    return List<int>.generate(32, (_) => random.nextInt(256));
  }

  String _alias(String kind, List<String> keys) =>
      '$kind-${Hmac(sha256, _salt).convert(utf8.encode(jsonEncode(keys))).toString().substring(0, 16)}';

  Map<String, Object> _identity(String? hostKey, String? sessionKey) => {
    if (hostKey != null) 'computer': _alias('computer', [hostKey]),
    if (hostKey != null && sessionKey != null)
      'session': _alias('session', [hostKey, sessionKey]),
  };

  void _record(String kind, Map<String, Object> fields) {
    if (_disposed) return;
    if (_events.length == capacity) _events.removeFirst();
    _events.add({
      'at': _now().toUtc().toIso8601String(),
      'kind': kind,
      ...fields,
    });
    _notifyAfterBuild();
  }

  // Errors may be recorded while Flutter is building the diagnostics screen.
  // Keep the buffer synchronous but coalesce presentation updates outside build.
  void _notifyAfterBuild() {
    if (_notificationQueued) return;
    _notificationQueued = true;
    scheduleMicrotask(() {
      _notificationQueued = false;
      if (!_disposed) notifyListeners();
    });
  }

  void recordConnection({
    required String hostKey,
    String? sessionKey,
    required DiagnosticConnectionState state,
    DiagnosticDisconnectReason? reason,
    int? protocolVersion,
    DiagnosticCapabilities? capabilities,
  }) => _record('connection', {
    ..._identity(hostKey, sessionKey),
    'state': state.name,
    if (reason != null) ...{'reason': reason.name, 'code': reason.code},
    if (protocolVersion != null &&
        protocolVersion > 0 &&
        protocolVersion <= 65535)
      'protocolVersion': protocolVersion,
    if (capabilities != null) 'capabilities': capabilities.toJson(),
  });

  /// Only client-created stream facts contribute detail. A server event can
  /// supply an existing reason code, but its payload never enters the log.
  void recordStreamDisconnect({
    required String hostKey,
    String? sessionKey,
    required HostEvent event,
  }) {
    final state = switch (event.type) {
      'disconnected' => DiagnosticConnectionState.disconnected,
      'unavailable' => DiagnosticConnectionState.unavailable,
      _ => null,
    };
    if (state == null) return;
    final details = event.streamDisconnect;
    final reason = DiagnosticDisconnectReason.fromWire(
      details?.reason ?? event.data['reason'],
    );
    final httpStatus = details?.httpStatus;
    final retryDelayMs = details?.retryDelayMs;
    _record('connection', {
      ..._identity(hostKey, sessionKey),
      'state': state.name,
      if (reason != null) ...{'reason': reason.name, 'code': reason.code},
      if (details != null) ...{
        'phase': details.phase.name,
        'wasReady': details.wasReady,
        if (details.transportCategory case final category?)
          'transportCategory': category.name,
      },
      if (httpStatus != null && httpStatus >= 100 && httpStatus <= 599)
        'httpStatus': httpStatus,
      // Production backoff is capped at five minutes. Do not show an
      // out-of-range duration as though it were the actual planned delay.
      if (retryDelayMs != null && retryDelayMs >= 0 && retryDelayMs <= 300000)
        'retryDelayMs': retryDelayMs,
    });
  }

  void recordRoute({
    required String hostKey,
    required ConnectionRouteState route,
  }) => _record('route', {..._identity(hostKey, null), 'state': route.name});

  void recordRouteFailure({
    required String hostKey,
    required ConnectionRouteFailure failure,
  }) => _record('routeFailure', {
    ..._identity(hostKey, null),
    'route': failure.route.name,
    'stage': failure.stage.name,
    'category': failure.category.name,
  });

  void recordReceipt({
    required String hostKey,
    String? sessionKey,
    required DiagnosticOperation operation,
    required DiagnosticReceiptOutcome outcome,
  }) => _record('receipt', {
    ..._identity(hostKey, sessionKey),
    'operation': operation.name,
    'outcome': outcome.name,
  });

  void recordLifecycle(DiagnosticLifecycleState state) =>
      _record('lifecycle', {'state': state.name});

  void recordError(
    Object error, {
    DiagnosticErrorSource source = DiagnosticErrorSource.framework,
    String? hostKey,
    String? sessionKey,
  }) {
    final code = _errorCode(error);
    _record('error', {
      ..._identity(hostKey, sessionKey),
      'source': source.name,
      'category': classifyError(error).name,
      if (code != null && _knownErrorCodes.containsKey(code)) 'code': code,
    });
  }

  // Only these codes may be retained. A response's arbitrary error field,
  // exception messages and request IDs are never included in the event.
  static const _knownErrorCodes = <String, DiagnosticErrorCategory>{
    'authentication_required': DiagnosticErrorCategory.authentication,
    'reauthentication_required': DiagnosticErrorCategory.authentication,
    'invalid_callback': DiagnosticErrorCategory.authentication,
    'access_ended': DiagnosticErrorCategory.authentication,
    'stream_authentication_unavailable': DiagnosticErrorCategory.authentication,
    'permission_denied': DiagnosticErrorCategory.permission,
    'stream_permission_unavailable': DiagnosticErrorCategory.permission,
    'request_timeout': DiagnosticErrorCategory.timeout,
    'stream_connect_timeout': DiagnosticErrorCategory.timeout,
    'stream_idle_timeout': DiagnosticErrorCategory.timeout,
    'connection_failed': DiagnosticErrorCategory.network,
    'stream_connection_failed': DiagnosticErrorCategory.network,
    'network_unknown': DiagnosticErrorCategory.network,
    'credential_storage_unavailable': DiagnosticErrorCategory.storage,
    'pending_storage_unavailable': DiagnosticErrorCategory.storage,
    'secure_storage_unavailable': DiagnosticErrorCategory.storage,
    'invalid_response': DiagnosticErrorCategory.invalidData,
    'response_unknown': DiagnosticErrorCategory.invalidData,
    'stream_invalid_event': DiagnosticErrorCategory.invalidData,
    'control_not_ready': DiagnosticErrorCategory.protocol,
    'incompatible_protocol': DiagnosticErrorCategory.protocol,
    'stream_recovery_failed': DiagnosticErrorCategory.protocol,
    'stream_stale_state': DiagnosticErrorCategory.protocol,
    'send_unavailable': DiagnosticErrorCategory.protocol,
    'stream_unavailable': DiagnosticErrorCategory.protocol,
    'stream_closed': DiagnosticErrorCategory.protocol,
    'stream_limit': DiagnosticErrorCategory.protocol,
    'stream_rate_limited': DiagnosticErrorCategory.protocol,
    'request_failed': DiagnosticErrorCategory.unknown,
    'outcome_unknown': DiagnosticErrorCategory.outcomeUnknown,
    'outcome_unconfirmed': DiagnosticErrorCategory.outcomeUnknown,
    'control_outcome_unconfirmed': DiagnosticErrorCategory.outcomeUnknown,
    'cancelled': DiagnosticErrorCategory.cancelled,
    'request_cancelled': DiagnosticErrorCategory.cancelled,
    'identity_changed': DiagnosticErrorCategory.cancelled,
    'client_closed': DiagnosticErrorCategory.cancelled,
  };

  static String? _errorCode(Object error) => switch (error) {
    ApiException(:final code) => code,
    AccountException(:final code) => code,
    TimeoutException(:final message)
        when const {
          'request_timeout',
          'stream_connect_timeout',
          'stream_idle_timeout',
        }.contains(message) =>
      message,
    _ => null,
  };

  /// This classifier never invokes error.toString(), even for unknown objects.
  static DiagnosticErrorCategory classifyError(Object error) {
    final known = _knownErrorCodes[_errorCode(error)];
    if (known != null) return known;
    if (error is HandshakeException) return DiagnosticErrorCategory.tls;
    if (error is TimeoutException) return DiagnosticErrorCategory.timeout;
    if (error is SocketException || error is http.ClientException) {
      return DiagnosticErrorCategory.network;
    }
    if (error is PlatformException) return DiagnosticErrorCategory.platform;
    if (error is FormatException) return DiagnosticErrorCategory.invalidData;
    if (error is Error) return DiagnosticErrorCategory.programming;
    return DiagnosticErrorCategory.unknown;
  }

  /// Clears the account scope and prevents correlating identifiers across it.
  void clear() {
    if (_disposed) return;
    _events.clear();
    _salt = _newSalt();
    _generation++;
    _notifyAfterBuild();
  }

  @override
  void dispose() {
    _disposed = true;
    _events.clear();
    _salt = [];
    super.dispose();
  }

  Map<String, Object> snapshot() => {
    'schemaVersion': 1,
    'generatedAt': _now().toUtc().toIso8601String(),
    'build': buildInfo.toJson(),
    'eventLimit': capacity,
    // Copies are detached, so callers cannot inject fields into retained events.
    'events': jsonDecode(jsonEncode(_events.toList())) as List,
  };

  String exportJson({
    List<HostRateDiagnostic> hostRateDiagnostics = const [],
    bool hostRateLimited = false,
  }) => const JsonEncoder.withIndent('  ').convert({
    ...snapshot(),
    if (hostRateLimited) 'hostRateDiagnosticsStatus': 'rate_limited',
    if (hostRateDiagnostics.isNotEmpty)
      'hostRateDiagnostics': [
        for (final row in hostRateDiagnostics)
          {
            'deviceId': _alias('device', [row.deviceId]),
            'category': row.category.name,
            'requests': row.requests,
            'rejected': row.rejected,
          },
      ],
  });
}

final appDiagnostics = AppDiagnostics();

// The process owns the global instance, including before the widget tree exists.
// Tests can override this Provider with an isolated log.
final diagnosticsProvider = Provider<AppDiagnostics>((ref) => appDiagnostics);
