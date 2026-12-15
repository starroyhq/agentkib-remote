import 'dart:async';
import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_repository_test.dart' as fixture;

const _checkpointKey = 'diagnostics.computerAliases.v1';
const _boundField = 'diagnosticCheckpointBound';
final _config = AppConfig(
  apiOrigin: Uri.https('api.agentkib.com'),
  accountOrigin: Uri.https('account.agentkib.com'),
  clientId: 'agentkib-remote-ios',
);

String _journalKey(AppConfig config) =>
    'account.v1.${sha256.convert(utf8.encode('${config.apiOrigin}|${config.clientId}'))}';

Json _journal(fixture.MemorySecretStore store) =>
    jsonDecode(store.values[_journalKey(_config)]!) as Json;

AccountRepository _account(
  fixture.MemorySecretStore store, {
  String refresh = 'r',
  int expires = 600,
}) {
  // MockClient routes all traffic locally, including the official-origin
  // configuration used here to exercise the contract gate.
  final account = AccountRepository(
    config: _config,
    store: store,
    client: MockClient((request) async {
      return fixture.response(switch (request.url.path) {
        '/v1/auth/native/login' => fixture.tokens(
          refresh: refresh,
          expires: expires,
        ),
        '/v1/auth/logout' => {'ok': true},
        '/v1/account' => fixture.account(),
        '/v1/auth/token' => fixture.tokens(refresh: 't'),
        _ => throw StateError('Unexpected account request'),
      });
    }),
  );
  addTearDown(account.dispose);
  return account;
}

Future<void> _login(AccountRepository account) =>
    account.login(username: 'account_a', password: 'synthetic password');

AppDiagnostics _log(
  fixture.MemorySecretStore store, {
  Future<DiagnosticStoredLogin> Function()? readLogin,
}) {
  final log = AppDiagnostics(
    loadStore: SharedPreferences.getInstance,
    secretStore: store,
    loadDiagnosticLogin: readLogin,
  );
  addTearDown(log.dispose);
  return log;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'new credentials are unbound until the same login fences diagnostics',
    () async {
      final store = fixture.MemorySecretStore();
      final log = _log(store);
      await log.initialize();
      final account = _account(store);
      final startedWrite = Completer<void>();
      final finishWrite = Completer<void>();
      store.onWrite = (key, _) async {
        if (key == _checkpointKey && !startedWrite.isCompleted) {
          startedWrite.complete();
          await finishWrite.future;
        }
      };
      final proof = Completer<bool>();
      final subscription = account.diagnosticLoginBoundaries.listen((boundary) {
        if (boundary == DiagnosticLoginBoundary.acceptedLogin) {
          proof.complete(log.clearForAcceptedLogin(allowAccountAliases: true));
        }
      });
      addTearDown(subscription.cancel);

      try {
        await _login(account);
        await startedWrite.future;
        expect(account.profile?.id, 'account_a');
        expect(_journal(store).containsKey(_boundField), isFalse);
        expect(account.mayBindDiagnosticCheckpoint, isTrue);
        expect(
          await AccountRepository.readDiagnosticLoginContinuity(store, _config),
          DiagnosticStoredLogin.unverified,
        );
      } finally {
        finishWrite.complete();
      }

      expect(await proof.future, isTrue);
      await account.bindDiagnosticCheckpoint(account.identityGeneration);
      expect(_journal(store)[_boundField], isTrue);
      expect(
        await AccountRepository.readDiagnosticLoginContinuity(store, _config),
        DiagnosticStoredLogin.continuous,
      );
    },
  );

  test('a diagnostic-fence failure leaves the accepted login usable', () async {
    final store = fixture.MemorySecretStore();
    final log = _log(store);
    await log.initialize();
    final account = _account(store);
    final proof = Completer<bool>();
    final subscription = account.diagnosticLoginBoundaries.listen((boundary) {
      if (boundary == DiagnosticLoginBoundary.acceptedLogin) {
        proof.complete(log.clearForAcceptedLogin(allowAccountAliases: true));
      }
    });
    addTearDown(subscription.cancel);
    store.onWrite = (key, _) async {
      if (key == _checkpointKey) throw StateError('Diagnostic key unavailable');
    };

    await _login(account);
    expect(await proof.future, isFalse);
    expect(account.profile?.id, 'account_a');
    await account.refresh();
    expect(account.profile?.id, 'account_a');
    expect(_journal(store).containsKey(_boundField), isFalse);
  });

  for (final replaced in [false, true]) {
    test(
      'a pending fence follows only the same login (replacement: $replaced)',
      () async {
        final store = fixture.MemorySecretStore();
        final log = _log(store);
        await log.initialize();
        final firstWrite = Completer<void>(), secondWrite = Completer<void>();
        final releaseFirst = Completer<void>(),
            releaseSecond = Completer<void>();
        store.onWrite = (key, value) async {
          if (key != _checkpointKey || !value.contains('"clearing":true')) {
            return;
          }
          if (!firstWrite.isCompleted) {
            firstWrite.complete();
            await releaseFirst.future;
          } else if (!secondWrite.isCompleted) {
            secondWrite.complete();
            await releaseSecond.future;
          }
        };

        var firstCompleted = false;
        final first = log.clearForAcceptedLogin(allowAccountAliases: true).then(
          (confirmed) {
            firstCompleted = true;
            return confirmed;
          },
        );
        Future<bool>? replacement;
        try {
          await firstWrite.future;
          if (replaced) {
            replacement = log.clearForAcceptedLogin(allowAccountAliases: true);
          } else {
            log.clear(); // A newly proved revoke extends the same privacy fence.
          }
          releaseFirst.complete();
          await secondWrite.future;
          await pumpEventQueue();
          expect(firstCompleted, replaced);
        } finally {
          if (!releaseFirst.isCompleted) releaseFirst.complete();
          releaseSecond.complete();
        }
        expect(await first, !replaced);
        if (replacement != null) expect(await replacement, isTrue);
      },
    );
  }

  test(
    'same-account replacement crash isolates both old logs before import',
    () async {
      final store = fixture.MemorySecretStore();
      final previousAccount = _account(store);
      await _login(previousAccount);
      final oldLog = _log(store);
      await oldLog.initialize();
      expect(
        await oldLog.clearForAcceptedLogin(allowAccountAliases: true),
        isTrue,
      );
      await previousAccount.bindDiagnosticCheckpoint(
        previousAccount.identityGeneration,
      );
      oldLog.observeRevocations((
        revokedCount: 1,
        firstDirectory: true,
        needsClear: true,
      ));
      await pumpEventQueue();
      oldLog.recordReceipt(
        hostKey: 'https://old-computer.example',
        operation: DiagnosticOperation.send,
        outcome: DiagnosticReceiptOutcome.unknown,
      );
      await pumpEventQueue();
      expect(oldLog.exportJson(), contains('sendFailureEvents'));
      expect(jsonDecode(store.values[_checkpointKey]!)['revokedCount'], 1);
      expect(_journal(store)[_boundField], isTrue);

      // Seed the persistent image after the credentials were replaced and
      // before the new login's diagnostic callback could mark its fence.
      await previousAccount.logout();
      final replacement = _account(store, refresh: 'b');
      await _login(replacement);
      expect(_journal(store)['refreshToken'], fixture.token('b'));
      expect(_journal(store).containsKey(_boundField), isFalse);
      expect(jsonDecode(store.values[_checkpointKey]!)['revokedCount'], 1);

      final authorizationRead = Completer<DiagnosticStoredLogin>();
      final newLog = _log(store, readLogin: () => authorizationRead.future);
      newLog.recordLifecycle(DiagnosticLifecycleState.resumed);
      final loading = newLog.initialize();
      await pumpEventQueue();
      expect(newLog.length, 1);
      expect(newLog.exportJson(), isNot(contains('sendFailureEvents')));
      authorizationRead.complete(
        AccountRepository.readDiagnosticLoginContinuity(store, _config),
      );
      await loading;
      await pumpEventQueue();
      expect(newLog.length, 1);
      expect(newLog.exportJson(), isNot(contains('sendFailureEvents')));
      expect(jsonDecode(store.values[_checkpointKey]!)['revokedCount'], isNull);
    },
  );

  test(
    'refresh preserves proof but an incompatible directory can revoke it',
    () async {
      final store = fixture.MemorySecretStore();
      final account = _account(store, expires: 1);
      await _login(account);
      final generation = account.identityGeneration;
      await account.bindDiagnosticCheckpoint(generation);
      await account.refresh();
      expect(_journal(store)['refreshToken'], fixture.token('t'));
      expect(_journal(store)[_boundField], isTrue);

      await account.unbindDiagnosticCheckpoint(generation);
      await account.bindDiagnosticCheckpoint(generation);
      expect(_journal(store)['refreshToken'], fixture.token('t'));
      expect(_journal(store)[_boundField], isFalse);
      expect(account.diagnosticCheckpointBound, isFalse);
      expect(account.mayBindDiagnosticCheckpoint, isFalse);

      // Force a rotation on the next cold boot and verify that it keeps the
      // distinction between a provisional login and a blocked one.
      store.values[_journalKey(_config)] = jsonEncode({
        ..._journal(store),
        'accessExpiresAt': 1,
      });
      final restored = _account(store);
      await restored.initialize();
      expect(restored.mayBindDiagnosticCheckpoint, isFalse);
      await restored.bindDiagnosticCheckpoint(restored.identityGeneration);
      expect(_journal(store)[_boundField], isFalse);
    },
  );

  test(
    'a proof callback blocked on IO cannot bind a replacement login',
    () async {
      final store = fixture.MemorySecretStore();
      final account = _account(store);
      await _login(account);
      final oldGeneration = account.identityGeneration;
      final startedRead = Completer<void>();
      final finishRead = Completer<String?>();
      final key = _journalKey(_config);
      var wroteBound = false;
      store.onRead = (name) async {
        if (name == key && !startedRead.isCompleted) {
          startedRead.complete();
          return finishRead.future;
        }
        return store.values[name];
      };
      store.onWrite = (name, value) async {
        if (name == key && jsonDecode(value)[_boundField] == true) {
          wroteBound = true;
        }
      };
      final staleBinding = account.bindDiagnosticCheckpoint(oldGeneration);
      await startedRead.future;
      final logout = account.logout();
      try {
        await pumpEventQueue();
        expect(account.identityGeneration, isNot(oldGeneration));
      } finally {
        finishRead.complete(store.values[key]);
      }
      await staleBinding;
      await logout;
      await _login(account);
      await account.bindDiagnosticCheckpoint(oldGeneration);
      expect(wroteBound, isFalse);
      expect(_journal(store).containsKey(_boundField), isFalse);
    },
  );

  test(
    'a saved marker alone cannot vouch for an unofficial account relay',
    () async {
      final store = fixture.MemorySecretStore();
      final account = _account(store);
      await _login(account);
      await account.bindDiagnosticCheckpoint(account.identityGeneration);
      final credential = store.values[_journalKey(_config)]!;

      expect(
        await AccountRepository.readDiagnosticLoginContinuity(store, _config),
        DiagnosticStoredLogin.continuous,
      );
      store.values[_journalKey(fixture.config)] = credential;
      expect(
        await AccountRepository.readDiagnosticLoginContinuity(
          store,
          fixture.config,
        ),
        DiagnosticStoredLogin.unverified,
      );
    },
  );
}
