import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _SearchClient extends FakeHostClient {
  _SearchClient(super.connection, {bool historySearch = false}) : super() {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'historySearch': historySearch,
    });
  }

  @override
  Future<HistorySearchStatus> historyStatus() async => _status;

  @override
  Future<LiveState> live(String sessionId) async =>
      LiveState.fromJson({...state.json, 'sessionId': sessionId});

  @override
  Future<HistorySearchResult> historySearch(
    HistorySearchQuery query, {
    CancellationToken? cancellation,
  }) async => HistorySearchResult.fromJson({
    'hits': [
      {
        'location': {
          'sessionId': 'session-other',
          'recordId': 'record-1',
          'chunkId': 'chunk-1',
          'sourceRevision': 'source-1',
        },
        'workspaceId': 'workspace-test',
        'agent': 'claude',
        'title': 'Release notes draft',
        'kind': 'assistant',
        'snippet': 'Collect the notes for the release',
        'matchRanges': [
          [12, 17],
        ],
      },
    ],
    'status': _status.json,
  });

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': [
      testSession().json,
      {
        'id': 'session-other',
        'workspace_id': 'workspace-test',
        'agent': 'claude',
        'title': 'Release notes draft',
        'availability': 'readable',
      },
    ],
    'workspaces': [
      {'id': 'workspace-test', 'name': 'Synthetic'},
    ],
  });
}

final _status = HistorySearchStatus.fromJson({
  'enabled': true,
  'generation': 'index-1',
  'coverage': {'total': 2, 'ready': 1, 'building': 1},
});

Future<HostRepository> _mount(
  WidgetTester tester, {
  bool connected = true,
  bool historySearch = false,
}) async {
  final secrets = MemorySecrets();
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) =>
        _SearchClient(connection, historySearch: historySearch),
  );
  if (connected) {
    await host.connect('https://synthetic.example.test', name: 'Studio');
  }
  final preferences = Preferences()
    ..locale = const Locale('en')
    ..reduceTransparency = true
    ..reduceMotion = true;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        preferencesProvider.overrideWith((_) => preferences),
        hostProvider.overrideWith((_) => host),
      ],
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  return host;
}

final _search = find.descendant(
  of: find.byType(LiquidGlassTabBar),
  matching: find.byIcon(Icons.search),
);

void main() {
  testWidgets('inbox without a computer explains how to connect one', (
    tester,
  ) async {
    await _mount(tester, connected: false);
    expect(find.byKey(const ValueKey('onboarding-scan')), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-manual')), findsOneWidget);
    expect(find.byKey(const ValueKey('computer-switcher')), findsNothing);
    expect(_search, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a connected inbox scopes its status and opens the computer switcher',
    (tester) async {
      await _mount(tester);
      expect(find.text('All caught up'), findsNothing);
      expect(find.byKey(const ValueKey('inbox-status')), findsOneWidget);
      expect(
        find.text('No pending items found in the checked conversations'),
        findsOneWidget,
      );
      final switcher = find.byKey(const ValueKey('computer-switcher'));
      expect(switcher, findsOneWidget);
      expect(
        find.descendant(of: switcher, matching: find.text('Studio')),
        findsOneWidget,
      );
      await tester.tap(switcher);
      await tester.pumpAndSettle();
      expect(find.text('Switch computer'), findsWidgets);
      expect(find.textContaining('Current'), findsOneWidget);
      expect(find.byKey(const ValueKey('switcher-address')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('switcher-address')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('computer-address')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('search filters conversation titles on the current computer', (
    tester,
  ) async {
    await _mount(tester);
    await tester.tap(_search);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('search-query')), 'notes');
    await tester.pumpAndSettle();
    expect(find.text('Release notes draft'), findsOneWidget);
    expect(find.text('Synthetic conversation'), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('search-query')), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('Release notes draft'), findsNothing);
    expect(find.byKey(const ValueKey('search-no-titles')), findsOneWidget);
    expect(find.text('No conversation titles match'), findsOneWidget);
    // Clearing the search empties the field and returns to the hint.
    await tester.tap(find.byKey(const ValueKey('search-clear-titles')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('search-no-titles')), findsNothing);
    expect(
      tester
          .widget<TextField>(
            find.descendant(
              of: find.byKey(const ValueKey('search-query')),
              matching: find.byType(TextField),
            ),
          )
          .controller!
          .text,
      isEmpty,
    );
    expect(
      find.descendant(
        of: find.byType(EmptyState),
        matching: find.text('Search conversation titles'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a computer that ended access offers pairing again', (
    tester,
  ) async {
    final host = await _mount(tester);
    (host.client! as FakeHostClient).identity = Access.fromJson({
      'status': 'ended',
    });
    host.synchronizeAccess();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('computer-revoked')), findsOneWidget);
    expect(
      find.text('This device\'s access to this computer has ended'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('computer-revoked-pair')), findsOneWidget);
    expect(find.byKey(const ValueKey('computer-revoked-scan')), findsOneWidget);
    expect(find.text('All caught up'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('computer-switcher')),
        matching: find.textContaining('Revoked'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a changed query hides the previous hits before debounce', (
    tester,
  ) async {
    await _mount(tester, historySearch: true);
    await tester.tap(_search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full text'));
    await tester.pumpAndSettle();
    final query = find.byKey(const ValueKey('search-query'));
    final hit = find.byKey(const ValueKey('search-hit:0'));
    await tester.enterText(query, 'notes');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(hit, findsOneWidget);
    await tester.enterText(query, 'different');
    await tester.pump();
    expect(hit, findsNothing);
  });

  for (final historySearch in [false, true]) {
    testWidgets('full text search follows the host gate ($historySearch)', (
      tester,
    ) async {
      await _mount(tester, historySearch: historySearch);
      await tester.tap(_search);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Full text'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('search-query')),
        'notes',
      );
      // Full text is searched once typing pauses.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      final disabled = find.byKey(const ValueKey('search-full-text-disabled'));
      expect(disabled, historySearch ? findsNothing : findsOneWidget);
      if (!historySearch) {
        expect(tester.widget<LiquidGlassButton>(disabled).onPressed, isNull);
      }
      // Titles match either way; messages only when the computer allows.
      expect(
        find.byKey(const ValueKey('search-session:session-other')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('search-hit:0')),
        historySearch ? findsOneWidget : findsNothing,
      );
      expect(
        find.text(
          'Indexed 1 of 2 conversations; the rest can’t be searched yet',
        ),
        historySearch ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
