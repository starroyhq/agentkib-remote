import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/hosts/computer_switcher_sheet.dart';
import 'package:agentkib_remote/hosts/connection_route_label.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/chrome.dart';
import 'package:agentkib_remote/ui/session_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/fakes.dart';

class _CatalogClient extends FakeHostClient {
  _CatalogClient(super.connection);

  @override
  Future<ConversationCatalog> catalog({
    String? agent,
    bool archived = false,
  }) async => ConversationCatalog.fromJson({
    'sessions': [
      {
        'id': 's-codex',
        'workspace_id': 'w1',
        'agent': 'codex',
        'title': 'Codex task',
        'availability': 'readable',
        'archived': false,
        'updated_at': '2026-11-28T10:00:00Z',
      },
      {
        'id': 's-claude',
        'workspace_id': 'w1',
        'agent': 'claude-code',
        'title': 'Claude task',
        'availability': 'readable',
        'archived': false,
        'updated_at': '2026-11-28T09:50:00Z',
      },
    ],
    'workspaces': [
      {'id': 'w1', 'name': 'Workspace', 'path': '/synthetic/workspace'},
    ],
  });
}

void main() {
  testWidgets(
    'catalog slims top header: computer+state in title subtitle, agent filter in header actions',
    (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) => _CatalogClient(connection),
      );
      await host.connect(
        'https://${'a' * 32}.control.remote.agentkib.com',
        name: 'MacBook Pro',
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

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
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            routerConfig: router,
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

      // Duplicate switcher capsule and standalone route label are removed.
      expect(find.byType(CurrentComputerSwitcher), findsNothing);
      expect(find.byType(ConnectionRouteLabel), findsNothing);

      // Computer name and the same state word as Home live in the subtitle;
      // the route stays on the computer's page.
      final subtitle = find.byKey(const ValueKey('catalog-computer-subtitle'));
      expect(subtitle, findsOneWidget);
      expect(
        find.descendant(of: subtitle, matching: find.text('MacBook Pro')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: subtitle, matching: find.text('Online')),
        findsOneWidget,
      );
      expect(find.text('Public relay'), findsNothing);

      // Agent filter sits inside AppLargeTitle's header action group.
      final header = find.byType(AppLargeTitle);
      final agentFilter = find.descendant(
        of: header,
        matching: find.byKey(const ValueKey('catalog-agent')),
      );
      expect(agentFilter, findsOneWidget);

      // First session row starts well above the old stacked header (~230pt).
      final firstGroupTop = tester
          .getTopLeft(find.byType(WorkspaceGroupHeader).first)
          .dy;
      expect(firstGroupTop, lessThan(165));

      // Filtering via the header action works.
      await tester.tap(agentFilter);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Claude Code').last);
      await tester.pumpAndSettle();
      expect(find.text('Claude task'), findsOneWidget);
      expect(find.text('Codex task'), findsNothing);

      // Tapping the subtitle opens the computer switcher sheet.
      await tester.tap(subtitle);
      await tester.pumpAndSettle();
      expect(find.text('Switch computer'), findsOneWidget);
      Navigator.pop(tester.element(find.text('Switch computer')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
