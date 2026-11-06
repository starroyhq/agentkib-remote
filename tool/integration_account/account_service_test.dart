import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/secret_store.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _MemorySecrets implements SecretStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// Delivers real requests and drops only the first committed refresh response.
class _LostRefreshTransport extends http.BaseClient {
  final _client = http.Client();
  final refreshIds = <String>[];
  bool dropNextRefresh = true;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bytes = await request.finalize().toBytes();
    final body = bytes.isEmpty ? null : jsonDecode(utf8.decode(bytes));
    final rotating = body is Map && body['grantType'] == 'refresh_token';
    if (rotating) refreshIds.add(body['refreshRequestId'] as String);
    final forwarded = http.Request(request.method, request.url)
      ..followRedirects = false
      ..headers.addAll(request.headers)
      ..bodyBytes = bytes;
    final response = await http.Response.fromStream(
      await _client.send(forwarded),
    );
    if (rotating && dropNextRefresh) {
      dropNextRefresh = false;
      throw http.ClientException(
        'Synthetic refresh response lost after real commit',
      );
    }
    var result = response.bodyBytes;
    if (request.url.path == '/v1/auth/native/login' &&
        response.statusCode == 200) {
      final tokens = jsonDecode(response.body) as Map;
      tokens['expiresIn'] =
          1; // Expire the local cache without waiting ten minutes.
      result = utf8.encode(jsonEncode(tokens));
    }
    return http.StreamedResponse(
      Stream.value(result),
      response.statusCode,
      headers: {...response.headers}..remove('content-length'),
    );
  }

  @override
  void close() => _client.close();
}

// The isolated service supplies this synthetic secret through its real setup
// route. Generate the same RFC 6238 code an authenticator would display.
String _totp(String secret, int step) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  var bits = 0, value = 0;
  final key = <int>[];
  for (final rune in secret.runes) {
    value = (value << 5) | alphabet.indexOf(String.fromCharCode(rune));
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      key.add((value >> bits) & 255);
    }
  }
  final counter = ByteData(8)..setUint64(0, step);
  final digest = Hmac(sha1, key).convert(counter.buffer.asUint8List()).bytes;
  final offset = digest.last & 15;
  final number =
      ((digest[offset] & 127) << 24) |
      (digest[offset + 1] << 16) |
      (digest[offset + 2] << 8) |
      digest[offset + 3];
  return (number % 1000000).toString().padLeft(6, '0');
}

Future<({Uri origin, Map credentials})> _backend({
  int monthlyLimitGB = 100,
  bool withDesktopHost = false,
}) async {
  final source = Platform.environment['AGENTKIB_BACKEND_SOURCE'];
  if (source == null || source.isEmpty) {
    fail(
      'Set AGENTKIB_BACKEND_SOURCE to the existing backend checkout with its remote adaptation.',
    );
  }
  if (withDesktopHost &&
      (Platform.environment['AGENTKIB_DESKTOP_SOURCE'] == null ||
          Platform.environment['AGENTKIB_DESKTOP_SOURCE']!.isEmpty)) {
    fail(
      'Set AGENTKIB_DESKTOP_SOURCE for the required real desktop account handshake.',
    );
  }
  final process = await Process.start('node', [
    'tool/integration_account/start.mjs',
    source,
    '$monthlyLimitGB',
    if (withDesktopHost) 'host',
  ]);
  final output = StreamIterator(
    process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
  );
  // Do not echo backend errors that might include request material.
  final errors = process.stderr.listen((_) {});
  addTearDown(() async {
    await process.stdin.close();
    try {
      await process.exitCode.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      process.kill();
    }
    await output.cancel();
    await errors.cancel();
  });
  expect(await output.moveNext().timeout(const Duration(seconds: 30)), true);
  final ready = jsonDecode(output.current) as Map;
  expect(
    ready['event'],
    'ready',
    reason:
        'The required real backend/desktop fixture must start with installed source dependencies.',
  );
  final origin = Uri.parse(ready['origin'] as String);
  final credentials =
      jsonDecode(await File(ready['credentials'] as String).readAsString())
          as Map;
  return (origin: origin, credentials: credentials);
}

/// Isolated HTTP fixture only. The protocol retains its original HTTPS URL,
/// Host, Origin and Cookie scope; only TCP goes to the local real host service.
/// This does not stand in for the separate inner-TLS/frps integration check.
class _FixtureHostTransport extends http.BaseClient {
  _FixtureHostTransport(this.origin, this.port);
  final Uri origin;
  final int port;
  final _client = http.Client();
  final paths = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    expect(request.url.origin, origin.origin);
    expect(
      request.headers['authorization'],
      isNull,
      reason: 'Cloud tokens never go to the host',
    );
    paths.add(request.url.path);
    final target = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: port,
      path: request.url.path,
      query: request.url.hasQuery ? request.url.query : null,
    );
    final forwarded = http.Request(request.method, target)
      ..followRedirects = false
      ..headers.addAll(request.headers)
      ..headers['host'] = request.url.authority
      ..bodyBytes = await request.finalize().toBytes();
    final response = await _client.send(forwarded);
    return http.StreamedResponse(
      response.stream,
      response.statusCode,
      headers: response.headers,
      request: request,
      contentLength: response.contentLength,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _client.close();
}

void main() {
  test(
    'real native refresh survives response loss and repository restart',
    () async {
      final backend = await _backend();
      final secrets = _MemorySecrets();
      final transport = _LostRefreshTransport();
      final config = AppConfig(
        development: true,
        apiOrigin: backend.origin,
        accountOrigin: Uri.parse('https://account.example.test'),
        clientId: 'agentkib-remote-ios-dev',
      );
      final owner = backend.credentials['owner'] as Map;
      final account = AccountRepository(
        config: config,
        store: secrets,
        client: transport,
      );
      final endings = <bool>[];
      final subscription = account.loginEndings.listen(endings.add);
      await account.login(
        username: owner['username'] as String,
        password: owner['password'] as String,
      );
      final accountId = account.profile!.id;
      await expectLater(account.refresh(), throwsA(isA<AccountException>()));
      expect(account.profile!.id, accountId);
      expect(endings, isEmpty);
      expect(transport.refreshIds, hasLength(1));
      final requestId = transport.refreshIds.single;
      expect(RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(requestId), isTrue);
      await subscription.cancel();
      account.dispose();
      // A new HTTP client and repository simulate a cold restart, retaining only secure storage.
      final nextTransport = _LostRefreshTransport()..dropNextRefresh = false;
      final restored = AccountRepository(
        config: config,
        store: secrets,
        client: nextTransport,
      );
      addTearDown(restored.dispose);
      await restored.initialize();
      expect(restored.profile!.id, accountId);
      expect(nextTransport.refreshIds, [requestId]);
      final session = await restored.currentSessionId();
      expect(session, isNotNull);
      await restored.refresh();
      expect(await restored.currentSessionId(), session);
      expect(
        nextTransport.refreshIds,
        hasLength(1),
        reason: 'Recovered access is reused',
      );
    },
  );

  test(
    'Dart pairs through the real host with real same-account cloud proof',
    () async {
      final backend = await _backend(withDesktopHost: true);
      final account = AccountRepository(
        config: AppConfig(
          development: true,
          apiOrigin: backend.origin,
          accountOrigin: Uri.parse('https://account.example.test'),
          clientId: 'agentkib-remote-ios-dev',
        ),
        store: _MemorySecrets(),
      );
      addTearDown(account.dispose);
      final owner = backend.credentials['owner'] as Map;
      await account.login(
        username: owner['username'] as String,
        password: owner['password'] as String,
      );
      final descriptor = backend.credentials['host'] as Map;
      final origin = Uri.parse(descriptor['controlOrigin'] as String);
      final transport = _FixtureHostTransport(
        origin,
        descriptor['port'] as int,
      );
      late AgentKibClient connection;
      final host = HostRepository(
        _MemorySecrets(),
        requireOfficialAccount: true,
        accountId: () => account.profile?.id,
        accountProof: (challenge) => account.deviceLoginProof(
          deviceId: challenge.deviceId,
          hostChallenge: challenge.hostChallenge,
        ),
        accountLogin: () async {
          final id = account.profile?.id,
              session = await account.currentSessionId();
          return id == null || session == null
              ? null
              : AccountLogin(accountId: id, sessionId: session);
        },
        clientFactory: (hostConnection, credentials, pending) =>
            connection = AgentKibClient(
              connection: hostConnection,
              credentialStore: credentials,
              pendingStore: pending,
              httpClient: transport,
            ),
      );
      addTearDown(host.dispose);
      Future<void>? ending;
      final subscription = account.loginEndings.listen((definite) {
        ending = host.endLogin(definite: definite);
      });
      addTearDown(subscription.cancel);
      await host.connect(origin.origin);
      expect(host.access!.accountLogin!.bound, isTrue);
      expect(
        host.access!.approved,
        isFalse,
        reason: 'Cloud login cannot grant remote pairing',
      );
      expect(host.saved, isEmpty);
      expect(transport.paths, contains('/api/web/v1/account-binding'));
      final code = descriptor['code'] as String;
      expect(RegExp(r'^\d{8}$').hasMatch(code), isTrue);
      final wrong = '${code.startsWith('0') ? '1' : '0'}${code.substring(1)}';
      await expectLater(
        host.pair(wrong, 'Synthetic remote phone'),
        throwsA(isA<ApiException>()),
      );
      await host.pair(code, 'Synthetic remote phone');
      expect(host.access!.approved, isTrue);
      expect(host.access!.accountLogin!.bound, isTrue);
      expect(host.catalog, isNotNull);
      expect(host.saved.single.authorized, isTrue);
      final pending = await connection.pendingControls();
      expect(pending, isEmpty);
      await account.logout();
      await ending;
      expect(host.saved.single.authorized, isFalse);
      expect(connection.accessState!.approved, isFalse);
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'monthly allowance and target-bound mobile proof against the real backend',
    () async {
      final backend = await _backend();
      final account = AccountRepository(
        config: AppConfig(
          development: true,
          apiOrigin: backend.origin,
          accountOrigin: Uri.parse('https://account.example.test'),
          clientId: 'agentkib-remote-ios-dev',
        ),
        store: _MemorySecrets(),
      );
      addTearDown(account.dispose);
      final owner = backend.credentials['owner'] as Map;
      await account.login(
        username: owner['username'] as String,
        password: owner['password'] as String,
      );
      final usage = await account.refreshRelayUsage();
      expect(usage!.limitBytes, 100000000000);
      expect(usage.usedBytes, 0);
      final devices = backend.credentials['devices'] as List;
      final computer = devices.first as Map;
      final proof = await account.deviceLoginProof(
        deviceId: computer['deviceId'] as String,
        hostChallenge: 'h' * 43,
      );
      final httpClient = http.Client();
      addTearDown(httpClient.close);
      final headers = {
        'content-type': 'application/json',
        'authorization': 'Bearer ${computer['credential']}',
      };
      final body = {
        'deviceId': computer['deviceId'],
        'code': proof.code,
        'codeVerifier': proof.codeVerifier,
        'hostChallenge': proof.hostChallenge,
        'redemptionId': proof.redemptionId,
      };
      Future<http.Response> redeem(Map<String, Object?> value) =>
          httpClient.post(
            backend.origin.resolve('/v1/device/login-proof/redeem'),
            headers: headers,
            body: jsonEncode(value),
          );
      expect(
        (await redeem({
          ...body,
          'codeVerifier': 'wrong-${'x' * 43}',
        })).statusCode,
        400,
      );
      final response = await redeem(body);
      expect(response.statusCode, 200);
      final binding = (jsonDecode(response.body) as Map)['binding'] as Map;
      expect(binding['accountId'], account.profile!.id);
      expect(binding['sessionId'], await account.currentSessionId());
      final retry = await redeem(body);
      expect(retry.statusCode, 200);
      expect((jsonDecode(retry.body) as Map)['binding'], binding);
      expect(
        (await redeem({
          ...body,
          'redemptionId': 'another-redemption-${'x' * 32}',
        })).statusCode,
        400,
      );
      final id = binding['id'];
      await account.logout();
      expect(account.relayUsage, isNull);
      final verified = await httpClient.post(
        backend.origin.resolve('/v1/device/login-bindings/verify'),
        headers: headers,
        body: jsonEncode({
          'deviceId': computer['deviceId'],
          'bindingIds': [id],
        }),
      );
      expect(verified.statusCode, 200);
      expect(
        ((jsonDecode(verified.body) as Map)['bindings'] as List)
            .single['active'],
        isFalse,
      );
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'changed global relay allowance reaches native clients without an App constant',
    () async {
      final backend = await _backend(monthlyLimitGB: 5);
      final account = AccountRepository(
        config: AppConfig(
          development: true,
          apiOrigin: backend.origin,
          accountOrigin: Uri.parse('https://account.example.test'),
          clientId: 'agentkib-remote-ios-dev',
        ),
        store: _MemorySecrets(),
      );
      addTearDown(account.dispose);
      final owner = backend.credentials['owner'] as Map;
      await account.login(
        username: owner['username'] as String,
        password: owner['password'] as String,
      );
      expect((await account.refreshRelayUsage())!.limitBytes, 5000000000);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'obsolete signup fields cannot change quota or mobile permissions',
    () async {
      final backend = await _backend();
      final client = http.Client();
      addTearDown(client.close);
      final response = await client.post(
        backend.origin.resolve('/v1/auth/native/signup'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({
          'clientId': 'agentkib-remote-ios-dev',
          'username': 'synthetic_legacy',
          'password': 'Synthetic legacy field phrase 642!',
          'signupCode': 'obsolete-field-is-not-a-credential',
          'deviceLimit': 999,
          'kind': 'desktop',
        }),
      );
      expect(response.statusCode, 201);
      final data = jsonDecode(response.body) as Map;
      expect((data['account'] as Map)['deviceLimit'], 3);
      final headers = {
        'content-type': 'application/json',
        'authorization': 'Bearer ${data['accessToken']}',
      };
      final sessions = await client.get(
        backend.origin.resolve('/v1/account/sessions'),
        headers: headers,
      );
      expect(sessions.statusCode, 200);
      expect(
        ((jsonDecode(sessions.body) as Map)['sessions'] as List).single['kind'],
        'mobile',
      );
      final registration = await client.post(
        backend.origin.resolve('/v1/account/devices'),
        headers: headers,
        body: jsonEncode({
          'registrationId': 'synthetic_registration_123',
          'credential': 'c' * 43,
        }),
      );
      expect(registration.statusCode, 403);
      expect(
        (jsonDecode(registration.body) as Map)['error'],
        'desktop_session_required',
      );
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'default open signup and shared computer names against the real backend',
    () async {
      final backend = await _backend();
      final config = AppConfig(
        development: true,
        apiOrigin: backend.origin,
        accountOrigin: Uri.parse('https://account.example.test'),
        clientId: 'agentkib-remote-ios-dev',
      );
      AccountRepository repository() {
        final value = AccountRepository(
          config: config,
          store: _MemorySecrets(),
        );
        addTearDown(value.dispose);
        return value;
      }

      final newcomer = repository();
      expect((await newcomer.nativeAuthConfig()).signupEnabled, isTrue);
      await newcomer.signup(
        username: 'synthetic_open',
        password: 'Synthetic open registration phrase 319!',
      );
      expect(newcomer.profile!.deviceLimit, 3);
      final owner = backend.credentials['owner'] as Map;
      final first = repository(), second = repository();
      for (final account in [first, second]) {
        await account.login(
          username: owner['username'] as String,
          password: owner['password'] as String,
        );
      }
      final devices = await first.devices();
      expect(devices.map((device) => device.name), [
        'Studio',
        'Studio (2)',
        null,
      ]);
      expect(devices.every((device) => device.renamable), isTrue);
      final renamed = await first.renameDevice(devices.last.id, '  Studio  ');
      expect(renamed.name, 'Studio (3)');
      expect(
        (await first.renameDevice(devices.last.id, 'Studio')).name,
        'Studio (3)',
      );
      expect((await second.devices()).last.name, 'Studio (3)');
      await second.renameDevice(devices.last.id, '工作电脑 🖥');
      expect((await first.devices()).last.name, '工作电脑 🖥');
      expect(
        first.computerAt(devices.last.connectionUri!.origin)!.name,
        '工作电脑 🖥',
      );
      await expectLater(
        newcomer.renameDevice(devices.last.id, 'Other account'),
        throwsA(
          isA<AccountException>().having(
            (error) => error.code,
            'code',
            'device_unavailable',
          ),
        ),
      );
      await expectLater(
        first.renameDevice(devices.last.id, ' '),
        throwsA(
          isA<AccountException>().having(
            (error) => error.code,
            'code',
            'invalid_name',
          ),
        ),
      );
      expect(
        (await first.events()).any(
          (event) => event['type'] == 'device_renamed',
        ),
        isTrue,
      );
      await first.logout();
      expect(first.cachedDevices, isEmpty);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'native signup, two-step login, rotation and recovery reset against real backend',
    () async {
      final backend = await _backend();
      final origin = backend.origin;
      final store = _MemorySecrets();
      final config = AppConfig(
        development: true,
        apiOrigin: origin,
        accountOrigin: Uri.parse('https://account.example.test'),
        clientId: 'agentkib-remote-ios-dev',
      );
      final first = AccountRepository(config: config, store: store);
      addTearDown(first.dispose);
      final policy = await first.nativeAuthConfig();
      expect(policy.signupEnabled, true);
      final recoveryCodes = await first.signup(
        username: 'synthetic_mobile',
        password: 'Synthetic integration phrase 842!',
      );
      expect(recoveryCodes.length, 10);
      expect(first.profile!.username, 'synthetic_mobile');
      expect(await first.devices(), isEmpty);
      final sessions = await first.sessions();
      expect(sessions.length, 1);
      expect(
        sessions.where((item) => item['kind'] == 'mobile').single['clientId'],
        config.clientId,
      );
      await first.logout();
      await first.login(
        username: 'synthetic_mobile',
        password: 'Synthetic integration phrase 842!',
      );
      final beforeRotation = store.values.values.single;
      // A cold restart reuses still-valid encrypted access instead of rotating solely for startup.
      final restored = AccountRepository(config: config, store: store);
      addTearDown(restored.dispose);
      await restored.initialize();
      expect(restored.profile!.username, 'synthetic_mobile');
      expect(store.values.values.single, beforeRotation);
      expect(
        await restored.reauthenticate(
          password: 'Synthetic integration phrase 842!',
        ),
        true,
      );
      final setup = await restored.mutate('/v1/account/totp', {
        'action': 'setup',
      });
      expect(setup['secret'] is String, true);
      final secret = setup['secret'] as String;
      // Enabling with the previous accepted time window leaves the current
      // code unused for the next sign-in, without waiting through a full step.
      if (DateTime.now().millisecondsSinceEpoch % 30000 > 29000) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      final step = DateTime.now().millisecondsSinceEpoch ~/ 30000;
      await restored.mutate('/v1/account/totp', {
        'action': 'enable',
        'code': _totp(secret, step - 1),
      });
      expect(
        (await restored.events()).any(
          (entry) => entry['type'] == 'mobile_login',
        ),
        true,
      );
      await restored.logout();
      expect(restored.profile, isNull);
      expect(store.values, isEmpty);
      await restored.login(
        username: 'synthetic_mobile',
        password: 'Synthetic integration phrase 842!',
      );
      expect(restored.needsLoginVerification, isTrue);
      expect(restored.profile, isNull);
      expect(store.values, isEmpty);
      final current = DateTime.now().millisecondsSinceEpoch ~/ 30000;
      final valid = _totp(secret, current);
      final neighboring = {
        for (final n in [current - 1, current, current + 1]) _totp(secret, n),
      };
      var wrong = '000000';
      for (var n = 0; neighboring.contains(wrong); n++) {
        wrong = n.toString().padLeft(6, '0');
      }
      await expectLater(
        restored.verifyLogin(totp: wrong),
        throwsA(
          isA<AccountException>().having(
            (error) => error.code,
            'code',
            'invalid_totp',
          ),
        ),
      );
      expect(restored.needsLoginVerification, isTrue);
      await restored.verifyLogin(totp: valid);
      expect(restored.profile!.totpEnabled, isTrue);
      expect(restored.needsLoginVerification, isFalse);
      await restored.logout();
      await restored.resetPassword(
        username: 'synthetic_mobile',
        password: 'Changed synthetic integration phrase 952!',
        recoveryCode: recoveryCodes.first,
      );
      expect(restored.profile, isNull);
      await restored.login(
        username: 'synthetic_mobile',
        password: 'Changed synthetic integration phrase 952!',
      );
      expect(restored.needsLoginVerification, isFalse);
      expect(restored.profile!.totpEnabled, isFalse);
      final regenerated = await restored.mutate('/v1/account/recovery-codes');
      expect((regenerated['recoveryCodes'] as List).length, 10);
      await restored.logout();
      expect(store.values, isEmpty);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
