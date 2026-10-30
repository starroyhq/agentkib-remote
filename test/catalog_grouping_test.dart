import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/session_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

/// 目录客户端：主检出 + 同仓库工作树（g1），覆盖「合并单组、工作树徽章、已
/// 删除工作树置灰可见」（AC-7）。
class _GroupingClient extends FakeHostClient {
  _GroupingClient(super.connection);

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'sessions': [
      {
        'id': 'Alpha',
        'title': 'Alpha',
        'workspace_id': 'repo',
        'agent': 'codex',
        'availability': 'readable',
      },
      {
        'id': 'Bravo',
        'title': 'Bravo',
        'workspace_id': 'repo-wt',
        'agent': 'codex',
        'availability': 'readable',
        'worktree': {
          'repository_group_id': 'g1',
          'name': 'feature',
          'path': '/repo/.wt/feature',
          'branch': 'feature',
          'status': 'present',
        },
      },
      {
        'id': 'Charlie',
        'title': 'Charlie',
        'workspace_id': 'repo',
        'agent': 'codex',
        'availability': 'readable',
        'worktree': {
          'repository_group_id': 'g1',
          'name': 'gone',
          'path': '/repo/.wt/gone',
          'status': 'deleted',
        },
      },
    ],
    'workspaces': [
      {
        'id': 'repo',
        'name': 'repo',
        'path': '/repo',
        'checkout': {
          'repository_group_id': 'g1',
          'kind': 'primary',
          'primary_path': '/repo',
          'name': 'repo',
          'status': 'present',
        },
      },
      {
        'id': 'repo-wt',
        'name': 'feature',
        'path': '/repo/.wt/feature',
        'checkout': {
          'repository_group_id': 'g1',
          'kind': 'worktree',
          'primary_path': '/repo',
          'name': 'feature',
          'status': 'present',
        },
      },
    ],
  });
}

Future<void> _mount(WidgetTester tester) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final host = HostRepository(
    MemorySecrets(),
    clientFactory: (connection, _, _) => _GroupingClient(connection),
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

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('a primary checkout and its worktrees merge into one group', (
    tester,
  ) async {
    await _mount(tester);

    // 主检出与同仓库工作树合并成一个分组，由主检出命名。
    expect(find.byType(WorkspaceGroupHeader), findsOneWidget);
    expect(
      tester.widget<WorkspaceGroupHeader>(find.byType(WorkspaceGroupHeader)).name,
      'repo',
    );

    // 三个会话都在这一组里。
    for (final id in ['Alpha', 'Bravo', 'Charlie']) {
      expect(find.byKey(ValueKey('session:$id')), findsOneWidget);
    }

    // 工作树徽章：两个不同工作树。
    final header = tester.widget<WorkspaceGroupHeader>(
      find.byType(WorkspaceGroupHeader),
    );
    expect(header.worktreeCount, 2);
    expect(header.isWorktreeGroup, isFalse);
    expect(find.text(en.worktreeCount(2)), findsOneWidget);
  });

  testWidgets('a deleted worktree stays visible but greyed', (tester) async {
    await _mount(tester);

    final bravo = tester.widget<SessionRow>(
      find.byKey(const ValueKey('session:Bravo')),
    );
    expect(bravo.worktreeName, 'feature');
    expect(bravo.worktreeDeleted, isFalse);

    final charlie = tester.widget<SessionRow>(
      find.byKey(const ValueKey('session:Charlie')),
    );
    expect(charlie.worktreeName, 'gone');
    expect(charlie.worktreeDeleted, isTrue);
    expect(charlie.worktreeLabel, contains('gone'));
  });
}
