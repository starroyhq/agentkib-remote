import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_mobile/account/account_repository.dart';
import 'package:agentkib_mobile/core/config.dart';
import 'package:agentkib_mobile/core/secret_store.dart';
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

void main() {
  test(
    'Dart mobile login, refresh, account security and logout against real backend',
    () async {
      final source = Platform.environment['AGENTKIB_BACKEND_SOURCE'];
      if (source == null || source.isEmpty) {
        fail(
          'Set AGENTKIB_BACKEND_SOURCE to the existing backend checkout with its mobile adaptation.',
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
      final browserHttp = http.Client();
      addTearDown(browserHttp.close);
      final store = _MemorySecrets();
      final config = AppConfig(
        development: true,
        apiOrigin: origin,
        accountOrigin: Uri.parse('https://account.example.test'),
        clientId: 'agentkib-mobile-ios-dev',
        callback: Uri.parse('com.agentkib.mobile.dev://auth/callback'),
      );
      Future<String> browser(Uri url, String scheme) async {
        expect(url.origin, config.accountOrigin.origin);
        expect(scheme, 'com.agentkib.mobile.dev');
        // Emulate only the system browser handoff. All auth requests use the
        // real HTTP router, PKCE checks, password hasher and Accounts service.
        final headers = {
          'origin': config.accountOrigin.origin,
          'x-agentkib-request': '1',
          'content-type': 'application/json',
        };
        final login = await browserHttp.post(
          origin.resolve('/v1/auth/login'),
          headers: headers,
          body: jsonEncode({
            'username': 'synthetic_mobile',
            'password': 'Synthetic integration phrase 842!',
          }),
        );
        expect(login.statusCode, 200);
        final cookie = login.headers['set-cookie']!.split(';').first;
        final params = Uri.splitQueryString(
          url.fragment.substring('/native?'.length),
        );
        final authorize = await browserHttp.post(
          origin.resolve('/v1/auth/native/authorize'),
          headers: {...headers, 'cookie': cookie},
          body: jsonEncode(params),
        );
        expect(authorize.statusCode, 200);
        return (jsonDecode(authorize.body) as Map)['redirectUri'] as String;
      }

      final first = AccountRepository(
        config: config,
        store: store,
        browser: browser,
      );
      addTearDown(first.dispose);
      await first.login();
      expect(first.profile!.username, 'synthetic_mobile');
      expect(await first.devices(), isEmpty);
      final sessions = await first.sessions();
      expect(
        sessions.where((item) => item['kind'] == 'mobile').single['clientId'],
        config.clientId,
      );
      final beforeRotation = store.values.values.single;
      // A second repository models process restart and exercises real token rotation.
      final restored = AccountRepository(
        config: config,
        store: store,
        browser: browser,
      );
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
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
