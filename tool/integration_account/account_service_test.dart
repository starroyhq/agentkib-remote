import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemorySecrets implements SecretStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  test(
    'native signup, login, rotation, security, recovery reset and logout against real backend',
    () async {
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
      expect(
        await output.moveNext().timeout(const Duration(seconds: 30)),
        true,
      );
      final ready = jsonDecode(output.current) as Map;
      expect(ready['event'], 'ready');
      final origin = Uri.parse(ready['origin'] as String);
      final credentials =
          jsonDecode(await File(ready['credentials'] as String).readAsString())
              as Map;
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
      expect(policy.signupRequiresCode, true);
      final recoveryCodes = await first.signup(
        username: 'synthetic_mobile',
        password: 'Synthetic integration phrase 842!',
        signupCode: credentials['signupCode'] as String,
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
