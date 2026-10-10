import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;
import '../core/config.dart';
import '../core/secret_store.dart';

typedef Json = Map<String, Object?>;
typedef AuthenticationBrowser = Future<String> Function(Uri url, String scheme);

class AccountException implements Exception {
  const AccountException(this.code, {this.status = 0, this.uncertain = false});
  final String code;
  final int status;
  final bool uncertain;
  @override
  String toString() => code;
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
  });
  factory AccountDevice.fromJson(Json value) => AccountDevice(
    id: value['deviceId'] as String,
    controlHost: value['controlHost'] as String? ?? '',
    online: value['online'] == true,
    revoked: value['revoked'] == true,
    lastSeenAt: value['lastSeenAt']?.toString(),
  );
  final String id, controlHost;
  final bool online, revoked;
  final String? lastSeenAt;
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
    AuthenticationBrowser? browser,
  }) : _client = client ?? http.Client(),
       _browser = browser ?? _systemBrowser {
    final suffix = config.development ? '-dev' : '';
    final callback =
        'com.agentkib.mobile${config.development ? '.dev' : ''}://auth/callback';
    if (![
          'agentkib-mobile-ios$suffix',
          'agentkib-mobile-android$suffix',
        ].contains(config.clientId) ||
        config.callback.toString() != callback) {
      throw ArgumentError('Invalid mobile authentication configuration');
    }
  }
  final AppConfig config;
  final SecretStore store;
  final http.Client _client;
  final AuthenticationBrowser _browser;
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
  /// Binds UI dialogs and private snapshots across even same-account relogins.
  int get identityGeneration => _generation;
  bool _disposed = false;
  String get _storageKey =>
      'account.v1.${sha256.convert(utf8.encode('${config.apiOrigin}|${config.clientId}'))}';

  static Future<String> _systemBrowser(Uri url, String scheme) =>
      FlutterWebAuth2.authenticate(
        url: url.toString(),
        callbackUrlScheme: scheme,
      );
  static String _random() {
    final random = Random.secure();
    return base64UrlEncode(
      List<int>.generate(32, (_) => random.nextInt(256)),
    ).replaceAll('=', '');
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

  Future<void> login() => _run(() async {
    if (_accessToken != null || _refreshToken != null || profile != null) {
      throw const AccountException('account_already_signed_in');
    }
    final generation = ++_generation;
    final verifier = _random(), state = _random();
    final challenge = base64UrlEncode(
      sha256.convert(ascii.encode(verifier)).bytes,
    ).replaceAll('=', '');
    final query = Uri(
      queryParameters: {
        'clientId': config.clientId,
        'redirectUri': config.callback.toString(),
        'state': state,
        'codeChallenge': challenge,
      },
    ).query;
    String result;
    try {
      result = await _browser(
        config.accountOrigin.replace(fragment: '/native?$query'),
        config.callback.scheme,
      );
    } catch (error) {
      _checkIdentity(generation);
      // The authentication browser has not returned a code to exchange yet.
      // Its explicit user-cancel result can finish without an account error.
      if (error is PlatformException && error.code == 'CANCELED') return;
      rethrow;
    }
    _checkIdentity(generation);
    Uri uri;
    try {
      uri = Uri.parse(result);
    } on FormatException {
      throw const AccountException('invalid_callback');
    }
    if (result.split('?').first != config.callback.toString() ||
        uri.hasFragment ||
        uri.queryParametersAll['state']?.length != 1 ||
        uri.queryParameters['state'] != state ||
        uri.queryParametersAll['code']?.length != 1 ||
        !_validToken(uri.queryParameters['code']) ||
        uri.queryParameters.keys.any(
          (key) => !['code', 'state'].contains(key),
        )) {
      throw const AccountException('invalid_callback');
    }
    final data = await _request(
      'POST',
      '/v1/auth/token',
      body: {
        'grantType': 'authorization_code',
        'clientId': config.clientId,
        'code': uri.queryParameters['code'],
        'codeVerifier': verifier,
        'redirectUri': config.callback.toString(),
      },
      authenticated: false,
    );
    try {
      await _acceptTokens(data, generation);
    } catch (_) {
      _checkIdentity(generation);
      // A storage write can fail after committing; do not leave an apparently
      // failed login that silently resumes on the next launch.
      await _clear();
      rethrow;
    }
  });

  Future<void> refresh() => _run(() async {
    final generation = _generation;
    final next = AccountProfile.fromJson(await _request('GET', '/v1/account'));
    _checkIdentity(generation);
    if (profile != null && profile!.id != next.id) {
      await _clear();
      throw const AccountException('identity_changed');
    }
    profile = next;
    uncertain = false;
  });

  Future<List<AccountDevice>> devices() async => (await _list(
    '/v1/account/devices',
    'devices',
  )).map(AccountDevice.fromJson).toList();
  Future<List<Json>> sessions() => _list('/v1/account/sessions', 'sessions');
  Future<List<Json>> events() => _list('/v1/account/events', 'events');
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
    final generation = _generation;
    final result = await mutate('/v1/auth/reauth', {
      'password': password,
      if (totp != null && totp.isNotEmpty) 'totp': totp,
      if (recoveryCode != null && recoveryCode.isNotEmpty)
        'recoveryCode': recoveryCode,
    });
    _checkIdentity(generation);
    if (result['ok'] != true) {
      uncertain = true;
      error = 'response_unknown';
      _changed();
      throw const AccountException('response_unknown', uncertain: true);
    }
    if (result['loginRequired'] == true) {
      await _clear();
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
    if (!['POST', 'DELETE'].contains(method)) {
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
      if (generation == _generation) await _clear();
    }
  });
  Future<void> forgetLocalLogin() => _clear();

  Future<T> _run<T>(Future<T> Function() action) async {
    if (_disposed) throw const AccountException('identity_changed');
    if (busy) throw const AccountException('request_in_progress');
    busy = true;
    error = null;
    _changed();
    try {
      return await action();
    } catch (e) {
      if (!_disposed &&
          !(e is AccountException && e.code == 'identity_changed')) {
        error = e is AccountException ? e.code : 'request_failed';
        if (e is AccountException && e.uncertain && profile != null) {
          uncertain = true;
        }
      }
      rethrow;
    } finally {
      busy = false;
      _changed();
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
    } catch (_) {
      _checkIdentity(generation);
      await _clear();
      rethrow;
    }
  }

  Future<void> _acceptTokens(Json data, int generation) async {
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
    uncertain = false;
    _changed();
  }

  Future<Json> _request(
    String method,
    String path, {
    Json? body,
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
    final request = http.Request(method, config.apiOrigin.resolve(path))
      ..followRedirects = false;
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
      await _clear();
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

  Future<void> _clear() async {
    ++_generation;
    _accessToken = null;
    _refreshToken = null;
    profile = null;
    _expiresAt = DateTime.fromMillisecondsSinceEpoch(0);
    uncertain = false;
    error = null;
    _changed();
    await _storage(() => store.delete(_storageKey));
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    _client.close();
    super.dispose();
  }
}
