import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/files/files_screen.dart';
import 'package:agentkib_remote/history/history_search_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'files_test_support.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

Widget shell(
  Widget home, {
  Locale locale = const Locale('en'),
  double scale = 1,
}) => MaterialApp(
  locale: locale,
  supportedLocales: const [
    Locale('en'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    Locale('ja'),
  ],
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: home,
);
void main() {
  for (final locale in [
    const Locale('en'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    const Locale('ja'),
  ]) {
    testWidgets('files and history render in $locale on a compact display', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = ContentClient();
      final host = contentHost(client);
      await tester.pumpWidget(
        shell(
          FilesScreen(
            host: host,
            workspaceId: 'workspace-a',
            sessionId: 'session-a',
          ),
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      // Changes come first; the workspace's files are the last segment.
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('files-tabs')),
          matching: find.text(lookupAppLocalizations(locale).directory),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('report.txt'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        shell(HistorySearchScreen(host: host), locale: locale),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LiquidGlassSearchField), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    });
  }
  testWidgets('history filters apply from the sheet and clear from chips', (
    tester,
  ) async {
    final client = ContentClient();
    final queries = <HistorySearchQuery>[];
    client.searchHistory = (query) async {
      queries.add(query);
      return HistorySearchResult.fromJson({
        'hits': [contentHit().json],
        'status': contentStatus().json,
      });
    };
    final host = contentHost(client);
    await tester.pumpWidget(shell(HistorySearchScreen(host: host)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(LiquidGlassSearchField), 'Hello');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(queries.last.workspaceIds, isNull);
    expect(queries.last.archived, false);
    expect(find.text('Filter'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('search-filters')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('filter-workspace')));
    await tester.pumpAndSettle();
    // The menu is the newest route, so its row is the last match.
    await tester.tap(find.text('Workspace').last);
    await tester.pumpAndSettle();
    expect(queries.last.workspaceIds, ['workspace-a']);
    await tester.tap(find.byKey(const ValueKey('filter-agent')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Codex').last);
    await tester.pumpAndSettle();
    expect(queries.last.agents, ['codex']);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(find.text('Filter · 2'), findsOneWidget);
    expect(find.text('Workspace: Workspace'), findsOneWidget);
    expect(find.text('Agent: Codex'), findsOneWidget);
    expect(find.text('Message type: All'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chip-workspace')));
    await tester.pumpAndSettle();
    expect(find.text('Workspace: Workspace'), findsNothing);
    expect(find.text('Filter · 1'), findsOneWidget);
    expect(queries.last.workspaceIds, isNull);
    expect(queries.last.agents, ['codex']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });

  testWidgets('history filters close when the host is revoked', (tester) async {
    final client = ContentClient();
    final host = contentHost(client);
    await tester.pumpWidget(shell(HistorySearchScreen(host: host)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('search-filters')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('filter-agent')));
    await tester.pumpAndSettle();
    expect(find.text('Codex'), findsOneWidget);
    client.identity = contentAccess(approved: false);
    host.synchronizeAccess();
    await tester.pumpAndSettle();
    expect(find.text('Codex'), findsNothing);
    expect(find.byKey(const ValueKey('filter-agent')), findsNothing);
    expect(find.byType(LiquidGlassSearchField), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });

  testWidgets(
    'history selection returns only a verified reference and clears on revocation',
    (tester) async {
      final client = ContentClient();
      final host = contentHost(client);
      HistoryReference? selected;
      await tester.pumpWidget(
        shell(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await Navigator.push<HistoryReference>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => HistorySearchScreen(
                        host: host,
                        selectReference: true,
                      ),
                    ),
                  );
                },
                child: const Text('open search'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(LiquidGlassSearchField), 'Hello');
      // Query validation enables the action on the next rendered frame.
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic conversation'));
      await tester.pumpAndSettle();
      expect(find.text(contentRecord().content), findsOneWidget);
      await tester.tap(find.text('Select all'));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.format_quote));
      await tester.pumpAndSettle();
      expect(selected!.start, 0);
      expect(selected!.end, contentRecord().content.length);
      await tester.tap(find.text('open search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(LiquidGlassSearchField), 'Hello');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('Synthetic conversation'), findsOneWidget);
      client.identity = contentAccess(approved: false);
      host.synchronizeAccess();
      await tester.pumpAndSettle();
      expect(find.text('Synthetic conversation'), findsNothing);
      expect(find.byType(LiquidGlassSearchField), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    },
  );
  testWidgets('file browser tolerates enlarged text on a narrow display', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = ContentClient();
    final host = contentHost(client);
    await tester.pumpWidget(
      shell(
        FilesScreen(
          host: host,
          workspaceId: 'workspace-a',
          sessionId: 'session-a',
        ),
        scale: 1.8,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });
}
