import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/history/history_search_screen.dart';
import 'package:agentkib_remote/hosts/computers_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'files_test_support.dart';
import 'support/fakes.dart';
import 'support/sheet_actions.dart';

class _Account extends AccountRepository {
  _Account() : super(config: AppConfig.environment(), store: MemorySecrets());
  List<AccountDevice> computers = [];
  @override
  Future<List<AccountDevice>> devices() async => computers;
}

class _PairClient extends FakeHostClient {
  _PairClient(super.connection) {
    identity = Access.fromJson({'status': 'unpaired'});
  }
  int pairs = 0;
  Future<Access> Function()? readAccess;
  Completer<Access>? cancelled;
  @override
  Future<Access> pair({
    required String code,
    required String deviceName,
  }) async {
    pairs++;
    return identity = Access.fromJson({
      'status': 'pending',
      'pending': {'verification': 'SYNTHETIC'},
    });
  }

  @override
  Future<Access> access() async =>
      readAccess == null ? identity! : readAccess!();
  @override
  Future<Access> cancelPairing() async => cancelled == null
      ? Access.fromJson({'status': 'unpaired'})
      : cancelled!.future;
}

class _CatalogClient extends FakeHostClient {
  _CatalogClient(super.connection);
  bool empty = false;
  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': empty ? [] : [testSession().json],
    'workspaces': [],
  });
}

Future<GoRouter> _mount(
  WidgetTester tester,
  HostRepository host, {
  _Account? account,
  Locale locale = const Locale('en'),
  ThemeMode mode = ThemeMode.light,
  String location = ComputersScreen.path,
  bool reduceTransparency = true,
}) async {
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: ComputersScreen.path,
        builder: (_, _) => const Scaffold(body: ComputersScreen()),
      ),
      GoRoute(
        path: '/inbox',
        builder: (_, _) => const Scaffold(body: Text('INBOX ROUTE')),
      ),
      GoRoute(
        path: '/sessions',
        builder: (_, _) => const Scaffold(body: CatalogScreen()),
      ),
      GoRoute(
        path: '/account',
        builder: (_, _) => const Scaffold(body: Text('ACCOUNT ROUTE')),
      ),
      GoRoute(
        path: '/history',
        builder: (_, _) => HistorySearchScreen(host: host),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        hostProvider.overrideWith((_) => host),
        accountProvider.overrideWith((_) => account ?? _Account()),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        themeMode: mode,
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        locale: locale,
        supportedLocales: const [
          Locale('en'),
          Locale('zh'),
          Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
          Locale('ja'),
        ],
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (_, child) => LiquidGlassTheme(
          data: LiquidGlassThemeData(
            reduceTransparency: reduceTransparency,
            reduceMotion: true,
          ),
          child: child!,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

/// Opens the pairing sheet from the page's card unless it is already open.
Future<void> _openPairing(WidgetTester tester) async {
  if (find.byKey(const ValueKey('pair-code')).evaluate().isNotEmpty) return;
  final open = find.byKey(const ValueKey('pair-open'));
  await tester.ensureVisible(open);
  await tester.tap(open);
  await tester.pumpAndSettle();
}

Future<void> _pair(WidgetTester tester) async {
  await _openPairing(tester);
  final code = find.byKey(const ValueKey('pair-code'));
  await tester.ensureVisible(code);
  await tester.enterText(code, '12345678');
  await tester.pump();
  final submit = find.byKey(const ValueKey('pair-submit'));
  await tester.ensureVisible(submit);
  await tester.tap(submit);
  await tester.pumpAndSettle();
}

Future<(HostRepository, _PairClient)> _pairHost() async {
  late _PairClient client;
  final diagnostics = AppDiagnostics();
  addTearDown(diagnostics.dispose);
  final host = HostRepository(
    MemorySecrets(),
    diagnostics: diagnostics,
    clientFactory: (connection, _, _) => client = _PairClient(connection),
  );
  await host.connect('https://synthetic.example.test');
  return (host, client);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final locale in [
    const Locale('en'),
    const Locale('zh'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    const Locale('ja'),
  ]) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'first-use paths fit ${locale.toLanguageTag()} ${mode.name} with large text',
        (tester) async {
          tester.view.physicalSize = const Size(320, 760);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = 1.6;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final host = HostRepository(MemorySecrets());
          await _mount(tester, host, locale: locale, mode: mode);
          for (final key in [
            'onboarding-login',
            'onboarding-scan',
            'onboarding-manual',
          ]) {
            await tester.ensureVisible(find.byKey(ValueKey(key)));
            expect(find.byKey(ValueKey(key)), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets(
    'manual address validates before connection and preserves confirmation',
    (tester) async {
      final host = HostRepository(MemorySecrets());
      await _mount(tester, host);
      await tester.tap(find.byKey(const ValueKey('onboarding-manual')));
      await tester.pumpAndSettle();
      final o = lookupAppLocalizations(const Locale('en'));
      final input = find.byKey(const ValueKey('computer-address'));
      final submit = find.byKey(const ValueKey('computer-address-submit'));
      final lan = find.byKey(const ValueKey('computer-address-lan'));
      expect(sheetActionEnabled(tester, 'computer-address-submit'), isFalse);
      expect(find.text(o.addressHint), findsOneWidget);
      for (final value in [
        'example.test',
        'https://synthetic.example.test/?token=test',
        'http://public.example.test:4222',
      ]) {
        await tester.enterText(input, value);
        await tester.pump();
        expect(sheetActionEnabled(tester, 'computer-address-submit'), isFalse);
        expect(find.text(o.invalidAddress), findsOneWidget);
        // The error replaces the explanation.
        expect(find.text(o.addressHint), findsNothing);
        expect(lan, findsNothing);
        expect(host.client, isNull);
      }
      await tester.enterText(input, 'https://synthetic.example.test');
      await tester.pump();
      expect(sheetActionEnabled(tester, 'computer-address-submit'), isTrue);
      expect(find.text(o.addressHint), findsOneWidget);
      expect(lan, findsNothing);
      // A keyboard action in the same frame as an edit must recheck the text.
      await tester.enterText(input, 'https://me@synthetic.example.test/x');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(input, findsOneWidget);
      expect(find.text(o.invalidAddress), findsOneWidget);
      expect(sheetActionEnabled(tester, 'computer-address-submit'), isFalse);
      expect(host.client, isNull);
      // Plain HTTP on the local network is allowed with a warning.
      await tester.enterText(input, 'http://192.168.1.2:4222');
      await tester.pump();
      expect(sheetActionEnabled(tester, 'computer-address-submit'), isTrue);
      expect(lan, findsOneWidget);
      expect(find.text(o.lanWarning), findsOneWidget);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(find.text('Confirm'), findsOneWidget);
      expect(host.client, isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(host.client, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('pair form blocks incomplete code and blank phone name', (
    tester,
  ) async {
    final (host, client) = await _pairHost();
    await _mount(tester, host);
    await _openPairing(tester);
    expect(sheetActionEnabled(tester, 'pair-submit'), isFalse);
    await tester.enterText(find.byKey(const ValueKey('pair-code')), '123');
    await tester.pump();
    expect(sheetActionEnabled(tester, 'pair-submit'), isFalse);
    await tester.enterText(find.byKey(const ValueKey('pair-code')), '12345678');
    await tester.enterText(find.byKey(const ValueKey('pair-name')), '  ');
    await tester.pump();
    expect(sheetActionEnabled(tester, 'pair-submit'), isFalse);
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).nameRequired),
      findsOneWidget,
    );
    expect(client.pairs, 0);
    await tester.enterText(
      find.byKey(const ValueKey('pair-name')),
      'Test phone',
    );
    await _pair(tester);
    expect(client.pairs, 1);
    expect(host.access?.status, 'pending');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'pending approval navigates once only for its active foreground flow',
    (tester) async {
      final (host, client) = await _pairHost();
      final router = await _mount(tester, host);
      await _pair(tester);
      client.identity = approvedAccess();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/inbox');
      router.go(ComputersScreen.path);
      await tester.pumpAndSettle();
      await host.refresh();
      await tester.pumpAndSettle();
      expect(
        router.routeInformationProvider.value.uri.path,
        ComputersScreen.path,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'cancelling pending pairing ignores an approval already in flight',
    (tester) async {
      final (host, client) = await _pairHost();
      final router = await _mount(tester, host);
      await _pair(tester);
      final lateApproval = Completer<Access>();
      client.readAccess = () => lateApproval.future;
      client.cancelled = Completer<Access>();
      await tester.pump(const Duration(seconds: 3));
      final cancel = find.byKey(const ValueKey('pair-cancel'));
      await tester.ensureVisible(cancel);
      await tester.tap(cancel);
      await tester.pump();
      lateApproval.complete(approvedAccess());
      await tester.pump();
      client.cancelled!.complete(Access.fromJson({'status': 'unpaired'}));
      await tester.pumpAndSettle();
      expect(host.current, isNull);
      expect(
        router.routeInformationProvider.value.uri.path,
        ComputersScreen.path,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'leaving the pairing page prevents a later approval stealing the route',
    (tester) async {
      final (host, client) = await _pairHost();
      final router = await _mount(tester, host);
      await _pair(tester);
      router.go('/account');
      await tester.pumpAndSettle();
      client.identity = approvedAccess();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/account');
      router.go(ComputersScreen.path);
      await tester.pumpAndSettle();
      expect(
        router.routeInformationProvider.value.uri.path,
        ComputersScreen.path,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'backgrounded flow never auto-navigates on resume after approval',
    (tester) async {
      final (host, client) = await _pairHost();
      final router = await _mount(tester, host);
      await _pair(tester);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      client.identity = approvedAccess();
      await host.refresh();
      await tester.pumpAndSettle();
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(
        router.routeInformationProvider.value.uri.path,
        ComputersScreen.path,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a changed computer cannot complete the previous pairing flow', (
    tester,
  ) async {
    final (host, _) = await _pairHost();
    final router = await _mount(tester, host);
    await _pair(tester);
    await host.connect('https://other.example.test');
    final replacement = host.client! as _PairClient;
    replacement.identity = approvedAccess('other-phone');
    await host.refresh();
    await tester.pumpAndSettle();
    expect(host.current?.address, 'https://other.example.test');
    expect(
      router.routeInformationProvider.value.uri.path,
      ComputersScreen.path,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'explicit connect to an already paired computer opens its conversations',
    (tester) async {
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) => FakeHostClient(connection),
      );
      final router = await _mount(tester, host);
      await tester.tap(find.byKey(const ValueKey('onboarding-manual')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('computer-address')),
        'https://synthetic.example.test',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('computer-address-submit')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/inbox');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('account without computers offers phone pairing', (tester) async {
    final account = _Account()
      ..profile = const AccountProfile(
        id: 'synthetic',
        username: 'tester',
        deviceCount: 0,
        deviceLimit: 5,
        totpEnabled: false,
      );
    await _mount(tester, HostRepository(MemorySecrets()), account: account);
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).noAccountDevices),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('onboarding-scan')), findsOneWidget);
    expect(find.textContaining('on the computer'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  /// Fakes the scanner plugin; [authorized] decides whether the camera starts.
  void mockScanner({required bool authorized}) {
    const method = MethodChannel(
      'dev.steenbakker.mobile_scanner/scanner/method',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      method,
      (call) async => switch (call.method) {
        'state' => authorized ? 1 : 2,
        'request' => false,
        'start' => {
          'textureId': 1,
          'size': {'width': 1080.0, 'height': 1920.0},
          'currentTorchState': -1,
          'numberOfCameras': 1,
          'handlesCropAndRotation': true,
          'naturalDeviceOrientation': 'PORTRAIT_UP',
          'sensorOrientation': 90,
        },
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
  }

  testWidgets('camera denial explains itself and offers the address', (
    tester,
  ) async {
    mockScanner(authorized: false);
    await _mount(tester, HostRepository(MemorySecrets()));
    await tester.tap(find.byKey(const ValueKey('onboarding-scan')));
    await tester.pumpAndSettle();
    final o = lookupAppLocalizations(const Locale('en'));
    expect(find.text(o.cameraUnavailableTitle), findsOneWidget);
    expect(find.text(o.cameraUnavailableHint), findsOneWidget);
    // Without a camera the scanning hints and buttons step aside.
    expect(find.text(o.scanTitle), findsNothing);
    expect(find.byKey(const ValueKey('scanner-actions')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('scanner-enter-address')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('computer-address')), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('computer-address')),
      'https://synthetic.example.test',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('computer-address-submit')));
    await tester.pumpAndSettle();
    expect(find.byType(ScannerScreen), findsNothing);
    expect(find.text('Confirm'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an invalid QR keeps scanning and retains a manual path', (
    tester,
  ) async {
    mockScanner(authorized: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _mount(
      tester,
      HostRepository(MemorySecrets()),
      reduceTransparency: false,
    );
    await tester.tap(find.byKey(const ValueKey('onboarding-scan')));
    await tester.pumpAndSettle();
    final o = lookupAppLocalizations(const Locale('en'));
    expect(find.text(o.cameraUnavailableTitle), findsNothing);
    expect(find.text(o.scanTitle), findsOneWidget);
    final hint = find.byKey(const ValueKey('scanner-hint-capsule'));
    Color? hintFill() =>
        (tester.widget<Container>(hint).decoration as BoxDecoration).color;
    expect(hintFill(), Colors.black.withValues(alpha: .68));
    final whiteBackdrop = Color.alphaBlend(hintFill()!, Colors.white);
    expect(1.05 / (whiteBackdrop.computeLuminance() + .05), greaterThan(7));
    for (final text in [o.scanTitle, o.scanAuto]) {
      expect(tester.widget<Text>(find.text(text)).style?.color, Colors.white);
    }
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(highContrast: true);
    await tester.pumpAndSettle();
    expect(hintFill(), Colors.black);
    final scanner = tester.widget<MobileScanner>(find.byType(MobileScanner));
    scanner.onDetect!(
      BarcodeCapture(barcodes: [const Barcode(rawValue: 'not-a-computer')]),
    );
    await tester.pump();
    expect(find.text(o.invalidQr), findsOneWidget);
    expect(
      tester.widget<Text>(find.text(o.invalidQr)).style?.color,
      Colors.white,
    );
    expect(find.byType(ScannerScreen), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('scanner-manual')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('computer-address')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'catalog separates empty and filter states with working actions',
    (tester) async {
      late _CatalogClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            client = _CatalogClient(connection),
      );
      await host.connect('https://synthetic.example.test');
      await _mount(tester, host, location: '/sessions');
      final o = lookupAppLocalizations(const Locale('en'));
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('catalog-archive')),
          matching: find.text('Archived'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(o.noFilterResults), findsOneWidget);
      // "Show all" opens the tab that has conversations.
      await tester.tap(find.byKey(const ValueKey('catalog-clear-empty')));
      await tester.pumpAndSettle();
      expect(find.text('Synthetic conversation'), findsOneWidget);
      client.empty = true;
      await host.refresh();
      await tester.pumpAndSettle();
      expect(find.text(o.noSessionsTitle), findsOneWidget);
      expect(
        find.byKey(const ValueKey('catalog-empty-refresh')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'history explains initial search and offers wider retry after no hits',
    (tester) async {
      final client = ContentClient();
      final host = contentHost(client);
      HistorySearchQuery? lastQuery;
      client.searchHistory = (query) async {
        lastQuery = query;
        return HistorySearchResult.fromJson({
          'hits': [],
          'status': contentStatus().json,
        });
      };
      await _mount(tester, host, location: '/history');
      final o = lookupAppLocalizations(const Locale('en'));
      expect(find.text(o.historyStart), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('history-query')),
          matching: find.byType(TextField),
        ),
        'synthetic',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text(o.noHistoryResults), findsOneWidget);
      expect(lastQuery?.archived, false);
      await tester.ensureVisible(find.text(o.clearFilters));
      await tester.tap(find.text(o.clearFilters));
      await tester.pumpAndSettle();
      expect(lastQuery?.archived, isNull);
      expect(find.text(o.clearSearch), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
