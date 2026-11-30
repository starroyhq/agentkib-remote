import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

JsonMap _readStateJson({
  String status = 'read',
  String freshness = 'current',
  String? version = 'native:v1',
  bool canAcknowledge = true,
  String? resultId = 'res-1',
}) => {
  'source': 'codex-native',
  'status': status,
  'freshness': freshness,
  'version': version,
  'canAcknowledge': canAcknowledge,
  'firstUnread': status == 'unread' ? {'type': 'threadStart'} : null,
  'latestResult': resultId == null
      ? null
      : {
          'id': resultId,
          'turnId': 't1',
          'itemId': 'item-1',
          'outcome': 'completed',
          'completedAt': '2026-11-28T10:00:00Z',
        },
};

class _ReadMarkClient extends FakeHostClient {
  _ReadMarkClient(
    super.connection, {
    required this.sessions,
    required this.readStates,
    this.markVersion = 1,
    this.readOnlyDevice = false,
  }) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'readStateVersion': 1,
      'readStateMarkVersion': ?markVersion,
      'device': {
        ...approvedAccess().device!.json,
        if (readOnlyDevice) ...{'send': false, 'approve': false},
      },
    });
  }

  final List<JsonMap> sessions;
  final Map<String, JsonMap> readStates;
  final int? markVersion;
  final bool readOnlyDevice;

  final markCalls = <(String, String, String?, String)>[];
  int readStateGets = 0;
  ApiException? nextMarkError;

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': [
      for (final s in sessions)
        {
          ...s,
          if (readStates[s['id']] != null) 'readState': readStates[s['id']],
        },
    ],
    'workspaces': [
      {'id': 'w1', 'name': 'Workspace', 'path': '/fixture/ws'},
    ],
    'indexEnabled': true,
  });

  @override
  Future<ConversationReadState> readState(String sessionId) async {
    readStateGets++;
    return ConversationReadState.fromJson(
      readStates[sessionId] ?? _readStateJson(status: 'unknown', version: null),
    );
  }

  @override
  Future<ConversationReadState> markReadState(
    String sessionId, {
    required String expectedVersion,
    required String? seenResultId,
    required String mark,
  }) async {
    markCalls.add((sessionId, expectedVersion, seenResultId, mark));
    final err = nextMarkError;
    if (err != null) {
      nextMarkError = null;
      throw err;
    }
    final next = _readStateJson(
      status: mark == 'unread' ? 'unread' : 'read',
      version: 'native:v${markCalls.length + 1}',
      resultId: seenResultId,
    );
    readStates[sessionId] = next;
    return ConversationReadState.fromJson(next);
  }
}

Future<(HostRepository, _ReadMarkClient)> _mountCatalog(
  WidgetTester tester, {
  required List<JsonMap> sessions,
  required Map<String, JsonMap> readStates,
  int? markVersion = 1,
  bool readOnlyDevice = false,
  Locale locale = const Locale('zh'),
}) async {
  tester.view.physicalSize = const Size(430, 932);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  late _ReadMarkClient client;
  final host = HostRepository(
    MemorySecrets(),
    clientFactory: (connection, _, _) => client = _ReadMarkClient(
      connection,
      sessions: sessions,
      readStates: readStates,
      markVersion: markVersion,
      readOnlyDevice: readOnlyDevice,
    ),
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
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secretStoreProvider.overrideWithValue(MemorySecrets()),
        hostProvider.overrideWith((_) => host),
      ],
      child: MaterialApp.router(
        routerConfig: router,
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
  return (host, client);
}

void main() {
  testWidgets(
    'omits manual mark item when host does not advertise readStateMarkVersion: 1',
    (tester) async {
      await _mountCatalog(
        tester,
        markVersion: null,
        sessions: [
          {
            'id': 's1',
            'workspace_id': 'w1',
            'agent': 'codex',
            'title': '会话 A',
            'availability': 'readable',
            'archived': false,
            'sidechain': false,
          },
        ],
        readStates: {'s1': _readStateJson(status: 'unread')},
      );
      await tester.tap(find.byKey(const ValueKey('session-menu:s1')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('session-menu-read-state')),
        findsNothing,
      );
      expect(find.text('标为已读'), findsNothing);
      expect(find.text('标为未读'), findsNothing);
    },
  );

  testWidgets(
    'marks read and unread via menu and long-press, updates unread dot, and supports read-only devices',
    (tester) async {
      final (_, client) = await _mountCatalog(
        tester,
        markVersion: 1,
        readOnlyDevice: true,
        sessions: [
          {
            'id': 's-unread',
            'workspace_id': 'w1',
            'agent': 'codex',
            'title': '未读会话',
            'availability': 'readable',
            'archived': false,
            'sidechain': false,
          },
          {
            'id': 's-read',
            'workspace_id': 'w1',
            'agent': 'devin',
            'title': '已读 Devin 会话',
            'availability': 'readable',
            'archived': false,
            'sidechain': false,
          },
        ],
        readStates: {
          's-unread': _readStateJson(status: 'unread', version: 'v-u1'),
          's-read': _readStateJson(
            status: 'read',
            version: 'v-r1',
            resultId: null,
          ),
        },
      );

      // Unread dot visible on s-unread, absent on s-read.
      expect(
        find.byKey(const ValueKey('session-unread:s-unread')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('session-unread:s-read')), findsNothing);

      // Open menu on unread session -> shows "标为已读".
      await tester.tap(find.byKey(const ValueKey('session-menu:s-unread')));
      await tester.pumpAndSettle();
      expect(find.text('标为已读'), findsOneWidget);
      await tester.tap(find.text('标为已读'));
      await tester.pumpAndSettle();

      expect(client.markCalls.last, ('s-unread', 'v-u1', 'res-1', 'read'));
      expect(
        find.byKey(const ValueKey('session-unread:s-unread')),
        findsNothing,
      );

      // Long-press on read Devin session -> opens menu showing "标为未读".
      await tester.longPress(find.byKey(const ValueKey('session:s-read')));
      await tester.pumpAndSettle();
      expect(find.text('标为未读'), findsOneWidget);
      await tester.tap(find.text('标为未读'));
      await tester.pumpAndSettle();

      expect(client.markCalls.last, ('s-read', 'v-r1', null, 'unread'));
      expect(
        find.byKey(const ValueKey('session-unread:s-read')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'dims manual mark action when read status is unknown or missing version (U16)',
    (tester) async {
      final (_, client) = await _mountCatalog(
        tester,
        markVersion: 1,
        sessions: [
          {
            'id': 's-unknown',
            'workspace_id': 'w1',
            'agent': 'claude-code',
            'title': '状态未知会话',
            'availability': 'readable',
            'archived': false,
            'sidechain': false,
          },
        ],
        readStates: {
          's-unknown': _readStateJson(status: 'unknown', version: null),
        },
      );

      await tester.tap(find.byKey(const ValueKey('session-menu:s-unknown')));
      await tester.pumpAndSettle();
      final item = find.byKey(const ValueKey('session-menu-read-state'));
      expect(item, findsOneWidget);
      expect(
        tester
            .widget<InkWell>(
              find.descendant(of: item, matching: find.byType(InkWell)),
            )
            .onTap,
        isNull,
      );
      expect(client.markCalls, isEmpty);
    },
  );

  testWidgets('a budget refusal on an explicit mark shows the rate limit', (
    tester,
  ) async {
    final (_, client) = await _mountCatalog(
      tester,
      markVersion: 1,
      sessions: [
        {
          'id': 's1',
          'workspace_id': 'w1',
          'agent': 'codex',
          'title': '测试会话',
          'availability': 'readable',
          'archived': false,
          'sidechain': false,
        },
      ],
      readStates: {'s1': _readStateJson(status: 'unread')},
    );
    client.nextMarkError = const ApiException('request_budget_paused');
    await tester.tap(find.byKey(const ValueKey('session-menu:s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('标为已读'));
    await tester.pumpAndSettle();
    expect(find.text('请求频率受限'), findsOneWidget);
    expect(find.byKey(const ValueKey('session-unread:s1')), findsOneWidget);
    expect(client.markCalls, hasLength(1));
    expect(client.readStateGets, 0);
  });

  testWidgets(
    'reloads state via GET on read_state_conflict and unknown outcome without replaying POST',
    (tester) async {
      final (_, client) = await _mountCatalog(
        tester,
        markVersion: 1,
        sessions: [
          {
            'id': 's1',
            'workspace_id': 'w1',
            'agent': 'codex',
            'title': '冲突测试会话',
            'availability': 'readable',
            'archived': false,
            'sidechain': false,
          },
        ],
        readStates: {'s1': _readStateJson(status: 'read', version: 'v1')},
      );

      client.nextMarkError = const ApiException(
        'read_state_conflict',
        statusCode: 409,
      );
      await tester.tap(find.byKey(const ValueKey('session-menu:s1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('标为未读'));
      await tester.pumpAndSettle();

      // Single POST, followed by GET recovery; inline conflict phrase shown.
      expect(client.markCalls, hasLength(1));
      expect(client.readStateGets, greaterThanOrEqualTo(1));
      expect(find.text('已读状态已变更'), findsOneWidget);

      // Unknown outcome also recovers via GET without replay.
      client.nextMarkError = const ApiException(
        'connection_failed',
        controlOutcome: 'unknown',
      );
      await tester.tap(find.byKey(const ValueKey('session-menu:s1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('标为未读'));
      await tester.pumpAndSettle();
      expect(client.markCalls, hasLength(2));
      expect(client.readStateGets, greaterThanOrEqualTo(2));
    },
  );
}
