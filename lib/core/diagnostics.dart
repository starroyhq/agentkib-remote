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
import 'package:shared_preferences/shared_preferences.dart';

import '../account/account_repository.dart';
import '../push/push_diagnostic.dart';

part 'diagnostics_send_failures.dart';

const _hostErrors = AgentKibRemoteContract.remoteErrorCodes;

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

enum DiagnosticConnectionChannel { host, catalog, conversation }

enum DiagnosticDisconnectReason {
  idleTimeout('stream_idle_timeout'),
  connectTimeout('stream_connect_timeout'),
  firstBytesTimeout('stream_first_bytes_timeout'),
  readinessTimeout('stream_readiness_timeout'),
  closed('stream_closed'),
  invalidEvent('stream_invalid_event'),
  unavailable.host('streamUnavailable'),
  connectionFailed('stream_connection_failed'),
  authenticationUnavailable('stream_authentication_unavailable'),
  permissionUnavailable('stream_permission_unavailable'),
  staleState('stream_stale_state'),
  recoveryFailed('stream_recovery_failed'),
  routeChanged('route_changed'),
  taskSummaryScopeChanged('task_summary_scope_changed'),

  /// 电脑以 HTTP 429 拒绝了事件流（流名额已满），客户端正在退避重试。
  streamLimit.host('streamLimit'),

  /// 电脑以 HTTP 429 拒绝了事件流，原因是这台设备每分钟的请求额度用完，
  /// 不是流名额；客户端同样退避重试。
  rateLimited('stream_rate_limited');

  const DiagnosticDisconnectReason(this._localCode) : _hostKey = null;
  const DiagnosticDisconnectReason.host(this._hostKey) : _localCode = null;
  final String? _localCode, _hostKey;
  String get code => _localCode ?? _hostErrors[_hostKey]!;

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

enum DiagnosticRequest {
  info,
  access,
  catalog,
  taskSummary,
  pendingControls,
  catalogStream,
  conversationStream,
  networkProbe,
  history,
  live,
  capabilities,
  settings,
  receipt,
  send,
  steer,
  enqueue,
  control;

  static DiagnosticRequest forSubmission(String operation) =>
      switch (operation) {
        'send' => send,
        'steer' => steer,
        'enqueue' || 'queue-add' => enqueue,
        _ => control,
      };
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
  rateLimited,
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

enum DiagnosticHostRatesStatus {
  budgetPaused,
  rateLimited;

  String get code => switch (this) {
    budgetPaused => 'budget_paused',
    rateLimited => _hostErrors['rateLimited']!,
  };
}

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
       buildNumber = _numericBuildNumber(buildNumber),
       appSha = _sha(appSha),
       componentSha = _sha(componentSha),
       systemVersion = _numericVersion(systemVersion);

  factory DiagnosticBuildInfo.environment() => DiagnosticBuildInfo(
    appVersion: const String.fromEnvironment('AGENTKIB_APP_VERSION'),
    buildNumber: const String.fromEnvironment('AGENTKIB_BUILD_NUMBER'),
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

  static const _buildInfoChannel = MethodChannel(
    'ai.agentkib.remote/build-info',
  );

  Future<DiagnosticBuildInfo> _withInstalledVersion() async {
    final Object? installed;
    try {
      installed = await _buildInfoChannel
          .invokeMethod<Object?>('read')
          .timeout(const Duration(seconds: 1));
    } on MissingPluginException {
      return this;
    } on PlatformException {
      return this;
    } on TimeoutException {
      return this;
    }
    if (installed is! Map) return this;
    final installedVersion = installed['appVersion'];
    final installedNumber = installed['buildNumber'];
    final version = _numericVersion(
      installedVersion is String ? installedVersion : '',
    );
    final number = _numericBuildNumber(
      installedNumber is String ? installedNumber : '',
    );
    return DiagnosticBuildInfo(
      appVersion: version == 'unknown' ? appVersion : version,
      buildNumber: number == 'unknown' ? buildNumber : number,
      appSha: appSha,
      componentSha: componentSha,
      system: system,
      systemVersion: systemVersion,
      mode: mode,
      environment: environment,
    );
  }

  static String _numericVersion(String value) =>
      RegExp(r'^\d{1,4}(?:\.\d{1,4}){0,3}$').hasMatch(value)
      ? value
      : 'unknown';
  static String _numericBuildNumber(String value) =>
      RegExp(r'^\d{1,10}$').hasMatch(value) ? value : 'unknown';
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

  static final _deviceKeys =
      AgentKibRemoteContract.remoteCapabilities['device']
          as Map<String, String>;
  static final _accessKeys =
      AgentKibRemoteContract.remoteCapabilities['access']
          as Map<String, String>;

  Map<String, Object> toJson() => {
    _deviceKeys['send']!: send,
    _deviceKeys['approve']!: approve,
    _deviceKeys['manage']!: manage,
    _deviceKeys['files']!: files,
    _deviceKeys['attachments']!: attachments,
    _deviceKeys['advancedControl']!: advancedControl,
    _deviceKeys['organize']!: organize,
    _deviceKeys['settings']!: settings,
    _deviceKeys['extendedApproval']!: extendedApproval,
    'experimentalEnabled': experimentalEnabled,
    _accessKeys['historySearch']!: historySearch,
  };
}

/// Diagnostic writes accept typed fields only. Exception messages, stack traces,
/// wire payloads and arbitrary field maps are deliberately not part of this API.
class AppDiagnostics extends ChangeNotifier {
  AppDiagnostics({
    DiagnosticBuildInfo? buildInfo,
    DateTime Function()? now,
    Future<SharedPreferences> Function()? loadStore,
  }) : _buildInfo = buildInfo ?? DiagnosticBuildInfo.environment(),
       _now = now ?? DateTime.now,
       _loadStore = loadStore;

  static const capacity = 200;
  static const _maxLegacyRetryMs = 5 * 60 * 1000;
  static const _maxDurationMs = 7 * 24 * 60 * 60 * 1000;
  static const _storageKey = 'diagnostics.events.v1';
  static const _sendFailureStorageKey = 'diagnostics.sendFailures.v1';
  static const _maxStoredLength = 256 * 1024;
  DiagnosticBuildInfo _buildInfo;
  DiagnosticBuildInfo get buildInfo => _buildInfo;
  final DateTime Function() _now;
  final Future<SharedPreferences> Function()? _loadStore;
  final Queue<Map<String, Object>> _events = Queue();
  final _sendFailures = _DiagnosticSendFailures();
  final _dirtyStorageKeys = <String>{};
  List<int> _salt = _newSalt();
  SharedPreferences? _store;
  Future<void>? _initialization, _saving;
  Timer? _sendFailureExpiry;
  int _generation = 0;
  int _attemptSerial = 0;
  bool _notificationQueued = false;
  bool _disposed = false;
  int get generation => _generation;
  int get length => _events.length;
  bool get hasEvents => _events.isNotEmpty || !_sendFailures.isEmpty;

  /// Read the version of the installed package before the first screen.
  Future<void> readInstalledBuildInfo() async {
    final info = await _buildInfo._withInstalledVersion();
    if (!_disposed) _buildInfo = info;
  }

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
    final now = _now().toUtc();
    if (_events.length == capacity) _events.removeFirst();
    final event = {'at': now.toIso8601String(), 'kind': kind, ...fields};
    _events.add(event);
    if (_DiagnosticSendFailures.includes(event)) {
      _expireSendFailures(now);
      _sendFailures.add(event, now);
      _scheduleSendFailureExpiry(now);
      _scheduleSave(_sendFailureStorageKey);
    }
    _notifyAfterBuild();
    _scheduleSave(_storageKey);
  }

  /// Restores the previous process's anonymized events before early events
  /// from this process. A clear during startup also clears the stored log.
  Future<void> initialize() => _initialization ??= _restore();

  Future<void> _restore() async {
    final load = _loadStore;
    if (load == null) return;
    try {
      final store = await load();
      if (_disposed) return;
      _store = store;
      if (_generation == 0) {
        final stored = _readStoredEvents(store, _storageKey, _maxStoredLength);
        final restored = stored
            .skip(max(0, stored.length - capacity))
            .map(_safeStoredEvent)
            .whereType<Map<String, Object>>()
            .toList(growable: false);
        // Early events in this process take precedence over restored ones.
        for (final event in restored.reversed.take(capacity - _events.length)) {
          _events.addFirst(event);
        }
        final now = _now().toUtc();
        _sendFailures.restore(
          _readStoredEvents(
            store,
            _sendFailureStorageKey,
            _DiagnosticSendFailures.maxBytes,
          ).map(_safeStoredEvent).whereType<Map<String, Object>>(),
          now,
        );
        _scheduleSendFailureExpiry(now);
        if (restored.isNotEmpty || !_sendFailures.isEmpty) _notifyAfterBuild();
      }
      _scheduleSave(_storageKey);
      if (store.containsKey(_sendFailureStorageKey) || !_sendFailures.isEmpty) {
        _scheduleSave(_sendFailureStorageKey);
      }
    } catch (_) {
      // A missing store or damaged diagnostic file cannot block startup.
    }
  }

  List<Object?> _readStoredEvents(
    SharedPreferences store,
    String key,
    int maxBytes,
  ) {
    try {
      final raw = store.getString(key);
      if (raw != null &&
          raw.length <= maxBytes &&
          utf8.encode(raw).length <= maxBytes) {
        final decoded = jsonDecode(raw);
        if (decoded is List) return decoded;
      }
    } catch (_) {
      // The other diagnostic key can still be restored.
    }
    return const [];
  }

  void _expireSendFailures(DateTime now) {
    if (_sendFailures.expire(now)) {
      _notifyAfterBuild();
      _scheduleSave(_sendFailureStorageKey);
    }
  }

  void _scheduleSendFailureExpiry(DateTime now) {
    _sendFailureExpiry?.cancel();
    // In-memory logs are pruned on use. The timer also expires persisted data.
    final nextExpiry = _store == null ? null : _sendFailures.nextExpiry;
    _sendFailureExpiry = nextExpiry == null
        ? null
        : Timer(nextExpiry.difference(now), () {
            final current = _now().toUtc();
            _expireSendFailures(current);
            _scheduleSendFailureExpiry(current);
          });
  }

  void _scheduleSave(String key) {
    final store = _store;
    if (_disposed || store == null) return;
    _dirtyStorageKeys.add(key);
    if (_saving != null) return;
    _saving =
        Future<void>.microtask(() async {
          while (_dirtyStorageKeys.isNotEmpty && !_disposed) {
            final key = _dirtyStorageKeys.first;
            _dirtyStorageKeys.remove(key);
            try {
              final value = key == _sendFailureStorageKey
                  ? _sendFailures.encoded
                  : _events.isEmpty
                  ? null
                  : jsonEncode(_events.toList());
              if (value == null) {
                await store.remove(key);
              } else {
                await store.setString(key, value);
              }
            } catch (_) {
              // Keep the in-memory log available if the local write fails.
            }
          }
        }).whenComplete(() {
          _saving = null;
          if (_dirtyStorageKeys.isNotEmpty) {
            _scheduleSave(_dirtyStorageKeys.first);
          }
        });
  }

  // Restoring is a separate trust boundary from typed event producers. Keep
  // only the fixed fields and codes that could be recorded in this process.
  static Map<String, Object>? _safeStoredEvent(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final at = value['at'], kind = value['kind'];
    if (at is! String ||
        at.length > 30 ||
        !at.endsWith('Z') ||
        DateTime.tryParse(at)?.toIso8601String() != at ||
        kind is! String) {
      return null;
    }
    final event = <String, Object>{'at': at, 'kind': kind};
    bool enumField(String key, List<Enum> choices) {
      final raw = value[key];
      if (raw is! String || !choices.any((member) => member.name == raw)) {
        return false;
      }
      event[key] = raw;
      return true;
    }

    void intField(String key, int minimum, int maximum) {
      final raw = value[key];
      if (raw is int && raw >= minimum && raw <= maximum) event[key] = raw;
    }

    if (kind != 'lifecycle') {
      final computer = value['computer'], session = value['session'];
      if (computer is String && _storedComputer.hasMatch(computer)) {
        event['computer'] = computer;
        if (session is String && _storedSession.hasMatch(session)) {
          event['session'] = session;
        }
      }
    }
    switch (kind) {
      case 'connection':
        if (!enumField('state', DiagnosticConnectionState.values)) return null;
        final code = value['code'];
        final reason = DiagnosticDisconnectReason.fromWire(code);
        if (reason != null) {
          event['code'] = reason.code;
          event['reason'] = reason.name;
        } else if (code is String && _isKnownErrorCode(code)) {
          event['code'] = code;
        }
        if (value['attempt'] case final String attempt
            when _storedAttempt.hasMatch(attempt)) {
          event['attempt'] = attempt;
          enumField('channel', DiagnosticConnectionChannel.values);
          enumField('route', const [
            ConnectionRouteState.lan,
            ConnectionRouteState.public,
          ]);
          intField('elapsedMs', 0, _maxDurationMs);
        }
        enumField('phase', StreamDisconnectPhase.values);
        enumField('transportCategory', ConnectionRouteFailureCategory.values);
        if (value['wasReady'] case final bool ready) event['wasReady'] = ready;
        intField('protocolVersion', 1, 65535);
        intField('httpStatus', 100, 599);
        enumField('request', DiagnosticRequest.values);
        intField(
          'retryDelayMs',
          0,
          event.containsKey('attempt') ? _maxDurationMs : _maxLegacyRetryMs,
        );
        if (value['capabilities'] case final Map raw) {
          event['capabilities'] = {
            for (final key in const DiagnosticCapabilities().toJson().keys)
              if (raw[key] case final bool enabled) key: enabled,
          };
        }
      case 'route':
        if (!enumField('state', ConnectionRouteState.values)) return null;
      case 'routeFailure':
        if (!enumField('route', ConnectionRouteState.values) ||
            !enumField('stage', ConnectionRouteFailureStage.values) ||
            !enumField('category', ConnectionRouteFailureCategory.values)) {
          return null;
        }
      case 'receipt':
        if (!enumField('operation', DiagnosticOperation.values) ||
            !enumField('outcome', DiagnosticReceiptOutcome.values)) {
          return null;
        }
      case 'lifecycle':
        if (!enumField('state', DiagnosticLifecycleState.values)) return null;
      case 'error':
        if (!enumField('source', DiagnosticErrorSource.values) ||
            !enumField('category', DiagnosticErrorCategory.values)) {
          return null;
        }
        final code = value['code'];
        if (code is String && _isKnownErrorCode(code)) {
          event['code'] = code;
          if (_knownErrorCodes[code] case final category?) {
            event['category'] = category.name;
          }
        }
        intField('httpStatus', 100, 599);
        enumField('request', DiagnosticRequest.values);
      default:
        return null;
    }
    return event;
  }

  static final _storedComputer = RegExp(r'^computer-[a-f0-9]{16}$');
  static final _storedSession = RegExp(r'^session-[a-f0-9]{16}$');
  static final _storedAttempt = RegExp(r'^attempt-[a-f0-9]{16}$');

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

  int nextConnectionAttempt() => ++_attemptSerial;

  /// The attempt number is local to this process and is exported as an alias.
  void recordConnectionAttempt({
    required int attemptId,
    required String hostKey,
    String? sessionKey,
    required DiagnosticConnectionChannel channel,
    required DiagnosticConnectionState state,
    required StreamDisconnectPhase phase,
    required ConnectionRouteState route,
    required int elapsedMs,
    Object? error,
    String? reason,
    int? httpStatus,
    int? retryDelayMs,
    DiagnosticRequest? request,
  }) {
    final code = reason ?? (error == null ? null : _errorCode(error));
    final status =
        httpStatus ?? (error is ApiException ? error.statusCode : null);
    final disconnect = DiagnosticDisconnectReason.fromWire(code);
    _record('connection', {
      ..._identity(hostKey, sessionKey),
      'attempt': _alias('attempt', ['$attemptId']),
      'channel': channel.name,
      'state': state.name,
      'phase': phase.name,
      if (route != ConnectionRouteState.recovering) 'route': route.name,
      if (elapsedMs >= 0 && elapsedMs <= _maxDurationMs) 'elapsedMs': elapsedMs,
      if (disconnect != null) ...{
        'reason': disconnect.name,
        'code': disconnect.code,
      } else if (code != null && _isKnownErrorCode(code))
        'code': code
      else if (state == DiagnosticConnectionState.disconnected ||
          state == DiagnosticConnectionState.unavailable)
        'code': 'connection_attempt_failed',
      if (status != null && status >= 100 && status <= 599)
        'httpStatus': status,
      if (request != null) 'request': request.name,
      if (retryDelayMs != null &&
          retryDelayMs >= 0 &&
          retryDelayMs <= _maxDurationMs)
        'retryDelayMs': retryDelayMs,
    });
  }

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
    final code = details?.reason ?? event.data['reason'];
    final reason = DiagnosticDisconnectReason.fromWire(code);
    final httpStatus = details?.httpStatus;
    final retryDelayMs = details?.retryDelayMs;
    _record('connection', {
      ..._identity(hostKey, sessionKey),
      'state': state.name,
      'request':
          (sessionKey == null
                  ? DiagnosticRequest.catalogStream
                  : DiagnosticRequest.conversationStream)
              .name,
      if (reason != null) ...{
        'reason': reason.name,
        'code': reason.code,
      } else if (code is String && _isKnownErrorCode(code))
        'code': code,
      if (details != null) ...{
        'phase': details.phase.name,
        'wasReady': details.wasReady,
        if (details.transportCategory case final category?)
          'transportCategory': category.name,
      },
      if (httpStatus != null && httpStatus >= 100 && httpStatus <= 599)
        'httpStatus': httpStatus,
      if (retryDelayMs != null &&
          retryDelayMs >= 0 &&
          retryDelayMs <= _maxLegacyRetryMs)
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
    DiagnosticRequest? request,
    String? hostKey,
    String? sessionKey,
  }) {
    final refusalReason = switch (error) {
      ApiException(
        controlOutcome: 'not-dispatched',
        reason: final String reason,
      )
          when request == DiagnosticRequest.send &&
              _registeredHostCodes.contains(reason) =>
        reason,
      _ => null,
    };
    final code = refusalReason ?? _errorCode(error);
    final status = switch (error) {
      ApiException(:final statusCode) => statusCode,
      AccountException(:final status) => status,
      _ => null,
    };
    _record('error', {
      ..._identity(hostKey, sessionKey),
      'source': source.name,
      'category': classifyError(error).name,
      if (request != null) 'request': request.name,
      if (code != null && _isKnownErrorCode(code)) 'code': code,
      if (status != null && status >= 100 && status <= 599)
        'httpStatus': status,
    });
  }

  // Only these codes may be retained. A response's arbitrary error field,
  // exception messages and request IDs are never included in the event.
  static final _knownErrorCodes = <String, DiagnosticErrorCategory>{
    'authentication_required': DiagnosticErrorCategory.authentication,
    'reauthentication_required': DiagnosticErrorCategory.authentication,
    'invalid_callback': DiagnosticErrorCategory.authentication,
    _hostErrors['accessEnded']!: DiagnosticErrorCategory.authentication,
    'stream_authentication_unavailable': DiagnosticErrorCategory.authentication,
    _hostErrors['permissionDenied']!: DiagnosticErrorCategory.permission,
    'stream_permission_unavailable': DiagnosticErrorCategory.permission,
    'request_timeout': DiagnosticErrorCategory.timeout,
    'stream_connect_timeout': DiagnosticErrorCategory.timeout,
    'stream_first_bytes_timeout': DiagnosticErrorCategory.timeout,
    'stream_readiness_timeout': DiagnosticErrorCategory.timeout,
    'stream_idle_timeout': DiagnosticErrorCategory.timeout,
    _hostErrors['connectionFailed']!: DiagnosticErrorCategory.network,
    'connection_attempt_failed': DiagnosticErrorCategory.unknown,
    'stream_connection_failed': DiagnosticErrorCategory.network,
    'network_unknown': DiagnosticErrorCategory.network,
    'credential_storage_unavailable': DiagnosticErrorCategory.storage,
    _hostErrors['pendingStorageUnavailable']!: DiagnosticErrorCategory.storage,
    'secure_storage_unavailable': DiagnosticErrorCategory.storage,
    'invalid_response': DiagnosticErrorCategory.invalidData,
    'response_unknown': DiagnosticErrorCategory.invalidData,
    'stream_invalid_event': DiagnosticErrorCategory.invalidData,
    'control_not_ready': DiagnosticErrorCategory.protocol,
    _hostErrors['incompatibleProtocol']!: DiagnosticErrorCategory.protocol,
    'stream_recovery_failed': DiagnosticErrorCategory.protocol,
    'stream_stale_state': DiagnosticErrorCategory.protocol,
    'send_unavailable': DiagnosticErrorCategory.protocol,
    _hostErrors['streamUnavailable']!: DiagnosticErrorCategory.protocol,
    'stream_closed': DiagnosticErrorCategory.protocol,
    _hostErrors['streamLimit']!: DiagnosticErrorCategory.protocol,
    'request_budget_paused': DiagnosticErrorCategory.rateLimited,
    _hostErrors['rateLimited']!: DiagnosticErrorCategory.rateLimited,
    'stream_rate_limited': DiagnosticErrorCategory.rateLimited,
    _hostErrors['requestFailed']!: DiagnosticErrorCategory.unknown,
    _hostErrors['outcomeUnknown']!: DiagnosticErrorCategory.outcomeUnknown,
    'outcome_unconfirmed': DiagnosticErrorCategory.outcomeUnknown,
    'control_outcome_unconfirmed': DiagnosticErrorCategory.outcomeUnknown,
    'cancelled': DiagnosticErrorCategory.cancelled,
    'request_cancelled': DiagnosticErrorCategory.cancelled,
    'identity_changed': DiagnosticErrorCategory.cancelled,
    'client_closed': DiagnosticErrorCategory.cancelled,
  };

  static final _registeredHostCodes = _hostErrors.values.toSet();

  static bool _isKnownErrorCode(String code) =>
      _knownErrorCodes.containsKey(code) || _registeredHostCodes.contains(code);

  static String? _errorCode(Object error) => switch (error) {
    ApiException(statusCode: 429, :final code) when !_isKnownErrorCode(code) =>
      _hostErrors['rateLimited']!,
    ApiException(:final code) => code,
    AccountException(:final code) => code,
    TimeoutException(:final message)
        when const {
          'request_timeout',
          'stream_connect_timeout',
          'stream_first_bytes_timeout',
          'stream_readiness_timeout',
          'stream_idle_timeout',
        }.contains(message) =>
      message,
    _ => null,
  };

  /// This classifier never invokes error.toString(), even for unknown objects.
  static DiagnosticErrorCategory classifyError(Object error) {
    final known = _knownErrorCodes[_errorCode(error)];
    if (known != null) return known;
    if (error is ApiException && error.statusCode == 429) {
      return DiagnosticErrorCategory.rateLimited;
    }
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
    _sendFailures.clear();
    _sendFailureExpiry?.cancel();
    _sendFailureExpiry = null;
    _salt = _newSalt();
    _generation++;
    _notifyAfterBuild();
    _scheduleSave(_sendFailureStorageKey);
    _scheduleSave(_storageKey);
  }

  /// Clears recorded events and returns an in-memory snapshot for immediate
  /// user-initiated undo within the same scope.
  DiagnosticUndoSnapshot? clearWithUndo() {
    if (_disposed || !hasEvents) return null;
    final savedEvents = [
      for (final event in _events) Map<String, Object>.of(event),
    ];
    final encodedFailures = _sendFailures.encoded;
    final savedFailures = encodedFailures == null
        ? const <Map<String, Object>>[]
        : (jsonDecode(encodedFailures) as List)
              .whereType<Map>()
              .map((entry) => entry.cast<String, Object>())
              .toList(growable: false);
    final savedSalt = List<int>.of(_salt, growable: false);
    clear();
    return DiagnosticUndoSnapshot._(
      events: savedEvents,
      sendFailures: savedFailures,
      salt: savedSalt,
      clearGeneration: _generation,
    );
  }

  /// Restores a snapshot captured by [clearWithUndo] if no subsequent clear or
  /// account scope reset has superseded it.
  void restoreUndo(DiagnosticUndoSnapshot snapshot) {
    if (_disposed || _generation != snapshot.clearGeneration) return;
    final addedSinceClear = _events.toList(growable: false);
    _events.clear();
    final combined = [...snapshot.events, ...addedSinceClear];
    final start = combined.length > capacity ? combined.length - capacity : 0;
    for (var i = start; i < combined.length; i++) {
      _events.add(combined[i]);
    }
    final now = _now().toUtc();
    _sendFailures.restore(snapshot.sendFailures, now);
    _scheduleSendFailureExpiry(now);
    _salt = List<int>.of(snapshot.salt, growable: false);
    _generation++;
    _notifyAfterBuild();
    _scheduleSave(_sendFailureStorageKey);
    _scheduleSave(_storageKey);
  }

  @override
  void dispose() {
    _disposed = true;
    _events.clear();
    _sendFailures.clear();
    _sendFailureExpiry?.cancel();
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
    DiagnosticHostRatesStatus? hostRateStatus,
    PushDiagnosticsSnapshot? pushDiagnostics,
  }) {
    final now = _now().toUtc();
    _expireSendFailures(now);
    _scheduleSendFailureExpiry(now);
    final failures = _sendFailures.encoded;
    return const JsonEncoder.withIndent('  ').convert({
      ...snapshot(),
      if (failures != null) 'sendFailureEvents': jsonDecode(failures),
      if (pushDiagnostics != null) 'push': pushDiagnostics.toJson(),
      if (hostRateStatus != null)
        'hostRateDiagnosticsStatus': hostRateStatus.code,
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
}

/// Detached diagnostic event snapshot used for immediate user-initiated undo
/// after clearing events within the same account scope.
final class DiagnosticUndoSnapshot {
  const DiagnosticUndoSnapshot._({
    required this.events,
    required this.sendFailures,
    required this.salt,
    required this.clearGeneration,
  });

  final List<Map<String, Object>> events;
  final List<Map<String, Object>> sendFailures;
  final List<int> salt;
  final int clearGeneration;
}

final appDiagnostics = AppDiagnostics(loadStore: SharedPreferences.getInstance);

// The process owns the global instance, including before the widget tree exists.
// Tests can override this Provider with an isolated log.
final diagnosticsProvider = Provider<AppDiagnostics>((ref) => appDiagnostics);
