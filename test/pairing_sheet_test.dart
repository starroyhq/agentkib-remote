import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/computers_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';
import 'support/sheet_actions.dart';

class _Account extends AccountRepository {
  _Account() : super(config: AppConfig.environment(), store: MemorySecrets());
  @override
  Future<List<AccountDevice>> devices() async => [];
}

class _PairClient extends FakeHostClient {
  _PairClient(super.connection) {
    identity = Access.fromJson({'status': 'unpaired'});
  }
  String? pairedName;
  @override
  Future<Access> pair({
    required String code,
    required String deviceName,
  }) async {
    pairedName = deviceName;
    return identity = Access.fromJson({
      'status': 'pending',
      'pending': {'verification': '472081'},
      'device': {'id': 'phone', 'name': deviceName},
    });
  }

  @override
  Future<Access> cancelPairing() async =>
      identity = Access.fromJson({'status': 'unpaired'});
}

Future<(GoRouter, HostRepository, List<_PairClient>)> _mount(
  WidgetTester tester,
) async {
  final clients = <_PairClient>[];
  final diagnostics = AppDiagnostics();
  addTearDown(diagnostics.dispose);
  final host = HostRepository(
    MemorySecrets(),
    diagnostics: diagnostics,
    clientFactory: (connection, _, _) {
      final client = _PairClient(connection);
      clients.add(client);
      return client;
    },
  );
  final router = GoRouter(
    initialLocation: ComputersScreen.path,
    routes: [
      GoRoute(
        path: ComputersScreen.path,
        builder: (_, _) => const Scaffold(body: ComputersScreen()),
      ),
      GoRoute(
        path: '/inbox',
        builder: (_, _) => const Scaffold(body: Text('INBOX ROUTE')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        hostProvider.overrideWith((_) => host),
        accountProvider.overrideWith((_) => _Account()),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) => LiquidGlassTheme(
          data: const LiquidGlassThemeData(
            reduceTransparency: true,
            reduceMotion: true,
          ),
          child: child!,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  return (router, host, clients);
}

Future<void> _connect(WidgetTester tester, String address) async {
  await tester.tap(find.byKey(const ValueKey('onboarding-manual')));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const ValueKey('computer-address')),
    address,
  );
  await tester.pump();
  await tapSheetAction(tester, 'computer-address-submit');
  await tester.pumpAndSettle();
  await tester.tap(find.text('Confirm'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('connecting opens pairing, then the verification number', (
    tester,
  ) async {
    final (router, host, clients) = await _mount(tester);
    await _connect(tester, 'http://192.168.1.24:7420');
    // The sheet opens by itself, with the unencrypted local warning.
    expect(find.text('Connect to 192.168.1.24'), findsOneWidget);
    expect(find.byKey(const ValueKey('pair-lan-warning')), findsOneWidget);
    expect(sheetActionEnabled(tester, 'pair-submit'), isFalse);
    await tester.enterText(find.byKey(const ValueKey('pair-code')), '48217359');
    await tester.enterText(
      find.byKey(const ValueKey('pair-name')),
      'Test phone',
    );
    await tester.pump();
    // The boxes show the digits typed into the one field.
    expect(find.text('4'), findsOneWidget);
    expect(find.text('9'), findsOneWidget);
    expect(sheetActionEnabled(tester, 'pair-submit'), isTrue);
    await tapSheetAction(tester, 'pair-submit');
    await tester.pumpAndSettle();
    expect(clients.single.pairedName, 'Test phone');
    expect(find.text('Waiting for approval'), findsOneWidget);
    expect(
      find.text('Check these numbers on the computer and approve'),
      findsNothing,
    );
    expect(find.text('47 20 81'), findsOneWidget);
    expect(find.text('192.168.1.24 · Test phone'), findsOneWidget);

    clients.single.identity = approvedAccess();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Waiting for approval'), findsNothing);
    expect(router.routeInformationProvider.value.uri.path, '/inbox');
    expect(find.text('Connected to 192.168.1.24'), findsOneWidget);
    expect(host.access?.approved, isTrue);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Connected to 192.168.1.24'), findsNothing);
  });

  testWidgets('cancelling the pairing sheet disconnects', (tester) async {
    final (router, host, _) = await _mount(tester);
    await _connect(tester, 'https://synthetic.example.test');
    expect(find.byKey(const ValueKey('pair-code')), findsOneWidget);
    // An encrypted address has no local warning.
    expect(find.byKey(const ValueKey('pair-lan-warning')), findsNothing);
    await tapSheetAction(tester, 'pair-dismiss');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pair-code')), findsNothing);
    expect(host.current, isNull);
    expect(
      router.routeInformationProvider.value.uri.path,
      ComputersScreen.path,
    );
  });

  testWidgets('a dismissed sheet can be reopened and cancels from waiting', (
    tester,
  ) async {
    final (_, host, _) = await _mount(tester);
    await _connect(tester, 'https://synthetic.example.test');
    await tester.enterText(find.byKey(const ValueKey('pair-code')), '12345678');
    await tester.pump();
    await tapSheetAction(tester, 'pair-submit');
    await tester.pumpAndSettle();
    // Dismissed by dragging, the page keeps where pairing stands.
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pair-cancel')), findsNothing);
    expect(find.textContaining('472081'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pair-open')));
    await tester.pumpAndSettle();
    expect(find.text('47 20 81'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pair-cancel')));
    await tester.pumpAndSettle();
    expect(find.text('47 20 81'), findsNothing);
    expect(host.current, isNull);
  });

  testWidgets('the scanner closes and offers typing the address', (
    tester,
  ) async {
    const method = MethodChannel(
      'dev.steenbakker.mobile_scanner/scanner/method',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      method,
      (call) async => switch (call.method) {
        'state' => 2,
        'request' => false,
        _ => null,
      },
    );
    for (final name in ['event', 'deviceOrientation']) {
      final channel = MethodChannel(
        'dev.steenbakker.mobile_scanner/scanner/$name',
      );
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    addTearDown(() => messenger.setMockMethodCallHandler(method, null));
    await _mount(tester);
    await tester.tap(find.byKey(const ValueKey('onboarding-scan')));
    await tester.pumpAndSettle();
    expect(find.byType(ScannerScreen), findsOneWidget);
    expect(
      find.text('Scan the QR code in AgentKib’s Remote access on the computer'),
      findsNothing,
    );
    // Without a camera there is no flashlight, but the address remains.
    expect(find.byKey(const ValueKey('scanner-torch')), findsNothing);
    expect(find.byKey(const ValueKey('scanner-enter-address')), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ScannerScreen), findsNothing);
  });
}
