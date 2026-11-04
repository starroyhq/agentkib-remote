import 'dart:async';
import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

final _config = AppConfig(
  apiOrigin: Uri.https('api.example.test'),
  accountOrigin: Uri.https('account.example.test'),
  clientId: 'agentkib-remote-ios',
);
const _password = 'Synthetic verification phrase 549!';
const _username = 'synthetic_user';
final _challenge = {
  'requiresTotp': true,
  'challengeToken': 'c' * 43,
  'expiresIn': 300,
};
final _tokens = {
  'accessToken': 'a' * 43,
  'refreshToken': 'r' * 43,
  'expiresIn': 600,
  'account': {
    'id': 'synthetic-account',
    'username': _username,
    'deviceCount': 0,
    'deviceLimit': 3,
    'totpEnabled': true,
  },
};
http.Response _response(Object value, [int status = 200]) =>
    http.Response(jsonEncode(value), status);
Matcher _failure(String code) =>
    isA<AccountException>().having((error) => error.code, 'code', code);

void main() {
  AccountRepository repository(
    MemorySecrets store,
    FutureOr<http.Response> Function(http.Request) handler,
  ) {
    final value = AccountRepository(
      config: _config,
      store: store,
      client: MockClient((request) async => await handler(request)),
    );
    addTearDown(value.dispose);
    return value;
  }

  test(
    'password proof stays in memory and completion sends no credentials',
    () async {
      final store = MemorySecrets();
      final requests = <Map>[];
      final account = repository(store, (request) {
        requests.add(jsonDecode(request.body) as Map);
        return _response(requests.length == 1 ? _challenge : _tokens);
      });
      await account.login(username: _username, password: _password);
      expect(account.needsLoginVerification, isTrue);
      expect(account.profile, isNull);
      expect(store.values, isEmpty);
      expect(requests.single, {
        'clientId': _config.clientId,
        'username': _username,
        'password': _password,
      });
      await account.verifyLogin(totp: '123456');
      expect(requests.last, {
        'clientId': _config.clientId,
        'challengeToken': 'c' * 43,
        'totp': '123456',
      });
      expect(account.needsLoginVerification, isFalse);
      expect(account.profile!.username, _username);
      expect(store.values.values.single, isNot(contains('challengeToken')));
      expect(store.values.values.single, isNot(contains(_password)));
    },
  );

  test('a rejected code keeps proof for a new manual verification', () async {
    var calls = 0;
    final account = repository(MemorySecrets(), (_) {
      ++calls;
      return _response(
        calls == 1
            ? _challenge
            : calls == 2
            ? {'error': 'invalid_totp'}
            : _tokens,
        calls == 2 ? 401 : 200,
      );
    });
    await account.login(username: _username, password: _password);
    await expectLater(
      account.verifyLogin(totp: '111111'),
      throwsA(_failure('invalid_totp')),
    );
    expect(account.needsLoginVerification, isTrue);
    expect(calls, 2);
    await account.verifyLogin(totp: '222222');
    expect(calls, 3);
    expect(account.profile, isNotNull);
  });

  test('expired service proof is withdrawn and never resent', () async {
    var calls = 0;
    final account = repository(MemorySecrets(), (_) {
      ++calls;
      return _response(
        calls == 1 ? _challenge : {'error': 'login_challenge_expired'},
        calls == 1 ? 200 : 401,
      );
    });
    await account.login(username: _username, password: _password);
    await expectLater(
      account.verifyLogin(totp: '111111'),
      throwsA(_failure('login_challenge_expired')),
    );
    expect(account.needsLoginVerification, isFalse);
    await expectLater(
      account.verifyLogin(totp: '222222'),
      throwsA(_failure('login_challenge_expired')),
    );
    expect(calls, 2);
  });

  test(
    'lost completion withdraws proof without writing or repeating it',
    () async {
      final store = MemorySecrets();
      var calls = 0;
      final account = repository(store, (_) {
        ++calls;
        if (calls == 1) return _response(_challenge);
        throw http.ClientException('synthetic lost response');
      });
      await account.login(username: _username, password: _password);
      await expectLater(
        account.verifyLogin(totp: '111111'),
        throwsA(_failure('network_unknown')),
      );
      expect(account.needsLoginVerification, isFalse);
      expect(account.profile, isNull);
      expect(store.values, isEmpty);
      await expectLater(
        account.verifyLogin(totp: '222222'),
        throwsA(_failure('login_challenge_expired')),
      );
      expect(calls, 2);
    },
  );

  test(
    'cancel between steps rejects completion without another HTTP request',
    () async {
      var calls = 0;
      final account = repository(MemorySecrets(), (_) {
        ++calls;
        return _response(_challenge);
      });
      await account.login(username: _username, password: _password);
      await account.cancelAuthentication();
      expect(account.needsLoginVerification, isFalse);
      await expectLater(
        account.verifyLogin(totp: '123456'),
        throwsA(_failure('login_challenge_expired')),
      );
      expect(calls, 1);
    },
  );

  test('a canceled password response cannot install a new proof', () async {
    final response = Completer<http.Response>();
    final account = repository(MemorySecrets(), (_) => response.future);
    final login = account.login(username: _username, password: _password);
    final assertion = expectLater(login, throwsA(_failure('identity_changed')));
    await account.cancelAuthentication();
    response.complete(_response(_challenge));
    await assertion;
    expect(account.needsLoginVerification, isFalse);
    expect(account.profile, isNull);
  });

  test('a canceled completion cannot replace a newer accepted login', () async {
    final response = Completer<http.Response>();
    final store = MemorySecrets();
    var calls = 0;
    final account = repository(store, (_) {
      ++calls;
      if (calls == 1) return _response(_challenge);
      if (calls == 2) return response.future;
      return _response({
        ..._tokens,
        'account': {
          ..._tokens['account']! as Map,
          'id': 'new-account',
          'username': 'new_user',
        },
      });
    });
    await account.login(username: _username, password: _password);
    final completion = account.verifyLogin(totp: '123456');
    final assertion = expectLater(
      completion,
      throwsA(_failure('identity_changed')),
    );
    await account.cancelAuthentication();
    await account.login(username: 'new_user', password: _password);
    response.complete(_response(_tokens));
    await assertion;
    expect(account.profile!.username, 'new_user');
    expect(account.needsLoginVerification, isFalse);
    expect(store.values, hasLength(1));
  });

  test(
    'malformed or mixed challenge responses cannot create a login',
    () async {
      for (final data in [
        {..._challenge, 'challengeToken': 'invalid'},
        {..._challenge, 'challengeToken': 'c' * 32},
        {..._challenge, 'challengeToken': 'c' * 44},
        {..._challenge, 'expiresIn': 0},
        {..._challenge, 'expiresIn': 301},
        {..._challenge, 'expiresIn': 1.5},
        {..._challenge, 'accessToken': 'a' * 43},
        {..._challenge, 'account': _tokens['account']},
      ]) {
        final store = MemorySecrets();
        final account = repository(store, (_) => _response(data));
        await expectLater(
          account.login(username: _username, password: _password),
          throwsA(_failure('response_unknown')),
        );
        expect(account.needsLoginVerification, isFalse);
        expect(account.profile, isNull);
        expect(store.values, isEmpty);
      }
    },
  );

  test(
    'recovery is refused for reauthentication and cannot end this session',
    () async {
      var calls = 0;
      final account = repository(MemorySecrets(), (_) {
        ++calls;
        return _response(_tokens);
      });
      await account.login(username: _username, password: _password);
      await expectLater(
        account.reauthenticate(password: _password, recoveryCode: 'r' * 32),
        throwsA(_failure('invalid_credentials')),
      );
      expect(calls, 1);
      expect(account.profile, isNotNull);
    },
  );
}
