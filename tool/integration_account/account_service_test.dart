import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/secret_store.dart';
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

Future<({Uri origin, Map credentials})> _backend() async {
  final source = Platform.environment['AGENTKIB_BACKEND_SOURCE'];
  if (source == null || source.isEmpty) {
    fail(
      'Set AGENTKIB_BACKEND_SOURCE to the existing backend checkout with its remote adaptation.',
    );
  }
  final process = await Process.start('node', [
    'tool/integration_account/start.mjs',
    source,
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
  expect(ready['event'], 'ready');
  final origin = Uri.parse(ready['origin'] as String);
  final credentials =
      jsonDecode(await File(ready['credentials'] as String).readAsString())
          as Map;
  return (origin: origin, credentials: credentials);
}

void main() {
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
    'native signup, login, rotation, security, recovery reset and logout against real backend',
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
      // A second repository models process restart and exercises real token rotation.
      final restored = AccountRepository(config: config, store: store);
      addTearDown(restored.dispose);
      await restored.initialize();
      expect(restored.profile!.username, 'synthetic_mobile');
      expect(store.values.values.single == beforeRotation, false);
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
      expect(
        (await restored.events()).any(
          (entry) => entry['type'] == 'mobile_login',
        ),
        true,
      );
      await restored.logout();
      expect(restored.profile, isNull);
      expect(store.values, isEmpty);
      await restored.resetPassword(
        username: 'synthetic_mobile',
        password: 'Changed synthetic integration phrase 952!',
        recoveryCode: recoveryCodes.first,
      );
      expect(restored.profile, isNull);
      await restored.login(
        username: 'synthetic_mobile',
        password: 'Changed synthetic integration phrase 952!',
        recoveryCode: recoveryCodes[1],
      );
      final regenerated = await restored.mutate('/v1/account/recovery-codes');
      expect((regenerated['recoveryCodes'] as List).length, 10);
      await restored.logout();
      expect(store.values, isEmpty);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
