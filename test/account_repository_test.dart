import 'dart:async';
import 'dart:convert';

import 'package:agentkib_mobile/account/account_repository.dart';
import 'package:agentkib_mobile/core/config.dart';
import 'package:agentkib_mobile/core/secret_store.dart';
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
  clientId: 'agentkib-mobile-ios',
  callback: Uri.parse('com.agentkib.mobile://auth/callback'),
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
}) => {
  'accessToken': token(access),
  'refreshToken': token(refresh),
  'expiresIn': expires,
  'account': account(id),
};
http.Response response(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);
Json payload(http.Request request) =>
    Map<String, Object?>.from(jsonDecode(request.body) as Map);
Map<String, String> parameters(Uri uri) =>
    Uri.splitQueryString(uri.fragment.substring('/native?'.length));
String callback(Uri uri) {
  final params = parameters(uri);
  return Uri.parse(params['redirectUri']!)
      .replace(queryParameters: {'state': params['state']!, 'code': token('c')})
      .toString();
}

Future<String> browser(Uri uri, String scheme) async => callback(uri);
Matcher failure(String code) =>
    isA<AccountException>().having((error) => error.code, 'code', code);
AccountRepository repository(
  MemorySecretStore store,
  FutureOr<http.Response> Function(http.Request) handler, {
  AuthenticationBrowser? openBrowser,
}) {
  final result = AccountRepository(
    config: config,
    store: store,
    client: MockClient((request) async => handler(request)),
    browser: openBrowser ?? browser,
  );
  addTearDown(result.dispose);
  return result;
}

void main() {
  test(
    'browser login binds PKCE, fixed callback and client ID without sending web credentials',
    () async {
      final store = MemorySecretStore();
      Uri? opened;
      final repo = repository(
        store,
        (request) {
          expect(request.method, 'POST');
          expect(request.url.path, '/v1/auth/token');
          expect(request.followRedirects, false);
          expect(
            request.headers.keys.map((key) => key.toLowerCase()),
            isNot(contains('authorization')),
          );
          expect(
            request.headers.keys.map((key) => key.toLowerCase()),
            isNot(contains('cookie')),
          );
          expect(
            request.headers.keys.map((key) => key.toLowerCase()),
            isNot(contains('origin')),
          );
          final body = payload(request), params = parameters(opened!);
          expect(body['clientId'], config.clientId);
          expect(body['redirectUri'], config.callback.toString());
          expect(body['grantType'], 'authorization_code');
          final challenge = base64UrlEncode(
            sha256.convert(ascii.encode(body['codeVerifier'] as String)).bytes,
          ).replaceAll('=', '');
          expect(challenge, params['codeChallenge']);
          expect(params['state']!.length, 43);
          return response(tokens());
        },
        openBrowser: (uri, scheme) async {
          opened = uri;
          expect(scheme, config.callback.scheme);
          return callback(uri);
        },
      );
      await repo.login();
      expect(repo.profile!.id, 'account_a');
      expect(jsonDecode(store.values[storageKey]!), {
        'refreshToken': token('r'),
        'rotating': false,
      });
      expect(store.values[storageKey], isNot(contains(token('a'))));
      await expectLater(
        repo.login(),
        throwsA(failure('account_already_signed_in')),
      );
    },
  );

  test(
    'canceling the authentication browser leaves no error and permits another login',
    () async {
      final store = MemorySecretStore();
      final canceled = Completer<String>();
      var browserCalls = 0, requests = 0;
      final repo = repository(
        store,
        (_) {
          requests++;
          return response(tokens());
        },
        openBrowser: (uri, _) {
          browserCalls++;
          return browserCalls == 1
              ? canceled.future
              : Future.value(callback(uri));
        },
      );

      final firstLogin = repo.login();
      expect(repo.busy, isTrue);
      canceled.completeError(
        PlatformException(code: 'CANCELED', message: 'User canceled login'),
      );
      await firstLogin;

      expect(repo.busy, isFalse);
      expect(repo.error, isNull);
      expect(repo.uncertain, isFalse);
      expect(repo.profile, isNull);
      expect(store.values, isEmpty);
      expect(requests, 0);

      await repo.login();
      expect(browserCalls, 2);
      expect(requests, 1);
      expect(repo.profile!.id, 'account_a');
      expect(repo.error, isNull);
    },
  );

  test(
    'other browser failures remain errors even with cancellation text',
    () async {
      for (final browserError in [
        PlatformException(code: 'AUTH_FAILED', message: 'User canceled login'),
        StateError('browser cancelled'),
      ]) {
        final store = MemorySecretStore();
        var requests = 0;
        final repo = repository(store, (_) {
          requests++;
          return response(tokens());
        }, openBrowser: (_, _) async => throw browserError);

        await expectLater(repo.login(), throwsA(same(browserError)));
        expect(repo.busy, isFalse);
        expect(repo.error, 'request_failed');
        expect(repo.profile, isNull);
        expect(store.values, isEmpty);
        expect(requests, 0);
      }
    },
  );

  test(
    'production repository rejects mismatched or development client callbacks',
    () {
      for (final bad in [
        AppConfig(
          apiOrigin: config.apiOrigin,
          accountOrigin: config.accountOrigin,
          clientId: 'agentkib-mobile-ios-dev',
          callback: Uri.parse('com.agentkib.mobile.dev://auth/callback'),
        ),
        AppConfig(
          apiOrigin: config.apiOrigin,
          accountOrigin: config.accountOrigin,
          clientId: config.clientId,
          callback: Uri.parse('other://auth/callback'),
        ),
      ]) {
        expect(
          () => AccountRepository(config: bad, store: MemorySecretStore()),
          throwsArgumentError,
        );
      }
    },
  );

  test(
    'invalid, duplicated or unbound callback fields never reach token exchange',
    () async {
      final changes = <String Function(String)>[
        (value) => value.replaceFirst('com.agentkib.mobile:', 'other:'),
        (value) => value.replaceFirst('//auth/', '//evil/'),
        (value) => value.replaceFirst('//auth/', '//auth:0/'),
        (value) => value.replaceFirst('/callback', '/%63allback'),
        (value) => value.replaceFirst('/callback', '/callback/'),
        (value) => '$value#fragment',
        (value) => '$value&state=duplicate',
        (value) => '$value&code=${token('x')}',
        (value) => '$value&accessToken=${token('x')}',
        (value) =>
            value.replaceFirst(RegExp('state=[^&]+'), 'state=${token('x')}'),
        (value) => value.replaceFirst(RegExp('code=[^&]+'), 'code=short'),
      ];
      for (final change in changes) {
        var calls = 0;
        final repo = repository(MemorySecretStore(), (_) {
          calls++;
          return response(tokens());
        }, openBrowser: (uri, _) async => change(callback(uri)));
        await expectLater(repo.login(), throwsA(failure('invalid_callback')));
        expect(calls, 0);
        expect(repo.profile, isNull);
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
        await expectLater(repo.login(), throwsA(failure('invalid_response')));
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
        if (request.url.path == '/v1/auth/token') {
          final body = payload(request);
          if (body['grantType'] == 'authorization_code') {
            return response(tokens(expires: 1));
          }
          rotations++;
          expect(body['clientId'], config.clientId);
          expect(body['refreshToken'], token('r'));
          expect(jsonDecode(store.values[storageKey]!), {'rotating': true});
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
      await repo.login();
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
    'startup rotation marker is discarded without replaying the saved credential',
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
      expect(store.values, isEmpty);
      expect(repo.profile, isNull);
      expect(repo.error, 'authentication_required');
    },
  );

  test(
    'uncertain refresh is never replayed and clears local credentials',
    () async {
      final store = MemorySecretStore();
      var rotations = 0;
      final repo = repository(store, (request) {
        if (payload(request)['grantType'] == 'authorization_code') {
          return response(tokens(expires: 1));
        }
        rotations++;
        throw http.ClientException('lost response');
      });
      await repo.login();
      await expectLater(repo.sessions(), throwsA(failure('network_unknown')));
      expect(store.values, isEmpty);
      expect(repo.profile, isNull);
      await expectLater(
        repo.sessions(),
        throwsA(failure('authentication_required')),
      );
      expect(rotations, 1);
    },
  );

  test(
    'a secure-storage failure after rotation invalidates the session',
    () async {
      final store = MemorySecretStore();
      final repo = repository(
        store,
        (request) => response(
          payload(request)['grantType'] == 'authorization_code'
              ? tokens(expires: 1)
              : tokens(access: 'b', refresh: 's'),
        ),
      );
      await repo.login();
      store.onWrite = (_, value) async {
        if ((jsonDecode(value) as Map)['refreshToken'] == token('s')) {
          throw StateError('storage failed');
        }
      };
      await expectLater(
        repo.sessions(),
        throwsA(failure('secure_storage_unavailable')),
      );
      expect(repo.profile, isNull);
      expect(store.values, isEmpty);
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
      final loggedIn = repo.login();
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
    'a callback received after forgetting the pending login is not exchanged',
    () async {
      final store = MemorySecretStore();
      final opened = Completer<Uri>(), result = Completer<String>();
      var calls = 0;
      final repo = repository(
        store,
        (_) {
          calls++;
          return response(tokens());
        },
        openBrowser: (uri, _) {
          opened.complete(uri);
          return result.future;
        },
      );
      final login = repo.login();
      final assertion = expectLater(
        login,
        throwsA(failure('identity_changed')),
      );
      final uri = await opened.future;
      await repo.forgetLocalLogin();
      result.complete(callback(uri));
      await assertion;
      expect(calls, 0);
      expect(repo.profile, isNull);
      expect(store.values, isEmpty);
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
          if (request.url.path == '/v1/auth/token') {
            return response(
              ++logins == 1
                  ? tokens()
                  : tokens(id: 'account_b', access: 'b', refresh: 's'),
            );
          }
          entered.complete();
          return reply.future;
        });
        await repo.login();
        final read = repo.devices();
        final assertion = expectLater(
          read,
          throwsA(failure('identity_changed')),
        );
        await entered.future;
        await repo.forgetLocalLogin();
        await repo.login();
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
        if (request.url.path != '/v1/auth/token') {
          reads++;
          return response({'devices': <Json>[]});
        }
        if (payload(request)['grantType'] == 'authorization_code') {
          return response(
            ++logins == 1
                ? tokens(expires: 1)
                : tokens(id: 'account_b', access: 'b', refresh: 's'),
          );
        }
        entered.complete();
        return reply.future;
      });
      await repo.login();
      final read = repo.devices();
      final assertion = expectLater(read, throwsA(failure('identity_changed')));
      await entered.future;
      await repo.forgetLocalLogin();
      await repo.login();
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
        final body = payload(request);
        if (body['grantType'] == 'authorization_code') {
          return response(
            ++logins == 1
                ? tokens(expires: 1)
                : tokens(id: 'account_b', access: 'b', refresh: 's'),
          );
        }
        return response(tokens(access: 'c', refresh: 't'));
      });
      await repo.login();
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
      final login = repo.login();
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
        if (request.url.path == '/v1/auth/token') {
          return response(
            payload(request)['grantType'] == 'authorization_code'
                ? tokens(expires: 31)
                : tokens(access: 'b', refresh: 's'),
          );
        }
        if (request.url.path.endsWith('devices')) {
          entered.complete();
          return reply.future;
        }
        return response({'events': <Json>[]});
      });
      await repo.login();
      final read = repo.devices();
      final assertion = expectLater(
        read,
        throwsA(failure('authentication_required')),
      );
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
          if (request.url.path == '/v1/auth/token') return response(tokens());
          if (request.method == 'GET') return response(account());
          writes++;
          if (serverFailure) {
            return response({'error': 'account_storage_unavailable'}, 503);
          }
          throw http.ClientException('lost write result');
        });
        await repo.login();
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
    'recovery-code reauthentication clears revoked login and malformed success is not trusted',
    () async {
      for (final valid in [false, true]) {
        final store = MemorySecretStore();
        final repo = repository(
          store,
          (request) => response(
            request.url.path == '/v1/auth/token'
                ? tokens()
                : valid
                ? {'ok': true, 'loginRequired': true}
                : {},
          ),
        );
        await repo.login();
        if (valid) {
          expect(
            await repo.reauthenticate(
              password: 'test password',
              recoveryCode: 'test recovery',
            ),
            false,
          );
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
        if (request.url.path == '/v1/auth/token') return response(tokens());
        logouts++;
        throw http.ClientException('lost logout response');
      });
      await repo.login();
      await expectLater(repo.logout(), throwsA(failure('network_unknown')));
      expect(logouts, 1);
      expect(repo.profile, isNull);
      expect(store.values, isEmpty);
      expect(repo.uncertain, false);
    },
  );

  test(
    'a definite 401 clears local credentials even if its response body is not JSON',
    () async {
      final store = MemorySecretStore();
      final repo = repository(
        store,
        (request) => request.url.path == '/v1/auth/token'
            ? response(tokens())
            : http.Response('Unauthorized', 401),
      );
      await repo.login();
      await expectLater(
        repo.events(),
        throwsA(failure('authentication_required')),
      );
      expect(repo.profile, isNull);
      expect(store.values, isEmpty);
    },
  );

  test('profile refresh rejects an unexpected account identity', () async {
    final store = MemorySecretStore();
    final repo = repository(
      store,
      (request) => response(
        request.url.path == '/v1/auth/token' ? tokens() : account('account_b'),
      ),
    );
    await repo.login();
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
        repo.login(),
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
    'a late browser cancellation cannot set an error after local login was forgotten',
    () async {
      final store = MemorySecretStore();
      final opened = Completer<void>(), result = Completer<String>();
      final repo = repository(
        store,
        (_) => response(tokens()),
        openBrowser: (_, _) {
          opened.complete();
          return result.future;
        },
      );
      final assertion = expectLater(
        repo.login(),
        throwsA(failure('identity_changed')),
      );
      await opened.future;
      await repo.forgetLocalLogin();
      result.completeError(PlatformException(code: 'CANCELED'));
      await assertion;
      expect(repo.error, isNull);
      expect(repo.profile, isNull);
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
      final loggedIn = repo.login();
      saved.completeError(StateError('read failed'));
      await Future.wait([initialized, loggedIn]);
      expect(repo.profile!.id, 'account_a');
      expect(repo.error, isNull);
    },
  );
}
