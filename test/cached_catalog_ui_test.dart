import 'package:agentkib_remote/ui/chrome.dart';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/computer_switcher_sheet.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_controller.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/search/search_screen.dart';
import 'package:agentkib_remote/ui/activity_indicator.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/computer_switcher.dart';
import 'package:agentkib_remote/ui/session_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

class _CatalogUiClient extends FakeHostClient {
  _CatalogUiClient() : super(HostRepository.connection('https://cache.test'));

  int historyReads = 0;

  @override
  Future<HistorySearchStatus> historyStatus() async {
    historyReads++;
    return HistorySearchStatus.fromJson({'enabled': true});
  }
}

class _CatalogUiHost extends HostRepository {
  _CatalogUiHost({bool snapshot = true, bool selected = true})
    : super(MemorySecrets()) {
    if (selected) {
      current = const SavedHost(address: 'https://cache.test', name: 'Studio');
    }
    client = uiClient;
    if (snapshot) {
      catalog = ConversationCatalog.fromJson({
        'sessions': [
          {
            ...testSession().json,
            'title': 'Cached conversation',
            'pendingInteraction': true,
          },
        ],
        'workspaces': [
          {'id': 'workspace-test', 'name': 'Cached workspace'},
        ],
      });
    }
    catalogFetchedAt = DateTime.utc(2026, 10, 15, 12);
    error = const ApiException('network_unknown');
  }

  final uiClient = _CatalogUiClient();
  bool stale = true, cached = false, authorizationRequired = false;
  ConnectionRouteState route = ConnectionRouteState.public;
  int connectionAttempts = 0;

  @override
  bool get hasCatalogSnapshot => catalog != null && !authorizationRequired;
  @override
  bool get catalogIsStale => stale;
  @override
  bool get catalogIsCached => cached;
  @override
  bool get requiresAuthorization => authorizationRequired;
  @override
  ConnectionRouteState get routeState => route;

  @override
  Future<void> ensureConnected() async {
    connectionAttempts++;
    throw const ApiException('network_unknown');
  }
}

class _CatalogReadClient extends FakeHostClient {
  _CatalogReadClient(super.connection);

  bool failRead = false, empty = false;
  ApiException failure = const ApiException('request_failed', statusCode: 503);
  int catalogReads = 0;

  @override
  Future<ConversationCatalog> catalog() async {
    ++catalogReads;
    if (failRead) {
      throw failure;
    }
    return empty
        ? ConversationCatalog.fromJson({'sessions': []})
        : super.catalog();
  }
}

Future<GoRouter> _mount(
  WidgetTester tester,
  HostRepository host, {
  String page = '/sessions',
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(
    initialLocation: page,
    routes: [
      GoRoute(
        path: '/sessions',
        builder: (_, _) => const Scaffold(body: CatalogScreen()),
      ),
      GoRoute(
        path: '/inbox',
        builder: (_, _) => const Scaffold(body: InboxScreen()),
      ),
      GoRoute(path: '/search', builder: (_, _) => const SearchScreen()),
      GoRoute(
        path: '/conversation/:id',
        builder: (_, state) =>
            Scaffold(body: Text('Opened ${state.pathParameters['id']}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secretStoreProvider.overrideWithValue(MemorySecrets()),
        hostProvider.overrideWith((_) => host),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        theme: ThemeData.light(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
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
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  return router;
}

void main() {
  testWidgets('pending receipts alone take no space on Home or in Sessions', (
    tester,
  ) async {
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => _CatalogReadClient(connection)
        ..empty = true
        ..pending = const [PendingControl(requestId: 'send-1', kind: 'send')],
    );
    await host.connect('https://cache.test');
    final router = await _mount(tester, host, page: '/inbox');
    final inbox = ProviderScope.containerOf(
      tester.element(find.byType(InboxScreen)),
    ).read(inboxProvider);
    expect(host.pending, hasLength(1));
    expect(inbox.count, 0);
    expect(inbox.hasItems, isFalse);
    expect(find.text('Needs you'), findsNothing);
    expect(find.text('Outcome unconfirmed'), findsNothing);

    router.go('/sessions');
    await tester.pumpAndSettle();
    expect(find.text('No conversations on this computer yet'), findsOneWidget);
    expect(find.text('Outcome unconfirmed'), findsNothing);
    expect(find.byKey(const ValueKey('catalog-verify')), findsNothing);
  });

  testWidgets(
    'failed first catalog read shows retry and only success is empty',
    (tester) async {
      late final _CatalogReadClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            client = _CatalogReadClient(connection)
              ..empty = true
              ..failRead = true,
      );
      await expectLater(
        host.connect('https://cache.test'),
        throwsA(isA<ApiException>()),
      );
      await _mount(tester, host);
      expect(find.text('Catalog not updated'), findsOneWidget);
      expect(find.byKey(const ValueKey('catalog-cached')), findsNothing);
      expect(find.text('No conversations on this computer yet'), findsNothing);
      expect(host.catalogFetchedAt, isNull);

      client.failRead = false;
      await tester.tap(find.byKey(const ValueKey('error-refresh')));
      await tester.pumpAndSettle();
      expect(client.catalogReads, 2);
      expect(find.text('Catalog not updated'), findsNothing);
      expect(
        find.text('No conversations on this computer yet'),
        findsOneWidget,
      );
      expect(host.catalogFetchedAt, isNotNull);
    },
  );

  testWidgets('an oversized first directory offers Retry and is not empty', (
    tester,
  ) async {
    late final _CatalogReadClient client;
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) =>
          client = _CatalogReadClient(connection)
            ..failRead = true
            ..failure = const ApiException(
              'response_too_large',
              statusCode: 413,
            ),
    );
    await expectLater(
      host.connect('https://cache.test'),
      throwsA(isA<ApiException>()),
    );
    await _mount(tester, host);
    const message = 'Conversation list exceeds the read limit';
    expect(find.text(message), findsOneWidget);
    expect(find.text('No conversations on this computer yet'), findsNothing);

    client.failRead = false;
    await tester.tap(find.byKey(const ValueKey('error-refresh')));
    await tester.pumpAndSettle();
    expect(find.text('Synthetic conversation'), findsOneWidget);
    expect(find.text(message), findsNothing);
    expect(client.catalogReads, 2);
  });

  testWidgets('failed catalog refresh keeps rows and their actual read time', (
    tester,
  ) async {
    late final _CatalogReadClient client;
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) =>
          client = _CatalogReadClient(connection),
    );
    await host.connect('https://cache.test');
    final fetchedAt = host.catalogFetchedAt;
    await _mount(tester, host);
    expect(find.text('Synthetic conversation'), findsOneWidget);

    client.failRead = true;
    await expectLater(
      host.refresh(background: true),
      throwsA(isA<ApiException>()),
    );
    await tester.pump();
    expect(find.text('Synthetic conversation'), findsOneWidget);
    expect(find.text('Catalog not updated'), findsOneWidget);
    expect(find.byKey(const ValueKey('catalog-cached')), findsNothing);
    expect(host.catalogFetchedAt, fetchedAt);
  });

  testWidgets('cached catalog remains browsable after a failed refresh', (
    tester,
  ) async {
    final host = _CatalogUiHost();
    await _mount(tester, host);
    expect(find.text('Cached conversation'), findsOneWidget);
    expect(find.text('Studio'), findsOneWidget);
    expect(find.byKey(const ValueKey('catalog-cached')), findsOneWidget);
    expect(find.byType(ErrorNotice), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(host.connectionAttempts, 1);
    expect(find.text('Cached conversation'), findsOneWidget);
    expect(find.byType(ErrorNotice), findsNothing);
    expect(find.byType(SnackBar), findsNothing);

    await tester.tap(find.byKey(const ValueKey('session:session-test')));
    await tester.pumpAndSettle();
    expect(find.text('Opened session-test'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cached permissions and pending flags do not enable controls', (
    tester,
  ) async {
    final host = _CatalogUiHost()
      ..access = Access.fromJson({
        ...approvedAccess().json,
        'historySearch': true,
      });
    await _mount(tester, host);
    final create = tester
        .widget<AppLargeTitle>(find.byType(AppLargeTitle))
        .actions
        .singleWhere((action) => action.id == 'catalog-create');
    expect(create.onPressed, isNull);
    expect(find.byKey(const ValueKey('catalog-verify')), findsNothing);
    expect(
      tester
          .widget<SessionRow>(
            find.byKey(const ValueKey('session:session-test')),
          )
          .status,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'selected unreachable inbox offers retry without pairing or all clear',
    (tester) async {
      final host = _CatalogUiHost(snapshot: false);
      await _mount(tester, host, page: '/inbox');
      expect(find.byKey(const ValueKey('computer-switcher')), findsOneWidget);
      expect(
        find.text('This computer is currently unreachable'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('onboarding-scan')), findsNothing);
      expect(find.text('Needs pairing'), findsNothing);
      expect(find.text('All caught up'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('computer-retry')));
      await tester.pumpAndSettle();
      expect(host.connectionAttempts, 1);
      expect(
        find.text('This computer is currently unreachable'),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('restoring selection does not flash first-computer onboarding', (
    tester,
  ) async {
    final host = _CatalogUiHost(snapshot: false, selected: false)
      ..restoringSelection = true;
    await _mount(tester, host, page: '/inbox', settle: false);
    expect(find.byKey(const ValueKey('onboarding-scan')), findsNothing);
    expect(find.text('All caught up'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(DelayedSpinner), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AppActivityIndicator), findsOneWidget);
  });

  testWidgets('explicit authorization failure hides cached conversations', (
    tester,
  ) async {
    final host = _CatalogUiHost()
      ..authorizationRequired = true
      ..access = Access.fromJson({'status': 'unpaired'});
    await _mount(tester, host);
    expect(find.text('Cached conversation'), findsNothing);
    expect(find.byKey(const ValueKey('pair-open')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('catalog-computer-subtitle')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'cached title search stays available while full text is disabled',
    (tester) async {
      final host = _CatalogUiHost()
        ..access = Access.fromJson({
          ...approvedAccess().json,
          'historySearch': true,
        });
      await _mount(tester, host, page: '/search');
      await tester.enterText(
        find.byKey(const ValueKey('search-query')),
        'Cached',
      );
      await tester.pumpAndSettle();
      expect(find.text('Cached conversation'), findsOneWidget);
      await tester.tap(find.text('Full text'));
      await tester.pumpAndSettle();
      expect(find.text('Cached conversation'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('search-full-text-disabled')),
        findsOneWidget,
      );
      expect(host.uiClient.historyReads, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an approved cached directory shows the inbox and rows while the fresh '
    'read loads',
    (tester) async {
      final host = _CatalogUiHost()
        ..stale = false
        ..cached = true
        ..error = null
        ..busy = true
        ..access = approvedAccess();
      final router = await _mount(tester, host, page: '/inbox', settle: false);
      // 胶囊显示在线；收件箱不再显示连接中的电脑卡片，也不在新目录前说一切就绪。
      expect(find.text('· Online'), findsOneWidget);
      expect(find.text('Connecting to Studio'), findsNothing);
      expect(find.byKey(const ValueKey('computer-retry')), findsNothing);
      expect(find.text('All caught up'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      // DelayedSpinner waits 300ms before showing the adaptive spinner.
      expect(find.byType(AppActivityIndicator), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(AppActivityIndicator), findsOneWidget);

      router.go('/sessions');
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(InboxScreen), findsNothing);
      expect(find.text('Studio'), findsOneWidget);
      expect(find.text('Cached conversation'), findsOneWidget);
      expect(find.byKey(const ValueKey('catalog-cached')), findsOneWidget);
      // 缓存行的等待标记要等新读到的目录。
      expect(
        tester
            .widget<SessionRow>(
              find.byKey(const ValueKey('session:session-test')),
            )
            .status,
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('a refresh behind usable rows stays online; recovery and unconfirmed '
      'rows read as connecting', () {
    final host = _CatalogUiHost()
      ..stale = false
      ..access = approvedAccess()
      ..busy = true;
    // 目录可用（新读到的或已批准的缓存）时，后台刷新不显示正在连接。
    expect(computerConnection(host), ComputerConnection.online);
    host.cached = true;
    expect(computerConnection(host), ComputerConnection.online);
    // 还没为这次连接确认的行背后读取，仍是正在连接。
    host
      ..cached = false
      ..stale = true;
    expect(computerConnection(host), ComputerConnection.connecting);
    // Route recovery never reports a previously approved computer online.
    host
      ..stale = false
      ..busy = false
      ..route = ConnectionRouteState.recovering;
    expect(computerConnection(host), ComputerConnection.connecting);
    host.dispose();
  });
}
