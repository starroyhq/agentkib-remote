import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show Cookie, HttpClient, HttpDate, SecurityContext;
import 'dart:isolate' show Isolate;
import 'dart:math' show Random, min;
import 'dart:typed_data' show BytesBuilder, Uint8List;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:uuid/uuid.dart';
import 'connection.dart';
import 'conversation.dart';
import 'generated/remote_protocol.g.dart';
import 'models.dart';
import 'notification_policy.dart';
import 'pending_interactions.dart';
import 'push_approval.dart';
import 'rate_diagnostics.dart';
import 'read_state.dart';
import 'sse.dart';
import 'storage.dart';
import 'subagents.dart';
import 'task_summary.dart';
import 'direct_transport.dart';

const _routes = AgentKibRemoteContract.remoteRequestPath;
const _errors = AgentKibRemoteContract.remoteErrorCodes;
const _featureVersions = AgentKibRemoteContract.remoteFeatureVersions;
const _notificationPolicyContract =
    AgentKibRemoteContract.remoteNotificationPolicyContract;
final _accessQuery = <String, String>{
  _notificationPolicyContract['requestVersionQuery']! as String:
      '${_featureVersions['pushPolicyVersion']}',
};
final _accessCapabilities =
    AgentKibRemoteContract.remoteCapabilities['access'] as Map<String, String>;
final _deviceCapabilities =
    AgentKibRemoteContract.remoteCapabilities['device'] as Map<String, String>;
const _outcomes = AgentKibRemoteContract.remoteControlOutcomes;
const _protocolVersion = AgentKibRemoteContract.conversationProtocolVersion;
final _accessRuntimeStarting =
    jsonObject(
          jsonObject(
            AgentKibRemoteContract
                .remoteErrorContract['runtimeUnavailable']!['http'],
          )['overrides'],
        )['accessRuntimeStarting']
        as int;

typedef _InteractionIdentity = ({String baseKey, String? payloadKey});

Object? _canonicalJson(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => '$key').toList()..sort();
    return {for (final key in keys) key: _canonicalJson(value[key])};
  }
  if (value is List) {
    return [for (final item in value) _canonicalJson(item)];
  }
  return value;
}

bool _sameInteractionIdentity(
  _InteractionIdentity left,
  _InteractionIdentity right,
) =>
    left.baseKey == right.baseKey &&
    (left.payloadKey == null ||
        right.payloadKey == null ||
        left.payloadKey == right.payloadKey);

class CancellationToken {
  final Completer<void> _cancelled = Completer<void>();
  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;
  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }
}

/// The shared 429 deadline for a computer, including its local and public routes.
/// Keep it when replacing a client for the same computer during one app run.
class HostRequestBackoff {
  static const _burstWindow = Duration(minutes: 1);
  static const _startsPerWindow = 24;
  final _clock = Stopwatch()..start();
  final _streamStarts = Queue<Duration>();
  final _probeStarts = Queue<Duration>();
  Duration _until = Duration.zero;
  int _streamRefusals = 0;

  Duration get remaining {
    final time = _until - _clock.elapsed;
    return time.isNegative ? Duration.zero : time;
  }

  Duration _waitForStart(Queue<Duration> starts, {int count = 1}) {
    final now = _clock.elapsed;
    while (starts.isNotEmpty && now - starts.first >= _burstWindow) {
      starts.removeFirst();
    }
    final missing = starts.length + count - _startsPerWindow;
    return missing <= 0
        ? Duration.zero
        : starts.elementAt(missing - 1) + _burstWindow - now;
  }

  void _pause(Duration delay) {
    final until = _clock.elapsed + delay;
    if (until > _until) _until = until;
  }
}

/// A client is scoped to one host and owns its HTTP transport. Use a different
/// instance when changing hosts; no credential is ever sent to preview URLs.
class AgentKibClient {
  static const _defaultResponseLimit = 8 * 1024 * 1024;
  static const _catalogResponseLimit = 12 * 1024 * 1024;
  static const _inlineCatalogDecodeLimit = 256 * 1024;
  static const _taskSummaryResponseLimit = 32 * 1024 * 1024;

  AgentKibClient({
    required this.connection,
    http.Client? httpClient,
    CredentialStore? credentialStore,
    PendingControlStore? pendingStore,
    HostRequestBackoff? requestBackoff,
    this.requestTimeout = const Duration(seconds: 25),
    this.uploadTimeout = const Duration(minutes: 2),
    this.reconnectDelay = const Duration(seconds: 2),
    this.streamFirstBytesTimeout = const Duration(seconds: 15),
    this.streamReadinessTimeout = const Duration(seconds: 25),
    this.streamIdleTimeout = const Duration(seconds: 45),
    this.streamLimitDelay = const Duration(seconds: 2),
    this.streamLimitMaxDelay = const Duration(seconds: 30),
    this.streamRetryAfterMaxDelay = const Duration(minutes: 5),
    this.hostRateLimitDelay = const Duration(minutes: 1),
    this.enableDirectConnections = false,
    SecurityContext? directSecurityContext,
    DirectConnectionHttpClientFactory? directHttpClientFactory,
    http.Client Function()? publicHttpClientFactory,
    this.directProbeTimeout = const Duration(seconds: 5),
    this.directRefreshInterval = const Duration(seconds: 30),
    this.directFailureCooldown = const Duration(seconds: 30),
    DateTime Function()? now,
    String Function()? requestIdFactory,
    double Function()? random,
  }) : _http =
           httpClient ?? IOClient(HttpClient(context: directSecurityContext)),
       _credentialStore = credentialStore ?? MemoryCredentialStore(),
       _pendingStore = pendingStore ?? MemoryPendingControlStore(),
       _hostBackoff = requestBackoff ?? HostRequestBackoff(),
       _now = now ?? DateTime.now,
       _requestId = requestIdFactory ?? const Uuid().v4,
       _random = random ?? Random().nextDouble {
    http.Client publicFactory() =>
        publicHttpClientFactory?.call() ??
        IOClient(
          HttpClient(context: directSecurityContext)
            ..connectionTimeout = directProbeTimeout,
        );
    _previewFactory = publicFactory;
    if (enableDirectConnections && !connection.isLan) {
      _directFactory =
          directHttpClientFactory ??
          (candidate, preview) => directConnectionHttpClient(
            preview ? _directInfo!.previewOrigin : connection.baseUri,
            candidate,
            preview: preview,
            securityContext: directSecurityContext,
          );
      _routed = RoutedHostHttpClient(
        controlOrigin: connection.baseUri,
        publicClient: _http,
        publicFactory: publicFactory,
        directFactory: (candidate, preview) =>
            _directFactory!(candidate, preview),
        onFailure: (category) => _transportFailed(category: category),
        onPreviewFailure: () => unawaited(_scheduleNetworkCheck()),
      );
      _http = _routed!;
    }
  }
  final HostConnection connection;
  late http.Client _http;
  final CredentialStore _credentialStore;
  final PendingControlStore _pendingStore;
  final HostRequestBackoff _hostBackoff;
  final Duration requestTimeout, uploadTimeout, reconnectDelay;

  /// Deadlines before the stream is ready. Bytes and heartbeat comments cannot
  /// extend the readiness deadline.
  final Duration streamFirstBytesTimeout, streamReadinessTimeout;

  /// Hosts send an SSE comment heartbeat every 15 seconds. Any non-empty raw
  /// chunk renews this deadline, including comments and partial UTF-8 sequences.
  final Duration streamIdleTimeout;

  /// 旧主机用 429 拒绝 SSE 名额时采用短退避，以便半开的旧连接释放。
  final Duration streamLimitDelay,
      streamLimitMaxDelay,
      streamRetryAfterMaxDelay;

  /// Old hosts omit Retry-After for a spent request quota. Their fixed window
  /// is at most one minute away from resetting at the time of the refusal.
  final Duration hostRateLimitDelay;
  final bool enableDirectConnections;
  final Duration directProbeTimeout,
      directRefreshInterval,
      directFailureCooldown;
  RoutedHostHttpClient? _routed;
  late final http.Client Function() _previewFactory;
  final Set<http.Client> _publicPreviews = {};
  DirectConnectionHttpClientFactory? _directFactory;
  DirectConnectionInfo? _directInfo;
  bool _usingSavedDirectHint = false;
  final _routeChanges = StreamController<ConnectionRouteState>.broadcast();
  final _routeFailures = StreamController<ConnectionRouteFailure>.broadcast();
  final _streamAttempts = StreamController<StreamAttemptDetails>.broadcast(
    sync: true,
  );
  final _openStreamAttempts = <_StreamAttempt>{};
  int _nextStreamAttemptId = 0;
  ConnectionRouteState _routeState = ConnectionRouteState.public;
  ConnectionRouteState get routeState => _routeState;
  ConnectionRouteState get transportRoute =>
      connection.isLan || _routed?.candidate != null
      ? ConnectionRouteState.lan
      : ConnectionRouteState.public;
  Stream<ConnectionRouteState> get routeChanges => _routeChanges.stream;
  Stream<ConnectionRouteFailure> get routeFailures => _routeFailures.stream;
  Stream<StreamAttemptDetails> get streamAttempts => _streamAttempts.stream;
  bool _foreground = true;
  Completer<void> _foregroundSignal = Completer<void>();
  Timer? _routeTimer;
  bool _routeWorkQueued = false;
  _RouteWork? _routeWork;
  ({Duration at, bool wakeRecovery, Completer<void> result})? _networkNotice;
  int _accessReads = 0, _accessVersion = 0;
  int _routeEpoch = 0, _probeEpoch = 0;
  final Set<http.Client> _probes = {};
  final _preparingStreams = <_SessionWatcher, Completer<void>>{};
  final _preparedStreams = <_SessionWatcher, _PreparedSessionStream>{};
  int _preparedStreamsEpoch = -1;
  final Map<String, DateTime> _cooldowns = {};
  final DateTime Function() _now;
  final String Function() _requestId;

  /// 抖动来源，返回 [0, 1) 之间的数。
  final double Function() _random;
  final CancellationToken _closedToken = CancellationToken();
  final Set<_SessionWatcher> _watchers = {};
  final Set<String> _controlFlights = {};
  final Set<String> _pushApprovalFlights = {};
  final Set<_InteractionIdentity> _acceptedInteractions = {};
  final Map<(String, String), _InteractionIdentity>
  _pendingInteractionRequests = {};
  final Map<String, LiveState> _live = {};
  final Map<String, int> _livePublications = {};
  final Map<String, int> _liveReadsIssued = {}, _liveReadsApplied = {};
  Future<void> _pendingMutation = Future<void>.value();
  Future<void> _credentialMutation = Future<void>.value();
  HostCredentials _credentials = HostCredentials();
  Future<void>? _restoreFlight;
  Future<Access>? _accessFlight;
  Access? _access;
  HostInfo? _info;
  bool _closed = false;
  int _identityGeneration = 0;
  int _taskSummaryScopeEpoch = 0;
  Access? get accessState => _access;
  HostInfo? get hostInfo => _info;
  bool get isClosed => _closed;
  bool get supportsControl => _access?.protocolVersion == _protocolVersion;
  Duration get requestBackoffRemaining => _hostBackoff.remaining;

  bool get _publicOfficialRelay =>
      connection.isOfficialRelay && _routed?.candidate == null;

  /// After a stream interruption the app can offer an explicit send over
  /// finite requests. The send obtains its own fresh grant and live state.
  bool get canSendWithHttpSnapshot =>
      !_closed &&
      _foreground &&
      _publicOfficialRelay &&
      _relaySendGrant(_access);

  bool _relaySendGrant(Access? access) {
    if (access?.status != 'approved' ||
        access!.experimentalEnabled != true ||
        access.protocolVersion != _protocolVersion ||
        access.bootId.isEmpty ||
        access.csrfToken.isEmpty ||
        access.device?.id.isNotEmpty != true ||
        access.device?.send != true) {
      return false;
    }
    try {
      final binding = access.accountLogin;
      return binding?.bound == true &&
          connection.baseUri.host ==
              '${binding!.deviceId}.control.remote.agentkib.com';
    } on FormatException {
      return false;
    }
  }

  static bool _relaySendAvailable(LiveState live) =>
      live.sendEnabled &&
      live.status == 'idle' &&
      live.activity != 'compacting' &&
      const ['approvals', 'questions', 'pendingInteractions'].every((key) {
        final value = live.json[key];
        return value == null || value is List && value.isEmpty;
      });

  http.Client createPreviewHttpClient() {
    if (_closed) throw http.ClientException('Connection closed');
    if (_routed case final routed?) return routed.createPreviewClient();
    final client = anonymousPreviewHttpClient(
      controlOrigin: connection.baseUri,
      publicFactory: _previewFactory,
      onClosed: _publicPreviews.remove,
    );
    _publicPreviews.add(client);
    return client;
  }

  void _publishRoute(ConnectionRouteState state) {
    if (_closed) return;
    _routeState = state;
    _routeChanges.add(state);
    _wakeRouteWork();
  }

  void _publishRouteFailure(
    ConnectionRouteState route,
    ConnectionRouteFailureStage stage,
    ConnectionRouteFailureCategory? category,
  ) {
    if (_closed || !_foreground || category == null) return;
    _routeFailures.add(
      ConnectionRouteFailure(route: route, stage: stage, category: category),
    );
  }

  _StreamAttempt _startStreamAttempt(
    String sessionId,
    ConnectionRouteState route,
  ) {
    final attempt = _StreamAttempt(
      this,
      ++_nextStreamAttemptId,
      sessionId,
      route,
    );
    _openStreamAttempts.add(attempt);
    attempt.emit(StreamAttemptState.started);
    return attempt;
  }

  void _restartStreams() {
    for (final watcher in _watchers.toList()) {
      _restartWatcher(watcher, 'route_changed');
    }
  }

  void _restartWatcher(_SessionWatcher watcher, String reason) {
    final wasReady = watcher.state.ready;
    watcher.immediateReconnect = true;
    watcher.reconnectSignal.cancel();
    watcher.reconnectSignal = CancellationToken();
    watcher.disconnect(
      StreamDisconnectDetails(
        reason: reason,
        phase: StreamDisconnectPhase.routeChange,
        wasReady: wasReady,
        retryDelayMs: 0,
      ),
    );
    watcher.attempt?.finish(
      StreamAttemptState.cancelled,
      phase: StreamDisconnectPhase.routeChange,
      reason: reason,
      retryDelayMs: 0,
    );
    watcher.connectionToken?.cancel();
  }

  void _cancelProbes() {
    _probeEpoch++;
    if (_routeWork case final work?) {
      work.recovery = null;
      work.candidates = null;
      work.candidatesPending = false;
      work.candidatesWaitForStreams = false;
      work.candidateWaiter?.complete();
      work.candidateWaiter = null;
    }
    for (final probe in _probes.toList()) {
      probe.close();
    }
    _probes.clear();
    for (final reservation in _preparingStreams.values) {
      if (!reservation.isCompleted) reservation.complete();
    }
    _preparingStreams.clear();
  }

  void setForeground(bool value) {
    if (_closed || _foreground == value) return;
    _foreground = value;
    if (_routed == null) return;
    if (!value) {
      _cancelRouteWork();
      _cancelProbes();
      _routeEpoch++;
      _publishRoute(ConnectionRouteState.recovering);
      _restartStreams();
      _discardStreams(_preparedStreams);
      _routed!.select(null, force: true);
      _foregroundSignal = Completer<void>();
    } else {
      if (!_foregroundSignal.isCompleted) _foregroundSignal.complete();
      _requestRecovery();
    }
  }

  /// Foreground consumers can use whichever route is verified first. A stale
  /// public request must not hold up a LAN grant that has already been checked.
  Future<Access> accessWhenAvailable() async {
    _ensureOpen();
    if (_routed == null) return access();
    if (!_foreground) throw const ApiException('foreground_paused');
    final completion = Completer<Access>();
    void available() {
      if (completion.isCompleted) return;
      if (!_foreground) {
        completion.completeError(const ApiException('foreground_paused'));
      } else if (_access != null &&
          (!_access!.approved ||
              _routeState != ConnectionRouteState.recovering)) {
        completion.complete(_access!);
      }
    }

    final subscription = routeChanges.listen(
      (_) => available(),
      onDone: () {
        if (!completion.isCompleted) {
          completion.completeError(const ApiException('client_closed'));
        }
      },
    );
    try {
      if (_routeState != ConnectionRouteState.recovering) {
        unawaited(
          access().then(
            (value) {
              if (!completion.isCompleted && _foreground) {
                completion.complete(value);
              }
            },
            onError: (Object error, StackTrace stack) {
              if (!completion.isCompleted &&
                  _routeState != ConnectionRouteState.recovering) {
                completion.completeError(error, stack);
              }
            },
          ),
        );
      }
      return await completion.future.timeout(requestTimeout);
    } finally {
      await subscription.cancel();
    }
  }

  bool get _canRunRouteWork => !_closed && _foreground && _routed != null;

  Duration get _routeTime => _hostBackoff._clock.elapsed;

  bool _ownsRouteWork(_RouteWork work) =>
      _canRunRouteWork &&
      identical(_routeWork, work) &&
      work.epoch == _routeEpoch &&
      work.generation == _identityGeneration;

  _RouteWork _currentRouteWork() {
    final work = _routeWork;
    if (work != null && _ownsRouteWork(work)) return work;
    work?.candidateWaiter?.complete();
    return _routeWork = _RouteWork(_routeEpoch, _identityGeneration);
  }

  void _cancelRouteWork() {
    _routeTimer?.cancel();
    _routeTimer = null;
    _networkNotice?.result.complete();
    _networkNotice = null;
    _routeWork?.candidateWaiter?.complete();
    _routeWork = null;
  }

  Future<void> networkChanged() => _scheduleNetworkCheck(wakeRecovery: true);

  Future<void> _scheduleNetworkCheck({bool wakeRecovery = false}) {
    if (!_canRunRouteWork || _access?.approved != true) return Future.value();
    final previous = _networkNotice;
    final result = previous?.result ?? Completer<void>();
    _networkNotice = (
      at: _routeTime + const Duration(milliseconds: 250),
      wakeRecovery: wakeRecovery || previous?.wakeRecovery == true,
      result: result,
    );
    _wakeRouteWork();
    return result.future;
  }

  void _requestRecovery({bool forceOld = true}) {
    if (!_canRunRouteWork ||
        (_access?.approved != true && _probeStartWait() > Duration.zero)) {
      return;
    }
    final work = _currentRouteWork();
    final recovery = work.recovery ??= _RouteRecovery(forceOld: forceOld);
    // A transport failure must replace the pool even if a verification had
    // already queued a recovery that could otherwise keep it.
    if (forceOld) recovery.forceOld = true;
    _wakeRouteWork();
  }

  void _scheduleRouteRefresh() {
    if (!_canRunRouteWork || _access?.approved != true) return;
    _currentRouteWork().refreshAt = _routeTime + directRefreshInterval;
    _wakeRouteWork();
  }

  Future<void> _requestCandidates() {
    if (!_canScanCandidates) return Future.value();
    final work = _currentRouteWork();
    if (work.candidates case final operation?) return operation;
    work.candidatesPending = true;
    _wakeRouteWork();
    if (_handoverWait(work.candidatesWaitForStreams) > Duration.zero) {
      return Future.value();
    }
    return (work.candidateWaiter ??= Completer<void>()).future;
  }

  void _wakeRouteWork() {
    if (!_canRunRouteWork || _routeWorkQueued) return;
    _routeWorkQueued = true;
    scheduleMicrotask(() {
      _routeWorkQueued = false;
      _reconcileRouteWork();
    });
  }

  // Notices and HTTP completions record work. This is the only place that
  // combines its due time, shared budgets and independent in-flight probes.
  void _reconcileRouteWork() {
    _routeTimer?.cancel();
    _routeTimer = null;
    if (!_canRunRouteWork) return;
    final work = _currentRouteWork();
    final now = _routeTime;
    final notice = _networkNotice;
    final noticeReady = notice != null && notice.at <= now;
    var wakeRecovery = false;
    if (noticeReady) {
      _networkNotice = null;
      wakeRecovery =
          notice.wakeRecovery &&
          _routed!.candidate == null &&
          (_routeState == ConnectionRouteState.recovering ||
              work.recovery != null);
      if (wakeRecovery) {
        _cooldowns.clear();
        work.recovery ??= _RouteRecovery();
        if (work.candidates == null) work.candidatesPending = true;
      } else if (_access?.approved == true &&
          (work.recovery == null ||
              notice.wakeRecovery && _routed!.candidate != null)) {
        work.verification ??= _RouteVerification(now);
      }
    }

    if (work.refreshAt case final at? when at <= now) {
      work.refreshAt = null;
      if (_access?.approved == true &&
          work.recovery == null &&
          work.verification == null) {
        if (_routeState == ConnectionRouteState.recovering) {
          work.recovery = _RouteRecovery();
        } else {
          work.verification = _RouteVerification(now);
        }
      }
    }

    Duration? next;
    void consider(Duration at) {
      if (next == null || at < next!) next = at;
    }

    // Both lanes can proceed whenever their own slot and shared budget allow.
    final recovery = work.recovery;
    final recoveryPending =
        recovery != null &&
        recovery.pending &&
        recovery.operation == null &&
        (!recovery.waitForHandoverSlot || _preparingStreams.isEmpty);
    if (recoveryPending &&
        recovery.scanOnStart &&
        _handoverWait(recovery.waitForStreams) == Duration.zero) {
      if (work.candidates == null) work.candidatesPending = true;
      recovery.scanOnStart = false;
    }
    if (work.candidatesPending && work.candidates == null) {
      final wait = _handoverWait(work.candidatesWaitForStreams);
      if (!_canScanCandidates) {
        work.candidatesPending = false;
        work.candidatesWaitForStreams = false;
        work.candidateWaiter?.complete();
        work.candidateWaiter = null;
      } else if (wait == Duration.zero) {
        _startCandidates(work);
      } else {
        work.candidateWaiter?.complete();
        work.candidateWaiter = null;
        if (recovery != null ||
            _routeState == ConnectionRouteState.recovering) {
          consider(_routeTime + wait);
        } else {
          // On a healthy route this is opportunistic discovery. Keep its
          // existing periodic cadence instead of adding another retry.
          work.candidatesPending = false;
          work.candidatesWaitForStreams = false;
        }
      }
    }

    final verification = work.verification;
    if ((recovery == null || _routed!.candidate != null) &&
        verification != null &&
        verification.pending &&
        verification.operation == null &&
        _access?.approved == true) {
      final allowedAt = _routeTime + _probeStartWait();
      final at = verification.at > allowedAt ? verification.at : allowedAt;
      if (at <= _routeTime) {
        _startVerification(work, verification);
      } else {
        consider(at);
      }
    }

    if (recoveryPending) {
      final wait = _handoverWait(recovery.waitForStreams);
      if (wait == Duration.zero) {
        _startRecovery(work, recovery);
      } else {
        consider(_routeTime + wait);
      }
    }

    if (noticeReady) {
      final operation = work.verification?.operation ?? recovery?.operation;
      unawaited(
        _completeNetworkNotice(
          notice.result,
          operation,
          wakeRecovery ? work.candidates : null,
        ),
      );
    }
    if (_networkNotice case final pending?) consider(pending.at);
    if (work.refreshAt case final at?) consider(at);
    if (next case final at?) {
      final remaining = at - _routeTime;
      // Recheck the gates at wake-up, rounding up submillisecond deadlines.
      _routeTimer = Timer(
        remaining <= Duration.zero
            ? Duration.zero
            : Duration(milliseconds: (remaining.inMicroseconds + 999) ~/ 1000),
        _wakeRouteWork,
      );
    }
  }

  Future<void> _completeNetworkNotice(
    Completer<void> result,
    Future<void>? operation,
    Future<void>? candidates,
  ) async {
    try {
      await candidates;
      if (candidates == null ||
          _routeState == ConnectionRouteState.recovering) {
        await operation;
      }
      result.complete();
    } catch (error, stack) {
      result.completeError(error, stack);
    }
  }

  Duration _handoverWait(bool waitForStreams) {
    final probes = _probeStartWait();
    if (!waitForStreams) return probes;
    // Handover can prepare a directory and a session stream together.
    final streams = _streamStartWait(
      count: min(2, _activeRouteWatchers().length),
    );
    return streams > probes ? streams : probes;
  }

  void _startVerification(_RouteWork work, _RouteVerification verification) {
    verification.pending = false;
    work.refreshAt = null;
    final operation = _checkNetworkOnce(work, verification);
    verification.operation = operation;
    unawaited(
      operation.whenComplete(() {
        verification.operation = null;
        if (!_ownsRouteWork(work) ||
            !identical(work.verification, verification)) {
          return;
        }
        if (!verification.pending) work.verification = null;
        work.refreshAt ??= _routeTime + directRefreshInterval;
        _wakeRouteWork();
      }),
    );
  }

  void _startRecovery(_RouteWork work, _RouteRecovery recovery) {
    recovery.pending = false;
    recovery.waitForStreams = false;
    recovery.waitForHandoverSlot = false;
    work.refreshAt = null;
    final operation = _verifyPublicRecovery(work, recovery);
    recovery.operation = operation;
    unawaited(
      operation.whenComplete(() {
        recovery.operation = null;
        if (!_ownsRouteWork(work) || !identical(work.recovery, recovery)) {
          return;
        }
        if (!recovery.pending) work.recovery = null;
        work.refreshAt ??= _routeTime + directRefreshInterval;
        _wakeRouteWork();
      }),
    );
  }

  void _startCandidates(_RouteWork work) {
    work.candidatesPending = false;
    work.candidatesWaitForStreams = false;
    final operation = _probeCandidates(work);
    work.candidates = operation;
    work.candidateWaiter?.complete(operation);
    work.candidateWaiter = null;
    unawaited(
      operation.whenComplete(() {
        if (!_ownsRouteWork(work) || !identical(work.candidates, operation)) {
          return;
        }
        work.candidates = null;
        _wakeRouteWork();
      }),
    );
  }

  Future<void> _checkNetworkOnce(
    _RouteWork work,
    _RouteVerification verification,
  ) async {
    final read = ++_accessReads;
    final candidate = _routed!.candidate;
    final version = _accessVersion;
    http.Client? probe;
    bool ownsVerification() =>
        _ownsRouteWork(work) &&
        identical(work.verification, verification) &&
        version == _accessVersion;
    bool current() => ownsVerification() && read == _accessReads;
    var deferredForBudget = false;
    try {
      probe = candidate == null
          ? _routed!.publicFactory()
          : _directFactory!(candidate, false);
      _probes.add(probe);
      final result = await _readAccessProbe(
        probe,
        onBudgetWait: () {
          deferredForBudget = true;
          // A newer read can supersede a response without settling work.
          // Only a successful authorization or an actual owner change retires
          // this verification's budget wait.
          if (ownsVerification()) verification.pending = true;
        },
      );
      if (!current()) return;
      await _receiveCookies(
        result.response,
        connection.endpoint(_routes['access']!),
      );
      if (!current()) return;
      await _applyAccess(result.access);
      // A healthy path keeps both SSE and in-flight finite requests untouched.
      if (!_closed &&
          _foreground &&
          work.epoch == _routeEpoch &&
          _routeState == ConnectionRouteState.recovering) {
        _publishRoute(
          candidate == null
              ? ConnectionRouteState.public
              : ConnectionRouteState.lan,
        );
      }
      await _requestCandidates();
    } catch (error) {
      if (!current()) return;
      if (deferredForBudget || _isBudgetWait(error)) return;
      _publishRouteFailure(
        candidate == null
            ? ConnectionRouteState.public
            : ConnectionRouteState.lan,
        ConnectionRouteFailureStage.networkProbe,
        ConnectionRouteFailureCategory.fromError(error),
      );
      if (error is ApiException && error.code == _errors['accessEnded']!) {
        await _endAccess();
      } else if (verification.confirming) {
        if (candidate != null) {
          _cooldowns[candidate.key] = _now().add(directFailureCooldown);
        }
        _requestRecovery(forceOld: false);
      } else {
        // Only an actual failed verification can advance to confirmation.
        verification.confirming = true;
        verification.at = _routeTime + const Duration(milliseconds: 500);
        verification.pending = true;
      }
    } finally {
      _probes.remove(probe);
      probe?.close();
    }
  }

  void _transportFailed({
    int? routeEpoch,
    ConnectionRouteFailureCategory category =
        ConnectionRouteFailureCategory.network,
  }) {
    if (_closed ||
        !_foreground ||
        _routed == null ||
        (routeEpoch != null && routeEpoch != _routeEpoch) ||
        _access?.approved != true) {
      return;
    }
    final candidate = _routed!.candidate;
    _publishRouteFailure(
      candidate == null
          ? ConnectionRouteState.public
          : ConnectionRouteState.lan,
      ConnectionRouteFailureStage.transport,
      category,
    );
    if (candidate != null) {
      _cooldowns[candidate.key] = _now().add(directFailureCooldown);
    }
    _requestRecovery();
  }

  Future<void> _verifyPublicRecovery(
    _RouteWork work,
    _RouteRecovery recovery,
  ) async {
    final version = _accessVersion;
    bool current() =>
        _ownsRouteWork(work) &&
        identical(work.recovery, recovery) &&
        version == _accessVersion;
    http.Client? probe;
    var transferred = false;
    var deferredForBudget = false;
    try {
      await _restore();
      if (!current()) return;
      probe = _routed!.publicFactory();
      _probes.add(probe);
      final result = await _readAccessProbe(
        probe,
        onBudgetWait: () {
          deferredForBudget = true;
          if (current() && _access?.approved == true) {
            recovery.pending = true;
          }
        },
      );
      if (!current()) return;
      final next = result.access;
      final previous = _access;
      if (!{'unpaired', 'pending', 'approved', 'ended'}.contains(next.status)) {
        throw const ApiException('invalid_response');
      }
      if (next.status == 'ended') {
        await _applyAccess(next);
        return;
      }
      if (previous?.approved == true &&
          next.approved &&
          previous?.device?.id != next.device?.id) {
        _publishRouteFailure(
          ConnectionRouteState.public,
          ConnectionRouteFailureStage.recovery,
          ConnectionRouteFailureCategory.identityMismatch,
        );
        return;
      }
      Future<void> receiveCookies() => _receiveCookies(
        result.response,
        connection.endpoint(_routes['access']!),
      );
      Future<void>? cookies;
      if (!recovery.forceOld && _routed!.candidate == null) {
        cookies = receiveCookies();
        await cookies;
        if (!current()) return;
        // The transport can fail while access or cookie persistence is in
        // flight. Verify that reuse still satisfies the current recovery.
        if (!recovery.forceOld) {
          await _applyAccess(next);
          if (_ownsRouteWork(work) &&
              work.recovery?.forceOld != true &&
              _routeState == ConnectionRouteState.recovering) {
            _publishRoute(ConnectionRouteState.public);
          }
          await _requestCandidates();
          return;
        }
      }
      final sameGrant =
          previous?.bootId == next.bootId &&
          previous?.protocolVersion == next.protocolVersion &&
          sameJson(previous?.device?.json, next.device?.json);
      final needsStreams =
          next.approved &&
          sameGrant &&
          next.protocolVersion == _protocolVersion;
      if (needsStreams && _preparingStreams.isNotEmpty) {
        // The grant was checked, but another route holds the handover slot.
        // Keep this replacement live until slot release, then recheck budget.
        recovery.pending = true;
        recovery.waitForHandoverSlot = true;
        recovery.waitForStreams = true;
        if (recovery.forceOld) _publishRoute(ConnectionRouteState.recovering);
        return;
      }
      final replacement = needsStreams
          ? await _prepareHandoverStreams(
              probe,
              ConnectionRouteState.public,
              current,
            )
          : <_SessionWatcher, _PreparedSessionStream>{};
      if (replacement == null) return;
      if (!current()) {
        _discardStreams(replacement);
        return;
      }
      _probes.remove(probe);
      transferred = true;
      _installRoute(null, probe, replacement);
      final savedCookies = cookies ?? receiveCookies();
      final applied = _applyAccess(next);
      if (work.epoch + 1 == _routeEpoch && !_closed && _foreground) {
        _publishRoute(ConnectionRouteState.public);
        _restartStreams();
        unawaited(_requestCandidates());
      }
      await Future.wait([savedCookies, applied]);
    } catch (error) {
      if (current() && !deferredForBudget && !_isBudgetWait(error)) {
        // Keep the old pool so an extant stream or response can still finish.
        if (recovery.forceOld) _publishRoute(ConnectionRouteState.recovering);
        _publishRouteFailure(
          ConnectionRouteState.public,
          ConnectionRouteFailureStage.recovery,
          ConnectionRouteFailureCategory.fromError(error),
        );
      }
      // Keep authorization and drafts while offline. Only a validated access
      // response can revoke them; the foreground timer retries safe reads.
    } finally {
      if (probe != null) {
        _probes.remove(probe);
        if (!transferred) probe.close();
      }
    }
  }

  Duration _probeStartWait() {
    final host = _hostBackoff.remaining;
    final probes = _hostBackoff._waitForStart(_hostBackoff._probeStarts);
    return host > probes ? host : probes;
  }

  bool get _canScanCandidates =>
      !_closed &&
      _foreground &&
      _directInfo != null &&
      _access?.approved == true &&
      _routed?.candidate == null;

  void _configureDirect(Access access) {
    if (_routed == null || _closed) return;
    DirectConnectionInfo? next;
    if (access.approved) {
      _usingSavedDirectHint = false;
      try {
        next = access.directConnection;
        if (next?.controlOrigin != connection.baseUri) next = null;
      } on FormatException {
        // An unknown/invalid optional capability must not break old hosts.
        next = null;
      }
    } else if (_usingSavedDirectHint && access.status != 'ended') {
      // A freshly verified LAN endpoint can require cloud login or pairing.
      // Retain its locator for that bootstrap, never its previous permissions.
      next = _directInfo;
    }
    final previous = _directInfo;
    if (previous?.previewOrigin != next?.previewOrigin ||
        previous?.candidates.map((v) => v.key).join(',') !=
            next?.candidates.map((v) => v.key).join(',')) {
      _cancelProbes();
    }
    _directInfo = next;
    _routed!.previewOrigin = access.approved ? next?.previewOrigin : null;
    final current = _routed!.candidate;
    if (current != null &&
        (next == null ||
            !next.candidates.any((value) => value.key == current.key))) {
      if (access.approved) {
        _requestRecovery(forceOld: false);
      } else {
        // An explicit loss of access is an identity boundary, not a handoff.
        _routeEpoch++;
        _discardStreams(_preparedStreams);
        _restartStreams();
        _routed!.select(null);
        _publishRoute(ConnectionRouteState.public);
      }
    } else {
      // Also notify the App when grants/boot identity changed on a timer read.
      _publishRoute(_routeState);
    }
    _scheduleRouteRefresh();
    if (_foreground &&
        access.approved &&
        _routeState != ConnectionRouteState.recovering) {
      unawaited(_requestCandidates());
    }
  }

  Future<void> _probeCandidates(_RouteWork work) async {
    final info = _directInfo!;
    final identity = _access!;
    final version = _accessVersion;
    final epoch = _probeEpoch;
    final candidates = info.candidates
        .where(
          (candidate) => !(_cooldowns[candidate.key]?.isAfter(_now()) ?? false),
        )
        .toList();
    var index = 0;
    var chosen = false, preparing = false;
    bool current() =>
        _ownsRouteWork(work) &&
        epoch == _probeEpoch &&
        version == _accessVersion &&
        _access?.approved == true &&
        _access?.bootId == identity.bootId &&
        _access?.device?.id == identity.device?.id;
    Future<void> worker() async {
      while (current() && !chosen && index < candidates.length) {
        final candidate = candidates[index++];
        late final http.Client probe;
        try {
          probe = _directFactory!(candidate, false);
        } catch (error) {
          if (_isBudgetWait(error)) return;
          if (current() && !chosen) {
            _publishRouteFailure(
              ConnectionRouteState.lan,
              ConnectionRouteFailureStage.candidateProbe,
              ConnectionRouteFailureCategory.fromError(error),
            );
            _cooldowns[candidate.key] = _now().add(directFailureCooldown);
          }
          continue;
        }
        _probes.add(probe);
        var transferred = false;
        var deferredForBudget = false;
        try {
          final result = (await _readAccessProbe(
            probe,
            onBudgetWait: () {
              deferredForBudget = true;
              if (current() && !chosen) {
                _recordRecoveryBudgetWait(work, candidates: true);
              }
            },
          )).access;
          if (!current() || chosen) continue;
          if (!result.approved ||
              result.bootId != identity.bootId ||
              result.protocolVersion != identity.protocolVersion ||
              !sameJson(result.device?.json, identity.device?.json)) {
            _publishRouteFailure(
              ConnectionRouteState.lan,
              ConnectionRouteFailureStage.candidateProbe,
              !result.approved
                  ? ConnectionRouteFailureCategory.authorization
                  : result.protocolVersion != identity.protocolVersion
                  ? ConnectionRouteFailureCategory.invalidResponse
                  : ConnectionRouteFailureCategory.identityMismatch,
            );
            _cooldowns[candidate.key] = _now().add(directFailureCooldown);
            continue;
          }
          if (preparing) continue;
          preparing = true;
          final replacement = await _prepareHandoverStreams(
            probe,
            ConnectionRouteState.lan,
            current,
          );
          preparing = false;
          if (replacement == null) continue;
          if (!current() || chosen) {
            _discardStreams(replacement);
            continue;
          }
          chosen = true;
          transferred = true;
          _access = result;
          _accessVersion++;
          // This validated grant supersedes an access read still draining on
          // the old route; foreground consumers must not join that old flight.
          _installRoute(candidate, probe, replacement);
          _publishRoute(ConnectionRouteState.lan);
          _restartStreams();
          _scheduleRouteRefresh();
        } catch (error) {
          // A refused probe keeps its budget classification through cleanup.
          if (deferredForBudget || _isBudgetWait(error)) return;
          if (current() && !chosen) {
            _publishRouteFailure(
              ConnectionRouteState.lan,
              ConnectionRouteFailureStage.candidateProbe,
              ConnectionRouteFailureCategory.fromError(error),
            );
            _cooldowns[candidate.key] = _now().add(directFailureCooldown);
          }
        } finally {
          _probes.remove(probe);
          if (!transferred) probe.close();
        }
      }
    }

    await Future.wait([worker(), worker()]);
  }

  void _recordRecoveryBudgetWait(
    _RouteWork work, {
    bool candidates = false,
    bool streams = false,
  }) {
    if (!_ownsRouteWork(work) || _access?.approved != true) return;
    if (work.recovery == null &&
        _routeState == ConnectionRouteState.recovering) {
      work.recovery = _RouteRecovery()..scanOnStart = false;
    }
    if (work.recovery case final recovery?) {
      recovery.pending = true;
      recovery.waitForStreams |= streams;
      work.candidatesPending |= candidates;
      work.candidatesWaitForStreams |= candidates && streams;
      _wakeRouteWork();
    }
  }

  Iterable<_SessionWatcher> _activeRouteWatchers() => _watchers.where(
    (watcher) =>
        !watcher.stopped && watcher.connectionToken?.isCancelled == false,
  );

  Future<Map<_SessionWatcher, _PreparedSessionStream>?> _prepareHandoverStreams(
    http.Client probe,
    ConnectionRouteState route,
    bool Function() current,
  ) async {
    if (_preparingStreams.isNotEmpty) return null;
    final watchers = _activeRouteWatchers().toList();
    if (watchers.where((watcher) => watcher.sessionId.isEmpty).length > 1 ||
        watchers.where((watcher) => watcher.sessionId.isNotEmpty).length > 1) {
      return null;
    }
    final reservation = Completer<void>();
    for (final watcher in watchers) {
      _preparingStreams[watcher] = reservation;
    }
    final prepared = <_SessionWatcher, _PreparedSessionStream>{};
    var keep = false;
    try {
      var refused = false;
      await Future.wait(
        watchers.map((watcher) async {
          try {
            final stream = await _openHandoverStream(probe, watcher, route);
            if (watcher.stopped) {
              stream.discard();
            } else {
              prepared[watcher] = stream;
            }
          } catch (error) {
            if (watcher.stopped) return;
            refused = true;
            if (current() && _isBudgetWait(error)) {
              _recordRecoveryBudgetWait(
                _currentRouteWork(),
                candidates: route == ConnectionRouteState.lan,
                streams: true,
              );
            }
          }
        }),
      );
      if (refused ||
          !current() ||
          _activeRouteWatchers().any(
            (watcher) => prepared[watcher]?.canReplace(watcher.state) != true,
          )) {
        return null;
      }
      keep = true;
      return prepared;
    } finally {
      if (!keep) _discardStreams(prepared);
      void release() {
        for (final watcher in watchers) {
          if (identical(_preparingStreams[watcher], reservation)) {
            _preparingStreams.remove(watcher);
          }
        }
        if (!reservation.isCompleted) reservation.complete();
        _wakeRouteWork();
      }

      // Let the caller install an accepted response before waking a waiter.
      if (keep) {
        Timer.run(release);
      } else {
        release();
      }
    }
  }

  Future<_PreparedSessionStream> _openHandoverStream(
    http.Client probe,
    _SessionWatcher watcher,
    ConnectionRouteState route,
  ) async {
    _reserveStreamStart();
    final elapsed = Stopwatch()..start();
    final token = CancellationToken();
    final startingState = watcher.state;
    final uri = connection.endpoint(_routes['stream']!, {
      'protocolVersion': _protocolVersion.toString(),
      if (watcher.sessionId.isNotEmpty) 'sessionId': watcher.sessionId,
      ..._catalogStreamQuery(watcher),
      if (watcher.state.cursor != null && watcher.state.resyncRequired == null)
        'afterCursor': watcher.state.cursor!,
    });
    final request =
        http.AbortableRequest(
            'GET',
            uri,
            abortTrigger: Future.any([
              token.whenCancelled,
              watcher.stopToken.whenCancelled,
              _closedToken.whenCancelled,
            ]),
          )
          ..followRedirects = false
          ..headers.addAll(_headers(uri))
          ..headers['Accept'] = 'text/event-stream';
    final attempt = _startStreamAttempt(watcher.sessionId, route);
    Duration? refusalDelay;
    try {
      final response = await probe
          .send(request)
          .then((response) {
            if (token.isCancelled) {
              if (response.statusCode == 429) {
                _noteHostBackoff(
                  response.headers['retry-after'],
                  streamSlots: false,
                );
              }
              unawaited(response.stream.listen(null).cancel());
              throw const ApiException('request_cancelled');
            }
            return response;
          })
          .timeout(directProbeTimeout);
      attempt.receivedHeaders(response.statusCode);
      if (response.statusCode == 429) {
        final code = await _refusalCode(
          response,
          timeout: directProbeTimeout - elapsed.elapsed,
        );
        final streamSlots = code == _errors['streamLimit']!;
        refusalDelay = _noteHostBackoff(
          response.headers['retry-after'],
          streamSlots: streamSlots,
        );
        throw ApiException(
          streamSlots ? _errors['streamLimit']! : 'stream_rate_limited',
          statusCode: 429,
        );
      }
      if (response.statusCode != 200 ||
          !(response.headers['content-type'] ?? '').contains(
            'text/event-stream',
          )) {
        await response.stream.listen(null).cancel();
        throw ApiException(
          _errors['streamUnavailable']!,
          statusCode: response.statusCode,
        );
      }
      attempt.phase = StreamDisconnectPhase.firstBytes;
      return await _bufferHandoverBaseline(
        response,
        token,
        uri,
        startingState,
        directProbeTimeout - elapsed.elapsed,
        attempt,
      );
    } catch (error) {
      if (_closed ||
          watcher.stopped ||
          error is ApiException && error.code == 'request_cancelled') {
        attempt.cancel();
      } else {
        final reason = switch (error) {
          TimeoutException() => switch (attempt.phase) {
            StreamDisconnectPhase.connect => 'stream_connect_timeout',
            StreamDisconnectPhase.firstBytes => 'stream_first_bytes_timeout',
            _ => 'stream_readiness_timeout',
          },
          ApiException(:final code) when code == _errors['streamLimit'] => code,
          ApiException(code: 'stream_rate_limited') => 'stream_rate_limited',
          ApiException(:final code) when code == _errors['streamUnavailable'] =>
            code,
          ApiException(code: 'stream_stale_state') => 'stream_stale_state',
          FormatException() || TypeError() => 'stream_invalid_event',
          _ => 'stream_connection_failed',
        };
        attempt.finish(
          StreamAttemptState.failed,
          reason: reason,
          retryDelayMs: refusalDelay?.inMilliseconds,
        );
      }
      token.cancel();
      rethrow;
    }
  }

  Future<_PreparedSessionStream> _bufferHandoverBaseline(
    http.StreamedResponse response,
    CancellationToken token,
    Uri uri,
    ConversationState startingState,
    Duration timeLeft,
    _StreamAttempt attempt,
  ) async {
    final chunks = StreamIterator(response.stream);
    final buffered = <List<int>>[];
    var bufferedBytes = 0;
    var shadow = startingState;
    ConversationState? baseline;
    final parser = SseParser((frame) {
      attempt.phase = StreamDisconnectPhase.readiness;
      if (const {
        'access-ended',
        'access-changed',
        'unavailable',
      }.contains(frame.event)) {
        throw ApiException(_errors['streamUnavailable']!);
      }
      if (frame.event == 'session-event' &&
          startingState.sessionId.isNotEmpty) {
        final event = SessionStreamEvent.fromJson(
          jsonObject(jsonDecode(frame.data)),
        );
        shadow = reduceSessionEvent(shadow, event);
        if (shadow.resyncRequired != null) {
          throw const ApiException('stream_stale_state');
        }
      } else if (frame.event == 'session-ready') {
        final cursor = jsonObject(jsonDecode(frame.data))['cursor'];
        if (cursor is String &&
            cursor.isNotEmpty &&
            (startingState.sessionId.isEmpty || cursor == shadow.cursor)) {
          baseline = shadow;
        }
      }
    });
    final decoder = utf8.decoder.startChunkedConversion(
      StringConversionSink.from(_SseChunkSink(parser)),
    );
    try {
      await (() async {
        while (baseline == null && await chunks.moveNext()) {
          final bytes = chunks.current;
          if (bytes.isNotEmpty &&
              attempt.phase == StreamDisconnectPhase.firstBytes) {
            attempt.phase = StreamDisconnectPhase.firstFrame;
          }
          bufferedBytes += bytes.length;
          if (bufferedBytes > 5 * 1024 * 1024 || buffered.length >= 4096) {
            throw FormatException(_errors['streamTooLarge']!);
          }
          buffered.add(bytes);
          decoder.add(bytes);
        }
        if (baseline == null) throw ApiException(_errors['streamUnavailable']!);
      })().timeout(timeLeft);
    } catch (_) {
      token.cancel();
      await chunks.cancel();
      rethrow;
    }
    attempt.connected();

    Stream<List<int>> replay() async* {
      try {
        yield* Stream.fromIterable(buffered);
        buffered.clear();
        while (await chunks.moveNext()) {
          yield chunks.current;
        }
      } finally {
        await chunks.cancel();
      }
    }

    return _PreparedSessionStream(
      http.StreamedResponse(
        replay(),
        response.statusCode,
        headers: response.headers,
        request: response.request,
      ),
      token,
      uri,
      baseline!,
      () => unawaited(chunks.cancel()),
      attempt,
    );
  }

  void _installRoute(
    DirectConnectionCandidate? candidate,
    http.Client client,
    Map<_SessionWatcher, _PreparedSessionStream> streams,
  ) {
    _discardStreams(_preparedStreams);
    _preparedStreamsEpoch = ++_routeEpoch;
    _preparedStreams.addAll(streams);
    _accessReads++;
    _accessFlight = null;
    _routed!.select(candidate, preparedClient: client);
  }

  Future<void>? _streamPreparationFor(_SessionWatcher watcher) =>
      _preparingStreams[watcher]?.future;

  _PreparedSessionStream? _takePreparedStream(_SessionWatcher watcher) {
    final stream = _preparedStreams.remove(watcher);
    if (stream == null || _preparedStreamsEpoch == _routeEpoch) return stream;
    stream.discard();
    return null;
  }

  void _discardStreams(Map<_SessionWatcher, _PreparedSessionStream> streams) {
    for (final stream in streams.values) {
      stream.discard();
    }
    streams.clear();
  }

  /// A single optional diagnostics read on the current approved pairing.
  Future<List<HostRateDiagnostic>> readRateDiagnostics() async {
    final access = _access;
    if (_closed || !_foreground || access == null || !access.approved) {
      return const [];
    }
    final device = access.device?.id;
    if (device == null) return const [];
    final identity = _identityGeneration, route = _routeEpoch;
    final result = (await _readAccessProbe(
      _http,
      rateDiagnostics: true,
    )).access;
    if (_closed ||
        !_foreground ||
        identity != _identityGeneration ||
        route != _routeEpoch ||
        !result.approved ||
        result.bootId != access.bootId ||
        result.protocolVersion != access.protocolVersion ||
        result.device?.id != device) {
      return const [];
    }
    return HostRateDiagnostic.parse(result.json['rateDiagnostics']);
  }

  Future<({Access access, http.StreamedResponse response})> _readAccessProbe(
    http.Client probe, {
    bool rateDiagnostics = false,
    bool Function()? startupCurrent,
    void Function()? onBudgetWait,
  }) async {
    final abort = CancellationToken();
    final uri = connection.endpoint(
      _routes['access']!,
      rateDiagnostics ? const {'rateDiagnostics': '1'} : _accessQuery,
    );

    Future<http.StreamedResponse> readProbe() async {
      for (var retries = 0; ; retries++) {
        try {
          _reserveProbeStart();
        } on ApiException catch (error) {
          if (_isBudgetWait(error)) {
            onBudgetWait?.call();
            _wakeRouteWork();
          }
          rethrow;
        }
        final request =
            http.AbortableRequest('GET', uri, abortTrigger: abort.whenCancelled)
              ..followRedirects = false
              ..headers.addAll(_headers(uri));
        final response = await (rateDiagnostics && probe is RoutedHostHttpClient
            ? probe.send(request, reportFailure: false)
            : probe.send(request));
        final delay =
            response.statusCode == _accessRuntimeStarting &&
                startupCurrent?.call() == true
            ? _startupAccessRetryDelay(retries, response.headers['retry-after'])
            : null;
        if (delay == null) return response;
        if (await _refusalCode(response, timeout: directProbeTimeout) !=
                _errors['runtimeUnavailable'] ||
            startupCurrent?.call() != true) {
          throw ApiException(
            'direct_probe_failed',
            statusCode: response.statusCode,
          );
        }
        await _sleep(delay, [abort.whenCancelled, _closedToken.whenCancelled]);
        if (abort.isCancelled || startupCurrent?.call() != true) {
          throw const ApiException('stale_response');
        }
      }
    }

    try {
      return await (() async {
        final response = await readProbe();
        if (response.statusCode != 200) {
          if (response.statusCode == 429) {
            _noteHostBackoff(
              response.headers['retry-after'],
              streamSlots: false,
            );
            // Record the wake from the refusal. The deadline can pass while
            // the response is being cancelled and the probe slot is held.
            if (!abort.isCancelled) onBudgetWait?.call();
            await response.stream.listen(null).cancel();
            throw ApiException(_errors['rateLimited']!, statusCode: 429);
          }
          await response.stream.listen(null).cancel();
          throw ApiException(
            'direct_probe_failed',
            statusCode: response.statusCode,
          );
        }
        final bytes = <int>[];
        await for (final chunk in response.stream) {
          if (bytes.length + chunk.length > 64 * 1024) {
            throw const FormatException('Probe response too large');
          }
          bytes.addAll(chunk);
        }
        return (
          access: Access.fromJson(jsonObject(jsonDecode(utf8.decode(bytes)))),
          response: response,
        );
      })().timeout(directProbeTimeout);
    } finally {
      abort.cancel();
    }
  }

  Future<void> _restore() => _restoreFlight ??= () async {
    try {
      _credentials =
          await _credentialStore.read(connection.storageKey) ??
          HostCredentials();
    } catch (_) {
      throw const ApiException('credential_storage_unavailable');
    }
  }();
  void _ensureOpen() {
    if (_closed) {
      throw ApiException(
        'client_closed',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
  }

  Future<Access> connect() async {
    if (connection.isLan) await info();
    if (_routed != null) {
      await _restore();
      final hint = _credentials.directHint;
      final hasCookie = _credentials.cookies.any(
        (cookie) =>
            cookie.matches(connection.endpoint(_routes['access']!), _now()),
      );
      if (hint != null &&
          hasCookie &&
          hint.info.controlOrigin == connection.baseUri &&
          hint.info.candidates.isNotEmpty) {
        return _connectWithSavedDirectHint(hint);
      }
    }
    return access();
  }

  Future<Access> _connectWithSavedDirectHint(DirectConnectionHint hint) {
    final result = Completer<Access>();
    final generation = _identityGeneration, epoch = _routeEpoch;
    final startupRetry = _access?.approved != true;
    var pending = 2;
    Object? failure;
    void failed(Object error) {
      failure ??= error;
      if (--pending == 0 && !result.isCompleted) {
        result.completeError(failure!);
      }
    }

    bool current() =>
        !_closed &&
        _foreground &&
        generation == _identityGeneration &&
        epoch == _routeEpoch &&
        !result.isCompleted;
    unawaited(
      access().then((value) {
        if (!result.isCompleted) result.complete(value);
      }, onError: (Object error) => failed(error)),
    );
    unawaited(() async {
      Object lastFailure = const ApiException('direct_probe_failed');
      var index = 0;
      var selected = false;
      Future<void> worker() async {
        while (current() && !selected && index < hint.info.candidates.length) {
          final candidate = hint.info.candidates[index++];
          http.Client? probe;
          var transferred = false;
          var selectedHere = false;
          try {
            probe = _directFactory!(candidate, false);
            _probes.add(probe);
            final received = await _readAccessProbe(
              probe,
              startupCurrent: startupRetry
                  ? () => current() && !selected && _access?.approved != true
                  : null,
            );
            final next = received.access;
            if (!current() || selected) break;
            if (!{
              'unpaired',
              'pending',
              'approved',
              'ended',
            }.contains(next.status)) {
              throw const ApiException('invalid_response');
            }
            if (next.approved && next.device?.id != hint.deviceId) {
              throw const ApiException('direct_identity_mismatch');
            }
            if (next.approved) {
              final currentInfo = next.directConnection;
              if (currentInfo?.controlOrigin != connection.baseUri ||
                  !currentInfo!.candidates.any(
                    (value) => value.key == candidate.key,
                  )) {
                throw const ApiException('direct_probe_failed');
              }
            }
            selected = true;
            selectedHere = true;
            await _receiveCookies(
              received.response,
              connection.endpoint(_routes['access']!),
            );
            if (!current()) break;
            if (next.status == 'ended') {
              await _applyAccess(next);
              if (!result.isCompleted) result.complete(next);
              return;
            }
            // TLS has verified the original host and /access verified this
            // pairing anew. Fence the older public read before publishing LAN.
            _directInfo = hint.info;
            _usingSavedDirectHint = true;
            ++_accessReads;
            _accessFlight = null;
            ++_routeEpoch;
            _routed!.select(candidate, preparedClient: probe);
            transferred = true;
            await _applyAccess(next);
            if (!_closed && generation == _identityGeneration) {
              _publishRoute(ConnectionRouteState.lan);
              if (!result.isCompleted) result.complete(next);
            }
            return;
          } catch (error) {
            if (selectedHere) selected = false;
            lastFailure = error;
            if (_isBudgetWait(error)) break;
          } finally {
            if (probe != null) {
              _probes.remove(probe);
              if (!transferred) probe.close();
            }
          }
        }
      }

      // Match normal direct discovery's two-probe bound. A set of stale VPN
      // candidates must not serialize sixteen individual connection timeouts.
      await Future.wait([worker(), worker()]);
      failed(lastFailure);
    }());
    return result.future;
  }

  Future<HostInfo> info() async {
    final result = HostInfo.fromJson(await _object(_routes['info']!));
    if (!result.compatible || connection.isLan && result.transport != 'lan') {
      throw ApiException(
        _errors['incompatibleProtocol']!,
        statusCode: 409,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    _info = result;
    return result;
  }

  Future<Access> access() {
    _ensureOpen();
    if (_accessFlight != null) return _accessFlight!;
    final operation = _readAccess(startupRetry: _access?.approved != true);
    _accessFlight = operation;
    return operation.whenComplete(() {
      if (identical(_accessFlight, operation)) _accessFlight = null;
    });
  }

  Future<Access> _readAccess({bool startupRetry = false}) async {
    if (connection.isLan && _info == null) await info();
    final generation = _identityGeneration;
    final read = ++_accessReads;
    final data = await _object(
      _routes['access']!,
      query: _accessQuery,
      accessRead: read,
      startupAccessRetry: startupRetry,
    );
    if (generation != _identityGeneration || read != _accessReads) {
      throw const ApiException('stale_response');
    }
    if (connection.isLan && _credentials.bearerToken.isEmpty) {
      final token = data['bearerToken'];
      if (token is! String || token.isEmpty) {
        throw ApiException(_errors['accessEnded']!, statusCode: 401);
      }
      _credentials = HostCredentials(bearerToken: token);
      await _saveCredentials();
      if (generation != _identityGeneration) {
        throw const ApiException('stale_response');
      }
    }
    final next = Access.fromJson(data);
    return _applyAccess(next);
  }

  Future<Access> _applyAccess(Access next) async {
    if (next.protocolVersion != _protocolVersion) {
      throw ApiException(_errors['incompatibleProtocol']!);
    }
    if (!{'unpaired', 'pending', 'approved', 'ended'}.contains(next.status)) {
      throw const ApiException('invalid_response');
    }
    _accessVersion++;
    _cancelProbes();
    final old = _access;
    final identityChanged =
        old != null &&
        (old.bootId != next.bootId ||
            !sameJson(old.device?.json, next.device?.json) ||
            !next.approved);
    if (identityChanged) {
      _identityGeneration++;
      _cancelRouteWork();
      _discardStreams(_preparedStreams);
      if (old.bootId != next.bootId || old.device?.id != next.device?.id) {
        _acceptedInteractions.clear();
        _pendingInteractionRequests.clear();
      }
      _live.clear();
      _livePublications.clear();
      _liveReadsIssued.clear();
      _liveReadsApplied.clear();
      for (final watcher in _watchers) {
        watcher.state = ConversationState(sessionId: watcher.sessionId);
        watcher.emit(const HostEvent(type: 'access-changed'), connected: false);
        watcher.connectionToken?.cancel();
      }
    }
    _access = next;
    // A successful read from the current route breaks consecutive misses.
    if (_routeWork case final work?
        when next.approved &&
            _ownsRouteWork(work) &&
            work.verification?.confirming == true) {
      work.verification = null;
    }
    if (old != null &&
        (old.taskSummaryVersion == _featureVersions['taskSummaryVersion'] ||
            next.taskSummaryVersion ==
                _featureVersions['taskSummaryVersion']) &&
        !_sameTaskSummaryGrant(old, next)) {
      ++_taskSummaryScopeEpoch;
      if (!identityChanged && old.approved) {
        for (final watcher in _watchers.toList()) {
          if (watcher.sessionId.isEmpty) {
            _restartWatcher(watcher, 'task_summary_scope_changed');
          }
        }
      }
    }
    if (next.status == 'ended') await _endAccess();
    _configureDirect(next);
    if (next.approved &&
        _directInfo != null &&
        next.device?.id.isNotEmpty == true &&
        _credentials.cookies.any(
          (cookie) =>
              cookie.matches(connection.endpoint(_routes['access']!), _now()),
        )) {
      final hint = DirectConnectionHint(
        info: _directInfo!,
        deviceId: next.device!.id,
      );
      if (!sameJson(_credentials.directHint?.toJson(), hint.toJson())) {
        _credentials = HostCredentials(
          bearerToken: _credentials.bearerToken,
          cookies: _credentials.cookies,
          directHint: hint,
        );
        await _saveCredentials();
      }
    } else if (_routed != null &&
        next.approved &&
        _directInfo == null &&
        _credentials.directHint != null) {
      _credentials = HostCredentials(
        bearerToken: _credentials.bearerToken,
        cookies: _credentials.cookies,
      );
      await _saveCredentials();
    }
    return next;
  }

  Future<Access> pair({
    required String code,
    required String deviceName,
  }) async {
    if (!RegExp(r'^\d{8}$').hasMatch(code) ||
        deviceName.trim().isEmpty ||
        deviceName.length > 80) {
      throw ApiException(
        'invalid_pairing_input',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (_access == null) await access();
    await _request(
      _routes['pair']!,
      body: {'code': code, 'name': deviceName.trim()},
    );
    return access();
  }

  Future<Access> cancelPairing() async {
    await _request(_routes['pairCancel']!, body: {});
    return access();
  }

  /// Redeems a target-bound, short-lived PKCE proof. A cloud token or a
  /// claimed session ID is never accepted as proof of this phone's login.
  Future<AccountBinding> bindAccountProof({
    required String code,
    required String codeVerifier,
    required String hostChallenge,
    required String redemptionId,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{32,256}$').hasMatch(code) ||
        !RegExp(r'^[A-Za-z0-9._~-]{43,128}$').hasMatch(codeVerifier) ||
        !RegExp(r'^[A-Za-z0-9_-]{32,256}$').hasMatch(hostChallenge) ||
        !RegExp(r'^[A-Za-z0-9_-]{16,128}$').hasMatch(redemptionId)) {
      throw ApiException(
        'invalid_login_proof_request',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    return AccountBinding.fromJson(
      await _object(
        _routes['accountBinding']!,
        body: {
          'code': code,
          'codeVerifier': codeVerifier,
          'hostChallenge': hostChallenge,
          'redemptionId': redemptionId,
        },
        mutation: false,
      ),
    );
  }

  /// Compatibility for independent hosts only. Official relay computers
  /// require an owner- and challenge-bound proof, never a claimed session ID.
  Future<AccountBinding> bindAccountSession(String sessionId) async {
    if (_access?.accountLogin != null ||
        RegExp(
          r'^[a-f0-9]{32}\.control\.remote\.agentkib\.com$',
        ).hasMatch(connection.baseUri.host)) {
      throw ApiException(
        'account_binding_required',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    return AccountBinding.fromJson(
      await _object(
        _routes['accountBinding']!,
        body: {'sessionId': sessionId},
        mutation: false,
      ),
    );
  }

  /// Asks this computer for notifications when [Access.push] offers them. The
  /// relay delivers them to this phone's account login; alerts are encrypted
  /// to [publicKey] (X25519, base64url), and [ref] comes back inside each one.
  /// Subscribing again with the same choices changes nothing.
  /// Only opt into [activityDetailsV2] if the phone can decrypt and render it.
  Future<void> subscribePush({
    required String publicKey,
    required String ref,
    required bool alerts,
    required bool liveActivity,
    bool? approvalActions,
    bool activityDetailsV2 = false,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(publicKey) ||
        !RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(ref)) {
      throw ApiException(
        _errors['invalidPushSubscription']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final details =
        liveActivity &&
        activityDetailsV2 &&
        _access?.push?.supportsActivityEnvelopeV2 == true;
    await _object(
      _routes['pushSubscribe']!,
      body: {
        'publicKey': publicKey,
        'ref': ref,
        'alerts': alerts,
        'liveActivity': liveActivity,
        if (approvalActions == true) 'approvalActions': 1,
        if (details) ...{
          'activityDetails': 1,
          'activityEnvelopeVersion':
              _featureVersions['activityEnvelopeVersion'],
        },
      },
      mutation: false,
    );
  }

  /// Stops this computer's notifications to this phone.
  Future<void> unsubscribePush() async {
    await _object(_routes['pushUnsubscribe']!, body: const {}, mutation: false);
  }

  bool get canReadNotificationPolicy =>
      !_closed &&
      _access?.approved == true &&
      _access?.supportsNotificationPolicy == true;

  bool get supportsWorkerResultNotifications =>
      canReadNotificationPolicy &&
      _access?.supportsWorkerResultNotifications == true;

  bool get canUpdateNotificationPolicy =>
      canReadNotificationPolicy &&
      !connection.isLan &&
      supportsControl &&
      _access!.experimentalEnabled &&
      _access!.device?.accessMode == 'full' &&
      _access!.device?.settings == true;

  Future<NotificationPolicy> notificationPolicy() => _notificationPolicy();

  Future<NotificationPolicy> updateNotificationPolicy(
    NotificationPolicyPatch patch,
  ) => _notificationPolicy(patch: patch.toJson());

  Future<NotificationPolicy> _notificationPolicy({JsonMap? patch}) async {
    _ensureOpen();
    if (_access?.approved != true) {
      throw ApiException(
        _errors['accessEnded']!,
        statusCode: 401,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (!canReadNotificationPolicy) {
      throw ApiException(
        _errors['capabilityUnavailable']!,
        statusCode: 404,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (patch != null && !canUpdateNotificationPolicy) {
      throw ApiException(
        _errors['permissionDenied']!,
        statusCode: 403,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final workerField =
        (_notificationPolicyContract['workerResults']!
                as Map<String, Object?>)['field']!
            as String;
    if (patch != null &&
        patch.containsKey(workerField) &&
        !supportsWorkerResultNotifications) {
      throw ApiException(
        _errors['capabilityUnavailable']!,
        statusCode: 404,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    try {
      final data = await _object(_routes['pushPolicy']!, body: patch);
      return NotificationPolicy.fromJson(jsonObject(data['policy']));
    } on FormatException {
      throw ApiException(
        'invalid_response',
        controlOutcome: patch == null ? null : 'unknown',
      );
    }
  }

  Future<void> logout() async {
    try {
      if (_access != null) await _request(_routes['logout']!, body: {});
    } finally {
      await _endAccess();
    }
  }

  Future<void> _endAccess() async {
    // A closed instance has relinquished its host credentials to its successor.
    // In particular, a late logout response cannot delete a new pairing.
    if (_closed) return;
    _identityGeneration++;
    _acceptedInteractions.clear();
    _pendingInteractionRequests.clear();
    _cancelProbes();
    _discardStreams(_preparedStreams);
    _cancelRouteWork();
    _directInfo = null;
    _usingSavedDirectHint = false;
    _routed?.previewOrigin = null;
    if (_routed != null) {
      _routeEpoch++;
      _routed!.select(null, force: true);
    }
    _live.clear();
    _livePublications.clear();
    _liveReadsIssued.clear();
    _liveReadsApplied.clear();
    _access = Access.fromJson({
      'status': 'ended',
      'bootId': '',
      'csrfToken': '',
      'experimentalEnabled': false,
    });
    _credentials = HostCredentials();
    for (final watcher in _watchers.toList()) {
      watcher.state = ConversationState(sessionId: watcher.sessionId);
      watcher.emit(const HostEvent(type: 'access-ended'), connected: false);
      watcher.stop();
    }
    await _writeCredentials(null);
    _publishRoute(ConnectionRouteState.public);
  }

  void _requireAccountLogin() {
    if (_closed || _access?.approved != true) return;
    // Cloud verification is separate from pairing revocation. Fence every old
    // read and stream projection, retaining only the pairing and LAN locator
    // needed to verify a fresh proof with this same host.
    _identityGeneration++;
    _accessVersion++;
    _accessReads++;
    _accessFlight = null;
    _cancelRouteWork();
    _cancelProbes();
    _discardStreams(_preparedStreams);
    _live.clear();
    _livePublications.clear();
    _liveReadsIssued.clear();
    _liveReadsApplied.clear();
    _access = Access.fromJson({
      ..._access!.json,
      'status': 'unpaired',
      'device': null,
      'csrfToken': '',
      if (_access!.json[_accessCapabilities['accountLogin']]
          case final Map login)
        'accountLogin': {...login, 'bound': false},
    });
    for (final watcher in _watchers.toList()) {
      watcher.state = ConversationState(sessionId: watcher.sessionId);
      watcher.emit(const HostEvent(type: 'access-changed'), connected: false);
      watcher.connectionToken?.cancel();
    }
  }

  Future<void> _saveCredentials() => _writeCredentials(_credentials);

  Future<void> _writeCredentials(HostCredentials? value) {
    final generation = _identityGeneration;
    final operation = _credentialMutation.then((_) async {
      if (_closed || generation != _identityGeneration) {
        return;
      }
      try {
        await _credentialStore.write(connection.storageKey, value);
      } catch (_) {
        throw const ApiException('credential_storage_unavailable');
      }
    });
    _credentialMutation = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Map<String, String> _headers(Uri uri, {bool body = false}) {
    final headers = <String, String>{
      'Accept': 'application/json',
      'Origin': connection.origin.origin,
      'Cache-Control': 'no-store',
    };
    if (connection.isLan) {
      if (_credentials.bearerToken.isNotEmpty) {
        headers['Authorization'] = 'Bearer ${_credentials.bearerToken}';
      }
    } else {
      final cookies = _credentials.cookies
          .where((c) => c.matches(uri, _now()))
          .toList();
      if (cookies.isNotEmpty) {
        headers['Cookie'] = cookies
            .map((c) => '${c.name}=${c.value}')
            .join('; ');
      }
    }
    if (body) {
      headers['Content-Type'] = 'application/json';
      headers['X-CSRF-Token'] = _access?.csrfToken ?? '';
      if (supportsControl) {
        headers[AgentKibRemoteContract.remoteHeaders['protocol']!] =
            _protocolVersion.toString();
      }
    }
    return headers;
  }

  Future<void> _receiveCookies(http.StreamedResponse response, Uri uri) async {
    if (connection.isLan) return;
    final raw = response.headers['set-cookie'];
    if (raw == null) return;
    final values = [..._credentials.cookies];
    for (final part in raw.split(RegExp(r',(?=\s*[^;,=\s]+=)'))) {
      Cookie cookie;
      try {
        cookie = Cookie.fromSetCookieValue(part.trim());
      } on FormatException {
        continue;
      }
      if (cookie.domain != null &&
          cookie.domain!.replaceFirst(RegExp(r'^\.'), '').toLowerCase() !=
              uri.host.toLowerCase()) {
        continue;
      }
      final path = cookie.path?.startsWith('/') == true ? cookie.path! : '/';
      values.removeWhere(
        (c) => c.name == cookie.name && c.path == path && c.host == uri.host,
      );
      final expiry = cookie.maxAge != null
          ? _now().add(Duration(seconds: cookie.maxAge!))
          : cookie.expires;
      if (expiry != null && !expiry.isAfter(_now())) continue;
      values.add(
        StoredCookie(
          name: cookie.name,
          value: cookie.value,
          host: uri.host,
          path: path,
          secure: cookie.secure,
          expiresAt: expiry,
        ),
      );
    }
    _credentials = HostCredentials(
      cookies: values,
      directHint: _credentials.directHint,
    );
    await _saveCredentials();
  }

  void _checkRequest(
    String path,
    bool hasBody,
    bool mutation, {
    bool verifiedHttpSend = false,
    bool verifiedPushApproval = false,
  }) {
    _ensureOpen();
    if (_routed != null &&
        hasBody &&
        mutation &&
        !{
          _routes['pair']!,
          _routes['pairCancel']!,
          _routes['logout']!,
        }.contains(path) &&
        !verifiedPushApproval &&
        (!_foreground ||
            (_routeState == ConnectionRouteState.recovering &&
                !verifiedHttpSend))) {
      throw ApiException(
        'control_not_ready',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (hasBody &&
        mutation &&
        !{
          _routes['pair']!,
          _routes['pairCancel']!,
          _routes['logout']!,
        }.contains(path) &&
        !supportsControl) {
      throw ApiException(
        _errors['incompatibleProtocol']!,
        statusCode: 409,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (connection.isLan &&
        path != _routes['info']! &&
        (_info == null ||
            (path != _routes['access']! && _credentials.bearerToken.isEmpty))) {
      throw ApiException(
        _errors['accessEnded']!,
        statusCode: 401,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
  }

  Future<JsonMap> _object(
    String path, {
    JsonMap? body,
    Map<String, String>? query,
    bool mutation = true,
    CancellationToken? cancellation,
    int? accessRead,
    bool startupAccessRetry = false,
    bool bestEffort = false,
    void Function()? checkHttpSend,
    void Function()? checkPushApproval,
  }) async {
    final value = await _request(
      path,
      body: body,
      query: query,
      mutation: mutation,
      cancellation: cancellation,
      accessRead: accessRead,
      startupAccessRetry: startupAccessRetry,
      bestEffort: bestEffort,
      checkHttpSend: checkHttpSend,
      checkPushApproval: checkPushApproval,
    );
    return value == null ? const {} : jsonObject(value);
  }

  Future<Object?> _request(
    String path, {
    JsonMap? body,
    Map<String, String>? query,
    bool mutation = true,
    CancellationToken? cancellation,
    int? accessRead,
    bool startupAccessRetry = false,
    bool bestEffort = false,
    int responseLimit = _defaultResponseLimit,
    void Function()? checkHttpSend,
    void Function()? checkPushApproval,
  }) async {
    await _restore();
    if (cancellation?.isCancelled == true) {
      throw const ApiException('request_cancelled');
    }
    final decodeCatalog = path == _routes['catalog'] && query == null;
    final writes = body != null && mutation;
    _checkHostBackoff(writes: writes);
    _checkRequest(
      path,
      body != null,
      mutation,
      verifiedHttpSend: path == _routes['send']! && checkHttpSend != null,
      verifiedPushApproval:
          path == _routes['approve']! && checkPushApproval != null,
    );
    final uri = connection.endpoint(path, query);
    final abort = CancellationToken();
    final generation = _identityGeneration;
    var routeEpoch = _routeEpoch;
    int? httpStatus;
    final elapsed = Stopwatch()..start();
    ApiException? busyRetryError;
    try {
      return await (() async {
        var retries = 0, busyRetries = 0;
        while (true) {
          routeEpoch = _routeEpoch;
          httpStatus = null;
          final request =
              http.AbortableRequest(
                  body == null ? 'GET' : 'POST',
                  uri,
                  abortTrigger: Future.any([
                    abort.whenCancelled,
                    _closedToken.whenCancelled,
                    if (cancellation != null) cancellation.whenCancelled,
                  ]),
                )
                ..followRedirects = false
                ..headers.addAll(_headers(uri, body: body != null));
          if (body != null) request.body = jsonEncode(body);
          String? retryAfter;
          try {
            checkHttpSend?.call();
            _checkHostBackoff(writes: writes);
            checkPushApproval?.call();
            final transport = _http;
            final response =
                await (bestEffort && transport is RoutedHostHttpClient
                    ? transport.send(request, reportFailure: false)
                    : transport.send(request));
            if (response.statusCode >= 100 && response.statusCode <= 599) {
              httpStatus = response.statusCode;
            }
            if (startupAccessRetry &&
                response.statusCode == _accessRuntimeStarting) {
              retryAfter = response.headers['retry-after'];
            }
            final value = await _decode(
              response,
              uri,
              mutation: writes,
              requestId: body?['requestId'] as String?,
              generation: generation,
              routeEpoch: writes ? null : routeEpoch,
              accessRead: accessRead,
              responseLimit: decodeCatalog
                  ? _catalogResponseLimit
                  : responseLimit,
              decodeCatalog: decodeCatalog,
              reportRateLimit: !bestEffort,
              wakesRouteRecovery: body == null,
              isCancelled: () =>
                  abort.isCancelled || cancellation?.isCancelled == true,
            );
            if (_closed) {
              throw ApiException(
                'client_closed',
                controlOutcome: writes ? _outcomes['unknown'] : null,
                requestId: body?['requestId'] as String?,
              );
            }
            if (generation != _identityGeneration) {
              throw const ApiException('stale_response');
            }
            return value;
          } on ApiException catch (error) {
            if (_closed ||
                !_foreground ||
                abort.isCancelled ||
                cancellation?.isCancelled == true ||
                generation != _identityGeneration ||
                (accessRead != null && accessRead != _accessReads)) {
              rethrow;
            }
            // A listening host can still be establishing its runtime. Only
            // this access read may retry that response, inside its deadline.
            if (startupAccessRetry &&
                accessRead != null &&
                _access?.approved != true &&
                body == null &&
                error.statusCode == _accessRuntimeStarting &&
                error.code == _errors['runtimeUnavailable']) {
              final delay = _startupAccessRetryDelay(retries++, retryAfter);
              if (delay == null) rethrow;
              await _sleep(delay, [
                abort.whenCancelled,
                _closedToken.whenCancelled,
                if (cancellation != null) cancellation.whenCancelled,
              ]);
              if (_closed) throw const ApiException('client_closed');
              if (generation != _identityGeneration ||
                  accessRead != _accessReads) {
                throw const ApiException('stale_response');
              }
              if (!_foreground ||
                  abort.isCancelled ||
                  cancellation?.isCancelled == true) {
                rethrow;
              }
              continue;
            }
            // Old hosts can briefly hold the admission lock during a write.
            // Keep the busy wait inside the original GET deadline.
            if (!bestEffort &&
                body == null &&
                _access?.approved == true &&
                error.statusCode == 409 &&
                error.code == _errors['operationBusy'] &&
                busyRetries < 8) {
              final delay = Duration(milliseconds: 250 << min(busyRetries, 3));
              if (elapsed.elapsed + delay >= requestTimeout) rethrow;
              busyRetries++;
              busyRetryError = error;
              await _sleep(delay, [
                abort.whenCancelled,
                _closedToken.whenCancelled,
                if (cancellation != null) cancellation.whenCancelled,
              ]);
              if (_closed) throw const ApiException('client_closed');
              if (cancellation?.isCancelled == true) {
                throw const ApiException('request_cancelled');
              }
              if (generation != _identityGeneration ||
                  (accessRead != null && accessRead != _accessReads)) {
                throw const ApiException('stale_response');
              }
              if (!_foreground ||
                  abort.isCancelled ||
                  elapsed.elapsed >= requestTimeout) {
                rethrow;
              }
              _checkRequest(path, false, mutation);
              continue;
            }
            // A verified handover fences the old GET response, but its caller
            // still needs fresh data (including the initial catalog). Retry
            // only this route race, within the original deadline and identity;
            // never replay POSTs or superseded authorization reads.
            if (bestEffort ||
                error.code != 'stale_response' ||
                body != null ||
                retries >= 2 ||
                routeEpoch == _routeEpoch ||
                _access?.approved != true) {
              rethrow;
            }
            retries++;
          }
        }
      })().timeout(
        requestTimeout,
        onTimeout: () {
          abort.cancel();
          // The shared deadline includes busy backoff. Expiry after a retry
          // reflects that exhausted budget, not evidence of a broken route.
          if (busyRetryError case final error?
              when cancellation?.isCancelled != true) {
            throw error;
          }
          if (!bestEffort && cancellation?.isCancelled != true) {
            _transportFailed(
              routeEpoch: routeEpoch,
              category: ConnectionRouteFailureCategory.timeout,
            );
          }
          throw TimeoutException('request_timeout');
        },
      );
    } on ApiException {
      rethrow;
    } on TimeoutException {
      final cancelled = cancellation?.isCancelled == true;
      throw ApiException(
        cancelled ? 'request_cancelled' : 'request_timeout',
        statusCode: cancelled ? null : httpStatus,
        controlOutcome: writes ? _outcomes['unknown'] : null,
        requestId: body?['requestId'] as String?,
      );
    } on FormatException {
      throw ApiException(
        'invalid_response',
        controlOutcome: writes ? _outcomes['unknown'] : null,
        requestId: body?['requestId'] as String?,
      );
    } catch (_) {
      throw ApiException(
        cancellation?.isCancelled == true
            ? 'request_cancelled'
            : _errors['connectionFailed']!,
        controlOutcome: writes ? _outcomes['unknown'] : null,
        requestId: body?['requestId'] as String?,
      );
    }
  }

  Future<Object?> _decode(
    http.StreamedResponse response,
    Uri uri, {
    bool mutation = false,
    String? requestId,
    int? generation,
    int? routeEpoch,
    int? accessRead,
    bool Function()? isCancelled,
    int responseLimit = _defaultResponseLimit,
    bool decodeCatalog = false,
    bool reportRateLimit = true,
    bool wakesRouteRecovery = false,
  }) async {
    if (isCancelled?.call() == true) {
      await response.stream.listen(null).cancel();
      throw ApiException(
        'request_cancelled',
        controlOutcome: mutation ? _outcomes['unknown'] : null,
        requestId: requestId,
      );
    }
    if (response.statusCode == 429) {
      if (reportRateLimit) {
        _noteHostBackoff(response.headers['retry-after'], streamSlots: false);
        // An ordinary read already issued on the recovering route can be
        // refused even after its first replacement probe has failed.
        if (_routeWork case final work?
            when wakesRouteRecovery &&
                generation == _identityGeneration &&
                routeEpoch == _routeEpoch &&
                (accessRead == null || accessRead == _accessReads) &&
                _ownsRouteWork(work)) {
          _recordRecoveryBudgetWait(work);
        }
      }
      final code = await _refusalCode(response);
      throw ApiException(
        _errors['rateLimited']!,
        statusCode: 429,
        controlOutcome: mutation
            ? (code == _errors['rateLimited']!
                  ? _outcomes['notDispatched']
                  : _outcomes['unknown'])
            : null,
        requestId: requestId,
      );
    }
    if (response.statusCode >= 300 && response.statusCode < 400) {
      await response.stream.listen(null).cancel();
      throw ApiException(
        'redirect_rejected',
        statusCode: response.statusCode,
        controlOutcome: mutation ? _outcomes['unknown'] : null,
        requestId: requestId,
      );
    }
    final bytes = BytesBuilder();
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > responseLimit) {
        throw ApiException(
          _errors['responseTooLarge']!,
          controlOutcome: mutation ? _outcomes['unknown'] : null,
          requestId: requestId,
        );
      }
      bytes.add(chunk);
    }
    void verifyCurrent() {
      if (_closed) {
        throw ApiException(
          'client_closed',
          controlOutcome: mutation ? _outcomes['unknown'] : null,
          requestId: requestId,
        );
      }
      if (isCancelled?.call() == true) {
        throw ApiException(
          'request_cancelled',
          controlOutcome: mutation ? _outcomes['unknown'] : null,
          requestId: requestId,
        );
      }
      if (generation != null && generation != _identityGeneration) {
        throw ApiException(
          'stale_response',
          controlOutcome: mutation ? _outcomes['unknown'] : null,
          requestId: requestId,
        );
      }
      if (routeEpoch != null && routeEpoch != _routeEpoch) {
        throw const ApiException('stale_response');
      }
      if (accessRead != null && accessRead != _accessReads) {
        throw const ApiException('stale_response');
      }
    }

    verifyCurrent();
    Object? value;
    if (bytes.isNotEmpty) {
      try {
        if (decodeCatalog &&
            response.statusCode >= 200 &&
            response.statusCode < 300 &&
            bytes.length >= _inlineCatalogDecodeLimit) {
          try {
            value = await _decodeLargeCatalog(bytes.takeBytes());
          } finally {
            verifyCurrent();
          }
        } else {
          value = jsonDecode(utf8.decode(bytes.takeBytes()));
        }
      } on FormatException {
        throw ApiException(
          'invalid_response',
          statusCode: response.statusCode,
          controlOutcome: mutation ? _outcomes['unknown'] : null,
          requestId: requestId,
        );
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final data = value is Map ? jsonObject(value) : const <String, Object?>{};
      final candidate = data['code'] ?? data['error'];
      final outcome = data['controlOutcome'];
      final reason = data['reason'];
      if (response.statusCode == 401 && _access?.approved == true) {
        if (candidate == _errors['accountLoginRequired']!) {
          _requireAccountLogin();
        } else if (candidate == _errors['accessEnded']!) {
          // Only a host's explicit revocation ends pairing. A proxy rejection
          // or broken response fails this request without deleting credentials.
          await _endAccess();
        }
      }
      throw ApiException(
        candidate is String ? candidate : _errors['requestFailed']!,
        statusCode: response.statusCode,
        controlOutcome:
            outcome == _outcomes['notDispatched'] ||
                outcome == _outcomes['unknown']
            ? outcome as String
            : mutation
            ? 'unknown'
            : null,
        requestId: requestId,
        reason: reason is String && reason.isNotEmpty ? reason : null,
      );
    }
    await _receiveCookies(response, uri);
    return value;
  }

  // Flutter's native compute also uses Isolate.run. Keep this SDK usable
  // without Flutter and move both JSON and row construction off the UI isolate.
  static Future<ConversationCatalog> _decodeLargeCatalog(Uint8List bytes) =>
      Isolate.run(() {
        final value = jsonDecode(utf8.decode(bytes));
        if (value is! JsonMap) {
          throw const FormatException('Expected a catalog object');
        }
        return ConversationCatalog.fromJson(value)..prepareRows();
      });

  Future<ConversationCatalog> catalog() async {
    final value = await _request(_routes['catalog']!);
    return value is ConversationCatalog
        ? value
        : ConversationCatalog.fromJson(
            value == null ? const {} : jsonObject(value),
          );
  }

  /// Changes the host's pin state for a session in the paired workspace.
  Future<bool> setSessionPinned(String sessionId, bool pinned) async {
    if (_access?.approved != true || _access?.device?.organize != true) {
      throw ApiException(
        _errors['permissionDenied']!,
        statusCode: 403,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final result = await _object(
      _routes['sessionPin']!,
      body: {'sessionId': sessionId, 'pinned': pinned},
    );
    if (result['pinned'] != pinned) {
      throw ApiException(_errors['outcomeUnknown']!, controlOutcome: 'unknown');
    }
    return pinned;
  }

  /// Read the optional, device-scoped task projection without loading the
  /// ordinary catalog. Older hosts are not asked to produce this projection.
  Future<TaskSummary?> taskSummary({CancellationToken? cancellation}) async {
    if (!_supportsTaskSummary) return null;
    final access = _access;
    final scopeEpoch = _taskSummaryScopeEpoch;
    final data = await _request(
      _routes['catalog']!,
      query: const {'taskSummary': '1'},
      cancellation: cancellation,
      responseLimit: _taskSummaryResponseLimit,
    );
    return _supportsTaskSummary &&
            scopeEpoch == _taskSummaryScopeEpoch &&
            _sameTaskSummaryGrant(access, _access) &&
            data is Map<Object?, Object?>
        ? TaskSummary.tryFromJson(data['taskSummary'])
        : null;
  }

  bool get _supportsTaskSummary =>
      _access?.approved == true &&
      _access?.taskSummaryVersion == _featureVersions['taskSummaryVersion'];

  static bool _sameTaskSummaryGrant(Access? previous, Access? next) =>
      previous?.taskSummaryVersion == next?.taskSummaryVersion &&
      previous?.json['historySearchScope'] ==
          next?.json['historySearchScope'] &&
      previous?.accountLogin?.accountId == next?.accountLogin?.accountId &&
      previous?.accountLogin?.deviceId == next?.accountLogin?.deviceId;

  _TaskSummaryStreamScope get _taskSummaryStreamScope =>
      (_identityGeneration, _routeEpoch, _taskSummaryScopeEpoch);

  Future<ConversationReadState> readState(String sessionId) async =>
      ConversationReadState.fromJson(
        jsonObject(
          (await _object(
            _routes['readState']!,
            query: {'sessionId': sessionId},
          ))['readState'],
        ),
      );

  /// Reading receipts never enter the business pending-control store. Conflict
  /// or response loss permits only GET recovery, never an automatic POST retry.
  Future<ConversationReadState> acknowledgeReadState(
    String sessionId, {
    required String expectedVersion,
    required String? seenResultId,
  }) async => ConversationReadState.fromJson(
    jsonObject(
      (await _object(
        _routes['readState']!,
        body: {
          'sessionId': sessionId,
          'expectedVersion': expectedVersion,
          'seenResultId': seenResultId,
        },
      ))['readState'],
    ),
  );

  /// Explicitly marks a conversation as `'read'` or `'unread'` when the host
  /// advertises `readStateMarkVersion: 1`. Conflict (`read_state_conflict`) or
  /// connection loss permits only GET recovery, never an automatic POST retry.
  Future<ConversationReadState> markReadState(
    String sessionId, {
    required String expectedVersion,
    required String? seenResultId,
    required String mark,
  }) async {
    if (mark != 'read' && mark != 'unread') {
      throw ApiException(
        _errors['invalidInput']!,
        statusCode: 400,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    return ConversationReadState.fromJson(
      jsonObject(
        (await _object(
          _routes['readState']!,
          body: {
            'sessionId': sessionId,
            'expectedVersion': expectedVersion,
            'seenResultId': seenResultId,
            'mark': mark,
          },
        ))['readState'],
      ),
    );
  }

  Future<SubagentCatalog> subagents(String sessionId) async {
    final value = SubagentCatalog.fromJson(
      await _object(_routes['subagents']!, query: {'sessionId': sessionId}),
    );
    if (value.sessionId != sessionId) {
      throw const ApiException('session_mismatch');
    }
    return value;
  }

  Future<SubagentEventPage> subagentEvents(
    String sessionId,
    String subagentId, {
    String? cursor,
  }) async {
    final value = SubagentEventPage.fromJson(
      await _object(
        _routes['subagentEvents']!,
        query: {
          'sessionId': sessionId,
          'subagentId': subagentId,
          'limit': '50',
          'cursor': ?cursor,
        },
      ),
    );
    if (value.sessionId != sessionId || value.subagentId != subagentId) {
      throw const ApiException('session_mismatch');
    }
    return value;
  }

  Future<ConversationEventPage> events(
    String sessionId, {
    String? cursor,
  }) async => ConversationEventPage.fromJson(
    await _object(
      _routes['events']!,
      query: {'sessionId': sessionId, 'limit': '50', 'cursor': ?cursor},
    ),
  );

  /// One cancellable read for a send preview. It has no effect on the
  /// shared request budget or route recovery.
  Future<ConversationEventPage> handoffEvents(
    String sessionId,
    CancellationToken cancellation,
  ) async => ConversationEventPage.fromJson(
    await _object(
      _routes['events']!,
      query: {'sessionId': sessionId, 'limit': '50'},
      cancellation: cancellation,
      bestEffort: true,
    ),
  );

  /// One image a message in the conversation carries.
  Future<ConversationImageData> sessionImage(
    String sessionId,
    String imageId,
  ) async => ConversationImageData.fromJson(
    await _object(
      _routes['sessionImages']!,
      query: {'sessionId': sessionId, 'imageId': imageId},
    ),
  );

  Future<LiveState> live(String sessionId) async {
    final publication = _livePublications[sessionId] ?? 0;
    final read = (_liveReadsIssued[sessionId] ?? 0) + 1;
    _liveReadsIssued[sessionId] = read;
    final result = LiveState.fromJson(
      await _object(_routes['live']!, query: {'sessionId': sessionId}),
    );
    if (result.sessionId != sessionId) {
      throw const ApiException('session_mismatch');
    }
    // A concurrent stream baseline/state is authoritative. Native ownership can
    // reset revision, so numeric max(revision) is unsafe across epochs.
    if ((publication != (_livePublications[sessionId] ?? 0) ||
            read < (_liveReadsApplied[sessionId] ?? 0)) &&
        _live[sessionId] != null) {
      return _live[sessionId]!;
    }
    _live[sessionId] = result;
    _liveReadsApplied[sessionId] = read;
    return result;
  }

  void _publishLive(String sessionId, LiveState live) {
    _live[sessionId] = live;
    _livePublications[sessionId] = (_livePublications[sessionId] ?? 0) + 1;
  }

  Future<ControlReceipt> receipt(String requestId) => _receipt(requestId);

  /// Correlation lookup for a POST already acknowledged by the host.
  Future<ControlReceipt> handoffReceipt(
    String requestId,
    CancellationToken cancellation,
  ) => _receipt(requestId, cancellation: cancellation);

  Future<ControlReceipt> _receipt(
    String requestId, {
    CancellationToken? cancellation,
  }) async => ControlReceipt.fromJson(
    await _object(
      _routes['receipt']!.replaceFirst(
        '{requestId}',
        Uri.encodeComponent(requestId),
      ),
      cancellation: cancellation,
      bestEffort: cancellation != null,
    ),
  );
  String _scope() {
    final device = _access?.device;
    if (_access?.approved != true || device == null || device.id.isEmpty) {
      throw ApiException(
        _errors['accessEnded']!,
        statusCode: 401,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    return jsonEncode([connection.storageKey, device.id]);
  }

  Future<List<PendingControl>> pendingControls() async =>
      _pendingStore.read(_scope());
  Future<List<PendingControl>> reconcilePending() async {
    final scope = _scope();
    final generation = _identityGeneration;
    final entries = await _pendingStore.read(scope);
    for (final entry in entries) {
      final ControlReceipt result;
      try {
        result = await receipt(entry.requestId);
      } on ApiException catch (error) {
        if (_closed ||
            generation != _identityGeneration ||
            error.code == 'stale_response' ||
            error.code == 'client_closed' ||
            error.code == _errors['accessEnded'] ||
            error.statusCode == 401) {
          rethrow;
        }
        continue;
      }
      if (generation != _identityGeneration) {
        throw const ApiException('stale_response');
      }
      if (!_receiptMatchesPending(result, entry)) continue;
      if (result.status == 'accepted' || result.status == 'not-dispatched') {
        _settleInteraction(scope, entry.requestId, result.status == 'accepted');
        await _forget(scope, entry.requestId);
      }
    }
    return _pendingStore.read(scope);
  }

  bool _receiptMatchesPending(ControlReceipt result, PendingControl entry) =>
      result.found &&
      result.requestId == entry.requestId &&
      (result.isLegacyPrepared ||
          (result.json['recovery'] == null &&
              (entry.sessionId == null ||
                  result.sessionId == entry.sessionId) &&
              result.operation == entry.kind &&
              (entry.workspaceId == null ||
                  result.workspaceId == null ||
                  result.workspaceId == entry.workspaceId)));

  Future<ControlResult> _readPendingControl(
    PendingControl entry,
    String scope,
    int generation,
  ) async {
    final id = entry.requestId;
    ApiException unresolved([ApiException? error]) => ApiException(
      error?.code ?? 'control_outcome_unconfirmed',
      statusCode: error?.statusCode,
      controlOutcome: _outcomes['unknown'],
      requestId: id,
    );

    void checkIdentity() {
      final device = _access?.device;
      if (_closed ||
          generation != _identityGeneration ||
          _access?.approved != true ||
          device == null ||
          device.id.isEmpty ||
          _scope() != scope) {
        throw unresolved();
      }
    }

    checkIdentity();
    final ControlReceipt previous;
    try {
      previous = await receipt(id);
    } on ApiException catch (error) {
      throw unresolved(error);
    }
    checkIdentity();
    if (!_receiptMatchesPending(previous, entry) ||
        (previous.status != 'accepted' &&
            previous.status != 'not-dispatched')) {
      throw unresolved();
    }
    final accepted = previous.status == 'accepted';
    _settleInteraction(scope, id, accepted);
    await _forget(scope, id);
    checkIdentity();
    if (!accepted) {
      throw ApiException(
        _errors['operationUnavailable']!,
        controlOutcome: _outcomes['notDispatched'],
        requestId: id,
      );
    }
    return ControlResult.fromJson({
      'accepted': true,
      'reconciled': true,
      'requestId': id,
      'sessionId': ?previous.sessionId,
      if (previous.ack?.nativeMessageId case final nativeId?)
        'nativeMessageId': nativeId
      else if (previous.ack?.endsNativeMessageWait == true)
        'nativeMessageId': null,
    });
  }

  Future<void> _updatePending(
    String scope,
    List<PendingControl> Function(List<PendingControl>) update,
  ) {
    final operation = _pendingMutation.then((_) async {
      final entries = await _pendingStore.read(scope);
      final revised = update(entries);
      if (!identical(revised, entries)) {
        await _pendingStore.write(scope, revised);
      }
    });
    _pendingMutation = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<void> _forget(String scope, String id) => _updatePending(
    scope,
    (entries) => entries.where((v) => v.requestId != id).toList(),
  );

  void _settleInteraction(String scope, String id, bool accepted) {
    final key = _pendingInteractionRequests.remove((scope, id));
    if (accepted && key != null) _acceptedInteractions.add(key);
  }

  bool _routeReadyForControl(String? sessionId) =>
      _routed == null ||
      (_foreground &&
          _routeState != ConnectionRouteState.recovering &&
          !_watchers.any(
            (watcher) => watcher.sessionId == sessionId && !watcher.state.ready,
          ));

  void _guard(
    ControlContext context, {
    String? permission,
    void Function()? checkHttpSend,
    bool allowManagedClaudeSteerProgress = false,
    bool useSendAdmission = false,
  }) {
    _ensureOpen();
    final access = _access;
    if (checkHttpSend == null && !_routeReadyForControl(context.sessionId)) {
      throw ApiException(
        'control_not_ready',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (access?.approved != true ||
        access?.experimentalEnabled != true ||
        access?.protocolVersion != _protocolVersion ||
        context.bootId.isEmpty ||
        context.sessionId.isEmpty ||
        context.expectedRevision < 0 ||
        access?.bootId != context.bootId) {
      throw ApiException(
        'control_not_ready',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (permission != null && access!.device?.json[permission] != true) {
      throw ApiException(
        _errors['permissionDenied']!,
        statusCode: 403,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final current = _live[context.sessionId];
    if (!useSendAdmission &&
        current != null &&
        !context.acceptsObservedRevision(current) &&
        !(allowManagedClaudeSteerProgress &&
            context.allowsSteerProgress(current))) {
      throw ApiException(
        'revision_conflict',
        statusCode: 409,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    checkHttpSend?.call();
  }

  Future<ControlResult> _control(
    String path,
    String kind,
    JsonMap body, {
    String? agent,
    String? questionMethod,
    JsonMap? interactionPayload,
    void Function()? checkHttpSend,
    void Function()? checkPushApproval,
    String? fixedRequestId,
  }) async {
    final scope = _scope();
    final generation = _identityGeneration;
    final sessionId = body['sessionId'] as String?,
        workspaceId = body['workspaceId'] as String?;
    final message = kind == 'create' ? body['prompt'] : body['text'];
    void validateMessage() {
      if (message != null &&
          (message is! String ||
              !validMessage(
                message,
                access: _access,
                routeLimitBytes: _live[sessionId]?.messageTextLimitBytes,
              ))) {
        throw ApiException(
          'invalid_message',
          controlOutcome: _outcomes['notDispatched'],
        );
      }
    }

    final access = _access;
    final messageLimit = _live[sessionId]?.messageTextLimitBytes;
    validateMessage();
    final nativeId = switch (kind) {
      'approve' => body['approvalId'],
      'answer' => body['questionId'],
      _ => null,
    };
    final _InteractionIdentity? interactionKey = nativeId == null
        ? null
        : (
            baseKey: jsonEncode([
              scope,
              body['bootId'],
              body['interactionRuntimeBootId'] ??
                  _live[sessionId]?.json['runtimeBootId'],
              sessionId,
              body['turnId'],
              kind,
              // The host identifies an approval by its native ID and binding.
              // A lock-screen notification does not carry a provider method.
              if (kind == 'answer') questionMethod,
              nativeId,
            ]),
            payloadKey: interactionPayload == null
                ? null
                : jsonEncode(_canonicalJson(interactionPayload)),
          );
    if (interactionKey != null &&
        _acceptedInteractions.any(
          (accepted) => _sameInteractionIdentity(accepted, interactionKey),
        )) {
      throw ApiException(
        'interaction_already_submitted',
        statusCode: 409,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final key = '$scope:${sessionId ?? 'create'}';
    if (!_controlFlights.add(key)) {
      throw ApiException(
        'control_in_flight',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final id = fixedRequestId ?? _requestId();
    PendingControl? original;
    var remembered = false;
    try {
      try {
        await _updatePending(scope, (pending) {
          original = pending
              .where((entry) => entry.requestId == id)
              .firstOrNull;
          if (original != null) return pending;
          if (pending.any((entry) {
            if (sessionId == null) return entry.kind == 'create';
            if (entry.sessionId != sessionId || entry.kind != kind) {
              return false;
            }
            if (const {
              'handover-terminal',
              'release',
              'reconcile',
            }.contains(kind)) {
              return true;
            }
            if (interactionKey == null) return false;
            final previous =
                _pendingInteractionRequests[(scope, entry.requestId)];
            // An older app process did not keep the native interaction identity.
            // Only that kind of decision needs to wait for its original receipt.
            return previous == null ||
                _sameInteractionIdentity(previous, interactionKey);
          })) {
            throw ApiException(
              'control_outcome_unconfirmed',
              controlOutcome: _outcomes['notDispatched'],
            );
          }
          if (pending.length >= 100) {
            throw ApiException(
              'pending_control_capacity',
              controlOutcome: _outcomes['notDispatched'],
            );
          }
          return [
            ...pending,
            PendingControl(
              requestId: id,
              kind: kind,
              sessionId: sessionId,
              workspaceId: workspaceId,
              agent: agent,
            ),
          ];
        });
        remembered = original == null;
        if (remembered && interactionKey != null) {
          _pendingInteractionRequests[(scope, id)] = interactionKey;
        }
      } on ApiException {
        rethrow;
      } catch (_) {
        throw ApiException(
          _errors['pendingStorageUnavailable']!,
          controlOutcome: _outcomes['notDispatched'],
        );
      }
      final existing = original;
      if (existing != null) {
        if (existing.sessionId != sessionId ||
            existing.workspaceId != workspaceId ||
            existing.kind != kind ||
            existing.agent != agent) {
          throw ApiException(
            'control_outcome_unconfirmed',
            controlOutcome: _outcomes['unknown'],
          );
        }
        return await _readPendingControl(existing, scope, generation);
      }
      if (_closed ||
          generation != _identityGeneration ||
          _access?.approved != true ||
          (checkHttpSend == null &&
              checkPushApproval == null &&
              !_routeReadyForControl(sessionId))) {
        throw ApiException(
          'control_not_ready',
          controlOutcome: _outcomes['notDispatched'],
        );
      }
      if (access != _access ||
          messageLimit != _live[sessionId]?.messageTextLimitBytes) {
        validateMessage();
      }
      final data = await _object(
        path,
        body: {...body, 'requestId': id},
        checkHttpSend: checkHttpSend,
        checkPushApproval: checkPushApproval,
      );
      _settleInteraction(scope, id, data['accepted'] == true);
      await _forget(scope, id);
      return ControlResult.fromJson({...data, 'requestId': id});
    } on ApiException catch (error) {
      // A duplicate R25 acknowledgement refers to a previous submission.
      // Reconcile its receipt instead of dispatching it or treating it as new.
      final outcome =
          body.containsKey('interactionDecisionId') &&
              error.code == _errors['duplicateRequest']!
          ? 'unknown'
          : error.controlOutcome;
      if (remembered && outcome == _outcomes['notDispatched']) {
        _settleInteraction(scope, id, false);
        await _forget(scope, id);
      }
      throw ApiException(
        error.code,
        statusCode: error.statusCode,
        controlOutcome:
            outcome ??
            (remembered || original != null
                ? _outcomes['unknown']
                : _outcomes['notDispatched']),
        reason: kind == 'send' || kind == 'answer' || kind == 'approve'
            ? error.reason
            : null,
        requestId: id,
      );
    } catch (_) {
      throw ApiException(
        'control_outcome_unconfirmed',
        controlOutcome: remembered || original != null
            ? _outcomes['unknown']
            : _outcomes['notDispatched'],
        requestId: id,
      );
    } finally {
      _controlFlights.remove(key);
    }
  }

  Future<ControlResult> send(
    ControlContext context, {
    String text = '',
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
  }) => _send(
    context,
    text: text,
    attachmentIds: attachmentIds,
    resourceIds: resourceIds,
    historyReferences: historyReferences,
  );

  /// Submit a managed Claude message against the revision the user saw.
  /// The one permitted retry follows a definite rejection, using its own
  /// receipt identity and the original display evidence.
  Future<ControlResult> sendWithAdmission(
    ControlContext context, {
    required LiveState shown,
    required String text,
    required bool Function() isCurrent,
    required void Function(LiveState) onRefresh,
    required void Function(String) onRetry,
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
  }) async {
    const notReady = ApiException(
      'control_not_ready',
      controlOutcome: 'not-dispatched',
    );
    final original = _access;
    final generation = _identityGeneration;
    final route = _routeEpoch;
    final sessionId = context.sessionId;

    bool grantIsCurrent() =>
        !_closed &&
        _foreground &&
        isCurrent() &&
        _routeState != ConnectionRouteState.recovering &&
        generation == _identityGeneration &&
        route == _routeEpoch &&
        _access?.approved == true &&
        _access?.experimentalEnabled == true &&
        _access?.bootId == context.bootId &&
        _access?.accountLogin?.accountId == original?.accountLogin?.accountId &&
        _access?.device?.id == original?.device?.id &&
        _access?.device?.send == true;

    void check() {
      if (!grantIsCurrent() ||
          (_live[sessionId] ?? shown).supportsSendAdmission(_access) != true) {
        throw notReady;
      }
    }

    Future<ControlResult> dispatch(ControlContext attempt) => _send(
      attempt,
      text: text,
      attachmentIds: attachmentIds,
      resourceIds: resourceIds,
      historyReferences: historyReferences,
      checkHttpSend: check,
      useSendAdmission: true,
    );

    if (context.requestId?.isNotEmpty != true ||
        shown.sessionId != sessionId ||
        shown.json['revision'] is! int ||
        shown.revision < 0 ||
        shown.revision != context.expectedRevision ||
        !shown.supportsSendAdmission(original)) {
      throw notReady;
    }
    try {
      return await dispatch(context);
    } on ApiException catch (error) {
      final retry =
          AgentKibRemoteContract.remoteErrorContract['sendAdmissionUnsettled']!;
      final http = retry['http']! as Map<String, Object>;
      if (error.statusCode != http['status'] ||
          error.code != http['reasonFor'] ||
          error.controlOutcome != _outcomes['notDispatched'] ||
          error.reason != retry['code'] ||
          retry['retry'] != 'after-refresh' ||
          !grantIsCurrent()) {
        rethrow;
      }
      LiveState fresh;
      try {
        await _readAccess();
        if (!grantIsCurrent()) throw notReady;
        fresh = await live(sessionId);
        if (!grantIsCurrent()) throw notReady;
        onRefresh(fresh);
      } catch (_) {
        // No send was dispatched. A failed refresh cannot turn the first
        // definite rejection into an uncertain submission.
        throw error;
      }
      final reconciliation = fresh.json['reconciliation'];
      if (!fresh.supportsSendAdmission(_access) ||
          fresh.status == 'running' ||
          (fresh.status != 'idle' &&
              (reconciliation is! Map ||
                  reconciliation['phase'] != 'reconciling'))) {
        rethrow;
      }
      final retryId = _requestId();
      onRetry(retryId);
      return dispatch(context.withRequestId(retryId));
    }
  }

  /// One explicit send when the official relay's session stream is unavailable.
  /// An access check and live snapshot are both fetched from the same public
  /// route. Only the resulting send may use this proof, which is checked again
  /// after writing the pending receipt and immediately before dispatch.
  Future<ControlResult> sendWithHttpSnapshot(
    String sessionId, {
    String text = '',
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
    bool Function()? isCurrent,
    String? requestId,
  }) async {
    final notReady = ApiException(
      'control_not_ready',
      controlOutcome: _outcomes['notDispatched'],
    );
    if (!canSendWithHttpSnapshot ||
        sessionId.isEmpty ||
        _watchers.any((w) => w.sessionId == sessionId && w.state.ready)) {
      throw notReady;
    }
    final original = _access!;
    final generation = _identityGeneration, route = _routeEpoch;
    final accountId = original.accountLogin?.accountId;
    void checkRoute() {
      if (!canSendWithHttpSnapshot ||
          isCurrent?.call() == false ||
          generation != _identityGeneration ||
          route != _routeEpoch ||
          _access?.bootId != original.bootId ||
          _access?.device?.id != original.device?.id ||
          _access?.accountLogin?.accountId != accountId) {
        throw notReady;
      }
    }

    late final LiveState snapshot;
    late final int publication;
    try {
      checkRoute();
      // Do not join a previously issued access read or substitute a cached
      // live state when an SSE publication supersedes this read.
      await _readAccess();
      checkRoute();
      publication = _livePublications[sessionId] ?? 0;
      final read = (_liveReadsIssued[sessionId] ?? 0) + 1;
      _liveReadsIssued[sessionId] = read;
      final raw = await _object(
        _routes['live']!,
        query: {'sessionId': sessionId},
      );
      checkRoute();
      if (raw['sessionId'] != sessionId ||
          raw['revision'] is! int ||
          (raw['revision'] as int) < 0 ||
          raw['runtimeBootId'] is! String ||
          (raw['runtimeBootId'] as String).isEmpty ||
          (raw['turnId'] != null &&
              (raw['turnId'] is! String ||
                  (raw['turnId'] as String).isEmpty)) ||
          publication != (_livePublications[sessionId] ?? 0) ||
          read < (_liveReadsApplied[sessionId] ?? 0)) {
        throw notReady;
      }
      snapshot = LiveState.fromJson(raw);
      if (!_relaySendAvailable(snapshot)) {
        throw const ApiException('send_unavailable');
      }
      _live[sessionId] = snapshot;
      _liveReadsApplied[sessionId] = read;
    } on ApiException catch (error) {
      throw ApiException(
        error.code,
        statusCode: error.statusCode,
        controlOutcome: _outcomes['notDispatched'],
      );
    } on FormatException {
      throw ApiException(
        'invalid_response',
        controlOutcome: _outcomes['notDispatched'],
      );
    }

    void checkSnapshot() {
      checkRoute();
      final live = _live[sessionId];
      if (live == null ||
          publication != (_livePublications[sessionId] ?? 0) ||
          live.revision != snapshot.revision ||
          live.turnId != snapshot.turnId ||
          live.json['runtimeBootId'] != snapshot.json['runtimeBootId'] ||
          !_relaySendAvailable(live)) {
        throw notReady;
      }
    }

    return _send(
      requestId == null
          ? ControlContext.from(original, snapshot)
          : ControlContext.from(original, snapshot).withRequestId(requestId),
      text: text,
      attachmentIds: attachmentIds,
      resourceIds: resourceIds,
      historyReferences: historyReferences,
      checkHttpSend: checkSnapshot,
    );
  }

  Future<ControlResult> _send(
    ControlContext context, {
    required String text,
    required List<String> attachmentIds,
    required List<String> resourceIds,
    required List<HistoryReference> historyReferences,
    void Function()? checkHttpSend,
    bool useSendAdmission = false,
  }) {
    _guard(
      context,
      permission: _deviceCapabilities['send']!,
      checkHttpSend: checkHttpSend,
      useSendAdmission: useSendAdmission,
    );
    if (text.trim().isEmpty &&
        attachmentIds.isEmpty &&
        resourceIds.isEmpty &&
        historyReferences.isEmpty) {
      throw ApiException(
        'invalid_message',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (historyReferences.length > 5) {
      throw ApiException(
        'too_many_references',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final current = _live[context.sessionId];
    if (!useSendAdmission &&
        current != null &&
        (!current.sendEnabled || current.activity == 'compacting')) {
      throw ApiException(
        'send_unavailable',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    return _control(
      _routes['send']!,
      'send',
      {
        ...context.toJson(),
        'text': text,
        if (attachmentIds.isNotEmpty) 'attachmentIds': attachmentIds,
        if (resourceIds.isNotEmpty) 'resourceIds': resourceIds,
        if (historyReferences.isNotEmpty)
          'historyReferences': historyReferences
              .map((v) => v.toJson())
              .toList(),
      },
      checkHttpSend: checkHttpSend,
      fixedRequestId: context.requestId,
    );
  }

  Future<ControlResult> stop(ControlContext context) {
    final current = _live[context.sessionId];
    // Progress can advance the same managed turn between rendering and tapping.
    final target =
        current != null &&
            current.executionMode == 'claude-managed' &&
            current.stopEnabled &&
            context.turnId != null &&
            current.turnId == context.turnId &&
            context.expectedRevision >= 0 &&
            context.expectedRevision < current.revision
        ? ControlContext(
            sessionId: context.sessionId,
            bootId: context.bootId,
            expectedRevision: current.revision,
            turnId: context.turnId,
          )
        : context;
    _guard(target, permission: _deviceCapabilities['send']!);
    if (context.turnId == null) {
      throw ApiException(
        'missing_turn',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    return _control(_routes['stop']!, 'stop', {
      ...target.toJson(),
      'turnId': context.turnId,
    });
  }

  /// Submits a lock-screen decision bound by the host to this relay and
  /// pairing. Each delivery first checks the original receipt, including
  /// after expiry. An already pending request never goes through POST again.
  Future<ControlResult> approvePushAction(
    PushApprovalAction action, {
    required String accountId,
    bool Function()? isCurrent,
  }) async {
    final id = action.requestId;
    ApiException refusal(String code, [int? status]) => ApiException(
      code,
      statusCode: status,
      controlOutcome: _outcomes['notDispatched'],
      requestId: id,
    );
    ApiException unresolved() => ApiException(
      'control_outcome_unconfirmed',
      controlOutcome: 'unknown',
      requestId: id,
    );
    void checkCurrent() {
      if (_closed || isCurrent?.call() == false) {
        throw refusal('control_not_ready');
      }
    }

    checkCurrent();
    if (!connection.isOfficialRelay ||
        connection.baseUri.host.split('.').first != action.device ||
        accountId.isEmpty) {
      throw refusal(_errors['pushActionUnavailable']!, 403);
    }
    if (!_pushApprovalFlights.add(id)) throw unresolved();
    try {
      final previousDevice = _access?.device?.id;
      try {
        // A notification can be acted on while the app's SSE is paused.
        // Always obtain a fresh grant before reading a receipt or mutating.
        await _readAccess();
      } on ApiException catch (error) {
        throw refusal(error.code, error.statusCode);
      } on FormatException {
        throw refusal('invalid_response');
      }
      final device = _access?.device?.id;
      final generation = _identityGeneration;
      final route = _routeEpoch;
      void checkGrant() {
        checkCurrent();
        final access = _access;
        final pairing = access?.device;
        final login = access?.accountLogin;
        if (generation != _identityGeneration ||
            route != _routeEpoch ||
            access?.approved != true ||
            pairing == null ||
            pairing.id.isEmpty ||
            pairing.id != device ||
            (previousDevice != null && previousDevice != device) ||
            login?.bound != true ||
            login?.accountId != accountId ||
            login?.deviceId != action.device) {
          throw refusal(_errors['pushActionUnavailable']!, 403);
        }
        if (!pairing.approve) throw refusal(_errors['permissionDenied']!, 403);
        if (access?.experimentalEnabled != true ||
            access?.protocolVersion != _protocolVersion ||
            access?.push?.approvalActionsVersion !=
                _featureVersions['approvalActionsVersion'] ||
            access?.push?.subscribed != true ||
            access?.push?.alerts != true) {
          throw refusal(_errors['pushActionUnavailable']!, 403);
        }
      }

      checkGrant();
      final scope = _scope();
      final bool pending;
      try {
        pending = (await _pendingStore.read(
          scope,
        )).any((entry) => entry.requestId == id);
      } catch (_) {
        throw refusal(_errors['pendingStorageUnavailable']!);
      }
      checkGrant();
      final ControlReceipt previous;
      try {
        previous = await receipt(id);
        if (previous.requestId != id || previous.json['found'] is! bool) {
          throw refusal('invalid_response');
        }
      } on ApiException catch (error) {
        if (pending) throw unresolved();
        throw refusal(error.code, error.statusCode);
      } on FormatException {
        if (pending) throw unresolved();
        throw refusal('invalid_response');
      }
      checkGrant();
      if (previous.found) {
        if (!previous.isLegacyPrepared &&
            (previous.json['recovery'] != null ||
                previous.operation != 'approve' ||
                previous.sessionId != action.sessionId ||
                (previous.turnId != null && previous.turnId != action.turnId) ||
                (previous.runtimeBootId != null &&
                    previous.runtimeBootId != action.runtimeBootId))) {
          throw unresolved();
        }
        if (previous.status == 'accepted' ||
            previous.status == 'not-dispatched') {
          final accepted = previous.status == 'accepted';
          _settleInteraction(scope, id, accepted);
          if (pending) await _forget(scope, id);
          checkGrant();
          return ControlResult.fromJson({
            'accepted': accepted,
            'reconciled': true,
            'requestId': id,
            'sessionId': action.sessionId,
          });
        }
        throw unresolved();
      }
      if (pending) throw unresolved();

      void checkDispatch() {
        checkGrant();
        if (_access?.bootId != action.bootId ||
            !_now().isBefore(action.expiresAt)) {
          throw refusal(_errors['interactionExpired']!, 409);
        }
      }

      checkDispatch();
      return await _control(
        _routes['approve']!,
        'approve',
        action.approvalBody(),
        checkPushApproval: checkDispatch,
        fixedRequestId: id,
      );
    } finally {
      _pushApprovalFlights.remove(id);
    }
  }

  Future<ControlResult> approve(
    ControlContext context, {
    required Approval approval,
    String? decision,
    Object? nativeDecision,
    bool confirmExtendedScope = false,
  }) {
    _guardApproval(context, approval);
    if (nativeDecision != null) {
      if (_access?.device?.extendedApproval != true) {
        throw ApiException(
          _errors['permissionDenied']!,
          statusCode: 403,
          controlOutcome: _outcomes['notDispatched'],
        );
      }
      final options = approval.decisionOptions.where(
        (v) => sameJson(v.decision, nativeDecision),
      );
      if (options.isEmpty || decision != null) {
        throw ApiException(
          _errors['invalidDecision']!,
          controlOutcome: _outcomes['notDispatched'],
        );
      }
      if (options.first.scope != 'once' && !confirmExtendedScope) {
        throw ApiException(
          'extended_scope_confirmation_required',
          controlOutcome: _outcomes['notDispatched'],
        );
      }
    } else if (decision == null ||
        approval.decisionOptions.isNotEmpty ||
        !approval.availableDecisions.contains(decision) ||
        !(approval.method == 'claude/can_use_tool'
                ? ['allow', 'deny']
                : approval.method == 'session/request_permission'
                ? approval.options.map((v) => v.optionId).toList()
                : ['accept', 'decline', 'cancel'])
            .contains(decision)) {
      throw ApiException(
        _errors['invalidDecision']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    return _control(
      _routes['approve']!,
      'approve',
      {
        ...context.toJson(),
        'turnId': approval.turnId,
        'approvalId': approval.requestId,
        if (nativeDecision != null)
          'nativeDecision': nativeDecision
        else
          'decision': decision,
      },
      interactionPayload: approval.json,
    );
  }

  Future<ControlResult> approveInteraction(
    ControlContext context, {
    required Approval approval,
    required InteractionDecision interactionDecision,
    bool confirmExtendedScope = false,
  }) {
    final current = _guardApproval(context, approval, projected: true);
    final interaction = _interactionEnvelope(
      current,
      InteractionKind.approval,
      approval.requestId,
      approval.turnId,
      interactionDecision,
      confirmExtendedScope: confirmExtendedScope,
    );
    return _control(
      _routes['approve']!,
      'approve',
      {
        ...context.toJson(),
        'turnId': approval.turnId,
        'approvalId': approval.requestId,
        ...interaction,
      },
      interactionPayload: approval.json,
    );
  }

  LiveState _guardApproval(
    ControlContext context,
    Approval approval, {
    bool projected = false,
  }) {
    _guard(context, permission: _deviceCapabilities['approve']!);
    final current = _live[context.sessionId];
    if ((!projected && !approval.supported) ||
        current == null ||
        !current.approvals.any((v) => sameJson(v.json, approval.json))) {
      throw ApiException(
        'approval_changed',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    return current;
  }

  JsonMap _interactionEnvelope(
    LiveState current,
    InteractionKind kind,
    Object requestId,
    String turnId,
    InteractionDecision decision, {
    bool confirmExtendedScope = false,
  }) {
    final interaction = current.interactionFor(kind, requestId, turnId);
    if (interaction == null ||
        !sameJson(interaction.binding.json, decision.binding.json)) {
      throw ApiException(
        _errors['interactionExpired']!,
        statusCode: 409,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (_access?.pendingInteractions == null ||
        !decision.available ||
        !interaction.decisions.any(decision.matches)) {
      throw ApiException(
        _errors['interactionDecisionUnavailable']!,
        statusCode: 403,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (kind == InteractionKind.approval &&
        decision.expandsScope &&
        !confirmExtendedScope) {
      throw ApiException(
        'extended_scope_confirmation_required',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    return {
      'interactionDecisionId': decision.id,
      'interactionRuntimeBootId': decision.binding.runtimeBootId,
    };
  }

  Future<ControlResult> answer(
    ControlContext context, {
    required UserQuestionRequest question,
    required Map<String, List<String>> answers,
    Map<String, String>? answerNotes,
  }) => _answer(
    context,
    question: question,
    answers: answers,
    answerNotes: answerNotes,
  );

  Future<ControlResult> answerInteraction(
    ControlContext context, {
    required UserQuestionRequest question,
    required Map<String, List<String>> answers,
    Map<String, String>? answerNotes,
    required InteractionDecision interactionDecision,
  }) => _answer(
    context,
    question: question,
    answers: answers,
    answerNotes: answerNotes,
    interactionDecision: interactionDecision,
  );

  Future<ControlResult> _answer(
    ControlContext context, {
    required UserQuestionRequest question,
    required Map<String, List<String>> answers,
    Map<String, String>? answerNotes,
    InteractionDecision? interactionDecision,
  }) {
    _guard(context, permission: _deviceCapabilities['send']!);
    final current = _live[context.sessionId];
    if ((interactionDecision == null && !question.supported) ||
        current == null ||
        !current.questions.any((v) => sameJson(v.json, question.json))) {
      throw ApiException(
        'question_changed',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final questions = question.questions;
    if (questions.isEmpty ||
        questions.map((v) => v.id).toSet().length != questions.length ||
        answers.length != questions.length) {
      throw ApiException(
        _errors['invalidAnswers']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    for (final q in questions) {
      final values = answers[q.id];
      if (values == null ||
          values.isEmpty ||
          !q.multiSelect && values.length != 1 ||
          values.toSet().length != values.length ||
          values.any(
            (v) =>
                v.trim().isEmpty ||
                v.length > 4096 ||
                utf8.encode(v).length > 8192 ||
                !q.allowCustom && !q.options.any((o) => o.label == v),
          )) {
        throw ApiException(
          _errors['invalidAnswers']!,
          controlOutcome: _outcomes['notDispatched'],
        );
      }
    }
    final cleanNotes = sanitizeAnswerNotes(question, answers, answerNotes);
    if (cleanNotes != null &&
        cleanNotes.values.any(
          (note) => utf8.encode(note).length > maxAnswerNoteBytes,
        )) {
      throw ApiException(
        _errors['invalidAnswers']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final interaction = interactionDecision == null
        ? const <String, Object?>{}
        : _interactionEnvelope(
            current,
            InteractionKind.question,
            question.requestId,
            question.turnId,
            interactionDecision,
          );
    return _control(
      _routes['answer']!,
      'answer',
      {
        ...context.toJson(),
        'turnId': question.turnId,
        'questionId': question.requestId,
        'answers': answers,
        'answerNotes': ?cleanNotes,
        ...interaction,
      },
      questionMethod: question.method,
      interactionPayload: question.json,
    );
  }

  /// Agents whose sessions the host controls through the managed routes. What
  /// each session may do still comes from the capabilities the host reports.
  static const controlledAgents = {
    'codex',
    'claude-code',
    'deepseek-harness',
    'devin',
    'antigravity',
  };
  String _agent(String agent) {
    if (!controlledAgents.contains(agent)) {
      throw ApiException(
        'unsupported_agent',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    return agent;
  }

  Map<String, String> _agentQuery(String sessionId, String agent) => {
    'sessionId': sessionId,
    if (_agent(agent) != 'codex') 'agent': agent,
  };
  Future<ManagedOptions> managedOptions({
    String agent = 'codex',
    String? workspaceId,
  }) async => ManagedOptions.fromJson(
    await _object(
      _routes['managedOptions']!,
      query: {
        if (_agent(agent) != 'codex') 'agent': agent,
        'workspaceId': ?workspaceId,
      },
    ),
  );
  Future<ManagedInspection> managedInspect(
    String sessionId, {
    String agent = 'codex',
  }) async => ManagedInspection.fromJson(
    await _object(
      _routes['managedInspect']!,
      query: {'sessionId': sessionId, 'agent': _agent(agent)},
    ),
  );
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson(
    await _object(
      agent == 'codex'
          ? _routes['codexCapabilities']!
          : _routes['managedCapabilities']!,
      query: _agentQuery(sessionId, agent),
    ),
  );

  /// 会话列表在不打开会话的前提下能提供的管理动作，顺序照搬 TS。
  static const sessionManagementActions = [
    'rename',
    'archive',
    'unarchive',
    'delete',
  ];

  /// host 为某会话上报的管理动作，按其自身视图读取：只回传 host 命名的项（一个
  /// 无法归档的 agent 不返回 archive）。镜像 TS web-client 的
  /// sessionManagementFeatures。
  Future<Map<String, FeatureAvailability>> sessionManagementFeatures(
    String sessionId, {
    String agent = 'codex',
  }) async {
    _agent(agent);
    final features = (await sessionCapabilities(
      sessionId,
      agent: agent,
    )).features;
    return {
      for (final action in sessionManagementActions)
        if (features[action] != null) action: features[action]!,
    };
  }

  /// 对会话当前 revision 跑一个管理动作，像其自身视图那样用全新 requestId 下发。
  /// 拒绝会以带 host 原因的 ApiException 返回。镜像 TS web-client 的
  /// runSessionManagement。
  Future<ControlResult> runSessionManagement(
    String sessionId, {
    required String agent,
    required String action,
    String? name,
  }) async {
    if (_access?.approved != true) {
      throw ApiException(
        _errors['accessEnded']!,
        statusCode: 401,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final state = await live(sessionId);
    return sessionAction(
      action,
      ControlContext.from(_access!, state),
      agent: agent,
      parameters: {'name': ?name},
    );
  }

  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionSettings.fromJson(
    await _object(
      agent == 'codex'
          ? _routes['codexSessionSettings']!
          : _routes['managedSettings']!,
      query: _agentQuery(sessionId, agent),
    ),
  );

  /// Asks Claude Code for its current models and settings, the way the
  /// desktop does when its settings panel opens. The computer starts the
  /// session's CLI only to read them; no message or setting is sent.
  Future<SessionSettings> prepareSessionSettings(
    String sessionId, {
    required int expectedRevision,
  }) async {
    final bootId = _access?.bootId;
    if (bootId == null || bootId.isEmpty || connection.isLan) {
      throw ApiException(_errors['operationUnavailable']!);
    }
    return SessionSettings.fromJson(
      await _object(
        _routes['managedSettingsPrepare']!,
        body: {
          'sessionId': sessionId,
          'bootId': bootId,
          'expectedRevision': expectedRevision,
        },
        mutation: false,
      ),
    );
  }

  /// Whether a Claude Code conversation is a Project Agent, its workers, and
  /// whether it could be one. Computers before it answer `not_found`.
  Future<ProjectAgentStatus> projectAgent(String sessionId) async =>
      ProjectAgentStatus.fromJson(
        await _object(
          _routes['managedProjectAgent']!,
          query: {'sessionId': sessionId},
        ),
      );

  /// Lists candidate sessions in the lead's execution project for Worker
  /// assignment (`GET /managed/project-agent?operation=lead-assignment-options`).
  Future<ProjectAgentAssignmentOptions> projectAgentAssignmentOptions(
    String sessionId,
  ) async {
    if (connection.isLan) throw ApiException(_errors['operationUnavailable']!);
    final data = await _object(
      _routes['managedProjectAgent']!,
      query: {
        'operation': AgentKibRemoteContract
            .remoteProjectAgentAssignmentContract['optionsOperation']!,
        'sessionId': sessionId,
      },
      mutation: false,
    );
    try {
      return ProjectAgentAssignmentOptions.fromJson(data);
    } on FormatException {
      throw const ApiException('invalid_response');
    }
  }

  /// Assigns [workers] to a Project Agent lead (`POST /managed/project-agent?operation=lead-assign-workers`).
  ///
  /// Only a response explicitly carrying `controlOutcome: "accepted"` succeeds.
  /// Any missing/unrecognized outcome or transport failure surfaces as
  /// `controlOutcome: "unknown"` and is never automatically retried.
  Future<ProjectAgentAssignWorkersResult> assignProjectAgentWorkers(
    String sessionId,
    List<String> workers,
  ) async {
    if (connection.isLan) {
      throw ApiException(
        _errors['operationUnavailable']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (workers.isEmpty ||
        workers.length > projectAgentMaxWorkers ||
        workers.any((id) => id.isEmpty) ||
        workers.toSet().length != workers.length) {
      throw ApiException(
        _errors['invalidInput']!,
        statusCode: 400,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    const contract =
        AgentKibRemoteContract.remoteProjectAgentAssignmentContract;
    final assignOperation = contract['assignOperation']!;
    final assignSuccessOutcome = contract['assignSuccessOutcome']!;
    try {
      final data = await _object(
        _routes['managedProjectAgent']!,
        query: {'operation': assignOperation},
        body: {
          'operation': assignOperation,
          'sessionId': sessionId,
          'workers': workers,
        },
        mutation: true,
      );
      final result = ProjectAgentAssignWorkersResult.fromJson(data);
      if (result.controlOutcome == assignSuccessOutcome) {
        return result;
      }
      throw ApiException(
        _errors['outcomeUnknown']!,
        statusCode: 502,
        controlOutcome: _outcomes['unknown'],
      );
    } on ApiException catch (error) {
      if (error.controlOutcome != null) rethrow;
      throw ApiException(
        error.code,
        statusCode: error.statusCode,
        controlOutcome: _outcomes['unknown'],
        requestId: error.requestId,
        reason: error.reason,
      );
    } on FormatException {
      throw ApiException(
        _errors['outcomeUnknown']!,
        statusCode: 502,
        controlOutcome: _outcomes['unknown'],
      );
    }
  }

  /// Sets a Project Agent up (`designate`, with [scope]), changes its
  /// settings (`update`, with [scope]), pauses, resumes or ends it, stops one
  /// worker's turn or lets it go (`stop-worker`, `remove-worker`, with
  /// [worker], its session), or updates/clears a worker's role (`worker-role`,
  /// with [worker] and [role] or [clearRole]), in this phone's name. The
  /// computer checks this device's access for each.
  Future<ProjectAgentStatus> manageProjectAgent(
    String sessionId,
    String operation, {
    Map<String, Object?>? scope,
    String? worker,
    WorkerRoleInput? role,
    bool clearRole = false,
  }) async {
    if (connection.isLan) throw ApiException(_errors['operationUnavailable']!);
    final editingRole =
        operation ==
        AgentKibRemoteContract.remoteWorkerRoleContract['operation'];
    final body = <String, Object?>{
      'sessionId': sessionId,
      'operation': operation,
      'scope': ?scope,
      'worker': ?worker,
    };
    if (editingRole) {
      body['role'] = clearRole ? null : role?.toJson();
    }
    return ProjectAgentStatus.fromJson(
      await _object(
        _routes['managedProjectAgent']!,
        body: body,
        mutation: true,
      ),
    );
  }

  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson(
    await _object(
      agent == 'codex' ? _routes['codexQueue']! : _routes['managedQueue']!,
      query: _agentQuery(sessionId, agent),
    ),
  );
  Future<SessionGoalState> sessionGoals(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionGoalState.fromJson(
    await _object(
      agent == 'codex' ? _routes['codexGoals']! : _routes['managedGoals']!,
      query: _agentQuery(sessionId, agent),
    ),
  );
  Future<SessionResources> sessionResources(
    String sessionId, {
    String agent = 'codex',
    String? directoryId,
  }) async => SessionResources.fromJson(
    await _object(
      agent == 'codex'
          ? _routes['codexContextOptions']!
          : _routes['managedResources']!,
      query: {..._agentQuery(sessionId, agent), 'directoryId': ?directoryId},
    ),
  );
  Future<ControlResult> managedAction(
    String operation, {
    String agent = 'codex',
    String? sessionId,
    String? workspaceId,
    String? name,
    String? model,
    String? effort,
    String? permissionMode,
    String? policyId,
    String? agentPreset,
    // Devin starts a session with its first message, so the create carries it.
    String? prompt,
    int? expectedRevision,
    bool endOwnedProcess = false,
  }) {
    _agent(agent);
    if (!{'create', 'release', 'reconcile'}.contains(operation)) {
      throw ApiException(
        _errors['invalidOperation']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (_access?.device?.manage != true ||
        _access?.experimentalEnabled != true ||
        !supportsControl) {
      throw ApiException(
        _errors['permissionDenied']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (endOwnedProcess &&
        (agent != 'claude-code' ||
            operation != 'reconcile' ||
            expectedRevision == null ||
            expectedRevision < 0)) {
      throw ApiException(
        _errors['invalidOperation']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (operation == 'create' ? workspaceId == null : sessionId == null) {
      throw ApiException(
        'missing_target',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    // Devin and Antigravity start a session with its first message.
    if (operation == 'create' &&
        (agent == 'devin' || agent == 'antigravity') &&
        (prompt == null || prompt.trim().isEmpty)) {
      throw ApiException(
        _errors['missingPrompt']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final path = switch (operation) {
      'create' => _routes['managedCreate']!,
      'release' => _routes['managedRelease']!,
      _ => _routes['managedReconcile']!,
    };
    return _control(path, operation, {
      'agent': agent,
      'bootId': _access!.bootId,
      'sessionId': ?sessionId,
      'workspaceId': ?workspaceId,
      'name': ?name,
      'model': ?model,
      'effort': ?effort,
      'permissionMode': ?permissionMode,
      'policyId': ?policyId,
      'agentPreset': ?agentPreset,
      'prompt': ?prompt,
      'expectedRevision': ?expectedRevision,
      if (endOwnedProcess) 'endOwnedProcess': true,
    }, agent: agent);
  }

  static const sessionActions = {
    'resume',
    'inspect',
    'steer',
    'queue-add',
    'queue-update',
    'queue-delete',
    // Moves a queued message into the running turn; DeepSeek Harness offers it.
    'queue-steer',
    'queue-reorder',
    'queue-start',
    'queue-pause',
    'queue-resume',
    'rename',
    'archive',
    'unarchive',
    'delete',
    'fork',
    'settings',
    'goal-set',
    'goal-pause',
    'goal-resume',
    'goal-clear',
    'compact',
    'terminals-clean',
    // Turns off the automatic continue after a usage limit.
    'usage-limit-cancel',
    // Arms the automatic continue again after a stop or the desktop setting.
    'usage-limit-continue',
    'handover-terminal',
  };
  static const actionParameters = {
    'handoffConfirmed',
    'turnId',
    'name',
    'text',
    'attachmentIds',
    'resourceIds',
    'queuedSubmissionId',
    'queuedSubmissionIds',
    'model',
    'effort',
    'mode',
    'policyId',
    'serviceTierId',
    'restoreDefaults',
    'objective',
    'intent',
    'tokenBudget',
    'permissionMode',
    'historyReferences',
  };
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    _agent(agent);
    if (!sessionActions.contains(action) ||
        parameters.keys.any((key) => !actionParameters.contains(key))) {
      throw ApiException(
        _errors['invalidOperation']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (action == 'inspect' && agent != 'codex') {
      final inspection = await managedInspect(context.sessionId, agent: agent);
      return ControlResult.fromJson({'context': inspection.json});
    }
    _guard(
      context,
      permission: action == 'handover-terminal'
          ? _deviceCapabilities['advancedControl']!
          : null,
      allowManagedClaudeSteerProgress:
          action == 'steer' &&
          agent == 'claude-code' &&
          parameters['turnId'] == context.turnId,
    );
    if (action == 'handover-terminal') {
      _guard(context, permission: _deviceCapabilities['send']!);
      final live = _live[context.sessionId];
      if (agent != 'claude-code' ||
          parameters.length != 1 ||
          parameters['handoffConfirmed'] != true ||
          live?.remoteTerminalHandoverAvailable != true ||
          live?.turnId != context.turnId) {
        throw ApiException(
          _errors['operationUnavailable']!,
          controlOutcome: _outcomes['notDispatched'],
        );
      }
    }
    if (agent == 'codex' &&
        ({'queue-pause', 'queue-resume'}.contains(action) ||
            parameters.containsKey('effort') && parameters['effort'] == null)) {
      throw ApiException(
        _errors['operationUnavailable']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final legacy = AgentKibRemoteContract.remoteLegacyCodex;
    final usesCodexAlias =
        agent == 'codex' &&
        (legacy['postOperations'] as List<String>).contains(action);
    final path = usesCodexAlias
        ? '${(legacy['prefix'] as String).substring(1)}$action'
        : _routes['managedAction']!;
    return _control(
      path,
      action,
      {
        ...parameters,
        ...context.toJson(),
        if (action == 'handover-terminal') 'turnId': ?context.turnId,
        if (!usesCodexAlias) 'agent': agent,
        if (!usesCodexAlias) 'operation': action,
      },
      agent: agent,
      fixedRequestId: context.requestId,
    );
  }

  Future<List<UploadedAttachment>> attachments(String sessionId) async {
    final value = await _object(
      _routes['attachments']!,
      query: {'sessionId': sessionId},
    );
    return _models(value['attachments'], UploadedAttachment.fromJson);
  }

  Future<void> deleteAttachment(
    String sessionId,
    String attachmentId, {
    required String version,
  }) async {
    await _request(
      _routes['attachmentsDelete']!,
      body: {
        'sessionId': sessionId,
        'attachmentId': attachmentId,
        'version': version,
      },
    );
  }

  Future<UploadedAttachment> uploadAttachment(
    String sessionId, {
    required String name,
    required String mime,
    List<int>? bytes,
    Stream<List<int>>? stream,
    int? length,
    void Function(int sent, int total)? onProgress,
    CancellationToken? cancellation,
  }) async {
    _ensureOpen();
    await _restore();
    _ensureOpen();
    if (cancellation?.isCancelled == true) {
      throw ApiException(
        'request_cancelled',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final generation = _identityGeneration;
    if ((bytes == null) == (stream == null)) {
      throw ArgumentError('Provide bytes or stream');
    }
    final total = bytes?.length ?? length;
    if (total == null || total < 0 || total > 100 * 1024 * 1024) {
      throw ApiException(
        'invalid_attachment_size',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (connection.isLan ||
        _access?.device?.attachments != true ||
        !supportsControl) {
      throw ApiException(
        _errors['attachmentsUnavailable']!,
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    if (!_routeReadyForControl(sessionId)) {
      throw ApiException(
        'control_not_ready',
        controlOutcome: _outcomes['notDispatched'],
      );
    }
    final uri = connection.endpoint(_routes['attachments']!, {
      'sessionId': sessionId,
      'name': name,
      'mime': mime,
    });
    final abort = CancellationToken();
    final abortSignal = Future.any([
      abort.whenCancelled,
      _closedToken.whenCancelled,
      if (cancellation != null) cancellation.whenCancelled,
    ]);
    final request =
        http.AbortableStreamedRequest('POST', uri, abortTrigger: abortSignal)
          ..followRedirects = false
          ..contentLength = total
          ..headers.addAll(_headers(uri, body: true));
    request.headers['Content-Type'] = 'application/octet-stream';
    final routeEpoch = _routeEpoch;
    try {
      return await (() async {
        _checkHostBackoff(writes: true);
        final responseFuture = _http.send(request);
        // Attach a handler immediately so a header failure cannot become an
        // uncaught error while the producer is still yielding file chunks.
        final responseResult = responseFuture.then<Object>(
          (v) => v,
          onError: (Object error) {
            abort.cancel();
            return error;
          },
        );
        var sent = 0;
        final source = StreamIterator(stream ?? Stream.value(bytes!));
        try {
          while (await Future.any([
            source.moveNext(),
            abortSignal.then<bool>(
              (_) => throw const ApiException('request_cancelled'),
            ),
          ])) {
            final chunk = source.current;
            if (_closed || cancellation?.isCancelled == true) {
              throw const ApiException('request_cancelled');
            }
            sent += chunk.length;
            if (sent > total) {
              throw const ApiException('attachment_length_mismatch');
            }
            request.sink.add(chunk);
            onProgress?.call(sent, total);
          }
          if (sent != total) {
            throw const ApiException('attachment_length_mismatch');
          }
          await request.sink.close();
        } catch (_) {
          abort.cancel();
          rethrow;
        } finally {
          await source.cancel();
        }
        final response = await responseResult;
        if (response is! http.StreamedResponse) {
          throw ApiException(_errors['uploadFailed']!);
        }
        return UploadedAttachment.fromJson(
          jsonObject(
            await _decode(
              response,
              uri,
              generation: generation,
              isCancelled: () =>
                  abort.isCancelled || cancellation?.isCancelled == true,
            ),
          ),
        );
      })().timeout(
        uploadTimeout,
        onTimeout: () {
          abort.cancel();
          if (cancellation?.isCancelled != true) {
            _transportFailed(
              routeEpoch: routeEpoch,
              category: ConnectionRouteFailureCategory.timeout,
            );
          }
          throw const ApiException('upload_timeout');
        },
      );
    } on ApiException {
      rethrow;
    } catch (_) {
      throw ApiException(_errors['uploadFailed']!);
    }
  }

  Future<List<WorkspaceSummary>> fileWorkspaces() async => _models(
    (await _object(_routes['filesWorkspaces']!))['workspaces'],
    WorkspaceSummary.fromJson,
  );
  Future<ArtifactListing> listFiles(
    String workspaceId, {
    String? directoryId,
  }) async => ArtifactListing.fromJson(
    await _object(
      _routes['filesList']!,
      query: {'workspaceId': workspaceId, 'directoryId': ?directoryId},
    ),
  );
  Future<ArtifactPage> artifacts(
    String workspaceId,
    String sessionId, {
    String? cursor,
  }) async => ArtifactPage.fromJson(
    await _object(
      _routes['artifacts']!,
      query: {
        'workspaceId': workspaceId,
        'sessionId': sessionId,
        'cursor': ?cursor,
      },
    ),
  );

  /// The file a conversation's reply refers to, such as `src/app.py:12` or
  /// `/Users/me/app/report.pdf`, as the computer finds it: relative paths
  /// from the conversation's folder, then the workspace's. Null when the
  /// computer has no file there that it lets this device read. Computers
  /// from before this request answer 404 `not_found`.
  Future<ArtifactEntry?> resolveArtifact(
    String workspaceId,
    String sessionId,
    String reference,
  ) async {
    final value = await _object(
      _routes['artifactsResolve']!,
      query: {
        'workspaceId': workspaceId,
        'sessionId': sessionId,
        'reference': reference,
      },
    );
    final artifact = value['artifact'];
    return artifact == null
        ? null
        : ArtifactEntry.fromJson(jsonObject(artifact));
  }

  Future<String> fileText(
    String workspaceId,
    String artifactId,
    String revision, {
    CancellationToken? cancellation,
  }) async {
    final value = await _object(
      _routes['filesText']!,
      query: {
        'workspaceId': workspaceId,
        'artifactId': artifactId,
        'revision': revision,
      },
      cancellation: cancellation,
    );
    return value['text'] as String? ?? '';
  }

  Future<ArtifactTicket> artifactTicket(
    String workspaceId,
    String artifactId, {
    bool download = false,
    String? expectedRevision,
  }) async {
    final ticket = ArtifactTicket.fromJson(
      await _object(
        _routes['artifactTickets']!,
        body: {
          'workspaceId': workspaceId,
          'artifactId': artifactId,
          if (download) 'download': true,
          'expectedRevision': ?expectedRevision,
        },
      ),
    );
    if (ticket.url.scheme != 'https' || ticket.url.userInfo.isNotEmpty) {
      throw const ApiException('invalid_preview_url');
    }
    return ticket;
  }

  Future<GitDiff?> diff(
    String workspaceId, {
    String kind = 'worktree',
    String? oid,
    String? path,
    bool includeContext = false,
  }) async {
    if (!{'worktree', 'staged', 'commit'}.contains(kind)) {
      throw ApiException(_errors['invalidDiffKind']!);
    }
    if (kind == 'commit' &&
        (oid == null || !RegExp(r'^[a-fA-F0-9]{40,64}$').hasMatch(oid))) {
      throw const ApiException('invalid_commit');
    }
    final value = await _request(
      _routes['diff']!,
      query: {
        'workspaceId': workspaceId,
        'kind': kind,
        'oid': ?oid,
        'path': ?path,
        if (includeContext) 'context': '1',
      },
    );
    return value == null ? null : GitDiff.fromJson(jsonObject(value));
  }

  Future<HistorySearchResult> historySearch(
    HistorySearchQuery query, {
    CancellationToken? cancellation,
  }) async => HistorySearchResult.fromJson(
    await _object(
      _routes['historySearch']!,
      body: query.toJson(),
      mutation: false,
      cancellation: cancellation,
    ),
  );
  Future<HistoryLocatedRecord> historyLocate(
    HistoryLocation location, {
    CancellationToken? cancellation,
  }) async => HistoryLocatedRecord.fromJson(
    await _object(
      _routes['historyLocate']!,
      body: location.toJson(),
      mutation: false,
      cancellation: cancellation,
    ),
  );
  Future<HistoryReferencesResult> historyReferences(
    List<HistoryReference> references,
  ) async {
    if (references.length > 5) throw const ApiException('too_many_references');
    return HistoryReferencesResult.fromJson(
      await _object(
        _routes['historyReferences']!,
        body: {'references': references.map((v) => v.toJson()).toList()},
        mutation: false,
      ),
    );
  }

  Future<HistorySearchStatus> historyStatus() async =>
      HistorySearchStatus.fromJson(await _object(_routes['historyStatus']!));
  Future<HistorySearchStatus> historyConfigure(bool enabled) async =>
      HistorySearchStatus.fromJson(
        await _object(_routes['historyConfigure']!, body: {'enabled': enabled}),
      );
  Future<HistorySearchStatus> historyClear() async =>
      HistorySearchStatus.fromJson(
        await _object(_routes['historyClear']!, body: {}),
      );
  Future<HistorySearchStatus> historyRebuild() async =>
      HistorySearchStatus.fromJson(
        await _object(_routes['historyRebuild']!, body: {}),
      );
  static List<T> _models<T>(Object? value, T Function(JsonMap) parse) {
    if (value is! List) throw const FormatException('Expected a list');
    return List.unmodifiable(value.map((v) => parse(jsonObject(v))));
  }

  /// One subscription per selected session, plus optionally sessionId="" for
  /// catalog/control invalidations. Cancel on background and recreate on resume.
  Stream<ConversationUpdate> watchSession(String sessionId) =>
      _watchSession(sessionId, activityPatches: false);

  /// Opts the global stream into the existing v2 catalog projection.
  /// Hosts without patches continue sending ordinary invalidations.
  Stream<ConversationUpdate> watchCatalogPatches() =>
      _watchSession('', activityPatches: true);

  Map<String, String> _catalogStreamQuery(_SessionWatcher watcher) {
    if (watcher.sessionId.isNotEmpty) return const {};
    if (watcher.activityPatches) return const {'catalogPatch': '2'};
    return _supportsTaskSummary ? const {'taskSummary': '1'} : const {};
  }

  Stream<ConversationUpdate> _watchSession(
    String sessionId, {
    required bool activityPatches,
  }) {
    _ensureOpen();
    final watcher = _SessionWatcher(this, sessionId, activityPatches);
    _watchers.add(watcher);
    // An update can remain queued while the listener is paused. A payload
    // authorized for an old device, reader scope or route cannot be delivered
    // to the home screen after the client has switched to a new one.
    return watcher.controller.stream
        .where(
          (frame) =>
              frame.taskSummaryScope == null ||
              (activityPatches || _supportsTaskSummary) &&
                  frame.taskSummaryScope == _taskSummaryStreamScope,
        )
        .map((frame) => frame.update);
  }

  /// Join an accepted HTTP window to the active stream's settled identities.
  /// The caller supplies the stream state under which it accepted the page.
  void rememberSessionHistoryBlocks(
    ConversationState source,
    List<ConversationItem> rows, {
    Map<String, String>? latestScopes,
    String? blockSourceScope,
  }) {
    if (_closed || _access?.approved != true || source.epoch == null) return;
    for (final watcher in _watchers) {
      final current = watcher.state;
      if (watcher.sessionId == source.sessionId &&
          current.runtimeBootId == source.runtimeBootId &&
          current.epoch == source.epoch &&
          current.historyCacheEpoch == source.historyCacheEpoch &&
          current.resyncRequired == null) {
        watcher.state = current.rememberNativeBlocks(
          rows,
          latestScopes: current.subscriptionId == source.subscriptionId
              ? latestScopes
              : null,
          blockSourceScope: current.subscriptionId == source.subscriptionId
              ? blockSourceScope
              : null,
        );
      }
    }
  }

  Future<void> _runWatcher(_SessionWatcher watcher) async {
    var consecutiveResync = 0;
    var shortFailures = 0;
    while (!watcher.stopped && !_closed) {
      if (_routed != null && !_foreground) {
        await Future.any([
          _foregroundSignal.future,
          watcher.stopToken.whenCancelled,
          _closedToken.whenCancelled,
        ]);
        continue;
      }
      if (_streamPreparationFor(watcher) case final preparation?) {
        await Future.any([
          preparation,
          watcher.stopToken.whenCancelled,
          _closedToken.whenCancelled,
        ]);
        continue;
      }
      final opening = _takePreparedStream(watcher);
      final remaining = opening == null ? _streamStartWait() : Duration.zero;
      if (remaining > Duration.zero) {
        // Timer granularity is one millisecond. Round up the final fraction
        // so the shared deadline does not cause an immediate retry loop.
        final wait = Duration(
          milliseconds: (remaining.inMicroseconds + 999) ~/ 1000,
        );
        await _sleep(wait, [
          watcher.stopToken.whenCancelled,
          _closedToken.whenCancelled,
        ]);
        continue;
      }
      // A route change's wake-up applies to the abandoned attempt, not to the
      // new one. Even a late response skipped with `continue` consumes it.
      watcher.immediateReconnect = false;
      final token = opening?.token ?? CancellationToken();
      final streamLifetime = Stopwatch()..start();
      watcher.connectionToken = token;
      StreamIterator<String>? chunks;
      var attempt = opening?.attempt;
      watcher.attempt = attempt;
      Timer? handshakeTimer;
      String? disconnectReason;
      int? httpStatus;
      var sawBytes = false, sawFrame = false, wasReady = false;
      // A refusal carries either the host-wide deadline or a stream-slot wait.
      Duration? refusalDelay;
      StreamDisconnectPhase bodyPhase(StreamDisconnectPhase afterReady) =>
          wasReady
          ? afterReady
          : !sawBytes
          ? StreamDisconnectPhase.firstBytes
          : !sawFrame
          ? StreamDisconnectPhase.firstFrame
          : StreamDisconnectPhase.readiness;
      Duration retryDelay() => watcher.immediateReconnect
          ? Duration.zero
          : refusalDelay ??
                reconnectDelay *
                    (1 << (shortFailures == 0 ? 0 : shortFailures - 1));
      void disconnect(
        String reason,
        StreamDisconnectPhase phase, {
        ConnectionRouteFailureCategory? category,
        bool terminal = false,
      }) {
        if (!terminal && !watcher.immediateReconnect && refusalDelay == null) {
          // A ready frame followed by an immediate drop does not prove the
          // stream recovered. Reset only after a full heartbeat interval.
          shortFailures =
              wasReady && streamLifetime.elapsed >= const Duration(seconds: 15)
              ? 0
              : min(shortFailures + 1, 4);
        }
        final retryDelayMs = terminal ? null : retryDelay().inMilliseconds;
        attempt?.finish(
          StreamAttemptState.failed,
          phase: phase,
          reason: reason,
          retryDelayMs: retryDelayMs,
        );
        watcher.disconnect(
          StreamDisconnectDetails(
            reason: reason,
            phase: phase,
            wasReady: wasReady,
            httpStatus: httpStatus,
            retryDelayMs: retryDelayMs,
            transportCategory: category,
          ),
        );
      }

      unawaited(
        token.whenCancelled.then((_) {
          handshakeTimer?.cancel();
          if (disconnectReason == null) attempt?.cancel();
          return chunks?.cancel();
        }),
      );
      try {
        if (_access?.approved != true || !supportsControl) {
          opening?.discard();
          throw const ApiException('control_not_ready');
        }
        final query = {
          'protocolVersion': _protocolVersion.toString(),
          if (watcher.sessionId.isNotEmpty) 'sessionId': watcher.sessionId,
          ..._catalogStreamQuery(watcher),
          if (watcher.state.cursor != null &&
              watcher.state.resyncRequired == null)
            'afterCursor': watcher.state.cursor!,
        };
        final uri =
            opening?.uri ?? connection.endpoint(_routes['stream']!, query);
        final request =
            http.AbortableRequest(
                'GET',
                uri,
                abortTrigger: Future.any([
                  token.whenCancelled,
                  watcher.stopToken.whenCancelled,
                  _closedToken.whenCancelled,
                ]),
              )
              ..followRedirects = false
              ..headers.addAll(_headers(uri));
        request.headers['Accept'] = 'text/event-stream';
        final routeEpoch = _routeEpoch;
        final generation = _identityGeneration;
        final taskSummaryScope = watcher.sessionId.isEmpty
            ? _taskSummaryStreamScope
            : null;
        bool endForTimeout(String reason) {
          if (token.isCancelled || watcher.stopped || _closed) return false;
          disconnectReason = reason;
          token.cancel();
          if (!_publicOfficialRelay) {
            _transportFailed(
              routeEpoch: routeEpoch,
              category: ConnectionRouteFailureCategory.timeout,
            );
          }
          return true;
        }

        if (opening == null) {
          _reserveStreamStart();
          attempt = _startStreamAttempt(watcher.sessionId, transportRoute);
          watcher.attempt = attempt;
        }
        final response =
            opening?.response ??
            await _http
                .send(request)
                .timeout(
                  requestTimeout,
                  onTimeout: () {
                    if (!endForTimeout('stream_connect_timeout')) {
                      throw const ApiException('request_cancelled');
                    }
                    throw TimeoutException('stream_connect_timeout');
                  },
                );
        if (watcher.stopped || _closed || token.isCancelled) {
          if (response.statusCode == 429) {
            _noteHostBackoff(
              response.headers['retry-after'],
              streamSlots: false,
            );
          }
          await response.stream.listen(null).cancel();
          continue;
        }
        final status = response.statusCode;
        if (status >= 100 && status <= 599) httpStatus = status;
        attempt?.receivedHeaders(status);
        if (response.statusCode == 401) {
          final code = await _refusalCode(response);
          if (watcher.stopped ||
              _closed ||
              token.isCancelled ||
              generation != _identityGeneration) {
            continue;
          }
          if (code == _errors['accountLoginRequired']!) {
            attempt?.finish(
              StreamAttemptState.failed,
              reason: 'stream_authentication_unavailable',
            );
            _requireAccountLogin();
            continue;
          }
          if (code == _errors['accessEnded']!) {
            attempt?.finish(
              StreamAttemptState.failed,
              reason: 'stream_authentication_unavailable',
            );
            await _endAccess();
            return;
          }
          throw const ApiException(
            'stream_authentication_unavailable',
            statusCode: 401,
          );
        }
        if (response.statusCode == 403) {
          final code = await _refusalCode(response);
          if (watcher.stopped ||
              _closed ||
              token.isCancelled ||
              generation != _identityGeneration) {
            continue;
          }
          if (code == _errors['accessEnded']!) {
            attempt?.finish(
              StreamAttemptState.failed,
              reason: 'stream_permission_unavailable',
            );
            await _endAccess();
            return;
          }
          throw const ApiException(
            'stream_permission_unavailable',
            statusCode: 403,
          );
        }
        if (response.statusCode == 429) {
          // 立刻重连只会再被拒。宿主有两种 429：流名额已满（stream_limit，含
          // 半开旧连接仍占着名额），以及这台设备每分钟的请求额度用完
          // （rate_limited）。两种都退避，诊断里分开记。
          final retryAfter = response.headers['retry-after'];
          final code = await _refusalCode(response);
          final streamSlots = code == _errors['streamLimit']!;
          refusalDelay = _noteHostBackoff(retryAfter, streamSlots: streamSlots);
          throw ApiException(
            streamSlots ? _errors['streamLimit']! : 'stream_rate_limited',
            statusCode: 429,
          );
        }
        if (response.statusCode != 200 ||
            !(response.headers['content-type'] ?? '').contains(
              'text/event-stream',
            )) {
          await response.stream.listen(null).cancel();
          throw ApiException(_errors['streamUnavailable']!);
        }
        _hostBackoff._streamRefusals = 0;
        watcher.state = watcher.state.copyWith(ready: false);
        watcher.emit(const HostEvent(type: 'connected'));
        final frames = <SseFrame>[];
        final parser = SseParser(frames.add);
        attempt?.phase = StreamDisconnectPhase.firstBytes;
        handshakeTimer = Timer(streamFirstBytesTimeout, () {
          endForTimeout('stream_first_bytes_timeout');
        });
        chunks = StreamIterator(
          response.stream
              .where((bytes) => bytes.isNotEmpty)
              .map((bytes) {
                if (!sawBytes) {
                  sawBytes = true;
                  attempt?.phase = StreamDisconnectPhase.firstFrame;
                  handshakeTimer?.cancel();
                  handshakeTimer = Timer(streamReadinessTimeout, () {
                    endForTimeout('stream_readiness_timeout');
                  });
                }
                return bytes;
              })
              .timeout(
                streamIdleTimeout,
                onTimeout: (sink) {
                  if (wasReady && endForTimeout('stream_idle_timeout')) {
                    sink.addError(TimeoutException('stream_idle_timeout'));
                    sink.close();
                  }
                },
              )
              .transform(utf8.decoder),
        );
        while (await chunks.moveNext()) {
          if (watcher.stopped || _closed || token.isCancelled) break;
          parser.add(chunks.current);
          for (final frame in frames) {
            if (watcher.stopped || _closed || token.isCancelled) break;
            sawFrame = true;
            if (!wasReady) attempt?.phase = StreamDisconnectPhase.readiness;
            final data = frame.data.isEmpty
                ? const <String, Object?>{}
                : jsonObject(jsonDecode(frame.data));
            final event = HostEvent(
              type: frame.event,
              data: data,
              cursor: frame.id,
            );
            if (event.type == 'access-ended') {
              await _endAccess();
              return;
            }
            if (event.type == 'access-changed') {
              await access();
              if (_access?.approved != true) return;
              if (token.isCancelled) break;
            }
            if (event.type == 'unavailable') {
              watcher.state = watcher.state.copyWith(ready: false);
              watcher.emit(event, connected: false);
              continue;
            }
            if (event.type == 'session-event') {
              final previousLive = watcher.state.live;
              final next = reduceSessionEvent(
                watcher.state,
                event.sessionEvent!,
              );
              watcher.state = next;
              if (next.resyncRequired != null) {
                watcher.emit(event, connected: false);
                token.cancel();
                if (++consecutiveResync >= 3) {
                  throw const ApiException('stream_recovery_failed');
                }
                throw const _Resync();
              }
              if (next.live != null && !identical(next.live, previousLive)) {
                _publishLive(watcher.sessionId, next.live!);
              }
            } else if (event.type == 'session-ready') {
              final cursor = data['cursor'];
              if (cursor is String &&
                  watcher.state.cursor == cursor &&
                  watcher.state.resyncRequired == null) {
                watcher.state = watcher.state.copyWith(ready: true);
                consecutiveResync = 0;
              }
              wasReady =
                  wasReady || watcher.state.ready || watcher.sessionId.isEmpty;
              if (wasReady) {
                handshakeTimer?.cancel();
                attempt?.connected();
              }
            }
            watcher.emit(
              event,
              taskSummaryScope:
                  data.containsKey('catalogPatch') ||
                      data.containsKey('taskSummary') ||
                      data.containsKey(
                        _accessCapabilities['taskSummaryVersion'],
                      )
                  ? taskSummaryScope
                  : null,
            );
          }
          frames.clear();
        }
        if (!watcher.stopped &&
            !_closed &&
            (!token.isCancelled || disconnectReason != null)) {
          disconnect(
            disconnectReason ?? 'stream_closed',
            bodyPhase(
              disconnectReason == null
                  ? StreamDisconnectPhase.close
                  : StreamDisconnectPhase.idle,
            ),
            category: disconnectReason == null
                ? null
                : ConnectionRouteFailureCategory.timeout,
          );
        }
      } on _Resync {
        // The retained state rejects old epochs; no cursor is sent until a new
        // baseline replaces the rejected projection.
        final malformed = const {
          'incompatible-protocol',
          'invalid-sequence',
          'snapshot-session-mismatch',
          'invalid-invalidation',
          'invalid-event',
        }.contains(watcher.state.resyncRequired);
        disconnect(
          malformed ? 'stream_invalid_event' : 'stream_stale_state',
          StreamDisconnectPhase.validation,
          category: malformed
              ? ConnectionRouteFailureCategory.invalidResponse
              : null,
        );
      } catch (error, stack) {
        if (watcher.stopped || _closed) return;
        final code = error is ApiException ? error.code : null;
        // Route switches already emit their own event before cancelling the
        // retired request. Its later abort/EOF is not another stream failure.
        if (!token.isCancelled ||
            disconnectReason != null ||
            code == 'stream_recovery_failed') {
          final malformed = error is FormatException || error is TypeError;
          if (malformed) {
            watcher.state = watcher.state.copyWith(
              ready: false,
              resyncRequired: 'invalid-event',
            );
          }
          if (code == 'control_not_ready') {
            watcher.controller.addError(error, stack);
            watcher.stop();
            return;
          }
          if (code == 'stream_recovery_failed' ||
              malformed && ++consecutiveResync >= 3) {
            disconnect(
              'stream_recovery_failed',
              StreamDisconnectPhase.validation,
              category: malformed
                  ? ConnectionRouteFailureCategory.invalidResponse
                  : null,
              terminal: true,
            );
            watcher.controller.addError(
              const ApiException('stream_recovery_failed'),
              stack,
            );
            watcher.stop();
            return;
          }
          switch (disconnectReason ?? code) {
            case 'request_budget_paused':
              // A concurrent endpoint used the remaining budget before send.
              continue;
            case 'stream_connect_timeout':
              disconnect(
                'stream_connect_timeout',
                StreamDisconnectPhase.connect,
                category: ConnectionRouteFailureCategory.timeout,
              );
            case 'stream_first_bytes_timeout' ||
                'stream_readiness_timeout' ||
                'stream_idle_timeout':
              disconnect(
                (disconnectReason ?? code)!,
                bodyPhase(StreamDisconnectPhase.idle),
                category: ConnectionRouteFailureCategory.timeout,
              );
            case 'stream_authentication_unavailable' ||
                'stream_permission_unavailable':
              disconnect(
                code!,
                StreamDisconnectPhase.headers,
                category: ConnectionRouteFailureCategory.authorization,
              );
            case final reason
                when reason == _errors['streamLimit'] ||
                    reason == 'stream_rate_limited':
              disconnect(code!, StreamDisconnectPhase.headers);
            case final reason when reason == _errors['streamUnavailable']:
              disconnect(
                _errors['streamUnavailable']!,
                StreamDisconnectPhase.headers,
                category: httpStatus == 200
                    ? ConnectionRouteFailureCategory.invalidResponse
                    : null,
              );
            default:
              disconnect(
                malformed ? 'stream_invalid_event' : 'stream_connection_failed',
                malformed
                    ? StreamDisconnectPhase.validation
                    : httpStatus == null
                    ? StreamDisconnectPhase.connect
                    : bodyPhase(StreamDisconnectPhase.read),
                category: malformed
                    ? ConnectionRouteFailureCategory.invalidResponse
                    : ConnectionRouteFailureCategory.fromError(error),
              );
          }
        }
      } finally {
        handshakeTimer?.cancel();
        if (identical(watcher.attempt, attempt)) watcher.attempt = null;
        attempt?.cancel();
        token.cancel();
        await chunks?.cancel();
      }
      if (!watcher.stopped && !_closed && !watcher.immediateReconnect) {
        await _sleep(retryDelay(), [
          watcher.reconnectSignal.whenCancelled,
          watcher.stopToken.whenCancelled,
          _closedToken.whenCancelled,
        ]);
      }
    }
  }

  /// 拒绝响应体里的 error 字段，最多读 4KB。零碎的字节不能延长读取期限。
  Future<String?> _refusalCode(
    http.StreamedResponse response, {
    Duration? timeout,
  }) async {
    final chunks = StreamIterator(response.stream);
    try {
      return await (() async {
        final bytes = <int>[];
        while (await chunks.moveNext()) {
          final chunk = chunks.current;
          if (bytes.length + chunk.length > 4096) return null;
          bytes.addAll(chunk);
        }
        final value = jsonDecode(utf8.decode(bytes));
        final code = value is Map ? value['code'] ?? value['error'] : null;
        return code is String ? code : null;
      })().timeout(timeout ?? requestTimeout);
    } catch (_) {
      return null;
    } finally {
      await chunks.cancel();
    }
  }

  void _checkHostBackoff({bool writes = false}) {
    if (_hostBackoff.remaining == Duration.zero) return;
    throw ApiException(
      'request_budget_paused',
      controlOutcome: writes ? _outcomes['notDispatched'] : null,
    );
  }

  static bool _isBudgetWait(Object error) =>
      error is ApiException &&
      (error.statusCode == 429 || error.code == 'request_budget_paused');

  Duration _streamStartWait({int count = 1}) {
    final host = _hostBackoff.remaining;
    final stream = _hostBackoff._waitForStart(
      _hostBackoff._streamStarts,
      count: count,
    );
    return host > stream ? host : stream;
  }

  void _reserveStreamStart() {
    _checkHostBackoff();
    if (_hostBackoff._waitForStart(_hostBackoff._streamStarts) >
        Duration.zero) {
      throw const ApiException('request_budget_paused');
    }
    _hostBackoff._streamStarts.addLast(_hostBackoff._clock.elapsed);
  }

  void _reserveProbeStart() {
    _checkHostBackoff();
    if (_hostBackoff._waitForStart(_hostBackoff._probeStarts) > Duration.zero) {
      throw const ApiException('request_budget_paused');
    }
    _hostBackoff._probeStarts.addLast(_hostBackoff._clock.elapsed);
  }

  Duration _noteHostBackoff(String? retryAfter, {required bool streamSlots}) {
    final requested = _retryAfter(retryAfter);
    final delay = streamSlots
        ? _streamLimitDelay(++_hostBackoff._streamRefusals, requested)
        : (requested == null
              ? hostRateLimitDelay
              : requested == Duration.zero
              ? reconnectDelay
              : requested);
    _hostBackoff._pause(delay);
    _wakeRouteWork();
    return delay;
  }

  /// 被 429 拒绝后的等待，规则见 [streamLimitDelay]。
  Duration _streamLimitDelay(int refusals, Duration? requested) {
    if (requested != null) {
      if (requested > streamRetryAfterMaxDelay) return streamRetryAfterMaxDelay;
      return requested < reconnectDelay ? reconnectDelay : requested;
    }
    final doubled = streamLimitDelay * (1 << min(refusals - 1, 20));
    final base = doubled > streamLimitMaxDelay ? streamLimitMaxDelay : doubled;
    return base + base * (_random() / 4);
  }

  Duration? _startupAccessRetryDelay(int retries, String? retryAfter) {
    if (retries >= 2) return null;
    final fallback = Duration(milliseconds: 250 * (1 << retries));
    final requested = _retryAfter(retryAfter);
    // A longer server delay cannot fit the short startup retry budget.
    if (requested != null && requested > const Duration(seconds: 2)) {
      return null;
    }
    return requested != null && requested > fallback ? requested : fallback;
  }

  /// Retry-After 可以是秒数，也可以是 HTTP 日期；无法解析时按没有处理。
  Duration? _retryAfter(String? value) {
    if (value == null) return null;
    final text = value.trim();
    final seconds = int.tryParse(text);
    if (seconds != null) {
      return seconds < 0 ? null : Duration(seconds: min(seconds, 86400));
    }
    try {
      final delay = HttpDate.parse(text).difference(_now());
      return delay.isNegative ? Duration.zero : delay;
    } catch (_) {
      return null;
    }
  }

  /// 等待 [delay]，[wake] 中任一完成就提前结束；计时器随之取消，停掉或关闭的
  /// 订阅不会留下长达数十秒的定时器。
  static Future<void> _sleep(Duration delay, List<Future<void>> wake) {
    final done = Completer<void>();
    late final Timer timer;
    void finish() {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    }

    timer = Timer(delay, finish);
    for (final signal in wake) {
      unawaited(signal.then((_) => finish()));
    }
    return done.future;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _cancelRouteWork();
    _cancelProbes();
    unawaited(_routeChanges.close());
    unawaited(_routeFailures.close());
    _identityGeneration++;
    _closedToken.cancel();
    for (final watcher in _watchers.toList()) {
      watcher.stop();
    }
    for (final attempt in _openStreamAttempts.toList()) {
      attempt.cancel();
    }
    unawaited(_streamAttempts.close());
    _live.clear();
    _livePublications.clear();
    _liveReadsIssued.clear();
    _liveReadsApplied.clear();
    for (final preview in _publicPreviews.toList()) {
      preview.close();
    }
    _http.close();
  }

  /// Close before handing the same persistent stores to a replacement client.
  /// Already started OS storage writes cannot be cancelled; this fence lets the
  /// successor read only after the previous instance has finished publishing.
  Future<void> closeAndWait() async {
    close();
    while (true) {
      final credentials = _credentialMutation, pending = _pendingMutation;
      await Future.wait([credentials, pending]);
      // A completed pending reservation may enqueue its not-dispatched cleanup.
      await Future<void>.value();
      if (identical(credentials, _credentialMutation) &&
          identical(pending, _pendingMutation)) {
        return;
      }
    }
  }
}

class _RouteWork {
  _RouteWork(this.epoch, this.generation);

  final int epoch, generation;
  Duration? refreshAt;
  _RouteVerification? verification;
  _RouteRecovery? recovery;
  bool candidatesPending = false, candidatesWaitForStreams = false;
  Future<void>? candidates;
  Completer<void>? candidateWaiter;
}

class _RouteVerification {
  _RouteVerification(this.at);

  Duration at;
  bool confirming = false, pending = true;
  Future<void>? operation;
}

class _RouteRecovery {
  _RouteRecovery({this.forceOld = true});

  bool forceOld;
  bool pending = true, scanOnStart = true, waitForStreams = false;
  bool waitForHandoverSlot = false;
  Future<void>? operation;
}

class _Resync implements Exception {
  const _Resync();
}

class _StreamAttempt {
  _StreamAttempt(this._client, this.id, this.sessionId, this.route);

  final AgentKibClient _client;
  final int id;
  final String sessionId;
  final ConnectionRouteState route;
  final _elapsed = Stopwatch()..start();
  StreamDisconnectPhase phase = StreamDisconnectPhase.connect;
  int? httpStatus;
  bool _connected = false, _finished = false;

  void receivedHeaders(int status) {
    phase = StreamDisconnectPhase.headers;
    if (status >= 100 && status <= 599) httpStatus = status;
  }

  void connected() {
    if (_connected || _finished) return;
    _connected = true;
    emit(StreamAttemptState.connected, phase: StreamDisconnectPhase.readiness);
    phase = StreamDisconnectPhase.idle;
  }

  void cancel() =>
      finish(StreamAttemptState.cancelled, reason: 'request_cancelled');

  void finish(
    StreamAttemptState state, {
    StreamDisconnectPhase? phase,
    String? reason,
    int? retryDelayMs,
  }) {
    if (_finished) return;
    _finished = true;
    emit(state, phase: phase, reason: reason, retryDelayMs: retryDelayMs);
    _client._openStreamAttempts.remove(this);
  }

  void emit(
    StreamAttemptState state, {
    StreamDisconnectPhase? phase,
    String? reason,
    int? retryDelayMs,
  }) {
    if (_client._streamAttempts.isClosed) return;
    _client._streamAttempts.add(
      StreamAttemptDetails(
        sessionId: sessionId,
        attemptId: id,
        route: route,
        phase: phase ?? this.phase,
        state: state,
        elapsedMs: _elapsed.elapsedMilliseconds,
        httpStatus: httpStatus,
        reason: reason,
        retryDelayMs: retryDelayMs,
      ),
    );
  }
}

class _PreparedSessionStream {
  const _PreparedSessionStream(
    this.response,
    this.token,
    this.uri,
    this.baseline,
    this._cancelBuffer,
    this.attempt,
  );
  final http.StreamedResponse response;
  final CancellationToken token;
  final Uri uri;
  final ConversationState baseline;
  final void Function() _cancelBuffer;
  final _StreamAttempt attempt;

  bool canReplace(ConversationState previous) {
    if (baseline.sessionId.isEmpty) return true;
    if (baseline.epoch == previous.epoch &&
        baseline.runtimeBootId == previous.runtimeBootId) {
      return baseline.seq >= previous.seq;
    }
    final newEpoch = jsonEncode([baseline.runtimeBootId, baseline.epoch]);
    return !previous.retiredEpochs.contains(newEpoch);
  }

  void discard() {
    attempt.cancel();
    token.cancel();
    _cancelBuffer();
  }
}

class _SseChunkSink implements Sink<String> {
  const _SseChunkSink(this.parser);
  final SseParser parser;

  @override
  void add(String data) => parser.add(data);

  @override
  void close() {}
}

typedef _TaskSummaryStreamScope = (int identity, int route, int scope);
typedef _WatcherUpdate = ({
  ConversationUpdate update,
  _TaskSummaryStreamScope? taskSummaryScope,
});

class _SessionWatcher {
  _SessionWatcher(this.client, this.sessionId, this.activityPatches)
    : state = ConversationState(sessionId: sessionId) {
    controller = StreamController<_WatcherUpdate>(
      onListen: () {
        unawaited(client._runWatcher(this));
      },
      onCancel: stop,
    );
  }
  final AgentKibClient client;
  final String sessionId;
  final bool activityPatches;
  late final StreamController<_WatcherUpdate> controller;
  ConversationState state;
  final CancellationToken stopToken = CancellationToken();
  CancellationToken? connectionToken;
  _StreamAttempt? attempt;
  CancellationToken reconnectSignal = CancellationToken();
  bool immediateReconnect = false;
  bool stopped = false;

  void disconnect(StreamDisconnectDetails details) {
    state = state.copyWith(ready: false);
    emit(HostEvent.disconnected(details), connected: false);
  }

  void emit(
    HostEvent event, {
    bool connected = true,
    _TaskSummaryStreamScope? taskSummaryScope,
  }) {
    if (!stopped && !controller.isClosed) {
      controller.add((
        update: ConversationUpdate(
          state: state,
          event: event,
          connected: connected,
        ),
        taskSummaryScope: taskSummaryScope,
      ));
    }
  }

  void stop() {
    if (stopped) return;
    stopped = true;
    attempt?.cancel();
    stopToken.cancel();
    connectionToken?.cancel();
    client._preparedStreams.remove(this)?.discard();
    client._watchers.remove(this);
    unawaited(controller.close());
  }
}
