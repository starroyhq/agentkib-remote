import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_repository_test.dart' as fixture;
import 'support/fakes.dart';

const _broker = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _old = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _pairing = 'cccccccccccccccccccccccccccccccc';
const _session = '11111111-1111-4111-8111-111111111111';
final _origin = Uri.https('$_broker.control.remote.agentkib.com');
final _relay = AppConfig(
  apiOrigin: Uri.https('api.agentkib.com'),
  accountOrigin: Uri.https('account.agentkib.com'),
  clientId: 'agentkib-remote-ios',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (name, challengeOwner, revoked, keepsFresh) in [
    ('exact bound broker', 'account_a', _broker, false),
    ('missing owner proof', null, _broker, true),
    ('different account owner', 'another-account', _broker, true),
    ('unrelated physical pairing ID', 'account_a', _pairing, true),
  ]) {
    test('a partial directory can use verified host evidence: $name', () async {
      SharedPreferences.setMockInitialValues({});
      final secrets = fixture.MemorySecretStore();
      var status = 200;
      var devices = <JsonMap>[
        {'deviceId': _old, 'revoked': true},
      ];
      Future<(AppDiagnostics, AccountRepository)> start({
        required bool cold,
      }) async {
        final log = AppDiagnostics(
          loadStore: SharedPreferences.getInstance,
          secretStore: secrets,
          loadDiagnosticLogin: () =>
              AccountRepository.readDiagnosticLoginContinuity(secrets, _relay),
        );
        await log.initialize();
        final account = AccountRepository(
          config: _relay,
          store: secrets,
          client: MockClient(
            (request) async => switch (request.url.path) {
              '/v1/auth/native/login' => fixture.response(fixture.tokens()),
              '/v1/account' => fixture.response(fixture.account()),
              '/v1/account/sessions' => fixture.response({
                'sessions': [
                  {'id': _session, 'current': true},
                ],
              }),
              '/v1/account/devices' => fixture.response({
                'devices': devices,
              }, status),
              _ => throw StateError('Unexpected HTTP request'),
            },
          ),
        );
        account.setDiagnosticRevocationHandlers(
          observeFact: log.applyAccountRevocation,
          isRetired: log.isAccountDeviceRetired,
          retireDiagnostics: log.retireAccountDiagnostics,
        );
        if (cold) {
          await account.initialize();
        } else {
          await account.login(username: 'account_a', password: 'synthetic');
          expect(
            await log.clearForAcceptedLogin(allowAccountAliases: true),
            true,
          );
          await account.bindDiagnosticCheckpoint(account.identityGeneration);
        }
        await account.devices();
        await pumpEventQueue();
        return (log, account);
      }

      final (before, firstAccount) = await start(cold: false);
      expect(
        (jsonDecode(secrets.values['diagnostics.computerAliases.v1']!)
            as Map)['revokedCount'],
        1,
      );
      before.dispose();
      firstAccount.dispose();

      status = 206;
      devices = [];
      final (log, account) = await start(cold: true);
      addTearDown(log.dispose);
      addTearDown(account.dispose);
      expect(await account.currentSessionId(), _session);
      final host = HostRepository(
        secrets,
        requireOfficialAccount: true,
        diagnostics: log,
        diagnosticLogin: () => account.diagnosticLogin,
        diagnosticOriginRetired: account.isDiagnosticOriginRetired,
        accountId: () => account.profile?.id,
        clientFactory: (connection, _, _) =>
            FakeHostClient(connection)
              ..identity = Access.fromJson({
                ...approvedAccess(_pairing).json,
                'accountLogin': {
                  'required': true,
                  'proofVersion': 1,
                  'bound': true,
                  'deviceId': _broker,
                  'challenge': List.filled(43, 'token').join(),
                  'accountId': ?challengeOwner,
                },
              }),
      );
      addTearDown(host.dispose);
      if (name == 'different account owner') {
        await expectLater(
          host.connect(_origin.origin),
          throwsA(
            isA<ApiException>().having(
              (error) => error.code,
              'code',
              'account_mismatch',
            ),
          ),
        );
        expect(log.computerScope(host.client), isNull);
      } else {
        await host.connect(_origin.origin);
        expect(host.access?.approved, true);
        expect(log.computerScope(host.client), isNotNull);
      }
      log.recordReceipt(
        hostKey: _origin.origin,
        operation: DiagnosticOperation.send,
        outcome: DiagnosticReceiptOutcome.unknown,
      );
      final snapshot = log.captureExport();
      expect(snapshot.document, contains('sendFailureEvents'));
      devices = [
        {'deviceId': revoked, 'revoked': true},
      ];
      await account.devices();
      await pumpEventQueue();
      expect(snapshot.isCurrent(), keepsFresh);
      expect(log.exportJson().contains('sendFailureEvents'), keepsFresh);
    });
  }
}
