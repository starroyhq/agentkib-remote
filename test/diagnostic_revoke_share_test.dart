import 'dart:async';
import 'dart:io';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'account_repository_test.dart' as fixture;
import 'diagnostics_test.dart' show pumpDiagnostics;

const _deviceId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _session = '11111111-1111-4111-8111-111111111111';
const _temporaryPath = MethodChannel('plugins.flutter.io/path_provider');
const _systemShare = MethodChannel('dev.fluttercommunity.plus/share');

void main() {
  for (final (firstStatus, secondStatus) in [
    (403, 200),
    (503, 200),
    (503, 403),
    (403, null),
    (503, null),
  ]) {
    testWidgets(
      secondStatus == null
          ? 'independent revocation after $firstStatus stops the previous share'
          : 'revoke $firstStatus → $secondStatus stops the previous share',
      (tester) async {
        final secrets = fixture.MemorySecretStore();
        late Completer<void> secondDispatch;
        late Completer<http.Response> secondResponse;
        var dispatched = 0;
        var revoked = false;
        late AccountRepository account;
        late AppDiagnostics log;
        await tester.runAsync(() async {
          secondDispatch = Completer<void>();
          secondResponse = Completer<http.Response>();
          account = AccountRepository(
            config: fixture.config,
            store: secrets,
            client: MockClient((request) async {
              if (fixture.isLogin(request)) {
                return fixture.response(fixture.tokens());
              }
              switch (request.url.path) {
                case '/v1/account':
                  return fixture.response(fixture.account());
                case '/v1/account/sessions':
                  return fixture.response({
                    'sessions': [
                      {'id': _session, 'current': true},
                    ],
                  });
                case '/v1/account/devices':
                  return fixture.response({
                    'devices': [
                      {
                        'deviceId': _deviceId,
                        if (!revoked)
                          'controlHost':
                              '$_deviceId.control.remote.agentkib.com',
                        'online': !revoked,
                        'revoked': revoked,
                      },
                    ],
                  });
                case '/v1/account/relay-usage':
                  return fixture.response({'error': 'not_found'}, 404);
                case '/v1/account/devices/$_deviceId':
                  expect(request.method, 'DELETE');
                  if (++dispatched == 1) {
                    return fixture.response({
                      'error': 'service_unavailable',
                    }, firstStatus);
                  }
                  secondDispatch.complete();
                  return secondResponse.future;
                default:
                  throw StateError('Unexpected account request');
              }
            }),
          );
          log = AppDiagnostics();
          await account.initialize();
          final providers = ProviderContainer(
            overrides: [
              configProvider.overrideWithValue(fixture.config),
              secretStoreProvider.overrideWithValue(secrets),
              diagnosticsProvider.overrideWithValue(log),
              accountProvider.overrideWith((_) => account),
            ],
          );
          addTearDown(log.dispose);
          addTearDown(providers.dispose);
          final host = providers.read(hostProvider);
          await host.savedComputersReady.timeout(const Duration(seconds: 3));
          await account.login(username: 'account_a', password: 'synthetic');
          await pumpEventQueue();
          expect(account.diagnosticLogin.sessionId, _session);
          await expectLater(
            account.revokeDevice(_deviceId),
            throwsA(isA<AccountException>()),
          );
          expect(account.uncertain, firstStatus == 503);
          // The refused retry control leaves the original unknown dispatch
          // pending. A fresh directory confirming the target is active would
          // instead settle it before the next revocation.
          await account.refresh(includeDevices: secondStatus != 403);
          expect(account.uncertain, isFalse);
          expect(account.cachedDevices.single.revoked, isFalse);
          expect(account.cachedDevices.single.online, isTrue);
        });
        log.recordReceipt(
          hostKey: 'https://synthetic.example',
          operation: DiagnosticOperation.send,
          outcome: DiagnosticReceiptOutcome.unknown,
        );
        final stale = log.captureExport();
        expect(stale.document, contains('sendFailureEvents'));
        final generation = log.generation;

        final directory = Directory.systemTemp.createTempSync(
          'agentkib-revocation-share-test-',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final messenger = tester.binding.defaultBinaryMessenger;
        addTearDown(() {
          messenger.setMockMethodCallHandler(_temporaryPath, null);
          messenger.setMockMethodCallHandler(_systemShare, null);
        });
        final handedToSystem = <String>[];
        messenger.setMockMethodCallHandler(_systemShare, (call) async {
          expect(call.method, 'share');
          final path = (call.arguments['paths'] as List).single as String;
          handedToSystem.add(File(path).readAsStringSync());
          return null;
        });

        await pumpDiagnostics(tester, log);
        late Completer<String> temporaryPath;
        late Future<void> share;
        await tester.runAsync(() async {
          final resolving = Completer<void>();
          temporaryPath = Completer<String>();
          messenger.setMockMethodCallHandler(_temporaryPath, (call) async {
            expect(call.method, 'getTemporaryDirectory');
            resolving.complete();
            return temporaryPath.future;
          });
          final button = tester.widget<LiquidGlassButton>(
            find.byKey(const Key('export-diagnostics')),
          );
          share = (button.onPressed! as Future<void> Function())();
          await resolving.future.timeout(const Duration(seconds: 3));
        });
        expect(stale.isCurrent(), isTrue);

        late bool staleAtRevocation;
        late DiagnosticExport fresh;
        await tester.runAsync(() async {
          if (secondStatus == null) {
            revoked = true;
            await account.devices();
            staleAtRevocation = stale.isCurrent();
            log.recordLifecycle(DiagnosticLifecycleState.resumed);
            fresh = log.captureExport();
          } else {
            final revoke = account.revokeDevice(_deviceId);
            await secondDispatch.future.timeout(const Duration(seconds: 3));
            staleAtRevocation = stale.isCurrent();
            log.recordLifecycle(DiagnosticLifecycleState.resumed);
            fresh = log.captureExport();
            if (secondStatus == 200) {
              // The directory can confirm while the DELETE is still in flight.
              revoked = true;
              await account.devices();
              secondResponse.complete(fixture.response({'ok': true}));
              await revoke;
            } else {
              final denied = expectLater(
                revoke,
                throwsA(isA<AccountException>()),
              );
              secondResponse.complete(
                fixture.response({'error': 'forbidden'}, secondStatus),
              );
              await denied;
              revoked = true;
            }
          }
          await account.devices();
          expect(account.cachedDevices.single.revoked, isTrue);
          temporaryPath.complete(directory.path);
          await share.timeout(const Duration(seconds: 3));
        });
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(dispatched, secondStatus == null ? 1 : 2);
        expect(handedToSystem, isEmpty);
        expect(directory.listSync(), isEmpty);
        expect(staleAtRevocation, isFalse);
        expect(stale.isCurrent(), isFalse);
        expect(fresh.isCurrent(), isTrue);
        expect(fresh.document, isNot(contains('sendFailureEvents')));
        expect(log.generation, generation + 1);
        expect(log.length, 1);
      },
    );
  }
}
