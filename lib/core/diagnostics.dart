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
import 'config.dart';
import 'secret_store.dart';

part 'diagnostics_alias_table.dart';
part 'diagnostics_alias_storage.dart';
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

typedef DiagnosticExport = ({
  String document,
  bool Function() isCurrent,
  Duration? Function() timeUntilExpiry,
});

typedef _StartupRevocationEvidence = ({
  int count,
  int generation,
  bool Function() loginIsCurrent,
});

class _DiagnosticLoginRetirement {
  _DiagnosticLoginRetirement(this._releaseLogin);

  final Future<bool> Function() _releaseLogin;
  Future<bool>? _attempt;
  bool _released = false;

  Future<bool> release() {
    if (_released) return Future.value(true);
    return _attempt ??= Future<bool>.sync(_releaseLogin)
        .then((removed) => _released = removed, onError: (Object _) => false)
        .whenComplete(() => _attempt = null);
  }
}

/// Available only from access verified on the connection that owns the event.
class DiagnosticComputerScope {
  DiagnosticComputerScope._(
    this._owner,
    this._client,
    this._origin,
    this._identity,
    this._generation,
    this._pairingFence,
  );

  final AppDiagnostics _owner;
  final AgentKibClient _client;
  final String _origin;
  final _DiagnosticPairingIdentity? _identity;
  final int _generation, _pairingFence;
  bool _active = true;
}

/// Diagnostic writes accept typed fields only. Exception messages, stack traces,
/// wire payloads and arbitrary field maps are deliberately not part of this API.
class AppDiagnostics extends ChangeNotifier {
  AppDiagnostics({
    DiagnosticBuildInfo? buildInfo,
    DateTime Function()? now,
    Future<SharedPreferences> Function()? loadStore,
    SecretStore? secretStore,
    // Direct unit instances may exercise storage without an account service.
    Future<DiagnosticStoredLogin> Function()? loadDiagnosticLogin,
  }) : _buildInfo = buildInfo ?? DiagnosticBuildInfo.environment(),
       _now = now ?? DateTime.now,
       _loadStore = loadStore,
       _loadDiagnosticLogin = loadDiagnosticLogin,
       _aliasStorage = _DiagnosticAliasStorage(secretStore);

  static const capacity = 200;
  static const _maxLegacyRetryMs = 5 * 60 * 1000;
  static const _maxDurationMs = 7 * 24 * 60 * 60 * 1000;
  static const _storageKey = 'diagnostics.events.v1';
  static const _sendFailureStorageKey = 'diagnostics.sendFailures.v1';
  static const _maxStoredLength = 256 * 1024;
  static const _clearWarningDelay = Duration(seconds: 5);
  DiagnosticBuildInfo _buildInfo;
  DiagnosticBuildInfo get buildInfo => _buildInfo;
  final DateTime Function() _now;
  final Future<SharedPreferences> Function()? _loadStore;
  final Future<DiagnosticStoredLogin> Function()? _loadDiagnosticLogin;
  final _DiagnosticAliasStorage _aliasStorage;
  _DiagnosticAliasTable _aliases = _DiagnosticAliasTable();
  var _computerScopes = Expando<DiagnosticComputerScope>();
  final _confirmedComputers = <String, _DiagnosticPairingIdentity>{};
  final _pairingFences = <String, int>{};
  final _processComputers = <String, String>{};
  final _attemptComputers = <String, String>{};
  final _linkableStarts = <String, (String, Map<String, Object>)>{};
  final Queue<Map<String, Object>> _events = Queue();
  final _restoredEvents = Set<Map<String, Object>>.identity();
  final _sendFailures = _DiagnosticSendFailures();
  List<int> _salt = _newSalt();
  SharedPreferences? _store;
  Future<void>? _initialization, _saving;
  Future<bool>? _pendingStorageClear;
  Future<bool>? _latestClearFence;
  _DiagnosticLoginRetirement? _loginRetirement;
  int _checkpointResetEpoch = 0;
  int? _revokedCount;
  ({int firstCount, int latestCount, int generation})? _startupRevocations;
  ({
    DiagnosticAccountDirectory read,
    int generation,
    Completer<DiagnosticDirectoryResult> result,
  })?
  _startupAccountDirectory;
  _StartupRevocationEvidence? _startupIndependentRevocations;
  _StartupRevocationEvidence? _startupUncoveredRevocations;
  _StartupRevocationEvidence? _startupLowestCompleteCount;
  int? _retiredStartupPositiveRows;
  Timer? _sendFailureExpiry, _aliasExpiry, _clearWarning;
  DateTime? _aliasExpiryAt, _lastAliasTime;
  Stopwatch? _clearWait;
  bool _storageDirty = false;
  bool _aliasRestoreComplete = false;
  bool _allowAccountAliases = true;
  bool _freshDiagnosticLogin = false;
  bool _isolatePreviousBoot = false;
  bool _acceptedDiagnosticLogin = false;
  bool _clearInProgress = false;
  bool _clearFailed = false;
  bool _pairingErasurePending = false;
  int _pairingGeneration = 0;
  int _exportEpoch = 0;
  int _generation = 0;
  int _attemptSerial = 0;
  bool _notificationQueued = false;
  bool _disposed = false;
  int get generation => _generation;
  int get pairingGeneration => _pairingGeneration;
  int get length => _events.length;
  bool get hasEvents => _events.isNotEmpty || !_sendFailures.isEmpty;
  bool get canClear =>
      hasEvents ||
      _aliases.groups.isNotEmpty ||
      _aliasStorage.mayContainAliases ||
      clearFailed;
  bool get clearInProgress => _clearInProgress && !_clearWaitExpired;
  bool get clearFailed => _clearFailed || _clearWaitExpired;
  bool get _clearWaitExpired =>
      _clearInProgress &&
      (_clearWait?.elapsed ?? Duration.zero) >= _clearWarningDelay;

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

  bool get _canGroupComputers =>
      _aliasRestoreComplete &&
      _aliasStorage.ready &&
      _aliasStorage.logsAccessible &&
      !_clearInProgress &&
      !_clearFailed &&
      !_disposed;

  DiagnosticComputerScope? computerScope(AgentKibClient? client) {
    final scope = client == null ? null : _computerScopes[client];
    return scope != null && _ownsComputer(scope) ? scope : null;
  }

  /// Holds the boundary of an operation even when access is unverified.
  DiagnosticComputerScope captureComputer(AgentKibClient client) {
    final origin = client.connection.baseUri.origin;
    return computerScope(client) ??
        DiagnosticComputerScope._(
          this,
          client,
          origin,
          null,
          _generation,
          _pairingFences[origin] ?? 0,
        );
  }

  bool _sameRecordingScope(DiagnosticComputerScope scope, String? origin) =>
      identical(scope._owner, this) &&
      scope._origin == origin &&
      scope._generation == _generation &&
      scope._pairingFence == (_pairingFences[origin] ?? 0);

  bool _ownsComputer(DiagnosticComputerScope scope) {
    final identity = scope._identity;
    return identity != null &&
        scope._active &&
        _sameRecordingScope(scope, identity.origin) &&
        _approvedForDiagnostics(scope._client, identity.deviceId) &&
        _confirmedComputers[identity.origin] == identity;
  }

  static bool _approvedForDiagnostics(AgentKibClient client, String deviceId) {
    try {
      final access = client.accessState;
      return access?.approved == true && access?.device?.id == deviceId;
    } on FormatException {
      return false;
    }
  }

  /// The caller has checked the current login, or established that the pairing
  /// is independent. Only the client that obtained approval may provide it.
  DiagnosticComputerScope? verifyComputer(
    AgentKibClient client, {
    required String deviceId,
    required ({String accountId, String sessionId})? login,
    int? attemptId,
  }) {
    if (_disposed ||
        !_approvedForDiagnostics(client, deviceId) ||
        deviceId.trim().isEmpty ||
        login != null && (login.accountId.isEmpty || login.sessionId.isEmpty)) {
      return null;
    }
    final origin = client.connection.baseUri.origin;
    final identity = (origin: origin, deviceId: deviceId, login: login);
    final previous = _confirmedComputers[origin];
    if (previous != null && previous != identity) invalidateComputer(origin);
    _confirmedComputers[origin] = identity;
    final scope =
        computerScope(client) ??
        (_computerScopes[client] = DiagnosticComputerScope._(
          this,
          client,
          origin,
          identity,
          _generation,
          _pairingFences[origin] ?? 0,
        ));
    final now = _now().toUtc();
    if (_canGroupComputers &&
        (login == null || _allowAccountAliases) &&
        _pruneAliases(now)) {
      final matched = _markVerified(identity, now);
      if (!matched && previous != identity) _retireUnverifiedPairings(now);
      if (attemptId != null) {
        final attempt = _alias('attempt', ['$attemptId']);
        if (_linkableStarts.containsKey(attempt)) {
          _computerAlias(origin, scope, attempt, now);
          _notifyAfterBuild();
          _scheduleSave();
        }
      }
    }
    return scope;
  }

  void suspendComputer(AgentKibClient client) {
    _computerScopes[client]?._active = false;
  }

  void invalidateComputer(String origin) =>
      unawaited(_invalidateComputer(origin));

  Future<void> _invalidateComputer(String origin) async {
    if (_disposed) return;
    _pairingFences[origin] = (_pairingFences[origin] ?? 0) + 1;
    _pairingGeneration++;
    _confirmedComputers.remove(origin);
    _processComputers.remove(origin);
    // A row awaiting renewed proof has no readable origin. In that case
    // discard it, even if some of those rows could belong to another host.
    _aliases.groups.removeWhere(
      (group) => group.verified == null || group.verified!.origin == origin,
    );
    final erased = _persistPairingRetirement(_now().toUtc());
    // Also change the retained log so a leftover table cannot match the old
    // checksum when a replacement pairing has the same identity fields.
    recordConnection(
      hostKey: origin,
      state: DiagnosticConnectionState.accessChanged,
    );
    await erased;
  }

  /// A pairing POST may succeed even when the following access read fails.
  /// Fence the old binding first, including a bounded local write attempt.
  Future<void> invalidateBeforePairing(String origin) => _invalidateComputer(
    origin,
  ).timeout(const Duration(seconds: 2), onTimeout: () {});

  Future<void> _persistPairingRetirement(DateTime now) async {
    _pairingErasurePending = true;
    _aliasesPruned(now);
    if (_loadStore != null && _aliasStorage.mayContainAliases) {
      await _aliasStorage.retireBeforePairing(now);
    }
  }

  void _retireUnverifiedPairings(DateTime now) {
    final count = _aliases.groups.length;
    // Without a matching full proof, an unverified row could belong to the
    // superseded pairing. Retire it without indexing addresses on disk.
    _aliases.groups.removeWhere((group) => group.verified == null);
    if (_aliases.groups.length != count) {
      unawaited(_persistPairingRetirement(now));
    }
  }

  bool _markVerified(_DiagnosticPairingIdentity identity, DateTime now) {
    final matches = _aliases.groups
        .where((group) => group.matches(identity))
        .toList();
    if (matches.length > 1) {
      _aliases.groups.removeWhere(matches.contains);
      unawaited(_persistPairingRetirement(now));
      return false;
    }
    final group = matches.singleOrNull;
    if (group == null) return false;
    if (group.verified != identity) {
      group.verified = identity;
      _notifyAfterBuild();
    }
    return true;
  }

  Set<String> _retainedComputers() => {
    for (final event in _events)
      if (event['computer'] case final String alias) alias,
    ..._sendFailures.computers,
  };

  Set<String> _occupiedComputers() => {
    ..._retainedComputers(),
    ..._processComputers.values,
    ..._attemptComputers.values,
    for (final group in _aliases.groups) ...group.members,
    for (final group in _aliases.groups) ?group.processAlias,
  };

  static String _randomComputer(Set<String> occupied) {
    final random = Random.secure();
    while (true) {
      final suffix = List.generate(
        8,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      final alias = 'computer-$suffix';
      if (occupied.add(alias)) return alias;
    }
  }

  String _processComputer(String origin, String? attempt) {
    if (attempt == null) {
      return _processComputers.putIfAbsent(
        origin,
        () => _randomComputer(_occupiedComputers()),
      );
    }
    final alias = _attemptComputers.putIfAbsent(
      attempt,
      () => _randomComputer(_occupiedComputers()),
    );
    if (_attemptComputers.length > capacity) {
      _attemptComputers.remove(_attemptComputers.keys.first);
    }
    return alias;
  }

  String? _computerAlias(
    String hostKey,
    DiagnosticComputerScope? scope,
    String? linkableAttempt,
    DateTime now,
  ) {
    if (scope == null ||
        scope._origin != hostKey ||
        !_ownsComputer(scope) ||
        !_canGroupComputers ||
        !_pruneAliases(now)) {
      return null;
    }
    final identity = scope._identity!;
    if (identity.login != null && !_allowAccountAliases) return null;
    final eligible = _linkableStarts.remove(linkableAttempt);
    final start = eligible?.$1 == hostKey ? eligible?.$2 : null;
    final startedAt = start == null
        ? null
        : DateTime.parse(start['at'] as String);
    final usableStart =
        startedAt != null &&
        !startedAt.isAfter(now) &&
        now.isBefore(startedAt.add(_DiagnosticAliasTable.retention));
    final known = _aliases.groups
        .where((group) => group.verified == identity)
        .firstOrNull;
    final group =
        known ??
        _DiagnosticAliasGroup.newWindow(
          identity,
          usableStart ? startedAt : now,
        );
    if (known == null) _aliases.groups.add(group);
    final alias = group.processAlias ??= _randomComputer(_occupiedComputers());
    group.members.add(alias);
    if (usableStart && !startedAt.isBefore(group.startedAt)) {
      start!['computer'] = alias;
    }
    return alias;
  }

  bool _pruneAliases(DateTime now) {
    final last = _lastAliasTime;
    if (last != null && now.isBefore(last)) {
      _discardAliasGroups();
      _linkableStarts.clear();
      return false;
    }
    _lastAliasTime = now;
    if (_aliases.groups.isNotEmpty &&
        _aliases.prune(now, _retainedComputers())) {
      _aliasesPruned(now);
    }
    _scheduleAliasExpiry(now);
    return true;
  }

  void _discardAliasGroups() {
    if (_aliases.groups.isEmpty) return;
    _aliases.groups.clear();
    _aliasesPruned(_now().toUtc());
  }

  void _aliasesPruned(DateTime now) {
    _exportEpoch++;
    _linkableStarts.clear();
    _scheduleAliasExpiry(now);
    _notifyAfterBuild();
    _scheduleSave();
  }

  void _scheduleAliasExpiry(DateTime now) {
    final expiry = _aliases.nextExpiry;
    if (_aliasExpiryAt == expiry) return;
    _aliasExpiry?.cancel();
    _aliasExpiryAt = expiry;
    _aliasExpiry = expiry == null
        ? null
        : Timer(expiry.difference(now), () {
            _aliasExpiryAt = null;
            _pruneAliases(_now().toUtc());
          });
  }

  Map<String, Object> _identity(
    String? hostKey,
    String? sessionKey,
    DiagnosticComputerScope? computer,
    DateTime now, {
    String? attempt,
    bool verifyStart = false,
  }) => {
    if (hostKey != null)
      'computer':
          _computerAlias(
            hostKey,
            computer,
            verifyStart ? attempt : null,
            now,
          ) ??
          _processComputer(hostKey, attempt),
    if (hostKey != null && sessionKey != null)
      'session': _alias('session', [hostKey, sessionKey]),
  };

  void _record(
    String kind,
    Map<String, Object> fields, {
    String? linkableStart,
    String? hostKey,
    String? sessionKey,
    DiagnosticComputerScope? computer,
    String? attempt,
    bool verifyStart = false,
  }) {
    if (_disposed ||
        computer != null && !_sameRecordingScope(computer, hostKey)) {
      return;
    }
    final now = _now().toUtc();
    final identity = _identity(
      hostKey,
      sessionKey,
      computer,
      now,
      attempt: attempt,
      verifyStart: verifyStart,
    );
    if (_events.length == capacity) {
      final removed = _events.removeFirst();
      _restoredEvents.remove(removed);
      final attempt = removed['attempt'];
      if (identical(_linkableStarts[attempt]?.$2, removed)) {
        _linkableStarts.remove(attempt);
      }
    }
    final event = {
      'at': now.toIso8601String(),
      'kind': kind,
      ...identity,
      ...fields,
    };
    _events.add(event);
    if (linkableStart != null && hostKey != null && _canGroupComputers) {
      _linkableStarts[linkableStart] = (hostKey, event);
    }
    if (_DiagnosticSendFailures.includes(event)) {
      _expireSendFailures(now);
      _sendFailures.add(event, now);
      _scheduleSendFailureExpiry(now);
    }
    _pruneAliases(now);
    _notifyAfterBuild();
    _scheduleSave();
  }

  /// Restores the previous process's anonymized events before early events
  /// from this process. A clear during startup also clears the stored log.
  Future<void> initialize() => _initialization ??= _restore();

  Future<DiagnosticStoredLogin?> _storedDiagnosticLogin() async {
    final load = _loadDiagnosticLogin;
    if (load == null) return null;
    try {
      return await load().timeout(const Duration(seconds: 2));
    } catch (_) {
      return DiagnosticStoredLogin.unverified;
    }
  }

  Future<void> _restore() async {
    final load = _loadStore;
    if (load == null) return;
    // Once this process has cleared, only disk cleanup remains. Login proof
    // gates importing earlier records and must not delay their removal.
    final storedLogin = _loadDiagnosticLogin == null || _generation != 0
        ? null
        : await _storedDiagnosticLogin();
    if (_disposed) return;
    if (!_acceptedDiagnosticLogin &&
        storedLogin == DiagnosticStoredLogin.unverified) {
      _allowAccountAliases = false;
    }
    try {
      final store = await load();
      await _aliasStorage.read(store);
      if (_disposed) return;
      _store = store;
      final isolateOldLogin =
          !_acceptedDiagnosticLogin &&
          (storedLogin == DiagnosticStoredLogin.unverified ||
              storedLogin == DiagnosticStoredLogin.signedOut &&
                  _aliasStorage.revokedCount > 0);
      if (isolateOldLogin) {
        // The old count says nothing about the new login. Resume only
        // disk cleanup and keep the events recorded on this boot.
        _isolateAccountHistory();
      } else {
        _resolveStartupRevocations();
      }
      _settleStartupAccountDirectory();
      if (!_isolatePreviousBoot &&
          _generation == 0 &&
          _aliasStorage.aliases == _DiagnosticAliasTable.tombstone) {
        // The durable marker belongs to the previous process. Finish deleting
        // its stored logs without retiring the events collected on this boot.
        _queueStorageClear(Future.value(true));
      } else if (!_isolatePreviousBoot &&
          _generation == 0 &&
          _aliasStorage.logsAccessible) {
        final stored = _readStoredEvents(store, _storageKey, _maxStoredLength);
        final restored = stored
            .skip(max(0, stored.length - capacity))
            .map(_safeStoredEvent)
            .whereType<Map<String, Object>>()
            .toList(growable: false);
        // Early events in this process take precedence over restored ones.
        for (final event in restored.reversed.take(capacity - _events.length)) {
          _events.addFirst(event);
          _restoredEvents.add(event);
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
        if (_aliasStorage.aliases case final raw?
            when _aliasStorage.intactLogs && !_pairingErasurePending) {
          _aliases =
              _DiagnosticAliasTable.decode(
                raw,
                now: now,
                continuity: _DiagnosticAliasStorage.continuity(
                  _aliasStorage.events,
                  _aliasStorage.failures,
                ),
              ) ??
              _DiagnosticAliasTable();
          var unmatched = false;
          for (final identity in _confirmedComputers.values) {
            if (!_markVerified(identity, now)) unmatched = true;
          }
          if (unmatched) _retireUnverifiedPairings(now);
        }
        _pruneAliases(now);
        if (restored.isNotEmpty || !_sendFailures.isEmpty) _notifyAfterBuild();
      }
      _scheduleSendFailureExpiry(_now().toUtc());
      _aliasRestoreComplete = true;
      _scheduleSave();
    } catch (_) {
      // A missing store or damaged diagnostic file cannot block startup.
      if (_allowAccountAliases) _resolveStartupRevocations();
      _aliasRestoreComplete = true;
      _settleStartupAccountDirectory();
      if (_clearInProgress) {
        _stopClearWarning();
        _clearInProgress = false;
        _clearFailed = true;
        _notifyAfterBuild();
      }
    }
  }

  void observeRevocations(DiagnosticRevocationObservation observation) {
    if (_disposed) return;
    final count = observation.revokedCount;
    if (_loadStore != null && !_aliasRestoreComplete && _revokedCount == null) {
      if (observation.firstDirectory && observation.needsClear) {
        _startupRevocations = (
          firstCount: count,
          latestCount: count,
          generation: _generation,
        );
        unawaited(initialize());
        return;
      }
      if (_startupRevocations case final pending?
          when !observation.needsClear) {
        _startupRevocations = (
          firstCount: pending.firstCount,
          latestCount: count,
          generation: pending.generation,
        );
        return;
      }
    }
    _startupRevocations = null;
    final previouslyAcknowledged = _revokedCount ?? 0;
    _revokedCount = count;
    if (observation.needsClear &&
        (!observation.firstDirectory || count != previouslyAcknowledged)) {
      clear();
    } else {
      unawaited(_persistRevocationCheckpoint(count));
    }
  }

  void _resolveStartupRevocations() {
    if (_disposed) return;
    final knownCount = _revokedCount ??= _aliasStorage.revokedCount;
    if (_startupRevocations case final pending?) {
      _startupRevocations = null;
      _revokedCount = pending.latestCount;
      if (pending.firstCount != knownCount &&
          pending.generation == _generation) {
        clear();
      } else {
        unawaited(_persistRevocationCheckpoint(pending.latestCount));
      }
    }
  }

  Future<bool> _persistRevocationCheckpoint(int count) {
    final generation = _generation;
    final confirmation = _aliasStorage.acknowledgeRevocations(
      count,
      () => !_disposed && generation == _generation && count == _revokedCount,
    );
    _scheduleSave();
    return confirmation;
  }

  FutureOr<DiagnosticDirectoryResult> reconcileAccountDirectory(
    DiagnosticAccountDirectory read,
  ) {
    if (_disposed) return DiagnosticDirectoryResult.unavailable;
    final generation = _generation;
    if (_loadStore != null && !_aliasRestoreComplete) {
      // A verified new target retires exports immediately. Even so, the
      // complete count must wait for the same login's initial checkpoint.
      if (read.independentlyRevoked) clear();
      // Apply admitted evidence before exposing any old records to callers of
      // initialize. Keep positive evidence even if a later read downgrades
      // the count. A repeated observation must not retire a newer clear.
      if (read.firstComparable && read.compareSavedCount) {
        _StartupRevocationEvidence? keep(
          _StartupRevocationEvidence? existing,
          int count,
        ) =>
            count > 0 &&
                (existing == null ||
                    !existing.loginIsCurrent() ||
                    count > existing.count)
            ? (
                count: count,
                generation: generation,
                loginIsCurrent: read.loginIsCurrent,
              )
            : existing;
        _startupIndependentRevocations = keep(
          _startupIndependentRevocations,
          read.independentPositiveRows,
        );
        _startupUncoveredRevocations = keep(
          _startupUncoveredRevocations,
          _uncoveredPositiveRows(read, hasHistory: true),
        );
        final lowest = _startupLowestCompleteCount;
        if (read.revokedCount case final count?
            when lowest == null ||
                !lowest.loginIsCurrent() ||
                count < lowest.count) {
          _startupLowestCompleteCount = (
            count: count,
            generation: generation,
            loginIsCurrent: read.loginIsCurrent,
          );
        }
      }
      _startupAccountDirectory?.result.complete(
        DiagnosticDirectoryResult.unavailable,
      );
      final result = Completer<DiagnosticDirectoryResult>();
      _startupAccountDirectory = (
        read: read,
        generation: generation,
        result: result,
      );
      unawaited(initialize());
      return result.future;
    }
    return _reconcileAccountDirectory(read, generation);
  }

  void _settleStartupAccountDirectory() {
    final pending = _startupAccountDirectory;
    if (pending == null) return;
    final settledCount = _aliasStorage.revokedCount;
    final positives = settledCount == 0
        ? _startupIndependentRevocations
        : _startupUncoveredRevocations;
    final lowest = _startupLowestCompleteCount;
    _startupAccountDirectory = null;
    _startupIndependentRevocations = null;
    _startupUncoveredRevocations = null;
    _startupLowestCompleteCount = null;
    // The partial lower bound is solely a proof to retire records. It is
    // never used to establish or advance a comparable checkpoint.
    final provesNew =
        positives != null &&
        positives.loginIsCurrent() &&
        positives.generation == _generation &&
        _aliasStorage.canCompareRevocations &&
        positives.count > settledCount;
    if (!_disposed &&
        lowest != null &&
        lowest.loginIsCurrent() &&
        _aliasStorage.canCompareRevocations &&
        lowest.count < settledCount) {
      // A later full view cannot erase contrary evidence already admitted
      // during startup. The old scalar is no longer safe for this login.
      _isolateAccountHistory();
      if (provesNew) clear();
      pending.result.complete(DiagnosticDirectoryResult.incompatible);
      return;
    }
    if (provesNew && !pending.read.incompatible && !pending.read.isCurrent()) {
      // The next complete view can settle these already retired rows. The
      // account still validates their IDs and monotonicity in this process.
      _retiredStartupPositiveRows = positives.count;
    }
    pending.result.complete(
      _reconcileAccountDirectory(
        pending.read,
        pending.generation,
        startupShowsNewRevocation: provesNew,
      ),
    );
  }

  static int _uncoveredPositiveRows(
    DiagnosticAccountDirectory read, {
    required bool hasHistory,
  }) {
    // For a nonempty restore point, a local receipt can refer to a historical
    // revoke. A complete read may discount only IDs proven active this login.
    // A partial read only supplies a lower bound of independent positives.
    return !hasHistory || read.incompatible
        ? read.independentPositiveRows
        : read.positiveRowsWithoutKnownLocalRevocations;
  }

  FutureOr<DiagnosticDirectoryResult> _reconcileAccountDirectory(
    DiagnosticAccountDirectory read,
    int generation, {
    bool? startupShowsNewRevocation,
  }) {
    if (_disposed || !read.loginIsCurrent()) {
      return DiagnosticDirectoryResult.unavailable;
    }
    if (read.incompatible) {
      final settledCount =
          read.firstComparable &&
              read.compareSavedCount &&
              _aliasStorage.canCompareRevocations
          ? _revokedCount
          : null;
      final clearCurrentBoot =
          read.independentlyRevoked ||
          (startupShowsNewRevocation ??
              (settledCount != null &&
                  read.independentPositiveRows > settledCount));
      _isolateAccountHistory();
      if (clearCurrentBoot && generation == _generation) clear();
      return DiagnosticDirectoryResult.incompatible;
    }
    final count = read.revokedCount;
    if (read.independentlyRevoked) {
      if (count != null && _allowAccountAliases && !read.firstComparable) {
        _revokedCount = count;
        if (generation == _generation) clear();
        _retiredStartupPositiveRows = null;
        return DiagnosticDirectoryResult.accepted;
      }
      if (generation == _generation) clear();
    }
    if (count == null || !read.isCurrent()) {
      // A newer receipt can fence an older directory's count without taking
      // away its proof of a different device's revoke.
      if (startupShowsNewRevocation == true) clear();
      return DiagnosticDirectoryResult.unavailable;
    }
    return _acceptAccountDirectory(
      read,
      count,
      generation,
      startupShowsNewRevocation: startupShowsNewRevocation,
    );
  }

  FutureOr<DiagnosticDirectoryResult> _acceptAccountDirectory(
    DiagnosticAccountDirectory read,
    int count,
    int generation, {
    bool? startupShowsNewRevocation,
  }) {
    if (_disposed || !read.isCurrent()) {
      return DiagnosticDirectoryResult.unavailable;
    }
    if (read.firstComparable &&
        read.mayBindCheckpoint &&
        !read.compareSavedCount &&
        !_freshDiagnosticLogin) {
      return _establishAccountHistory(read, count);
    }
    if (!_allowAccountAliases) return DiagnosticDirectoryResult.unavailable;

    // Only a complete directory in the same continuous login can compare
    // the stored scalar. The relay retains revoked IDs in that directory and
    // never reuses them. Missing history must not be hidden by a union or max.
    if (read.firstComparable &&
        read.compareSavedCount &&
        !_freshDiagnosticLogin &&
        !_aliasStorage.canCompareRevocations) {
      _isolateAccountHistory();
      return DiagnosticDirectoryResult.incompatible;
    }
    final compare =
        read.firstComparable &&
        (read.compareSavedCount || _freshDiagnosticLogin);
    final previousCount = _revokedCount ?? 0;
    _freshDiagnosticLogin = false;
    if (compare && count < previousCount) {
      _isolateAccountHistory();
      return DiagnosticDirectoryResult.incompatible;
    }
    _revokedCount = count;
    final alreadyRetired = _retiredStartupPositiveRows;
    _retiredStartupPositiveRows = null;
    final newlyRevoked =
        (read.compareSavedCount ? startupShowsNewRevocation : null) ??
        _uncoveredPositiveRows(read, hasHistory: previousCount > 0) >
            (alreadyRetired ?? previousCount);
    if (compare && newlyRevoked && generation == _generation) {
      clear();
    } else {
      unawaited(_persistRevocationCheckpoint(count));
    }
    return DiagnosticDirectoryResult.accepted;
  }

  Future<DiagnosticDirectoryResult> _establishAccountHistory(
    DiagnosticAccountDirectory read,
    int count,
  ) async {
    // Older credential journals cannot vouch for the previous diagnostics.
    // Adopt this complete official directory only after isolating that data
    // and confirming a new checkpoint. This preserves current startup events.
    _isolateAccountHistory();
    final generation = _generation;
    _revokedCount = count;
    final confirmed = await _persistRevocationCheckpoint(
      count,
    ).timeout(const Duration(seconds: 2), onTimeout: () => false);
    if (!confirmed ||
        _disposed ||
        generation != _generation ||
        !read.isCurrent()) {
      return DiagnosticDirectoryResult.unavailable;
    }
    _allowAccountAliases = true;
    return DiagnosticDirectoryResult.established;
  }

  Future<bool> settleAccountRevocation(int count) {
    if (_disposed || !_allowAccountAliases) return Future.value(false);
    _revokedCount = count;
    return _persistRevocationCheckpoint(count);
  }

  void _isolateAccountHistory() {
    if (_isolatePreviousBoot && !_allowAccountAliases) return;
    _isolatePreviousBoot = true;
    _allowAccountAliases = false;
    _freshDiagnosticLogin = false;
    _revokedCount = 0;
    _retiredStartupPositiveRows = null;
    _startupRevocations = null;
    final hadRestoredEvents = _restoredEvents.isNotEmpty;
    _events.removeWhere(_restoredEvents.contains);
    _restoredEvents.clear();
    final hadRestoredFailures = _sendFailures.discardRestored();
    final groups = _aliases.groups.length;
    _aliases.groups.removeWhere(
      (group) => group.verified == null || group.verified!.login != null,
    );
    final now = _now().toUtc();
    if (hadRestoredEvents ||
        hadRestoredFailures ||
        groups != _aliases.groups.length) {
      _aliasesPruned(now);
    }
    _scheduleSendFailureExpiry(now);
    if (_loadStore != null) {
      final generation = _generation;
      _queueStorageClear(
        _aliasStorage.beginClear(
          readRevokedCount: () => 0,
          isCurrent: () => generation == _generation,
        ),
      );
      unawaited(initialize());
    }
    _notifyAfterBuild();
    _scheduleSave();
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
      _pruneAliases(now);
      _notifyAfterBuild();
      _scheduleSave();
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

  void _scheduleSave() {
    _storageDirty = true;
    final store = _store;
    if (_disposed || store == null || _saving != null) return;
    _saving = Future<void>.microtask(() => _save(store)).whenComplete(() {
      _saving = null;
      if (_pendingStorageClear != null || _storageDirty && !_clearFailed) {
        _scheduleSave();
      }
    });
  }

  Future<void> _save(SharedPreferences store) async {
    while (!_disposed && (_storageDirty || _pendingStorageClear != null)) {
      _storageDirty = false;
      final generation = _generation;
      if (_pendingStorageClear case final fence?) {
        _pendingStorageClear = null;
        var cleared = await _aliasStorage.finishClear(
          store,
          fence,
          () => !_disposed && generation == _generation,
          readRevokedCount: () => _revokedCount,
        );
        if (_disposed || generation != _generation) continue;
        if (cleared) {
          _latestClearFence = Future.value(true);
          final retirement = _loginRetirement;
          if (retirement != null) {
            // Finish any token-free journal before writing post-logout logs.
            // Failed secure readback still has the same explicit Retry path.
            cleared = await retirement.release();
            if (_disposed || generation != _generation) continue;
            if (!cleared && identical(_loginRetirement, retirement)) {
              cleared = await retirement.release();
              if (_disposed || generation != _generation) continue;
            }
          }
        }
        _stopClearWarning();
        _clearInProgress = false;
        _clearFailed = !cleared;
        _notifyAfterBuild();
        // Persist the events collected after the clear boundary.
        if (cleared) _storageDirty = true;
        continue;
      }
      if (_clearFailed) return;
      await _saveBatch(store, generation);
    }
  }

  Future<void> _saveBatch(SharedPreferences store, int generation) async {
    if (!_aliasStorage.logsAccessible) {
      // Do not overwrite possibly pre-clear logs while their fence is
      // unreadable. A pairing change still retires any unknown secure table.
      if (_pairingErasurePending) {
        final quarantined = await _aliasStorage.quarantine();
        if (_disposed || generation != _generation) return;
        _pairingErasurePending = false;
        _clearFailed = !quarantined;
        _notifyAfterBuild();
      }
      return;
    }
    final now = _now().toUtc();
    _pruneAliases(now);
    final events = _events.isEmpty ? null : jsonEncode(_events.toList());
    final failures = _sendFailures.encoded;
    final count = _aliases.groups.length;
    final guarded = _aliasStorage.guardClearedLogs;
    final revokedCount = _revokedCount ?? 0;
    final reservedBytes = _DiagnosticAliasStorage.revocationField(
      revokedCount,
    ).length;
    final continuity = count == 0 && !guarded
        ? null
        : _DiagnosticAliasStorage.continuity(events, failures);
    final emptyTable = guarded && (events != null || failures != null)
        ? _DiagnosticAliasTable().encode(
            now: now,
            continuity: continuity!,
            afterClear: true,
          )
        : null;
    final aliases = count == 0
        ? emptyTable
        : _aliases.encode(
                now: now,
                continuity: continuity!,
                afterClear: guarded,
                reservedBytes: reservedBytes,
              ) ??
              emptyTable;
    if (count != _aliases.groups.length) _aliasesPruned(now);
    final exportEpoch = _exportEpoch;
    final logsSaved = await _aliasStorage.writeLogs(store, events, failures);
    if (_disposed ||
        generation != _generation ||
        exportEpoch != _exportEpoch ||
        revokedCount != _revokedCount) {
      return;
    }
    _pruneAliases(_now().toUtc());
    if (exportEpoch != _exportEpoch) return;
    if (!_aliasStorage.canSaveAliases && !_pairingErasurePending) return;
    var aliasesSaved = await _aliasStorage.writeAliases(
      logsSaved ? aliases : null,
      retiring: _pairingErasurePending,
      revokedCount: revokedCount,
    );
    if (_disposed ||
        generation != _generation ||
        exportEpoch != _exportEpoch ||
        revokedCount != _revokedCount) {
      return;
    }
    if (_pairingErasurePending) {
      if (!aliasesSaved) {
        aliasesSaved = await _aliasStorage.writeAliases(
          logsSaved ? emptyTable : null,
          retiring: true,
          revokedCount: revokedCount,
        );
        if (_disposed ||
            generation != _generation ||
            exportEpoch != _exportEpoch ||
            revokedCount != _revokedCount) {
          return;
        }
        _discardAliasGroups();
      }
      _pairingErasurePending = false;
      if (!aliasesSaved) {
        _clearFailed = true;
        _notifyAfterBuild();
      }
    }
    if (!logsSaved || !aliasesSaved) _discardAliasGroups();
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

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _watchClearProgress();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _clearWarning?.cancel();
      _clearWarning = null;
    }
  }

  void _stopClearWarning() {
    _clearWarning?.cancel();
    _clearWarning = null;
    _clearWait?.stop();
    _clearWait = null;
  }

  void _watchClearProgress() {
    final clock = _clearWait;
    if (!hasListeners ||
        !_clearInProgress ||
        clock == null ||
        _clearWarning != null) {
      return;
    }
    final remaining = _clearWarningDelay - clock.elapsed;
    if (remaining <= Duration.zero) return;
    final generation = _generation;
    _clearWarning = Timer(remaining, () {
      _clearWarning = null;
      if (_disposed || generation != _generation || !_clearInProgress) return;
      // Storage I/O stays serialized after the UI gives up waiting. A caller
      // that opens the diagnostic page later also sees the missed deadline.
      _clearInProgress = false;
      _clearFailed = true;
      _notifyAfterBuild();
    });
  }

  void recordConnection({
    required String hostKey,
    String? sessionKey,
    required DiagnosticConnectionState state,
    DiagnosticDisconnectReason? reason,
    int? protocolVersion,
    DiagnosticCapabilities? capabilities,
    DiagnosticComputerScope? computer,
  }) => _record(
    'connection',
    {
      'state': state.name,
      if (reason != null) ...{'reason': reason.name, 'code': reason.code},
      if (protocolVersion != null &&
          protocolVersion > 0 &&
          protocolVersion <= 65535)
        'protocolVersion': protocolVersion,
      if (capabilities != null) 'capabilities': capabilities.toJson(),
    },
    hostKey: hostKey,
    sessionKey: sessionKey,
    computer: computer,
  );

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
    DiagnosticComputerScope? computer,
    bool verifyStart = false,
  }) {
    final code = reason ?? (error == null ? null : _errorCode(error));
    final status =
        httpStatus ?? (error is ApiException ? error.statusCode : null);
    final disconnect = DiagnosticDisconnectReason.fromWire(code);
    final attempt = _alias('attempt', ['$attemptId']);
    _record(
      'connection',
      {
        'attempt': attempt,
        'channel': channel.name,
        'state': state.name,
        'phase': phase.name,
        if (route != ConnectionRouteState.recovering) 'route': route.name,
        if (elapsedMs >= 0 && elapsedMs <= _maxDurationMs)
          'elapsedMs': elapsedMs,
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
      },
      hostKey: hostKey,
      sessionKey: sessionKey,
      computer: computer,
      attempt: attempt,
      verifyStart:
          verifyStart &&
          channel == DiagnosticConnectionChannel.host &&
          state == DiagnosticConnectionState.connected,
      linkableStart:
          computer?._identity == null &&
              channel == DiagnosticConnectionChannel.host &&
              state == DiagnosticConnectionState.connecting
          ? attempt
          : null,
    );
  }

  /// Only client-created stream facts contribute detail. A server event can
  /// supply an existing reason code, but its payload never enters the log.
  void recordStreamDisconnect({
    required String hostKey,
    String? sessionKey,
    required HostEvent event,
    DiagnosticComputerScope? computer,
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
    _record(
      'connection',
      {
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
      },
      hostKey: hostKey,
      sessionKey: sessionKey,
      computer: computer,
    );
  }

  void recordRoute({
    required String hostKey,
    required ConnectionRouteState route,
    DiagnosticComputerScope? computer,
  }) => _record(
    'route',
    {'state': route.name},
    hostKey: hostKey,
    computer: computer,
  );

  void recordRouteFailure({
    required String hostKey,
    required ConnectionRouteFailure failure,
    DiagnosticComputerScope? computer,
  }) => _record(
    'routeFailure',
    {
      'route': failure.route.name,
      'stage': failure.stage.name,
      'category': failure.category.name,
    },
    hostKey: hostKey,
    computer: computer,
  );

  void recordReceipt({
    required String hostKey,
    String? sessionKey,
    required DiagnosticOperation operation,
    required DiagnosticReceiptOutcome outcome,
    DiagnosticComputerScope? computer,
  }) => _record(
    'receipt',
    {'operation': operation.name, 'outcome': outcome.name},
    hostKey: hostKey,
    sessionKey: sessionKey,
    computer: computer,
  );

  void recordLifecycle(DiagnosticLifecycleState state) =>
      _record('lifecycle', {'state': state.name});

  void recordError(
    Object error, {
    DiagnosticErrorSource source = DiagnosticErrorSource.framework,
    DiagnosticRequest? request,
    String? hostKey,
    String? sessionKey,
    DiagnosticComputerScope? computer,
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
    _record(
      'error',
      {
        'source': source.name,
        'category': classifyError(error).name,
        if (request != null) 'request': request.name,
        if (code != null && _isKnownErrorCode(code)) 'code': code,
        if (status != null && status >= 100 && status <= 599)
          'httpStatus': status,
      },
      hostKey: hostKey,
      sessionKey: sessionKey,
      computer: computer,
    );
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

  /// Account deletion intent retires diagnostics at dispatch. Its directory
  /// checkpoint is retired only when this installation's login actually ends.
  void resetRevocationCheckpoint() {
    _checkpointResetEpoch++;
    _latestClearFence = null;
    _loginRetirement = null;
    _revokedCount = 0;
    _startupRevocations = null;
    _retiredStartupPositiveRows = null;
    unawaited(_persistRevocationCheckpoint(0));
  }

  Future<bool> retireAccountDiagnostics(
    DiagnosticRetirement retirement, {
    Future<bool> Function()? releaseLogin,
  }) {
    if (_disposed) return Future.value(false);
    switch (retirement) {
      case DiagnosticRetirement.dispatch:
        clear();
        return _latestClearFence ?? Future.value(_loadStore == null);
      case DiagnosticRetirement.endedLogin:
        final fence = _latestClearFence;
        resetRevocationCheckpoint();
        return _followLoginRetirement(fence, releaseLogin);
      case DiagnosticRetirement.recoverEndedLogin:
        // The marker resumes an earlier retirement. Keep this boot's events
        // while invalidating the store from the previous login.
        _isolateAccountHistory();
        return _followLoginRetirement(_latestClearFence, releaseLogin);
    }
  }

  Future<bool> _followLoginRetirement(
    Future<bool>? currentFence,
    Future<bool> Function()? releaseLogin,
  ) {
    final fence = currentFence ?? Future.value(_loadStore == null);
    if (releaseLogin != null) {
      final retirement = _loginRetirement = _DiagnosticLoginRetirement(
        releaseLogin,
      );
      _releaseLoginAfterFence(retirement, fence);
    }
    return fence;
  }

  void _releaseLoginAfterFence(
    _DiagnosticLoginRetirement retirement,
    Future<bool> fence,
  ) {
    unawaited(
      fence.then((confirmed) async {
        if (confirmed &&
            !_disposed &&
            identical(_loginRetirement, retirement)) {
          await retirement.release();
        }
      }),
    );
  }

  /// Bound only after the accepted login's secure fence is read back. The
  /// login is already usable while this diagnostic-only work is in flight.
  Future<bool> clearForAcceptedLogin({
    required bool allowAccountAliases,
  }) async {
    if (_disposed) return false;
    _acceptedDiagnosticLogin = true;
    resetRevocationCheckpoint();
    final epoch = _checkpointResetEpoch;
    _allowAccountAliases = allowAccountAliases;
    _freshDiagnosticLogin = allowAccountAliases;
    clear();
    _isolatePreviousBoot = false;
    if (_aliasStorage._secrets == null) return false;
    var expired = false;
    bool sameLogin() =>
        !_disposed &&
        !expired &&
        _checkpointResetEpoch == epoch &&
        _allowAccountAliases;
    Future<bool> confirm() async {
      while (sameLogin()) {
        final fence = _latestClearFence;
        if (fence == null) return false;
        final confirmed = await fence;
        // An independent revoke may supersede the original clear while
        // the newly accepted login is still on the same local scope.
        if (identical(fence, _latestClearFence)) {
          return confirmed && sameLogin();
        }
      }
      return false;
    }

    return confirm().timeout(
      const Duration(seconds: 2),
      onTimeout: () {
        expired = true;
        return false;
      },
    );
  }

  /// Clears diagnostics and prevents correlating identifiers across scopes.
  void clear() {
    if (_disposed) return;
    _generation++;
    _pairingGeneration++;
    _exportEpoch++;
    _events.clear();
    _restoredEvents.clear();
    _sendFailures.clear();
    _sendFailureExpiry?.cancel();
    _sendFailureExpiry = null;
    _aliases.groups.clear();
    _scheduleAliasExpiry(_now().toUtc());
    _linkableStarts.clear();
    _confirmedComputers.clear();
    _computerScopes = Expando<DiagnosticComputerScope>();
    _pairingFences.clear();
    _processComputers.clear();
    _attemptComputers.clear();
    _pairingErasurePending = false;
    _salt = _newSalt();
    _clearFailed = false;
    if (_loadStore != null) {
      final generation = _generation;
      final fence = _aliasStorage.beginClear(
        readRevokedCount: () => _revokedCount,
        isCurrent: () => generation == _generation,
      );
      _queueStorageClear(fence);
    }
    if (_pendingStorageClear != null && _store == null) {
      if (_aliasRestoreComplete) {
        _aliasRestoreComplete = false;
        _initialization = null;
      }
      unawaited(initialize());
    }
    _notifyAfterBuild();
    _scheduleSave();
  }

  void _queueStorageClear(Future<bool> fence) {
    _latestClearFence = fence;
    if (_loginRetirement case final retirement?) {
      _releaseLoginAfterFence(retirement, fence);
    }
    _pendingStorageClear = fence;
    _clearInProgress = true;
    _stopClearWarning();
    _clearWait = Stopwatch()..start();
    _watchClearProgress();
    _notifyAfterBuild();
  }

  @override
  void dispose() {
    _disposed = true;
    _loginRetirement = null;
    _settleStartupAccountDirectory();
    _events.clear();
    _restoredEvents.clear();
    _sendFailures.clear();
    _sendFailureExpiry?.cancel();
    _aliasExpiry?.cancel();
    _stopClearWarning();
    _aliases.groups.clear();
    _linkableStarts.clear();
    _confirmedComputers.clear();
    _computerScopes = Expando<DiagnosticComputerScope>();
    _processComputers.clear();
    _attemptComputers.clear();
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
  }) => captureExport(
    hostRateDiagnostics: hostRateDiagnostics,
    hostRateStatus: hostRateStatus,
    pushDiagnostics: pushDiagnostics,
  ).document;

  DiagnosticExport captureExport({
    List<HostRateDiagnostic> hostRateDiagnostics = const [],
    DiagnosticHostRatesStatus? hostRateStatus,
    PushDiagnosticsSnapshot? pushDiagnostics,
  }) {
    final now = _now().toUtc();
    _expireSendFailures(now);
    _scheduleSendFailureExpiry(now);
    _pruneAliases(now);
    final generation = _generation;
    final epoch = _exportEpoch;
    final groups = {
      if (_canGroupComputers)
        for (final group in _aliases.groups)
          if (group.verified != null)
            for (final alias in group.members) alias: group,
    };
    final failures = _sendFailures.encoded;
    final occupied = _occupiedComputers();
    final replacements = <Object, String>{};
    // The deadline belongs to this copy, even if its oldest failure is later
    // evicted from the live buffer.
    DateTime? validUntil = _sendFailures.nextExpiry;
    Map<String, Object?> renumber(Map<String, Object?> event) {
      final alias = event['computer'];
      if (alias is! String) return event;
      final group = groups[alias];
      if (group != null &&
          (validUntil == null || group.expiresAt.isBefore(validUntil!))) {
        validUntil = group.expiresAt;
      }
      final replacement = replacements.putIfAbsent(
        group ?? alias,
        () => _randomComputer(occupied),
      );
      return {...event, 'computer': replacement};
    }

    final document = const JsonEncoder.withIndent('  ').convert({
      'schemaVersion': 1,
      'generatedAt': now.toIso8601String(),
      'build': buildInfo.toJson(),
      'eventLimit': capacity,
      'events': _events.map(renumber).toList(),
      if (failures != null)
        'sendFailureEvents': [
          for (final row in jsonDecode(failures) as List)
            renumber(row as Map<String, Object?>),
        ],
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
    final expiry = validUntil;
    return (
      document: document,
      timeUntilExpiry: () => expiry?.difference(_now().toUtc()),
      isCurrent: () {
        if (_disposed || generation != _generation || epoch != _exportEpoch) {
          return false;
        }
        final current = _now().toUtc();
        if (!_pruneAliases(current) || epoch != _exportEpoch) return false;
        return !current.isBefore(now) &&
            (expiry == null || current.isBefore(expiry));
      },
    );
  }
}

final appDiagnostics = AppDiagnostics(
  loadStore: SharedPreferences.getInstance,
  secretStore: const PlatformSecretStore(),
  loadDiagnosticLogin: () => AccountRepository.readDiagnosticLoginContinuity(
    const PlatformSecretStore(),
    AppConfig.environment(),
  ),
);

// The process owns the global instance, including before the widget tree exists.
// Tests can override this Provider with an isolated log.
final diagnosticsProvider = Provider<AppDiagnostics>((ref) => appDiagnostics);
