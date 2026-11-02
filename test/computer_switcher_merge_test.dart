import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/account/computer_names.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/computer_switcher_sheet.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/computer_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _id = '0123456789abcdef0123456789abcdef';
const _address = 'https://$_id.control.remote.agentkib.com';

class _Account extends AccountRepository {
  _Account() : super(config: AppConfig.environment(), store: MemorySecrets()) {
    profile = const AccountProfile(
      id: 'synthetic-owner',
      username: 'synthetic_owner',
      deviceCount: 1,
      deviceLimit: 3,
      totpEnabled: false,
    );
    hasDeviceDirectory = true;
  }

  final _computers = [
    AccountDevice.fromJson({
      'deviceId': _id,
      'controlHost': '$_id.control.remote.agentkib.com',
      'name': 'Cloud studio',
      'online': false,
      'revoked': false,
    }),
  ];

  @override
  List<AccountDevice> get cachedDevices =>
      profile == null ? const [] : List.unmodifiable(_computers);

  @override
  AccountDevice? computerAt(String address) =>
      address == _address ? cachedDevices.firstOrNull : null;

  @override
  Future<List<AccountDevice>> devices() async => cachedDevices;

  void endIdentity() {
    profile = null;
    notifyListeners();
  }
}

class _Host extends HostRepository {
  _Host() : super(MemorySecrets()) {
    saved = [const SavedHost(address: _address, name: 'Reported Mac')];
  }

  void endPairing() {
    saved = [saved.single.copyWith(clearLogin: true, authorized: false)];
    notifyListeners();
  }
}

Widget _app({
  required _Account account,
  required _Host host,
  required ValueChanged<ComputerChoice> onChoice,
}) => AccountComputerNames(
  account: account,
  child: MaterialApp(
    locale: const Locale('en'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    theme: buildAppTheme(Brightness.light),
    builder: (_, child) => LiquidGlassTheme(
      data: const LiquidGlassThemeData(
        reduceTransparency: true,
        reduceMotion: true,
      ),
      child: child!,
    ),
    home: Scaffold(
      body: CurrentComputerSwitcher(
        host: host,
        account: account,
        onChoice: onChoice,
      ),
    ),
  ),
);

void main() {
  testWidgets(
    'open switcher keeps the cloud name and reflects ended pairing before local fallback',
    (tester) async {
      final account = _Account(), host = _Host();
      addTearDown(account.dispose);
      addTearDown(host.dispose);
      ComputerChoice? chosen;
      await tester.pumpWidget(
        _app(account: account, host: host, onChoice: (value) => chosen = value),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('computer-switcher')));
      await tester.pumpAndSettle();
      ComputerRow row() => tester.widget<ComputerRow>(find.byType(ComputerRow));
      expect(row().name, 'Cloud studio');
      expect(row().state, 'Paired');

      // A sign-out may end this pairing while the switcher is already open.
      // The host notification must update authorization without persisting the
      // account's display name into the independent saved-computer label.
      host.endPairing();
      await tester.pumpAndSettle();
      expect(row().name, 'Cloud studio');
      expect(row().state, 'Not paired');
      expect(host.saved.single.name, 'Reported Mac');

      account.endIdentity();
      await tester.pumpAndSettle();
      expect(row().name, 'Reported Mac');
      expect(row().state, 'Not paired');
      await tester.tap(find.text('Reported Mac'));
      await tester.pumpAndSettle();
      expect(chosen, isA<ConnectComputer>());
      expect((chosen! as ConnectComputer).address, _address);
      expect((chosen! as ConnectComputer).name, 'Reported Mac');
      expect(host.saved.single.authorized, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'connecting an account computer does not persist its cloud name',
    (tester) async {
      final account = _Account(), host = _Host();
      addTearDown(account.dispose);
      addTearDown(host.dispose);
      host.saved = [
        const SavedHost(
          address: 'https://other.example.test',
          name: 'Other laptop',
        ),
      ];
      ComputerChoice? chosen;
      await tester.pumpWidget(
        _app(account: account, host: host, onChoice: (value) => chosen = value),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('computer-switcher')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cloud studio'));
      await tester.pumpAndSettle();
      expect(chosen, isA<ConnectComputer>());
      final connection = chosen! as ConnectComputer;
      expect(connection.address, _address);
      expect(connection.fromAccount, isTrue);
      expect(connection.name, isNull);
      expect(host.saved.single.name, 'Other laptop');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
