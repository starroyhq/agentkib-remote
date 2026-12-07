import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/app_sidebar.dart';
import 'package:agentkib_remote/conversations/catalog_overflow.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/conversations/read_state_repository.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_controller.dart';
import 'package:agentkib_remote/ui/adaptive_layout.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/session_row.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

JsonMap _sessionJson(
  String id, {
  String workspaceId = 'ws-a',
  required int minutesAgo,
  String? title,
  String agent = 'codex',
  bool pinned = false,
  bool archived = false,
  bool pendingInteraction = false,
  String? continuationStatus,
}) {
  final ts = DateTime.utc(2026, 12, 7, 12, 0).subtract(Duration(minutes: minutesAgo));
  return {
    'id': id,
    'title': title ?? 'Synthetic session $id',
    'workspace_id': workspaceId,
    'agent': agent,
    'availability': 'readable',
    'updated_at': ts.toIso8601String(),
    'pinned': pinned,
    'archived': archived,
    'pendingInteraction': pendingInteraction,
    if (continuationStatus != null)
      'continuation': {'status': continuationStatus},
  };
}

class _P17Client extends FakeHostClient {
  _P17Client(super.connection, this.sessions, this.workspaces, {this.unreadIds = const {}});

  final List<JsonMap> sessions;
  final List<JsonMap> workspaces;
  final Set<String> unreadIds;

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': sessions,
    'workspaces': workspaces,
  });
}

class _FixedInbox extends InboxController {
  _FixedInbox(super.host, this.ids);
  final Set<String> ids;

  @override
  Set<String> get waitingSessionIds => ids;
}

class _FixedReadState extends ReadStateRepository {
  _FixedReadState(super.host, this.unreadIds);
  final Set<String> unreadIds;

  @override
  ConversationReadState? state(String sessionId) => unreadIds.contains(sessionId)
      ? ConversationReadState.fromJson({'status': 'unread', 'unread': true})
      : null;
}

Future<ProviderContainer> _mountCatalog(
  WidgetTester tester, {
  required List<JsonMap> sessions,
  List<JsonMap>? workspaces,
  Set<String> waiting = const {},
  Set<String> unread = const {},
  Locale locale = const Locale('zh'),
  String? sidebarPath,
  String? selectedSessionId,
  bool asIpadSidebar = false,
  ProviderContainer? container,
}) async {
  tester.view.physicalSize = asIpadSidebar
      ? const Size(1024, 1366)
      : const Size(430, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final ws = workspaces ??
      [
        {'id': 'ws-a', 'name': 'pocket-ledger', 'path': '/ws/pocket-ledger'},
      ];

  final activeContainer = container ??
      await () async {
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) =>
              _P17Client(connection, sessions, ws, unreadIds: unread),
        );
        await host.connect('https://p17.example.test');
        return ProviderContainer(
          overrides: [
            hostProvider.overrideWith((_) => host),
            inboxProvider.overrideWith(
              (ref) => _FixedInbox(ref.watch(hostProvider.notifier), waiting),
            ),
            readStateProvider.overrideWith(
              (ref) => _FixedReadState(ref.watch(hostProvider.notifier), unread),
            ),
          ],
        );
      }();
  if (container == null) {
    addTearDown(activeContainer.dispose);
  }

  Widget body() {
    if (asIpadSidebar) {
      return AppSplitView(
        sidebar: AppSidebar(
          location: sidebarPath ?? '/conversation/${selectedSessionId ?? 's1'}',
          sessionId: selectedSessionId,
        ),
        child: const Scaffold(body: Center(child: Text('Detail pane'))),
      );
    }
    return Scaffold(
      body: CatalogScreen(
        sidebarPath: sidebarPath,
        selectedSessionId: selectedSessionId,
      ),
    );
  }

  final router = GoRouter(
    initialLocation: '/sessions',
    routes: [
      GoRoute(path: '/sessions', builder: (_, _) => body()),
      GoRoute(
        path: '/conversation/:id',
        builder: (_, _) => const Scaffold(body: Text('Conversation')),
      ),
      GoRoute(
        path: '/inbox',
        builder: (_, _) => const Scaffold(body: Text('Home')),
      ),
      GoRoute(
        path: '/account',
        builder: (_, _) => const Scaffold(body: Text('Account')),
      ),
      GoRoute(
        path: '/search',
        builder: (_, _) => const Scaffold(body: Text('Search')),
      ),
    ],
  );
  addTearDown(router.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: activeContainer,
      child: MaterialApp.router(
        routerConfig: router,
        theme: buildAppTheme(Brightness.light),
        locale: locale,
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
  return activeContainer;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('defaults to 5 sessions per project with trailing 显示更多 and omits button at <= 5', (
    tester,
  ) async {
    final sessions = [
      for (var i = 1; i <= 8; i++)
        _sessionJson('a$i', workspaceId: 'ws-a', minutesAgo: i),
      for (var i = 1; i <= 5; i++)
        _sessionJson('b$i', workspaceId: 'ws-b', minutesAgo: 20 + i),
    ];
    final workspaces = [
      {'id': 'ws-a', 'name': 'pocket-ledger', 'path': '/ws/pocket-ledger'},
      {'id': 'ws-b', 'name': 'trail-notes', 'path': '/ws/trail-notes'},
    ];

    await _mountCatalog(tester, sessions: sessions, workspaces: workspaces);

    for (var i = 1; i <= 5; i++) {
      expect(find.byKey(ValueKey('session:a$i')), findsOneWidget);
    }
    for (var i = 6; i <= 8; i++) {
      expect(find.byKey(ValueKey('session:a$i')), findsNothing);
    }
    final showMoreA = find.byKey(const ValueKey('catalog-show-more:ws-a'));
    expect(showMoreA, findsOneWidget);
    expect(
      find.descendant(of: showMoreA, matching: find.text('显示更多')),
      findsOneWidget,
    );

    // Project B has exactly 5 sessions -> all visible, no overflow button.
    for (var i = 1; i <= 5; i++) {
      expect(find.byKey(ValueKey('session:b$i')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('catalog-show-more:ws-b')), findsNothing);

    // Tapping 显示更多 expands all 8 rows and flips button to 收起.
    await tester.tap(showMoreA);
    await tester.pumpAndSettle();
    for (var i = 1; i <= 8; i++) {
      expect(find.byKey(ValueKey('session:a$i')), findsOneWidget);
    }
    expect(
      find.descendant(of: showMoreA, matching: find.text('收起')),
      findsOneWidget,
    );

    // Tapping 收起 returns to 5 rows.
    await tester.tap(showMoreA);
    await tester.pumpAndSettle();
    for (var i = 1; i <= 5; i++) {
      expect(find.byKey(ValueKey('session:a$i')), findsOneWidget);
    }
    for (var i = 6; i <= 8; i++) {
      expect(find.byKey(ValueKey('session:a$i')), findsNothing);
    }
  });

  testWidgets('keeps all pinned sessions visible even when more than 5 are pinned', (
    tester,
  ) async {
    final sixPinnedOnly = [
      for (var i = 1; i <= 6; i++)
        _sessionJson('p$i', minutesAgo: i, pinned: true),
    ];
    await _mountCatalog(tester, sessions: sixPinnedOnly);
    for (var i = 1; i <= 6; i++) {
      expect(find.byKey(ValueKey('session:p$i')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('catalog-show-more:ws-a')), findsNothing);

    final sixPinnedTwoRegular = [
      for (var i = 1; i <= 6; i++)
        _sessionJson('p$i', minutesAgo: 10 + i, pinned: true),
      _sessionJson('r1', minutesAgo: 1),
      _sessionJson('r2', minutesAgo: 2),
    ];
    await _mountCatalog(tester, sessions: sixPinnedTwoRegular);
    for (var i = 1; i <= 6; i++) {
      expect(find.byKey(ValueKey('session:p$i')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('session:r1')), findsNothing);
    expect(find.byKey(const ValueKey('session:r2')), findsNothing);
    expect(find.byKey(const ValueKey('catalog-show-more:ws-a')), findsOneWidget);
  });

  testWidgets('hidden waiting/running status lights overflow dot without reordering; unread does not', (
    tester,
  ) async {
    // Hidden #7 waiting -> amber dot on 显示更多, rows 1-5 unchanged.
    final waitingSessions = [
      for (var i = 1; i <= 8; i++)
        _sessionJson('w$i', minutesAgo: i, pendingInteraction: i == 7),
    ];
    final c1 = await _mountCatalog(tester, sessions: waitingSessions);
    for (var i = 1; i <= 5; i++) {
      expect(find.byKey(ValueKey('session:w$i')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('session:w7')), findsNothing);
    final showMore = find.byKey(const ValueKey('catalog-show-more:ws-a'));
    final waitingMark = tester.widget<StatusMark>(
      find.descendant(of: showMore, matching: find.byType(StatusMark)),
    );
    expect(waitingMark.tone, StatusTone.waiting);
    await tester.pumpWidget(const SizedBox.shrink());
    c1.dispose();

    // Hidden #7 running (no waiting) -> blue running ring on 显示更多.
    final runningSessions = [
      for (var i = 1; i <= 8; i++)
        _sessionJson(
          'r$i',
          minutesAgo: i,
          continuationStatus: i == 7 ? 'running' : null,
        ),
    ];
    final c2 = await _mountCatalog(tester, sessions: runningSessions);
    final runningMark = tester.widget<StatusMark>(
      find.descendant(of: showMore, matching: find.byType(StatusMark)),
    );
    expect(runningMark.tone, StatusTone.running);
    await tester.pumpWidget(const SizedBox.shrink());
    c2.dispose();

    // Hidden #7 ordinary unread ONLY -> does NOT float and does NOT light dot.
    final unreadSessions = [
      for (var i = 1; i <= 8; i++) _sessionJson('u$i', minutesAgo: i),
    ];
    final c3 = await _mountCatalog(
      tester,
      sessions: unreadSessions,
      unread: {'u7'},
    );
    expect(find.byKey(const ValueKey('session:u7')), findsNothing);
    expect(
      find.descendant(of: showMore, matching: find.byType(StatusMark)),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    c3.dispose();
  });

  testWidgets('applies default 5-session limit to archived sessions as well', (
    tester,
  ) async {
    final sessions = [
      for (var i = 1; i <= 7; i++)
        _sessionJson('arch$i', minutesAgo: i, archived: true),
    ];
    await _mountCatalog(tester, sessions: sessions);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('catalog-archive')),
        matching: find.text('已归档'),
      ),
    );
    await tester.pumpAndSettle();
    for (var i = 1; i <= 5; i++) {
      expect(find.byKey(ValueKey('session:arch$i')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('session:arch6')), findsNothing);
    expect(find.byKey(const ValueKey('catalog-show-more:ws-a')), findsOneWidget);
  });

  test('partitionProjectSessions unit cases', () {
    final rows = [
      for (var i = 1; i <= 7; i++)
        SessionSummary.fromJson(_sessionJson('s$i', minutesAgo: i)),
    ];
    final plain = partitionProjectSessions(rows);
    expect(plain.visible.map((s) => s.id), ['s1', 's2', 's3', 's4', 's5']);
    expect(plain.hidden.map((s) => s.id), ['s6', 's7']);
    expect(plain.hasOverflow, isTrue);

    final retained = partitionProjectSessions(rows, retained: {'s7'});
    expect(retained.visible.map((s) => s.id), ['s1', 's2', 's3', 's4', 's5', 's7']);
    expect(retained.hidden.map((s) => s.id), ['s6']);
    expect(retained.hasOverflow, isTrue);

    final exactFive = partitionProjectSessions(rows.take(5).toList());
    expect(exactFive.visible.length, 5);
    expect(exactFive.hidden, isEmpty);
    expect(exactFive.hasOverflow, isFalse);
  });

  testWidgets('borrows currently selected session beyond 5 without expanding the rest (iPad sidebar)', (
    tester,
  ) async {
    final sessions = [
      for (var i = 1; i <= 8; i++) _sessionJson('s$i', minutesAgo: i),
    ];
    await _mountCatalog(
      tester,
      sessions: sessions,
      asIpadSidebar: true,
      sidebarPath: '/conversation/s7',
      selectedSessionId: 's7',
    );
    for (var i = 1; i <= 5; i++) {
      expect(find.byKey(ValueKey('session:s$i')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('session:s6')), findsNothing);
    expect(find.byKey(const ValueKey('session:s7')), findsOneWidget);
    expect(
      tester.widget<SessionRow>(find.byKey(const ValueKey('session:s7'))).selected,
      isTrue,
    );
    expect(find.byKey(const ValueKey('session:s8')), findsNothing);
    expect(find.byKey(const ValueKey('catalog-show-more:ws-a')), findsOneWidget);

    // When only 6 sessions exist and #6 is selected -> all 6 visible, no button.
    await _mountCatalog(
      tester,
      sessions: sessions.take(6).toList(),
      asIpadSidebar: true,
      sidebarPath: '/conversation/s6',
      selectedSessionId: 's6',
    );
    for (var i = 1; i <= 6; i++) {
      expect(find.byKey(ValueKey('session:s$i')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('catalog-show-more:ws-a')), findsNothing);
  });

  testWidgets('expanded state persists in memory across remounts and resets on fresh start', (
    tester,
  ) async {
    final sessions = [
      for (var i = 1; i <= 8; i++) _sessionJson('m$i', minutesAgo: i),
    ];
    final container = await _mountCatalog(tester, sessions: sessions);
    await tester.tap(find.byKey(const ValueKey('catalog-show-more:ws-a')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('session:m8')), findsOneWidget);

    // Must not persist to SharedPreferences.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty);

    // Unmount and remount CatalogScreen with the SAME container (tab/page switch).
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await _mountCatalog(tester, sessions: sessions, container: container);
    expect(find.byKey(const ValueKey('session:m8')), findsOneWidget);
    expect(find.text('收起'), findsOneWidget);

    // Fresh container simulates cold restart -> back to default 5 rows.
    await _mountCatalog(tester, sessions: sessions);
    expect(find.byKey(const ValueKey('session:m8')), findsNothing);
    expect(find.text('显示更多'), findsOneWidget);
  });

  testWidgets('renders official 4-locale labels for show more / show less', (
    tester,
  ) async {
    final sessions = [
      for (var i = 1; i <= 7; i++) _sessionJson('l$i', minutesAgo: i),
    ];
    for (final (locale, moreText, lessText) in const [
      (Locale('zh'), '显示更多', '收起'),
      (Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '顯示更多', '收合'),
      (Locale('ja'), 'さらに表示', '折りたたむ'),
      (Locale('en'), 'Show more', 'Show less'),
    ]) {
      await _mountCatalog(tester, sessions: sessions, locale: locale);
      final btn = find.byKey(const ValueKey('catalog-show-more:ws-a'));
      expect(find.descendant(of: btn, matching: find.text(moreText)), findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(find.descendant(of: btn, matching: find.text(lessText)), findsOneWidget);
    }
  });
}
