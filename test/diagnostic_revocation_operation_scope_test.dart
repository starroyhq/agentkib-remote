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
  newerProofAfterPairingChange,
  directoryAfterSend,
  manualClearDuringSend,
  replacementPairingDuringSend,
  loginEndsDuringSend,
}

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

List<Map> _sendRows(List rows) => rows
    .cast<Map>()
    .where((row) => row['request'] == 'send' || row['operation'] == 'send')
    .toList();

List<Map> _storedRows(SharedPreferences preferences, String key) =>
    (jsonDecode(preferences.getString(key) ?? '[]') as List).cast<Map>();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final race in _Race.values) {
    test(
      'revocation cut follows dispatch and pairing positions ($race)',
      () async {
        SharedPreferences.setMockInitialValues({});
        final secrets = fixture.MemorySecretStore();
        final initial = _SyntheticAccount(secrets)
          ..adoptDirectory(revoked: false);
        final (original, originalLog) = await initial.mount();
        // Establish a continuous-login checkpoint with one old revoked device.
        // The next run's full directory contains one independent new revoke.
        await original.login(username: 'account_a', password: 'synthetic');
        await pumpEventQueue();
        originalLog.recordReceipt(
          hostKey: _host,
          operation: DiagnosticOperation.send,
          outcome: DiagnosticReceiptOutcome.unknown,
        );
        await pumpEventQueue();
        final preferences = await SharedPreferences.getInstance();
        expect(
          _storedRows(preferences, _failureKey).single['outcome'],
          'unknown',
        );
        expect(original.diagnosticCheckpointBound, isTrue);
        final checkpoint = secrets.values[_checkpoint]!;
        expect((jsonDecode(checkpoint) as Map)['revokedCount'], 1);
        await originalLog.initialize();

        final firstRead = Completer<String?>();
        var holding = true;
        secrets.onRead = (key) async => key == _checkpoint && holding
            ? firstRead.future
            : secrets.values[key];
        final boot = _SyntheticAccount(secrets);
        final (account, log) = await boot.mount();
        expect(await account.currentSessionId(), _session);
        expect(account.diagnosticCheckpointBound, isTrue);

        Future<void> deliverDirectory() async {
          boot.adoptDirectory();
          await pumpEventQueue();
          expect(
            account.cachedDevices.map((device) => (device.id, device.revoked)),
            [(_olderDevice, true), (_newlyRevokedDevice, true)],
          );
        }

        Future<void> completeStartup() async {
          holding = false;
          firstRead.complete(checkpoint);
          await log.initialize();
          await pumpEventQueue();
        }

        if (race != _Race.proofBeforeDirectory &&
            race != _Race.directoryAfterSend) {
          await deliverDirectory();
        }
        if (race == _Race.readBeforeSend ||
            race == _Race.manualClearDuringSend ||
            race == _Race.loginEndsDuringSend) {
          await completeStartup();
        }

        late FakeHostClient client;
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
              client = FakeHostClient(connection),
        );
        addTearDown(host.dispose);
        await host.connect(_host);
        if (race == _Race.proofBeforeDirectory) await deliverDirectory();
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
        if (race == _Race.readAfterReply) await completeStartup();
        await pumpEventQueue();

        final keepsSend = switch (race) {
          _Race.directoryAfterSend ||
          _Race.manualClearDuringSend ||
          _Race.replacementPairingDuringSend ||
          _Race.loginEndsDuringSend => false,
          _ => true,
        };
        if (race == _Race.readDuringSend ||
            race == _Race.newerProofAfterPairingChange ||
            race == _Race.readAfterReply) {
          expect(log.computerScope(client), isNotNull);
        }
        expect(client.sends, 1);
        final document = jsonDecode(log.exportJson()) as Map;
        final ordinary = _sendRows(document['events'] as List);
        final copies = (document['sendFailureEvents'] as List?) ?? const [];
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
      },
    );
  }
}
