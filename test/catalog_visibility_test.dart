import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/hosts/onboarding_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

class _CatalogClient extends FakeHostClient {
  _CatalogClient(super.connection, this.sessions);

  final List<JsonMap> sessions;

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': sessions,
    'workspaces': [
      {'id': 'public', 'name': 'Public workspace'},
      {'id': 'internal', 'name': 'Internal workspace'},
    ],
  });
}

JsonMap _session(
  String title, {
  String? origin,
  String workspace = 'public',
  String agent = 'codex',
  bool archived = false,
  bool pending = false,
}) => {
  'id': title,
  'title': title,
  'workspace_id': workspace,
  'agent': agent,
  'availability': 'readable',
  'origin': ?origin,
  'archived': archived,
  'pendingInteraction': pending,
};

Future<void> _mount(WidgetTester tester, List<JsonMap> sessions) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final host = HostRepository(
    MemorySecrets(),
    clientFactory: (connection, _, _) => _CatalogClient(connection, sessions),
  );
  await host.connect('https://synthetic.example.test');
  final router = GoRouter(
    initialLocation: '/sessions',
    routes: [
      GoRoute(
        path: '/sessions',
        builder: (_, _) => const Scaffold(body: CatalogScreen()),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [hostProvider.overrideWith((_) => host)],
      child: MaterialApp.router(
        routerConfig: router,
        theme: ThemeData.light(),
        locale: const Locale('en'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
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
}

Future<void> _search(WidgetTester tester, String query) async {
  await tester.tap(find.byKey(const ValueKey('catalog-search')));
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(const ValueKey('catalog-query')), query);
  await tester.pumpAndSettle();
}

void main() {
  final onboarding = OnboardingStrings(const Locale('en'));

  testWidgets('internal sessions do not create rows, groups or agent filters', (
    tester,
  ) async {
    await _mount(tester, [
      _session('Public Codex conversation', origin: 'interactive'),
      _session('Public Claude conversation', agent: 'claude-code'),
      _session(
        'Internal auxiliary conversation',
        origin: 'auxiliary',
        workspace: 'internal',
        agent: 'auxiliary-only-agent',
      ),
      _session(
        'Internal execution conversation',
        origin: 'execution',
        workspace: 'internal',
        agent: 'execution-only-agent',
      ),
    ]);
    expect(find.text('Public Codex conversation'), findsOneWidget);
    expect(find.text('Public Claude conversation'), findsOneWidget);
    expect(find.text('Public workspace'), findsOneWidget);
    expect(find.text('Internal auxiliary conversation'), findsNothing);
    expect(find.text('Internal execution conversation'), findsNothing);
    expect(find.text('Internal workspace'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('catalog-filters')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ChoiceChip, 'codex'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'claude-code'), findsOneWidget);
    expect(
      find.widgetWithText(ChoiceChip, 'auxiliary-only-agent'),
      findsNothing,
    );
    expect(
      find.widgetWithText(ChoiceChip, 'execution-only-agent'),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'All, archived, pending and search cannot expose internal sessions',
    (tester) async {
      await _mount(tester, [
        _session('Public conversation'),
        _session('Public archived conversation', archived: true, pending: true),
        _session(
          'Internal auxiliary conversation',
          origin: 'auxiliary',
          workspace: 'internal',
          archived: true,
          pending: true,
        ),
        _session(
          'Internal execution conversation',
          origin: 'execution',
          workspace: 'internal',
          pending: true,
        ),
      ]);
      await tester.tap(find.byKey(const ValueKey('catalog-filters')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Archived'));
      await tester.pumpAndSettle();
      expect(find.text('Public archived conversation'), findsOneWidget);
      expect(find.text('Internal auxiliary conversation'), findsNothing);
      expect(find.text('Internal workspace'), findsNothing);

      await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FilterChip));
      await tester.pumpAndSettle();
      expect(find.text('Public archived conversation'), findsOneWidget);
      expect(find.text('Internal auxiliary conversation'), findsNothing);
      expect(find.text('Internal execution conversation'), findsNothing);
      await tester.tap(find.byType(FilterChip));
      await tester.pumpAndSettle();

      await _search(tester, 'Internal');
      expect(find.text(onboarding('noSearchResults')), findsOneWidget);
      expect(find.text('Internal auxiliary conversation'), findsNothing);
      expect(find.text('Internal execution conversation'), findsNothing);
      expect(find.text('Internal workspace'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('catalog-clear-empty')));
      await tester.pumpAndSettle();
      expect(find.text('Public conversation'), findsOneWidget);
      expect(find.text('Public archived conversation'), findsOneWidget);
      expect(find.text('Internal auxiliary conversation'), findsNothing);
      expect(find.text('Internal execution conversation'), findsNothing);
    },
  );

  testWidgets('an internal-only catalog uses first-session empty state', (
    tester,
  ) async {
    await _mount(tester, [
      _session(
        'Internal auxiliary conversation',
        origin: 'auxiliary',
        workspace: 'internal',
        agent: 'auxiliary-only-agent',
      ),
      _session(
        'Internal execution conversation',
        origin: 'execution',
        workspace: 'internal',
        agent: 'execution-only-agent',
        archived: true,
      ),
    ]);
    expect(find.text(onboarding('noSessions')), findsOneWidget);
    expect(find.byKey(const ValueKey('catalog-empty-create')), findsOneWidget);
    expect(find.byKey(const ValueKey('catalog-clear-empty')), findsNothing);
    expect(find.text('Internal workspace'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('catalog-filters')));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(ChoiceChip, 'auxiliary-only-agent'),
      findsNothing,
    );
    expect(
      find.widgetWithText(ChoiceChip, 'execution-only-agent'),
      findsNothing,
    );
    await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
    await tester.pumpAndSettle();
    await _search(tester, 'Internal');
    expect(find.text(onboarding('noSessions')), findsOneWidget);
    expect(find.text(onboarding('noSearchResults')), findsNothing);
    expect(find.byKey(const ValueKey('catalog-clear-empty')), findsNothing);
    expect(find.text('Internal auxiliary conversation'), findsNothing);
    expect(find.text('Internal execution conversation'), findsNothing);
  });

  testWidgets('ordinary, missing, unknown and fork origins remain visible', (
    tester,
  ) async {
    await _mount(tester, [
      _session('Interactive conversation', origin: 'interactive'),
      _session('Unknown conversation', origin: 'unknown'),
      _session('Future-origin conversation', origin: 'future-origin'),
      _session('Legacy conversation'),
      {
        ..._session('Forked conversation', origin: 'interactive'),
        'forked_from_session_id': 'synthetic-parent',
        'spawned_by_session_id': 'synthetic-parent',
        'sidechain': true,
      },
    ]);
    for (final title in [
      'Interactive conversation',
      'Unknown conversation',
      'Future-origin conversation',
      'Legacy conversation',
      'Forked conversation',
    ]) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text(onboarding('noSessions')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
