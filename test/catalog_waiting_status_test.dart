import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_controller.dart';
import 'package:agentkib_remote/ui/session_row.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

class _WaitingClient extends FakeHostClient {
  _WaitingClient(super.connection, this.session);
  final JsonMap session;
  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': [session],
    'workspaces': [
      {'id': 'ws', 'name': 'Workspace'},
    ],
  });
}

/// 覆写 waitingSessionIds，模拟 inbox 从 live 状态读出的等待会话（电脑未在目录
/// 里标注时的来源）。
class _Inbox extends InboxController {
  _Inbox(super.host, this.ids);
  final Set<String> ids;
  @override
  Set<String> get waitingSessionIds => ids;
}

Future<void> _mount(
  WidgetTester tester,
  JsonMap session, {
  Set<String> waiting = const {},
}) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final host = HostRepository(
    MemorySecrets(),
    clientFactory: (connection, _, _) => _WaitingClient(connection, session),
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
      overrides: [
        hostProvider.overrideWith((_) => host),
        inboxProvider.overrideWith(
          (ref) => _Inbox(ref.watch(hostProvider.notifier), waiting),
        ),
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
  await tester.pumpAndSettle();
}

JsonMap _session({
  String title = 'Has title',
  bool pending = false,
  bool archived = false,
}) => {
  'id': 'S1',
  'title': title,
  'workspace_id': 'ws',
  'agent': 'codex',
  'availability': 'readable',
  'pendingInteraction': pending,
  'archived': archived,
};

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('a pendingInteraction session renders the waiting status', (
    tester,
  ) async {
    await _mount(tester, _session(title: '', pending: true));
    final row = tester.widget<SessionRow>(
      find.byKey(const ValueKey('session:S1')),
    );
    expect(row.status, AppStatus.waiting);
    // 空标题回退到「未命名会话」。
    expect(row.title, en.untitledSession);
  });

  testWidgets('an inbox-reported waiting session renders the waiting status', (
    tester,
  ) async {
    await _mount(tester, _session(pending: false), waiting: {'S1'});
    final row = tester.widget<SessionRow>(
      find.byKey(const ValueKey('session:S1')),
    );
    expect(row.status, AppStatus.waiting);
    expect(row.title, 'Has title');
  });

  testWidgets('an archived waiting session shows no status', (tester) async {
    await _mount(tester, _session(pending: true, archived: true));
    // 归档分段下仍可见，但不渲染等待状态。
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('catalog-archive')),
        matching: find.text(en.archived),
      ),
    );
    await tester.pumpAndSettle();
    final row = tester.widget<SessionRow>(
      find.byKey(const ValueKey('session:S1')),
    );
    expect(row.status, isNull);
  });
}
