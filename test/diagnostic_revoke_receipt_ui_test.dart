import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/account_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/computers_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/computer_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_repository_test.dart' as fixture;
import 'support/fakes.dart';
import 'support/sheet_actions.dart';

const _target = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _other = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _independent = 'cccccccccccccccccccccccccccccccc';
const _session = '11111111-1111-4111-8111-111111111111';
const _password = 'synthetic verification password';
const _table = 'diagnostics.computerAliases.v1';
final _config = AppConfig(
  apiOrigin: Uri.https('api.agentkib.com'),
  accountOrigin: Uri.https('account.agentkib.com'),
  clientId: 'agentkib-remote-ios',
);

class _Relay {
  _Relay(this.refreshStatus, {this.initialDirectoryStatus = 200});

  final int refreshStatus;
  final int initialDirectoryStatus;
  final writes = <String>[];
  final automaticReadMayReturn = Completer<void>();
  int signIns = 0;
  int automaticReads = 0;
  bool revoked = false;
  bool restarted = false;
  bool independentRevoked = false;
  Future<void> Function()? beforeReceipt;
  bool _revokeInFlight = false;

  Future<http.Response> respond(http.Request request) async {
    expect(request.url.origin, _config.apiOrigin.origin);
    switch ((request.method, request.url.path)) {
      case ('POST', '/v1/auth/native/login'):
        signIns++;
        return fixture.response(fixture.tokens());
      case ('POST', '/v1/auth/reauth'):
        expect(fixture.payload(request)['password'], _password);
        writes.add('reauth');
        return fixture.response({'ok': true});
      case ('GET', '/v1/account'):
        return fixture.response(fixture.account());
      case ('GET', '/v1/account/sessions'):
        return fixture.response({
          'sessions': [
            {'id': _session, 'current': true},
          ],
        });
      case ('GET', '/v1/account/relay-usage'):
        return fixture.response({'error': 'not_found'}, 404);
      case ('GET', '/v1/account/devices'):
        if (revoked && !restarted && !_revokeInFlight) {
          automaticReads++;
          await automaticReadMayReturn.future;
          if (refreshStatus == 503) {
            return fixture.response({'error': 'service_unavailable'}, 503);
          }
        }
        return fixture.response({
          'devices': [
            _device(_target, revoked: revoked),
            _device(_other),
            _device(_independent, revoked: independentRevoked),
          ],
        }, revoked || restarted ? 200 : initialDirectoryStatus);
      case ('DELETE', '/v1/account/devices/$_target'):
        writes.add('revoke');
        revoked = true;
        if (beforeReceipt case final admitDirectory?) {
          _revokeInFlight = true;
          try {
            await admitDirectory();
          } finally {
            _revokeInFlight = false;
          }
        }
        return fixture.response({
          'revoked': true,
          'certificatesRevoked': 0,
          'certificatesPending': 0,
        });
      default:
        throw StateError('Unexpected synthetic account request');
    }
  }

  static Json _device(String id, {bool revoked = false}) => {
    'deviceId': id,
    if (!revoked) 'controlHost': '$id.control.remote.agentkib.com',
    'revoked': revoked,
    'online': !revoked,
  };
}

Future<
  ({ProviderContainer container, AccountRepository account, AppDiagnostics log})
>
_boot(_Relay relay, fixture.MemorySecretStore storage) =>
    http.runWithClient(() async {
      final log = AppDiagnostics(
        loadStore: SharedPreferences.getInstance,
        secretStore: storage,
        loadDiagnosticLogin: () =>
            AccountRepository.readDiagnosticLoginContinuity(storage, _config),
      );
      await log.initialize();
      final container = ProviderContainer(
        overrides: [
          configProvider.overrideWithValue(_config),
          secretStoreProvider.overrideWithValue(storage),
          diagnosticsProvider.overrideWithValue(log),
          preferencesProvider.overrideWith(
            (_) => Preferences()
              ..locale = const Locale('en')
              ..reduceTransparency = true
              ..reduceMotion = true,
          ),
        ],
      );
      await container.read(hostProvider).savedComputersReady;
      final account = container.read(accountProvider);
      await pumpEventQueue();
      expect(account.restoring, isFalse);
      if (!relay.restarted) {
        await account.login(username: 'account_a', password: _password);
        await pumpEventQueue();
      }
      expect(account.diagnosticLogin.sessionId, _session);
      return (container: container, account: account, log: log);
    }, () => MockClient(relay.respond));

Future<void> _revoke(
  WidgetTester tester,
  _Relay relay, {
  required bool computers,
}) async {
  if (computers) {
    final router = GoRouter.of(tester.element(find.byType(InboxScreen)));
    unawaited(router.push<void>(ComputersScreen.path));
  } else {
    await tester.tap(find.text('Account').last);
  }
  await tester.pumpAndSettle();
  final page = find.byType(computers ? ComputersScreen : AccountScreen);
  final target = find.descendant(
    of: page,
    matching: find.text('Computer ${_target.substring(0, 8)}'),
  );
  await tester.scrollUntilVisible(
    target,
    180,
    scrollable: find
        .descendant(of: page, matching: find.byType(Scrollable))
        .first,
  );
  final row = find.ancestor(of: target, matching: find.byType(ComputerRow));
  await tester.tap(
    find.descendant(
      of: row,
      matching: find.byTooltip(computers ? 'More options' : 'Revoke'),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Revoke').last);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Confirm'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const ValueKey('reauth-password')),
    _password,
  );
  await tapSheetAction(tester, 'reauth-confirm');
  for (var frame = 0; frame < 60 && relay.automaticReads == 0; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
    await tester.runAsync(() => pumpEventQueue(times: 2));
  }
  expect(
    relay.automaticReads,
    greaterThan(0),
    reason: 'writes: ${relay.writes}',
  );
  // Attach the Account page's FutureBuilder before returning the same HTTP
  // failure it would receive from the network.
  await tester.pump();
  relay.automaticReadMayReturn.complete();
  await tester.pumpAndSettle();
}

void main() {
  for (final computers in [false, true]) {
    for (final (hasBaseline, failedLocal, directoryFirst) in [
      (true, false, false),
      (true, true, false),
      (false, false, false),
      (false, true, false),
      (true, false, true),
      (true, true, true),
    ]) {
      testWidgets(
        '${computers ? 'Computers' : 'Account'} reports the confirmed revoke '
        'when refresh fails (baseline: $hasBaseline, local write failed: $failedLocal, '
        'directory before receipt: $directoryFirst)',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          SharedPreferences.setMockInitialValues({});
          final relay = _Relay(
            503,
            initialDirectoryStatus: hasBaseline ? 200 : 206,
          );
          final storage = fixture.MemorySecretStore();
          final first = (await tester.runAsync(() => _boot(relay, storage)))!;
          if (directoryFirst) {
            relay.beforeReceipt = () async {
              if (first.log.clearInProgress) {
                final cleared = Completer<void>();
                void observe() {
                  if (!first.log.clearInProgress && !cleared.isCompleted) {
                    cleared.complete();
                  }
                }

                first.log.addListener(observe);
                try {
                  await cleared.future;
                } finally {
                  first.log.removeListener(observe);
                }
              }
              expect(first.log.clearFailed, isFalse);
              await first.account.devices();
              expect(first.account.cachedDevices.first.revoked, isTrue);
            };
          }
          var blockedWrites = 0;
          if (failedLocal) {
            storage.onWrite = (key, value) async {
              if (key != _table) return;
              final reject = hasBaseline
                  ? (jsonDecode(value) as Json)['revokedCount'] == 1
                  : relay.writes.contains('reauth');
              if (!reject) return;
              blockedWrites++;
              throw StateError('synthetic diagnostic storage unavailable');
            };
          }
          try {
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: first.container,
                child: const AgentKibApp(),
              ),
            );
            await tester.pumpAndSettle();
            expect(first.account.diagnosticCheckpointBound, hasBaseline);
            await _revoke(tester, relay, computers: computers);
            expect(blockedWrites, failedLocal ? greaterThan(0) : 0);
            const warning =
                'Computer revoked · Local diagnostics clearing unconfirmed';
            expect(
              find.text(warning),
              failedLocal ? findsOneWidget : findsNothing,
            );
            expect(
              find.text('Computer revoked'),
              failedLocal ? findsNothing : findsOneWidget,
            );
            expect(
              find.byIcon(Icons.warning_amber_rounded),
              failedLocal ? findsOneWidget : findsNothing,
            );
            expect(
              find.byIcon(Icons.check_circle_outline),
              failedLocal ? findsNothing : findsOneWidget,
            );
            expect(find.text('Action not completed'), findsNothing);
            final directoryError = find.text('Could not load computers');
            expect(directoryError, findsOneWidget);
            if (computers) {
              final directoryRetry = find.byKey(
                const ValueKey('error-refresh'),
              );
              expect(directoryRetry, findsOneWidget);
              final reads = relay.automaticReads;
              await tester.ensureVisible(directoryRetry);
              await tester.tap(directoryRetry);
              await tester.pumpAndSettle();
              expect(relay.automaticReads, reads + 1);
              expect(directoryError, findsOneWidget);
            } else if (!directoryFirst) {
              final target = find.text('Computer ${_target.substring(0, 8)}');
              final row = tester.widget<ComputerRow>(
                find.ancestor(of: target, matching: find.byType(ComputerRow)),
              );
              expect(row.state, 'Revoked');
              expect(row.trailing, isNull);
              expect(row.onTap, isNull);
            } else {
              expect(first.account.cachedDevices.first.revoked, isTrue);
              expect(
                first.account.isDeviceRevocationConfirmed(_target),
                isTrue,
              );
            }
            expect(relay.writes, ['reauth', 'revoke']);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            first.container.dispose();
            first.log.dispose();
          }
        },
      );
    }
    for (final (refreshStatus, independentRevoked) in [
      (200, false),
      (503, false),
      (503, true),
    ]) {
      testWidgets(
        '${computers ? 'Computers' : 'Account'} settles revocation with refresh '
        '$refreshStatus before relaunch (another revoke: $independentRevoked)',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          SharedPreferences.setMockInitialValues({});
          final relay = _Relay(refreshStatus);
          final storage = fixture.MemorySecretStore();
          final first = (await tester.runAsync(() => _boot(relay, storage)))!;
          final old = first.log.captureExport();
          int? settled;
          try {
            expect(first.account.cachedDevices, hasLength(3));
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: first.container,
                child: const AgentKibApp(),
              ),
            );
            await tester.pumpAndSettle();
            await _revoke(tester, relay, computers: computers);
            expect(relay.writes, ['reauth', 'revoke']);
            expect(old.isCurrent(), isFalse);
            final uri = Uri.https('$_other.control.remote.agentkib.com');
            final host = FakeHostClient(HostConnection.https(uri));
            addTearDown(host.close);
            final scope = first.log.verifyComputer(
              host,
              deviceId: host.identity!.device!.id,
              login: (accountId: 'account_a', sessionId: _session),
            );
            expect(scope, isNotNull);
            first.log.recordReceipt(
              hostKey: uri.origin,
              sessionKey: 'synthetic-activity',
              operation: DiagnosticOperation.send,
              outcome: DiagnosticReceiptOutcome.unknown,
              computer: scope,
            );
            await tester.runAsync(pumpEventQueue);
            final saved = storage.values[_table];
            settled = saved == null
                ? null
                : (jsonDecode(saved) as Json)['revokedCount'] as int?;
            expect(first.log.length, 1);
            expect(first.log.exportJson(), contains('sendFailureEvents'));
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            first.container.dispose();
            first.log.dispose();
          }
          relay.restarted = true;
          relay.independentRevoked = independentRevoked;
          final persisted = (await tester.runAsync(() async {
            final preferences = await SharedPreferences.getInstance();
            await preferences.reload();
            return {
              for (final key in preferences.getKeys())
                key: ?preferences.get(key),
            };
          }))!;
          SharedPreferences.setMockInitialValues(persisted);
          final restoredStorage = fixture.MemorySecretStore()
            ..values.addAll(storage.values);
          final restored = (await tester.runAsync(
            () => _boot(relay, restoredStorage),
          ))!;
          try {
            expect(relay.signIns, 1);
            expect(restored.log.length, independentRevoked ? 0 : 1);
            expect(
              restored.log.exportJson().contains('sendFailureEvents'),
              !independentRevoked,
            );
            expect(settled, 1);
          } finally {
            restored.container.dispose();
            restored.log.dispose();
          }
        },
      );
    }
  }
}
