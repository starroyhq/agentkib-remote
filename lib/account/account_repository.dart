import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../core/config.dart';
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

class AccountRepository extends ChangeNotifier {
  AccountRepository({
    required this.config,
    required this.store,
    http.Client? client,
  }) : _client = client ?? http.Client() {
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
  DateTime _expiresAt = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void>? _refreshFlight;
  int? _refreshGeneration;
  Future<void> _storageTail = Future<void>.value();
  int _generation = 0;
  int _sessionGeneration = 0;
  int _operationTicket = 0;
  int? _authenticationGeneration;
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

  /// One event each time this phone's login ends: `true` when it definitely
  /// ended (signed out here, or the account service rejected it: revoked,
  /// expired, password changed, recovery code used, account deleted),
  /// `false` when the app dropped it without knowing, such as a refresh whose
  /// answer was lost.
  Stream<bool> get loginEndings => _endings.stream;
  final _endings = StreamController<bool>.broadcast(sync: true);

  /// The account's ID of this login, cached for one sign-in generation.
  (int, String)? _session;
  bool _disposed = false;
  String get _storageKey =>
      'account.v1.${sha256.convert(utf8.encode('${config.apiOrigin}|${config.clientId}'))}';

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

  Future<void> initialize() async {
    var generation = _generation;
    try {
      final saved = await _storage(() => store.read(_storageKey));
      _checkIdentity(generation);
      if (saved == null ||
          busy ||
          _refreshToken != null ||
          _accessToken != null) {
        return;
      }
      Json data;
      try {
        data = _decode(saved);
      } catch (_) {
        data = const {};
      }
      if (data['rotating'] == true || !_validToken(data['refreshToken'])) {
        generation++;
        await _clear();
        _checkIdentity(generation);
        throw const AccountException('authentication_required');
      }
      _refreshToken = data['refreshToken'] as String;
      await refresh();
    } catch (e) {
      if (_disposed ||
          generation != _generation ||
          (e is AccountException && e.code == 'identity_changed')) {
        return;
      }
      error = e is AccountException ? e.code : 'authentication_required';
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
        profile != null) {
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

  Future<T> _authenticate<T>(Future<T> Function(int generation) action) =>
      _run(() async {
        if (_accessToken != null || _refreshToken != null || profile != null) {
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
      });

  /// Discard an unfinished authentication only. An accepted login (including a
  /// signup whose recovery codes are being shown) is retained on route disposal.
  Future<void> cancelAuthentication() async {
    if ((_authenticationGeneration == null && _loginVerification == null) ||
        profile != null) {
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
    // This deletion is queued before any new login's write, including when a
    // canceled write is already in flight. Its late result cannot sign in.
    try {
      await _deleteStoredLogin();
    } on AccountException catch (failure) {
      // Route disposal cannot await a user-visible error. Expose the cleanup
      // failure through the repository, without disturbing an accepted identity.
      // A newer pending login still shares this storage; its successful write
      // will replace any remaining credential and clear this error.
      if (!_disposed && profile == null) {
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
      // A storage write can fail after committing. Clear it or invalidate the
      // saved value before reporting a failed login.
      await _clear();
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
    final result = (await _list(
      '/v1/account/devices',
      'devices',
    )).map(AccountDevice.fromJson).toList();
    _checkIdentity(generation);
    // A directory read started before a rename must not restore the old label.
    if (read == _deviceRead && mutation == _deviceMutation) {
      _devices = result;
      hasDeviceDirectory = true;
      _changed();
    }
    return cachedDevices;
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
    try {
      if (_accessToken != null || _refreshToken != null) {
        await _request('POST', '/v1/auth/logout', body: {});
      }
    } finally {
      // Signing out here ends the login even when the service did not answer.
      if (generation == _generation) await _clear(definite: true);
    }
  });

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

  Future<void> _ensureToken(int generation) async {
    _checkIdentity(generation);
    if (_accessToken != null &&
        _expiresAt.isAfter(DateTime.now().add(const Duration(seconds: 30)))) {
      return;
    }
    if (_refreshToken == null) {
      throw const AccountException('authentication_required', status: 401);
    }
    final existing = _refreshFlight;
    if (existing != null && _refreshGeneration == generation) return existing;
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

  Future<void> _rotate(int generation) async {
    final token = _refreshToken!;
    try {
      // Persist uncertainty before dispatch. A crash must never replay a refresh.
      await _storage(() async {
        _checkIdentity(generation);
        await store.write(_storageKey, jsonEncode({'rotating': true}));
      });
      _checkIdentity(generation);
      final data = await _request(
        'POST',
        '/v1/auth/token',
        body: {
          'grantType': 'refresh_token',
          'refreshToken': token,
          'clientId': config.clientId,
        },
        authenticated: false,
      );
      await _acceptTokens(data, generation);
    } catch (error) {
      _checkIdentity(generation);
      // The service refused this login (revoked, expired, replaced). A lost
      // answer, or a page that is not the service's (a captive portal),
      // leaves it unknown.
      await _clear(
        definite:
            error is AccountException &&
            !error.uncertain &&
            [400, 401, 403].contains(error.status),
      );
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
        data['account'] is! Map) {
      throw const AccountException('invalid_response');
    }
    final next = AccountProfile.fromJson(
      Map<String, Object?>.from(data['account'] as Map),
    );
    if (profile != null && profile!.id != next.id) {
      throw const AccountException('identity_changed');
    }
    try {
      await _storage(() async {
        _checkIdentity(generation);
        await store.write(
          _storageKey,
          jsonEncode({'refreshToken': refresh, 'rotating': false}),
        );
      });
    } catch (_) {
      _checkIdentity(generation);
      throw const AccountException('secure_storage_unavailable');
    }
    _checkIdentity(generation);
    _accessToken = access as String;
    _refreshToken = refresh as String;
    _expiresAt = DateTime.now().add(Duration(seconds: expires.toInt()));
    profile = next;
    if (newSession) ++_sessionGeneration;
    uncertain = false;
    error = null;
    _changed();
  }

  Future<Json> _request(
    String method,
    String path, {
    Json? body,
    Map<String, String>? queryParameters,
    bool authenticated = true,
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
    if (authenticated) await _ensureToken(generation);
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
    // A definite rejection applies only to the credential that was sent. A
    // concurrent rotation may already have replaced that access token.
    if (authenticated &&
        response.statusCode == 401 &&
        sentToken == _accessToken) {
      await _clear(definite: true);
      throw const AccountException('authentication_required', status: 401);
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
    return data;
  }

  static Json _decode(String input) {
    final value = jsonDecode(input);
    if (value is! Map) throw const FormatException('Expected an object');
    return Map<String, Object?>.from(value);
  }

  /// Drops this login. [definite] says the login certainly ended, for
  /// [loginEndings]; a login that never completed reports nothing.
  Future<void> _clear({bool definite = false}) async {
    final ended =
        _accessToken != null || _refreshToken != null || profile != null;
    ++_generation;
    ++_sessionGeneration;
    _accessToken = null;
    _refreshToken = null;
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
    await _deleteStoredLogin();
  }

  Future<void> _deleteStoredLogin() => _storage(() async {
    try {
      await store.delete(_storageKey);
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
    ++_generation;
    _client.close();
    unawaited(_endings.close());
    super.dispose();
  }
}
