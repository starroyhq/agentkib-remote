import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/providers.dart';
import '../core/strings.dart';
import '../inbox/inbox_controller.dart';
import '../hosts/catalog_visibility.dart';
import '../ui/adaptive_layout.dart';
import '../ui/app_theme.dart';
import 'catalog_screen.dart';

class AppSidebar extends ConsumerWidget {
  const AppSidebar({super.key, required this.location, this.sessionId});

  final String location;
  final String? sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = context.strings;
    final scope = SidebarScope.of(context)!;
    final waiting = ref.watch(inboxProvider).count;

    void go(String path) {
      scope.dismissOverlay();
      if (path != location) context.go(path);
    }

    void search() {
      scope.dismissOverlay();
      context.push('/search');
    }

    // The Conversations tab already shows the catalog in the detail pane.
    final catalog = location == '/sessions'
        ? const SizedBox.shrink()
        : CatalogVisibility(
            child: CatalogScreen(
              sidebarPath: location,
              selectedSessionId: sessionId,
            ),
          );

    if (scope.usesNavigationRail) {
      final colors = AppColors.of(context);
      const paths = ['/inbox', '/sessions', '/account'];
      final index = sessionId != null ? 1 : paths.indexOf(location);
      return Row(
        children: [
          SizedBox(
            width: androidNavigationRailWidth,
            child: NavigationRail(
              backgroundColor: colors.surface2,
              indicatorColor: colors.separator,
              minWidth: androidNavigationRailWidth,
              scrollable: true,
              leadingAtTop: false,
              selectedIndex: index < 0 ? null : index,
              onDestinationSelected: (index) => go(paths[index]),
              leading: IconButton(
                tooltip: strings.search,
                icon: const Icon(Icons.search),
                onPressed: search,
              ),
              destinations: [
                NavigationRailDestination(
                  icon: Badge.count(
                    count: waiting,
                    isLabelVisible: waiting > 0,
                    child: const Icon(Icons.home_outlined),
                  ),
                  label: Text(strings.home),
                ),
                NavigationRailDestination(
                  icon: const Icon(Icons.chat_bubble_outline),
                  label: Text(strings.sessions),
                ),
                NavigationRailDestination(
                  icon: const Icon(Icons.person_outline),
                  label: Text(strings.account),
                ),
              ],
            ),
          ),
          if (scope.showsCatalog)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (scope.overlaysDetail)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: IconButton(
                        tooltip: strings.hideSidebar,
                        onPressed: scope.dismissOverlay,
                        icon: const Icon(Icons.close),
                      ),
                    ),
                  Expanded(child: catalog),
                ],
              ),
            ),
        ],
      );
    }

    final colors = AppColors.of(context);
    final profile = ref.watch(accountProvider).profile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: LiquidGlassButtonGroup(
              actions: [
                if (scope.overlaysDetail)
                  LiquidGlassAction(
                    id: 'sidebar-close',
                    label: strings.hideSidebar,
                    icon: Icons.view_sidebar_outlined,
                    sfSymbol: 'sidebar.left',
                    onPressed: scope.dismissOverlay,
                  ),
                LiquidGlassAction(
                  id: 'sidebar-search',
                  label: strings.search,
                  icon: Icons.search,
                  sfSymbol: 'magnifyingglass',
                  onPressed: search,
                ),
              ],
            ),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.home_outlined),
          title: Text(strings.home),
          selected: location == '/inbox',
          trailing: waiting > 0 ? Badge.count(count: waiting) : null,
          onTap: () => go('/inbox'),
        ),
        Expanded(child: catalog),
        ListTile(
          leading: profile == null
              ? const Icon(Icons.person_outline)
              : CircleAvatar(
                  radius: 14,
                  backgroundColor: colors.running.main,
                  foregroundColor: Colors.white,
                  child: Text(
                    profile.username.characters.first.toUpperCase(),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
          title: Text(
            profile?.username ?? strings.account,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right, size: 18),
          selected: location == '/account',
          onTap: () => go('/account'),
        ),
      ],
    );
  }
}
