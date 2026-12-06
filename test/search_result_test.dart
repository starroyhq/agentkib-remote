import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/history/history_search_screen.dart';
import 'package:agentkib_remote/search/search_screen.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

import 'files_history_screen_test.dart' show shell;
import 'files_test_support.dart';

HistoryLocatedRecord _record(String id, String text) =>
    HistoryLocatedRecord.fromJson({
      'location': contentLocation(id).json,
      'content': text,
      'contentHash': sha256.convert(utf8.encode(text)).toString(),
      'title': 'Synthetic conversation',
      'agent': 'codex',
      'kind': 'assistant',
      'workspaceId': 'workspace-a',
      if (id != 'before') 'before': contentLocation('before').json,
    });

ContentClient _client(Map<String, String> records) {
  final client = ContentClient();
  client.searchHistory = (query) async => HistorySearchResult.fromJson({
    'hits': [
      for (final id in records.keys)
        if (id != 'before') contentHit(id).json,
    ],
    'status': contentStatus().json,
  });
  client.locateHistory = (location) async =>
      _record(location.recordId, records[location.recordId]!);
  return client;
}

Future<void> _search(WidgetTester tester) async {
  final field = find.byWidgetPredicate(
    (widget) =>
        widget is TextField && widget.textInputAction == TextInputAction.search,
  );
  await tester.enterText(field, 'Hello');
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a result steps to the next one and back', (tester) async {
    final client = _client({
      'record-a': 'Hello first',
      'record-b': 'Hello second',
      'before': 'Earlier context',
    });
    final host = contentHost(client);
    await tester.pumpWidget(
      shell(HistorySearchScreen(host: host, selectReference: true)),
    );
    await tester.pumpAndSettle();
    await _search(tester);
    expect(find.text('Matching messages  2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('search-hit:0')));
    await tester.pumpAndSettle();
    expect(find.text('Result 1 of 2 · Codex'), findsOneWidget);
    expect(find.text('Hello first'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Result 2 of 2 · Codex'), findsOneWidget);
    expect(find.text('Hello second'), findsOneWidget);

    // A nearby record leaves the results; "Previous" returns to the result.
    await tester.tap(find.bySemanticsLabel('Nearby records'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Previous record'));
    await tester.pumpAndSettle();
    expect(find.text('Earlier context'), findsOneWidget);
    expect(find.textContaining('Result'), findsNothing);
    await tester.tap(find.text('Previous'));
    await tester.pumpAndSettle();
    expect(find.text('Result 2 of 2 · Codex'), findsOneWidget);
    expect(find.text('Hello second'), findsOneWidget);

    await tester.tap(find.text('Previous'));
    await tester.pumpAndSettle();
    expect(find.text('Hello first'), findsOneWidget);
    // Not choosing a passage to quote: the conversation is not linked.
    expect(
      find.byKey(const ValueKey('record-open-conversation')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });

  testWidgets('the selection size is shown and capped at 8 KiB', (
    tester,
  ) async {
    final long = 'Hello ${'x' * 9000}';
    final client = _client({'record-a': 'Hello 😀 world', 'record-b': long});
    final host = contentHost(client);
    await tester.pumpWidget(
      shell(HistorySearchScreen(host: host, selectReference: true)),
    );
    await tester.pumpAndSettle();
    await _search(tester);
    await tester.tap(find.byKey(const ValueKey('search-hit:0')));
    await tester.pumpAndSettle();
    final quote = find.byWidgetPredicate(
      (widget) => widget is LiquidGlassButton && widget.id == 'record-quote',
    );
    expect(tester.widget<LiquidGlassButton>(quote).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('record-select-all')));
    await tester.pump();
    // Characters as people read them: the emoji counts once.
    expect(find.text('13 characters selected, up to 8 KiB'), findsOneWidget);
    expect(tester.widget<LiquidGlassButton>(quote).onPressed, isNotNull);

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('record-select-all')));
    await tester.pump();
    expect(find.text('The selection is over 8 KiB'), findsOneWidget);
    expect(tester.widget<LiquidGlassButton>(quote).onPressed, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });

  testWidgets('full text lists matching titles and links the conversation', (
    tester,
  ) async {
    final client = _client({'record-a': 'Hello first'});
    final host = contentHost(client)
      ..catalog = ConversationCatalog.fromJson({
        'workspaces': [
          {'id': 'workspace-a', 'name': 'Workspace'},
        ],
        'sessions': [
          {
            'id': 'session-a',
            'workspace_id': 'workspace-a',
            'agent': 'codex',
            'title': 'Hello world plan',
            'availability': 'readable',
            'pendingInteraction': true,
          },
        ],
      });
    await tester.pumpWidget(shell(SearchView(host: host)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full text'));
    await tester.pumpAndSettle();
    await _search(tester);
    expect(find.text('Matching conversations  1'), findsOneWidget);
    expect(find.text('Needs you'), findsOneWidget);
    expect(find.text('Matching messages  1'), findsOneWidget);
    expect(
      find.text('Indexed 1 of 2 conversations; the rest can’t be searched yet'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('search-hit:0')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('record-open-conversation')),
      findsOneWidget,
    );
    // Searching from the tab bar has no conversation to quote into.
    expect(find.byKey(const ValueKey('record-select-all')), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is LiquidGlassButton && widget.id == 'record-quote',
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });
}
