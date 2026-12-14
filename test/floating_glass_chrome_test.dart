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
import 'package:flutter/material.dart';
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
  EdgeInsets padding = const EdgeInsets.only(top: 59, bottom: 34),
}) => MaterialApp(
  theme: buildAppTheme(brightness),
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
    ),
    child: LiquidGlassTheme(
      data: LiquidGlassThemeData(reduceTransparency: reduceTransparency),
      child: child!,
    ),
  ),
  home: home,
);

void _setPhoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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
    'SearchScreen floats search dock over results list with progressive bottom edge',
    (tester) async {
      _setPhoneViewport(tester);
      final client = ContentClient();
      final host = contentHost(client);
      addTearDown(host.dispose);

      await tester.pumpWidget(
        _app(SearchView(host: host, fullTextOnly: false)),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('search-query')),
        'Session',
      );
      await tester.pumpAndSettle();

      final dockRect = tester.getRect(find.byKey(const ValueKey('search-query')));
      final listFinder = find.byType(ListView);
      if (listFinder.evaluate().isNotEmpty) {
        final listRect = tester.getRect(listFinder.first);
        expect(listRect.bottom, greaterThanOrEqualTo(dockRect.bottom - 1));
      }
      final edge = tester.widget<LiquidGlassScrollEdgeEffect>(
        find.byType(LiquidGlassScrollEdgeEffect),
      );
      expect(edge.bottom, greaterThan(0));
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
}
