import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/providers.dart';
import '../core/secret_store.dart';
import '../core/development_transport.dart';
import '../core/diagnostic_revocation_facts.dart';
import '../core/diagnostics.dart';
import '../core/network_monitor.dart';
import '../account/account_repository.dart';
import 'catalog_session_patch.dart';
import 'catalog_snapshot_store.dart';

class SecureHostCredentials implements CredentialStore {
  SecureHostCredentials(this.store);
  final SecretStore store;
  String _key(String host) =>
      'host.credentials.${sha256.convert(utf8.encode(host))}';
  @override
  Future<HostCredentials?> read(String hostKey) async {
    final value = await store.read(_key(hostKey));
    return value == null
        ? null
        : HostCredentials.fromJson(jsonObject(jsonDecode(value)));
  }

  @override
  Future<void> write(String hostKey, HostCredentials? credentials) =>
      credentials == null
      ? store.delete(_key(hostKey))
      : store.write(_key(hostKey), jsonEncode(credentials.toJson()));
}

class SecurePendingControls implements PendingControlStore {
  SecurePendingControls(this.store);
  final SecretStore store;
  String _key(String scope) =>
      'host.pending.${sha256.convert(utf8.encode(scope))}';
  @override
  Future<List<PendingControl>> read(String scope) async {
    final value = await store.read(_key(scope));
    if (value == null) return [];
    // A record this version cannot parse (such as a kind a later or earlier
    // build wrote) is dropped: left in place it would fail every read and
    // block all controls on the computer.
    final entries = <PendingControl>[];
    for (final v in jsonDecode(value) as List<Object?>) {
      try {
        entries.add(PendingControl.fromJson(jsonObject(v)));
      } on Object {
        continue;
      }
    }
    return entries;
  }

  @override
  Future<void> write(String scope, List<PendingControl> entries) => store.write(
    _key(scope),
    jsonEncode(entries.map((v) => v.toJson()).toList()),
  );
}

/// An account login of this phone: the account and the login's session as
/// the account lists it.
class AccountLogin {
  const AccountLogin({required this.accountId, required this.sessionId});
  final String accountId, sessionId;
  static AccountLogin? fromJson(Object? value) {
    if (value is! Map) return null;
    final account = value['accountId'], session = value['sessionId'];
    return account is String &&
            account.isNotEmpty &&
            session is String &&
            RegExp(r'^[a-f0-9-]{36}$').hasMatch(session)
        ? AccountLogin(accountId: account, sessionId: session)
        : null;
  }

  JsonMap toJson() => {'accountId': accountId, 'sessionId': sessionId};
  @override
  bool operator ==(Object other) =>
      other is AccountLogin &&
      other.accountId == accountId &&
      other.sessionId == sessionId;
  @override
  int get hashCode => Object.hash(accountId, sessionId);
}

/// Pre-validated, immutable projection of one Project Agent Worker entry kept
/// in memory so cache reads and catalog refreshes never re-decode raw wire JSON.
typedef ProjectAgentCachedMember = ({
  String sessionId,
  String fallbackName,
  String? roleLabel,
});

typedef ProjectAgentCatalogEvidence = ({
  Set<String> workerIds,
  Map<String, String> aliasTargets,
});

typedef _CachedProjectAgentStatus = ({
  String leadSessionId,
  String? recordedLeadCanonicalId,
  ProjectAgentStatus status,
  List<ProjectAgentCachedMember> members,
  Set<String> recordedCatalogWorkerIds,
  Map<String, String?> recordedMemberResolutions,
});

class SavedHost {
  const SavedHost({
    required this.address,
    required this.name,
    this.login,
    this.authorized = true,
  });
  final String address, name;

  /// The account login this phone was in when it paired with the computer or
  /// first used it signed in. The pairing ends with that login.
  final AccountLogin? login;

  /// False once the pairing ended on this phone: the computer stays listed,
  /// and connecting to it asks for a new code.
  final bool authorized;
  SavedHost copyWith({
    String? name,
    AccountLogin? login,
    bool clearLogin = false,
    bool? authorized,
  }) => SavedHost(
    address: address,
    name: name ?? this.name,
    login: clearLogin ? null : login ?? this.login,
    authorized: authorized ?? this.authorized,
  );
  JsonMap toJson() => {
    'address': address,
    'name': name,
    if (login != null) 'login': login!.toJson(),
    if (!authorized) 'authorized': false,
  };
}

typedef _DiagnosticPairingBoundary = ({
  DiagnosticComputerScope scope,
  bool duringPairing,
  DiagnosticLoginState login,
});

typedef _DiagnosticAccessEvidence = ({
  AgentKibClient connection,
  int epoch,
  _DiagnosticPairingBoundary boundary,
  String device,
  AccountLoginChallenge? challenge,
  _HostAccessAttempt? attempt,
});

class _HostAccessAttempt {
  _HostAccessAttempt(this.log, this.connection, this.boundary, {this.client})
    : id = log.nextConnectionAttempt() {
    _record(DiagnosticConnectionState.connecting);
  }

  final AppDiagnostics log;
  final HostConnection connection;
  final _DiagnosticPairingBoundary boundary;
  final int id;
  final _clock = Stopwatch()..start();
  AgentKibClient? client;
  DiagnosticRequest request = DiagnosticRequest.access;
  StreamDisconnectPhase phase = StreamDisconnectPhase.connect;
  bool finished = false;
  String? approvedDevice;

  void finish(
    DiagnosticConnectionState state, {
    Object? error,
    DiagnosticComputerScope? computer,
    bool verifyStart = false,
  }) {
    if (finished) return;
    finished = true;
    _record(state, error: error, computer: computer, verifyStart: verifyStart);
  }

  void _record(
    DiagnosticConnectionState state, {
    Object? error,
    DiagnosticComputerScope? computer,
    bool verifyStart = false,
  }) {
    log.recordConnectionAttempt(
      attemptId: id,
      hostKey: connection.baseUri.origin,
      computer: computer ?? boundary.scope,
      verifyStart: verifyStart,
      channel: DiagnosticConnectionChannel.host,
      state: state,
      phase: phase,
      route:
          client?.transportRoute ??
          (connection.isLan
              ? ConnectionRouteState.lan
              : ConnectionRouteState.public),
      elapsedMs: _clock.elapsedMilliseconds,
      error: error,
      request: request,
    );
  }
}

class HostRepository extends ChangeNotifier {
  HostRepository(
    this.store, {
    this.clientFactory,
    this.networkChanges,
    this.accountLogin,
    this.accountId,
    this.accountProof,
    this.diagnosticLogin,
    this.diagnosticOriginRetired,
    this.requireOfficialAccount = false,
    AppDiagnostics? diagnostics,
    Map<String, HostRequestBackoff>? requestBackoffs,
    Duration Function()? catalogElapsed,
  }) : _snapshots = CatalogSnapshotStore(store),
       _requestBackoffs = requestBackoffs ?? {},
       _catalogElapsed = catalogElapsed,
       _ownsDiagnostics = diagnostics == null && store is! PlatformSecretStore,
       diagnostics =
           diagnostics ??
           (store is PlatformSecretStore ? appDiagnostics : AppDiagnostics());
  final SecretStore store;

  /// The account login this phone is in, or null when signed out. Pairings
  /// belong to it: see [adoptLogin] and [endLogin].
  final Future<AccountLogin?> Function()? accountLogin;
  final String? Function()? accountId;
  final Future<DeviceLoginProof> Function(AccountLoginChallenge)? accountProof;
  final DiagnosticLoginState Function()? diagnosticLogin;
  final bool Function(Uri origin)? diagnosticOriginRetired;
  final bool requireOfficialAccount;

  static bool isOfficialRelay(Uri origin) =>
      HostConnection.isOfficialRelayOrigin(origin);

  final _bindingFlights = <String, Future<Access>>{};
  final _boundLogins = <String>{};
  int _loginEpoch = 0;
  // A replacement client must not read/write the same credential key while
  // the previous pairing is still being removed.
  final _authorizationDrains = <String, Future<void>>{};
  final _retiringClients = <AgentKibClient, Future<void>>{};
  final _pushApprovalClients =
      <String, ({AgentKibClient client, Future<void> closed})>{};
  final _pairingEpochs = <String, int>{};
  final _diagnosticDevices = <String, String>{};
  _DiagnosticAccessEvidence? _diagnosticAccess;
  AgentKibClient? _accessEndingLocally;
  Object? _diagnosticPairing;
  ({AgentKibClient client, Access access, int before, int after})?
  _diagnosticDeviceChange;
  // A repository with isolated credentials keeps its diagnostics in memory.
  final bool _ownsDiagnostics;
  final AppDiagnostics diagnostics;
  final CatalogSnapshotStore _snapshots;
  final Map<String, HostRequestBackoff> _requestBackoffs;
  final Stream<void>? networkChanges;
  final AgentKibClient Function(
    HostConnection,
    CredentialStore,
    PendingControlStore,
  )?
  clientFactory;
  AgentKibClient? client;
  SavedHost? current;
  Access? _access;
  Access? get access => _access;
  set access(Access? value) => _assignAccess(value);

  void _assignAccess(Access? value, {bool clearDiagnostics = true}) {
    final previous = _access;
    _access = value;
    if (value?.status == 'ended' && previous?.status != 'ended') {
      _diagnosticDevices.remove(current?.address);
      final origin = client?.connection.baseUri;
      // A local end already cut diagnostics before dispatch. Only a new
      // authorization ending gets a fresh cut; its late echo must not erase
      // records created for another pairing in the meantime.
      if (clearDiagnostics &&
          (client == null || !identical(client, _accessEndingLocally)) &&
          !_isDiagnosticOriginRetired(origin)) {
        diagnostics.clearForAuthorizationChange();
      }
    }
    final connected = client;
    if (connected != null) {
      final device = _approvedDiagnosticDevice(value);
      if (device == null || _diagnosticPairing != null) {
        _diagnosticAccess = null;
        _diagnosticDeviceChange = null;
        diagnostics.suspendComputer(connected);
      } else {
        final origin = connected.connection.baseUri.origin;
        final before = diagnostics.pairingFenceFor(origin);
        if (_observeDiagnosticDevice(connected, device)) {
          _diagnosticAccess = null;
          _diagnosticDeviceChange = (
            client: connected,
            access: value!,
            before: before,
            after: diagnostics.pairingFenceFor(origin),
          );
        }
      }
    }
    if (!_sameTaskSummaryScope(previous, value)) {
      _catalogPatchReplay = null;
      _resetTaskSummary();
    }
  }

  DiagnosticLoginState get _diagnosticLogin =>
      diagnosticLogin?.call() ??
      (
        generation: _loginEpoch,
        signedOut: accountLogin == null && accountId == null,
        accountId: accountId?.call(),
        sessionId: null,
      );

  bool _isDiagnosticOriginRetired(Uri? origin) =>
      origin != null && diagnosticOriginRetired?.call(origin) == true;

  _DiagnosticPairingBoundary _diagnosticBoundary(
    String origin, {
    AgentKibClient? connected,
    bool forPairing = false,
  }) => (
    scope: connected == null
        ? diagnostics.captureHostConnection(origin)
        : diagnostics.captureComputer(connected),
    duringPairing: _diagnosticPairing != null && !forPairing,
    login: _diagnosticLogin,
  );

  bool _sameDiagnosticBoundary(
    AgentKibClient connection,
    int epoch,
    _DiagnosticPairingBoundary before, {
    int? observedPairing,
  }) =>
      !_disposed &&
      epoch == generation &&
      identical(client, connection) &&
      !before.duringPairing &&
      _diagnosticPairing == null &&
      // A late startup read can apply an older cutoff. The read still owns
      // its result when its origin position and authorization both survive.
      diagnostics.isRecordingScopeCurrent(
        before.scope,
        observedPairingFence: observedPairing,
      ) &&
      before.login.generation == _diagnosticLogin.generation;

  bool _canLinkDiagnosticStart(
    _HostAccessAttempt? attempt,
    AgentKibClient connection,
    int epoch,
    String? device,
  ) {
    if (attempt == null ||
        !identical(attempt.client, connection) ||
        attempt.approvedDevice == null ||
        attempt.approvedDevice != device ||
        !_sameDiagnosticBoundary(connection, epoch, attempt.boundary)) {
      return false;
    }
    final before = attempt.boundary.login, login = _diagnosticLogin;
    return before.signedOut == login.signedOut &&
        before.accountId == login.accountId &&
        (before.signedOut || before.accountId != null);
  }

  String? _approvedDiagnosticDevice(Access? value) {
    try {
      if (value?.approved != true) return null;
      final id = value?.device?.id;
      return id != null && id.trim().isNotEmpty ? id : null;
    } on FormatException {
      return null;
    }
  }

  bool _observeDiagnosticDevice(AgentKibClient connection, String device) {
    final origin = connection.connection.baseUri.origin;
    final previous = _diagnosticDevices[origin];
    _diagnosticDevices[origin] = device;
    if (previous == null || previous == device) return false;
    diagnostics.invalidateComputer(origin);
    return true;
  }

  DiagnosticComputerScope? _acceptDiagnosticAccess(
    AgentKibClient connection,
    Access? identity,
    int epoch,
    _DiagnosticPairingBoundary before, {
    _HostAccessAttempt? attempt,
  }) {
    // An SDK stream can report the replacement before the very same access
    // response returns. Only that response can cross its own pairing change.
    final change = _diagnosticDeviceChange;
    final observed =
        change != null &&
        identical(change.client, connection) &&
        identical(change.access, identity) &&
        change.before == before.scope.pairingFence;
    if (!_sameDiagnosticBoundary(
      connection,
      epoch,
      before,
      observedPairing: observed ? change.after : null,
    )) {
      return null;
    }
    final device = _approvedDiagnosticDevice(identity);
    if (device == null ||
        _approvedDiagnosticDevice(connection.accessState) != device) {
      return null;
    }

    final changed = observed || _observeDiagnosticDevice(connection, device);
    _diagnosticDeviceChange = null;
    _diagnosticAccess = (
      connection: connection,
      epoch: epoch,
      boundary: changed
          ? _diagnosticBoundary(
              connection.connection.baseUri.origin,
              connected: connection,
            )
          : before,
      device: device,
      challenge: identity?.accountLogin,
      attempt: changed ? null : attempt,
    );
    return _verifyDiagnosticAccess();
  }

  DiagnosticComputerScope? _verifyDiagnosticAccess({
    AccountLogin? verifiedLogin,
  }) {
    final evidence = _diagnosticAccess;
    if (evidence == null) return null;
    final (:connection, :epoch, :boundary, :device, :challenge, :attempt) =
        evidence;
    if (!_sameDiagnosticBoundary(connection, epoch, boundary) ||
        _approvedDiagnosticDevice(connection.accessState) != device) {
      return null;
    }

    final route = connection.connection.baseUri;
    if (_isDiagnosticOriginRetired(route)) return null;
    final currentLogin = _diagnosticLogin;
    final id = currentLogin.accountId, session = currentLogin.sessionId;
    final entry = saved
        .where((entry) => entry.address == route.origin)
        .firstOrNull;
    final login =
        verifiedLogin ??
        (id != null && session != null
            ? AccountLogin(accountId: id, sessionId: session)
            : null);
    if (login == null) {
      if (!currentLogin.signedOut ||
          isOfficialRelay(route) ||
          entry?.login != null) {
        return null;
      }
    } else if ((diagnosticLogin != null &&
            (login.accountId != id || login.sessionId != session)) ||
        entry?.login != null && entry!.login!.accountId != login.accountId) {
      return null;
    }
    final scope = diagnostics.verifyComputer(
      connection,
      deviceId: device,
      login: login == null
          ? null
          : (accountId: login.accountId, sessionId: login.sessionId),
      verification: boundary.scope,
      attemptId:
          verifiedLogin != null &&
              _canLinkDiagnosticStart(attempt, connection, epoch, device)
          ? attempt!.id
          : null,
    );
    if (scope != null &&
        login != null &&
        id == login.accountId &&
        session == login.sessionId &&
        challenge != null &&
        challenge.bound &&
        challenge.accountId == id &&
        isOfficialRelay(route) &&
        route.host == '${challenge.deviceId}.control.remote.agentkib.com') {
      // The physical pairing ID above is not the account directory ID. Only
      // the approved connection's matching, bound relay challenge proves the
      // latter was active on this installation during the current login.
      final currentChallenge = connection.accessState?.accountLogin;
      if (currentChallenge != null &&
          currentChallenge.bound &&
          currentChallenge.accountId == id &&
          currentChallenge.deviceId == challenge.deviceId &&
          currentChallenge.hostChallenge == challenge.hostChallenge) {
        diagnostics.applyAccountRevocation(
          DiagnosticDeviceActive(challenge.deviceId),
        );
      }
    }
    return scope;
  }

  ConversationCatalog? _catalog;

  /// Read, approval, and exclusion evidence comes from a full directory read.
  ConversationCatalog? _catalogReadSnapshot;
  ConversationCatalog? get catalogReadSnapshot => _catalogReadSnapshot;
  int _catalogReadsStarted = 0;
  int? _catalogRequestOrder;
  ({int order, List<Object> patches})? _catalogPatchReplay;

  // Local ordering only. A cached directory has no request order.
  int get catalogReadsStarted => _catalogReadsStarted;
  int? get catalogRequestOrder => _catalogRequestOrder;

  Set<String> _excludedSessionIds = {};
  Map<String, String> _catalogProviders = {};
  ConversationCatalog? get catalog => _catalog;
  set catalog(ConversationCatalog? value) {
    // Publish the selection guard with the new catalog, before listeners can
    // reuse a previous row or resume a previously open conversation.
    // 只排除目录标为隐藏的行。目录里没有的会话不算：宿主读到一半索引变了会回
    // 空目录，托管会话接手后原来的 id 也会从目录里消失，都不该关掉打开的会话。
    _excludedSessionIds = {
      for (final session in value?.sessions ?? <SessionSummary>[])
        if (!isSessionVisible(session)) session.id,
    };
    _catalogProviders = {
      for (final session in value?.sessions ?? const <SessionSummary>[])
        session.id: session.agent,
    };
    _catalog = _catalogReadSnapshot = value;
    _catalogRequestOrder = null;
    _reconcileProjectAgentCacheWithCatalog();
  }

  /// [id] 不能列出或打开：目录把它标为隐藏，或者在这里删掉了。
  bool isSessionExcluded(String id) =>
      _excludedSessionIds.contains(id) ||
      access?.disabledProviderIds.contains(_catalogProviders[id]) == true;

  /// 删除成功后乐观地把会话排除出目录围栏，待下一次刷新落地真实状态。
  void dropDeletedSession(String id) {
    if (_excludedSessionIds.contains(id)) return;
    _excludedSessionIds = {..._excludedSessionIds, id};
    _changed();
  }

  bool restoringSelection = false;
  DateTime? catalogFetchedAt;
  bool _catalogStale = false, _catalogCached = false;
  bool _hasVerifiedCatalog = false;
  bool _hasUsableCatalog = false;
  int _connectionFailures = 0;
  bool _refreshVisible = false, _showRecovery = false;
  Timer? _recoveryIndicator;
  Timer? _backgroundRetry;
  int _backgroundRetries = 0;
  ConnectionRouteState _stableRoute = ConnectionRouteState.public;

  /// Background read failures are diagnostic information, not page errors.
  Object? refreshError;

  Object? _catalogReadError;
  Object? get catalogReadError =>
      access?.approved == true && current != null ? _catalogReadError : null;

  /// Presentation only: never use the last verified contents to grant actions.
  /// A cold disk snapshot, a different boot/device or ended access cannot pass.
  bool get canDisplayConnectedContent =>
      _hasVerifiedCatalog &&
      client != null &&
      catalog != null &&
      access?.approved == true &&
      _snapshotBootId == access?.bootId &&
      _snapshotDeviceId == access?.device?.id;

  /// Requires failures at computer scope, independently of session streams.
  bool get hasRepeatedConnectionFailures => _connectionFailures >= 2;

  bool get connectionIsOffline =>
      !canDisplayConnectedContent || hasRepeatedConnectionFailures;
  bool get showConnectionRecovery =>
      _showRecovery && routeState == ConnectionRouteState.recovering;
  ConnectionRouteState get displayedRouteState =>
      canDisplayConnectedContent &&
          routeState == ConnectionRouteState.recovering &&
          !showConnectionRecovery
      ? _stableRoute
      : routeState;

  void _updateRoutePresentation(ConnectionRouteState route) {
    if (route != ConnectionRouteState.recovering) {
      _connectionFailures = 0;
      _stableRoute = route;
      _recoveryIndicator?.cancel();
      _recoveryIndicator = null;
      _showRecovery = false;
    } else if (_foreground && canDisplayConnectedContent && !_showRecovery) {
      _recoveryIndicator ??= Timer(const Duration(seconds: 1), () {
        _recoveryIndicator = null;
        if (!_disposed &&
            _foreground &&
            routeState == ConnectionRouteState.recovering &&
            canDisplayConnectedContent) {
          _showRecovery = true;
          _changed();
        }
      });
    }
  }

  void _refreshFailed(
    Object failure, {
    required bool accessConfirmed,
    required DiagnosticRequest request,
    DiagnosticComputerScope? computer,
  }) {
    // Routed recovery reports its terminal result separately. Counting this
    // waiting read too would turn one failed recovery into two failures.
    if (!accessConfirmed &&
        routeState != ConnectionRouteState.recovering &&
        (failure is TimeoutException ||
            failure is ApiException &&
                (const {
                      'connection_failed',
                      'request_timeout',
                      'network_unknown',
                    }.contains(failure.code) ||
                    const {502, 503, 504}.contains(failure.statusCode)))) {
      ++_connectionFailures;
    }
    diagnostics.recordError(
      failure,
      source: DiagnosticErrorSource.host,
      hostKey: current?.address,
      request: request,
      computer: computer,
    );
  }

  void _stopBackgroundRetry() {
    _backgroundRetry?.cancel();
    _backgroundRetry = null;
    _backgroundRetries = 0;
  }

  bool get _canRetryHostRead =>
      canDisplayConnectedContent ||
      (client != null &&
          access?.approved != false &&
          saved.any(
            (entry) => entry.address == current?.address && entry.authorized,
          ));

  bool _isTransientHostRead(Object error) =>
      error is TimeoutException ||
      error is ApiException &&
          (const {
                'request_timeout',
                'connection_failed',
                'network_unknown',
                'request_budget_paused',
              }.contains(error.code) ||
              const {429, 502, 503, 504}.contains(error.statusCode));

  void _retryBackgroundRead({bool catalogInvalidation = false}) {
    if (catalogInvalidation) _catalogDirty = true;
    if (_disposed ||
        !_foreground ||
        !_canRetryHostRead ||
        _backgroundRetry != null) {
      return;
    }
    final epoch = generation, foregroundEpoch = _foregroundEpoch;
    final exponent = _backgroundRetries < 3 ? _backgroundRetries : 3;
    _backgroundRetries++;
    // Read-only retry; controls with unknown outcomes are never dispatched here.
    final retry = Duration(seconds: 5 * (1 << exponent));
    final hostBackoff = client?.requestBackoffRemaining ?? Duration.zero;
    _backgroundRetry = Timer(hostBackoff > retry ? hostBackoff : retry, () {
      _backgroundRetry = null;
      if (_disposed ||
          !_foreground ||
          epoch != generation ||
          foregroundEpoch != _foregroundEpoch ||
          !_canRetryHostRead ||
          routeState == ConnectionRouteState.recovering) {
        return;
      }
      if ((client?.requestBackoffRemaining ?? Duration.zero) > Duration.zero) {
        _retryBackgroundRead(catalogInvalidation: catalogInvalidation);
        return;
      }
      if (catalogInvalidation) {
        _scheduleCatalogRead();
        return;
      }
      unawaited(
        _scheduleRefresh(
          background: true,
          traceConnection: !canDisplayConnectedContent,
        ).catchError((Object _) {
          // The next bounded retry is scheduled by the failed read itself.
        }),
      );
    });
  }

  bool _snapshotInvalidated = false;
  String? _snapshotBootId, _snapshotDeviceId;
  bool get requiresAuthorization => access != null && !access!.approved;
  bool get hasCatalogSnapshot => catalog != null && !requiresAuthorization;

  /// Presentation only. An empty first partial read is not a usable directory.
  bool get hasUsableCatalog =>
      _hasUsableCatalog && hasCatalogSnapshot && access?.approved == true;

  /// 目录不能当作这台电脑的现状展示：connect() 或 accessWhenAvailable() 还没
  /// 为目录所属的 boot 批准这台设备、上次读取失败、访问未获批准，或线路正在
  /// 恢复。
  bool get catalogIsStale =>
      _catalogStale ||
      access?.approved != true ||
      error != null ||
      routeState == ConnectionRouteState.recovering;

  /// 目录是电脑已为同一 boot 和设备批准过的保存副本（或更早读到的目录），在
  /// 新读到的目录替换它之前照常展示。它的行只是导航元数据：哪些事项在等人、
  /// 打开会话，都还要等新读到的目录。
  bool get catalogIsCached => _catalogCached && !catalogIsStale;

  /// 正在连上电脑或确认这台设备的访问，电脑那边还没有可用的内容。目录可用
  /// 时再读一次是刷新，不算连接中。
  bool get connecting =>
      restoringSelection ||
      routeState == ConnectionRouteState.recovering ||
      busy && (catalog == null || catalogIsStale);

  TaskSummary? _taskSummary;
  bool _taskSummaryFresh = false;
  String? _taskSummaryVersionHint;
  int _taskSummaryReadEpoch = 0;
  Future<void>? _taskSummaryFlight;
  CancellationToken? _taskSummaryCancellation;
  bool _taskSummaryReadAgain = false;

  bool get supportsTaskSummary =>
      client != null &&
      access?.approved == true &&
      access?.taskSummaryVersion == 1;

  /// Last observed summary for the authorized host, never persisted.
  TaskSummary? get taskSummary =>
      supportsTaskSummary && _sameTaskSummaryScope(access, client?.accessState)
      ? _taskSummary?.withoutProviders(access!.disabledProviderIds)
      : null;

  bool get taskSummaryCurrent =>
      taskSummary != null &&
      _taskSummaryFresh &&
      _foreground &&
      routeState != ConnectionRouteState.recovering;

  static bool _sameTaskSummaryScope(Access? previous, Access? next) =>
      previous?.approved == true &&
      next?.approved == true &&
      previous?.taskSummaryVersion == next?.taskSummaryVersion &&
      previous?.bootId == next?.bootId &&
      previous?.historySearchScope == next?.historySearchScope &&
      sameJson(previous?.device?.json, next?.device?.json) &&
      previous?.accountLogin?.accountId == next?.accountLogin?.accountId &&
      previous?.accountLogin?.deviceId == next?.accountLogin?.deviceId;

  void _cancelTaskSummaryRead() {
    ++_taskSummaryReadEpoch;
    _taskSummaryCancellation?.cancel();
    _taskSummaryCancellation = null;
    _taskSummaryFlight = null;
    _taskSummaryReadAgain = false;
  }

  void _resetTaskSummary({bool retain = false}) {
    _cancelTaskSummaryRead();
    _taskSummaryFresh = false;
    _taskSummaryVersionHint = null;
    if (!retain) _taskSummary = null;
  }

  void _publishTaskSummary(TaskSummary? summary) {
    final changed =
        _taskSummaryFresh != (summary != null) ||
        summary != null && _taskSummary?.version != summary.version;
    _taskSummaryFresh = summary != null;
    if (summary != null) {
      if (_taskSummary?.version != summary.version) _taskSummary = summary;
      _taskSummaryVersionHint = null;
    }
    if (changed) _changed();
  }

  /// Reads only the optional summary. Ordinary catalog refreshes retain their
  /// existing shape. A stream snapshot or version notice supersedes an older GET.
  Future<void> refreshTaskSummary({bool afterControlChange = false}) {
    final connection = client, identity = access;
    if (_disposed ||
        !_foreground ||
        connection == null ||
        !supportsTaskSummary ||
        routeState == ConnectionRouteState.recovering) {
      return Future<void>.value();
    }
    final existing = _taskSummaryFlight;
    if (existing != null) {
      if (afterControlChange) _taskSummaryReadAgain = true;
      return existing;
    }
    final epoch = _taskSummaryReadEpoch;
    final computer = diagnostics.captureComputer(connection);
    final cancellation = CancellationToken();
    _taskSummaryCancellation = cancellation;
    bool current() =>
        !_disposed &&
        _foreground &&
        epoch == _taskSummaryReadEpoch &&
        identical(client, connection) &&
        _sameTaskSummaryScope(identity, access) &&
        routeState != ConnectionRouteState.recovering;
    final operation = () async {
      try {
        final summary = await connection.taskSummary(
          cancellation: cancellation,
        );
        if (current()) {
          if (_sameTaskSummaryScope(identity, connection.accessState)) {
            _publishTaskSummary(summary);
          } else {
            synchronizeAccess();
          }
        }
      } catch (failure) {
        if (!current()) return;
        if (!_sameTaskSummaryScope(identity, connection.accessState)) {
          synchronizeAccess();
          return;
        }
        diagnostics.recordError(
          failure,
          source: DiagnosticErrorSource.host,
          hostKey: connection.connection.baseUri.origin,
          request: DiagnosticRequest.taskSummary,
          computer: computer,
        );
        _publishTaskSummary(null);
      }
    }();
    _taskSummaryFlight = operation;
    return operation.whenComplete(() {
      if (!identical(_taskSummaryFlight, operation)) return;
      _taskSummaryFlight = null;
      _taskSummaryCancellation = null;
      if (_taskSummaryReadAgain) {
        _taskSummaryReadAgain = false;
        unawaited(refreshTaskSummary());
      }
    });
  }

  void _receiveTaskSummaryEvent(HostEvent event) {
    if (!supportsTaskSummary || routeState == ConnectionRouteState.recovering) {
      return;
    }
    if (!_sameTaskSummaryScope(access, client?.accessState)) {
      synchronizeAccess();
      unawaited(refreshTaskSummary());
      return;
    }
    final summary = event.taskSummary;
    if (summary != null) {
      _cancelTaskSummaryRead();
      _publishTaskSummary(summary);
      return;
    }
    final hint = event.taskSummaryVersion;
    if (hint != null) {
      if (_taskSummary?.version == hint) {
        _cancelTaskSummaryRead();
        _publishTaskSummary(_taskSummary);
        return;
      }
      if (_taskSummaryVersionHint != hint) {
        _taskSummaryVersionHint = hint;
        ++_taskSummaryReadEpoch;
        _taskSummaryReadAgain = _taskSummaryFlight != null;
        _taskSummaryCancellation?.cancel();
        _publishTaskSummary(null);
      }
      unawaited(refreshTaskSummary());
    } else if (event.type == 'session-ready' && !taskSummaryCurrent) {
      unawaited(refreshTaskSummary());
    }
  }

  List<PendingControl> pending = [];
  List<SavedHost> saved = [];

  /// 当前电脑上有操作在进行：连接、重读、配对或取消配对。「正在连上电脑」
  /// 与「在可用目录背后刷新」由 [connecting] 区分。
  bool busy = false;
  Object? error;
  int generation = 0;

  // 上次读到的新建选项（按 Agent）和会话设置（按会话），只存在内存里。再次打开
  // 时先显示它们，同时在后台重读；电脑仍会在执行前按实时目录核对。
  final _managedOptions = <String, ManagedOptions>{};
  final _sessionSettings = <String, SessionSettings>{};
  final _projectAgentStatuses = <String, _CachedProjectAgentStatus>{};

  /// Verified host + boot + device identity scoping in-memory Project Agent
  /// caches. Returns `null` until access is approved with non-empty boot and
  /// device IDs.
  String? get verifiedHostIdentity {
    final address = current?.address;
    final identity = access;
    final bootId = identity?.bootId;
    final deviceId = identity?.device?.id;
    if (address == null ||
        address.isEmpty ||
        identity == null ||
        !identity.approved ||
        bootId == null ||
        bootId.isEmpty ||
        deviceId == null ||
        deviceId.isEmpty) {
      return null;
    }
    return '$address\n$bootId\n$deviceId';
  }

  String? _cacheKey(String part) {
    final address = current?.address;
    return address == null ? null : '$address\n$part';
  }

  String? _projectAgentCacheKey(String sessionId) {
    final identity = verifiedHostIdentity;
    if (identity == null || sessionId.isEmpty) return null;
    return '$identity\n$sessionId';
  }

  /// Eagerly validates and projects every Worker member field on [status]
  /// before publishing to cache.
  ///
  /// - Confirmed non-lead (`status.lead == null`) or empty worker list returns
  ///   a non-null empty list `const []` to preserve confirmed-empty semantics.
  /// - Any malformed wire field (e.g. non-String or empty `sessionId`) returns
  ///   `null` so invalid payloads never enter cache or throw during later reads
  ///   and catalog refreshes.
  static List<ProjectAgentCachedMember>? extractValidProjectAgentMembers(
    ProjectAgentStatus status,
  ) {
    try {
      final lead = status.lead;
      if (lead == null) return const <ProjectAgentCachedMember>[];
      final projected = <ProjectAgentCachedMember>[];
      for (final worker in lead.workers) {
        final sessionId = worker.sessionId.trim();
        if (sessionId.isEmpty) return null;
        final fallbackName = worker.name;
        final roleLabel = worker.role?.label;
        projected.add((
          sessionId: sessionId,
          fallbackName: fallbackName,
          roleLabel: roleLabel,
        ));
      }
      return List<ProjectAgentCachedMember>.unmodifiable(projected);
    } catch (_) {
      return null;
    }
  }

  /// Visible catalog lookup for the current host, matching canonical IDs first
  /// and then unique non-colliding singular/plural aliases.
  ({
    Map<String, SessionSummary> byId,
    Map<String, SessionSummary> byAlias,
  })
  _visibleCatalogLookup() {
    final sessions = _catalog?.sessions;
    if (sessions == null || sessions.isEmpty) {
      return (byId: const {}, byAlias: const {});
    }
    final byId = <String, SessionSummary>{};
    for (final session in sessions) {
      if (!isSessionVisible(session) || isSessionExcluded(session.id)) {
        continue;
      }
      final id = session.id.trim();
      if (id.isNotEmpty) byId[id] = session;
    }
    final aliasOwners = <String, Set<String>>{};
    for (final entry in byId.entries) {
      final aliases = <String>{
        if (entry.value.indexedSessionId != null)
          entry.value.indexedSessionId!.trim(),
        for (final raw in entry.value.indexedSessionIds) raw.trim(),
      };
      for (final alias in aliases) {
        if (alias.isEmpty || byId.containsKey(alias)) continue;
        aliasOwners.putIfAbsent(alias, () => <String>{}).add(entry.key);
      }
    }
    final byAlias = <String, SessionSummary>{
      for (final entry in aliasOwners.entries)
        if (entry.value.length == 1) entry.key: byId[entry.value.single]!,
    };
    return (byId: byId, byAlias: byAlias);
  }

  /// Canonical IDs of visible catalog rows whose orchestration points to
  /// [leadSessionId]. Used to snapshot membership evidence at request start and
  /// detect membership drift without evicting on unrelated title/activity edits.
  Set<String> visibleLeadWorkerIds(String leadSessionId) =>
      _visibleLeadWorkerIds(leadSessionId);

  /// Snapshots canonical lead membership and unambiguous visible alias
  /// mappings at request start so late panel responses with drifted membership
  /// or revoked aliases can be distinguished from ordinary title/activity edits.
  ProjectAgentCatalogEvidence visibleLeadCatalogEvidence(String leadSessionId) {
    final lookup = _visibleCatalogLookup();
    return (
      workerIds: _visibleLeadWorkerIds(leadSessionId, lookup: lookup),
      aliasTargets: {
        for (final entry in lookup.byAlias.entries) entry.key: entry.value.id,
      },
    );
  }

  Set<String> _visibleLeadWorkerIds(
    String leadSessionId, {
    ({Map<String, SessionSummary> byId, Map<String, SessionSummary> byAlias})?
    lookup,
  }) {
    final resolved = lookup ?? _visibleCatalogLookup();
    if (resolved.byId.isEmpty) return const {};
    String canonical(String? raw) {
      final clean = raw?.trim() ?? '';
      if (clean.isEmpty) return '';
      return (resolved.byId[clean] ?? resolved.byAlias[clean])?.id ?? clean;
    }

    final canonicalLead = canonical(leadSessionId);
    if (canonicalLead.isEmpty) return const {};
    return {
      for (final session in resolved.byId.values)
        if (session.orchestration?.isWorker == true &&
            canonical(session.orchestration?.leadId) == canonicalLead)
          session.id,
    };
  }

  String? _resolveVisibleCanonicalId(
    String sessionId, {
    ({Map<String, SessionSummary> byId, Map<String, SessionSummary> byAlias})?
    lookup,
  }) {
    final clean = sessionId.trim();
    if (clean.isEmpty) return null;
    final resolved = lookup ?? _visibleCatalogLookup();
    return (resolved.byId[clean] ?? resolved.byAlias[clean])?.id;
  }

  Map<String, String?> _resolvePanelMemberIdentities(
    List<ProjectAgentCachedMember> members, {
    ({Map<String, SessionSummary> byId, Map<String, SessionSummary> byAlias})?
    lookup,
  }) {
    final resolved = lookup ?? _visibleCatalogLookup();
    return {
      for (final member in members)
        member.sessionId:
            (resolved.byId[member.sessionId] ??
                    resolved.byAlias[member.sessionId])
                ?.id,
    };
  }

  bool _relevantAliasesChanged(
    String leadSessionId,
    List<ProjectAgentCachedMember> members,
    ProjectAgentCatalogEvidence requestEvidence,
    ({Map<String, SessionSummary> byId, Map<String, SessionSummary> byAlias})
    lookup,
  ) {
    final usedIds = <String>{
      leadSessionId.trim(),
      for (final member in members) member.sessionId,
    }..remove('');
    for (final rawId in usedIds) {
      if (requestEvidence.aliasTargets[rawId] != lookup.byAlias[rawId]?.id) {
        return true;
      }
    }
    return false;
  }

  /// Whether canonical lead membership or any alias actually referenced by
  /// [sessionId] or [status] changed since [requestEvidence] was captured.
  bool didProjectAgentCatalogDrift(
    String sessionId,
    ProjectAgentStatus status,
    ProjectAgentCatalogEvidence requestEvidence,
  ) {
    final members = extractValidProjectAgentMembers(status);
    if (members == null) return false;
    final lookup = _visibleCatalogLookup();
    final liveWorkers = _visibleLeadWorkerIds(sessionId, lookup: lookup);
    if (!setEquals(liveWorkers, requestEvidence.workerIds)) return true;
    return _relevantAliasesChanged(sessionId, members, requestEvidence, lookup);
  }

  static bool _cachedMemberIdentityBroken(
    _CachedProjectAgentStatus cached,
    String? currentLeadCanonicalId,
    Map<String, String?> currentMemberResolutions,
  ) {
    if (cached.recordedLeadCanonicalId != null &&
        currentLeadCanonicalId != cached.recordedLeadCanonicalId) {
      return true;
    }
    return cached.recordedMemberResolutions.entries.any(
      (entry) =>
          entry.value != null &&
          currentMemberResolutions[entry.key] != entry.value,
    );
  }

  void _reconcileProjectAgentCacheWithCatalog() {
    if (_projectAgentStatuses.isEmpty) return;
    final identity = verifiedHostIdentity;
    if (identity == null) {
      _projectAgentStatuses.clear();
      return;
    }
    final lookup = _visibleCatalogLookup();
    final prefix = '$identity\n';
    for (final entry in _projectAgentStatuses.entries.toList()) {
      if (!entry.key.startsWith(prefix)) {
        _projectAgentStatuses.remove(entry.key);
        continue;
      }
      final cached = entry.value;
      final liveWorkers = _visibleLeadWorkerIds(
        cached.leadSessionId,
        lookup: lookup,
      );
      final currentLeadCanonicalId = _resolveVisibleCanonicalId(
        cached.leadSessionId,
        lookup: lookup,
      );
      final currentMemberResolutions = _resolvePanelMemberIdentities(
        cached.members,
        lookup: lookup,
      );
      if (_cachedMemberIdentityBroken(
        cached,
        currentLeadCanonicalId,
        currentMemberResolutions,
      )) {
        _projectAgentStatuses.remove(entry.key);
        continue;
      }
      final panelVisibleWorkers = {
        for (final id in currentMemberResolutions.values) ?id,
      };
      final identityChanged =
          currentLeadCanonicalId != cached.recordedLeadCanonicalId ||
          !mapEquals(
            currentMemberResolutions,
            cached.recordedMemberResolutions,
          );
      if (setEquals(liveWorkers, panelVisibleWorkers)) {
        _projectAgentStatuses[entry.key] = (
          leadSessionId: cached.leadSessionId,
          recordedLeadCanonicalId: currentLeadCanonicalId,
          status: cached.status,
          members: cached.members,
          recordedCatalogWorkerIds: liveWorkers,
          recordedMemberResolutions: currentMemberResolutions,
        );
      } else if (identityChanged ||
          !setEquals(liveWorkers, cached.recordedCatalogWorkerIds)) {
        _projectAgentStatuses.remove(entry.key);
      }
    }
  }

  ManagedOptions? cachedManagedOptions(String agent) {
    final key = _cacheKey(agent);
    return key == null ? null : _managedOptions[key];
  }

  void rememberManagedOptions(String agent, ManagedOptions value) {
    final key = _cacheKey(agent);
    if (key != null && value.available) _managedOptions[key] = value;
  }

  SessionSettings? cachedSessionSettings(String sessionId) {
    final key = _cacheKey(sessionId);
    return key == null ? null : _sessionSettings[key];
  }

  void rememberSessionSettings(SessionSettings value) {
    final key = _cacheKey(value.sessionId);
    if (key == null || value.sessionId.isEmpty) return;
    _sessionSettings
      ..remove(key)
      ..[key] = value;
    while (_sessionSettings.length > 64) {
      _sessionSettings.remove(_sessionSettings.keys.first);
    }
  }

  _CachedProjectAgentStatus? _validatedCachedProjectAgent(String sessionId) {
    final key = _projectAgentCacheKey(sessionId);
    if (key == null) return null;
    final cached = _projectAgentStatuses[key];
    if (cached == null) return null;
    final lookup = _visibleCatalogLookup();
    final liveWorkers = _visibleLeadWorkerIds(
      cached.leadSessionId,
      lookup: lookup,
    );
    final currentLeadCanonicalId = _resolveVisibleCanonicalId(
      cached.leadSessionId,
      lookup: lookup,
    );
    final currentMemberResolutions = _resolvePanelMemberIdentities(
      cached.members,
      lookup: lookup,
    );
    if (_cachedMemberIdentityBroken(
      cached,
      currentLeadCanonicalId,
      currentMemberResolutions,
    )) {
      _projectAgentStatuses.remove(key);
      return null;
    }
    final panelVisibleWorkers = {
      for (final id in currentMemberResolutions.values) ?id,
    };
    final identityChanged =
        currentLeadCanonicalId != cached.recordedLeadCanonicalId ||
        !mapEquals(currentMemberResolutions, cached.recordedMemberResolutions);
    if (!setEquals(liveWorkers, panelVisibleWorkers) &&
        (identityChanged ||
            !setEquals(liveWorkers, cached.recordedCatalogWorkerIds))) {
      _projectAgentStatuses.remove(key);
      return null;
    }
    return cached;
  }

  ProjectAgentStatus? cachedProjectAgentStatus(String sessionId) =>
      _validatedCachedProjectAgent(sessionId)?.status;

  List<ProjectAgentCachedMember>? cachedProjectAgentMembers(String sessionId) =>
      _validatedCachedProjectAgent(sessionId)?.members;

  /// Validates [status] and records its projected members under the verified
  /// host/boot/device identity.
  ///
  /// Returns `false` (and does not publish to cache) if [status] contains
  /// malformed member fields, if [expectedIdentity] no longer matches the
  /// current verified host identity, or if [requestCatalogWorkerIds] /
  /// [requestCatalogEvidence] was supplied and this Lead's catalog membership
  /// or alias resolution changed while the request was in flight in a way that
  /// contradicts [status].
  bool? rememberProjectAgentStatus(
    String sessionId,
    ProjectAgentStatus status, {
    String? expectedIdentity,
    Set<String>? requestCatalogWorkerIds,
    ProjectAgentCatalogEvidence? requestCatalogEvidence,
  }) {
    final key = _projectAgentCacheKey(sessionId);
    if (key == null) return false;
    if (expectedIdentity != null && verifiedHostIdentity != expectedIdentity) {
      return false;
    }
    final members = extractValidProjectAgentMembers(status);
    if (members == null) {
      _projectAgentStatuses.remove(key);
      return false;
    }
    final lookup = _visibleCatalogLookup();
    final liveWorkers = _visibleLeadWorkerIds(sessionId, lookup: lookup);
    final currentLeadCanonicalId = _resolveVisibleCanonicalId(
      sessionId,
      lookup: lookup,
    );
    final currentMemberResolutions = _resolvePanelMemberIdentities(
      members,
      lookup: lookup,
    );
    final panelVisibleWorkers = {
      for (final id in currentMemberResolutions.values) ?id,
    };
    final effectiveRequestWorkers =
        requestCatalogEvidence?.workerIds ?? requestCatalogWorkerIds;
    final membershipChanged =
        effectiveRequestWorkers != null &&
        !setEquals(liveWorkers, effectiveRequestWorkers);
    final relevantAliasChanged =
        requestCatalogEvidence != null &&
        _relevantAliasesChanged(
          sessionId,
          members,
          requestCatalogEvidence,
          lookup,
        );
    if (relevantAliasChanged ||
        (membershipChanged && !setEquals(panelVisibleWorkers, liveWorkers))) {
      _projectAgentStatuses.remove(key);
      return false;
    }
    _projectAgentStatuses
      ..remove(key)
      ..[key] = (
        leadSessionId: sessionId,
        recordedLeadCanonicalId: currentLeadCanonicalId,
        status: status,
        members: members,
        recordedCatalogWorkerIds: liveWorkers,
        recordedMemberResolutions: currentMemberResolutions,
      );
    while (_projectAgentStatuses.length > 64) {
      _projectAgentStatuses.remove(_projectAgentStatuses.keys.first);
    }
    return true;
  }

  void _forgetCachedOptions(String address) {
    bool owned(String key) => key.startsWith('$address\n');
    _managedOptions.removeWhere((key, _) => owned(key));
    _sessionSettings.removeWhere((key, _) => owned(key));
    _projectAgentStatuses.removeWhere((key, _) => owned(key));
  }

  Timer? _pairTimer;
  static const _catalogReadInterval = Duration(seconds: 5);
  final _catalogClock = Stopwatch()..start();
  final Duration Function()? _catalogElapsed;
  Duration _nextCatalogRead = Duration.zero;
  Duration get _catalogTime => _catalogElapsed?.call() ?? _catalogClock.elapsed;
  Timer? _catalogReadWake;
  bool _catalogVisible = false, _catalogDirty = false;
  final _catalogSurfaces = <Object, bool>{};
  bool get inboxVisible => _catalogSurfaces.containsValue(true);
  int get inboxControlChanges => _inboxControlChanges;
  int _inboxControlChanges = 0;
  StreamSubscription<ConversationUpdate>? _catalogSubscription;
  int _catalogWatchEpoch = 0;
  bool _watchingActivityPatches = false;
  bool _catalogWatchNeedsBaseline = false;
  bool get _wantActivityPatches => _catalogSurfaces.isNotEmpty && !inboxVisible;
  bool _foreground = true;
  bool get isForeground => _foreground;
  int _foregroundEpoch = 0;
  int _routeRecovery = 0;
  int get routeRecovery => _routeRecovery;

  /// 在处理目录流的一批变化时加一。没有自己事件流的收件箱会话据此补读。
  int get catalogChanges => _catalogChanges;
  int _catalogChanges = 0;
  bool _disposed = false;
  Future<void> _indexWrites = Future<void>.value();
  Future<void> _snapshotTasks = Future<void>.value();
  Future<void>? _connectFlight;
  Future<void>? _clientDrain;
  StreamSubscription<void>? _networkSubscription;
  StreamSubscription<ConnectionRouteState>? _routeSubscription;
  StreamSubscription<ConnectionRouteFailure>? _routeFailureSubscription;
  StreamSubscription<StreamAttemptDetails>? _streamAttemptSubscription;
  ConnectionRouteState get routeState =>
      client?.routeState ?? ConnectionRouteState.public;

  void _watchNetwork() {
    if (_disposed ||
        !_foreground ||
        client == null ||
        networkChanges == null ||
        _networkSubscription != null) {
      return;
    }
    final observed = client!;
    _networkSubscription = networkChanges!.listen(
      (_) {
        if (!_foreground || !identical(client, observed)) return;
        if (observed.accessState == null && !busy) {
          // The refresh records the particular request that failed.
          unawaited(refresh(background: true).catchError((Object _) {}));
          return;
        }
        final computer = diagnostics.captureComputer(observed);
        unawaited(
          observed.networkChanged().catchError((Object error) {
            if (!_disposed && identical(client, observed)) {
              diagnostics.recordError(
                error,
                source: DiagnosticErrorSource.host,
                hostKey: observed.connection.baseUri.origin,
                request: DiagnosticRequest.networkProbe,
                computer: computer,
              );
            }
          }),
        );
      },
      onError: (Object error) {
        if (!_disposed && identical(client, observed)) {
          diagnostics.recordError(
            error,
            source: DiagnosticErrorSource.platform,
          );
        }
      },
    );
  }

  void _closeClient() {
    unawaited(_networkSubscription?.cancel());
    _networkSubscription = null;
    unawaited(_routeSubscription?.cancel());
    _routeSubscription = null;
    unawaited(_routeFailureSubscription?.cancel());
    _routeFailureSubscription = null;
    unawaited(_streamAttemptSubscription?.cancel());
    _streamAttemptSubscription = null;
    final previous = client;
    client = null;
    _accessEndingLocally = null;
    if (previous == null) return;
    _diagnosticAccess = null;
    _diagnosticDeviceChange = null;
    _diagnosticPairing = null;
    diagnostics.suspendComputer(previous);
    final retirement = _retiringClients[previous];
    Future<void> closeRetired() async {
      try {
        await retirement;
      } catch (_) {
        // Cleanup failure must still close the detached transport.
      } finally {
        previous.close();
        await previous.closeAndWait();
      }
    }

    // A definite account ending already owns this client for its one logout.
    // Detach it immediately; close only after that bounded request/cleanup so
    // closing the HTTP pool cannot cancel logout before it is dispatched.
    if (retirement == null) {
      previous.close();
    } else {
      previous.setForeground(false);
    }
    _clientDrain = Future.wait([
      ?_clientDrain,
      if (retirement == null) previous.closeAndWait() else closeRetired(),
    ]).then((_) {});
  }

  Future<void>? _refreshFlight;
  int? _refreshGeneration;
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void synchronizeAccess() {
    if (_disposed) return;
    access = client?.accessState;
    if (requiresAuthorization) {
      if (current != null) {
        diagnostics.recordConnection(
          hostKey: current!.address,
          state: DiagnosticConnectionState.accessEnded,
        );
        if (access?.status == 'ended') _markEnded(current!.address);
      }
      _invalidateSnapshot();
      pending = [];
    } else if (access?.approved == true) {
      _checkSnapshotIdentity(access!);
    }
    _changed();
  }

  void setForeground(bool value) {
    if (_disposed) return;
    final clearOffline = value && !_foreground && hasRepeatedConnectionFailures;
    if (_foreground != value) {
      ++_foregroundEpoch;
      // Only failures in the current foreground should mark the computer
      // offline while the route is being verified again.
      if (value) _connectionFailures = 0;
    }
    _foreground = value;
    client?.setForeground(value);
    if (!value) {
      _resetTaskSummary(retain: true);
      _stopBackgroundRetry();
      if (_refreshVisible) busy = false;
      _refreshVisible = false;
      _recoveryIndicator?.cancel();
      _recoveryIndicator = null;
      _showRecovery = false;
      _refreshFlight = null;
      _refreshGeneration = null;
      unawaited(_networkSubscription?.cancel());
      _networkSubscription = null;
      _catalogSubscription?.cancel();
      _catalogSubscription = null;
      _catalogReadWake?.cancel();
      _catalogReadWake = null;
      _pairTimer?.cancel();
      _pairTimer = null;
    } else {
      _watchNetwork();
      _watchPairing();
      _scheduleCatalogRead();
    }
    if (clearOffline) _changed();
  }

  /// Track the displayed panes independently during transitions and split views.
  void setCatalogSurface(
    Object surface, {
    required bool visible,
    bool home = false,
  }) {
    if (_disposed || _catalogSurfaces[surface] == (visible ? home : null)) {
      return;
    }
    final homeWasVisible = inboxVisible;
    if (visible) {
      _catalogSurfaces[surface] = home;
    } else {
      _catalogSurfaces.remove(surface);
    }
    setCatalogVisible(_catalogSurfaces.isNotEmpty);
    if (_catalogSurfaces.isNotEmpty) _updateCatalogWatch();
    if (homeWasVisible != inboxVisible) _changed();
  }

  // The host's two global projections share one stream slot. A fresh read
  // after switching covers any notices during the subscription gap.
  void _updateCatalogWatch() {
    final previous = _catalogSubscription;
    if (previous == null || _watchingActivityPatches == _wantActivityPatches) {
      return;
    }
    ++_catalogWatchEpoch;
    _catalogSubscription = null;
    _catalogWatchNeedsBaseline = true;
    _resetTaskSummary(retain: true);
    unawaited(previous.cancel().whenComplete(_watchCatalog));
  }

  void setCatalogVisible(bool visible) {
    if (_catalogVisible == visible) return;
    _catalogVisible = visible;
    if (visible) {
      _scheduleCatalogRead();
    } else {
      _catalogReadWake?.cancel();
      _catalogReadWake = null;
    }
  }

  bool get _canReadDirtyCatalog =>
      !_disposed &&
      _foreground &&
      _catalogVisible &&
      _catalogDirty &&
      access?.approved == true &&
      routeState != ConnectionRouteState.recovering &&
      _connectFlight == null &&
      _refreshFlight == null &&
      _backgroundRetry == null;

  void _scheduleCatalogRead() {
    if (!_canReadDirtyCatalog || _catalogReadWake != null) return;
    final wait = _nextCatalogRead - _catalogTime;
    _catalogReadWake = Timer(wait, () {
      _catalogReadWake = null;
      if (!_canReadDirtyCatalog) return;
      if (_catalogTime < _nextCatalogRead) {
        _scheduleCatalogRead();
        return;
      }
      if ((client?.requestBackoffRemaining ?? Duration.zero) > Duration.zero) {
        _retryBackgroundRead(catalogInvalidation: true);
        return;
      }
      _scheduleRefresh(background: true, catalogInvalidation: true).ignore();
    });
  }

  void _clearCatalogRefresh() {
    _catalogDirty = false;
    _nextCatalogRead = Duration.zero;
    _catalogWatchNeedsBaseline = false;
    _catalogPatchReplay = null;
    _catalogReadWake?.cancel();
    _catalogReadWake = null;
  }

  Future<void> resume() {
    setForeground(true);
    return _scheduleRefresh(background: true, traceConnection: true);
  }

  void _watchPairing() {
    if (_disposed ||
        !_foreground ||
        access?.status != 'pending' ||
        _pairTimer?.isActive == true) {
      return;
    }
    final epoch = generation;
    _pairTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_pollPair(epoch)),
    );
  }

  void _watchCatalog() {
    final connection = client,
        epoch = generation,
        foregroundEpoch = _foregroundEpoch;
    if (!_foreground ||
        connection == null ||
        access?.approved != true ||
        connection.routeState == ConnectionRouteState.recovering ||
        !connection.supportsControl ||
        _catalogSubscription != null) {
      return;
    }
    final watchEpoch = ++_catalogWatchEpoch;
    final computer = diagnostics.captureComputer(connection);
    final activityPatches = _watchingActivityPatches = _wantActivityPatches;
    bool observing() =>
        !_disposed &&
        _foreground &&
        watchEpoch == _catalogWatchEpoch &&
        epoch == generation &&
        foregroundEpoch == _foregroundEpoch &&
        identical(client, connection);
    // 断开期间的变化不会补发：重新订阅成功（session-ready）后按变化处理一次。
    var interrupted = false;
    var readingReceipts = false, receiptsChanged = false;
    Future<void> reconcileReceipts() async {
      receiptsChanged = true;
      if (readingReceipts) return;
      readingReceipts = true;
      try {
        while (observing() && receiptsChanged) {
          receiptsChanged = false;
          final identity = access;
          if (identity == null || !identity.approved) return;
          try {
            final requests = await connection.reconcilePending();
            if (observing() &&
                access?.approved == true &&
                access?.bootId == identity.bootId &&
                access?.device?.id == identity.device?.id &&
                (pending.isNotEmpty || requests.isNotEmpty)) {
              pending = requests;
              _changed();
            }
          } catch (_) {
            // Keep pending receipts and check again on a later control notice.
          }
        }
      } finally {
        readingReceipts = false;
      }
    }

    final events = activityPatches
        ? connection.watchCatalogPatches()
        : connection.watchSession('');
    _catalogSubscription = events.listen(
      (update) {
        if (!observing()) return;
        final type = update.event.type;
        if (type == 'disconnected') interrupted = true;
        if (type == 'disconnected' || type == 'unavailable') {
          final wasCurrent = taskSummaryCurrent;
          _resetTaskSummary(retain: true);
          if (wasCurrent) _changed();
        }
        final ready = type == 'session-ready';
        final needsBaseline =
            ready && (interrupted || _catalogWatchNeedsBaseline);
        if (ready) {
          interrupted = false;
          _catalogWatchNeedsBaseline = false;
        }
        final state = switch (update.event.type) {
          'connected' => DiagnosticConnectionState.connected,
          'access-ended' => DiagnosticConnectionState.accessEnded,
          'access-changed' => DiagnosticConnectionState.accessChanged,
          _ => null,
        };
        if (type == 'disconnected' || type == 'unavailable') {
          diagnostics.recordStreamDisconnect(
            hostKey: connection.connection.baseUri.origin,
            event: update.event,
            computer: computer,
          );
        } else if (state != null) {
          diagnostics.recordConnection(
            hostKey: connection.connection.baseUri.origin,
            state: state,
            computer: computer,
          );
        }
        if (['access-ended', 'access-changed'].contains(update.event.type)) {
          _catalogPatchReplay = null;
          _resetTaskSummary();
          synchronizeAccess();
        }
        if (!activityPatches &&
            (type == 'session-ready' || type == 'catalog-invalidated')) {
          _receiveTaskSummaryEvent(update.event);
        }
        if (type == 'control-changed') {
          unawaited(reconcileReceipts());
          // The host can settle an approval without a directory notice.
          // Home follows up at its own cadence without dirtying the catalog.
          ++_inboxControlChanges;
          if (inboxVisible) _changed();
        } else if (needsBaseline ||
            type == 'catalog-invalidated' ||
            type == 'access-changed') {
          if (activityPatches &&
              type == 'catalog-invalidated' &&
              _tryCatalogPatch(update.event.data['catalogPatch'])) {
            return;
          }
          _catalogDirty = true;
          _scheduleCatalogRead();
        }
      },
      onError: (Object e) {
        if (observing()) {
          _resetTaskSummary(retain: true);
          _catalogStale = true;
          refreshError = e;
          _refreshFailed(
            e,
            accessConfirmed: false,
            request: DiagnosticRequest.catalogStream,
            computer: computer,
          );
          _retryBackgroundRead(catalogInvalidation: true);
          _changed();
        }
      },
      onDone: () {
        if (observing()) {
          _resetTaskSummary(retain: true);
          _catalogSubscription = null;
          synchronizeAccess();
        }
      },
    );
  }

  bool _tryCatalogPatch(Object? patch) {
    final before = catalog;
    if (patch == null ||
        before == null ||
        catalogIsCached ||
        catalogIsStale ||
        _connectFlight != null ||
        !_catalogVisible) {
      return false;
    }
    final result = applyCatalogSessionPatch(before, patch);
    if (result == null) return false;
    final replay = _catalogPatchReplay?.patches;
    // Bound replay when the fallback read is unusually slow.
    if (replay != null && replay.length >= 32) return false;
    replay?.add(patch);
    if (!identical(result.catalog, before)) {
      _catalog = result.catalog;
      _reconcileProjectAgentCacheWithCatalog();
      _changed();
    }
    return !result.needsReadState;
  }

  /// Loading the saved computers; account events wait for it.
  Future<void>? _initialization;
  bool _initializing = false;
  List<SavedHost> _initialEntries = const [];
  Future<void> initialize() => _initialization = _initialize();
  Future<void> get savedComputersReady => _initialization ?? Future.value();
  Future<void> _initialize() async {
    _initializing = true;
    final epoch = generation;
    final initialIndex = saved;
    restoringSelection = true;
    _changed();
    try {
      final value = await store.read('host.index.v1');
      if (_disposed) return;
      final loaded = value == null
          ? <SavedHost>[]
          : (jsonDecode(value) as List<Object?>).map((item) {
              final data = jsonObject(item);
              return SavedHost(
                address: data['address'] as String,
                name: data['name'] as String,
                login: AccountLogin.fromJson(data['login']),
                authorized: data['authorized'] != false,
              );
            }).toList();
      // An account ending still needs the disk pairings when a newer pairing
      // now owns the visible index and selection.
      _initialEntries = loaded;
      // Account invalidation cancels selection restoration, but must still
      // load the index so endLogin can remove every old pairing. A computer
      // selected or remembered meanwhile owns its newer index instead.
      if (!identical(saved, initialIndex) ||
          epoch != generation && current != null) {
        return;
      }
      if (value != null) {
        saved = loaded;
      }
      final last = await store.read('host.selection.v1');
      if (_disposed || epoch != generation) return;
      if (saved.isNotEmpty && current == null) {
        final selected =
            saved.where((host) => host.address == last).firstOrNull ??
            saved.first;
        unawaited(
          connect(selected.address, name: selected.name).catchError((Object _) {
            /* Offline startup retains the selected snapshot. */
          }),
        );
      }
    } catch (_) {
      if (!_disposed && epoch == generation) {
        error = const FormatException('Invalid saved computers');
      }
    } finally {
      _initializing = false;
      restoringSelection = false;
      _changed();
    }
  }

  static HostConnection connection(String value) {
    final uri = Uri.parse(value.trim());
    // The desktop QR contains a pairing route, never executable commands.
    if (uri.hasQuery ||
        uri.userInfo.isNotEmpty ||
        !['', '/'].contains(uri.path) ||
        (uri.hasFragment && !['/pair', ''].contains(uri.fragment))) {
      throw const FormatException('Invalid computer address');
    }
    final origin = Uri.parse(uri.origin);
    return origin.scheme == 'https'
        ? HostConnection.https(origin)
        : HostConnection.lan(origin);
  }

  /// Uses the notification's original pairing without switching the inbox.
  Future<ControlResult> approvePushAction(
    PushApprovalAction action, {
    required String owner,
    required bool Function() isCurrent,
  }) async {
    const unauthorized = ApiException(
      'access_ended',
      controlOutcome: 'not-dispatched',
    );
    await _initialization;
    if (_disposed || !isCurrent() || accountId?.call() != owner) {
      throw unauthorized;
    }
    final login = await accountLogin?.call();
    if (login?.accountId != owner || action.device != action.ref) {
      throw unauthorized;
    }
    final entry = saved.where((entry) {
      final uri = Uri.tryParse(entry.address);
      return entry.authorized &&
          entry.login == login &&
          uri != null &&
          isOfficialRelay(uri) &&
          uri.host == '${action.device}.control.remote.agentkib.com';
    }).firstOrNull;
    if (entry == null) throw unauthorized;
    final epoch = _loginEpoch;
    final pairingEpoch = _pairingEpochs[entry.address];
    if (current?.address == entry.address && client == null) {
      // The saved selection can become visible before its client is installed.
      final ready = Completer<void>();
      void check() {
        if (!ready.isCompleted &&
            (client != null || current?.address != entry.address || !busy)) {
          ready.complete();
        }
      }

      addListener(check);
      try {
        await ready.future.timeout(
          const Duration(seconds: 3),
          onTimeout: () {},
        );
      } finally {
        removeListener(check);
      }
    }
    final connected = current?.address == entry.address ? client : null;
    bool eligible() =>
        !_disposed &&
        epoch == _loginEpoch &&
        pairingEpoch == _pairingEpochs[entry.address] &&
        isCurrent() &&
        accountId?.call() == owner &&
        !_authorizationDrains.containsKey(entry.address) &&
        saved.any(
          (value) =>
              value.address == entry.address &&
              value.authorized &&
              value.login == login,
        ) &&
        (current?.address == entry.address
            ? identical(client, connected)
            : connected == null);
    if (!eligible()) throw unauthorized;
    if (connected != null) {
      return connected.approvePushAction(
        action,
        accountId: owner,
        isCurrent: eligible,
      );
    }
    // A cold connection to another computer must only use the saved pairing.
    // Its HTTPS transport has no direct connection probes or catalog streams.
    if (current?.address == entry.address) throw unauthorized;
    final route = connection(entry.address);
    final savedCredentials = await SecureHostCredentials(
      store,
    ).read(route.storageKey);
    // A late Set-Cookie from a detached request must not restore revoked or
    // replaced credentials. Only the selected client publishes credentials.
    final credentials = MemoryCredentialStore();
    await credentials.write(route.storageKey, savedCredentials);
    if (!eligible() || _pushApprovalClients.containsKey(entry.address)) {
      throw unauthorized;
    }
    final target = AgentKibClient(
      connection: route,
      credentialStore: credentials,
      pendingStore: SecurePendingControls(store),
      requestBackoff: _requestBackoffs.putIfAbsent(
        route.storageKey,
        HostRequestBackoff.new,
      ),
    );
    final closed = Completer<void>();
    _pushApprovalClients[entry.address] = (
      client: target,
      closed: closed.future,
    );
    try {
      return await target.approvePushAction(
        action,
        accountId: owner,
        isCurrent: eligible,
      );
    } finally {
      if (eligible() &&
          target.accessState?.status == 'ended' &&
          !_isDiagnosticOriginRetired(route.baseUri)) {
        diagnostics.clearForAuthorizationChange();
      }
      try {
        await target.closeAndWait();
      } finally {
        _pushApprovalClients.remove(entry.address);
        closed.complete();
      }
    }
  }

  Future<void> connect(String address, {String? name}) {
    final operation = _connect(address, name: name);
    _connectFlight = operation;
    return operation.whenComplete(() {
      if (identical(_connectFlight, operation)) {
        _connectFlight = null;
        _scheduleCatalogRead();
      }
    });
  }

  /// A cached row is navigation metadata, never evidence of current access.
  Future<void> ensureConnected() async {
    final epoch = generation;
    final operation = _connectFlight;
    if (operation != null) {
      await operation;
    } else {
      await refresh();
    }
    if (_disposed || epoch != generation || client == null) {
      throw const ApiException('connection_closed');
    }
    if (access?.approved != true) {
      throw const ApiException('authentication_required');
    }
  }

  Future<void> _connect(String address, {String? name}) async {
    if (_disposed) return;
    final connection = HostRepository.connection(address);
    final attempt = _HostAccessAttempt(
      diagnostics,
      connection,
      _diagnosticBoundary(connection.baseUri.origin),
    );
    final epoch = generation + 1;
    try {
      await _connectHost(connection, attempt, name: name);
    } catch (error) {
      if (!_disposed && generation == epoch) {
        attempt.finish(DiagnosticConnectionState.disconnected, error: error);
        if (_isTransientHostRead(error)) _retryBackgroundRead();
      }
      rethrow;
    } finally {
      attempt.finish(DiagnosticConnectionState.closed);
    }
  }

  Future<void> _connectHost(
    HostConnection connection,
    _HostAccessAttempt attempt, {
    String? name,
  }) async {
    final epoch = ++generation;
    _stopBackgroundRetry();
    _pairTimer?.cancel();
    _catalogSubscription?.cancel();
    _catalogSubscription = null;
    _closeClient();
    current = SavedHost(
      address: connection.baseUri.origin,
      name:
          name ??
          saved
              .where((v) => v.address == connection.baseUri.origin)
              .firstOrNull
              ?.name ??
          connection.baseUri.host,
    );
    access = null;
    _resetCatalog();
    _snapshotInvalidated = false;
    pending = [];
    busy = true;
    error = null;
    _changed();
    final authorizationDrain = _authorizationDrains[connection.baseUri.origin];
    if (authorizationDrain != null) {
      await authorizationDrain;
      if (_disposed || epoch != generation) return;
    }
    if (_pushApprovalClients[connection.baseUri.origin] case final approval?) {
      approval.client.close();
      await approval.closed;
      if (_disposed || epoch != generation) return;
    }
    if (saved.any((v) => v.address == current!.address && v.authorized)) {
      unawaited(_saveSelection(current!.address).catchError((Object _) {}));
      await _restoreSnapshot(connection, epoch);
    }
    if (_clientDrain != null) await _clientDrain;
    if (_disposed || epoch != generation) return;
    final credentials = SecureHostCredentials(store),
        requestStore = SecurePendingControls(store);
    if (saved.any(
      (entry) =>
          entry.address == connection.baseUri.origin && !entry.authorized,
    )) {
      // An earlier failed secure-store deletion must not revive an ended
      // pairing merely because its computer is selected again.
      await credentials.write(connection.storageKey, null);
      if (_disposed || epoch != generation) return;
    }
    final next =
        clientFactory?.call(connection, credentials, requestStore) ??
        AgentKibClient(
          connection: connection,
          credentialStore: credentials,
          pendingStore: requestStore,
          requestBackoff: _requestBackoffs.putIfAbsent(
            connection.storageKey,
            HostRequestBackoff.new,
          ),
        );
    client = next;
    attempt.client = next;
    _watchStreamAttempts(next, epoch);
    next.setForeground(_foreground);
    ConnectionRouteState? lastRoute;
    _routeSubscription = next.routeChanges.listen((route) {
      if (_disposed || epoch != generation || !identical(client, next)) return;
      _updateRoutePresentation(route);
      if (route == ConnectionRouteState.recovering) {
        _resetTaskSummary(retain: true);
        _catalogStale = true;
      }
      final recovered =
          lastRoute == ConnectionRouteState.recovering &&
          route != ConnectionRouteState.recovering;
      if (recovered) ++_routeRecovery;
      if (lastRoute != route) {
        diagnostics.recordRoute(
          hostKey: connection.baseUri.origin,
          route: route,
          computer: route == next.transportRoute
              ? diagnostics.computerScope(next)
              : null,
        );
        lastRoute = route;
      }
      synchronizeAccess();
      if (recovered && _foreground && access?.approved == true) {
        unawaited(
          refresh(background: true).catchError((Object _) {
            /* A later verified route retries safe reads; errors stay visible. */
          }),
        );
      }
    });
    _routeFailureSubscription = next.routeFailures.listen((failure) {
      if (_disposed || epoch != generation || !identical(client, next)) return;
      diagnostics.recordRouteFailure(
        hostKey: connection.baseUri.origin,
        failure: failure,
      );
      // Ignore individual transports/candidates; only a completed, failed
      // recovery round establishes that no verified route was available.
      if (_foreground &&
          routeState == ConnectionRouteState.recovering &&
          failure.stage == ConnectionRouteFailureStage.recovery &&
          const {
            ConnectionRouteFailureCategory.network,
            ConnectionRouteFailureCategory.timeout,
            ConnectionRouteFailureCategory.tls,
          }.contains(failure.category)) {
        ++_connectionFailures;
        _changed();
      }
    });
    _watchNetwork();
    access = null;
    pending = [];
    error = null;
    busy = true;
    _changed();
    var request = DiagnosticRequest.access;
    var computer = attempt.boundary.scope;
    try {
      final initial = await next.connect();
      if (epoch != generation || !identical(client, next)) return;
      attempt.phase = StreamDisconnectPhase.validation;
      final result = await _completeAccountLogin(next, initial, epoch);
      if (epoch != generation) return;
      attempt.approvedDevice = _approvedDiagnosticDevice(result);
      final verified = _acceptDiagnosticAccess(
        next,
        result,
        epoch,
        attempt.boundary,
        attempt: attempt,
      );
      computer = diagnostics.withComputerProof(computer, verified);
      access = result;
      attempt.finish(
        result.approved
            ? DiagnosticConnectionState.connected
            : DiagnosticConnectionState.unavailable,
        computer: computer,
        verifyStart:
            verified != null &&
            _canLinkDiagnosticStart(
              attempt,
              next,
              epoch,
              attempt.approvedDevice,
            ),
        error: result.approved
            ? null
            : const ApiException('authentication_required'),
      );
      if (result.approved) _connectionFailures = 0;
      diagnostics.recordConnection(
        hostKey: connection.baseUri.origin,
        state: result.approved
            ? DiagnosticConnectionState.ready
            : DiagnosticConnectionState.unavailable,
        protocolVersion: result.protocolVersion,
        capabilities: DiagnosticCapabilities.fromAccess(result),
        computer: computer,
      );
      _watchPairing();
      if (result.approved) {
        // 为同一 boot 和设备保存的目录立即可用，新目录在后面读取并替换它。
        if (_confirmCatalog(result)) _changed();
        await _remember();
        if (epoch != generation) return;
        unawaited(refreshTaskSummary());
        request = DiagnosticRequest.catalog;
        final data = await _readCatalog(next, () => epoch == generation);
        if (epoch == generation) {
          await _receiveCatalog(data, result);
          if (epoch != generation) return;
          request = DiagnosticRequest.pendingControls;
          final requests = await next.pendingControls();
          if (epoch == generation) pending = requests;
        }
        if (epoch == generation) _watchCatalog();
      } else {
        _invalidateSnapshot();
      }
    } catch (e) {
      if (epoch == generation) {
        if (attempt.finished) {
          _refreshFailed(
            e,
            accessConfirmed: access?.approved == true,
            request: request,
            computer: computer,
          );
        }
        _catalogStale = true;
        error = e;
        synchronizeAccess();
      }
      rethrow;
    } finally {
      if (epoch == generation) {
        busy = false;
        _changed();
      }
    }
  }

  void _watchStreamAttempts(AgentKibClient next, int epoch) {
    final identifiers = <int, (int, DiagnosticComputerScope)>{};
    _streamAttemptSubscription = next.streamAttempts.listen((event) {
      if (_disposed ||
          epoch != generation ||
          !identical(client, next) ||
          access?.status == 'ended') {
        return;
      }
      if (event.state == StreamAttemptState.started) {
        identifiers[event.attemptId] = (
          diagnostics.nextConnectionAttempt(),
          diagnostics.captureComputer(next),
        );
      }
      final id = identifiers[event.attemptId];
      if (event.state == StreamAttemptState.failed ||
          event.state == StreamAttemptState.cancelled) {
        identifiers.remove(event.attemptId);
      }
      if (id == null) return;
      diagnostics.recordConnectionAttempt(
        attemptId: id.$1,
        hostKey: next.connection.baseUri.origin,
        computer: id.$2,
        sessionKey: event.sessionId.isEmpty ? null : event.sessionId,
        channel: event.sessionId.isEmpty
            ? DiagnosticConnectionChannel.catalog
            : DiagnosticConnectionChannel.conversation,
        state: switch (event.state) {
          StreamAttemptState.started => DiagnosticConnectionState.connecting,
          StreamAttemptState.connected => DiagnosticConnectionState.connected,
          StreamAttemptState.failed => DiagnosticConnectionState.disconnected,
          StreamAttemptState.cancelled => DiagnosticConnectionState.closed,
        },
        request: event.sessionId.isEmpty
            ? DiagnosticRequest.catalogStream
            : DiagnosticRequest.conversationStream,
        phase: event.phase,
        route: event.route,
        elapsedMs: event.elapsedMs,
        reason: event.reason,
        httpStatus: event.httpStatus,
        retryDelayMs: event.retryDelayMs,
      );
    });
  }

  Future<void> pair(String code, String deviceName) async {
    final authorizationDrain = _authorizationDrains[current?.address];
    if (authorizationDrain != null) await authorizationDrain;
    final connection = client;
    if (connection == null || busy) return;
    final epoch = generation;
    final origin = connection.connection.baseUri.origin;
    busy = true;
    error = null;
    _changed();
    final pairing = Object();
    try {
      // The pairing can commit before the SDK's follow-up access read. Retire
      // the previous scope before dispatch, and fence concurrent access reads.
      _accessEndingLocally = null;
      _diagnosticPairing = pairing;
      _diagnosticAccess = null;
      _diagnosticDeviceChange = null;
      _diagnosticDevices.remove(origin);
      final invalidation = diagnostics.invalidateBeforePairing(origin);
      final boundary = _diagnosticBoundary(
        origin,
        connected: connection,
        forPairing: true,
      );
      await invalidation;
      if (epoch != generation || !identical(client, connection)) return;
      final initial = await connection.pair(code: code, deviceName: deviceName);
      if (epoch != generation || !identical(client, connection)) return;
      final result = await _completeAccountLogin(connection, initial, epoch);
      if (epoch != generation) return;
      if (identical(_diagnosticPairing, pairing)) _diagnosticPairing = null;
      _acceptDiagnosticAccess(connection, result, epoch, boundary);
      access = result;
      if (result.approved) {
        await _remember(paired: true);
        if (epoch == generation) await refresh();
      } else if (result.status == 'pending') {
        _pairTimer?.cancel();
        _watchPairing();
      }
    } catch (e) {
      if (epoch == generation) {
        error = e;
        synchronizeAccess();
      }
      rethrow;
    } finally {
      if (identical(_diagnosticPairing, pairing)) _diagnosticPairing = null;
      if (epoch == generation) {
        busy = false;
        _changed();
      }
    }
  }

  bool _polling = false;
  Future<void> _pollPair(int epoch) async {
    if (_disposed || !_foreground || _polling || epoch != generation) return;
    _polling = true;
    try {
      await refresh();
      if (epoch == generation && access?.status != 'pending') {
        _pairTimer?.cancel();
      }
    } catch (_) {
      /* Reading is safe to repeat; the user can cancel pairing. */
    } finally {
      _polling = false;
    }
  }

  Future<void> refresh({bool background = false}) =>
      _scheduleRefresh(background: background);

  Future<void> _scheduleRefresh({
    required bool background,
    bool traceConnection = false,
    bool catalogInvalidation = false,
  }) {
    final connection = client;
    if (_disposed || !_foreground || connection == null) {
      return Future<void>.value();
    }
    if (_connectFlight != null) return _connectFlight!;
    final epoch = generation;
    if (_refreshGeneration == epoch && _refreshFlight != null) {
      // A user refresh joining an automatic read still owns visible feedback.
      if (!background && !_refreshVisible) {
        _refreshVisible = true;
        busy = true;
        _changed();
      }
      return _refreshFlight!;
    }
    _nextCatalogRead = _catalogTime + _catalogReadInterval;
    final operation = _refresh(
      connection,
      epoch,
      _foregroundEpoch,
      background: background,
      traceConnection: traceConnection,
      catalogInvalidation: catalogInvalidation,
    );
    _refreshGeneration = epoch;
    _refreshFlight = operation;
    return operation.whenComplete(() {
      if (identical(_refreshFlight, operation)) {
        _refreshFlight = null;
        _refreshGeneration = null;
        _scheduleCatalogRead();
      }
    });
  }

  Future<void> _refresh(
    AgentKibClient connection,
    int epoch,
    int foregroundEpoch, {
    required bool background,
    required bool traceConnection,
    required bool catalogInvalidation,
  }) async {
    bool current() =>
        !_disposed &&
        _foreground &&
        epoch == generation &&
        foregroundEpoch == _foregroundEpoch;
    // Approval polling must stay cancellable even if its access read hangs.
    // Explicit reads expose progress; automatic reads retain the current view.
    _backgroundRetry?.cancel();
    _backgroundRetry = null;
    _refreshVisible = !background || !canDisplayConnectedContent;
    if (access?.status != 'pending' && _refreshVisible) busy = true;
    refreshError = null;
    error = null;
    _changed();
    var accessConfirmed = false;
    var request = DiagnosticRequest.access;
    final boundary = _diagnosticBoundary(
      connection.connection.baseUri.origin,
      connected: connection,
    );
    var computer = boundary.scope;
    final attempt = traceConnection
        ? _HostAccessAttempt(
            diagnostics,
            connection.connection,
            boundary,
            client: connection,
          )
        : null;
    try {
      if (traceConnection &&
          connection.connection.isLan &&
          connection.hostInfo == null) {
        request = DiagnosticRequest.info;
        attempt?.request = request;
        await connection.info();
        if (!current()) return;
      }
      request = DiagnosticRequest.access;
      attempt?.request = request;
      final initial = await connection.accessWhenAvailable();
      if (!current()) return;
      attempt?.phase = StreamDisconnectPhase.validation;
      final identity = await _completeAccountLogin(connection, initial, epoch);
      if (!current()) return;
      final device = _approvedDiagnosticDevice(identity);
      attempt?.approvedDevice = device;
      final verified = _acceptDiagnosticAccess(
        connection,
        identity,
        epoch,
        boundary,
        attempt: attempt,
      );
      computer = diagnostics.withComputerProof(computer, verified);
      access = identity;
      attempt?.finish(
        identity.approved
            ? DiagnosticConnectionState.connected
            : DiagnosticConnectionState.unavailable,
        computer: computer,
        verifyStart:
            verified != null &&
            _canLinkDiagnosticStart(attempt, connection, epoch, device),
        error: identity.approved
            ? null
            : const ApiException('authentication_required'),
      );
      accessConfirmed = true;
      _connectionFailures = 0;
      if (!identity.approved) {
        _invalidateSnapshot();
        pending = [];
        _watchPairing();
      } else {
        // 读取失败或线路恢复后留下的目录重新可用，直到新读到的目录替换它。
        if (_confirmCatalog(identity)) _changed();
        await _remember();
        if (!current()) return;
        if (!_watchingActivityPatches && !taskSummaryCurrent) {
          unawaited(refreshTaskSummary());
        }
        if (!catalogInvalidation || _catalogVisible || _refreshVisible) {
          request = DiagnosticRequest.catalog;
          final next = await _readCatalog(connection, current);
          if (!current()) return;
          await _receiveCatalog(next, identity);
          if (!current()) return;
          request = DiagnosticRequest.pendingControls;
          final requests = await connection.pendingControls();
          if (current()) pending = requests;
        } else {
          // The page was covered while this refresh was checking access.
          _catalogDirty = true;
        }
        if (current()) _watchCatalog();
      }
      if (current()) {
        error = null;
        _stopBackgroundRetry();
      }
    } catch (e) {
      if (current()) {
        attempt?.finish(DiagnosticConnectionState.disconnected, error: e);
        _catalogStale = true;
        _refreshFailed(
          e,
          accessConfirmed: accessConfirmed,
          request: request,
          computer: computer,
        );
        if (_refreshVisible) {
          error = e;
          if (background && _isTransientHostRead(e)) {
            _retryBackgroundRead(catalogInvalidation: catalogInvalidation);
          }
        } else {
          refreshError = e;
          _retryBackgroundRead(catalogInvalidation: catalogInvalidation);
        }
        synchronizeAccess();
      }
      rethrow;
    } finally {
      attempt?.finish(DiagnosticConnectionState.closed);
      if (current()) {
        busy = false;
        _refreshVisible = false;
        _changed();
      }
    }
  }

  Future<void> reconcile() async {
    final connection = client, epoch = generation;
    if (connection == null) return;
    final result = await connection.reconcilePending();
    if (epoch == generation) {
      pending = result;
      _changed();
      await refresh();
    }
  }

  Future<void> refreshPending() async {
    final connection = client, epoch = generation;
    if (_disposed || connection == null) return;
    final requests = await connection.pendingControls();
    if (!_disposed && epoch == generation) {
      pending = requests;
      _changed();
    }
  }

  Future<T> _snapshotStorage<T>(Future<T> Function() operation) {
    final work = _snapshotTasks.then((_) => operation());
    _snapshotTasks = work.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return work;
  }

  void _resetCatalog() {
    _clearCatalogRefresh();
    _resetTaskSummary();
    _stopBackgroundRetry();
    _hasVerifiedCatalog = false;
    _hasUsableCatalog = false;
    _connectionFailures = 0;
    refreshError = null;
    _catalogReadError = null;
    _recoveryIndicator?.cancel();
    _recoveryIndicator = null;
    _showRecovery = false;
    catalog = null;
    catalogFetchedAt = null;
    _catalogStale = _catalogCached = false;
    _snapshotBootId = _snapshotDeviceId = null;
  }

  Future<void> _restoreSnapshot(HostConnection connection, int epoch) async {
    try {
      final snapshot = await _snapshotStorage(() async {
        // A removed pairing must not regain even its metadata from disk.
        final credentials = await SecureHostCredentials(
          store,
        ).read(connection.storageKey);
        if (credentials == null ||
            credentials.bearerToken.isEmpty && credentials.cookies.isEmpty) {
          await _snapshots.remove(connection.baseUri.origin);
          return null;
        }
        return _snapshots.read(connection.baseUri.origin);
      });
      if (_disposed || epoch != generation || snapshot == null) return;
      catalog = snapshot.catalog;
      catalogFetchedAt = snapshot.fetchedAt;
      _snapshotBootId = snapshot.bootId;
      _snapshotDeviceId = snapshot.deviceId;
      _catalogStale = true;
      _changed();
    } catch (_) {
      // Optional metadata cannot prevent a fresh authenticated connection.
    }
  }

  Future<({ConversationCatalog catalog, int order})> _readCatalog(
    AgentKibClient connection,
    bool Function() current,
  ) async {
    final order = ++_catalogReadsStarted;
    // A catalog GET covers notices through access preflight. Changes received
    // after the GET starts still need a patch or one trailing read.
    if (_catalogDirty) {
      _catalogDirty = false;
      ++_catalogChanges;
    }
    _nextCatalogRead = _catalogTime + _catalogReadInterval;
    _catalogPatchReplay = (order: order, patches: <Object>[]);
    try {
      return (catalog: await connection.catalog(), order: order);
    } catch (error) {
      if (_catalogPatchReplay?.order == order) _catalogPatchReplay = null;
      if (!_disposed && current()) _catalogReadError = error;
      rethrow;
    }
  }

  Future<void> _receiveCatalog(
    ({ConversationCatalog catalog, int order}) response,
    Access identity,
  ) async {
    final address = current!.address;
    final fetchedAt = DateTime.now().toUtc();
    final next = response.catalog;
    catalog = next;
    _catalogRequestOrder = response.order;
    // A full read may have sampled activity before frames received during it.
    // Replay only patches for rows still validated by the directory response.
    if (_catalogPatchReplay case (
      order: final order,
      :final patches,
    ) when order == response.order) {
      _catalogPatchReplay = null;
      for (final patch in patches) {
        final applied = applyCatalogSessionPatch(_catalog!, patch);
        if (applied != null) {
          _catalog = applied.catalog;
          _reconcileProjectAgentCacheWithCatalog();
        } else {
          _catalogDirty = true;
        }
      }
    }
    _catalogReadError = null;
    _hasVerifiedCatalog = true;
    _hasUsableCatalog =
        _hasUsableCatalog ||
        next.complete != false ||
        next.sessions.any(isSessionVisible);
    catalogFetchedAt = fetchedAt;
    _catalogStale = _catalogCached = false;
    _snapshotInvalidated = false;
    _snapshotBootId = identity.bootId;
    _snapshotDeviceId = identity.device?.id;
    await _snapshotStorage(
      () => _snapshots.write(
        address,
        next,
        access: identity,
        fetchedAt: fetchedAt,
      ),
    );
  }

  void _invalidateSnapshot() {
    _projectAgentStatuses.clear();
    _resetCatalog();
    if (_snapshotInvalidated || current == null) return;
    _snapshotInvalidated = true;
    final address = current!.address;
    unawaited(_snapshotStorage(() => _snapshots.remove(address)));
  }

  void _checkSnapshotIdentity(Access identity) {
    if (_snapshotBootId != null &&
        (_snapshotBootId != identity.bootId ||
            _snapshotDeviceId != identity.device?.id)) {
      _invalidateSnapshot();
    }
  }

  /// connect() 或 accessWhenAvailable() 返回了 [identity]。别的 boot 或设备的
  /// 目录丢弃；同一 boot 和设备的目录变为 [catalogIsCached]，直到新读到的目录
  /// 替换它。返回它是否就此可用。
  bool _confirmCatalog(Access identity) {
    _checkSnapshotIdentity(identity);
    final device = identity.device?.id;
    if (!identity.approved ||
        !_catalogStale ||
        catalog == null ||
        identity.bootId.isEmpty ||
        device == null ||
        _snapshotBootId != identity.bootId ||
        _snapshotDeviceId != device) {
      return false;
    }
    _catalogStale = false;
    _catalogCached = true;
    return true;
  }

  Future<void> _clearAllSnapshots(Set<String> addresses) {
    final pendingIndexWrites = _indexWrites;
    return _snapshotStorage(() async {
      await pendingIndexWrites;
      try {
        final value = await store.read('host.index.v1');
        if (value != null) {
          for (final row in jsonDecode(value) as List<Object?>) {
            if (row is Map && row['address'] is String) {
              addresses.add(row['address'] as String);
            }
          }
        }
      } catch (_) {
        /* Known addresses are still removed below. */
      }
      await _snapshots.clear(addresses);
    });
  }

  Future<void> _saveSelection(String address) {
    final work = _indexWrites.then(
      (_) => store.write('host.selection.v1', address),
    );
    _indexWrites = work.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return work;
  }

  /// Saves the current computer as approved. A pairing the computer approved
  /// just now ([paired], or after one that had ended) belongs to no login
  /// until [_syncLogin] links it.
  Future<void> _remember({bool paired = false}) async {
    final known = current, epoch = generation;
    if (known == null) return;
    // A computer known only by its address takes the name it reports. A name
    // from the account, or one given before, stays.
    final reported = reportedComputerName(access?.computerName);
    final host =
        reported != null &&
            reported != known.name &&
            known.name == Uri.tryParse(known.address)?.host
        ? (current = known.copyWith(name: reported))
        : known;
    final previous = saved
        .where((value) => value.address == host.address)
        .firstOrNull;
    if (paired || previous?.authorized == false) {
      _pairingEpochs[host.address] = (_pairingEpochs[host.address] ?? 0) + 1;
    }
    saved = [
      SavedHost(
        address: host.address,
        name: host.name,
        login: paired || previous?.authorized == false ? null : previous?.login,
      ),
      ...saved.where((value) => value.address != host.address),
    ];
    await _saveIndex();
    if (_disposed || epoch != generation || current?.address != host.address) {
      return;
    }
    await _saveSelection(host.address);
    unawaited(_syncLogin(epoch).catchError((Object _) {}));
  }

  void _replaceSaved(SavedHost entry) {
    saved = [
      for (final value in saved)
        if (value.address == entry.address) entry else value,
    ];
  }

  /// The computer ended this phone's pairing. It stays listed; pairing again
  /// needs a new code and belongs to no login until linked.
  void _markEnded(String address) {
    final entry = saved.where((value) => value.address == address).firstOrNull;
    if (entry == null || (!entry.authorized && entry.login == null)) return;
    _replaceSaved(entry.copyWith(clearLogin: true, authorized: false));
    unawaited(_saveIndex().catchError((Object _) {}));
  }

  /// A transient login recovery must not destroy this phone's pairing. A fresh
  /// login for the same account updates its lifecycle association; changing
  /// accounts still retires the old account's authorization.
  Future<void> _applyLogin(
    AccountLogin login,
    int loginEpoch, {
    required bool clearOldDiagnostics,
  }) async {
    final diagnosticGeneration = diagnostics.generation;
    var linked = false;
    for (final entry in saved.toList()) {
      if (_disposed || loginEpoch != _loginEpoch) return;
      if (entry.login != null && entry.login!.accountId != login.accountId) {
        await _endAuthorization(
          entry,
          clearDiagnostics:
              clearOldDiagnostics &&
              diagnosticGeneration == diagnostics.generation,
        );
      } else if (entry.login != login && entry.authorized) {
        final latest = saved
            .where((value) => value.address == entry.address)
            .firstOrNull;
        // An ending that ran meanwhile wins: an ended pairing is not linked.
        if (latest == null ||
            !latest.authorized ||
            latest.login != entry.login) {
          continue;
        }
        _replaceSaved(latest.copyWith(login: login));
        linked = true;
      }
    }
    if (linked) await _saveIndex();
  }

  /// Applies this phone's account login (see [_applyLogin]) after the
  /// current computer approved it, and tells that computer once per login,
  /// so that it ends the pairing with the login and renews it meanwhile.
  Future<void> _syncLogin(int epoch, {bool clearOldDiagnostics = true}) async {
    final loginEpoch = _loginEpoch;
    final reader = accountLogin, connection = client, host = current;
    if (reader == null || connection == null || host == null) return;
    final evidence = _diagnosticAccess;
    final login = await reader();
    if (login == null ||
        _disposed ||
        loginEpoch != _loginEpoch ||
        epoch != generation ||
        !identical(client, connection) ||
        access?.approved != true) {
      return;
    }
    await _applyLogin(
      login,
      loginEpoch,
      clearOldDiagnostics: clearOldDiagnostics,
    );
    if (_disposed ||
        loginEpoch != _loginEpoch ||
        epoch != generation ||
        !identical(client, connection) ||
        access?.approved != true ||
        saved
                .where((value) => value.address == host.address)
                .firstOrNull
                ?.login !=
            login) {
      return;
    }
    if (identical(evidence, _diagnosticAccess)) {
      _verifyDiagnosticAccess(verifiedLogin: login);
    }
    // A local association is for lifecycle cleanup only. Cloud identity is
    // proven separately with PKCE; never send a bare session ID to a host.
    if (access?.accountLogin != null ||
        isOfficialRelay(connection.connection.baseUri)) {
      return;
    }
    // Keep independent hosts' existing optional lifecycle integration.
    final key =
        '${host.address}|${access?.device?.id ?? ''}|${login.sessionId}';
    if (!_boundLogins.add(key)) return;
    try {
      final binding = await connection.bindAccountSession(login.sessionId);
      if (!binding.bound) _boundLogins.remove(key);
    } on ApiException catch (failure) {
      if (failure.statusCode != 404) _boundLogins.remove(key);
      if (failure.code == 'access_ended' &&
          !_disposed &&
          identical(client, connection)) {
        synchronizeAccess();
      }
    } catch (_) {
      _boundLogins.remove(key);
    }
  }

  Future<Access> _completeAccountLogin(
    AgentKibClient connection,
    Access initial,
    int epoch,
  ) async {
    if (_disposed || epoch != generation || !identical(client, connection)) {
      throw const ApiException('identity_changed');
    }
    final challenge = initial.accountLogin;
    if (challenge == null) {
      if (requireOfficialAccount &&
          isOfficialRelay(connection.connection.baseUri)) {
        throw const ApiException('account_service_update_required');
      }
      return initial;
    }
    if (!isOfficialRelay(connection.connection.baseUri) ||
        connection.connection.baseUri.host !=
            '${challenge.deviceId}.control.remote.agentkib.com') {
      throw const ApiException('invalid_login_challenge');
    }
    final loginEpoch = _loginEpoch;
    final owner = accountId?.call();
    if (owner == null) throw const ApiException('account_login_required');
    if (challenge.bound) {
      if (challenge.accountId != null && challenge.accountId != owner) {
        throw const ApiException('account_mismatch');
      }
      return initial;
    }
    final issuer = accountProof;
    if (issuer == null) throw const ApiException('account_login_required');
    final key =
        '${connection.connection.baseUri.origin}|${challenge.hostChallenge}|$loginEpoch';
    final existing = _bindingFlights[key];
    if (existing != null) return existing;
    bool current() =>
        !_disposed &&
        epoch == generation &&
        loginEpoch == _loginEpoch &&
        identical(client, connection) &&
        accountId?.call() == owner;
    final operation = () async {
      final proof = await issuer(challenge);
      if (!current()) throw const ApiException('identity_changed');
      final binding = await connection.bindAccountProof(
        code: proof.code,
        codeVerifier: proof.codeVerifier,
        hostChallenge: proof.hostChallenge,
        redemptionId: proof.redemptionId,
      );
      if (!current()) throw const ApiException('identity_changed');
      if (!binding.bound) {
        throw ApiException(binding.reason ?? 'account_binding_required');
      }
      final next = await connection.access();
      if (!current()) throw const ApiException('identity_changed');
      if (next.accountLogin?.bound != true ||
          next.accountLogin?.accountId != null &&
              next.accountLogin!.accountId != owner) {
        throw const ApiException('account_binding_required');
      }
      return next;
    }();
    _bindingFlights[key] = operation;
    try {
      return await operation;
    } finally {
      if (identical(_bindingFlights[key], operation)) {
        _bindingFlights.remove(key);
      }
    }
  }

  /// Ends [entry]'s pairing on this phone and, for the current computer, on
  /// the computer too. The computer stays listed and asks for a new code.
  Future<void> _endAuthorization(
    SavedHost entry, {
    bool clearDiagnostics = true,
  }) {
    final draining = _authorizationDrains[entry.address];
    if (draining != null) return draining;
    final latest = saved
        .where((value) => value.address == entry.address)
        .firstOrNull;
    if (latest == null ||
        latest.login != entry.login ||
        latest.authorized != entry.authorized) {
      return Future<void>.value();
    }
    final connection = current?.address == entry.address ? client : null;
    _pushApprovalClients[entry.address]?.client.close();
    // Retire metadata before any await. An old logout must never look up and
    // invalidate the replacement pairing that now occupies the same address.
    if (clearDiagnostics) diagnostics.clearForAuthorizationChange();
    _diagnosticDevices.remove(entry.address);
    _replaceSaved(latest.copyWith(clearLogin: true, authorized: false));
    _forgetCachedOptions(entry.address);
    if (connection != null) {
      ++generation;
      _connectFlight = null;
      _pairTimer?.cancel();
      unawaited(_catalogSubscription?.cancel());
      _catalogSubscription = null;
      _assignAccess(
        Access.fromJson({'status': 'ended'}),
        clearDiagnostics: false,
      );
      _resetCatalog();
      pending = [];
      busy = false;
    }
    final snapshot = _snapshotStorage(() => _snapshots.remove(entry.address));
    final index = _saveIndex();
    late final Future<void> operation;
    operation = () async {
      try {
        if (connection != null) {
          try {
            await connection.logout();
          } catch (_) {
            // Local deletion remains mandatory when the computer is away.
          }
        }
        await SecureHostCredentials(
          store,
        ).write(HostRepository.connection(entry.address).storageKey, null);
        await Future.wait([snapshot, index]);
        if (!_disposed && connection != null && identical(client, connection)) {
          synchronizeAccess();
        }
      } finally {
        if (identical(_authorizationDrains[entry.address], operation)) {
          _authorizationDrains.remove(entry.address);
        }
        if (connection != null &&
            identical(_retiringClients[connection], operation)) {
          _retiringClients.remove(connection);
        }
      }
    }();
    _authorizationDrains[entry.address] = operation;
    if (connection != null) _retiringClients[connection] = operation;
    _changed();
    return operation;
  }

  /// This phone's account login ended. When it definitely ended, every
  /// pairing ends on this phone, including one whose link to the login could
  /// not be read yet; the computers stay listed and ask for a new code. An
  /// unknown ending preserves pairing: a new login for the same account can
  /// recover it, while a different account must pair separately.
  Future<void> endLogin({
    required bool definite,
    bool clearDiagnostics = true,
  }) async {
    if (_disposed) return;
    ++_loginEpoch;
    _bindingFlights.clear();
    _boundLogins.clear();
    if (clearDiagnostics) diagnostics.clearForAuthorizationChange();
    if (!definite) return;
    final initializing = _initializing;
    final pairings = Map<String, int>.of(_pairingEpochs);
    // Capture and retire all old pairings together. Waiting for one remote
    // logout before capturing the next would target a newly paired client.
    // Start before the first await: the App detaches the current client as soon
    // as this account boundary is published.
    final immediate = Future.wait(
      saved
          .where((value) => value.authorized || value.login != null)
          .toList()
          .map((entry) => _endAuthorization(entry, clearDiagnostics: false)),
    );
    await Future.wait([
      immediate,
      () async {
        await _initialization;
        if (_disposed || !initializing) return;
        // Startup may still have been loading computers when the login ended.
        // Only those disk pairings belong to this ending. A pairing completed
        // during the read has a newer epoch and survives, even signed out.
        final remaining = <Future<void>>[];
        for (final entry in _initialEntries) {
          if ((_pairingEpochs[entry.address] ?? 0) !=
              (pairings[entry.address] ?? 0)) {
            continue;
          }
          final latest = saved
              .where((value) => value.address == entry.address)
              .firstOrNull;
          if (latest == null) saved = [...saved, entry];
          final target = latest ?? entry;
          if (target.authorized || target.login != null) {
            remaining.add(_endAuthorization(target, clearDiagnostics: false));
          }
        }
        await Future.wait(remaining);
      }(),
    ]);
  }

  /// This phone signed in, or restored its login. Pairings of another login
  /// end; pairings made while signed out now belong to this login.
  Future<void> adoptLogin({bool clearOldDiagnostics = true}) async {
    final loginEpoch = ++_loginEpoch;
    _bindingFlights.clear();
    _boundLogins.clear();
    final reader = accountLogin;
    if (reader == null || _disposed) return;
    await _initialization;
    if (_disposed || loginEpoch != _loginEpoch) return;
    if (current != null && access?.approved == true) {
      await _syncLogin(generation, clearOldDiagnostics: clearOldDiagnostics);
      return;
    }
    if (client != null && current != null && accountId?.call() != null) {
      await refresh(background: true);
      return;
    }
    final login = await reader();
    if (login != null && !_disposed && loginEpoch == _loginEpoch) {
      await _applyLogin(
        login,
        loginEpoch,
        clearOldDiagnostics: clearOldDiagnostics,
      );
    }
  }

  /// Retires the target's cached directory on receipt of an account revocation.
  /// The account's dispatch boundary has already cleared the diagnostic log.
  Future<void> clearComputerSnapshot(String address) async {
    final normalized = connection(address).baseUri.origin;
    if (current?.address == normalized) disconnect();
    await _snapshotStorage(() => _snapshots.remove(normalized));
  }

  Future<void> _saveIndex() {
    final value = jsonEncode(saved.map((v) => v.toJson()).toList());
    final operation = _indexWrites.then(
      (_) => store.write('host.index.v1', value),
    );
    _indexWrites = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> cancelPairing() async {
    final connection = client;
    if (_disposed ||
        connection == null ||
        access?.status != 'pending' ||
        busy) {
      return;
    }
    final epoch = ++generation;
    _pairTimer?.cancel();
    _pairTimer = null;
    busy = true;
    catalog = null;
    pending = [];
    _changed();
    try {
      await connection.cancelPairing();
    } finally {
      if (epoch == generation) disconnect();
    }
  }

  Future<void> endAccess() async {
    final host = current, connection = client, epoch = generation;
    if (host == null || connection == null) return;
    // Local authorization ends even if the remote logout fails. Clear before
    // awaiting that request so a late response cannot erase a new pairing log.
    _accessEndingLocally = connection;
    diagnostics.clearForAuthorizationChange();
    await connection.logout();
    if (_disposed) return;
    if (epoch != generation && current?.address == host.address) return;
    await _snapshotStorage(() => _snapshots.remove(host.address));
    _forgetCachedOptions(host.address);
    saved = saved.where((v) => v.address != host.address).toList();
    await _saveIndex();
    if (epoch == generation) disconnect();
  }

  void disconnect({bool clearCatalogSnapshots = false}) {
    if (clearCatalogSnapshots) {
      unawaited(
        _clearAllSnapshots({
          for (final host in saved) host.address,
          if (current != null) current!.address,
        }),
      );
      _managedOptions.clear();
      _sessionSettings.clear();
    }
    _projectAgentStatuses.clear();
    ++generation;
    _connectFlight = null;
    restoringSelection = false;
    _pairTimer?.cancel();
    _catalogSubscription?.cancel();
    _catalogSubscription = null;
    _closeClient();
    current = null;
    access = null;
    _resetCatalog();
    pending = [];
    busy = false;
    error = null;
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _resetTaskSummary();
    _clearCatalogRefresh();
    _stopBackgroundRetry();
    _recoveryIndicator?.cancel();
    ++generation;
    _pairTimer?.cancel();
    _catalogSubscription?.cancel();
    _closeClient();
    for (final approval in _pushApprovalClients.values) {
      approval.client.close();
    }
    if (_ownsDiagnostics) diagnostics.dispose();
    super.dispose();
  }
}

/// [value] as a computer's name: whitespace collapsed, control characters
/// removed and at most 64 characters, or null when nothing is left. Computers
/// clean the name already; this keeps a stray value off the screen.
String? reportedComputerName(String? value) {
  if (value == null) return null;
  final clean = value
      .replaceAll(
        RegExp(r'[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]'),
        ' ',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (clean.isEmpty) return null;
  final characters = clean.runes.toList();
  return characters.length <= 64
      ? clean
      : String.fromCharCodes(characters.take(64)).trimRight();
}

final hostProvider = ChangeNotifierProvider((ref) {
  final config = ref.watch(configProvider);
  final account = ref.watch(accountProvider.notifier);
  final requestBackoffs = <String, HostRequestBackoff>{};
  final repository = HostRepository(
    ref.watch(secretStoreProvider),
    diagnostics: ref.read(diagnosticsProvider),
    requestBackoffs: requestBackoffs,
    requireOfficialAccount: true,
    diagnosticLogin: () => account.diagnosticLogin,
    diagnosticOriginRetired: account.isDiagnosticOriginRetired,
    accountId: () => account.profile?.id,
    accountProof: (challenge) => account.deviceLoginProof(
      deviceId: challenge.deviceId,
      hostChallenge: challenge.hostChallenge,
    ),
    accountLogin: () async {
      final id = account.profile?.id;
      if (id == null) return null;
      final session = await account.currentSessionId();
      return session == null || account.profile?.id != id
          ? null
          : AccountLogin(accountId: id, sessionId: session);
    },
    networkChanges:
        !kIsWeb &&
            {
              TargetPlatform.iOS,
              TargetPlatform.android,
            }.contains(defaultTargetPlatform)
        ? PlatformNetworkMonitor.changes
        : null,
    clientFactory: (connection, credentials, requests) => AgentKibClient(
      connection: connection,
      credentialStore: credentials,
      pendingStore: requests,
      requestBackoff: requestBackoffs.putIfAbsent(
        connection.storageKey,
        HostRequestBackoff.new,
      ),
      httpClient: createDevelopmentHttpClient(development: config.development),
      enableDirectConnections: !connection.isLan,
      directSecurityContext: developmentSecurityContext(
        development: config.development,
      ),
    ),
  );
  unawaited(repository.initialize());
  // Pairings follow this phone's account login: a sign-in adopts them, the
  // end of the login ends them (the computers stay listed).
  int? adopted;
  var accountBoundaryCleared = false;
  final diagnosticBoundaries = account.diagnosticLoginBoundaries.listen((
    boundary,
  ) {
    accountBoundaryCleared = true;
    if (boundary == DiagnosticLoginBoundary.acceptedLogin) {
      final generation = account.identityGeneration;
      unawaited(
        repository.diagnostics
            .clearForAcceptedLogin(
              allowAccountAliases: account.supportsDiagnosticRevocationCounts,
            )
            .then((confirmed) async {
              if (confirmed) await account.bindDiagnosticCheckpoint(generation);
            }),
      );
    }
  });
  account.setDiagnosticRevocationHandlers(
    observeFact: repository.diagnostics.applyAccountRevocation,
    isRetired: repository.diagnostics.isAccountDeviceRetired,
    retireDiagnostics: repository.diagnostics.retireAccountDiagnostics,
  );
  void accountChanged() {
    if (account.profile == null || adopted == account.identityGeneration) {
      return;
    }
    adopted = account.identityGeneration;
    final clearOldDiagnostics = !accountBoundaryCleared;
    accountBoundaryCleared = false;
    unawaited(
      repository
          .adoptLogin(clearOldDiagnostics: clearOldDiagnostics)
          .catchError((Object _) {}),
    );
    // The account names the computers it links to this phone.
    unawaited(
      account.devices().catchError((Object _) => const <AccountDevice>[]),
    );
  }

  final endings = account.loginEndings.listen((definite) {
    unawaited(
      repository
          .endLogin(definite: definite, clearDiagnostics: false)
          .catchError((Object _) {}),
    );
  });
  account.addListener(accountChanged);
  accountChanged();
  ref.onDispose(() {
    account.removeListener(accountChanged);
    account.setDiagnosticRevocationHandlers();
    unawaited(endings.cancel());
    unawaited(diagnosticBoundaries.cancel());
  });
  return repository;
});
