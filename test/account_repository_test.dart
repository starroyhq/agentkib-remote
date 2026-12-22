import 'dart:async';
import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/secret_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class MemorySecretStore implements SecretStore {
  final values = <String, String>{};
  Future<String?> Function(String key)? onRead;
  Future<void> Function(String key, String value)? onWrite;
  Future<void> Function(String key)? onDelete;
  @override
  Future<String?> read(String key) async =>
      onRead != null ? onRead!(key) : values[key];
  @override
  Future<void> write(String key, String value) async {
    if (onWrite != null) await onWrite!(key, value);
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (onDelete != null) await onDelete!(key);
    values.remove(key);
  }
}

final config = AppConfig(
  apiOrigin: Uri.parse('https://api.example.test'),
  accountOrigin: Uri.parse('https://account.example.test'),
  clientId: 'agentkib-remote-ios',
);
String get storageKey =>
    'account.v1.${sha256.convert(utf8.encode('${config.apiOrigin}|${config.clientId}'))}';
String token(String character) => character * 43;
Json account([String id = 'account_a']) => {
  'id': id,
  'username': id,
  'deviceCount': 0,
  'deviceLimit': 3,
  'totpEnabled': false,
};
Json tokens({
  String id = 'account_a',
  String access = 'a',
  String refresh = 'r',
  int expires = 600,
  bool recovery = false,
}) => {
  'accessToken': token(access),
  'refreshToken': token(refresh),
  'expiresIn': expires,
  if (recovery) 'refreshRecovery': true,
  'account': account(id),
};
http.Response response(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);
Json payload(http.Request request) =>
    Map<String, Object?>.from(jsonDecode(request.body) as Map);
bool isLogin(http.Request request) =>
    request.url.path == '/v1/auth/native/login';
List<String> recoveryCodes() =>
    List.generate(10, (index) => index.toRadixString(16).padLeft(32, '0'));

Matcher failure(String code) =>
    isA<AccountException>().having((error) => error.code, 'code', code);
AccountRepository repository(
  MemorySecretStore store,
  FutureOr<http.Response> Function(http.Request) handler,
) {
  final result = AccountRepository(
    config: config,
    store: store,
    client: MockClient((request) async => handler(request)),
  );
  addTearDown(result.dispose);
  return result;
}

void main() {
  test(
    'diagnostic login retires before logout is sent and only once',
    () async {
      const session = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
      final requestStarted = Completer<void>(),
          reply = Completer<http.Response>();
      final paths = <String>[];
      final repo = repository(MemorySecretStore(), (request) {
        paths.add(request.url.path);
        if (isLogin(request)) return response(tokens());
        if (request.url.path == '/v1/account/sessions') {
          return response({
            'sessions': [
              {'id': session, 'current': true},
            ],
          });
        }
        expect(request.url.path, '/v1/auth/logout');
        expect(request.method, 'POST');
        requestStarted.complete();
        return reply.future;
      });
      final boundaries = <int>[];
      final subscription = repo.diagnosticLoginBoundaries.listen((_) {
        boundaries.add(repo.diagnosticLogin.generation);
      });
      addTearDown(subscription.cancel);

      await repo.login(username: 'account_a', password: 'example-password');
      expect(repo.diagnosticLogin.sessionId, isNull);
      expect(paths, ['/v1/auth/native/login']);
      await repo.currentSessionId();
      expect(repo.diagnosticLogin.sessionId, session);

      final logout = repo.logout();
      await requestStarted.future;
      expect(repo.profile?.id, 'account_a');
      expect(boundaries, [1, 2]);
      expect(repo.diagnosticLogin.accountId, isNull);
      expect(repo.diagnosticLogin.signedOut, isFalse);

      reply.complete(response({'ok': true}));
      await logout;
      expect(repo.diagnosticLogin.signedOut, isTrue);
      expect(boundaries, [1, 2]);
    },
  );

  test(
    'a failed initial login leaves confirmed sign-out in the same diagnostic generation',
    () async {
      final store = MemorySecretStore();
      final repo = repository(store, (request) {
        expect(isLogin(request), isTrue);
        return response(tokens());
      });
      expect(repo.diagnosticLogin.signedOut, isFalse);
      await repo.initialize();
      expect(repo.diagnosticLogin.signedOut, isTrue);
      final before = repo.diagnosticLogin;

      store.onWrite = (_, _) async =>
          throw StateError('synthetic store write failure');
      await expectLater(
        repo.login(username: 'account_a', password: 'example-password'),
        throwsA(failure('secure_storage_unavailable')),
      );
      expect(repo.diagnosticLogin, before);
    },
  );

  test(
    'push status reads only this login and requires a boolean relay fact',
    () async {
      Json status = {
        'available': true,
        'registered': true,
        'liveActivities': true,
      };
      var calls = 0;
      final repo = repository(MemorySecretStore(), (request) {
        if (isLogin(request)) return response(tokens());
        expect(request.url.path, '/v1/account/push');
        expect(request.method, 'GET');
        expect(request.headers['authorization'], 'Bearer ${token('a')}');
        expect(request.body, isEmpty);
        ++calls;
        return response(status);
      });
      await repo.login(username: 'account_a', password: 'example-password');
      expect(await repo.readLiveActivityStartTokenPresence(), isTrue);
      status = {'available': true, 'registered': true, 'liveActivities': false};
      expect(await repo.readLiveActivityStartTokenPresence(), isFalse);
      status = {'available': true, 'registered': false};
      expect(await repo.readLiveActivityStartTokenPresence(), isFalse);
      status = {
        'available': true,
        'registered': true,
        'liveActivities': 'not-a-boolean',
      };
      await expectLater(
        repo.readLiveActivityStartTokenPresence(),
        throwsA(failure('invalid_response')),
      );
      expect(calls, 4);
    },
  );

  test(
    'native login sends credentials only to the fixed API without web credentials',
    () async {
      final store = MemorySecretStore();
      final repo = repository(store, (request) {
        expect(request.method, 'POST');
        expect(
          request.url,
          Uri.parse('https://api.example.test/v1/auth/native/login'),
        );
        expect(request.followRedirects, false);
        for (final name in ['authorization', 'cookie', 'origin']) {
          expect(
            request.headers.keys.map((key) => key.toLowerCase()),
            isNot(contains(name)),
          );
        }
        expect(payload(request), {
          'clientId': config.clientId,
          'username': 'account_a',
          'password': 'synthetic password',
          'totp': '123456',
        });
        return response(tokens());
      });
      await repo.login(
        username: 'account_a',
        password: 'synthetic password',
        totp: '123456',
      );
      expect(repo.profile!.id, 'account_a');
      final saved = jsonDecode(store.values[storageKey]!) as Map;
      expect(saved['refreshToken'], token('r'));
      expect(saved['accessToken'], token('a'));
      expect(saved['refreshRecovery'], false);
      expect(saved['rotating'], false);
      expect(saved['account'], account());
      expect(saved['accessExpiresAt'], isA<int>());
      for (final secret in ['synthetic password', '123456']) {
        expect(store.values[storageKey], isNot(contains(secret)));
      }
      await expectLater(
        repo.login(username: 'account_a', password: 'synthetic password'),
        throwsA(failure('account_already_signed_in')),
      );
    },
  );

  test('production repository rejects unknown or development clients', () {
    for (final id in [
      'unknown',
      'agentkib-remote-ios-dev',
      'agentkib-remote-android-dev',
    ]) {
      expect(
        () => AccountRepository(
          config: AppConfig(
            apiOrigin: config.apiOrigin,
            accountOrigin: config.accountOrigin,
            clientId: id,
          ),
          store: MemorySecretStore(),
        ),
        throwsArgumentError,
      );
    }
  });

  test(
    'config safely sends client ID in query without a credential body',
    () async {
      final repo = repository(MemorySecretStore(), (request) {
        expect(request.method, 'GET');
        expect(request.url.path, '/v1/auth/native/config');
        expect(request.url.queryParameters, {'clientId': config.clientId});
        expect(request.body, isEmpty);
        expect(request.headers['authorization'], isNull);
        return response({
          'nativePasswordAuth': true,
          'signup': {'enabled': true, 'requiresCode': false},
        });
      });
      final result = await repo.nativeAuthConfig();
      expect(result.signupEnabled, isTrue);
      expect(repo.profile, isNull);
    },
  );

  test(
    'absent or unsupported native config requires a service update',
    () async {
      for (final result in [
        http.Response('Not Found', 404),
        http.Response('<html>Account website</html>', 200),
        response({'error': 'authentication_required'}, 401),
        response({'error': 'origin_denied'}, 403),
        response({'error': 'method_not_allowed'}, 405),
        response({
          'nativePasswordAuth': true,
          'signup': {'enabled': true, 'requiresCode': true},
        }),
        response({
          'nativePasswordAuth': false,
          'signup': {'enabled': true, 'requiresCode': true},
        }),
        response({
          'nativePasswordAuth': true,
          'signup': {'enabled': 'yes', 'requiresCode': true},
        }),
      ]) {
        final repo = repository(MemorySecretStore(), (_) => result);
        await expectLater(
          repo.nativeAuthConfig(),
          throwsA(failure('native_auth_unavailable')),
        );
      }
    },
  );

  test(
    'credential rejections are not mistaken for an unsupported service',
    () async {
      for (final code in ['invalid_credentials', 'authentication_required']) {
        final repo = repository(
          MemorySecretStore(),
          (_) => response({'error': code}, 401),
        );
        await expectLater(
          repo.login(username: 'account_a', password: 'wrong password'),
          throwsA(failure(code)),
        );
      }
      for (final result in [
        response({'error': 'invalid_client'}, 403),
        response({'error': 'rate_limited'}, 429),
      ]) {
        final repo = repository(MemorySecretStore(), (_) => result);
        await expectLater(
          repo.nativeAuthConfig(),
          throwsA(
            isA<AccountException>().having(
              (error) => error.code,
              'code',
              isNot('native_auth_unavailable'),
            ),
          ),
        );
      }
    },
  );

  test(
    'login rejects recovery codes before dispatch and retains legacy TOTP compatibility',
    () async {
      var requests = 0;
      final repo = repository(MemorySecretStore(), (request) {
        requests++;
        expect(payload(request)['totp'], '123456');
        expect(payload(request).containsKey('recoveryCode'), isFalse);
        return response(tokens());
      });
      await expectLater(
        repo.login(
          username: 'account_a',
          password: 'synthetic password',
          totp: '123456',
          recoveryCode: recoveryCodes().first,
        ),
        throwsA(failure('invalid_credentials')),
      );
      expect(requests, 0);
      await expectLater(
        repo.login(
          username: 'account_a',
          password: 'synthetic password',
          recoveryCode: recoveryCodes().first,
        ),
        throwsA(failure('invalid_credentials')),
      );
      expect(requests, 0);
      await repo.login(
        username: 'account_a',
        password: 'synthetic password',
        totp: '123456',
      );
      expect(requests, 1);
    },
  );

  test(
    'signup installs one mobile session and returns recovery codes only in memory',
    () async {
      final store = MemorySecretStore();
      var requests = 0;
      final repo = repository(store, (request) {
        requests++;
        expect(request.url.path, '/v1/auth/native/signup');
        expect(payload(request), {
          'clientId': config.clientId,
          'username': 'account_a',
          'password': 'synthetic password',
        });
        return response({...tokens(), 'recoveryCodes': recoveryCodes()}, 201);
      });
      final codes = await repo.signup(
        username: 'account_a',
        password: 'synthetic password',
      );
      expect(codes, recoveryCodes());
      expect(requests, 1);
      expect(repo.profile!.id, 'account_a');
      expect(store.values[storageKey], isNot(contains(codes.first)));
      final generation = repo.identityGeneration;
      await repo.cancelAuthentication();
      expect(repo.profile!.id, 'account_a');
      expect(repo.identityGeneration, generation);
    },
  );

  test(
    'signup rejects incomplete recovery response without installing tokens',
    () async {
      for (final codes in [
        null,
        <String>[],
        ['not a recovery code'],
        List.filled(10, token('r')),
        List.filled(10, 'a' * 32),
        [...recoveryCodes().take(9), 123],
      ]) {
        final store = MemorySecretStore();
        var requests = 0;
        final repo = repository(store, (request) {
          requests++;
          expect(payload(request).containsKey('signupCode'), isFalse);
          return response({...tokens(), 'recoveryCodes': codes}, 201);
        });
        await expectLater(
          repo.signup(username: 'account_a', password: 'synthetic password'),
          throwsA(
            isA<AccountException>()
                .having((error) => error.code, 'code', 'response_unknown')
                .having((error) => error.uncertain, 'uncertain', true),
          ),
        );
        expect(requests, 1);
        expect(repo.profile, isNull);
        expect(store.values, isEmpty);
      }
    },
  );

  test(
    'signup storage failure reports created-account uncertainty without durable credentials',
    () async {
      final store = MemorySecretStore();
      store.onWrite = (key, value) async {
        store.values[key] = value;
        throw StateError('write response lost');
      };
      final repo = repository(
        store,
        (_) => response({...tokens(), 'recoveryCodes': recoveryCodes()}, 201),
      );
      await expectLater(
        repo.signup(username: 'account_a', password: 'synthetic password'),
        throwsA(
          isA<AccountException>()
              .having(
                (error) => error.code,
                'code',
                'secure_storage_unavailable',
              )
              .having((error) => error.uncertain, 'uncertain', true),
        ),
      );
      expect(repo.profile, isNull);
      expect(store.values, isEmpty);
    },
  );

  test(
    'reset returns to signed-out state and sends no web or bearer credentials',
    () async {
      final store = MemorySecretStore();
      final repo = repository(store, (request) {
        expect(request.url.path, '/v1/auth/native/reset');
        expect(payload(request), {
          'clientId': config.clientId,
          'username': 'account_a',
          'password': 'new synthetic password',
          'recoveryCode': recoveryCodes().first,
        });
        expect(request.headers['authorization'], isNull);
        return response({'ok': true});
      });
      await repo.resetPassword(
        username: 'account_a',
        password: 'new synthetic password',
        recoveryCode: recoveryCodes().first,
      );
      expect(repo.profile, isNull);
      expect(store.values, isEmpty);
      expect(repo.error, isNull);
    },
  );

  test(
    'unknown signup and reset outcomes are never retried automatically',
    () async {
      for (final signup in [true, false]) {
        for (final kind in ['network', 'server', 'malformed', 'incomplete']) {
          var requests = 0;
          final repo = repository(MemorySecretStore(), (_) {
            requests++;
            switch (kind) {
              case 'network':
                throw http.ClientException('lost response');
              case 'server':
                return response({'error': 'account_storage_unavailable'}, 503);
              case 'malformed':
                return http.Response('<not-json>', 200);
              default:
                return response({});
            }
          });
          final result = signup
              ? repo.signup(
                  username: 'account_a',
                  password: 'synthetic password',
                )
              : repo.resetPassword(
                  username: 'account_a',
                  password: 'new synthetic password',
                  recoveryCode: recoveryCodes().first,
                );
          await expectLater(
            result,
            throwsA(
              isA<AccountException>().having(
                (error) => error.uncertain,
                'uncertain',
                true,
              ),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          expect(requests, 1);
          expect(repo.profile, isNull);
        }
      }
    },
  );

  test(
    'duplicate submissions fail locally while an authentication request is pending',
    () async {
      final entered = Completer<void>(), reply = Completer<http.Response>();
      var requests = 0;
      final repo = repository(MemorySecretStore(), (_) {
        requests++;
        entered.complete();
        return reply.future;
      });
      final first = repo.signup(
        username: 'account_a',
        password: 'synthetic password',
      );
      await entered.future;
      await expectLater(
        repo.signup(username: 'account_a', password: 'synthetic password'),
        throwsA(failure('request_in_progress')),
      );
      await expectLater(
        repo.login(username: 'account_a', password: 'synthetic password'),
        throwsA(failure('request_in_progress')),
      );
      reply.complete(
        response({...tokens(), 'recoveryCodes': recoveryCodes()}, 201),
      );
      await first;
      expect(requests, 1);
    },
  );

  test(
    'a canceled secure write is deleted before new authentication storage and cannot clear its busy state',
    () async {
      final store = MemorySecretStore();
      final writeEntered = Completer<void>(), releaseWrite = Completer<void>();
      final secondEntered = Completer<void>(),
          secondReply = Completer<http.Response>();
      store.onWrite = (_, value) async {
        if ((jsonDecode(value) as Map)['refreshToken'] == token('r')) {
          writeEntered.complete();
          await releaseWrite.future;
        }
      };
      var calls = 0;
      final repo = repository(store, (_) {
        if (++calls == 1) return response(tokens());
        secondEntered.complete();
        return secondReply.future;
      });
      final first = repo.login(
        username: 'account_a',
        password: 'synthetic password',
      );
      final assertion = expectLater(
        first,
        throwsA(failure('identity_changed')),
      );
      await writeEntered.future;
      final canceled = repo.cancelAuthentication();
      final second = repo.login(
        username: 'account_b',
        password: 'other password',
      );
      await secondEntered.future;
      releaseWrite.complete();
      await Future.wait([canceled, assertion]);
      expect(repo.busy, isTrue);
      expect(repo.error, isNull);
      expect(store.values, isEmpty);
      secondReply.complete(
        response(tokens(id: 'account_b', access: 'b', refresh: 's')),
      );
      await second;
      expect(repo.profile!.id, 'account_b');
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'cancel cleanup failure is observable and writes a startup invalidation marker',
    () async {
      final store = MemorySecretStore();
      final written = Completer<void>(), release = Completer<void>();
      store.onWrite = (_, value) async {
        if ((jsonDecode(value) as Map)['refreshToken'] != null) {
          written.complete();
          await release.future;
        }
      };
      store.onDelete = (_) async =>
          throw PlatformException(code: 'storage_error');
      final repo = repository(store, (_) => response(tokens()));
      final first = repo.login(
        username: 'account_a',
        password: 'synthetic password',
      );
      final assertion = expectLater(
        first,
        throwsA(failure('identity_changed')),
      );
      await written.future;
      final canceled = repo.cancelAuthentication();
      release.complete();
      await Future.wait([canceled, assertion]);
      expect(repo.error, 'secure_storage_unavailable');
      expect(repo.profile, isNull);
      expect(repo.busy, isFalse);
      expect(jsonDecode(store.values[storageKey]!), {'rotating': true});
      store.onDelete = null;
      store.onWrite = null;
      var requests = 0;
      final reopened = repository(store, (_) {
        requests++;
        return response(tokens());
      });
      await reopened.initialize();
      expect(requests, 0);
      expect(reopened.profile, isNull);
      expect(store.values, isEmpty);
    },
  );

  test(
    'cancel does not claim deletion when both storage cleanup operations fail',
    () async {
      final store = MemorySecretStore();
      final written = Completer<void>(), release = Completer<void>();
      store.onWrite = (_, value) async {
        if ((jsonDecode(value) as Map)['refreshToken'] != null) {
          written.complete();
          await release.future;
        } else {
          throw PlatformException(code: 'storage_error');
        }
      };
      store.onDelete = (_) async =>
          throw PlatformException(code: 'storage_error');
      final repo = repository(store, (_) => response(tokens()));
      final assertion = expectLater(
        repo.login(username: 'account_a', password: 'synthetic password'),
        throwsA(failure('identity_changed')),
      );
      await written.future;
      final canceled = repo.cancelAuthentication();
      release.complete();
      await Future.wait([canceled, assertion]);
      expect(repo.profile, isNull);
      expect(repo.busy, isFalse);
      expect(repo.error, 'secure_storage_unavailable');
      // The storage refused both cleanup attempts. Preserve the visible failure;
      // do not assert that a credential known to remain was deleted.
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('r'));
    },
  );

  test(
    'signup cleanup platform errors remain typed and preserve account creation uncertainty',
    () async {
      final store = MemorySecretStore();
      store.onWrite = (key, value) async {
        store.values[key] = value;
        throw PlatformException(code: 'storage_write_error');
      };
      store.onDelete = (_) async =>
          throw PlatformException(code: 'storage_delete_error');
      final repo = repository(
        store,
        (_) => response({...tokens(), 'recoveryCodes': recoveryCodes()}, 201),
      );
      await expectLater(
        repo.signup(username: 'account_a', password: 'synthetic password'),
        throwsA(
          isA<AccountException>()
              .having(
                (error) => error.code,
                'code',
                'secure_storage_unavailable',
              )
              .having((error) => error.uncertain, 'uncertain', true),
        ),
      );
      expect(repo.error, 'secure_storage_unavailable');
      expect(repo.profile, isNull);
      expect(repo.busy, isFalse);
    },
  );

  test(
    'a new accepted login clears a prior canceled cleanup failure',
    () async {
      final store = MemorySecretStore();
      final written = Completer<void>(), release = Completer<void>();
      final secondEntered = Completer<void>(),
          secondReply = Completer<http.Response>();
      store.onWrite = (_, value) async {
        if ((jsonDecode(value) as Map)['refreshToken'] == token('r')) {
          written.complete();
          await release.future;
        }
      };
      store.onDelete = (_) async =>
          throw PlatformException(code: 'storage_error');
      var requests = 0;
      final repo = repository(store, (_) {
        if (++requests == 1) return response(tokens());
        secondEntered.complete();
        return secondReply.future;
      });
      final assertion = expectLater(
        repo.login(username: 'account_a', password: 'synthetic password'),
        throwsA(failure('identity_changed')),
      );
      await written.future;
      final canceled = repo.cancelAuthentication();
      final next = repo.login(
        username: 'account_b',
        password: 'other password',
      );
      await secondEntered.future;
      release.complete();
      await Future.wait([canceled, assertion]);
      expect(repo.busy, isTrue);
      expect(repo.error, 'secure_storage_unavailable');
      secondReply.complete(
        response(tokens(id: 'account_b', access: 'b', refresh: 's')),
      );
      await next;
      expect(repo.profile!.id, 'account_b');
      expect(repo.error, isNull);
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'canceling signup or password reset discards its late success',
    () async {
      for (final signup in [true, false]) {
        final entered = Completer<void>(), reply = Completer<http.Response>();
        final store = MemorySecretStore();
        final repo = repository(store, (_) {
          entered.complete();
          return reply.future;
        });
        final work = signup
            ? repo.signup(username: 'account_a', password: 'synthetic password')
            : repo.resetPassword(
                username: 'account_a',
                password: 'new synthetic password',
                recoveryCode: recoveryCodes().first,
              );
        final assertion = expectLater(
          work,
          throwsA(failure('identity_changed')),
        );
        await entered.future;
        await repo.cancelAuthentication();
        reply.complete(
          response(
            signup
                ? {...tokens(), 'recoveryCodes': recoveryCodes()}
                : {'ok': true},
          ),
        );
        await assertion;
        expect(repo.error, isNull);
        expect(repo.profile, isNull);
        expect(store.values, isEmpty);
      }
    },
  );

  test(
    'malformed token and profile responses cannot become a durable login',
    () async {
      for (final change in <Json>[
        {'accessToken': ''},
        {'refreshToken': 'bad token'},
        {'expiresIn': 0},
        {'expiresIn': 601},
        {'expiresIn': 1.5},
        {
          'account': {...account(), 'id': ''},
        },
        {
          'account': {...account(), 'totpEnabled': 'yes'},
        },
        {
          'account': {...account(), 'deviceCount': -1},
        },
      ]) {
        final store = MemorySecretStore();
        final repo = repository(
          store,
          (_) => response({...tokens(), ...change}),
        );
        await expectLater(
          repo.login(username: 'account_a', password: 'synthetic password'),
          throwsA(failure('invalid_response')),
        );
        expect(repo.profile, isNull);
        expect(store.values, isEmpty);
      }
    },
  );

  test(
    'concurrent reads rotate refresh exactly once after persisting the marker',
    () async {
      final store = MemorySecretStore();
      var rotations = 0;
      final refreshEntered = Completer<void>(),
          refreshReply = Completer<http.Response>();
      final repo = repository(store, (request) {
        if (isLogin(request) || request.url.path == '/v1/auth/token') {
          final body = payload(request);
          if (isLogin(request)) {
            return response(tokens(expires: 1));
          }
          rotations++;
          expect(body['clientId'], config.clientId);
          expect(body['refreshToken'], token('r'));
          final saved = jsonDecode(store.values[storageKey]!) as Map;
          expect(saved['rotating'], true);
          expect(saved['refreshToken'], token('r'));
          expect(saved['account'], account());
          refreshEntered.complete();
          return refreshReply.future;
        }
        expect(request.headers['authorization'], 'Bearer ${token('b')}');
        return response(
          request.url.path.endsWith('sessions')
              ? {'sessions': <Json>[]}
              : {'events': <Json>[]},
        );
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      final first = repo.sessions(), second = repo.events();
      await refreshEntered.future;
      expect(rotations, 1);
      refreshReply.complete(response(tokens(access: 'b', refresh: 's')));
      await Future.wait([first, second]);
      expect(rotations, 1);
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'legacy pending refresh is sealed without replaying the saved credential',
    () async {
      final store = MemorySecretStore()
        ..values[storageKey] = jsonEncode({
          'rotating': true,
          'refreshToken': token('r'),
        });
      var calls = 0;
      final repo = repository(store, (_) {
        calls++;
        return response(tokens());
      });
      await repo.initialize();
      expect(calls, 0);
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('r'));
      expect(repo.needsReauthentication, true);
      expect(repo.profile, isNull);
      expect(repo.error, 'authentication_required');
    },
  );

  test(
    'legacy uncertain refresh keeps identity and seals its credential without replay',
    () async {
      final store = MemorySecretStore();
      var rotations = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) {
          return response(tokens(expires: 1));
        }
        rotations++;
        throw http.ClientException('lost response');
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      await expectLater(repo.sessions(), throwsA(failure('network_unknown')));
      expect(jsonDecode(store.values[storageKey]!)['rotating'], true);
      expect(repo.profile!.id, 'account_a');
      expect(repo.needsReauthentication, true);
      await expectLater(
        repo.sessions(),
        throwsA(failure('authentication_required')),
      );
      expect(rotations, 1);
    },
  );

  test(
    'a secure-storage failure after rotation preserves the original recovery journal',
    () async {
      final store = MemorySecretStore();
      final repo = repository(
        store,
        (request) => response(
          isLogin(request)
              ? tokens(expires: 1, recovery: true)
              : tokens(access: 'b', refresh: 's', recovery: true),
        ),
      );
      await repo.login(username: 'account_a', password: 'synthetic password');
      store.onWrite = (_, value) async {
        if ((jsonDecode(value) as Map)['refreshToken'] == token('s')) {
          throw StateError('storage failed');
        }
      };
      await expectLater(
        repo.sessions(),
        throwsA(failure('secure_storage_unavailable')),
      );
      expect(repo.profile!.id, 'account_a');
      final journal = jsonDecode(store.values[storageKey]!) as Map;
      expect(journal['refreshToken'], token('r'));
      expect(journal['rotating'], true);
      expect(journal['refreshRequestId'], matches(r'^[A-Za-z0-9_-]{43}$'));
      expect(repo.needsReauthentication, false);
    },
  );

  test(
    'a late initialization read cannot replace credentials from a new login',
    () async {
      final store = MemorySecretStore();
      final read = Completer<String?>(), entered = Completer<void>();
      store.onRead = (_) {
        entered.complete();
        return read.future;
      };
      var refreshes = 0;
      final repo = repository(store, (request) {
        if (payload(request)['grantType'] == 'refresh_token') refreshes++;
        return response(tokens(id: 'account_b', access: 'b', refresh: 's'));
      });
      final initialized = repo.initialize();
      await entered.future;
      final loggedIn = repo.login(
        username: 'account_a',
        password: 'synthetic password',
      );
      read.complete(
        jsonEncode({'refreshToken': token('r'), 'rotating': false}),
      );
      await Future.wait([initialized, loggedIn]);
      expect(refreshes, 0);
      expect(repo.profile!.id, 'account_b');
      expect(repo.error, isNull);
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'canceling authentication discards late results and allows a new flow',
    () async {
      for (final oldStatus in [200, 401, 503]) {
        final store = MemorySecretStore();
        final entered = Completer<void>(), reply = Completer<http.Response>();
        var calls = 0;
        final repo = repository(store, (_) {
          if (++calls == 1) {
            entered.complete();
            return reply.future;
          }
          return response(tokens(id: 'account_b', access: 'b', refresh: 's'));
        });
        final first = repo.login(
          username: 'account_a',
          password: 'synthetic password',
        );
        final assertion = expectLater(
          first,
          throwsA(failure('identity_changed')),
        );
        await entered.future;
        await repo.cancelAuthentication();
        expect(repo.busy, isFalse);
        await repo.login(username: 'account_b', password: 'other password');
        await repo.cancelAuthentication();
        reply.complete(
          response(
            oldStatus == 200 ? tokens() : {'error': 'invalid_credentials'},
            oldStatus,
          ),
        );
        await assertion;
        expect(repo.profile!.id, 'account_b');
        expect(repo.error, isNull);
        expect(repo.busy, isFalse);
        expect(
          jsonDecode(store.values[storageKey]!)['refreshToken'],
          token('s'),
        );
      }
    },
  );

  test(
    'old reads and errors cannot return data or clear a subsequent account',
    () async {
      for (final oldStatus in [200, 401, 503]) {
        final store = MemorySecretStore();
        final entered = Completer<void>(), reply = Completer<http.Response>();
        var logins = 0;
        final repo = repository(store, (request) {
          if (isLogin(request)) {
            return response(
              ++logins == 1
                  ? tokens()
                  : tokens(id: 'account_b', access: 'b', refresh: 's'),
            );
          }
          entered.complete();
          return reply.future;
        });
        await repo.login(username: 'account_a', password: 'synthetic password');
        final read = repo.devices();
        final assertion = expectLater(
          read,
          throwsA(failure('identity_changed')),
        );
        await entered.future;
        await repo.forgetLocalLogin();
        await repo.login(username: 'account_a', password: 'synthetic password');
        reply.complete(
          response(
            oldStatus == 200
                ? {'devices': <Json>[]}
                : {'error': 'authentication_required'},
            oldStatus,
          ),
        );
        await assertion;
        expect(repo.profile!.id, 'account_b');
        expect(repo.error, isNull);
        expect(
          jsonDecode(store.values[storageKey]!)['refreshToken'],
          token('s'),
        );
      }
    },
  );

  test(
    'a late refresh neither sends its queued read as the new account nor deletes its login',
    () async {
      final store = MemorySecretStore();
      final entered = Completer<void>(), reply = Completer<http.Response>();
      var logins = 0, reads = 0;
      final repo = repository(store, (request) {
        if (!isLogin(request) && request.url.path != '/v1/auth/token') {
          reads++;
          return response({'devices': <Json>[]});
        }
        if (isLogin(request)) {
          return response(
            ++logins == 1
                ? tokens(expires: 1)
                : tokens(id: 'account_b', access: 'b', refresh: 's'),
          );
        }
        entered.complete();
        return reply.future;
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      final read = repo.devices();
      final assertion = expectLater(read, throwsA(failure('identity_changed')));
      await entered.future;
      await repo.forgetLocalLogin();
      await repo.login(username: 'account_a', password: 'synthetic password');
      reply.complete(response(tokens(access: 'c', refresh: 't')));
      await assertion;
      expect(reads, 0);
      expect(repo.profile!.id, 'account_b');
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'in-flight secure writes are ordered before forgetting and a subsequent login',
    () async {
      final store = MemorySecretStore();
      final writeEntered = Completer<void>(), releaseWrite = Completer<void>();
      var logins = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) {
          return response(
            ++logins == 1
                ? tokens(expires: 1)
                : tokens(id: 'account_b', access: 'b', refresh: 's'),
          );
        }
        return response(tokens(access: 'c', refresh: 't'));
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      store.onWrite = (_, value) async {
        if ((jsonDecode(value) as Map)['refreshToken'] == token('t')) {
          writeEntered.complete();
          await releaseWrite.future;
        }
      };
      final read = repo.devices();
      final assertion = expectLater(read, throwsA(failure('identity_changed')));
      await writeEntered.future;
      final forget = repo.forgetLocalLogin();
      final login = repo.login(
        username: 'account_a',
        password: 'synthetic password',
      );
      releaseWrite.complete();
      await Future.wait([assertion, forget, login]);
      expect(repo.profile!.id, 'account_b');
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'a delayed 401 for the previous access token does not revoke a completed rotation',
    () async {
      final store = MemorySecretStore();
      final entered = Completer<void>(), reply = Completer<http.Response>();
      final repo = repository(store, (request) {
        if (isLogin(request) || request.url.path == '/v1/auth/token') {
          return response(
            isLogin(request)
                ? tokens(expires: 31)
                : tokens(access: 'b', refresh: 's'),
          );
        }
        if (request.url.path.endsWith('devices')) {
          if (!entered.isCompleted) {
            entered.complete();
            return reply.future;
          }
          expect(request.headers['authorization'], 'Bearer ${token('b')}');
          return response({'devices': <Json>[]});
        }
        return response({'events': <Json>[]});
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      final read = repo.devices();
      final assertion = expectLater(read, completion(isEmpty));
      await entered.future;
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await repo.events();
      reply.complete(response({'error': 'authentication_required'}, 401));
      await assertion;
      expect(repo.profile!.id, 'account_a');
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'unknown account writes lock later mutations until an explicit successful read',
    () async {
      for (final serverFailure in [false, true]) {
        final store = MemorySecretStore();
        var writes = 0;
        final repo = repository(store, (request) {
          if (isLogin(request)) return response(tokens());
          if (request.method == 'GET') return response(account());
          writes++;
          if (serverFailure) {
            return response({'error': 'account_storage_unavailable'}, 503);
          }
          throw http.ClientException('lost write result');
        });
        await repo.login(username: 'account_a', password: 'synthetic password');
        await expectLater(
          repo.mutate('/v1/account/password', {
            'password': 'synthetic password',
          }),
          throwsA(
            isA<AccountException>().having(
              (error) => error.uncertain,
              'uncertain',
              true,
            ),
          ),
        );
        expect(repo.uncertain, true);
        await expectLater(
          repo.mutate('/v1/account/recovery-codes'),
          throwsA(failure('outcome_unconfirmed')),
        );
        expect(writes, 1);
        await repo.refresh();
        expect(repo.uncertain, false);
      }
    },
  );

  test(
    'legacy reauthentication can require a fresh login; malformed success is not trusted',
    () async {
      for (final valid in [false, true]) {
        final store = MemorySecretStore();
        final repo = repository(
          store,
          (request) => response(
            isLogin(request)
                ? tokens()
                : valid
                ? {'ok': true, 'loginRequired': true}
                : {},
          ),
        );
        await repo.login(username: 'account_a', password: 'synthetic password');
        if (valid) {
          expect(await repo.reauthenticate(password: 'test password'), false);
          expect(repo.profile, isNull);
          expect(store.values, isEmpty);
        } else {
          await expectLater(
            repo.reauthenticate(password: 'test password'),
            throwsA(failure('response_unknown')),
          );
          expect(repo.uncertain, true);
        }
      }
    },
  );

  test(
    'logout clears local login even when the remote revocation outcome is unknown',
    () async {
      final store = MemorySecretStore();
      var logouts = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) return response(tokens());
        logouts++;
        throw http.ClientException('lost logout response');
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      await expectLater(repo.logout(), throwsA(failure('network_unknown')));
      expect(logouts, 1);
      expect(repo.profile, isNull);
      expect(store.values, isEmpty);
      expect(repo.uncertain, false);
    },
  );

  test(
    'an unstructured refresh rejection preserves the journal and cached identity',
    () async {
      final store = MemorySecretStore();
      final repo = repository(
        store,
        (request) => isLogin(request)
            ? response(tokens())
            : http.Response('Unauthorized', 401),
      );
      await repo.login(username: 'account_a', password: 'synthetic password');
      await expectLater(repo.events(), throwsA(failure('response_unknown')));
      expect(repo.profile!.id, 'account_a');
      expect(repo.needsReauthentication, true);
      expect(jsonDecode(store.values[storageKey]!)['rotating'], true);
    },
  );

  test('profile refresh rejects an unexpected account identity', () async {
    final store = MemorySecretStore();
    final repo = repository(
      store,
      (request) => response(isLogin(request) ? tokens() : account('account_b')),
    );
    await repo.login(username: 'account_a', password: 'synthetic password');
    await expectLater(repo.refresh(), throwsA(failure('identity_changed')));
    expect(repo.profile, isNull);
    expect(store.values, isEmpty);
  });

  test(
    'a login storage failure cannot leave credentials for the next launch',
    () async {
      final store = MemorySecretStore();
      store.onWrite = (key, value) async {
        store.values[key] = value;
        throw StateError('write completed but result was unavailable');
      };
      final repo = repository(store, (_) => response(tokens()));
      await expectLater(
        repo.login(username: 'account_a', password: 'synthetic password'),
        throwsA(failure('secure_storage_unavailable')),
      );
      expect(repo.profile, isNull);
      expect(store.values, isEmpty);
    },
  );

  test(
    'damaged saved credentials are removed without contacting the server',
    () async {
      final store = MemorySecretStore()..values[storageKey] = 'invalid JSON';
      var requests = 0;
      final repo = repository(store, (_) {
        requests++;
        return response(tokens());
      });
      await repo.initialize();
      expect(requests, 0);
      expect(repo.profile, isNull);
      expect(repo.error, 'authentication_required');
      expect(store.values, isEmpty);
    },
  );

  test(
    'late failure to read startup storage cannot affect a new login',
    () async {
      final store = MemorySecretStore();
      final entered = Completer<void>(), saved = Completer<String?>();
      store.onRead = (_) {
        entered.complete();
        return saved.future;
      };
      final repo = repository(store, (_) => response(tokens()));
      final initialized = repo.initialize();
      await entered.future;
      final loggedIn = repo.login(
        username: 'account_a',
        password: 'synthetic password',
      );
      saved.completeError(StateError('read failed'));
      await Future.wait([initialized, loggedIn]);
      expect(repo.profile!.id, 'account_a');
      expect(repo.error, isNull);
    },
  );
  test(
    'account computers carry their name and are renamable only when the service reports names',
    () async {
      final named = 'a' * 32, legacy = 'b' * 32;
      Json device(String id, {Object? name, bool withName = true}) => {
        'deviceId': id,
        'controlHost': '$id.control.remote.agentkib.com',
        'online': true,
        'revoked': false,
        if (withName) 'name': name,
      };
      final requests = <http.Request>[];
      final repo = repository(MemorySecretStore(), (request) {
        if (isLogin(request)) return response(tokens());
        requests.add(request);
        if (request.method == 'PATCH') {
          if (payload(request)['name'] == '') {
            return response({'error': 'invalid_name'}, 400);
          }
          return response(device(named, name: 'Studio (2)'));
        }
        return response({
          'devices': [
            device(named, name: 'Studio'),
            device(legacy, withName: false),
            device('c' * 32),
          ],
        });
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      final devices = await repo.devices();
      expect(devices.map((d) => d.name), ['Studio', null, null]);
      expect(devices.map((d) => d.renamable), [true, false, true]);
      final renamed = await repo.renameDevice(named, 'Studio');
      expect(renamed.name, 'Studio (2)');
      final patch = requests.last;
      expect(patch.method, 'PATCH');
      expect(patch.url.path, '/v1/account/devices/$named');
      expect(patch.headers['Authorization'], 'Bearer ${token('a')}');
      expect(payload(patch), {'name': 'Studio'});
      await expectLater(
        repo.renameDevice(named, ''),
        throwsA(failure('invalid_name')),
      );
      expect(repo.uncertain, false);
      await expectLater(
        repo.renameDevice('../x', 'Studio'),
        throwsArgumentError,
      );
    },
  );

  test(
    'account session lookup survives token rotation and clears with cloud names at logout',
    () async {
      const first = '11111111-1111-4111-8111-111111111111';
      const second = '22222222-2222-4222-8222-222222222222';
      final deviceId = 'a' * 32;
      var logins = 0, sessions = 0, rotations = 0;
      final repo = repository(MemorySecretStore(), (request) {
        if (isLogin(request)) {
          ++logins;
          // A short-lived token forces the normal serialized rotation path
          // on the next authenticated request without waiting on wall time.
          return response(tokens(expires: 1));
        }
        if (request.url.path == '/v1/auth/token') {
          ++rotations;
          return response(tokens(expires: 1));
        }
        if (request.url.path == '/v1/account/sessions') {
          ++sessions;
          return response({
            'sessions': [
              {'id': logins == 1 ? first : second, 'current': true},
            ],
          });
        }
        if (request.url.path == '/v1/account/devices') {
          return response({
            'devices': [
              {
                'deviceId': deviceId,
                'controlHost': '$deviceId.control.remote.agentkib.com',
                'name': 'Cloud studio',
              },
            ],
          });
        }
        if (request.url.path == '/v1/auth/logout') {
          return response({'ok': true});
        }
        throw StateError('Unexpected synthetic account request');
      });
      final endings = <bool>[];
      final subscription = repo.loginEndings.listen(endings.add);
      addTearDown(subscription.cancel);
      await repo.login(username: 'account_a', password: 'synthetic password');
      expect(await repo.currentSessionId(), first);
      await repo.devices();
      expect(rotations, 2);
      expect(await repo.currentSessionId(), first);
      expect(sessions, 1);
      expect(repo.hasDeviceDirectory, isTrue);
      expect(repo.cachedDevices.single.name, 'Cloud studio');

      await repo.logout();
      await Future<void>.delayed(Duration.zero);
      expect(endings, [true]);
      expect(repo.cachedDevices, isEmpty);
      expect(repo.hasDeviceDirectory, isFalse);
      expect(await repo.currentSessionId(), isNull);
      await repo.login(username: 'account_a', password: 'synthetic password');
      expect(await repo.currentSessionId(), second);
      expect(sessions, 2);
    },
  );

  test(
    'a late session lookup cannot migrate to a new login of the same account',
    () async {
      final lateSession = Completer<http.Response>();
      var reads = 0;
      final repo = repository(MemorySecretStore(), (request) {
        if (isLogin(request)) return response(tokens());
        if (request.url.path == '/v1/account/sessions') {
          return ++reads == 1
              ? lateSession.future
              : response({
                  'sessions': [
                    {
                      'id': '22222222-2222-4222-8222-222222222222',
                      'current': true,
                    },
                  ],
                });
        }
        throw StateError('Unexpected synthetic account request');
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      final oldRead = repo.currentSessionId();
      final rejected = expectLater(
        oldRead,
        throwsA(failure('identity_changed')),
      );
      await Future<void>.delayed(Duration.zero);
      await repo.forgetLocalLogin();
      await repo.login(username: 'account_a', password: 'synthetic password');
      lateSession.complete(
        response({
          'sessions': [
            {'id': '11111111-1111-4111-8111-111111111111', 'current': true},
          ],
        }),
      );
      await rejected;
      expect(
        await repo.currentSessionId(),
        '22222222-2222-4222-8222-222222222222',
      );
      expect(reads, 2);
    },
  );

  for (final rejectedRefresh in [false, true]) {
    test(
      'only a confirmed refresh rejection ends the login (rejected=$rejectedRefresh)',
      () async {
        final repo = repository(MemorySecretStore(), (request) {
          if (isLogin(request)) return response(tokens(expires: 1));
          if (request.url.path == '/v1/auth/token') {
            if (rejectedRefresh) {
              return response({'error': 'authentication_required'}, 401);
            }
            throw http.ClientException('Synthetic refresh response lost');
          }
          throw StateError('A failed refresh must not dispatch account reads');
        });
        final endings = <bool>[];
        final subscription = repo.loginEndings.listen(endings.add);
        addTearDown(subscription.cancel);
        await repo.login(username: 'account_a', password: 'synthetic password');
        await expectLater(repo.refresh(), throwsA(isA<AccountException>()));
        await Future<void>.delayed(Duration.zero);
        expect(repo.profile?.id, rejectedRefresh ? null : 'account_a');
        expect(endings, rejectedRefresh ? [true] : isEmpty);
        if (rejectedRefresh) expect(await repo.currentSessionId(), isNull);
        expect(repo.cachedDevices, isEmpty);
      },
    );
  }

  test(
    'a refused authenticated read ends the active login exactly once',
    () async {
      final repo = repository(MemorySecretStore(), (request) {
        if (isLogin(request)) return response(tokens());
        return response({'error': 'authentication_required'}, 401);
      });
      final endings = <bool>[];
      final subscription = repo.loginEndings.listen(endings.add);
      addTearDown(subscription.cancel);
      await repo.login(username: 'account_a', password: 'synthetic password');
      await expectLater(repo.refresh(), throwsA(isA<AccountException>()));
      await Future<void>.delayed(Duration.zero);
      expect(endings, [true]);
      expect(repo.profile, isNull);
      await repo.forgetLocalLogin();
      await Future<void>.delayed(Duration.zero);
      expect(endings, [true]);
    },
  );

  test(
    'startup restores cached identity before an offline account read finishes',
    () async {
      final store = MemorySecretStore();
      final signedIn = repository(
        store,
        (_) => response(tokens(recovery: true)),
      );
      await signedIn.login(
        username: 'account_a',
        password: 'synthetic password',
      );
      final readStarted = Completer<void>(),
          readReply = Completer<http.Response>();
      var rotations = 0;
      final reopened = repository(store, (request) {
        if (request.url.path == '/v1/auth/token') rotations++;
        readStarted.complete();
        return readReply.future;
      });
      final restoring = reopened.initialize();
      await readStarted.future;
      expect(reopened.restoring, true);
      expect(reopened.profile!.id, 'account_a');
      expect(reopened.sessionGeneration, 0);
      readReply.completeError(http.ClientException('Synthetic offline read'));
      await restoring;
      expect(reopened.restoring, false);
      expect(reopened.profile!.id, 'account_a');
      expect(reopened.error, 'network_unknown');
      expect(rotations, 0);
      expect(jsonDecode(store.values[storageKey]!)['rotating'], false);
    },
  );

  test(
    'legacy stable refresh credentials migrate to a recoverable full snapshot',
    () async {
      final store = MemorySecretStore()
        ..values[storageKey] = jsonEncode({
          'refreshToken': token('r'),
          'rotating': false,
        });
      var rotations = 0;
      final repo = repository(store, (request) {
        if (request.url.path == '/v1/auth/token') {
          rotations++;
          expect(payload(request).containsKey('refreshRequestId'), false);
          return response(tokens(access: 'b', refresh: 's', recovery: true));
        }
        return response(account());
      });
      await repo.initialize();
      expect(rotations, 1);
      expect(repo.profile!.id, 'account_a');
      final saved = jsonDecode(store.values[storageKey]!) as Map;
      expect(saved['refreshRecovery'], true);
      expect(saved['accessToken'], token('b'));
      expect(saved['account'], account());
    },
  );

  test(
    'a lost recoverable refresh keeps identity and only reuses its persisted request ID on the next read',
    () async {
      final store = MemorySecretStore();
      final requests = <Json>[];
      var reads = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) {
          return response(tokens(expires: 1, recovery: true));
        }
        if (request.url.path == '/v1/auth/token') {
          final body = payload(request);
          requests.add(body);
          final journal = jsonDecode(store.values[storageKey]!) as Map;
          expect(journal['refreshToken'], token('r'));
          expect(journal['refreshRequestId'], body['refreshRequestId']);
          expect(journal['rotating'], true);
          if (requests.length == 1) {
            throw http.ClientException('Synthetic lost refresh');
          }
          return response(tokens(access: 'b', refresh: 's', recovery: true));
        }
        reads++;
        return response({'events': <Json>[]});
      });
      final endings = <bool>[];
      final subscription = repo.loginEndings.listen(endings.add);
      addTearDown(subscription.cancel);
      await repo.login(username: 'account_a', password: 'synthetic password');
      final identity = repo.identityGeneration,
          session = repo.sessionGeneration;
      await expectLater(repo.events(), throwsA(failure('network_unknown')));
      await Future<void>.delayed(Duration.zero);
      expect(requests, hasLength(1));
      expect(reads, 0);
      expect(repo.profile!.id, 'account_a');
      expect(repo.needsReauthentication, false);
      expect(repo.uncertain, false);
      expect(repo.identityGeneration, identity);
      expect(repo.sessionGeneration, session);
      expect(endings, isEmpty);
      await repo.events();
      expect(requests, hasLength(2));
      expect(requests[0]['refreshRequestId'], matches(r'^[A-Za-z0-9_-]{43}$'));
      expect(requests[1], requests[0]);
      expect(reads, 1);
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
      expect(jsonDecode(store.values[storageKey]!)['rotating'], false);
      expect(
        jsonDecode(store.values[storageKey]!).containsKey('refreshRequestId'),
        false,
      );
    },
  );

  test(
    'a restarted repository recovers an interrupted rotation with the same original token and ID',
    () async {
      final store = MemorySecretStore();
      Json? pending;
      final first = repository(store, (request) {
        if (isLogin(request)) {
          return response(tokens(expires: 1, recovery: true));
        }
        pending = payload(request);
        throw http.ClientException(
          'Synthetic committed rotation with lost response',
        );
      });
      await first.login(username: 'account_a', password: 'synthetic password');
      await expectLater(first.events(), throwsA(failure('network_unknown')));
      var rotations = 0;
      final reopened = repository(store, (request) {
        if (request.url.path == '/v1/auth/token') {
          rotations++;
          expect(payload(request), pending);
          return response(
            tokens(access: 'b', refresh: 's', expires: 73, recovery: true),
          );
        }
        expect(request.headers['authorization'], 'Bearer ${token('b')}');
        return response(account());
      });
      await reopened.initialize();
      expect(rotations, 1);
      expect(reopened.profile!.id, 'account_a');
      expect(reopened.error, isNull);
      final saved = jsonDecode(store.values[storageKey]!) as Map;
      expect(saved['refreshToken'], token('s'));
      final lifetime =
          (saved['accessExpiresAt'] as int) -
          DateTime.now().millisecondsSinceEpoch;
      expect(lifetime, inInclusiveRange(70000, 73000));
    },
  );

  test(
    'an ambiguous token storage replacement keeps the journal available for recovery',
    () async {
      final store = MemorySecretStore();
      final attempts = <Json>[];
      final repo = repository(store, (request) {
        if (isLogin(request)) {
          return response(tokens(expires: 1, recovery: true));
        }
        if (request.url.path == '/v1/auth/token') {
          attempts.add(payload(request));
          return response(tokens(access: 'b', refresh: 's', recovery: true));
        }
        return response({'events': <Json>[]});
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      store.onWrite = (_, value) async {
        if ((jsonDecode(value) as Map)['refreshToken'] == token('s')) {
          throw StateError('Synthetic storage replacement failure');
        }
      };
      await expectLater(
        repo.events(),
        throwsA(failure('secure_storage_unavailable')),
      );
      final journal = store.values[storageKey];
      expect(repo.profile!.id, 'account_a');
      expect((jsonDecode(journal!) as Map)['rotating'], true);
      store.onWrite = null;
      await repo.events();
      expect(attempts, hasLength(2));
      expect(attempts[1], attempts[0]);
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'a failed journal write never dispatches a refresh or clears the stable login',
    () async {
      final store = MemorySecretStore();
      var rotations = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) {
          return response(tokens(expires: 1, recovery: true));
        }
        if (request.url.path == '/v1/auth/token') rotations++;
        return response(tokens(access: 'b', refresh: 's', recovery: true));
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      final stable = store.values[storageKey];
      store.onWrite = (_, _) async =>
          throw StateError('Synthetic locked storage');
      await expectLater(
        repo.events(),
        throwsA(failure('secure_storage_unavailable')),
      );
      expect(rotations, 0);
      expect(repo.profile!.id, 'account_a');
      expect(repo.needsReauthentication, false);
      expect(store.values[storageKey], stable);
    },
  );

  test(
    'only explicit refresh rejection codes invalidate the durable login',
    () async {
      for (final code in [
        'invalid_grant',
        'session_revoked',
        'account_revoked',
        'account_disabled',
        'account_deleted',
        'authentication_required',
        'invalid_request',
      ]) {
        final store = MemorySecretStore();
        final repo = repository(
          store,
          (request) => isLogin(request)
              ? response(tokens(expires: 1, recovery: true))
              : response({'error': code}, 400),
        );
        await repo.login(username: 'account_a', password: 'synthetic password');
        await expectLater(repo.events(), throwsA(failure(code)));
        if (code == 'invalid_request') {
          expect(repo.profile!.id, 'account_a');
          expect(jsonDecode(store.values[storageKey]!)['rotating'], true);
        } else {
          expect(repo.profile, isNull);
          expect(store.values, isEmpty);
        }
      }
    },
  );

  test(
    'an old 401 waits for the pending rotation before safely reading back with its new access token',
    () async {
      final store = MemorySecretStore();
      final oldReadStarted = Completer<void>(),
          oldReadReply = Completer<http.Response>();
      final rotationStarted = Completer<void>(),
          rotationReply = Completer<http.Response>();
      var eventReads = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) {
          return response(tokens(expires: 31, recovery: true));
        }
        if (request.url.path == '/v1/account/events') {
          if (++eventReads == 1) {
            oldReadStarted.complete();
            return oldReadReply.future;
          }
          expect(request.headers['authorization'], 'Bearer ${token('b')}');
          return response({'events': <Json>[]});
        }
        if (request.url.path == '/v1/auth/token') {
          rotationStarted.complete();
          return rotationReply.future;
        }
        return response({'sessions': <Json>[]});
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      final oldRead = repo.events();
      await oldReadStarted.future;
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      final rotatingRead = repo.sessions();
      await rotationStarted.future;
      oldReadReply.complete(
        response({'error': 'authentication_required'}, 401),
      );
      await Future<void>.delayed(Duration.zero);
      expect(repo.profile!.id, 'account_a');
      expect(jsonDecode(store.values[storageKey]!)['rotating'], true);
      rotationReply.complete(
        response(tokens(access: 'b', refresh: 's', recovery: true)),
      );
      expect(await oldRead, isEmpty);
      expect(await rotatingRead, isEmpty);
      expect(eventReads, 2);
      expect(repo.profile!.id, 'account_a');
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'a 401 repairs access once without replaying account mutations',
    () async {
      final store = MemorySecretStore();
      var mutations = 0, rotations = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) return response(tokens(recovery: true));
        if (request.url.path == '/v1/auth/token') {
          rotations++;
          return response(tokens(access: 'b', refresh: 's', recovery: true));
        }
        if (request.method == 'POST') {
          mutations++;
          return response({'error': 'authentication_required'}, 401);
        }
        return response(account());
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      await expectLater(
        repo.mutate('/v1/account/recovery-codes'),
        throwsA(
          isA<AccountException>()
              .having((e) => e.code, 'code', 'authentication_required')
              .having((e) => e.uncertain, 'uncertain', true),
        ),
      );
      expect(mutations, 1);
      expect(rotations, 1);
      expect(repo.profile!.id, 'account_a');
      expect(repo.uncertain, true);
      await expectLater(
        repo.mutate('/v1/account/recovery-codes'),
        throwsA(failure('outcome_unconfirmed')),
      );
      expect(mutations, 1);
      await repo.refresh();
      expect(repo.uncertain, false);
    },
  );

  test(
    'a repeated read 401 does not discard a refresh credential the token endpoint accepted',
    () async {
      final store = MemorySecretStore();
      var rotations = 0, reads = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) return response(tokens(recovery: true));
        if (request.url.path == '/v1/auth/token') {
          rotations++;
          return response(tokens(access: 'b', refresh: 's', recovery: true));
        }
        reads++;
        return response({'error': 'authentication_required'}, 401);
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      await expectLater(
        repo.events(),
        throwsA(failure('authentication_required')),
      );
      expect(reads, 2);
      expect(rotations, 1);
      expect(repo.profile!.id, 'account_a');
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'an explicit replacement sign-in can replace a sealed legacy login without ending pairing first',
    () async {
      final store = MemorySecretStore();
      var logins = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) {
          return response(
            ++logins == 1
                ? tokens(expires: 1)
                : tokens(access: 'b', refresh: 's', recovery: true),
          );
        }
        throw http.ClientException('Synthetic legacy lost refresh');
      });
      final endings = <bool>[];
      final subscription = repo.loginEndings.listen(endings.add);
      addTearDown(subscription.cancel);
      await repo.login(username: 'account_a', password: 'synthetic password');
      await expectLater(repo.events(), throwsA(failure('network_unknown')));
      expect(repo.needsReauthentication, true);
      await repo.login(username: 'account_a', password: 'synthetic password');
      expect(repo.profile!.id, 'account_a');
      expect(repo.needsReauthentication, false);
      expect(endings, isEmpty);
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );

  test(
    'canceling verification of a sealed legacy login retains its original journal and cached identity',
    () async {
      final store = MemorySecretStore();
      var logins = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) {
          if (++logins == 1) return response(tokens(expires: 1));
          return response({
            'requiresTotp': true,
            'challengeToken': token('c'),
            'expiresIn': 180,
          });
        }
        throw http.ClientException('Synthetic legacy lost refresh');
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      await expectLater(repo.events(), throwsA(failure('network_unknown')));
      final journal = store.values[storageKey];
      await repo.login(username: 'account_a', password: 'synthetic password');
      expect(repo.needsLoginVerification, true);
      await repo.cancelAuthentication();
      expect(repo.needsLoginVerification, false);
      expect(repo.needsReauthentication, true);
      expect(repo.profile!.id, 'account_a');
      expect(store.values[storageKey], journal);
    },
  );

  test(
    'a failed replacement login write retains the sealed login and its recovery journal',
    () async {
      final store = MemorySecretStore();
      var logins = 0;
      final repo = repository(store, (request) {
        if (isLogin(request)) {
          return response(
            ++logins == 1
                ? tokens(expires: 1)
                : tokens(access: 'b', refresh: 's', recovery: true),
          );
        }
        throw http.ClientException('Synthetic legacy lost refresh');
      });
      await repo.login(username: 'account_a', password: 'synthetic password');
      await expectLater(repo.events(), throwsA(failure('network_unknown')));
      final journal = store.values[storageKey];
      final session = repo.sessionGeneration;
      store.onWrite = (_, value) async {
        if ((jsonDecode(value) as Map)['refreshToken'] == token('s')) {
          throw StateError('Synthetic replacement storage failure');
        }
      };
      await expectLater(
        repo.login(username: 'account_a', password: 'synthetic password'),
        throwsA(failure('secure_storage_unavailable')),
      );
      expect(repo.profile!.id, 'account_a');
      expect(repo.sessionGeneration, session);
      expect(repo.needsReauthentication, true);
      expect(store.values[storageKey], journal);
      store.onWrite = null;
      await repo.login(username: 'account_a', password: 'synthetic password');
      expect(repo.needsReauthentication, false);
      expect(jsonDecode(store.values[storageKey]!)['refreshToken'], token('s'));
    },
  );
}
