import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_repository_test.dart' as fixture;
import 'support/fakes.dart';

const _checkpointKey = 'diagnostics.computerAliases.v1';
const _eventsKey = 'diagnostics.events.v1';
const _failuresKey = 'diagnostics.sendFailures.v1';
const _session = '11111111-1111-4111-8111-111111111111';
final _relay = AppConfig(
  apiOrigin: Uri.https('api.agentkib.com'),
  accountOrigin: Uri.https('account.agentkib.com'),
  clientId: 'agentkib-remote-ios',
);

typedef _Disk = ({Map<String, String> secrets, Map<String, Object> prefs});

enum _ClearRetry { queued, markerReadFailed }

class _SerialStore extends fixture.MemorySecretStore {
  _SerialStore(this.preferences);

  final SharedPreferences preferences;
  final saveStarted = Completer<void>(), releaseSave = Completer<void>();
  final authRetirementImages = <_Disk>[];
  bool holdNextSave = false;
  Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void _captureRetirement(String key) {
    if (!holdNextSave || !key.startsWith('account.v1.')) return;
    final saved = values[key];
    if (saved != null && (jsonDecode(saved) as Map)['refreshToken'] != null) {
      return;
    }
    authRetirementImages.add((
      secrets: Map.of(values),
      prefs: {
        for (final name in preferences.getKeys()) name: preferences.get(name)!,
      },
    ));
  }

  @override
  Future<String?> read(String key) => _serial(() => super.read(key));

  @override
  Future<void> write(String key, String value) => _serial(() async {
    if (holdNextSave &&
        key == _checkpointKey &&
        !saveStarted.isCompleted &&
        value.contains('"afterClear":true')) {
      saveStarted.complete();
      await releaseSave.future;
    }
    await super.write(key, value);
    _captureRetirement(key);
  });

  @override
  Future<void> delete(String key) => _serial(() async {
    await super.delete(key);
    _captureRetirement(key);
  });
}

AppDiagnostics _diagnostics(
  fixture.MemorySecretStore store,
  SharedPreferences preferences,
) {
  final log = AppDiagnostics(
    loadStore: () async => preferences,
    secretStore: store,
    loadDiagnosticLogin: () =>
        AccountRepository.readDiagnosticLoginContinuity(store, _relay),
  );
  addTearDown(log.dispose);
  return log;
}

void _recordFailure(AppDiagnostics log, {required bool signedIn}) {
  final connection = HostConnection.https(Uri.https('computer.example.test'));
  final client = FakeHostClient(connection);
  addTearDown(client.close);
  final proof = log.verifyComputer(
    client,
    deviceId: client.identity!.device!.id,
    login: signedIn ? (accountId: 'account_a', sessionId: _session) : null,
  );
  expect(proof, isNotNull);
  log.recordReceipt(
    hostKey: connection.baseUri.origin,
    operation: DiagnosticOperation.send,
    outcome: DiagnosticReceiptOutcome.unknown,
    computer: proof,
  );
}

Future<({AccountRepository account, List<String> mutations})> _signIn(
  _SerialStore store,
  AppDiagnostics log, {
  required bool delete,
}) async {
  final mutations = <String>[];
  final account = AccountRepository(
    config: _relay,
    store: store,
    client: MockClient((request) async {
      expect(request.url.origin, _relay.apiOrigin.origin);
      switch ((request.method, request.url.path)) {
        case ('POST', '/v1/auth/native/login'):
          return fixture.response(fixture.tokens());
        case ('GET', '/v1/account'):
          return fixture.response(fixture.account());
        case ('GET', '/v1/account/devices'):
          return fixture.response({'devices': <JsonMap>[]});
        case ('GET', '/v1/account/sessions'):
          return fixture.response({
            'sessions': [
              {'id': _session, 'current': true},
            ],
          });
        case ('POST', '/v1/auth/logout') when !delete:
        case ('DELETE', '/v1/account') when delete:
          mutations.add(request.url.path);
          return fixture.response({'ok': true});
        default:
          throw StateError('Unexpected synthetic account request');
      }
    }),
  );
  final container = ProviderContainer(
    overrides: [
      configProvider.overrideWithValue(_relay),
      secretStoreProvider.overrideWithValue(store),
      diagnosticsProvider.overrideWithValue(log),
      accountProvider.overrideWith((_) => account),
    ],
  );
  addTearDown(container.dispose);
  await container.read(hostProvider).savedComputersReady;
  await account.initialize();
  await account.login(username: 'account_a', password: 'synthetic password');
  await pumpEventQueue();
  expect(account.diagnosticCheckpointBound, isTrue);
  return (account: account, mutations: mutations);
}

Future<void> _recoverRetirement(_Disk image) async {
  final authKey = image.secrets.keys.singleWhere(
    (key) => key.startsWith('account.v1.'),
  );
  final store = fixture.MemorySecretStore()..values.addAll(image.secrets);
  final checkpointStarted = Completer<void>(),
      releaseCheckpoint = Completer<void>();
  store.onWrite = (key, value) async {
    if (key == _checkpointKey &&
        value.contains('"clearing":true') &&
        !checkpointStarted.isCompleted) {
      checkpointStarted.complete();
      await releaseCheckpoint.future;
    }
  };
  SharedPreferences.setMockInitialValues(image.prefs);
  final preferences = await SharedPreferences.getInstance();
  final recovering = _diagnostics(store, preferences);
  recovering.recordLifecycle(DiagnosticLifecycleState.resumed);
  final container = ProviderContainer(
    overrides: [
      configProvider.overrideWithValue(_relay),
      secretStoreProvider.overrideWithValue(store),
      diagnosticsProvider.overrideWithValue(recovering),
    ],
  );
  addTearDown(container.dispose);
  var networkCalls = 0;
  final account = http.runWithClient(
    () => container.read(accountProvider),
    () => MockClient((_) async {
      networkCalls++;
      throw StateError('Unexpected network access while recovering retirement');
    }),
  );
  try {
    await pumpEventQueue();
    expect(checkpointStarted.isCompleted, isTrue);
    expect(account.profile, isNull);
    expect(store.values[authKey], image.secrets[authKey]);
    expect(recovering.length, 1);
  } finally {
    releaseCheckpoint.complete();
  }
  await recovering.initialize();
  await pumpEventQueue();
  expect(networkCalls, 0);
  expect(store.values.containsKey(authKey), isFalse);
  expect(recovering.exportJson(), isNot(contains('sendFailureEvents')));
  _recordFailure(recovering, signedIn: false);
  await pumpEventQueue();

  final next = _diagnostics(store, preferences);
  await next.initialize();
  final output = jsonDecode(next.exportJson()) as JsonMap;
  expect(output['events'], hasLength(2));
  expect(output['sendFailureEvents'], hasLength(1));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final delete in [false, true]) {
    final operation = delete ? 'account deletion' : 'logout';
    test(
      '$operation cannot leave restorable logs at credential retirement',
      () async {
        final preferences = await SharedPreferences.getInstance();
        final storage = _SerialStore(preferences);
        final diagnostics = _diagnostics(storage, preferences);
        await diagnostics.initialize();
        final (:account, :mutations) = await _signIn(
          storage,
          diagnostics,
          delete: delete,
        );
        _recordFailure(diagnostics, signedIn: true);
        await pumpEventQueue();
        expect(diagnostics.exportJson(), contains('sendFailureEvents'));
        expect(
          (jsonDecode(storage.values[_checkpointKey]!)
                  as Map)['revokedCount'] ??
              0,
          0,
        );

        // Leave an ordinary guarded save halfway through the serial secure lane.
        // Capture a power-loss image at each subsequent login retirement write.
        storage.holdNextSave = true;
        diagnostics.recordLifecycle(DiagnosticLifecycleState.paused);
        await storage.saveStarted.future;
        expect(jsonDecode(preferences.getString(_eventsKey)!), hasLength(2));
        expect(jsonDecode(preferences.getString(_failuresKey)!), hasLength(1));
        final preview = diagnostics.captureExport();
        final ending = delete ? account.deleteAccount() : account.logout();
        try {
          await pumpEventQueue();
          expect(preview.isCurrent(), isFalse);
        } finally {
          storage.releaseSave.complete();
          await ending;
        }
        await pumpEventQueue();
        expect(mutations, [delete ? '/v1/account' : '/v1/auth/logout']);
        expect(account.profile, isNull);
        expect(storage.authRetirementImages, isNotEmpty);
        for (final image in storage.authRetirementImages) {
          for (final accountFirst in [true, false]) {
            final coldStore = fixture.MemorySecretStore()
              ..values.addAll(image.secrets);
            SharedPreferences.setMockInitialValues(image.prefs);
            if (accountFirst) {
              // A cold auth read must not remove the only retirement evidence.
              final restoredAccount = AccountRepository(
                config: _relay,
                store: coldStore,
                client: MockClient(
                  (_) async => throw StateError(
                    'Unexpected network access after login retirement',
                  ),
                ),
              );
              try {
                await restoredAccount.initialize();
                expect(restoredAccount.profile, isNull);
              } finally {
                restoredAccount.dispose();
              }
            }
            final cold = _diagnostics(
              coldStore,
              await SharedPreferences.getInstance(),
            );
            cold.recordLifecycle(DiagnosticLifecycleState.resumed);
            await cold.initialize();
            await pumpEventQueue();
            final output = jsonDecode(cold.exportJson()) as JsonMap;
            final events = (output['events'] as List).cast<JsonMap>();
            expect(events, hasLength(1), reason: 'accountFirst=$accountFirst');
            expect(events.single, containsPair('state', 'resumed'));
            expect(output, isNot(contains('sendFailureEvents')));
          }
        }
        if (!delete) {
          final interrupted = storage.authRetirementImages.firstWhere(
            (image) =>
                image.secrets.keys.any(
                  (key) => key.startsWith('account.v1.'),
                ) &&
                image.prefs.containsKey(_failuresKey),
          );
          await _recoverRetirement(interrupted);
        }
      },
    );

    for (final retry in _ClearRetry.values) {
      test(
        '$operation clear retry preserves later diagnostics (${retry.name})',
        () async {
          final preferences = await SharedPreferences.getInstance();
          final storage = _SerialStore(preferences);
          final diagnostics = _diagnostics(storage, preferences);
          await diagnostics.initialize();
          final (:account, :mutations) = await _signIn(
            storage,
            diagnostics,
            delete: delete,
          );
          final authKey = storage.values.keys.singleWhere(
            (key) => key.startsWith('account.v1.'),
          );
          _recordFailure(diagnostics, signedIn: true);
          await pumpEventQueue();
          expect(
            jsonDecode(preferences.getString(_failuresKey)!),
            hasLength(1),
          );
          final preview = diagnostics.captureExport();
          var failedMarkerRead = false;

          if (retry == _ClearRetry.queued) {
            storage.holdNextSave = true;
            diagnostics.recordLifecycle(DiagnosticLifecycleState.paused);
            await storage.saveStarted.future;
            final ending = delete ? account.deleteAccount() : account.logout();
            try {
              await pumpEventQueue();
              expect(account.profile, isNull);
              expect(diagnostics.clearInProgress, isTrue);
              // Retry while an earlier clear is still queued behind a save.
              diagnostics.clear();
            } finally {
              storage.releaseSave.complete();
              await ending;
            }
          } else {
            storage.onRead = (key) async {
              final value = storage.values[key];
              if (!failedMarkerRead &&
                  key == authKey &&
                  value != null &&
                  (jsonDecode(value) as JsonMap)['refreshToken'] == null) {
                failedMarkerRead = true;
                throw StateError(
                  'Synthetic interruption during marker readback',
                );
              }
              return value;
            };
            await (delete ? account.deleteAccount() : account.logout());
            expect(failedMarkerRead, isTrue);
            storage.onRead = null;
            diagnostics.clear();
          }
          await pumpEventQueue();
          expect(account.profile, isNull);
          expect(mutations, [delete ? '/v1/account' : '/v1/auth/logout']);
          expect(preview.isCurrent(), isFalse);
          expect(diagnostics.clearInProgress, isFalse);
          expect(diagnostics.clearFailed, isFalse);
          expect(diagnostics.hasEvents, isFalse);
          expect(preferences.getString(_failuresKey), isNull);

          _recordFailure(diagnostics, signedIn: false);
          await pumpEventQueue();
          await preferences.reload();
          expect(
            jsonDecode(preferences.getString(_failuresKey)!),
            hasLength(1),
          );
          final cold = _diagnostics(storage, preferences);
          await cold.initialize();
          await pumpEventQueue();
          final output = jsonDecode(cold.exportJson()) as JsonMap;
          expect(output['events'], hasLength(1));
          expect(output['sendFailureEvents'], hasLength(1));
          expect(storage.values.containsKey(authKey), isFalse);
          expect(
            jsonDecode(preferences.getString(_failuresKey)!),
            hasLength(1),
          );
        },
      );
    }
  }

  test(
    'a standalone pairing can recover its diagnostics without an account',
    () async {
      final store = fixture.MemorySecretStore();
      final preferences = await SharedPreferences.getInstance();
      final first = _diagnostics(store, preferences);
      await first.initialize();
      _recordFailure(first, signedIn: false);
      await pumpEventQueue();
      expect(
        await AccountRepository.readDiagnosticLoginContinuity(store, _relay),
        DiagnosticStoredLogin.signedOut,
      );

      final cold = _diagnostics(store, preferences);
      await cold.initialize();
      _recordFailure(cold, signedIn: false);
      final exported = jsonDecode(cold.exportJson()) as JsonMap;
      final events = (exported['events'] as List).cast<JsonMap>();
      expect(events, hasLength(2));
      expect(events.map((event) => event['computer']).toSet(), hasLength(1));
      expect(exported['sendFailureEvents'], hasLength(2));
    },
  );
}
