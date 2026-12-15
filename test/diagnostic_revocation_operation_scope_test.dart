import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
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
import 'support/diagnostic_terminal.dart';
import 'support/fakes.dart';

const _olderDevice = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _newlyRevokedDevice = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _session = '11111111-1111-4111-8111-111111111111';
const _checkpoint = 'diagnostics.computerAliases.v1';
const _ordinaryKey = 'diagnostics.events.v1';
const _failureKey = 'diagnostics.sendFailures.v1';
const _host = 'https://synthetic-independent.example.test';
final _relay = AppConfig(
  apiOrigin: Uri.https('api.agentkib.com'),
  accountOrigin: Uri.https('account.agentkib.com'),
  clientId: 'agentkib-remote-ios',
);

enum _Race {
  readBeforeSend,
  readDuringSend,
  readAfterReply,
  proofBeforeDirectory,
  renewProofBeforeInitialRead,
  renewProofAfterInitialRead,
  newerProofAfterPairingChange,
  directoryAfterSend,
  directoryAfterSendAndInitialReadAfterReply,
  manualClearDuringSend,
  replacementPairingDuringSend,
  loginEndsDuringSend,
}

enum _ConnectionCut { before, during, after, directoryDuring, manual }

class _SyntheticAccount {
  _SyntheticAccount(this.secrets);

  final fixture.MemorySecretStore secrets;
  final directoryReply = Completer<http.Response>();

  Future<(AccountRepository, AppDiagnostics)> mount() async {
    final diagnostics = AppDiagnostics(
      loadStore: SharedPreferences.getInstance,
      loadDiagnosticLogin: () =>
          AccountRepository.readDiagnosticLoginContinuity(secrets, _relay),
      secretStore: secrets,
    );
    unawaited(diagnostics.initialize());
    final account = AccountRepository(
      config: _relay,
      store: secrets,
      client: MockClient((request) async {
        expect(request.url.origin, _relay.apiOrigin.origin);
        if (fixture.isLogin(request)) return fixture.response(fixture.tokens());
        return switch (request.url.path) {
          '/v1/account' => fixture.response(fixture.account()),
          '/v1/account/sessions' => fixture.response({
            'sessions': [
              {'id': _session, 'current': true},
            ],
          }),
          '/v1/account/devices' => await directoryReply.future,
          '/v1/auth/logout' => fixture.response({'ok': true}),
          _ => throw StateError('Unexpected synthetic account request'),
        };
      }),
    );
    final container = ProviderContainer(
      overrides: [
        accountProvider.overrideWith((_) => account),
        secretStoreProvider.overrideWithValue(secrets),
        configProvider.overrideWithValue(_relay),
        diagnosticsProvider.overrideWithValue(diagnostics),
      ],
    );
    addTearDown(diagnostics.dispose);
    addTearDown(container.dispose);
    await container.read(hostProvider).savedComputersReady;
    await account.initialize();
    return (account, diagnostics);
  }

  void adoptDirectory({bool revoked = true}) {
    directoryReply.complete(
      fixture.response({
        'devices': [
          {'deviceId': _olderDevice, 'revoked': true},
          {'deviceId': _newlyRevokedDevice, 'revoked': revoked},
        ],
      }),
    );
  }
}

HostRepository _hostRepository(
  AccountRepository account,
  AppDiagnostics log,
  fixture.MemorySecretStore secrets, {
  FakeHostClient Function(HostConnection)? makeClient,
}) {
  final host = HostRepository(
    secrets,
    diagnostics: log,
    requireOfficialAccount: true,
    diagnosticLogin: () => account.diagnosticLogin,
    diagnosticOriginRetired: account.isDiagnosticOriginRetired,
    accountId: () => account.profile?.id,
    accountLogin: () async {
      final id = account.profile?.id;
      final session = await account.currentSessionId();
      return id == null || session == null || id != account.profile?.id
          ? null
          : AccountLogin(accountId: id, sessionId: session);
    },
    clientFactory: (connection, _, _) =>
        makeClient?.call(connection) ?? FakeHostClient(connection),
  );
  addTearDown(host.dispose);
  return host;
}

Future<
  ({
    AppDiagnostics log,
    AccountRepository account,
    SharedPreferences preferences,
    fixture.MemorySecretStore secrets,
    Future<void> Function() deliverDirectory,
    Future<void> Function() completeStartup,
  })
>
_holdStartupCheckpoint() async {
  SharedPreferences.setMockInitialValues({});
  final secrets = fixture.MemorySecretStore();
  final initial = _SyntheticAccount(secrets)..adoptDirectory(revoked: false);
  final (original, originalLog) = await initial.mount();
  // The restored login already accounted for one revoke; the new full
  // directory adds an independent one. Hold only the diagnostic checkpoint.
  await original.login(username: 'account_a', password: 'synthetic');
  await pumpEventQueue();
  originalLog.recordReceipt(
    hostKey: _host,
    operation: DiagnosticOperation.send,
    outcome: DiagnosticReceiptOutcome.unknown,
  );
  await pumpEventQueue();
  final preferences = await SharedPreferences.getInstance();
  expect(_storedRows(preferences, _failureKey).single['outcome'], 'unknown');
  expect(original.diagnosticCheckpointBound, isTrue);
  final checkpoint = secrets.values[_checkpoint]!;
  expect((jsonDecode(checkpoint) as Map)['revokedCount'], 1);
  await originalLog.initialize();

  final firstRead = Completer<String?>();
  secrets.onRead = (key) async =>
      key == _checkpoint ? firstRead.future : secrets.values[key];
  final boot = _SyntheticAccount(secrets);
  final (account, log) = await boot.mount();
  expect(await account.currentSessionId(), _session);
  expect(account.diagnosticCheckpointBound, isTrue);

  Future<void> deliverDirectory() async {
    boot.adoptDirectory();
    await pumpEventQueue();
    expect(account.cachedDevices.map((device) => (device.id, device.revoked)), [
      (_olderDevice, true),
      (_newlyRevokedDevice, true),
    ]);
  }

  Future<void> completeStartup() async {
    secrets.onRead = null;
    firstRead.complete(checkpoint);
    await log.initialize();
    await pumpEventQueue();
  }

  return (
    account: account,
    log: log,
    preferences: preferences,
    secrets: secrets,
    deliverDirectory: deliverDirectory,
    completeStartup: completeStartup,
  );
}

Future<(AccountRepository, AppDiagnostics, fixture.MemorySecretStore)>
_restartWithSameDirectory(
  SharedPreferences preferences,
  fixture.MemorySecretStore secrets,
) async {
  await preferences.reload();
  SharedPreferences.setMockInitialValues({
    for (final key in preferences.getKeys()) key: ?preferences.get(key),
  });
  final clone = fixture.MemorySecretStore()..values.addAll(secrets.values);
  // This process explicitly recreates the synthetic host when needed.
  clone.values.remove('host.selection.v1');
  clone.values.remove('host.index.v1');
  final cold = _SyntheticAccount(clone)..adoptDirectory();
  final (account, log) = await cold.mount();
  await log.initialize();
  await pumpEventQueue();
  expect(account.cachedDevices.last.revoked, isTrue);
  return (account, log, clone);
}

List<Map> _sendRows(List rows) => rows
    .cast<Map>()
    .where((row) => row['request'] == 'send' || row['operation'] == 'send')
    .toList();

List<Map> _storedRows(SharedPreferences preferences, String key) =>
    (jsonDecode(preferences.getString(key) ?? '[]') as List).cast<Map>();

List<Map> _copies(Map document) =>
    (document['sendFailureEvents'] as List? ?? []).cast<Map>();

List<Map> _hostAttempts(List rows) =>
    rows.cast<Map>().where((row) => row['channel'] == 'host').toList();

void _expectSharedSends(Map file, int expected) {
  final ordinary = _sendRows(file['events'] as List);
  expect(ordinary, hasLength(expected));
  expect(_copies(file), ordinary);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final race in _Race.values) {
    test(
      'revocation cut follows dispatch and pairing positions ($race)',
      () async {
        final (
          :account,
          :log,
          :preferences,
          :secrets,
          :deliverDirectory,
          :completeStartup,
        ) = await _holdStartupCheckpoint();
        final renew =
            race == _Race.renewProofBeforeInitialRead ||
            race == _Race.renewProofAfterInitialRead;
        final directoryFollowsSend =
            race == _Race.directoryAfterSend ||
            race == _Race.directoryAfterSendAndInitialReadAfterReply;
        if (!renew &&
            !directoryFollowsSend &&
            race != _Race.proofBeforeDirectory) {
          await deliverDirectory();
        }
        if (race == _Race.readBeforeSend ||
            race == _Race.manualClearDuringSend ||
            race == _Race.loginEndsDuringSend) {
          await completeStartup();
        }

        final host = _hostRepository(account, log, secrets);
        await host.connect(_host);
        final client = host.client! as FakeHostClient;
        if (race == _Race.proofBeforeDirectory) await deliverDirectory();
        if (renew) {
          expect(log.computerScope(client), isNotNull);
          await deliverDirectory();
          if (race == _Race.renewProofAfterInitialRead) await completeStartup();
          await host.refresh();
          if (race == _Race.renewProofBeforeInitialRead) {
            await completeStartup();
          }
        }
        if (race == _Race.newerProofAfterPairingChange) {
          client.identity = approvedAccess('synthetic-replacement-before-send');
          host.synchronizeAccess();
          await host.refresh();
        }

        final controller = ConversationController(host, testSession());
        addTearDown(controller.dispose);
        await controller.initialize();
        client.ready();
        await pumpEventQueue();
        expect(controller.canControl, isTrue);
        expect(log.computerScope(client), isNotNull);

        final posted = Completer<void>();
        final response = Completer<ControlResult>();
        client.onSend = () {
          posted.complete();
          return response.future;
        };
        controller.updateDraft('synthetic');
        final refused = expectLater(
          controller.send('synthetic'),
          throwsA(
            isA<ApiException>().having(
              (error) => error.code,
              'code',
              'operation_busy',
            ),
          ),
        );
        await posted.future.timeout(const Duration(seconds: 1));
        switch (race) {
          case _Race.directoryAfterSendAndInitialReadAfterReply:
            await deliverDirectory();
          case _Race.directoryAfterSend:
            await deliverDirectory();
            await completeStartup();
          case _Race.readDuringSend:
          case _Race.proofBeforeDirectory:
          case _Race.newerProofAfterPairingChange:
            await completeStartup();
          case _Race.manualClearDuringSend:
            log.clear();
          case _Race.replacementPairingDuringSend:
            await completeStartup();
            client.identity = approvedAccess(
              'synthetic-replacement-after-send',
            );
            host.synchronizeAccess();
          case _Race.loginEndsDuringSend:
            await account.logout();
          case _Race.readBeforeSend:
          case _Race.readAfterReply:
          case _Race.renewProofBeforeInitialRead:
          case _Race.renewProofAfterInitialRead:
            break;
        }

        response.completeError(
          const ApiException(
            'operation_busy',
            statusCode: 409,
            controlOutcome: 'not-dispatched',
          ),
        );
        await refused;
        final share = DiagnosticShareProbe();
        addTearDown(share.close);
        if (race == _Race.directoryAfterSendAndInitialReadAfterReply ||
            race == _Race.readAfterReply) {
          final file = await share.deliver(
            log.captureExport(),
            reason: 'after a send result while the checkpoint remains held',
          );
          _expectSharedSends(file, directoryFollowsSend ? 0 : 2);
          await completeStartup();
        }
        await pumpEventQueue();

        final keepsSend = switch (race) {
          _Race.directoryAfterSend ||
          _Race.directoryAfterSendAndInitialReadAfterReply ||
          _Race.manualClearDuringSend ||
          _Race.replacementPairingDuringSend ||
          _Race.loginEndsDuringSend => false,
          _ => true,
        };
        if (renew ||
            race == _Race.readDuringSend ||
            race == _Race.newerProofAfterPairingChange ||
            race == _Race.readAfterReply) {
          expect(log.computerScope(client), isNotNull);
        }
        expect(client.sends, 1);
        final document = jsonDecode(log.exportJson()) as Map;
        final ordinary = _sendRows(document['events'] as List);
        final copies = _copies(document);
        expect(
          ordinary.map((row) => row['kind']),
          keepsSend ? ['error', 'receipt'] : isEmpty,
        );
        expect(copies, ordinary);
        Object fields(Map row) => (
          row['kind'],
          row['request'],
          row['operation'],
          row['outcome'],
          row['code'],
          row['at'],
        );

        final stored = _sendRows(_storedRows(preferences, _ordinaryKey));
        expect(stored.map(fields), ordinary.map(fields));
        expect(_storedRows(preferences, _failureKey), stored);

        final file = await share.deliver(
          log.captureExport(),
          reason: 'after the original checkpoint and cut are settled',
        );
        _expectSharedSends(file, keepsSend ? 2 : 0);
        if (renew ||
            race == _Race.directoryAfterSendAndInitialReadAfterReply ||
            race == _Race.readAfterReply) {
          final (coldAccount, coldLog, clone) = await _restartWithSameDirectory(
            preferences,
            secrets,
          );
          if (renew) {
            final nextHost = _hostRepository(coldAccount, coldLog, clone);
            await nextHost.connect(_host);
            final proof = coldLog.computerScope(nextHost.client);
            expect(proof, isNotNull);
            coldLog.recordReceipt(
              hostKey: _host,
              operation: DiagnosticOperation.send,
              outcome: DiagnosticReceiptOutcome.unknown,
              computer: proof,
            );
          }
          final coldFile = await share.deliver(
            coldLog.captureExport(),
            reason: 'cold start with the same full directory evidence',
          );
          _expectSharedSends(
            coldFile,
            renew
                ? 3
                : keepsSend
                ? 2
                : 0,
          );
          if (renew) {
            expect(
              _copies(coldFile).map((row) => row['computer']).toSet(),
              hasLength(1),
            );
          }
        }
      },
    );
  }

  for (final permitted in [true, false]) {
    for (final cut in _ConnectionCut.values) {
      test('retains only connection outcomes owned by the live interval '
          '($cut, approved=$permitted)', () async {
        final (
          :account,
          :log,
          :preferences,
          :secrets,
          :deliverDirectory,
          :completeStartup,
        ) = await _holdStartupCheckpoint();
        if (cut != _ConnectionCut.directoryDuring) {
          await deliverDirectory();
        }
        if (cut == _ConnectionCut.before) await completeStartup();
        final dispatched = Completer<void>();
        final answer = Completer<Access>();
        final host = _hostRepository(
          account,
          log,
          secrets,
          makeClient: (connection) =>
              FakeHostClient(connection)
                ..onConnect = () {
                  dispatched.complete();
                  return answer.future;
                },
        );
        final connection = host.connect(_host);
        await dispatched.future;
        final client = host.client! as FakeHostClient;
        if (cut == _ConnectionCut.directoryDuring) {
          await deliverDirectory();
        }
        if (cut != _ConnectionCut.before && cut != _ConnectionCut.after) {
          await completeStartup();
        }
        if (cut == _ConnectionCut.manual) log.clear();
        if (permitted) {
          answer.complete(client.identity!);
          await connection;
        } else {
          final denied = expectLater(
            connection,
            throwsA(
              isA<ApiException>().having((e) => e.statusCode, 'status', 403),
            ),
          );
          client.identity = null;
          answer.completeError(
            const ApiException('access_denied', statusCode: 403),
          );
          await denied;
        }
        if (cut == _ConnectionCut.after) await completeStartup();
        await pumpEventQueue();
        final retained =
            cut != _ConnectionCut.manual &&
            cut != _ConnectionCut.directoryDuring;
        expect(host.access?.approved == true, permitted);
        expect(log.computerScope(client) != null, retained && permitted);
        final expected = retained
            ? ['connecting', permitted ? 'connected' : 'disconnected']
            : [];
        void checkAttempts(List<Map> attempts) {
          expect(attempts.map((entry) => entry['state']), expected);
          if (retained) {
            expect(
              attempts.map((entry) => entry['attempt']).toSet(),
              hasLength(1),
            );
          }
        }

        checkAttempts(
          _hostAttempts(
            (jsonDecode(log.exportJson()) as Map)['events'] as List,
          ),
        );
        checkAttempts(_hostAttempts(_storedRows(preferences, _ordinaryKey)));
        final (_, coldLog, _) = await _restartWithSameDirectory(
          preferences,
          secrets,
        );
        checkAttempts(
          _hostAttempts(
            (jsonDecode(coldLog.exportJson()) as Map)['events'] as List,
          ),
        );
      });
    }
  }
}
