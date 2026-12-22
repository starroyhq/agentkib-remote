import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:agentkib_client/agentkib_client.dart' show HostConnection;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../core/config.dart';
import '../core/diagnostic_revocation_facts.dart';
import '../core/secret_store.dart';
import 'relay_usage.dart';

export 'relay_usage.dart';

typedef Json = Map<String, Object?>;

class AccountException implements Exception {
  const AccountException(this.code, {this.status = 0, this.uncertain = false});
  final String code;
  final int status;
  final bool uncertain;
  @override
  String toString() => code;
}

class NativeAuthConfig {
  const NativeAuthConfig({required this.signupEnabled});
  final bool signupEnabled;
}

class _LoginVerification {
  const _LoginVerification(this.token, this.expiresAt, this.generation);
  final String token;
  final DateTime expiresAt;
  final int generation;
}

class AccountProfile {
  const AccountProfile({
    required this.id,
    required this.username,
    required this.deviceCount,
    required this.deviceLimit,
    required this.totpEnabled,
  });
  factory AccountProfile.fromJson(Json data) {
    final id = data['id'], username = data['username'];
    final count = data['deviceCount'], limit = data['deviceLimit'];
    if (id is! String ||
        id.isEmpty ||
        id.length > 128 ||
        username is! String ||
        !RegExp(r'^[a-z0-9_-]{3,32}$').hasMatch(username) ||
        count is! int ||
        count < 0 ||
        limit is! int ||
        limit < 1 ||
        limit > 1000 ||
        data['totpEnabled'] is! bool) {
      throw const AccountException('invalid_response');
    }
    return AccountProfile(
      id: id,
      username: username,
      deviceCount: count,
      deviceLimit: limit,
      totpEnabled: data['totpEnabled'] as bool,
    );
  }
  final String id, username;
  final int deviceCount, deviceLimit;
  final bool totpEnabled;
}

class AccountDevice {
  const AccountDevice({
    required this.id,
    required this.controlHost,
    required this.online,
    required this.revoked,
    this.lastSeenAt,
    this.name,
    this.renamable = false,
  });
  factory AccountDevice.fromJson(Json value) {
    final name = value['name'];
    final revoked = value['revoked'] == true;
    return AccountDevice(
      id: value['deviceId'] as String,
      controlHost: value['controlHost'] as String? ?? '',
      online: value['online'] == true,
      revoked: revoked,
      lastSeenAt: value['lastSeenAt']?.toString(),
      name:
          name is String &&
              name.trim().isNotEmpty &&
              name.runes.length <= maxNameLength
          ? name
          : null,
      // Brokers without computer names omit the key and have no rename.
      renamable: !revoked && value.containsKey('name'),
    );
  }

  /// The longest name the account service accepts, in code points.
  static const maxNameLength = 64;
  final String id, controlHost;
  final bool online, revoked;
  final String? lastSeenAt;

  /// The name the account gives this computer. Null for computers that
  /// have none, and on account services without computer names.
  final String? name;

  /// Whether the account service can rename this computer.
  final bool renamable;

  /// Compatibility label for consumers without a localization context. UI
  /// surfaces use accountDeviceName so unnamed computers stay localized.
  String get label => name ?? id;

  Uri? get connectionUri =>
      !revoked &&
          RegExp(r'^[a-f0-9]{32}$').hasMatch(id) &&
          controlHost == '$id.control.remote.agentkib.com'
      ? Uri.https(controlHost)
      : null;
}

typedef DiagnosticLoginState = ({
  int generation,
  bool signedOut,
  String? accountId,
  String? sessionId,
});

typedef DiagnosticRevocationObservation = ({
  int revokedCount,
  bool firstDirectory,
  bool needsClear,
});

enum DiagnosticLoginBoundary { retiring, acceptedLogin }

enum DiagnosticStoredLogin {
  signedOut,
  continuous,
  retired,
  unverified,
  unreadable,
}

enum DiagnosticRetirement {
  dispatch,
  beginLoginRetirement,
  resumeLogin,
  endedLogin,
  recoverEndedLogin,
}

typedef RetireAccountDiagnostics =
    Future<bool> Function(
      DiagnosticRetirement retirement, {
      Future<bool> Function()? releaseLogin,
    });

final class _StoredLoginRetirement {
  _StoredLoginRetirement({required this.needsMarker});

  bool needsMarker;
  bool following = false;
}

final class _CandidateLoginWrite {
  _CandidateLoginWrite(
    this.generation,
    this.session,
    this.previous,
    String value,
  ) : _fingerprint = sha256.convert(utf8.encode(value));

  final int generation, session;
  final String? previous;
  final Digest _fingerprint;

  bool displaced(String? value) =>
      value != null &&
      value != previous &&
      sha256.convert(utf8.encode(value)) == _fingerprint;
}

class AccountRepository extends ChangeNotifier {
  AccountRepository({
    required this.config,
    required this.store,
    http.Client? client,
    RetireAccountDiagnostics? retireDiagnostics,
    void Function(DiagnosticStoredLogin)? observeStoredLogin,
  }) : _observeStoredLogin = observeStoredLogin,
       _client = client ?? http.Client(),
       _defaultRetireDiagnostics = retireDiagnostics {
    final suffix = config.development ? '-dev' : '';
    if (![
      'agentkib-remote-ios$suffix',
      'agentkib-remote-android$suffix',
    ].contains(config.clientId)) {
      throw ArgumentError('Invalid remote authentication configuration');
    }
  }
  final AppConfig config;
  final SecretStore store;
  final http.Client _client;
  AccountProfile? profile;
  bool busy = false;
  bool uncertain = false;
  String? error;
  String? _accessToken, _refreshToken;
  bool _refreshRecovery = false;
  bool _refreshPending = false;
  String? _refreshRequestId;
  bool _restoring = false;
  bool _needsReauthentication = false;
  bool get restoring => _restoring;

  /// Older services cannot safely recover a refresh whose response was lost.
  /// Keep the last identity and pairing while asking for a new sign-in.
  bool get needsReauthentication => _needsReauthentication;
  DateTime _expiresAt = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void>? _refreshFlight;
  int? _refreshGeneration;
  Future<void> _storageTail = Future<void>.value();
  int _generation = 0;
  int _sessionGeneration = 0;
  int _diagnosticLoginGeneration = 0;
  bool _restoredLogin = false;
  bool _retiringDiagnosticLogin = false;
  bool _diagnosticCheckpointBound = false;
  bool _diagnosticCheckpointBindingBlocked = false;
  final _diagnosticBoundaries =
      StreamController<DiagnosticLoginBoundary>.broadcast(sync: true);
  final _diagnosticRevocations =
      StreamController<DiagnosticRevocationObservation?>.broadcast(sync: true);
  final _confirmedDeviceRevocations = <String>{};
  Future<bool>? Function(DiagnosticRevocationFact)? _observeDiagnosticFact;
  bool Function(String)? _isDiagnosticDeviceRetired;
  final void Function(DiagnosticStoredLogin)? _observeStoredLogin;
  int? _startupReadFailedAt;
  final RetireAccountDiagnostics? _defaultRetireDiagnostics;
  RetireAccountDiagnostics? _hostRetireDiagnostics;
  RetireAccountDiagnostics? get _retireDiagnostics =>
      _hostRetireDiagnostics ?? _defaultRetireDiagnostics;
  _StoredLoginRetirement? _storedLoginRetirement;
  bool diagnosticRevocationUnconfirmed = false;
  int _operationTicket = 0;
  int? _authenticationGeneration;
  _CandidateLoginWrite? _candidateLoginWrite;
  _LoginVerification? _loginVerification;
  bool get needsLoginVerification => _loginVerification != null;
  DateTime? get loginVerificationExpiresAt => _loginVerification?.expiresAt;
  List<AccountDevice> _devices = const [];
  bool hasDeviceDirectory = false;
  int _deviceRead = 0;
  int _deviceMutation = 0;
  RelayUsage? relayUsage;
  String? relayUsageError;
  bool relayUsageLoading = false;
  bool relayUsageSupported = true;
  int _usageRead = 0;
  List<AccountDevice> get cachedDevices => List.unmodifiable(_devices);

  AccountDevice? computerAt(String address) => profile == null
      ? null
      : _devices
            .where((device) => device.connectionUri?.origin == address)
            .firstOrNull;

  /// Binds UI dialogs and private snapshots across even same-account relogins.
  int get identityGeneration => _generation;

  /// A failed/canceled credential attempt is not an account identity change.
  /// Restoring or rotating the same saved login also retains this boundary.
  int get sessionGeneration => _sessionGeneration;

  /// Only this production relay promises a complete, cumulative directory.
  bool get supportsDiagnosticRevocationCounts =>
      _supportsDiagnosticRevocationCounts(config);

  bool get diagnosticCheckpointBound => _diagnosticCheckpointBound;

  bool get mayBindDiagnosticCheckpoint =>
      _canUpdateDiagnosticCheckpoint(_generation, bound: true);

  /// Proof already obtained by the login lifecycle. Diagnostics never looks
  /// up the session itself. An unreadable store cannot prove sign-out.
  DiagnosticLoginState get diagnosticLogin => (
    generation: _diagnosticLoginGeneration,
    signedOut:
        !_retiringDiagnosticLogin &&
        _restoredLogin &&
        profile == null &&
        _refreshToken == null &&
        _accessToken == null,
    accountId: _retiringDiagnosticLogin || uncertain ? null : profile?.id,
    sessionId: _retiringDiagnosticLogin || uncertain ? null : _session?.$2,
  );

  Stream<DiagnosticLoginBoundary> get diagnosticLoginBoundaries =>
      _diagnosticBoundaries.stream;

  /// Reports the dispatch of a user-confirmed device revocation.
  Stream<DiagnosticRevocationObservation?> get diagnosticDeviceRevocations =>
      _diagnosticRevocations.stream;

  void setDiagnosticRevocationHandlers({
    Future<bool>? Function(DiagnosticRevocationFact)? observeFact,
    bool Function(String)? isRetired,
    RetireAccountDiagnostics? retireDiagnostics,
  }) {
    _observeDiagnosticFact = observeFact;
    _isDiagnosticDeviceRetired = isRetired;
    _hostRetireDiagnostics = retireDiagnostics;
    if (retireDiagnostics != null && _defaultRetireDiagnostics == null) {
      _resumeStoredLoginRetirement();
    }
  }

  void _resetDeviceRevocations() {
    _confirmedDeviceRevocations.clear();
    diagnosticRevocationUnconfirmed = false;
  }

  bool isDiagnosticOriginRetired(Uri origin) {
    if (_retiringDiagnosticLogin) return true;
    if (!HostConnection.isOfficialRelayOrigin(origin)) return false;
    final id = origin.host.split('.').first;
    return _isDiagnosticDeviceRetired?.call(id) ??
        _confirmedDeviceRevocations.contains(id);
  }

  bool isDeviceRevocationConfirmed(String id) =>
      _confirmedDeviceRevocations.contains(id);

  void _advanceDiagnosticLogin(DiagnosticLoginBoundary boundary) {
    if (_disposed) return;
    ++_diagnosticLoginGeneration;
    _diagnosticBoundaries.add(boundary);
  }

  void _retireDiagnosticLogin() {
    if (_retiringDiagnosticLogin) return;
    _retiringDiagnosticLogin = true;
    unawaited(
      _retireDiagnostics?.call(DiagnosticRetirement.beginLoginRetirement),
    );
    _advanceDiagnosticLogin(DiagnosticLoginBoundary.retiring);
  }

  void _resumeDiagnosticLogin() {
    if (!_retiringDiagnosticLogin) return;
    _retiringDiagnosticLogin = false;
    unawaited(_retireDiagnostics?.call(DiagnosticRetirement.resumeLogin));
  }

  /// One event each time this phone's login ends: `true` when it definitely
  /// ended (signed out here, or the account service rejected it: revoked,
  /// expired, password changed, recovery code used, account deleted),
  /// `false` for an explicitly discarded local login with an unknown outcome.
  /// A lost refresh response retains the login and does not emit an ending.
  Stream<bool> get loginEndings => _endings.stream;
  final _endings = StreamController<bool>.broadcast(sync: true);

  /// The account's ID of this login, cached for one sign-in generation.
  (int, String)? _session;
  bool _disposed = false;
  // This is only a statement about the credential that contains it. Missing
  // allows a fresh fenced baseline. False seals a known incompatible login.
  static const _diagnosticCheckpointBoundField = 'diagnosticCheckpointBound';
  // A token-free journal proves the installation signed out even if the
  // diagnostic store could not yet make that retirement durable.
  static const _retiredLoginJournal =
      '{"rotating":true,"$_diagnosticCheckpointBoundField":false}';
  String get _storageKey => _loginStorageKey(config);

  static String _loginStorageKey(AppConfig config) =>
      'account.v1.${sha256.convert(utf8.encode('${config.apiOrigin}|${config.clientId}'))}';

  // Only the official account API over normal TLS has signed off the full,
  // cumulative directory contract. A successful GET cannot opt another in.
  static bool _supportsDiagnosticRevocationCounts(AppConfig config) =>
      !config.development &&
      config.apiOrigin.origin == 'https://api.agentkib.com';

  /// Only reads local startup evidence; diagnostics never refreshes a login.
  static Future<DiagnosticStoredLogin> readDiagnosticLoginContinuity(
    SecretStore store,
    AppConfig config,
  ) async {
    try {
      return _diagnosticLoginFromJournal(
        await store.read(_loginStorageKey(config)),
        config,
      );
    } catch (_) {
      return DiagnosticStoredLogin.unreadable;
    }
  }

  static DiagnosticStoredLogin _diagnosticLoginFromJournal(
    String? saved,
    AppConfig config,
  ) {
    if (saved == null) return DiagnosticStoredLogin.signedOut;
    if (saved == _retiredLoginJournal) return DiagnosticStoredLogin.retired;
    try {
      final data = _decode(saved);
      if (_supportsDiagnosticRevocationCounts(config) &&
          data[_diagnosticCheckpointBoundField] == true &&
          _validToken(data['refreshToken']) &&
          data['account'] is Map) {
        AccountProfile.fromJson(
          Map<String, Object?>.from(data['account'] as Map),
        );
        return DiagnosticStoredLogin.continuous;
      }
    } catch (_) {
      // A successfully read, damaged journal has no continuity proof.
    }
    return DiagnosticStoredLogin.unverified;
  }

  bool _canObserveStartupLogin(int session) =>
      !_disposed &&
      session == _sessionGeneration &&
      !_retiringDiagnosticLogin &&
      profile == null &&
      _accessToken == null &&
      _refreshToken == null;

  // The account initializer and local diagnostic retry use the same lane and
  // owner acquisition. A passive diagnostics read never owns the credential.
  Future<({String? value, DiagnosticStoredLogin status})> _readStartupJournal(
    int session,
    int generation,
  ) async {
    final String? saved;
    try {
      saved = await store.read(_storageKey);
    } catch (_) {
      if (_canObserveStartupLogin(session)) {
        _startupReadFailedAt = generation;
        _observeStoredLogin?.call(DiagnosticStoredLogin.unreadable);
      }
      rethrow;
    }
    // A write whose cleanup could not be confirmed is still not a login.
    if (_candidateLoginWrite?.displaced(saved) == true) {
      return (value: saved, status: DiagnosticStoredLogin.unreadable);
    }
    final status = _diagnosticLoginFromJournal(saved, config);
    if (_canObserveStartupLogin(session)) {
      if (_startupReadFailedAt == generation) {
        _startupReadFailedAt = null;
        if (generation == _generation &&
            error == 'secure_storage_unavailable') {
          error = null;
          _changed();
        }
      }
      if (status == DiagnosticStoredLogin.signedOut) _restoredLogin = true;
      if (status == DiagnosticStoredLogin.retired) {
        _claimStoredLoginRetirement();
      }
      _observeStoredLogin?.call(status);
      if (status == DiagnosticStoredLogin.retired) {
        _resumeStoredLoginRetirement();
      }
    }
    return (value: saved, status: status);
  }

  /// Reacquires a cold-start retirement after a transient credential read.
  /// This only reads the local journal and has no path to account requests.
  Future<DiagnosticStoredLogin> retryDiagnosticLoginRead() async {
    final session = _sessionGeneration;
    final generation = _generation;
    bool ownsRead() =>
        _authenticationGeneration == null &&
        generation == _generation &&
        _canObserveStartupLogin(session);

    // A lookup queued during a candidate write could run before the failed
    // authentication enqueues cleanup. Check ownership before entering the
    // lane as well as before reading. The writer can still preflight its key
    // in the lane before it changes any credential.
    if (!ownsRead()) return DiagnosticStoredLogin.unreadable;
    try {
      return await _storage(() async {
        if (!ownsRead()) return DiagnosticStoredLogin.unreadable;
        final read = await _readStartupJournal(session, generation);
        return ownsRead() ? read.status : DiagnosticStoredLogin.unreadable;
      });
    } catch (_) {
      return DiagnosticStoredLogin.unreadable;
    }
  }

  static bool _validToken(Object? token) =>
      token is String && RegExp(r'^[A-Za-z0-9_-]{32,256}$').hasMatch(token);
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void _checkIdentity(int generation) {
    if (_disposed || generation != _generation) {
      throw const AccountException('identity_changed');
    }
  }

  // Secure storage has no compare-and-swap. Serialize writes and deletion so a
  // late rotation cannot erase credentials from a subsequent login.
  Future<T> _storage<T>(Future<T> Function() action) {
    final work = _storageTail.then((_) => action());
    _storageTail = work.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return work;
  }

  /// Call only after the accepted login's diagnostic fence is durable.
  Future<void> bindDiagnosticCheckpoint(int identityGeneration) =>
      _updateDiagnosticCheckpoint(identityGeneration, bound: true);

  Future<void> unbindDiagnosticCheckpoint(int identityGeneration) {
    if (!_canUpdateDiagnosticCheckpoint(identityGeneration, bound: false)) {
      return Future.value();
    }
    _diagnosticCheckpointBound = false;
    _diagnosticCheckpointBindingBlocked = true;
    return _updateDiagnosticCheckpoint(identityGeneration, bound: false);
  }

  bool _canUpdateDiagnosticCheckpoint(int generation, {required bool bound}) =>
      !_disposed &&
      generation == _generation &&
      profile != null &&
      supportsDiagnosticRevocationCounts &&
      (!bound ||
          !_diagnosticCheckpointBindingBlocked && !_retiringDiagnosticLogin);

  Future<void> _updateDiagnosticCheckpoint(
    int generation, {
    required bool bound,
  }) async {
    final login = _sessionGeneration;
    bool isCurrent() =>
        login == _sessionGeneration &&
        _canUpdateDiagnosticCheckpoint(generation, bound: bound);
    try {
      await _storage(() async {
        if (!isCurrent()) return;
        // Read the latest journal in the credential write lane so a refresh
        // cannot be rolled back by the diagnostic proof update.
        final saved = await store.read(_storageKey);
        if (saved == null || !isCurrent()) return;
        final data = _decode(saved);
        final account = data['account'];
        if (account is! Map ||
            account['id'] != profile?.id ||
            !_validToken(data['refreshToken'])) {
          return;
        }
        data[_diagnosticCheckpointBoundField] = bound;
        final encoded = jsonEncode(data);
        final secrets = store;
        if (secrets is PlatformSecretStore) {
          await secrets.writeDurably(_storageKey, encoded);
        } else {
          await secrets.write(_storageKey, encoded);
        }
        if (await secrets.read(_storageKey) == encoded && isCurrent()) {
          _diagnosticCheckpointBound = bound;
        }
      });
    } catch (_) {
      // Diagnostics proof is optional; the account credentials remain usable.
    }
  }

  Future<void> initialize() async {
    // An authentication already owns this key, including its failure cleanup.
    if (_authenticationGeneration != null) return;
    var generation = _generation;
    _restoring = true;
    _changed();
    try {
      final session = _sessionGeneration;
      final read = await _storage(
        () => _readStartupJournal(session, generation),
      );
      final saved = read.value;
      _checkIdentity(generation);
      if (read.status == DiagnosticStoredLogin.unreadable) {
        throw const AccountException('secure_storage_unavailable');
      }
      if (saved == null) {
        _restoredLogin = true;
        return;
      }
      if (busy) return;
      if (_refreshToken != null || _accessToken != null) {
        await refresh();
        return;
      }
      if (saved == _retiredLoginJournal) return;
      Json data;
      try {
        data = _decode(saved);
      } catch (_) {
        data = const {};
      }
      if (!_validToken(data['refreshToken'])) {
        generation++;
        await _clear();
        _checkIdentity(generation);
        throw const AccountException('authentication_required');
      }
      _restoredLogin = true;
      _refreshToken = data['refreshToken'] as String;
      _refreshRecovery = data['refreshRecovery'] == true;
      _refreshPending = data['rotating'] == true;
      final requestId = data['refreshRequestId'];
      if (_refreshPending) {
        if (_refreshRecovery &&
            requestId is String &&
            RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(requestId)) {
          _refreshRequestId = requestId;
        } else {
          _needsReauthentication = true;
        }
      }
      if (data['account'] is Map) {
        profile = AccountProfile.fromJson(
          Map<String, Object?>.from(data['account'] as Map),
        );
      }
      _diagnosticCheckpointBound =
          supportsDiagnosticRevocationCounts &&
          profile != null &&
          data[_diagnosticCheckpointBoundField] == true;
      _diagnosticCheckpointBindingBlocked =
          supportsDiagnosticRevocationCounts &&
          profile != null &&
          data.containsKey(_diagnosticCheckpointBoundField) &&
          !_diagnosticCheckpointBound;
      final expiry = data['accessExpiresAt'];
      if (_validToken(data['accessToken']) &&
          expiry is int &&
          expiry > 0 &&
          expiry <= 8640000000000000) {
        _accessToken = data['accessToken'] as String;
        _expiresAt = DateTime.fromMillisecondsSinceEpoch(expiry, isUtc: true);
      }
      // The cached identity is useful offline. Only a confirmed revocation may
      // discard it; restoring is not itself a new sign-in or an end of pairing.
      _changed();
      if (_needsReauthentication) {
        throw const AccountException('authentication_required', status: 401);
      }
      await refresh();
    } catch (e) {
      if (_disposed ||
          generation != _generation ||
          (e is AccountException && e.code == 'identity_changed')) {
        return;
      }
      error = e is AccountException ? e.code : 'secure_storage_unavailable';
      _changed();
    } finally {
      _restoring = false;
      _changed();
    }
  }

  Future<NativeAuthConfig> nativeAuthConfig() async {
    Json data;
    try {
      data = await _nativeRequest(
        'GET',
        '/v1/auth/native/config',
        queryParameters: {'clientId': config.clientId},
      );
    } on AccountException catch (error) {
      // Older services route unknown account paths through the web auth gate,
      // or a web fallback. This capability read carries no account credentials.
      if ((error.status == 403 && error.code == 'origin_denied') ||
          (error.status == 401 && error.code == 'authentication_required') ||
          (error.code == 'response_unknown' &&
              error.status >= 200 &&
              error.status < 300)) {
        throw const AccountException('native_auth_unavailable');
      }
      rethrow;
    }
    final signup = data['signup'];
    // Registration is open; services that still require a code must update.
    if (data['nativePasswordAuth'] != true ||
        signup is! Map ||
        signup['enabled'] is! bool ||
        signup['requiresCode'] != false) {
      throw const AccountException('native_auth_unavailable');
    }
    return NativeAuthConfig(signupEnabled: signup['enabled'] as bool);
  }

  Future<void> login({
    required String username,
    required String password,
    String? totp,
    String? recoveryCode,
  }) => _authenticate((generation) async {
    // Recovery codes only reset a forgotten password; they cannot replace TOTP.
    if (recoveryCode != null) {
      throw const AccountException('invalid_credentials');
    }
    final data = await _nativeRequest(
      'POST',
      '/v1/auth/native/login',
      body: {
        'clientId': config.clientId,
        'username': username,
        'password': password,
        if (totp != null && totp.isNotEmpty) 'totp': totp,
      },
    );
    _checkIdentity(generation);
    if (data['requiresTotp'] == true) {
      final challenge = data['challengeToken'], expires = data['expiresIn'];
      if (challenge is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(challenge) ||
          expires is! int ||
          expires < 1 ||
          expires > 300 ||
          data.containsKey('accessToken') ||
          data.containsKey('refreshToken') ||
          data.containsKey('account')) {
        throw const AccountException('response_unknown', uncertain: true);
      }
      _loginVerification = _LoginVerification(
        challenge,
        DateTime.now().add(Duration(seconds: expires)),
        generation,
      );
      return;
    }
    await _acceptAuthenticationTokens(data, generation);
  });

  /// Completes a password-verified login without retaining or sending the
  /// password again. A lost response withdraws this one-time proof.
  Future<void> verifyLogin({required String totp}) => _run(() async {
    final verification = _loginVerification;
    final generation = _generation;
    if (verification == null ||
        verification.generation != generation ||
        !verification.expiresAt.isAfter(DateTime.now()) ||
        (profile != null && !_needsReauthentication)) {
      _loginVerification = null;
      throw const AccountException('login_challenge_expired', status: 401);
    }
    _authenticationGeneration = generation;
    try {
      final data = await _nativeRequest(
        'POST',
        '/v1/auth/native/login',
        body: {
          'clientId': config.clientId,
          'challengeToken': verification.token,
          'totp': totp,
        },
      );
      _checkIdentity(generation);
      if (!identical(_loginVerification, verification)) {
        throw const AccountException('identity_changed');
      }
      _loginVerification = null;
      await _acceptAuthenticationTokens(data, generation);
    } catch (error) {
      if (generation == _generation &&
          identical(_loginVerification, verification) &&
          !(error is AccountException &&
              !error.uncertain &&
              (error.code == 'invalid_totp' || error.status == 429))) {
        _loginVerification = null;
      }
      rethrow;
    } finally {
      if (_authenticationGeneration == generation) {
        _authenticationGeneration = null;
      }
    }
  });

  Future<List<String>> signup({
    required String username,
    required String password,
  }) => _authenticate((generation) async {
    final data = await _nativeRequest(
      'POST',
      '/v1/auth/native/signup',
      body: {
        'clientId': config.clientId,
        'username': username,
        'password': password,
      },
    );
    // A successful registration may already exist even when the response is
    // incomplete. Never install a login that cannot show its recovery codes.
    final codes = data['recoveryCodes'];
    if (codes is! List ||
        codes.length != 10 ||
        codes.any(
          (code) =>
              code is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(code),
        ) ||
        codes.toSet().length != codes.length) {
      throw const AccountException('response_unknown', uncertain: true);
    }
    try {
      await _acceptAuthenticationTokens(data, generation);
    } catch (error) {
      if (error is AccountException && error.code == 'identity_changed') {
        rethrow;
      }
      throw AccountException(
        error is AccountException ? error.code : 'response_unknown',
        status: error is AccountException ? error.status : 0,
        uncertain: true,
      );
    }
    return List<String>.from(codes);
  });

  Future<void> resetPassword({
    required String username,
    required String password,
    required String recoveryCode,
  }) => _authenticate((_) async {
    final data = await _nativeRequest(
      'POST',
      '/v1/auth/native/reset',
      body: {
        'clientId': config.clientId,
        'username': username,
        'password': password,
        'recoveryCode': recoveryCode,
      },
    );
    if (data['ok'] != true) {
      throw const AccountException('response_unknown', uncertain: true);
    }
  });

  Future<T> _authenticate<T>(Future<T> Function(int generation) action) => _run(
    () async {
      if (!_needsReauthentication &&
          (_accessToken != null || _refreshToken != null || profile != null)) {
        throw const AccountException('account_already_signed_in');
      }
      _loginVerification = null;
      final generation = ++_generation;
      _authenticationGeneration = generation;
      try {
        return await action(generation);
      } finally {
        if (_authenticationGeneration == generation) {
          _authenticationGeneration = null;
        }
      }
    },
  );

  /// Discard an unfinished authentication only. An accepted login (including a
  /// signup whose recovery codes are being shown) is retained on route disposal.
  Future<void> cancelAuthentication() async {
    final canceled =
        _authenticationGeneration ?? _loginVerification?.generation;
    if (canceled == null || (profile != null && !_needsReauthentication)) {
      return;
    }
    ++_generation;
    _authenticationGeneration = null;
    _loginVerification = null;
    ++_operationTicket;
    busy = false;
    error = null;
    // Route disposal invalidates identity immediately, but listeners may still
    // be unmounting in the same frame. Notify after that teardown completes.
    scheduleMicrotask(_changed);
    // A sealed login remains authoritative. If the candidate began writing,
    // its scoped cleanup can still finish restoring that displaced value.
    if (_needsReauthentication &&
        _candidateLoginWrite?.generation != canceled) {
      return;
    }
    // Queue cleanup before any new login's write so only this attempt can
    // replace its own unaccepted value.
    try {
      await _deleteStoredLogin(candidateGeneration: canceled);
    } on AccountException catch (failure) {
      // Route disposal cannot await a user-visible error. Expose the cleanup
      // failure through the repository, without disturbing an accepted identity.
      // A newer pending login still shares this storage; its successful write
      // will replace any remaining credential and clear this error.
      if (!_disposed && (profile == null || _needsReauthentication)) {
        error = failure.code;
        _changed();
      }
    }
  }

  Future<Json> _nativeRequest(
    String method,
    String path, {
    Json? body,
    Map<String, String>? queryParameters,
  }) async {
    try {
      return await _request(
        method,
        path,
        body: body,
        queryParameters: queryParameters,
        authenticated: false,
      );
    } on AccountException catch (error) {
      if ([404, 405, 501].contains(error.status)) {
        throw const AccountException('native_auth_unavailable');
      }
      rethrow;
    }
  }

  Future<void> _acceptAuthenticationTokens(Json data, int generation) async {
    try {
      await _acceptTokens(data, generation, newSession: true);
    } catch (failure) {
      _checkIdentity(generation);
      // A first sign-in must not leave a login that was never accepted (or a
      // signup whose recovery codes were never shown). A replacement attempt,
      // however, must not erase the previous login's recovery journal.
      if (_refreshToken == null && profile == null) {
        await _clear(discardedAuthentication: generation);
      }
      if (failure is AccountException) rethrow;
      throw const AccountException('invalid_response');
    }
  }

  Future<void> refresh({bool includeDevices = false}) => _run(() async {
    final generation = _generation;
    final next = AccountProfile.fromJson(await _request('GET', '/v1/account'));
    _checkIdentity(generation);
    if (profile != null && profile!.id != next.id) {
      await _clear(definite: true);
      throw const AccountException('identity_changed');
    }
    _resumeDiagnosticLogin();
    // Explicit computer refresh keeps edits blocked until both management
    // reads finish, including after a PATCH whose response was lost.
    if (includeDevices) {
      await devices();
      _checkIdentity(generation);
      // Usage has its own error state. An unavailable meter must neither
      // invent a balance nor prevent reading the account and its computers.
      try {
        await refreshRelayUsage();
      } on AccountException {
        _checkIdentity(generation);
      }
    }
    profile = next;
    uncertain = false;
  });

  Future<List<AccountDevice>> devices() async {
    final generation = _generation;
    final read = ++_deviceRead, mutation = _deviceMutation;
    bool isCurrent() =>
        !_disposed &&
        generation == _generation &&
        read == _deviceRead &&
        mutation == _deviceMutation;
    var fullResponse = false;
    final Json response;
    try {
      response = await _request(
        'GET',
        '/v1/account/devices',
        onSuccess: (wire) {
          fullResponse =
              wire.statusCode == 200 &&
              !wire.headers.containsKey('content-range') &&
              !wire.headers.containsKey('link');
        },
      );
    } on AccountException catch (failure) {
      if (isCurrent() &&
          failure.code == 'response_unknown' &&
          failure.status >= 200 &&
          failure.status < 300) {
        _receiveDiagnosticDirectory(const [], false, read);
      }
      rethrow;
    }
    _checkIdentity(generation);
    if (!isCurrent()) return cachedDevices;
    final rows = response['devices'];
    _receiveDiagnosticDirectory(
      rows is List ? rows : const [],
      fullResponse && response.length == 1 && rows is List,
      read,
    );
    if (rows is! List || rows.any((row) => row is! Map)) {
      throw const AccountException('invalid_response');
    }
    _devices = rows
        .map(
          (row) =>
              AccountDevice.fromJson(Map<String, Object?>.from(row as Map)),
        )
        .toList();
    hasDeviceDirectory = true;
    _changed();
    return cachedDevices;
  }

  static final _accountDeviceId = RegExp(r'^[a-f0-9]{32}$');

  void _receiveDiagnosticDirectory(
    List<Object?> rows,
    bool complete,
    int read,
  ) {
    final observer = _observeDiagnosticFact;
    final profileId = profile?.id;
    if (observer == null || profileId == null) return;
    final login = _sessionGeneration;
    bool sameLogin() =>
        !_disposed && login == _sessionGeneration && profile?.id == profileId;

    final facts = <String, bool>{};
    final seen = <String>{};
    for (final row in rows) {
      final id = row is Map ? row['deviceId'] : null;
      if (id is! String || !_accountDeviceId.hasMatch(id)) {
        complete = false;
        continue;
      }
      final state = (row as Map)['revoked'];
      if (!seen.add(id) || state is! bool) {
        complete = false;
        facts.remove(id);
        continue;
      }
      facts[id] = state;
    }

    // The read has already passed request/identity admission. A later failed
    // read cannot revoke these facts or their authority for this login.
    observer(
      DiagnosticDirectoryFact(
        request: read,
        rows: facts,
        complete: complete,
        compatibleRelay: supportsDiagnosticRevocationCounts,
        bound: diagnosticCheckpointBound,
        mayBind: mayBindDiagnosticCheckpoint,
        comparisonLost: () {
          if (sameLogin()) unawaited(unbindDiagnosticCheckpoint(_generation));
        },
        checkpointEstablished: () {
          if (sameLogin()) unawaited(bindDiagnosticCheckpoint(_generation));
        },
      ),
    );
  }

  /// Registers this phone's APNs tokens under its account login, replacing
  /// earlier ones; computers of the account can then notify it through the
  /// relay. [reportKey] lets the app's native code report Live Activity tokens
  /// without the account's tokens. Returns this login's registration.
  Future<String> registerPush({
    required String environment,
    required String bundleId,
    required String reportKey,
    String? alertToken,
    String? activityStartToken,
  }) async {
    final generation = _generation;
    final data = await _request(
      'POST',
      '/v1/account/push',
      body: {
        'platform': 'ios',
        'environment': environment,
        'bundleId': bundleId,
        'reportKey': reportKey,
        'alertToken': ?alertToken,
        'activityStartToken': ?activityStartToken,
      },
    );
    _checkIdentity(generation);
    final registration = data['registration'];
    if (registration is! String ||
        !RegExp(r'^[a-f0-9-]{36}$').hasMatch(registration)) {
      throw const AccountException('invalid_response');
    }
    return registration;
  }

  /// The relay returns only token presence under the current mobile login.
  Future<bool> readLiveActivityStartTokenPresence() async {
    final generation = _generation;
    final data = await _request('GET', '/v1/account/push');
    _checkIdentity(generation);
    if (data['registered'] == false) return false;
    if (data['registered'] == true && data['liveActivities'] is bool) {
      return data['liveActivities'] as bool;
    }
    throw const AccountException('invalid_response');
  }

  /// Removes this login's notification tokens: computers no longer reach it.
  Future<void> unregisterPush() async {
    final generation = _generation;
    await _request('DELETE', '/v1/account/push');
    _checkIdentity(generation);
  }

  Future<RelayUsage?> refreshRelayUsage() async {
    final generation = _generation, read = ++_usageRead;
    relayUsageLoading = true;
    relayUsageError = null;
    _changed();
    try {
      final data = await _request('GET', '/v1/account/relay-usage');
      _checkIdentity(generation);
      RelayUsage value;
      try {
        value = RelayUsage.fromJson(data);
      } on FormatException {
        throw const AccountException('invalid_response');
      }
      if (read == _usageRead) {
        relayUsage = value;
        relayUsageSupported = true;
      }
      return read == _usageRead ? value : relayUsage;
    } on AccountException catch (failure) {
      _checkIdentity(generation);
      if (read == _usageRead) {
        if ([404, 405, 501].contains(failure.status)) {
          relayUsageSupported = false;
          relayUsage = null;
          return null;
        }
        relayUsageError = failure.code;
      }
      rethrow;
    } finally {
      if (!_disposed && generation == _generation && read == _usageRead) {
        relayUsageLoading = false;
        _changed();
      }
    }
  }

  Future<DeviceLoginProof> deviceLoginProof({
    required String deviceId,
    required String hostChallenge,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(deviceId) ||
        !RegExp(r'^[A-Za-z0-9_-]{32,256}$').hasMatch(hostChallenge)) {
      throw const AccountException('invalid_login_challenge');
    }
    final generation = _generation;
    if (profile == null) {
      throw const AccountException('account_login_required');
    }
    String randomToken(int length) => base64Url
        .encode(List<int>.generate(length, (_) => Random.secure().nextInt(256)))
        .replaceAll('=', '');
    final verifier = randomToken(32);
    final challenge = base64Url
        .encode(sha256.convert(utf8.encode(verifier)).bytes)
        .replaceAll('=', '');
    final data = await _request(
      'POST',
      '/v1/account/devices/$deviceId/login-proof',
      body: {'codeChallenge': challenge, 'hostChallenge': hostChallenge},
    );
    _checkIdentity(generation);
    final code = data['code'], expiresAt = data['expiresAt'];
    if (!_validToken(code) ||
        expiresAt is! int ||
        expiresAt <= 0 ||
        expiresAt > 8640000000000000) {
      throw const AccountException('invalid_response');
    }
    return DeviceLoginProof(
      code: code as String,
      codeVerifier: verifier,
      hostChallenge: hostChallenge,
      redemptionId: randomToken(32),
      expiresAt: DateTime.fromMillisecondsSinceEpoch(expiresAt, isUtc: true),
    );
  }

  /// Renames an account computer. The service cleans the name and may add
  /// " (2)" and so on; the result carries the final name.
  Future<AccountDevice> renameDevice(String id, String name) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      throw ArgumentError('Invalid account device');
    }
    if (uncertain) throw const AccountException('outcome_unconfirmed');
    return _run(() async {
      final generation = _generation;
      ++_deviceMutation;
      try {
        final existing = _devices
            .where((device) => device.id == id)
            .firstOrNull;
        final response = await _request(
          'PATCH',
          '/v1/account/devices/$id',
          body: {'name': name},
        );
        if (response['deviceId'] != id ||
            response['name'] is! String ||
            response['controlHost'] is! String) {
          throw const AccountException('response_unknown', uncertain: true);
        }
        final result = AccountDevice.fromJson({
          'online': existing?.online ?? false,
          'revoked': existing?.revoked ?? false,
          'lastSeenAt': existing?.lastSeenAt,
          ...response,
        });
        _checkIdentity(generation);
        if (result.id != id || !result.renamable || result.name == null) {
          throw const AccountException('response_unknown', uncertain: true);
        }
        _devices = [
          for (final device in _devices) device.id == id ? result : device,
          if (!_devices.any((device) => device.id == id)) result,
        ];
        return result;
      } finally {
        // Also invalidate reads started while the mutation was in flight.
        if (generation == _generation) ++_deviceMutation;
      }
    });
  }

  Future<List<Json>> sessions() => _list('/v1/account/sessions', 'sessions');
  Future<List<Json>> events() => _list('/v1/account/events', 'events');

  /// This login as the account lists it (stable across token refreshes), or
  /// null when signed out or the account does not mark one as current.
  Future<String?> currentSessionId() async {
    final generation = _generation;
    if (profile == null) return null;
    if (_session case (final cached, final id) when cached == generation) {
      return id;
    }
    final rows = await sessions();
    _checkIdentity(generation);
    final id = rows.where((row) => row['current'] == true).firstOrNull?['id'];
    if (id is! String || !RegExp(r'^[a-f0-9-]{36}$').hasMatch(id)) return null;
    _session = (generation, id);
    return id;
  }

  Future<List<Json>> _list(String path, String key) async {
    final response = await _request('GET', path);
    final list = response[key];
    if (list is! List || list.any((item) => item is! Map)) {
      throw const AccountException('invalid_response');
    }
    return list.map((item) => Map<String, Object?>.from(item as Map)).toList();
  }

  Future<bool> reauthenticate({
    required String password,
    String? totp,
    String? recoveryCode,
  }) async {
    if (recoveryCode != null) {
      throw const AccountException('invalid_credentials');
    }
    final generation = _generation;
    final result = await mutate('/v1/auth/reauth', {
      'password': password,
      if (totp != null && totp.isNotEmpty) 'totp': totp,
    });
    _checkIdentity(generation);
    if (result['ok'] != true) {
      uncertain = true;
      error = 'response_unknown';
      _changed();
      throw const AccountException('response_unknown', uncertain: true);
    }
    if (result['loginRequired'] == true) {
      // Older services can explicitly require a new sign-in after verification.
      await _clear(definite: true);
      return false;
    }
    return true;
  }

  Future<Json> mutate(
    String path, [
    Json body = const {},
    String method = 'POST',
  ]) async {
    if (uncertain) throw const AccountException('outcome_unconfirmed');
    if (!['POST', 'PATCH', 'DELETE'].contains(method)) {
      throw ArgumentError('Invalid account mutation method');
    }
    return _run(
      () => _request(method, path, body: method == 'DELETE' ? null : body),
    );
  }

  Future<void> logout() => _run(() async {
    final generation = _generation;
    _retireDiagnosticLogin();
    try {
      if (_accessToken != null || _refreshToken != null) {
        await _request('POST', '/v1/auth/logout', body: {});
      }
    } finally {
      // Signing out here ends the login even when the service did not answer.
      if (generation == _generation) await _clear(definite: true);
    }
  });

  /// Revokes an account computer after the caller has reauthenticated.
  Future<Json> revokeDevice(String id) async {
    if (uncertain) throw const AccountException('outcome_unconfirmed');
    return _run(() async {
      final generation = _generation;
      final operation = Object();
      var dispatched = false;
      Future<bool>? clearFence;
      Future<bool>? complete(DiagnosticRevokeOutcome outcome) {
        if (!dispatched || _disposed || generation != _generation) return null;
        return _observeDiagnosticFact?.call(
          DiagnosticRevokeCompletion(operation, id, _deviceRead, outcome),
        );
      }

      final Json reply;
      try {
        reply = await _request(
          'DELETE',
          '/v1/account/devices/${Uri.encodeComponent(id)}',
          beforeSend: () {
            if (dispatched) return;
            dispatched = true;
            diagnosticRevocationUnconfirmed = false;
            final observer = _observeDiagnosticFact;
            clearFence = observer == null
                ? _retireDiagnostics?.call(DiagnosticRetirement.dispatch)
                : observer(DiagnosticRevokeDispatch(operation, id));
            _diagnosticRevocations.add(null);
          },
        );
      } on AccountException catch (failure) {
        complete(
          failure.uncertain
              ? DiagnosticRevokeOutcome.unknown
              : DiagnosticRevokeOutcome.refused,
        );
        rethrow;
      }

      if (reply['revoked'] != true) {
        complete(DiagnosticRevokeOutcome.unknown);
        return reply;
      }
      if (generation != _generation || _disposed) return reply;

      _confirmedDeviceRevocations.add(id);
      final fence = complete(DiagnosticRevokeOutcome.confirmed) ?? clearFence;
      final confirmed = fence == null || await _confirmDiagnosticFence(fence);
      if (generation == _generation && !_disposed) {
        diagnosticRevocationUnconfirmed = !confirmed;
      }
      return reply;
    });
  }

  Future<bool> _confirmDiagnosticFence(Future<bool> fence) async {
    try {
      return await fence.timeout(
        const Duration(seconds: 2),
        onTimeout: () => false,
      );
    } catch (_) {
      return false;
    }
  }

  /// Deletes the currently verified account and settles that login once.
  Future<void> deleteAccount() async {
    if (uncertain) throw const AccountException('outcome_unconfirmed');
    return _run(() async {
      final generation = _generation;
      var sent = false;
      try {
        final reply = await _request(
          'DELETE',
          '/v1/account',
          beforeSend: () {
            sent = true;
            _retireDiagnosticLogin();
          },
        );
        if (reply['ok'] != true) {
          throw const AccountException('response_unknown', uncertain: true);
        }
      } on AccountException catch (failure) {
        // An unknown outcome leaves storage gated until a refresh proves that
        // the same login is still usable, or until this installation signs out.
        if (sent && !failure.uncertain && generation == _generation) {
          _resumeDiagnosticLogin();
        }
        rethrow;
      }
      _checkIdentity(generation);
      await _clear(definite: true);
    });
  }

  /// After the account itself was deleted.
  Future<void> forgetLocalLogin() => _clear(definite: true);

  Future<T> _run<T>(Future<T> Function() action) async {
    if (_disposed) throw const AccountException('identity_changed');
    if (busy) throw const AccountException('request_in_progress');
    final ticket = ++_operationTicket;
    busy = true;
    error = null;
    _changed();
    try {
      return await action();
    } catch (e) {
      if (!_disposed &&
          ticket == _operationTicket &&
          !(e is AccountException && e.code == 'identity_changed')) {
        error = e is AccountException ? e.code : 'request_failed';
        if (e is AccountException && e.uncertain && profile != null) {
          uncertain = true;
        }
      }
      rethrow;
    } finally {
      if (ticket == _operationTicket) {
        busy = false;
        _changed();
      }
    }
  }

  Json _savedLogin({bool? rotating, String? requestId}) => {
    'refreshToken': _refreshToken,
    'refreshRecovery': _refreshRecovery,
    'rotating': rotating ?? _refreshPending,
    if (requestId ?? _refreshRequestId case final String id)
      'refreshRequestId': id,
    if (_accessToken != null) 'accessToken': _accessToken,
    'accessExpiresAt': _expiresAt.millisecondsSinceEpoch,
    if (profile case final AccountProfile account)
      'account': _profileJson(account),
  };

  static Json _profileJson(AccountProfile account) => {
    'id': account.id,
    'username': account.username,
    'deviceCount': account.deviceCount,
    'deviceLimit': account.deviceLimit,
    'totpEnabled': account.totpEnabled,
  };

  Future<void> _writeLogin(
    Json data,
    int generation, {
    bool newSession = false,
    VoidCallback? onWritten,
  }) async {
    try {
      await _storage(() async {
        _checkIdentity(generation);
        final session = _sessionGeneration;
        String? previous;
        if (newSession &&
            _storedLoginRetirement == null &&
            (_retireDiagnostics != null ||
                _observeStoredLogin != null ||
                _needsReauthentication)) {
          // Establish the prior value in the same lane as the candidate.
          // A previously failed startup read can also hide a real exit owner.
          previous =
              _startupReadFailedAt != null && _canObserveStartupLogin(session)
              ? (await _readStartupJournal(session, generation)).value
              : await store.read(_storageKey);
          _checkIdentity(generation);
          if (_candidateLoginWrite?.displaced(previous) == true) {
            previous = _candidateLoginWrite!.previous;
          }
          if (previous == _retiredLoginJournal &&
              _canObserveStartupLogin(session)) {
            _claimStoredLoginRetirement();
            _resumeStoredLoginRetirement();
          }
        }
        final retirement = newSession ? _storedLoginRetirement : null;
        retirement?.needsMarker = true;
        // The new credential and its unbound state take effect together.
        // Only its own durable diagnostic fence can bind it later.
        _CandidateLoginWrite? candidate;
        try {
          final encoded = jsonEncode({
            ...data,
            if (!newSession &&
                (_diagnosticCheckpointBound ||
                    _diagnosticCheckpointBindingBlocked))
              _diagnosticCheckpointBoundField: _diagnosticCheckpointBound,
          });
          if (newSession) {
            candidate = _CandidateLoginWrite(
              generation,
              session,
              previous,
              encoded,
            );
            _candidateLoginWrite = candidate;
          }
          final secrets = store;
          if (retirement != null && secrets is PlatformSecretStore) {
            await secrets.writeDurably(_storageKey, encoded);
          } else {
            await secrets.write(_storageKey, encoded);
          }
          _checkIdentity(generation);
        } catch (_) {
          // A failed or canceled key write may have taken effect. Restore
          // the still-owned retirement before another writer can act on it.
          if (retirement != null && _ownsRetiredLogin(retirement)) {
            if (await store.read(_storageKey) == _retiredLoginJournal) {
              retirement.needsMarker = false;
            } else {
              await _writeRetiredLoginMarker(retirement);
            }
          } else if (candidate != null && candidate.previous != null) {
            final saved = await store.read(_storageKey);
            // A genuine sign-out may have advanced while the write was in
            // flight. Its newer owner controls the key's next durable state.
            if (!_disposed && candidate.session == _sessionGeneration) {
              if (candidate.displaced(saved)) {
                await _restoreDisplacedLogin(candidate.previous!);
              }
              _candidateLoginWrite = null;
            }
          }
          rethrow;
        }
        // Accepting a replacement invalidates its predecessor's owner in the
        // same lane that writes the credential. No cleanup can run between.
        if (newSession) _candidateLoginWrite = null;
        onWritten?.call();
      });
    } catch (_) {
      _checkIdentity(generation);
      throw const AccountException('secure_storage_unavailable');
    }
    _checkIdentity(generation);
  }

  Future<void> _ensureToken(int generation) async {
    _checkIdentity(generation);
    // Wait before consulting access expiry: another request may already be
    // rotating this credential, including after a server returned an old 401.
    final existing = _refreshFlight;
    if (existing != null && _refreshGeneration == generation) return existing;
    if (_needsReauthentication || _refreshToken == null) {
      throw const AccountException('authentication_required', status: 401);
    }
    if (!_refreshPending &&
        _accessToken != null &&
        _expiresAt.isAfter(DateTime.now().add(const Duration(seconds: 30)))) {
      return;
    }
    final work = _rotate(generation);
    _refreshGeneration = generation;
    _refreshFlight = work;
    try {
      await work;
    } finally {
      if (identical(_refreshFlight, work)) {
        _refreshFlight = null;
        _refreshGeneration = null;
      }
    }
  }

  static bool _definiteRefreshRejection(AccountException error) =>
      !error.uncertain &&
      [400, 401, 403].contains(error.status) &&
      const {
        'invalid_grant',
        'authentication_required',
        'session_revoked',
        'account_revoked',
        'account_disabled',
        'account_deleted',
      }.contains(error.code);

  Future<void> _rotate(int generation) async {
    final token = _refreshToken!;
    try {
      if (!_refreshPending) {
        final requestId = _refreshRecovery
            ? base64Url
                  .encode(
                    List<int>.generate(32, (_) => Random.secure().nextInt(256)),
                  )
                  .replaceAll('=', '')
            : null;
        // Preserve the original credential and idempotency key before sending.
        // Recovery-capable services can replay this exact journal after a crash;
        // older services must seal it rather than consuming the old token twice.
        await _writeLogin(
          _savedLogin(rotating: true, requestId: requestId),
          generation,
        );
        _refreshPending = true;
        _refreshRequestId = requestId;
      }
      final data = await _request(
        'POST',
        '/v1/auth/token',
        body: {
          'grantType': 'refresh_token',
          'refreshToken': token,
          'clientId': config.clientId,
          if (_refreshRequestId != null) 'refreshRequestId': _refreshRequestId,
        },
        authenticated: false,
      );
      await _acceptTokens(data, generation);
    } catch (failure) {
      _checkIdentity(generation);
      if (failure is AccountException && _definiteRefreshRejection(failure)) {
        await _clear(definite: true);
      } else {
        if (_refreshPending && !_refreshRecovery) {
          _needsReauthentication = true;
        }
        error = failure is AccountException ? failure.code : 'request_failed';
        _changed();
      }
      rethrow;
    }
  }

  Future<void> _acceptTokens(
    Json data,
    int generation, {
    bool newSession = false,
  }) async {
    _checkIdentity(generation);
    final access = data['accessToken'],
        refresh = data['refreshToken'],
        expires = data['expiresIn'];
    if (!_validToken(access) ||
        !_validToken(refresh) ||
        expires is! num ||
        !expires.isFinite ||
        expires < 1 ||
        expires > 600 ||
        expires != expires.toInt() ||
        (data.containsKey('refreshRecovery') &&
            data['refreshRecovery'] is! bool) ||
        data['account'] is! Map) {
      throw const AccountException('invalid_response');
    }
    final next = AccountProfile.fromJson(
      Map<String, Object?>.from(data['account'] as Map),
    );
    if (!newSession && profile != null && profile!.id != next.id) {
      throw const AccountException('identity_changed');
    }
    // Measure expiry when receiving the response, not after secure-storage IO.
    final expiry = DateTime.now().add(Duration(seconds: expires.toInt()));
    final recovery = data['refreshRecovery'] == true;
    await _writeLogin(
      {
        'refreshToken': refresh,
        'refreshRecovery': recovery,
        'rotating': false,
        'accessToken': access,
        'accessExpiresAt': expiry.millisecondsSinceEpoch,
        'account': _profileJson(next),
      },
      generation,
      newSession: newSession,
      onWritten: () {
        _accessToken = access as String;
        _refreshToken = refresh as String;
        _expiresAt = expiry;
        _refreshRecovery = recovery;
        _refreshPending = false;
        _refreshRequestId = null;
        _needsReauthentication = false;
        profile = next;
        if (newSession) {
          ++_sessionGeneration;
          _session = null;
          _restoredLogin = true;
          _storedLoginRetirement = null;
          _retiringDiagnosticLogin = false;
          _diagnosticCheckpointBound = false;
          _diagnosticCheckpointBindingBlocked = false;
          _resetDeviceRevocations();
          _advanceDiagnosticLogin(DiagnosticLoginBoundary.acceptedLogin);
          _devices = const [];
          hasDeviceDirectory = false;
          ++_deviceRead;
          ++_deviceMutation;
          ++_usageRead;
          relayUsage = null;
          relayUsageError = null;
          relayUsageLoading = false;
          relayUsageSupported = true;
        }
        uncertain = false;
        error = null;
        _changed();
      },
    );
  }

  Future<Json> _request(
    String method,
    String path, {
    Json? body,
    Map<String, String>? queryParameters,
    bool authenticated = true,
    bool afterUnauthorized = false,
    VoidCallback? beforeSend,
    void Function(http.Response)? onSuccess,
  }) async {
    if (!RegExp(r'^/v1/(auth|account)(/|$)').hasMatch(path) ||
        path.contains('..') ||
        path.contains('?') ||
        path.contains('#') ||
        path.contains(r'\')) {
      throw ArgumentError('Invalid account path');
    }
    // Capture identity before a possible refresh. Old requests cannot migrate to
    // a new account merely because their shared refresh completed late.
    final generation = _generation;
    _checkIdentity(generation);
    if (authenticated && !afterUnauthorized) await _ensureToken(generation);
    _checkIdentity(generation);
    final sentToken = _accessToken;
    final request = http.Request(
      method,
      config.apiOrigin.resolve(path).replace(queryParameters: queryParameters),
    )..followRedirects = false;
    request.headers['Accept'] = 'application/json';
    if (authenticated) request.headers['Authorization'] = 'Bearer $sentToken';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    http.Response response;
    if (beforeSend != null) {
      beforeSend();
      _checkIdentity(generation);
    }
    try {
      response = await (() async {
        final streamed = await _client.send(request);
        final bytes = <int>[];
        await for (final chunk in streamed.stream) {
          if (bytes.length + chunk.length > 65536) {
            throw const FormatException('Response too large');
          }
          bytes.addAll(chunk);
        }
        return http.Response.bytes(
          bytes,
          streamed.statusCode,
          headers: streamed.headers,
        );
      })().timeout(const Duration(seconds: 15));
    } catch (_) {
      _checkIdentity(generation);
      throw AccountException('network_unknown', uncertain: method != 'GET');
    }
    _checkIdentity(generation);
    if (authenticated && response.statusCode == 401) {
      if (!afterUnauthorized) {
        // A 401 rejects this access token, not the refresh credential. An older
        // read may receive it while a successful rotation is still in flight.
        final rotation = _refreshFlight;
        if (rotation != null && _refreshGeneration == generation) {
          await rotation;
        } else if (sentToken == _accessToken) {
          _expiresAt = DateTime.fromMillisecondsSinceEpoch(0);
          await _ensureToken(generation);
        }
        _checkIdentity(generation);
        if (method == 'GET') {
          return _request(
            method,
            path,
            queryParameters: queryParameters,
            afterUnauthorized: true,
            onSuccess: onSuccess,
          );
        }
      }
      // Never replay an account mutation, even after repairing authentication.
      // Its caller must read back state before another explicit action.
      throw AccountException(
        'authentication_required',
        status: 401,
        uncertain: method != 'GET',
      );
    }
    Json data;
    try {
      data = _decode(response.body);
    } catch (_) {
      throw AccountException(
        'response_unknown',
        status: response.statusCode,
        uncertain: method != 'GET',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final code = data['error'];
      throw AccountException(
        code is String && RegExp(r'^[a-z0-9_]{1,80}$').hasMatch(code)
            ? code
            : 'request_failed',
        status: response.statusCode,
        uncertain:
            method != 'GET' &&
            (response.statusCode >= 500 ||
                (response.statusCode >= 300 && response.statusCode < 400)),
      );
    }
    onSuccess?.call(response);
    return data;
  }

  static Json _decode(String input) {
    final value = jsonDecode(input);
    if (value is! Map) throw const FormatException('Expected an object');
    return Map<String, Object?>.from(value);
  }

  /// Drops this login. [definite] says the login certainly ended, for
  /// [loginEndings]; a login that never completed reports nothing.
  Future<void> _clear({
    bool definite = false,
    int? discardedAuthentication,
  }) async {
    final discardFailedLogin = discardedAuthentication != null;
    final ended =
        _accessToken != null || _refreshToken != null || profile != null;
    if (!discardFailedLogin) {
      _retireDiagnosticLogin();
      _restoredLogin = true;
      _candidateLoginWrite = null;
    }
    final retire = discardFailedLogin ? null : _retireDiagnostics;
    ++_generation;
    if (!discardFailedLogin) ++_sessionGeneration;
    final retirement = retire == null
        ? null
        : (_storedLoginRetirement = _StoredLoginRetirement(needsMarker: true));
    _retiringDiagnosticLogin = false;
    _diagnosticCheckpointBound = false;
    _diagnosticCheckpointBindingBlocked = false;
    _resetDeviceRevocations();
    _accessToken = null;
    _refreshToken = null;
    _refreshRecovery = false;
    _refreshPending = false;
    _refreshRequestId = null;
    _needsReauthentication = false;
    _loginVerification = null;
    profile = null;
    _devices = const [];
    hasDeviceDirectory = false;
    ++_usageRead;
    relayUsage = null;
    relayUsageError = null;
    relayUsageLoading = false;
    relayUsageSupported = true;
    ++_deviceRead;
    ++_deviceMutation;
    _session = null;
    _expiresAt = DateTime.fromMillisecondsSinceEpoch(0);
    uncertain = false;
    error = null;
    // Let pairing owners capture the retiring connection before UI listeners
    // detach it. The event does not wait for remote cleanup or delay isolation.
    if (ended && !_disposed) _endings.add(definite);
    _changed();
    if (retire == null) {
      await _deleteStoredLogin(candidateGeneration: discardedAuthentication);
    } else {
      await _retireStoredLogin(retirement!, retire);
    }
  }

  bool _ownsRetiredLogin(_StoredLoginRetirement retirement) =>
      !_disposed &&
      identical(retirement, _storedLoginRetirement) &&
      profile == null &&
      _accessToken == null &&
      _refreshToken == null;

  void _claimStoredLoginRetirement() {
    _restoredLogin = true;
    _storedLoginRetirement ??= _StoredLoginRetirement(needsMarker: false);
  }

  void _resumeStoredLoginRetirement() {
    final retire = _retireDiagnostics;
    final retirement = _storedLoginRetirement;
    if (retire == null ||
        retirement == null ||
        retirement.following ||
        !_ownsRetiredLogin(retirement)) {
      return;
    }
    retirement.following = true;
    unawaited(
      retire(
        DiagnosticRetirement.recoverEndedLogin,
        releaseLogin: () => _releaseRetiredLogin(retirement),
      ),
    );
  }

  // Called only in the credential write lane. A receipt for a candidate login
  // cannot take the previous retirement's authority until the key is accepted.
  Future<bool> _writeRetiredLoginMarker(
    _StoredLoginRetirement retirement,
  ) async {
    if (!_ownsRetiredLogin(retirement)) return false;
    final secrets = store;
    if (secrets is PlatformSecretStore) {
      await secrets.writeDurably(_storageKey, _retiredLoginJournal);
    } else {
      await secrets.write(_storageKey, _retiredLoginJournal);
    }
    final verified = await secrets.read(_storageKey) == _retiredLoginJournal;
    if (!verified || !_ownsRetiredLogin(retirement)) return false;
    retirement.needsMarker = false;
    return true;
  }

  Future<void> _retireStoredLogin(
    _StoredLoginRetirement retirement,
    RetireAccountDiagnostics retire,
  ) async {
    // The separate diagnostic lane can secure old data even if ordinary
    // preferences are stalled. Only its proof permits removal of this marker.
    retirement.following = true;
    final marked = _storage(() => _writeRetiredLoginMarker(retirement));
    final released = Completer<bool>();
    final fence = retire(
      DiagnosticRetirement.endedLogin,
      releaseLogin: () async {
        final removed = await _releaseRetiredLogin(retirement);
        if (removed && !released.isCompleted) released.complete(true);
        return removed;
      },
    );
    final hasMarker = await _confirmDiagnosticFence(marked);
    if (!hasMarker && !await _confirmDiagnosticFence(fence)) {
      throw const AccountException('secure_storage_unavailable');
    }
    // The marker allows sign-out to settle while ordinary cleanup is pending.
    // If writing it failed, wait for confirmed retirement before settling.
    if (!await _confirmDiagnosticFence(released.future) && !hasMarker) {
      throw const AccountException('secure_storage_unavailable');
    }
  }

  Future<bool> _releaseRetiredLogin(_StoredLoginRetirement retirement) =>
      _storage(() async {
        if (!_ownsRetiredLogin(retirement)) return false;
        try {
          final saved = await store.read(_storageKey);
          if (!_ownsRetiredLogin(retirement)) return false;
          if (saved != _retiredLoginJournal) {
            // A previous Android deletion may be visible in memory before
            // it was confirmed. Recreate the token-free journal before retry.
            if (saved != null && !retirement.needsMarker) return false;
            if (!await _writeRetiredLoginMarker(retirement)) return false;
          }
          if (!_ownsRetiredLogin(retirement)) return false;
          final secrets = store;
          if (secrets is PlatformSecretStore) {
            await secrets.deleteDurably(_storageKey);
          } else {
            await secrets.delete(_storageKey);
          }
          if (await secrets.read(_storageKey) != null ||
              !_ownsRetiredLogin(retirement)) {
            return false;
          }
          _storedLoginRetirement = null;
          return true;
        } catch (_) {
          return false;
        }
      });

  // Runs in the credential lane while the rejected candidate still owns
  // exactly the value that displaced the prior login.
  Future<void> _restoreDisplacedLogin(String previous) async {
    final secrets = store;
    if (secrets is PlatformSecretStore) {
      await secrets.writeDurably(_storageKey, previous);
    } else {
      await secrets.write(_storageKey, previous);
    }
    if (await secrets.read(_storageKey) != previous) {
      throw const AccountException('secure_storage_unavailable');
    }
  }

  Future<void> _deleteStoredLogin({
    int? candidateGeneration,
  }) => _storage(() async {
    // Cleanup may read back this operation's unaccepted credential. Only
    // the exact exit marker carries a previous owner's retirement authority.
    // Keep the established diagnostic login proof when discarding a candidate.
    final session = _sessionGeneration;
    try {
      final saved = await store.read(_storageKey);
      if (saved == _retiredLoginJournal) {
        if (_canObserveStartupLogin(session)) {
          _claimStoredLoginRetirement();
          _resumeStoredLoginRetirement();
        }
        return;
      }
      final retirement = _storedLoginRetirement;
      if (retirement != null) {
        if (!await _writeRetiredLoginMarker(retirement)) {
          throw const AccountException('secure_storage_unavailable');
        }
        return;
      }
      if (candidateGeneration != null) {
        final candidate = _candidateLoginWrite;
        // A cancellation before the candidate's write cannot remove an
        // earlier login. Equal prior bytes already satisfy the rollback.
        if (_disposed ||
            candidate == null ||
            candidate.generation != candidateGeneration ||
            candidate.session != _sessionGeneration) {
          return;
        }
        if (!candidate.displaced(saved)) {
          _candidateLoginWrite = null;
          return;
        }
        if (candidate.previous case final previous?) {
          await _restoreDisplacedLogin(previous);
          _candidateLoginWrite = null;
          return;
        }
      }
    } catch (_) {
      throw const AccountException('secure_storage_unavailable');
    }
    try {
      await store.delete(_storageKey);
      _candidateLoginWrite = null;
    } catch (_) {
      // A failed delete can leave a completed credential write behind. Reuse
      // the existing rotation marker so startup never treats it as a login.
      // If both operations fail we cannot promise durable deletion; report the
      // failure even when this fallback succeeds rather than claiming success.
      try {
        await store.write(_storageKey, jsonEncode({'rotating': true}));
      } catch (_) {
        throw const AccountException('secure_storage_unavailable');
      }
      throw const AccountException('secure_storage_unavailable');
    }
  });

  @override
  void dispose() {
    _disposed = true;
    _loginVerification = null;
    _candidateLoginWrite = null;
    ++_generation;
    _client.close();
    unawaited(_diagnosticBoundaries.close());
    unawaited(_diagnosticRevocations.close());
    unawaited(_endings.close());
    super.dispose();
  }
}
