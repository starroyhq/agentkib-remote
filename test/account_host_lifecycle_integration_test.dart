import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fakes.dart';

const _address = 'https://computer.example.test';
const _session = '11111111-1111-4111-8111-111111111111';

http.Response _response(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

class _Fixture {
  _Fixture(this.account, this.host, this.connection, this.credentials);
  final AccountRepository account;
  final HostRepository host;
  final AgentKibClient connection;
  final SecureHostCredentials credentials;
  final remoteLogout = Completer<http.Response>();
  int computerLogouts = 0;
}

Future<_Fixture> _mount(WidgetTester tester) async {
  final secrets = MemorySecrets();
  final account = AccountRepository(
    config: AppConfig(
      apiOrigin: Uri.https('api.example.test'),
      accountOrigin: Uri.https('account.example.test'),
      clientId: 'agentkib-remote-ios',
    ),
    store: secrets,
    client: MockClient(
      (request) async => switch (request.url.path) {
        '/v1/auth/native/login' => _response({
          'accessToken': 'a' * 43,
          'refreshToken': 'r' * 43,
          'expiresIn': 600,
          'account': {
            'id': 'account',
            'username': 'account',
            'deviceCount': 0,
            'deviceLimit': 3,
            'totpEnabled': false,
          },
        }),
        '/v1/account/sessions' => _response({
          'sessions': [
            {'id': _session, 'current': true},
          ],
        }),
        '/v1/account/devices' => _response({'devices': <Object>[]}),
        '/v1/auth/logout' => _response({'ok': true}),
        '/v1/account' => _response({'error': 'authentication_required'}, 401),
        // Access rejection alone can be a rotation race. Only the refresh
        // endpoint's confirmed revocation ends this account and its pairings.
        '/v1/auth/token' => _response({'error': 'invalid_grant'}, 400),
        _ => throw StateError('Unexpected synthetic account request'),
      },
    ),
  );
  await account.login(username: 'account', password: 'synthetic password');
  final preferences = Preferences()
    ..locale = const Locale('en')
    ..reduceTransparency = true
    ..reduceMotion = true;
  final diagnostics = AppDiagnostics();
  addTearDown(diagnostics.dispose);
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        accountProvider.overrideWith((_) => account),
        secretStoreProvider.overrideWithValue(secrets),
        preferencesProvider.overrideWith((_) => preferences),
        diagnosticsProvider.overrideWithValue(diagnostics),
      ],
      // Keep the production hostProvider and App account-boundary listener.
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(AgentKibApp)),
  );
  final host = container.read(hostProvider);
  final credentials = SecureHostCredentials(secrets);
  final target = HostRepository.connection(_address);
  await credentials.write(
    target.storageKey,
    HostCredentials(
      cookies: const [
        StoredCookie(
          name: 'paired',
          value: 'old-phone',
          host: 'computer.example.test',
        ),
      ],
    ),
  );
  late _Fixture fixture;
  final connection = AgentKibClient(
    connection: target,
    credentialStore: credentials,
    httpClient: MockClient((request) async {
      if (request.url.path.endsWith('/access')) {
        return _response(approvedAccess().json);
      }
      if (request.url.path.endsWith('/logout')) {
        ++fixture.computerLogouts;
        expect(request.headers['cookie'], 'paired=old-phone');
        return fixture.remoteLogout.future;
      }
      throw StateError('Unexpected synthetic computer request');
    }),
  );
  fixture = _Fixture(account, host, connection, credentials);
  addTearDown(() {
    if (!fixture.remoteLogout.isCompleted) {
      fixture.remoteLogout.complete(_response({'ok': true}));
    }
    connection.close();
  });
  // Seed an already connected transport, retaining production account/host
  // providers and the real protocol client's asynchronous logout dispatch.
  final access = await connection.connect();
  host.client = connection;
  host.current = const SavedHost(address: _address, name: 'Computer');
  host.saved = const [
    SavedHost(
      address: _address,
      name: 'Computer',
      login: AccountLogin(accountId: 'account', sessionId: _session),
    ),
  ];
  host.access = access;
  host.catalog = ConversationCatalog.fromJson({
    'sessions': [],
    'workspaces': [],
  });
  host.synchronizeAccess();
  await tester.pumpAndSettle();
  return fixture;
}

void main() {
  for (final rejected in [false, true]) {
    testWidgets(
      rejected
          ? 'account rejection logs out the computer while immediately isolating its content'
          : 'account logout logs out the computer while immediately isolating its content',
      (tester) async {
        final fixture = await _mount(tester);
        final diagnostics = fixture.host.diagnostics;
        diagnostics.recordReceipt(
          hostKey: _address,
          operation: DiagnosticOperation.send,
          outcome: DiagnosticReceiptOutcome.unknown,
        );
        expect(diagnostics.exportJson(), contains('sendFailureEvents'));
        final ending = rejected
            ? expectLater(
                fixture.account.refresh(),
                throwsA(isA<AccountException>()),
              )
            : fixture.account.logout();
        await tester.pump();
        // The account boundary takes effect without waiting for the computer.
        expect(fixture.account.profile, isNull);
        expect(fixture.host.current, isNull);
        expect(fixture.host.client, isNull);
        expect(fixture.host.catalog, isNull);
        expect(diagnostics.exportJson(), isNot(contains('sendFailureEvents')));
        expect(fixture.computerLogouts, 1);
        expect(fixture.connection.isClosed, isFalse);
        fixture.remoteLogout.complete(_response({'ok': true}));
        await ending;
        await tester.pumpAndSettle();
        expect(fixture.connection.isClosed, isTrue);
        expect(fixture.host.saved.single.authorized, isFalse);
        expect(
          await fixture.credentials.read(
            HostRepository.connection(_address).storageKey,
          ),
          isNull,
        );
      },
    );
  }
}
