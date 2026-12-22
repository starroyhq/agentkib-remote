import 'dart:async';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/account_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/catalog_snapshot_store.dart';
import 'package:agentkib_remote/hosts/computers_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/computer_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';
import 'support/sheet_actions.dart';

const _baseAddress = 'https://base.example.test';
const _password = 'synthetic verification password';

class _RevokingAccount extends AccountRepository {
  _RevokingAccount()
    : super(config: AppConfig.environment(), store: MemorySecrets()) {
    profile = const AccountProfile(
      id: 'synthetic-account',
      username: 'synthetic_user',
      deviceCount: 2,
      deviceLimit: 5,
      totpEnabled: false,
    );
  }

  final remaining = [
    for (final digit in ['a', 'b'])
      AccountDevice(
        id: digit * 32,
        controlHost: '${digit * 32}.control.remote.agentkib.com',
        online: true,
        revoked: false,
      ),
  ];
  final deletedPaths = <String>[];
  final verifiedPasswords = <String>[];

  @override
  Future<List<AccountDevice>> devices() async => List.of(remaining);

  @override
  Future<bool> reauthenticate({
    required String password,
    String? totp,
    String? recoveryCode,
  }) async {
    verifiedPasswords.add(password);
    return true;
  }

  @override
  Future<Json> mutate(
    String path, [
    Json body = const {},
    String method = 'POST',
  ]) async {
    if (method != 'DELETE' ||
        !remaining.any(
          (device) => path == '/v1/account/devices/${device.id}',
        )) {
      throw StateError('Unexpected account mutation');
    }
    deletedPaths.add(path);
    remaining.removeWhere((device) => path.endsWith('/${device.id}'));
    return {'ok': true};
  }
}

class _SnapshotHost extends HostRepository {
  _SnapshotHost(super.store)
    : super(clientFactory: (connection, _, _) => FakeHostClient(connection));

  final clearedAddresses = <String>[];

  @override
  Future<void> clearComputerSnapshot(String address) {
    clearedAddresses.add(address);
    return super.clearComputerSnapshot(address);
  }
}

Future<
  ({
    _SnapshotHost host,
    _RevokingAccount account,
    CatalogSnapshotStore snapshots,
  })
>
_mount(WidgetTester tester, {required bool computers}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  final secrets = MemorySecrets();
  final host = _SnapshotHost(secrets);
  await host.connect(_baseAddress, name: 'Initial computer');
  final account = _RevokingAccount();
  final preferences = Preferences()
    ..locale = const Locale('en')
    ..reduceTransparency = true
    ..reduceMotion = true;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        hostProvider.overrideWith((_) => host),
        accountProvider.overrideWith((_) => account),
        preferencesProvider.overrideWith((_) => preferences),
      ],
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  final router = GoRouter.of(tester.element(find.byType(InboxScreen)));
  if (computers) {
    unawaited(router.push<void>(ComputersScreen.path));
  } else {
    await tester.tap(find.text('Account').last);
  }
  await tester.pumpAndSettle();
  return (
    host: host,
    account: account,
    snapshots: CatalogSnapshotStore(secrets),
  );
}

Future<void> _openRevocation(
  WidgetTester tester,
  AccountDevice device, {
  required bool computers,
}) async {
  final page = find.byType(computers ? ComputersScreen : AccountScreen);
  // Account computers without a name read as "Computer" and their ID start.
  final target = find.descendant(
    of: page,
    matching: find.text('Computer ${device.id.substring(0, 8)}'),
  );
  await tester.scrollUntilVisible(
    target,
    180,
    scrollable: find
        .descendant(of: page, matching: find.byType(Scrollable))
        .first,
  );
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  final row = find.ancestor(
    of: target,
    matching: find.byType(ComputerRow),
  );
  await tester.tap(
    find.descendant(
      of: row,
      matching: find.byTooltip(computers ? 'More options' : 'Revoke'),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Revoke').last);
  await tester.pumpAndSettle();
  expect(
    find.text(
      'Revoke access for Computer ${device.id.substring(0, 8)}? Pair it again to reconnect',
    ),
    findsOneWidget,
  );
  expect(find.textContaining(device.id), findsNothing);
}

Future<void> _verifyAndConfirm(WidgetTester tester) async {
  await tester.tap(find.text('Revoke').last);
  await tester.pumpAndSettle();
  final password = find.byKey(const ValueKey('reauth-password'));
  await tester.enterText(password, _password);
  await tapSheetAction(tester, 'reauth-confirm');
  await tester.pumpAndSettle();
}

void main() {
  for (final computers in [false, true]) {
    testWidgets(
      '${computers ? 'Computers' : 'Account'} revocation clears saved and current computer snapshots after verification',
      (tester) async {
        final app = await _mount(tester, computers: computers);
        final devices = List.of(app.account.remaining);
        for (final (index, device) in devices.indexed) {
          await _openRevocation(tester, device, computers: computers);
          final address = device.connectionUri!.origin;
          // A selection can change while confirmation is open. Account rows
          // for already saved devices otherwise have no revoke menu.
          await app.host.connect(address, name: 'Selected during confirmation');
          if (index == 0) await app.host.connect(_baseAddress);
          await tester.pumpAndSettle();
          expect(
            app.host.saved.any((saved) => saved.address == address),
            isTrue,
          );
          expect(await app.snapshots.read(address), isNotNull);
          expect(app.host.clearedAddresses, hasLength(index));
          expect(app.account.deletedPaths, hasLength(index));

          await _verifyAndConfirm(tester);

          expect(
            app.account.verifiedPasswords,
            List.filled(index + 1, _password),
          );
          expect(
            app.account.deletedPaths.last,
            '/v1/account/devices/${device.id}',
          );
          expect(app.host.clearedAddresses, [
            for (final revoked in devices.take(index + 1))
              revoked.connectionUri!.origin,
          ]);
          expect(await app.snapshots.read(address), isNull);
          expect(await app.snapshots.read(_baseAddress), isNotNull);
          expect(app.host.current?.address, index == 0 ? _baseAddress : null);
          expect(tester.takeException(), isNull);
        }
      },
    );
  }
}
