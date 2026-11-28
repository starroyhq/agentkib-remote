import 'dart:async';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/account_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/computers_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/computer_row.dart';
import 'package:agentkib_remote/ui/form_fields.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'support/fakes.dart';
import 'support/sheet_actions.dart';

final _named = 'a' * 32, _legacy = 'b' * 32;

/// An account on a service with computer names: one computer has a name,
/// the other comes from a service that reports none.
class _NamingAccount extends AccountRepository {
  _NamingAccount()
    : super(config: AppConfig.environment(), store: MemorySecrets()) {
    profile = const AccountProfile(
      id: 'synthetic-account',
      username: 'synthetic_user',
      deviceCount: 2,
      deviceLimit: 5,
      totpEnabled: false,
    );
  }
  String name = 'Studio';
  final renames = <(String, String)>[];
  AccountDevice _device(String id, {String? name, bool renamable = false}) =>
      AccountDevice(
        id: id,
        controlHost: '$id.control.remote.agentkib.com',
        online: true,
        revoked: false,
        name: name,
        renamable: renamable,
      );
  @override
  Future<List<AccountDevice>> devices() async => [
    _device(_named, name: name, renamable: true),
    _device(_legacy),
  ];
  @override
  Future<AccountDevice> renameDevice(String id, String name) async {
    renames.add((id, name));
    this.name = '$name (2)';
    return _device(id, name: this.name, renamable: true);
  }
}

Future<_NamingAccount> _mount(
  WidgetTester tester, {
  required bool computers,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  final secrets = MemorySecrets();
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) => FakeHostClient(connection),
  );
  await host.connect('https://base.example.test', name: 'Initial computer');
  final account = _NamingAccount();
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
  return account;
}

Future<Finder> _row(
  WidgetTester tester,
  String name,
  Type page,
  Type row,
) async {
  final target = find.descendant(
    of: find.byType(page),
    matching: find.text(name),
  );
  await tester.scrollUntilVisible(
    target,
    180,
    scrollable: find
        .descendant(of: find.byType(page), matching: find.byType(Scrollable))
        .first,
  );
  await tester.pumpAndSettle();
  return find.ancestor(of: target, matching: find.byType(row));
}

Future<void> _enterName(WidgetTester tester, String name) async {
  // AppTextField shows its label above the field, outside the TextFormField.
  final field = find.descendant(
    of: find.widgetWithText(AppTextField, 'Computer name'),
    matching: find.byType(TextFormField),
  );
  expect(tester.widget<TextFormField>(field).controller!.text, 'Studio');
  await tester.enterText(field, name);
  await tapSheetAction(tester, 'input-confirm');
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Me shows account computer names and renames a named one', (
    tester,
  ) async {
    final account = await _mount(tester, computers: false);
    final legacy = await _row(
      tester,
      'Computer bbbbbbbb',
      AccountScreen,
      ComputerRow,
    );
    // Without names from the service the menu only revokes, as before.
    expect(
      find.descendant(of: legacy, matching: find.byTooltip('Revoke')),
      findsOneWidget,
    );
    final named = await _row(tester, 'Studio', AccountScreen, ComputerRow);
    await tester.tap(
      find.descendant(of: named, matching: find.byTooltip('More options')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Revoke'), findsOneWidget);
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await _enterName(tester, '  Laptop ');
    expect(account.renames, [(_named, 'Laptop')]);
    expect(find.text('Laptop (2)'), findsOneWidget);
  });

  testWidgets('Computers offers rename only for computers the service names', (
    tester,
  ) async {
    final account = await _mount(tester, computers: true);
    final legacy = await _row(
      tester,
      'Computer bbbbbbbb',
      ComputersScreen,
      ComputerRow,
    );
    await tester.tap(
      find.descendant(of: legacy, matching: find.byTooltip('More options')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsNothing);
    expect(find.text('Revoke'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    final named = await _row(tester, 'Studio', ComputersScreen, ComputerRow);
    await tester.tap(
      find.descendant(of: named, matching: find.byTooltip('More options')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await _enterName(tester, 'Laptop');
    expect(account.renames, [(_named, 'Laptop')]);
    expect(find.text('Laptop (2)'), findsOneWidget);
  });
}
