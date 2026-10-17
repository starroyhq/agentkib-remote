import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/computer_switcher_sheet.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/search/search_screen.dart';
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
  bool stale = true, authorizationRequired = false;
  ConnectionRouteState route = ConnectionRouteState.public;
  int connectionAttempts = 0;

  @override
  bool get hasCatalogSnapshot => catalog != null && !authorizationRequired;
  @override
  bool get catalogIsStale => stale;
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

Future<GoRouter> _mount(
  WidgetTester tester,
  _CatalogUiHost host, {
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
    expect(find.byKey(const ValueKey('catalog-create')), findsNothing);
    expect(find.byKey(const ValueKey('catalog-verify')), findsNothing);
    expect(
      tester
          .widget<WorkspaceGroupHeader>(find.byType(WorkspaceGroupHeader))
          .onFiles,
      isNull,
    );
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
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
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
    expect(find.byKey(const ValueKey('computer-switcher')), findsOneWidget);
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
        find.byKey(const ValueKey('search-full-text-unavailable')),
        findsOneWidget,
      );
      expect(host.uiClient.historyReads, 0);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'route recovery never reports a previously approved computer online',
    () {
      final host = _CatalogUiHost()
        ..stale = false
        ..access = approvedAccess()
        ..route = ConnectionRouteState.recovering;
      expect(computerConnection(host), ComputerConnection.connecting);
      host.dispose();
    },
  );
}
