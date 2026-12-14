import 'dart:math' as math;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_header.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/diagnostics_screen.dart';
import 'package:agentkib_remote/files/artifact_preview_screen.dart';
import 'package:agentkib_remote/files/diff.dart';
import 'package:agentkib_remote/files/diff_view.dart';
import 'package:agentkib_remote/files/files_controller.dart';
import 'package:agentkib_remote/history/history_record_screen.dart';
import 'package:agentkib_remote/history/history_search_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/search/search_screen.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/chrome.dart';
import 'package:agentkib_remote/ui/file_rows.dart';
import 'package:agentkib_remote/ui/inspector_header.dart';
import 'package:agentkib_remote/ui/preview_parts.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'files_test_support.dart';
import 'support/fakes.dart';

Widget _app(
  Widget home, {
  Brightness brightness = Brightness.dark,
  bool reduceTransparency = false,
  bool highContrast = false,
  double textScale = 1,
  TargetPlatform? platform,
  EdgeInsets padding = const EdgeInsets.only(top: 59, bottom: 34),
}) => MaterialApp(
  theme: platform == null
      ? buildAppTheme(brightness)
      : buildAppTheme(brightness).copyWith(platform: platform),
  locale: const Locale('en'),
  supportedLocales: const [
    Locale('en'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    Locale('ja'),
  ],
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      padding: padding,
      viewPadding: padding,
      highContrast: highContrast,
      textScaler: TextScaler.linear(textScale),
    ),
    child: LiquidGlassTheme(
      data: LiquidGlassThemeData(reduceTransparency: reduceTransparency),
      child: child!,
    ),
  ),
  home: home,
);

void _setPhoneViewport(
  WidgetTester tester, {
  Size size = const Size(390, 844),
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

class _ResourceClient extends FakeHostClient {
  _ResourceClient(super.connection, {required this.count});

  final int count;

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      'resources': {'available': true},
    },
  });

  @override
  Future<SessionResources> sessionResources(
    String sessionId, {
    String agent = 'codex',
    String? directoryId,
  }) async => SessionResources.fromJson({
    'sessionId': sessionId,
    'resources': [
      for (var i = 0; i < count; i++)
        {'id': 'r$i', 'name': 'File $i', 'available': true},
    ],
  });
}

class _SearchCatalogClient extends FakeHostClient {
  _SearchCatalogClient(super.connection, this.count);
  final int count;

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'workspaces': [
      {'id': 'workspace-a', 'name': 'Workspace'},
    ],
    'sessions': [
      for (var i = 0; i < count; i++)
        {
          'id': 'session-$i',
          'agent': 'codex',
          'workspaceId': 'workspace-a',
          'title': 'Session $i',
          'availability': 'readable',
        },
    ],
  });
}

RenderEditable _findRenderEditable(RenderObject root) {
  RenderEditable? found;
  void visit(RenderObject node) {
    if (found != null) return;
    if (node is RenderEditable) {
      found = node;
      return;
    }
    node.visitChildren(visit);
  }

  visit(root);
  return found!;
}

Future<void> _scrollToBottom(WidgetTester tester, Finder scrollableFinder) async {
  for (var i = 0; i < 6; i++) {
    final state = tester.state<ScrollableState>(scrollableFinder);
    if (state.position.extentAfter <= 0.5) break;
    state.position.jumpTo(state.position.maxScrollExtent);
    await tester.pumpAndSettle();
  }
  final finalState = tester.state<ScrollableState>(scrollableFinder);
  expect(finalState.position.extentAfter, closeTo(0, 0.5));
}

void main() {
  testWidgets(
    'ConversationHeaderBackdrop uses continuous progressive fade without solid band in glass mode, and opaque band only when reduced transparency or high contrast',
    (tester) async {
      _setPhoneViewport(tester);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      Widget harness({
        bool reduceTransparency = false,
        bool highContrast = false,
      }) => _app(
        Scaffold(
          body: Stack(
            children: [
              ListView(
                controller: scroll,
                children: const [SizedBox(height: 1600)],
              ),
              ConversationHeaderBackdrop(scroll: scroll, headerBottom: 112),
            ],
          ),
        ),
        reduceTransparency: reduceTransparency,
        highContrast: highContrast,
      );

      await tester.pumpWidget(harness());
      scroll.jumpTo(120);
      await tester.pumpAndSettle();

      // Normal glass mode must NOT render a solid opaque ColoredBox band above
      // the fade.
      expect(
        find.byKey(const ValueKey('conversation-header-opaque-band')),
        findsNothing,
      );
      final backdrop = find.byKey(const ValueKey('conversation-header-backdrop'));
      expect(backdrop, findsOneWidget);
      final box = tester.widget<DecoratedBox>(backdrop);
      final gradient = (box.decoration as BoxDecoration).gradient! as LinearGradient;
      expect(gradient.colors.first.a, 1);
      expect(gradient.colors.last.a, 0);
      // Must begin fading before reaching headerBottom (no flat opaque shelf).
      for (var i = 1; i < gradient.colors.length - 1; i++) {
        expect(gradient.colors[i].a, lessThan(1));
      }
      final rect = tester.getRect(backdrop);
      expect(rect.top, 0);
      expect(rect.bottom, greaterThan(112));

      // At rest at top, backdrop hides cleanly.
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(backdrop, findsNothing);

      // Reduced transparency and high contrast restore solid band + hairline.
      scroll.jumpTo(120);
      for (final mode in [(true, false), (false, true)]) {
        await tester.pumpWidget(
          harness(reduceTransparency: mode.$1, highContrast: mode.$2),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('conversation-header-opaque-band')),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets(
    'ArtifactPreviewScreen floats FileActionBar over scrollable markdown and code with progressive edges and full bottom clearance',
    (tester) async {
      _setPhoneViewport(tester);
      final client = ContentClient();
      final lines = [for (var i = 1; i <= 50; i++) 'Paragraph line $i\n'];
      final md = '# Title\n\n${lines.join('\n')}\nFINAL_SENTINEL_LINE';
      client.readText = () async => md;
      final host = contentHost(client);
      addTearDown(host.dispose);

      final mdEntry = ArtifactEntry.fromJson({
        'id': 'md-1',
        'name': 'AGENTS.md',
        'kind': 'file',
        'mime': 'text/markdown',
        'size': md.length,
        'revision': 'rev-1',
        'previewKind': 'text',
      });

      await tester.pumpWidget(
        _app(
          ArtifactPreviewScreen(
            host: host,
            workspaceId: 'workspace-a',
            entry: mdEntry,
            detail: 'agentkib',
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.extendBodyBehindAppBar, isTrue);

      final markdownRect = tester.getRect(find.byType(Markdown));
      final barRect = tester.getRect(find.byType(FileActionBar));
      // Scrollable body extends from top edge (0) all the way behind FileActionBar.
      expect(markdownRect.top, 0);
      expect(markdownRect.bottom, greaterThanOrEqualTo(barRect.bottom - 1));

      final edge = tester.widget<AppScrollEdgeEffect>(
        find.byType(AppScrollEdgeEffect),
      );
      expect(edge.top, greaterThan(0));
      expect(edge.bottom, greaterThan(0));

      // Scrolling to bottom clears the final sentinel line above FileActionBar.
      final scrollable = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(Markdown),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await tester.pumpAndSettle();
      final finalLineRect = tester.getRect(
        find.textContaining('FINAL_SENTINEL_LINE'),
      );
      expect(finalLineRect.bottom, lessThanOrEqualTo(barRect.top + 1));

      // Code preview also floats FileActionBar with scroll edge effect.
      final codeText = [
        for (var i = 1; i <= 60; i++) 'final line$i = $i;',
      ].join('\n');
      client.readText = () async => codeText;
      final codeEntry = ArtifactEntry.fromJson({
        'id': 'code-1',
        'name': 'sample.dart',
        'kind': 'file',
        'mime': 'text/plain',
        'size': codeText.length,
        'revision': 'rev-2',
        'previewKind': 'text',
      });
      await tester.pumpWidget(
        _app(
          ArtifactPreviewScreen(
            host: host,
            workspaceId: 'workspace-a',
            entry: codeEntry,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final codeScrollFinder = find.ancestor(
        of: find.byType(CodeView),
        matching: find.byType(SingleChildScrollView),
      ).last;
      final codeScrollRect = tester.getRect(codeScrollFinder);
      final codeBarRect = tester.getRect(find.byType(FileActionBar));
      expect(codeScrollRect.top, 0);
      expect(codeScrollRect.bottom, greaterThanOrEqualTo(codeBarRect.bottom - 1));
      expect(find.byType(LiquidGlassScrollEdgeEffect), findsOneWidget);

      // Inside InspectorHeaderScope, top bar stays non-extended while bottom still floats.
      await tester.pumpWidget(
        _app(
          InspectorHeaderScope(
            buildHeader: (_, {title, actions, required showBack}) =>
                const PreferredSize(
                  preferredSize: Size.fromHeight(48),
                  child: SizedBox(height: 48),
                ),
            child: ArtifactPreviewScreen(
              host: host,
              workspaceId: 'workspace-a',
              entry: codeEntry,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final inspectorScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(inspectorScaffold.extendBodyBehindAppBar, isFalse);
      final inspectorEdge = tester.widget<AppScrollEdgeEffect>(
        find.byType(AppScrollEdgeEffect),
      );
      expect(inspectorEdge.top, 0);
      expect(inspectorEdge.bottom, greaterThan(0));
    },
  );

  testWidgets(
    'DiffScreen floats AppBottomBar over DiffBody with progressive bottom edge in wrapped and unwrapped modes',
    (tester) async {
      _setPhoneViewport(tester);
      final client = ContentClient();
      final host = contentHost(client);
      addTearDown(host.dispose);
      final model = FilesController(host, workspaceId: 'workspace-a');

      final diffLines = [
        'diff --git a/lib/long.dart b/lib/long.dart',
        'index 1111111..2222222 100644',
        '--- a/lib/long.dart',
        '+++ b/lib/long.dart',
        '@@ -1,50 +1,50 @@',
        for (var i = 1; i <= 50; i++) '+final item$i = "value_$i";',
      ].join('\n');
      final files = parseUnifiedDiff(diffLines);

      await tester.pumpWidget(
        _app(
          DiffScreen(
            model: model,
            files: files,
            index: 0,
            source: 'Working tree',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default unwrapped mode
      final listRect = tester.getRect(find.byKey(const ValueKey('diff-lines')));
      final bottomBarRect = tester.getRect(find.byType(AppBottomBar));
      expect(listRect.bottom, greaterThanOrEqualTo(bottomBarRect.bottom - 1));
      final edge = tester.widget<LiquidGlassScrollEdgeEffect>(
        find.byType(LiquidGlassScrollEdgeEffect),
      );
      expect(edge.bottom, greaterThan(0));

      // Toggle wrap mode and verify vertical scroll edge stays directly attached.
      await tester.tap(find.byIcon(Icons.wrap_text));
      await tester.pumpAndSettle();
      final wrappedListRect = tester.getRect(
        find.byKey(const ValueKey('diff-lines')),
      );
      final wrappedBarRect = tester.getRect(find.byType(AppBottomBar));
      expect(
        wrappedListRect.bottom,
        greaterThanOrEqualTo(wrappedBarRect.bottom - 1),
      );
      final wrappedEdge = tester.widget<LiquidGlassScrollEdgeEffect>(
        find.byType(LiquidGlassScrollEdgeEffect),
      );
      expect(wrappedEdge.bottom, greaterThan(0));

      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    },
  );

  testWidgets(
    'HistoryRecordScreen floats toolbar over scrolling record with progressive bottom edge',
    (tester) async {
      _setPhoneViewport(tester);
      final client = ContentClient();
      final longText = [
        for (var i = 1; i <= 60; i++) 'History record paragraph $i.',
      ].join('\n\n');
      client.searchHistory = (_) async => HistorySearchResult.fromJson({
        'hits': [contentHit().json],
        'status': contentStatus().json,
      });
      client.locateHistory = (_) async => contentRecord(longText);
      final host = contentHost(client);
      addTearDown(host.dispose);

      await tester.pumpWidget(
        _app(HistorySearchScreen(host: host, selectReference: true)),
      );
      await tester.pumpAndSettle();
      final field = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.textInputAction == TextInputAction.search,
      );
      await tester.enterText(field, 'Hello');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('search-hit:0')));
      await tester.pumpAndSettle();

      expect(find.byType(HistoryRecordScreen), findsOneWidget);
      final listRect = tester.getRect(
        find
            .descendant(
              of: find.byType(HistoryRecordScreen),
              matching: find.byType(ListView),
            )
            .first,
      );
      final bottomBarRect = tester.getRect(find.byType(AppBottomBar));
      expect(listRect.bottom, greaterThanOrEqualTo(bottomBarRect.bottom - 1));
      final edge = tester.widget<LiquidGlassScrollEdgeEffect>(
        find.descendant(
          of: find.byType(HistoryRecordScreen),
          matching: find.byType(LiquidGlassScrollEdgeEffect),
        ),
      );
      expect(edge.bottom, greaterThan(0));
      // Selection note floats inside a compact glass capsule.
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('record-selection')),
          matching: find.byType(LiquidGlassSurface),
        ),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'DiagnosticsScreen extends behind floating top and bottom glass controls with scroll edge effects',
    (tester) async {
      _setPhoneViewport(tester);
      SharedPreferences.setMockInitialValues({});
      final log = AppDiagnostics();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            diagnosticsProvider.overrideWithValue(log),
            diagnosticPushStatusProvider.overrideWithValue((
              registered: false,
              startToken: false,
              liveActivities: false,
            )),
            diagnosticPushExportProvider.overrideWithValue(() async => null),
            diagnosticHostRatesProvider.overrideWithValue(() async => const []),
          ],
          child: _app(const DiagnosticsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.extendBody, isTrue);
      expect(scaffold.extendBodyBehindAppBar, isTrue);
      final edge = tester.widget<AppScrollEdgeEffect>(
        find.byType(AppScrollEdgeEffect),
      );
      expect(edge.top, greaterThan(0));
      expect(edge.bottom, greaterThan(0));

      // Opening JSON preview also extends behind top navigation bar.
      await tester.tap(find.byKey(const Key('diagnostics-preview')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('diagnostics-json')), findsOneWidget);
      final jsonScaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      expect(jsonScaffold.extendBodyBehindAppBar, isTrue);
      final jsonEdge = tester.widget<AppScrollEdgeEffect>(
        find.byType(AppScrollEdgeEffect).last,
      );
      expect(jsonEdge.top, greaterThan(0));
    },
  );

  testWidgets(
    'ResourcePicker extends behind floating navigation bar and SelectionBar with scroll edge effects',
    (tester) async {
      _setPhoneViewport(tester);
      final secrets = MemorySecrets();
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) => FakeHostClient(connection),
      );
      await host.connect('https://resources.example.test');
      final controller = ConversationController(host, testSession());
      addTearDown(controller.dispose);

      await tester.pumpWidget(_app(ResourcePicker(controller: controller)));
      await tester.pumpAndSettle();

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.extendBody, isTrue);
      expect(scaffold.extendBodyBehindAppBar, isTrue);
      expect(find.byType(SelectionBar), findsOneWidget);
      final edge = tester.widget<AppScrollEdgeEffect>(
        find.byType(AppScrollEdgeEffect),
      );
      expect(edge.top, greaterThan(0));
      expect(edge.bottom, greaterThan(0));
    },
  );

  testWidgets(
    'SearchScreen floats search dock over results list with progressive bottom edge and full bottom clearance at large text',
    (tester) async {
      _setPhoneViewport(tester, size: const Size(360, 800));
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            _SearchCatalogClient(connection, 25),
      );
      addTearDown(host.dispose);
      await host.connect('https://search.example.test');

      await tester.pumpWidget(
        _app(SearchView(host: host, fullTextOnly: false), textScale: 2.5),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('search-query')),
        'Session',
      );
      await tester.pumpAndSettle();

      final dockFinder = find.ancestor(
        of: find.byKey(const ValueKey('search-query')),
        matching: find.byType(SafeArea),
      );
      final dockRect = tester.getRect(dockFinder.first);
      final listFinder = find.byType(ListView);
      expect(listFinder, findsOneWidget);
      final listRect = tester.getRect(listFinder);
      expect(listRect.bottom, greaterThanOrEqualTo(dockRect.bottom - 1));
      final edge = tester.widget<LiquidGlassScrollEdgeEffect>(
        find.byType(LiquidGlassScrollEdgeEffect),
      );
      expect(edge.bottom, greaterThan(0));

      await _scrollToBottom(
        tester,
        find
            .descendant(of: listFinder, matching: find.byType(Scrollable))
            .first,
      );
      final lastRowRect = tester.getRect(find.text('Session 24'));
      expect(lastRowRect.bottom, lessThanOrEqualTo(dockRect.top + 1));
    },
  );

  testWidgets(
    'ResourcePicker keeps last item clear of SelectionBar and hittable without triggering Add across 1x..3x text scales',
    (tester) async {
      _setPhoneViewport(tester, size: const Size(360, 800));

      for (final scale in [1.0, 1.5, 2.0, 2.5, 3.0]) {
        late _ResourceClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              client = _ResourceClient(connection, count: 26),
        );
        await host.connect('https://resources.example.test');
        final controller = ConversationController(host, testSession());
        await controller.initialize();
        client.ready();

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          _app(
            Navigator(
              key: navKey,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('Root')),
              ),
            ),
            textScale: scale,
          ),
        );
        await tester.pumpAndSettle();
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => ResourcePicker(controller: controller),
          ),
        );
        await tester.pumpAndSettle();

        // Selecting File 0 expands SelectionBar with a detail line.
        await tester.tap(find.byKey(const ValueKey('resource-r0')));
        await tester.pumpAndSettle();

        final listFinder = find.descendant(
          of: find.byType(ResourcePicker),
          matching: find.byType(ListView),
        );
        await _scrollToBottom(
          tester,
          find
              .descendant(of: listFinder, matching: find.byType(Scrollable))
              .first,
        );

        final lastRowFinder = find.byKey(const ValueKey('resource-r25'));
        final barRect = tester.getRect(find.byType(SelectionBar));
        final lastRowRect = tester.getRect(lastRowFinder);
        expect(
          lastRowRect.bottom,
          lessThanOrEqualTo(barRect.top),
          reason: 'scale=$scale: last resource overlaps SelectionBar',
        );

        // Tapping the center of the last item selects it without hitting Add.
        await tester.tapAt(lastRowRect.center);
        await tester.pumpAndSettle();
        expect(
          find.byType(ResourcePicker),
          findsOneWidget,
          reason: 'scale=$scale: tapping last item popped picker via Add',
        );
        expect(controller.resourceIds, isEmpty);
        expect(find.text('2 selected'), findsOneWidget);

        // Explicit Add closes the picker and delivers both items.
        await tester.tap(find.byKey(const ValueKey('resources-add')));
        await tester.pumpAndSettle();
        expect(find.byType(ResourcePicker), findsNothing);
        expect(controller.resourceIds, containsAll(['r0', 'r25']));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        controller.dispose();
        host.dispose();
      }
    },
  );

  testWidgets(
    'HistoryRecordScreen keeps last line clear of toolbar and selectable across 1x..3x text scales and toolbar state changes',
    (tester) async {
      _setPhoneViewport(tester, size: const Size(360, 800));
      final longText = [
        for (var i = 1; i <= 60; i++)
          'Record $i: ${List.filled(6, 'Longer synthetic sentence for 8 KiB selection limit.').join(' ')}',
        'Final line',
      ].join('\n\n');

      for (final scenario in [
        (scale: 1.0, size: const Size(360, 800), fullHeightInAhem: true),
        (scale: 1.5, size: const Size(360, 800), fullHeightInAhem: true),
        (scale: 2.0, size: const Size(360, 800), fullHeightInAhem: true),
        (scale: 2.5, size: const Size(360, 800), fullHeightInAhem: true),
        (scale: 3.0, size: const Size(360, 800), fullHeightInAhem: false),
        (scale: 3.0, size: const Size(430, 932), fullHeightInAhem: true),
      ]) {
        _setPhoneViewport(tester, size: scenario.size);
        final scale = scenario.scale;
        final client = ContentClient();
        client.searchHistory = (_) async => HistorySearchResult.fromJson({
          'hits': [contentHit().json],
          'status': contentStatus().json,
        });
        client.locateHistory = (_) async => contentRecord(longText);
        final host = contentHost(client);

        await tester.pumpWidget(
          _app(
            HistorySearchScreen(host: host, selectReference: true),
            textScale: scale,
          ),
        );
        await tester.pumpAndSettle();

        final field = find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.textInputAction == TextInputAction.search,
        );
        await tester.enterText(field, 'Hello');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        final hitFinder = find.byKey(const ValueKey('search-hit:0'));
        await tester.ensureVisible(hitFinder);
        await tester.pumpAndSettle();
        await tester.tap(hitFinder);
        await tester.pumpAndSettle();

        final recordList = find
            .descendant(
              of: find.byType(HistoryRecordScreen),
              matching: find.byType(ListView),
            )
            .first;
        final scrollable = find
            .descendant(of: recordList, matching: find.byType(Scrollable))
            .first;
        await _scrollToBottom(tester, scrollable);

        Rect lastWordGlobalRect() {
          final contentFinder = find.byKey(const ValueKey('record-content'));
          final editable = _findRenderEditable(
            tester.renderObject(contentFinder),
          );
          final len = longText.length;
          final boxes = editable.getBoxesForSelection(
            TextSelection(baseOffset: len - 4, extentOffset: len),
          );
          expect(boxes, isNotEmpty);
          final local = boxes.last.toRect();
          final origin = editable.localToGlobal(Offset.zero);
          return local.shift(origin);
        }

        double toolbarTop() {
          final selectionPill = find.ancestor(
            of: find.byKey(const ValueKey('record-selection')),
            matching: find.byType(LiquidGlassSurface),
          );
          return tester.getRect(selectionPill).top;
        }

        final wordRect = lastWordGlobalRect();
        final listRect = tester.getRect(recordList);
        final topOfToolbar = toolbarTop();
        if (scenario.fullHeightInAhem) {
          expect(
            wordRect.top,
            greaterThanOrEqualTo(listRect.top),
            reason:
                'scale=$scale size=${scenario.size}: final word clipped at top (word=$wordRect list=$listRect toolbarTop=$topOfToolbar)',
          );
        }
        expect(
          wordRect.bottom,
          lessThanOrEqualTo(topOfToolbar),
          reason:
              'scale=$scale size=${scenario.size}: final word covered by toolbar (word=$wordRect list=$listRect toolbarTop=$topOfToolbar)',
        );

        // Long-press the final word to select it.
        final pressPoint = Offset(
          wordRect.center.dx,
          math.max(wordRect.center.dy, listRect.top + 8),
        );
        await tester.longPressAt(pressPoint);
        await tester.pumpAndSettle();
        final textField = tester.widget<TextField>(
          find.byKey(const ValueKey('record-content')),
        );
        final selection = textField.controller!.selection;
        expect(
          selection.isValid && !selection.isCollapsed,
          isTrue,
          reason: 'scale=$scale: long-press on final word did not select text',
        );
        // Short-selection state changes toolbar copy; final word stays clear.
        await _scrollToBottom(tester, scrollable);
        expect(
          lastWordGlobalRect().bottom,
          lessThanOrEqualTo(toolbarTop()),
          reason: 'scale=$scale: final word covered after short selection',
        );

        // Trigger "Select all" (> 8 KiB) which switches toolbar to warning copy
        // and grows its height; scrolling to end must still clear the last word.
        await tester.tap(find.byKey(const ValueKey('record-select-all')));
        await tester.pumpAndSettle();
        await _scrollToBottom(tester, scrollable);
        expect(
          lastWordGlobalRect().bottom,
          lessThanOrEqualTo(toolbarTop()),
          reason: 'scale=$scale: final word covered after too-long selection',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        host.dispose();
      }
    },
  );

  testWidgets(
    'AppScrollEdgeEffect renders continuous progressive top fade in glass mode and hairline opaque band in opaque or high-contrast modes',
    (tester) async {
      _setPhoneViewport(tester);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      Widget harness({
        bool reduceTransparency = false,
        bool highContrast = false,
      }) => _app(
        Scaffold(
          body: AppScrollEdgeEffect(
            top: 108,
            bottom: 84,
            child: ListView(
              controller: scroll,
              children: const [SizedBox(height: 1600)],
            ),
          ),
        ),
        reduceTransparency: reduceTransparency,
        highContrast: highContrast,
      );

      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();
      // At top rest, top overlay is invisible (opacity 0).
      double topOpacity() => tester
          .widget<AnimatedOpacity>(
            find
                .descendant(
                  of: find.byType(AppScrollEdgeEffect),
                  matching: find.byType(AnimatedOpacity),
                )
                .last,
          )
          .opacity;
      expect(topOpacity(), 0);

      scroll.jumpTo(140);
      await tester.pumpAndSettle();
      expect(topOpacity(), 1);
      final topFade = find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).gradient is LinearGradient &&
            ((widget.decoration as BoxDecoration).gradient! as LinearGradient)
                    .colors
                    .length >
                2,
      );
      expect(topFade, findsOneWidget);
      final gradient =
          (tester.widget<DecoratedBox>(topFade).decoration as BoxDecoration)
                  .gradient!
              as LinearGradient;
      expect(gradient.colors.first.a, 1);
      expect(gradient.colors.last.a, 0);
      for (var i = 1; i < gradient.colors.length; i++) {
        expect(gradient.colors[i].a, lessThan(gradient.colors[i - 1].a));
      }

      for (final mode in [(true, false), (false, true)]) {
        await tester.pumpWidget(
          harness(reduceTransparency: mode.$1, highContrast: mode.$2),
        );
        await tester.pumpAndSettle();
        expect(topFade, findsNothing);
      }
    },
  );

  testWidgets(
    'ResourcePicker keyboard Tab and Shift+Tab keep focused rows clear of floating top bar, SelectionBar, and opaque edge',
    (tester) async {
      final scenarios = [
        (
          name: '390x844 1x opaque',
          size: const Size(390, 844),
          scale: 1.0,
          padding: const EdgeInsets.only(top: 59, bottom: 34),
          opaque: true,
          targetIndex: 11,
          key: LogicalKeyboardKey.space,
        ),
        (
          name: '360x800 2x opaque',
          size: const Size(360, 800),
          scale: 2.0,
          padding: const EdgeInsets.only(top: 59, bottom: 34),
          opaque: true,
          targetIndex: 8,
          key: LogicalKeyboardKey.space,
        ),
        (
          name: '844x390 1.5x landscape opaque',
          size: const Size(844, 390),
          scale: 1.5,
          padding: const EdgeInsets.fromLTRB(47, 0, 47, 21),
          opaque: true,
          targetIndex: 4,
          key: LogicalKeyboardKey.space,
        ),
        (
          name: '360x800 1x glass Enter',
          size: const Size(360, 800),
          scale: 1.0,
          padding: const EdgeInsets.only(top: 59, bottom: 34),
          opaque: false,
          targetIndex: 11,
          key: LogicalKeyboardKey.enter,
        ),
      ];

      for (final s in scenarios) {
        _setPhoneViewport(tester, size: s.size);
        late _ResourceClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              client = _ResourceClient(connection, count: 26),
        );
        await host.connect('https://resources.example.test');
        final controller = ConversationController(host, testSession());
        await controller.initialize();
        client.ready();

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          _app(
            Navigator(
              key: navKey,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('Root')),
              ),
            ),
            textScale: s.scale,
            platform: TargetPlatform.iOS,
            padding: s.padding,
            reduceTransparency: s.opaque,
          ),
        );
        await tester.pumpAndSettle();
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => ResourcePicker(controller: controller),
          ),
        );
        await tester.pumpAndSettle();

        // Tap File 0 (no manual focus jump) so Tab traverses naturally from
        // the start of the page just as on iOS hardware keyboard navigation.
        await tester.tap(find.byKey(const ValueKey('resource-r0')));
        await tester.pumpAndSettle();

        final listFinder = find.descendant(
          of: find.byType(ResourcePicker),
          matching: find.byType(ListView),
        );
        final listElement = tester.element(listFinder);
        bool isInsideList(BuildContext ctx) {
          var inside = false;
          ctx.visitAncestorElements((ancestor) {
            if (ancestor == listElement) {
              inside = true;
              return false;
            }
            return true;
          });
          return inside;
        }

        void expectFocusedRowVisible(String step) {
          final focus = FocusManager.instance.primaryFocus;
          final ctx = focus?.context;
          if (ctx == null || !isInsideList(ctx)) return;
          final box = ctx.findRenderObject()! as RenderBox;
          final rect = box.localToGlobal(Offset.zero) & box.size;
          final barRect = tester.getRect(find.byType(SelectionBar));
          final edge = tester.widget<AppScrollEdgeEffect>(
            find.byType(AppScrollEdgeEffect),
          );
          final maxBottom = s.opaque
              ? math.min(barRect.top, s.size.height - edge.bottom)
              : barRect.top;
          expect(
            rect.top,
            greaterThanOrEqualTo(edge.top - 0.5),
            reason: '${s.name} ($step): focused row covered by top bar ($rect)',
          );
          expect(
            rect.bottom,
            lessThanOrEqualTo(maxBottom + 0.5),
            reason:
                '${s.name} ($step): focused row covered by bottom bar/edge ($rect, maxBottom=$maxBottom)',
          );
        }

        // Tab forward to targetIndex, asserting unobstructed visibility at each step.
        final targetKey = ValueKey('resource-r${s.targetIndex}');
        var reachedTarget = false;
        for (var i = 0; i < 30; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          expectFocusedRowVisible('Tab #$i');
          final ctx = FocusManager.instance.primaryFocus?.context;
          if (ctx != null) {
            var matchesTarget = false;
            ctx.visitAncestorElements((ancestor) {
              if (ancestor.widget.key == targetKey) {
                matchesTarget = true;
                return false;
              }
              return true;
            });
            if (matchesTarget) {
              reachedTarget = true;
              break;
            }
          }
        }
        expect(reachedTarget, isTrue, reason: '${s.name}: did not reach $targetKey');

        // Activate focused target row via Space or Enter while visible.
        await tester.sendKeyEvent(s.key);
        await tester.pumpAndSettle();
        expect(find.byType(ResourcePicker), findsOneWidget);
        expect(find.text('2 selected'), findsOneWidget);
        expect(controller.resourceIds, isEmpty);

        // Reverse Tab back up and confirm rows stay clear of the top bar too.
        for (var i = 0; i < s.targetIndex; i++) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pumpAndSettle();
          expectFocusedRowVisible('Shift+Tab #$i');
        }

        // Explicit Add closes picker and commits both selections.
        await tester.tap(find.byKey(const ValueKey('resources-add')));
        await tester.pumpAndSettle();
        expect(find.byType(ResourcePicker), findsNothing);
        expect(
          controller.resourceIds,
          containsAll(['r0', 'r${s.targetIndex}']),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        controller.dispose();
        host.dispose();
      }
    },
  );

  testWidgets(
    'SearchScreen keyboard Tab and Shift+Tab keep focused readable sessions clear of floating search dock',
    (tester) async {
      final scenarios = [
        (
          name: '390x844 1x',
          size: const Size(390, 844),
          scale: 1.0,
          padding: const EdgeInsets.only(top: 59, bottom: 34),
        ),
        (
          name: '360x800 2x',
          size: const Size(360, 800),
          scale: 2.0,
          padding: const EdgeInsets.only(top: 59, bottom: 34),
        ),
        (
          name: '844x390 1.5x landscape',
          size: const Size(844, 390),
          scale: 1.5,
          padding: const EdgeInsets.fromLTRB(47, 0, 47, 21),
        ),
      ];

      for (final s in scenarios) {
        _setPhoneViewport(tester, size: s.size);
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              _SearchCatalogClient(connection, 26),
        );
        await host.connect('https://search.example.test');

        await tester.pumpWidget(
          _app(
            SearchView(host: host, fullTextOnly: false),
            textScale: s.scale,
            platform: TargetPlatform.iOS,
            padding: s.padding,
            reduceTransparency: true,
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('search-query')),
          'Session',
        );
        await tester.pumpAndSettle();

        final listFinder = find.byType(ListView);
        expect(listFinder, findsOneWidget);
        final listElement = tester.element(listFinder);
        bool isInsideList(BuildContext ctx) {
          var inside = false;
          ctx.visitAncestorElements((ancestor) {
            if (ancestor == listElement) {
              inside = true;
              return false;
            }
            return true;
          });
          return inside;
        }

        final dockFinder = find.ancestor(
          of: find.byKey(const ValueKey('search-query')),
          matching: find.byType(SafeArea),
        );

        void expectFocusedSessionVisible(String step) {
          final focus = FocusManager.instance.primaryFocus;
          final ctx = focus?.context;
          if (ctx == null || !isInsideList(ctx)) return;
          final box = ctx.findRenderObject()! as RenderBox;
          final rect = box.localToGlobal(Offset.zero) & box.size;
          final listRect = tester.getRect(listFinder);
          final dockRect = tester.getRect(dockFinder.first);
          final edge = tester.widget<LiquidGlassScrollEdgeEffect>(
            find.byType(LiquidGlassScrollEdgeEffect),
          );
          final maxBottom = math.min(dockRect.top, listRect.bottom - edge.bottom);
          expect(
            rect.top,
            greaterThanOrEqualTo(listRect.top - 0.5),
            reason: '${s.name} ($step): focused session clipped at top ($rect)',
          );
          expect(
            rect.bottom,
            lessThanOrEqualTo(maxBottom + 0.5),
            reason:
                '${s.name} ($step): focused session covered by search dock/edge ($rect, maxBottom=$maxBottom)',
          );
        }

        // Tab naturally from the search field across the page and down through
        // readable session rows.
        var focusedSteps = 0;
        for (var i = 0; i < 24; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          final ctx = FocusManager.instance.primaryFocus?.context;
          if (ctx != null && isInsideList(ctx)) {
            focusedSteps++;
            expectFocusedSessionVisible('Tab #$i');
          }
        }
        expect(focusedSteps, greaterThanOrEqualTo(10), reason: s.name);

        // Reverse Tab back up.
        for (var i = 0; i < 8; i++) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pumpAndSettle();
          expectFocusedSessionVisible('Shift+Tab #$i');
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        host.dispose();
      }
    },
  );

  testWidgets(
    'pending focus reveal yields to a manual drag or wheel scroll started before the frame paints',
    (tester) async {
      for (final screen in ['resources', 'search']) {
        for (final opaque in [false, true]) {
          for (final input in ['drag', 'wheel', 'zero-delta-drag']) {
            final label = '$screen/${opaque ? 'opaque' : 'glass'}/$input';
            _setPhoneViewport(tester, size: const Size(390, 844));
            HostRepository? host;
            ConversationController? controller;

            if (screen == 'resources') {
              late _ResourceClient client;
              host = HostRepository(
                MemorySecrets(),
                clientFactory: (connection, _, _) =>
                    client = _ResourceClient(connection, count: 26),
              );
              await host.connect('https://resources.example.test');
              controller = ConversationController(host, testSession());
              await controller.initialize();
              client.ready();

              final navKey = GlobalKey<NavigatorState>();
              await tester.pumpWidget(
                _app(
                  Navigator(
                    key: navKey,
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => const Scaffold(body: Text('Root')),
                    ),
                  ),
                  platform: TargetPlatform.iOS,
                  padding: const EdgeInsets.only(top: 59, bottom: 34),
                  reduceTransparency: opaque,
                ),
              );
              await tester.pumpAndSettle();
              navKey.currentState!.push(
                MaterialPageRoute<void>(
                  builder: (_) => ResourcePicker(controller: controller!),
                ),
              );
              await tester.pumpAndSettle();
              await tester.tap(find.byKey(const ValueKey('resource-r0')));
              await tester.pumpAndSettle();
            } else {
              host = HostRepository(
                MemorySecrets(),
                clientFactory: (connection, _, _) =>
                    _SearchCatalogClient(connection, 26),
              );
              await host.connect('https://search.example.test');
              await tester.pumpWidget(
                _app(
                  SearchView(host: host, fullTextOnly: false),
                  platform: TargetPlatform.iOS,
                  padding: const EdgeInsets.only(top: 59, bottom: 34),
                  reduceTransparency: opaque,
                ),
              );
              await tester.pumpAndSettle();
              await tester.enterText(
                find.byKey(const ValueKey('search-query')),
                'Session',
              );
              await tester.pumpAndSettle();
            }

            bool focusMatchesText(String needle) {
              final ctx = FocusManager.instance.primaryFocus?.context;
              if (ctx == null) return false;
              var matched = false;
              void visit(Element el) {
                if (matched) return;
                final w = el.widget;
                if (w is Text && w.data == needle) {
                  matched = true;
                  return;
                }
                el.visitChildren(visit);
              }
              (ctx as Element).visitChildren(visit);
              return matched;
            }

            final settleTarget =
                screen == 'resources' ? 'File 15' : 'Session 12';
            final nextTarget =
                screen == 'resources' ? 'File 16' : 'Session 13';
            var reachedSettle = false;
            for (var i = 0; i < 30; i++) {
              await tester.sendKeyEvent(LogicalKeyboardKey.tab);
              await tester.pumpAndSettle();
              if (focusMatchesText(settleTarget)) {
                reachedSettle = true;
                break;
              }
            }
            expect(reachedSettle, isTrue, reason: '$label: reach $settleTarget');

            final scrollable = tester.state<ScrollableState>(
              find.byWidgetPredicate(
                (w) => w is Scrollable && w.axis == Axis.vertical,
              ),
            );
            final position = scrollable.position;
            final beforePixels = position.pixels;

            // Advance focus one more step and drain microtasks only (no frame).
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.idle();
            expect(
              focusMatchesText(nextTarget),
              isTrue,
              reason: '$label: focus moved to $nextTarget',
            );

            final center = tester.getCenter(find.byType(ListView));
            if (input == 'drag') {
              final finger = await tester.startGesture(center);
              await finger.moveBy(const Offset(0, 24));
              expect(
                position.isScrollingNotifier.value,
                isTrue,
                reason: '$label: drag should already be active',
              );
              await tester.pump(const Duration(milliseconds: 16));
              await tester.pump(const Duration(milliseconds: 16));
              expect(
                position.isScrollingNotifier.value,
                isTrue,
                reason: '$label: focus reveal must not cancel active drag',
              );
              await finger.moveBy(const Offset(0, 24));
              await finger.moveBy(const Offset(0, 12));
              await finger.up();
              await tester.pumpAndSettle();
            } else if (input == 'zero-delta-drag') {
              // Start drag right across touch slop with minimal displacement,
              // pump across the scheduled post-frame reveal, then continue dragging.
              final finger = await tester.startGesture(center);
              await finger.moveBy(const Offset(0, 19));
              expect(
                position.isScrollingNotifier.value,
                isTrue,
                reason: '$label: hold/drag should be active',
              );
              await tester.pump(const Duration(milliseconds: 16));
              await tester.pump(const Duration(milliseconds: 16));
              expect(
                position.isScrollingNotifier.value,
                isTrue,
                reason: '$label: reveal must not tear down drag at start',
              );
              await finger.moveBy(const Offset(0, 30));
              await finger.up();
              await tester.pumpAndSettle();
            } else {
              tester.binding.handlePointerEvent(
                PointerScrollEvent(
                  position: center,
                  scrollDelta: const Offset(0, -12),
                ),
              );
              await tester.pump(const Duration(milliseconds: 16));
              await tester.pump(const Duration(milliseconds: 16));
              await tester.pumpAndSettle();
            }

            expect(
              position.pixels,
              lessThanOrEqualTo(beforePixels - 9),
              reason:
                  '$label: manual scroll lost (before=$beforePixels, after=${position.pixels})',
            );
            expect(
              focusMatchesText(nextTarget),
              isTrue,
              reason: '$label: focus should remain on $nextTarget',
            );

            // Staying idle for 2 seconds must not snap back; the next Tab
            // resumes normal focus reveal.
            final settledPixels = position.pixels;
            await tester.pump(const Duration(seconds: 2));
            expect(
              position.pixels,
              closeTo(settledPixels, 0.5),
              reason: '$label: must not snap back while idle',
            );

            // The next keyboard focus change back to the now-occluded previous
            // list row resumes normal focus reveal.
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
            await tester.pumpAndSettle();
            expect(
              focusMatchesText(settleTarget),
              isTrue,
              reason: '$label: Shift+Tab should focus $settleTarget',
            );
            final nextFocusCtx = FocusManager.instance.primaryFocus?.context;
            expect(nextFocusCtx, isNotNull);
            final nextBox = nextFocusCtx!.findRenderObject()! as RenderBox;
            final nextRect = nextBox.localToGlobal(Offset.zero) & nextBox.size;
            final edge = tester.widget<AppScrollEdgeEffect>(
              find.byType(AppScrollEdgeEffect),
            );
            expect(
              nextRect.bottom,
              lessThanOrEqualTo(844 - edge.bottom + 0.5),
              reason:
                  '$label: next Shift+Tab after manual scroll should still reveal ($nextRect)',
            );

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
            controller?.dispose();
            host.dispose();
          }
        }
      }
    },
  );

  testWidgets(
    'bottom bar resize after manual scroll preserves user scroll position until focus actually changes',
    (tester) async {
      bool focusMatchesText(String needle) {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return false;
        var matched = false;
        void visit(Element el) {
          if (matched) return;
          final w = el.widget;
          if (w is Text && w.data == needle) {
            matched = true;
            return;
          }
          el.visitChildren(visit);
        }
        (ctx as Element).visitChildren(visit);
        return matched;
      }

      for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
        for (final opaque in [false, true]) {
          for (final input in ['drag', 'wheel']) {
            final label = '$platform/${opaque ? 'opaque' : 'glass'}/$input';
            _setPhoneViewport(tester, size: const Size(390, 844));
            late _ResourceClient client;
            final host = HostRepository(
              MemorySecrets(),
              clientFactory: (connection, _, _) =>
                  client = _ResourceClient(connection, count: 26),
            );
            await host.connect('https://resources.example.test');
            final controller = ConversationController(host, testSession());
            await controller.initialize();
            client.ready();

            final navKey = GlobalKey<NavigatorState>();
            await tester.pumpWidget(
              _app(
                Navigator(
                  key: navKey,
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(body: Text('Root')),
                  ),
                ),
                textScale: 1.5,
                platform: platform,
                padding: const EdgeInsets.only(top: 59, bottom: 34),
                reduceTransparency: opaque,
              ),
            );
            await tester.pumpAndSettle();
            navKey.currentState!.push(
              MaterialPageRoute<void>(
                builder: (_) => ResourcePicker(controller: controller),
              ),
            );
            await tester.pumpAndSettle();

            // Initially empty selection; Tab to File 16 and settle.
            var reached16 = false;
            for (var i = 0; i < 30; i++) {
              await tester.sendKeyEvent(LogicalKeyboardKey.tab);
              await tester.pumpAndSettle();
              if (focusMatchesText('File 16')) {
                reached16 = true;
                break;
              }
            }
            expect(reached16, isTrue, reason: '$label: reach File 16');

            final scrollable = tester.state<ScrollableState>(
              find.byWidgetPredicate(
                (w) => w is Scrollable && w.axis == Axis.vertical,
              ),
            );
            final position = scrollable.position;
            final center = tester.getCenter(find.byType(ListView));

            if (input == 'drag') {
              final finger = await tester.startGesture(center);
              await finger.moveBy(const Offset(0, 25));
              await tester.pump(const Duration(milliseconds: 45));
              await finger.moveBy(const Offset(0, 180));
              await tester.pump(const Duration(milliseconds: 200));
              await finger.up();
              await tester.pumpAndSettle();
            } else {
              tester.binding.handlePointerEvent(
                PointerScrollEvent(
                  position: center,
                  scrollDelta: const Offset(0, -180),
                ),
              );
              await tester.pumpAndSettle();
            }

            // Wait 2 seconds idle, then tap visible File 5 (first selection
            // makes SelectionBar taller while primaryFocus stays on File 16).
            await tester.pump(const Duration(seconds: 2));
            final manualPixels = position.pixels;
            final file5 = find.byKey(const ValueKey('resource-r5'));
            expect(file5, findsOneWidget);
            final edgeBefore = tester.widget<AppScrollEdgeEffect>(
              find.byType(AppScrollEdgeEffect),
            );
            expect(
              tester.getRect(file5).top,
              greaterThanOrEqualTo(edgeBefore.top - 0.5),
              reason: '$label: File 5 should be visible before tapping',
            );

            await tester.tap(file5);
            await tester.pumpAndSettle();

            expect(
              position.pixels,
              closeTo(manualPixels, 0.5),
              reason:
                  '$label: first selection must not jump back to old focus (manual=$manualPixels, after=${position.pixels})',
            );
            final edgeAfter = tester.widget<AppScrollEdgeEffect>(
              find.byType(AppScrollEdgeEffect),
            );
            expect(
              tester.getRect(file5).top,
              greaterThanOrEqualTo(edgeAfter.top - 0.5),
              reason: '$label: selected File 5 must stay below top header',
            );

            // Deselecting the last item shrinks SelectionBar; scroll must also
            // remain at the user's position.
            await tester.tap(file5);
            await tester.pumpAndSettle();
            expect(
              position.pixels,
              closeTo(manualPixels, 0.5),
              reason: '$label: deselecting last item must keep user scroll',
            );

            // Moving keyboard focus resumes normal reveal.
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
            await tester.pumpAndSettle();
            expect(focusMatchesText('File 15'), isTrue, reason: label);
            final focusBox =
                FocusManager.instance.primaryFocus!.context!.findRenderObject()!
                    as RenderBox;
            final focusRect =
                focusBox.localToGlobal(Offset.zero) & focusBox.size;
            final edgeFinal = tester.widget<AppScrollEdgeEffect>(
              find.byType(AppScrollEdgeEffect),
            );
            expect(
              focusRect.bottom,
              lessThanOrEqualTo(844 - edgeFinal.bottom + 0.5),
              reason: '$label: Shift+Tab should reveal File 15',
            );

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
            controller.dispose();
            host.dispose();
          }
        }
      }
    },
  );

  testWidgets(
    'same-frame Space selection followed by wheel scroll keeps user offset, while text-scale growth without manual scroll still reveals focus',
    (tester) async {
      bool focusMatchesText(String needle) {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return false;
        var matched = false;
        void visit(Element el) {
          if (matched) return;
          final w = el.widget;
          if (w is Text && w.data == needle) {
            matched = true;
            return;
          }
          el.visitChildren(visit);
        }
        (ctx as Element).visitChildren(visit);
        return matched;
      }

      // 1) Same-frame Space first selection + wheel -12 (both settled & after Tab microtask).
      for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
        for (final tabBeforeSpace in [false, true]) {
          final label = '$platform/tabBeforeSpace=$tabBeforeSpace';
          _setPhoneViewport(tester, size: const Size(390, 844));
          late _ResourceClient client;
          final host = HostRepository(
            MemorySecrets(),
            clientFactory: (connection, _, _) =>
                client = _ResourceClient(connection, count: 26),
          );
          await host.connect('https://resources.example.test');
          final controller = ConversationController(host, testSession());
          await controller.initialize();
          client.ready();

          final navKey = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            _app(
              Navigator(
                key: navKey,
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('Root')),
                ),
              ),
              textScale: 1.5,
              platform: platform,
              padding: const EdgeInsets.only(top: 59, bottom: 34),
              reduceTransparency: true,
            ),
          );
          await tester.pumpAndSettle();
          navKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => ResourcePicker(controller: controller),
            ),
          );
          await tester.pumpAndSettle();

          final stopAt = tabBeforeSpace ? 'File 15' : 'File 16';
          for (var i = 0; i < 30; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();
            if (focusMatchesText(stopAt)) break;
          }
          expect(focusMatchesText(stopAt), isTrue, reason: label);

          final scrollable = tester.state<ScrollableState>(
            find.byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.vertical,
            ),
          );
          final position = scrollable.position;
          final beforePixels = position.pixels;
          final center = tester.getCenter(find.byType(ListView));

          if (tabBeforeSpace) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.idle();
            expect(focusMatchesText('File 16'), isTrue, reason: label);
          }

          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.idle();
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: center,
              scrollDelta: const Offset(0, -12),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            position.pixels,
            lessThanOrEqualTo(beforePixels - 9),
            reason:
                '$label: same-frame wheel must not be overridden by SelectionBar growth (before=$beforePixels, after=${position.pixels})',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          controller.dispose();
          host.dispose();
        }
      }

      // 2) Text-scale growth 1.0x -> 2.0x WITHOUT manual scroll still reveals
      //    the focused row; after manual scroll, text-scale change preserves user scroll.
      _setPhoneViewport(tester, size: const Size(390, 844));
      late _ResourceClient client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            client = _ResourceClient(connection, count: 26),
      );
      await host.connect('https://resources.example.test');
      final controller = ConversationController(host, testSession());
      await controller.initialize();
      client.ready();

      final scaleNotifier = ValueNotifier<double>(1.0);
      addTearDown(scaleNotifier.dispose);
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ValueListenableBuilder<double>(
          valueListenable: scaleNotifier,
          builder: (_, scale, _) => _app(
            Navigator(
              key: navKey,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('Root')),
              ),
            ),
            textScale: scale,
            platform: TargetPlatform.iOS,
            padding: const EdgeInsets.only(top: 59, bottom: 34),
            reduceTransparency: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => ResourcePicker(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      for (var i = 0; i < 30; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        if (focusMatchesText('File 11')) break;
      }
      expect(focusMatchesText('File 11'), isTrue);

      // Grow text scale 1.0x -> 2.0x without manual scroll: File 11 stays clear.
      scaleNotifier.value = 2.0;
      await tester.pumpAndSettle();
      final barRect = tester.getRect(find.byType(SelectionBar));
      final focusBox =
          FocusManager.instance.primaryFocus!.context!.findRenderObject()!
              as RenderBox;
      final focusRect = focusBox.localToGlobal(Offset.zero) & focusBox.size;
      expect(focusRect.bottom, lessThanOrEqualTo(barRect.top + 0.5));

      // Now manually scroll away, then change text scale again -> user scroll stays.
      final scrollable = tester.state<ScrollableState>(
        find.byWidgetPredicate(
          (w) => w is Scrollable && w.axis == Axis.vertical,
        ),
      );
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: tester.getCenter(find.byType(ListView)),
          scrollDelta: const Offset(0, -180),
        ),
      );
      await tester.pumpAndSettle();
      final manualPixels = scrollable.position.pixels;

      scaleNotifier.value = 1.5;
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, closeTo(manualPixels, 0.5));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      controller.dispose();
      host.dispose();
    },
  );

  testWidgets(
    'keyboard PageUp, PageDown, and modifier-arrow scrolling lock current focus reveal across bottom bar growth until focus changes',
    (tester) async {
      bool focusMatchesText(String needle) {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return false;
        var matched = false;
        void visit(Element el) {
          if (matched) return;
          final w = el.widget;
          if (w is Text && w.data == needle) {
            matched = true;
            return;
          }
          el.visitChildren(visit);
        }
        (ctx as Element).visitChildren(visit);
        return matched;
      }

      for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
        debugDefaultTargetPlatformOverride = platform;
        try {
          for (final opaque in [false, true]) {
            for (final direction in ['pageDown', 'pageUp', 'modArrowDown']) {
              final label = '$platform/${opaque ? 'opaque' : 'glass'}/$direction';
              _setPhoneViewport(tester, size: const Size(390, 844));
              late _ResourceClient client;
              final host = HostRepository(
                MemorySecrets(),
                clientFactory: (connection, _, _) =>
                    client = _ResourceClient(connection, count: 26),
              );
              await host.connect('https://resources.example.test');
              final controller = ConversationController(host, testSession());
              await controller.initialize();
              client.ready();

              final navKey = GlobalKey<NavigatorState>();
              await tester.pumpWidget(
                _app(
                  Navigator(
                    key: navKey,
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => const Scaffold(body: Text('Root')),
                    ),
                  ),
                  textScale: 1.5,
                  platform: platform,
                  padding: const EdgeInsets.only(top: 59, bottom: 34),
                  reduceTransparency: opaque,
                ),
              );
              await tester.pumpAndSettle();
              navKey.currentState!.push(
                MaterialPageRoute<void>(
                  builder: (_) => ResourcePicker(controller: controller),
                ),
              );
              await tester.pumpAndSettle();

              final startRow = direction == 'pageUp' ? 'File 16' : 'File 3';
              var reachedStart = false;
              for (var i = 0; i < 30; i++) {
                await tester.sendKeyEvent(LogicalKeyboardKey.tab);
                await tester.pumpAndSettle();
                if (focusMatchesText(startRow)) {
                  reachedStart = true;
                  break;
                }
              }
              expect(reachedStart, isTrue, reason: '$label: reach $startRow');

              final scrollable = tester.state<ScrollableState>(
                find.byWidgetPredicate(
                  (w) => w is Scrollable && w.axis == Axis.vertical,
                ),
              );
              final position = scrollable.position;
              final beforePage = position.pixels;

              if (direction == 'modArrowDown') {
                final mod = platform == TargetPlatform.iOS
                    ? LogicalKeyboardKey.metaLeft
                    : LogicalKeyboardKey.controlLeft;
                await tester.sendKeyDownEvent(mod);
                await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
                await tester.sendKeyUpEvent(mod);
              } else {
                await tester.sendKeyEvent(
                  direction == 'pageDown'
                      ? LogicalKeyboardKey.pageDown
                      : LogicalKeyboardKey.pageUp,
                );
              }
              await tester.pumpAndSettle();
              final pagedPixels = position.pixels;
              if (direction == 'pageDown') {
                expect(
                  pagedPixels,
                  greaterThan(beforePage + 100),
                  reason: '$label: PageDown should advance scroll',
                );
              } else if (direction == 'modArrowDown') {
                expect(
                  pagedPixels,
                  greaterThan(beforePage + 10),
                  reason: '$label: modifier+ArrowDown should advance scroll',
                );
              } else {
                expect(
                  pagedPixels,
                  lessThan(beforePage - 100),
                  reason: '$label: PageUp should scroll upward',
                );
              }

              // Wait 2 seconds idle, then select a currently visible row
              // (first selection grows SelectionBar while focus stays on startRow).
              await tester.pump(const Duration(seconds: 2));
              final pickKey = ValueKey(
                direction == 'pageDown'
                    ? 'resource-r16'
                    : direction == 'modArrowDown'
                    ? 'resource-r6'
                    : 'resource-r5',
              );
              final pickFinder = find.byKey(pickKey);
              expect(pickFinder, findsOneWidget, reason: label);
              await tester.tap(pickFinder);
              await tester.pumpAndSettle();

              expect(
                position.pixels,
                closeTo(pagedPixels, 0.5),
                reason:
                    '$label: first selection after $direction must not jump back (paged=$pagedPixels, after=${position.pixels})',
              );
              final edge = tester.widget<AppScrollEdgeEffect>(
                find.byType(AppScrollEdgeEffect),
              );
              final pickedRect = tester.getRect(pickFinder);
              expect(
                pickedRect.top,
                greaterThanOrEqualTo(edge.top - 0.5),
                reason: '$label: selected row must stay below top header',
              );
              expect(
                pickedRect.bottom,
                lessThanOrEqualTo(844 - edge.bottom + 0.5),
                reason: '$label: selected row must stay above bottom bar',
              );

              // Moving focus via Tab / Shift+Tab restores normal reveal.
              if (direction == 'pageUp') {
                await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
                await tester.sendKeyEvent(LogicalKeyboardKey.tab);
                await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
              } else {
                await tester.sendKeyEvent(LogicalKeyboardKey.tab);
              }
              await tester.pumpAndSettle();
              final nextFocusCtx = FocusManager.instance.primaryFocus?.context;
              expect(nextFocusCtx, isNotNull, reason: label);
              final nextBox = nextFocusCtx!.findRenderObject()! as RenderBox;
              final nextRect = nextBox.localToGlobal(Offset.zero) & nextBox.size;
              final edgeAfter = tester.widget<AppScrollEdgeEffect>(
                find.byType(AppScrollEdgeEffect),
              );
              expect(
                nextRect.top,
                greaterThanOrEqualTo(edgeAfter.top - 0.5),
                reason: '$label: next focus row clear of top bar ($nextRect)',
              );
              expect(
                nextRect.bottom,
                lessThanOrEqualTo(844 - edgeAfter.bottom + 0.5),
                reason: '$label: next focus row clear of bottom bar ($nextRect)',
              );

              await tester.pumpWidget(const SizedBox.shrink());
              await tester.pumpAndSettle();
              controller.dispose();
              host.dispose();
            }
          }
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }
    },
  );

  testWidgets(
    'iOS status bar handleScrollToTop preserves scrolled-to-top position across bottom bar growth, while programmatic animateTo and no-op top tap do not lock',
    (tester) async {
      bool focusMatchesText(String needle) {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return false;
        var matched = false;
        void visit(Element el) {
          if (matched) return;
          final w = el.widget;
          if (w is Text && w.data == needle) {
            matched = true;
            return;
          }
          el.visitChildren(visit);
        }
        (ctx as Element).visitChildren(visit);
        return matched;
      }

      Future<void> triggerStatusBarTap() async {
        final message = SystemChannels.statusBar.codec.encodeMethodCall(
          const MethodCall('handleScrollToTop'),
        );
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.statusBar.name,
          message,
          (_) {},
        );
      }

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        for (final opaque in [false, true]) {
          final label = 'iOS/${opaque ? 'opaque' : 'glass'}/statusBar';
          _setPhoneViewport(tester, size: const Size(390, 844));
          late _ResourceClient client;
          final host = HostRepository(
            MemorySecrets(),
            clientFactory: (connection, _, _) =>
                client = _ResourceClient(connection, count: 26),
          );
          await host.connect('https://resources.example.test');
          final controller = ConversationController(host, testSession());
          await controller.initialize();
          client.ready();

          final navKey = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            _app(
              Navigator(
                key: navKey,
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('Root')),
                ),
              ),
              textScale: 1.5,
              platform: TargetPlatform.iOS,
              padding: const EdgeInsets.only(top: 59, bottom: 34),
              reduceTransparency: opaque,
            ),
          );
          await tester.pumpAndSettle();
          navKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => ResourcePicker(controller: controller),
            ),
          );
          await tester.pumpAndSettle();

          for (var i = 0; i < 30; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();
            if (focusMatchesText('File 16')) break;
          }
          expect(focusMatchesText('File 16'), isTrue, reason: label);

          final scrollable = tester.state<ScrollableState>(
            find.byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.vertical,
            ),
          );
          final position = scrollable.position;
          expect(position.pixels, greaterThan(300), reason: label);

          // Deliver iOS status bar scroll-to-top and advance past 1000ms animation.
          await triggerStatusBarTap();
          for (var i = 0; i < 66; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          await tester.pumpAndSettle();
          expect(position.pixels, closeTo(0, 0.5), reason: label);

          // Wait 2 seconds, then select visible File 5 -> must NOT jump back to File 16.
          await tester.pump(const Duration(seconds: 2));
          final barTopBeforeSelect = tester
              .getRect(find.byType(SelectionBar))
              .top;
          final file5 = find.byKey(const ValueKey('resource-r5'));
          expect(file5, findsOneWidget, reason: label);
          await tester.tap(file5);
          await tester.pumpAndSettle();

          final barTopAfterSelect = tester
              .getRect(find.byType(SelectionBar))
              .top;
          expect(
            barTopAfterSelect,
            lessThan(barTopBeforeSelect),
            reason: '$label: selecting File 5 must visibly grow SelectionBar',
          );
          expect(
            find.descendant(
              of: find.byType(SelectionBar),
              matching: find.textContaining('File 5'),
            ),
            findsOneWidget,
            reason: '$label: SelectionBar detail must show selected File 5',
          );
          expect(
            position.pixels,
            closeTo(0, 0.5),
            reason:
                '$label: first selection after status-bar scroll-to-top must stay at top (after=${position.pixels})',
          );
          final edge = tester.widget<AppScrollEdgeEffect>(
            find.byType(AppScrollEdgeEffect),
          );
          expect(
            tester.getRect(file5).top,
            greaterThanOrEqualTo(edge.top - 0.5),
            reason: '$label: File 5 must remain below top bar',
          );

          // Moving focus via Shift+Tab resumes normal focus reveal.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pumpAndSettle();
          expect(focusMatchesText('File 15'), isTrue, reason: label);
          final focusBox =
              FocusManager.instance.primaryFocus!.context!.findRenderObject()!
                  as RenderBox;
          final focusRect = focusBox.localToGlobal(Offset.zero) & focusBox.size;
          final edgeAfter = tester.widget<AppScrollEdgeEffect>(
            find.byType(AppScrollEdgeEffect),
          );
          expect(
            focusRect.bottom,
            lessThanOrEqualTo(844 - edgeAfter.bottom + 0.5),
            reason: '$label: Shift+Tab should reveal File 15',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          controller.dispose();
          host.dispose();
        }

        // Programmatic animateTo control (no user gesture / status bar tap):
        // bottom bar growth still reveals the focused row.
        _setPhoneViewport(tester, size: const Size(390, 844));
        late _ResourceClient progClient;
        final progHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              progClient = _ResourceClient(connection, count: 26),
        );
        await progHost.connect('https://resources.example.test');
        final progController = ConversationController(progHost, testSession());
        await progController.initialize();
        progClient.ready();
        final progNav = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          _app(
            Navigator(
              key: progNav,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('Root')),
              ),
            ),
            textScale: 1.5,
            platform: TargetPlatform.iOS,
            padding: const EdgeInsets.only(top: 59, bottom: 34),
            reduceTransparency: true,
          ),
        );
        await tester.pumpAndSettle();
        progNav.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => ResourcePicker(controller: progController),
          ),
        );
        await tester.pumpAndSettle();
        for (var i = 0; i < 30; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          if (focusMatchesText('File 16')) break;
        }
        final progScrollable = tester.state<ScrollableState>(
          find.byWidgetPredicate(
            (w) => w is Scrollable && w.axis == Axis.vertical,
          ),
        );
        progScrollable.position.animateTo(
          0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
        await tester.pumpAndSettle();
        expect(progScrollable.position.pixels, closeTo(0, 0.5));
        await tester.tap(find.byKey(const ValueKey('resource-r5')));
        await tester.pumpAndSettle();
        expect(progScrollable.position.pixels, greaterThan(300));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        progController.dispose();
        progHost.dispose();

        // No-op status bar tap when already at pixels == 0 must not lock
        // subsequent SelectionBar focus reveal.
        _setPhoneViewport(tester, size: const Size(390, 860));
        late _ResourceClient noopClient;
        final noopHost = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              noopClient = _ResourceClient(connection, count: 26),
        );
        await noopHost.connect('https://resources.example.test');
        final noopController = ConversationController(noopHost, testSession());
        await noopController.initialize();
        noopClient.ready();
        final noopNav = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          _app(
            Navigator(
              key: noopNav,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('Root')),
              ),
            ),
            textScale: 1.5,
            platform: TargetPlatform.iOS,
            padding: const EdgeInsets.only(top: 59, bottom: 34),
            reduceTransparency: true,
          ),
        );
        await tester.pumpAndSettle();
        noopNav.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => ResourcePicker(controller: noopController),
          ),
        );
        await tester.pumpAndSettle();
        for (var i = 0; i < 30; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          if (focusMatchesText('File 9')) break;
        }
        final noopScrollable = tester.state<ScrollableState>(
          find.byWidgetPredicate(
            (w) => w is Scrollable && w.axis == Axis.vertical,
          ),
        );
        expect(noopScrollable.position.pixels, closeTo(0, 0.5));
        await triggerStatusBarTap();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        final noopBarRect = tester.getRect(find.byType(SelectionBar));
        final noopFocusBox =
            FocusManager.instance.primaryFocus!.context!.findRenderObject()!
                as RenderBox;
        final noopFocusRect =
            noopFocusBox.localToGlobal(Offset.zero) & noopFocusBox.size;
        expect(
          noopFocusRect.bottom,
          lessThanOrEqualTo(noopBarRect.top + 0.5),
          reason:
              'no-op status-bar tap at top must not suppress SelectionBar reveal',
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        noopController.dispose();
        noopHost.dispose();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'boundary no-op upward scroll keys at top do not suppress subsequent SelectionBar or text-scale focus reveal',
    (tester) async {
      bool focusMatchesText(String needle) {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return false;
        var matched = false;
        void visit(Element el) {
          if (matched) return;
          final w = el.widget;
          if (w is Text && w.data == needle) {
            matched = true;
            return;
          }
          el.visitChildren(visit);
        }
        (ctx as Element).visitChildren(visit);
        return matched;
      }

      for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
        debugDefaultTargetPlatformOverride = platform;
        try {
          for (final keyKind in ['pageUp', 'modArrowUp', 'wheelUp']) {
            final label = '$platform/$keyKind/fixedScale';
            _setPhoneViewport(tester, size: const Size(390, 860));
            late _ResourceClient client;
            final host = HostRepository(
              MemorySecrets(),
              clientFactory: (connection, _, _) =>
                  client = _ResourceClient(connection, count: 26),
            );
            await host.connect('https://resources.example.test');
            final controller = ConversationController(host, testSession());
            await controller.initialize();
            client.ready();

            final navKey = GlobalKey<NavigatorState>();
            await tester.pumpWidget(
              _app(
                Navigator(
                  key: navKey,
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(body: Text('Root')),
                  ),
                ),
                textScale: 1.5,
                platform: platform,
                padding: const EdgeInsets.only(top: 59, bottom: 34),
                reduceTransparency: true,
              ),
            );
            await tester.pumpAndSettle();
            navKey.currentState!.push(
              MaterialPageRoute<void>(
                builder: (_) => ResourcePicker(controller: controller),
              ),
            );
            await tester.pumpAndSettle();

            for (var i = 0; i < 30; i++) {
              await tester.sendKeyEvent(LogicalKeyboardKey.tab);
              await tester.pumpAndSettle();
              if (focusMatchesText('File 9')) break;
            }
            expect(focusMatchesText('File 9'), isTrue, reason: label);

            final scrollable = tester.state<ScrollableState>(
              find.byWidgetPredicate(
                (w) => w is Scrollable && w.axis == Axis.vertical,
              ),
            );
            expect(scrollable.position.pixels, closeTo(0, 0.5), reason: label);

            // Press upward scroll key or wheel up while already at top (0 displacement).
            if (keyKind == 'pageUp') {
              await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
            } else if (keyKind == 'wheelUp') {
              tester.binding.handlePointerEvent(
                PointerScrollEvent(
                  position: tester.getCenter(find.byType(ListView)),
                  scrollDelta: const Offset(0, -40),
                ),
              );
            } else {
              final mod = platform == TargetPlatform.iOS
                  ? LogicalKeyboardKey.metaLeft
                  : LogicalKeyboardKey.controlLeft;
              await tester.sendKeyDownEvent(mod);
              await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
              await tester.sendKeyUpEvent(mod);
            }
            await tester.pumpAndSettle();
            expect(scrollable.position.pixels, closeTo(0, 0.5), reason: label);

            // Press Space to select File 9 -> SelectionBar grows -> File 9
            // must STILL be revealed above the taller SelectionBar!
            final barTopBefore = tester.getRect(find.byType(SelectionBar)).top;
            await tester.sendKeyEvent(LogicalKeyboardKey.space);
            await tester.pumpAndSettle();

            final barRect = tester.getRect(find.byType(SelectionBar));
            expect(
              barRect.top,
              lessThan(barTopBefore),
              reason: '$label: selecting File 9 must visibly grow SelectionBar',
            );
            expect(
              find.descendant(
                of: find.byType(SelectionBar),
                matching: find.textContaining('File 9'),
              ),
              findsOneWidget,
              reason: '$label: SelectionBar detail must show File 9',
            );
            final edge = tester.widget<AppScrollEdgeEffect>(
              find.byType(AppScrollEdgeEffect),
            );
            final focusBox =
                FocusManager.instance.primaryFocus!.context!.findRenderObject()!
                    as RenderBox;
            final focusRect =
                focusBox.localToGlobal(Offset.zero) & focusBox.size;
            expect(
              focusRect.bottom,
              lessThanOrEqualTo(
                math.min(barRect.top, 860 - edge.bottom) + 0.5,
              ),
              reason:
                  '$label: no-op upward key at top must not block bottom-bar reveal ($focusRect, barTop=${barRect.top})',
            );

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
            controller.dispose();
            host.dispose();
          }

          // Text scale 1.0x -> 2.0x after no-op PageUp at top still reveals File 9.
          _setPhoneViewport(tester, size: const Size(390, 844));
          late _ResourceClient scaleClient;
          final scaleHost = HostRepository(
            MemorySecrets(),
            clientFactory: (connection, _, _) =>
                scaleClient = _ResourceClient(connection, count: 26),
          );
          await scaleHost.connect('https://resources.example.test');
          final scaleController = ConversationController(
            scaleHost,
            testSession(),
          );
          await scaleController.initialize();
          scaleClient.ready();

          final scaleNotifier = ValueNotifier<double>(1.0);
          final navKey = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            ValueListenableBuilder<double>(
              valueListenable: scaleNotifier,
              builder: (_, scale, _) => _app(
                Navigator(
                  key: navKey,
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(body: Text('Root')),
                  ),
                ),
                textScale: scale,
                platform: platform,
                padding: const EdgeInsets.only(top: 59, bottom: 34),
                reduceTransparency: true,
              ),
            ),
          );
          await tester.pumpAndSettle();
          navKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => ResourcePicker(controller: scaleController),
            ),
          );
          await tester.pumpAndSettle();
          for (var i = 0; i < 30; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();
            if (focusMatchesText('File 9')) break;
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
          await tester.pumpAndSettle();

          final barTopAt1x = tester.getRect(find.byType(SelectionBar)).top;
          scaleNotifier.value = 2.0;
          await tester.pumpAndSettle();
          final barRect = tester.getRect(find.byType(SelectionBar));
          expect(
            barRect.top,
            lessThan(barTopAt1x),
            reason: '$platform/textScale: 1x->2x must visibly grow SelectionBar',
          );
          final focusBox =
              FocusManager.instance.primaryFocus!.context!.findRenderObject()!
                  as RenderBox;
          final focusRect = focusBox.localToGlobal(Offset.zero) & focusBox.size;
          expect(
            focusRect.bottom,
            lessThanOrEqualTo(barRect.top + 0.5),
            reason:
                '$platform/textScale: no-op PageUp at top must not block 1x->2x reveal ($focusRect, barTop=${barRect.top})',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          scaleNotifier.dispose();
          scaleController.dispose();
          scaleHost.dispose();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }
    },
  );

  testWidgets(
    'zero-displacement gestures in any direction do not lock focus reveal, '
    'while real vertical pan-zoom and Shift+horizontal wheel still preserve scroll',
    (tester) async {
      bool focusMatchesText(String needle) {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return false;
        var matched = false;
        void visit(Element el) {
          if (matched) return;
          final w = el.widget;
          if (w is Text && w.data == needle) {
            matched = true;
            return;
          }
          el.visitChildren(visit);
        }
        (ctx as Element).visitChildren(visit);
        return matched;
      }

      var panZoomDevice = 700;
      Future<void> dispatchPanZoom(
        Offset origin,
        Offset totalPan, {
        int steps = 4,
      }) async {
        final device = ++panZoomDevice;
        tester.binding.handlePointerEvent(
          PointerPanZoomStartEvent(position: origin, device: device),
        );
        final step = totalPan / steps.toDouble();
        var acc = Offset.zero;
        for (var i = 0; i < steps; i++) {
          acc += step;
          tester.binding.handlePointerEvent(
            PointerPanZoomUpdateEvent(
              position: origin,
              device: device,
              pan: acc,
              panDelta: step,
            ),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        tester.binding.handlePointerEvent(
          PointerPanZoomEndEvent(position: origin, device: device),
        );
        await tester.pumpAndSettle();
      }

      for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
        debugDefaultTargetPlatformOverride = platform;
        try {
          final zeroGestures = [
            'horiz-swipe',
            'horiz-swipe-drift',
            'horiz-pan-zoom',
            'shift-vertical-wheel',
            if (platform == TargetPlatform.android) 'top-overscroll-pull',
          ];

          for (final gestureKind in zeroGestures) {
            for (final mode in ['fixed-select', 'scale-growth']) {
              final label = '$platform/$gestureKind/$mode';
              _setPhoneViewport(
                tester,
                size: mode == 'fixed-select'
                    ? const Size(390, 860)
                    : const Size(390, 844),
              );
              late _ResourceClient client;
              final host = HostRepository(
                MemorySecrets(),
                clientFactory: (connection, _, _) =>
                    client = _ResourceClient(connection, count: 26),
              );
              await host.connect('https://resources.example.test');
              final controller = ConversationController(host, testSession());
              await controller.initialize();
              client.ready();

              final scaleNotifier = ValueNotifier<double>(
                mode == 'fixed-select' ? 1.5 : 1.0,
              );
              final navKey = GlobalKey<NavigatorState>();
              await tester.pumpWidget(
                ValueListenableBuilder<double>(
                  valueListenable: scaleNotifier,
                  builder: (_, scale, _) => _app(
                    Navigator(
                      key: navKey,
                      onGenerateRoute: (_) => MaterialPageRoute<void>(
                        builder: (_) => const Scaffold(body: Text('Root')),
                      ),
                    ),
                    textScale: scale,
                    platform: platform,
                    padding: const EdgeInsets.only(top: 59, bottom: 34),
                    reduceTransparency: true,
                  ),
                ),
              );
              await tester.pumpAndSettle();
              navKey.currentState!.push(
                MaterialPageRoute<void>(
                  builder: (_) => ResourcePicker(controller: controller),
                ),
              );
              await tester.pumpAndSettle();

              for (var i = 0; i < 30; i++) {
                await tester.sendKeyEvent(LogicalKeyboardKey.tab);
                await tester.pumpAndSettle();
                if (focusMatchesText('File 9')) break;
              }
              expect(focusMatchesText('File 9'), isTrue, reason: label);

              final scrollable = tester.state<ScrollableState>(
                find.byWidgetPredicate(
                  (w) => w is Scrollable && w.axis == Axis.vertical,
                ),
              );
              expect(scrollable.position.pixels, closeTo(0, 0.5), reason: label);
              final file4Center = tester.getCenter(
                find.byKey(const ValueKey('resource-r4')),
              );

              switch (gestureKind) {
                case 'horiz-swipe':
                  final finger = await tester.startGesture(file4Center);
                  await tester.pump(const Duration(milliseconds: 35));
                  await finger.moveBy(const Offset(-22, 0));
                  await tester.pump(const Duration(milliseconds: 140));
                  await finger.up();
                  await tester.pumpAndSettle();
                case 'horiz-swipe-drift':
                  final finger = await tester.startGesture(file4Center);
                  await tester.pump(const Duration(milliseconds: 35));
                  await finger.moveBy(const Offset(-30, 1));
                  await tester.pump(const Duration(milliseconds: 35));
                  await finger.moveBy(const Offset(-30, 1));
                  await tester.pump(const Duration(milliseconds: 140));
                  await finger.up();
                  await tester.pumpAndSettle();
                case 'horiz-pan-zoom':
                  await dispatchPanZoom(file4Center, const Offset(-40, 0));
                case 'shift-vertical-wheel':
                  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
                  tester.binding.handlePointerEvent(
                    PointerScrollEvent(
                      position: file4Center,
                      kind: PointerDeviceKind.mouse,
                      scrollDelta: const Offset(0, 48),
                    ),
                  );
                  await tester.pumpAndSettle();
                  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
                  await tester.pumpAndSettle();
                case 'top-overscroll-pull':
                  final finger = await tester.startGesture(file4Center);
                  await tester.pump(const Duration(milliseconds: 35));
                  await finger.moveBy(const Offset(0, 60));
                  await tester.pump(const Duration(milliseconds: 140));
                  await finger.up();
                  await tester.pumpAndSettle();
              }

              await tester.pump(const Duration(seconds: 2));
              expect(scrollable.position.pixels, closeTo(0, 0.5), reason: label);
              expect(focusMatchesText('File 9'), isTrue, reason: label);

              final barTopBefore = tester
                  .getRect(find.byType(SelectionBar))
                  .top;
              if (mode == 'fixed-select') {
                await tester.sendKeyEvent(LogicalKeyboardKey.space);
                await tester.pumpAndSettle();
                expect(
                  find.descendant(
                    of: find.byType(SelectionBar),
                    matching: find.textContaining('File 9'),
                  ),
                  findsOneWidget,
                  reason: '$label: Space must select File 9',
                );
              } else {
                scaleNotifier.value = 2.0;
                await tester.pumpAndSettle();
              }

              final barRect = tester.getRect(find.byType(SelectionBar));
              expect(
                barRect.top,
                lessThan(barTopBefore),
                reason: '$label: SelectionBar must grow',
              );
              final focusBox =
                  FocusManager.instance.primaryFocus!.context!
                          .findRenderObject()!
                      as RenderBox;
              final focusRect =
                  focusBox.localToGlobal(Offset.zero) & focusBox.size;
              expect(
                focusRect.bottom,
                lessThanOrEqualTo(barRect.top + 0.5),
                reason:
                    '$label: zero-displacement gesture must not lock focus reveal ($focusRect, barTop=${barRect.top})',
              );

              await tester.pumpWidget(const SizedBox.shrink());
              await tester.pumpAndSettle();
              scaleNotifier.dispose();
              controller.dispose();
              host.dispose();
            }
          }

          // Positive controls: real vertical pan-zoom and Shift+horizontal
          // mouse wheel (which Flutter axis-flips to vertical scroll) DO
          // preserve the user's scrolled position across SelectionBar growth.
          for (final realKind in ['vertical-pan-zoom', 'shift-horiz-wheel']) {
            final label = '$platform/$realKind';
            _setPhoneViewport(tester, size: const Size(390, 844));
            late _ResourceClient client;
            final host = HostRepository(
              MemorySecrets(),
              clientFactory: (connection, _, _) =>
                  client = _ResourceClient(connection, count: 26),
            );
            await host.connect('https://resources.example.test');
            final controller = ConversationController(host, testSession());
            await controller.initialize();
            client.ready();
            final navKey = GlobalKey<NavigatorState>();
            await tester.pumpWidget(
              _app(
                Navigator(
                  key: navKey,
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(body: Text('Root')),
                  ),
                ),
                textScale: 1.5,
                platform: platform,
                padding: const EdgeInsets.only(top: 59, bottom: 34),
                reduceTransparency: true,
              ),
            );
            await tester.pumpAndSettle();
            navKey.currentState!.push(
              MaterialPageRoute<void>(
                builder: (_) => ResourcePicker(controller: controller),
              ),
            );
            await tester.pumpAndSettle();
            for (var i = 0; i < 30; i++) {
              await tester.sendKeyEvent(LogicalKeyboardKey.tab);
              await tester.pumpAndSettle();
              if (focusMatchesText('File 16')) break;
            }
            expect(focusMatchesText('File 16'), isTrue, reason: label);
            final scrollable = tester.state<ScrollableState>(
              find.byWidgetPredicate(
                (w) => w is Scrollable && w.axis == Axis.vertical,
              ),
            );
            final beforePixels = scrollable.position.pixels;
            final center = tester.getCenter(find.byType(ListView));
            if (realKind == 'vertical-pan-zoom') {
              await dispatchPanZoom(center, const Offset(0, 180));
            } else {
              await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
              tester.binding.handlePointerEvent(
                PointerScrollEvent(
                  position: center,
                  kind: PointerDeviceKind.mouse,
                  scrollDelta: const Offset(-180, 0),
                ),
              );
              await tester.pumpAndSettle();
              await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
              await tester.pumpAndSettle();
            }
            await tester.pump(const Duration(seconds: 2));
            final manualPixels = scrollable.position.pixels;
            expect(manualPixels, lessThan(beforePixels - 100), reason: label);
            final barTopBefore = tester.getRect(find.byType(SelectionBar)).top;
            await tester.tap(find.byKey(const ValueKey('resource-r5')));
            await tester.pumpAndSettle();
            expect(
              tester.getRect(find.byType(SelectionBar)).top,
              lessThan(barTopBefore),
              reason: label,
            );
            expect(
              scrollable.position.pixels,
              closeTo(manualPixels, 0.5),
              reason: '$label: real vertical scroll must stay put across bar growth',
            );

            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpAndSettle();
            controller.dispose();
            host.dispose();
          }
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }
    },
  );
}
