import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/strings.dart';
import '../inbox/inbox_controller.dart';
import '../ui/adaptive_layout.dart';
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
                  onPressed: () {
                    scope.dismissOverlay();
                    context.push('/search');
                  },
                ),
              ],
            ),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.inbox_outlined),
          title: Text(strings.inbox),
          selected: location == '/inbox',
          trailing: waiting > 0 ? Text('$waiting') : null,
          onTap: () => go('/inbox'),
        ),
        Expanded(
          // The Conversations tab already shows this list in the detail.
          child: location == '/sessions'
              ? const SizedBox.shrink()
              : CatalogScreen(
                  sidebarPath: location,
                  selectedSessionId: sessionId,
                ),
        ),
        ListTile(
          leading: const Icon(Icons.person_outline),
          title: Text(strings.account),
          selected: location == '/account',
          onTap: () => go('/account'),
        ),
      ],
    );
  }
}
