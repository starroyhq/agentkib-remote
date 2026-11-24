import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/strings.dart';
import '../inbox/inbox_controller.dart';
import '../ui/adaptive_layout.dart';
import '../ui/app_theme.dart';
import '../ui/tokens.dart';
import 'catalog_screen.dart';

/// Which of the sidebar's own rows the page beside it shows.
enum SidebarSection { home, account, none }

/// A page beside the app's sidebar when the window has room for two
/// columns, as on iPad and an open iPhone Duo; otherwise the page alone.
///
/// The sidebar holds what a phone reaches through the tabs: Home, search,
/// the conversations and Me. Its conversation list is the Conversations tab,
/// so choosing a conversation replaces the page beside it. The page keeps
/// its place in the tree when the window changes layout, so a draft, a
/// scroll position or an open sheet survive opening and closing iPhone Duo.
class AppSplitView extends StatelessWidget {
  const AppSplitView({
    super.key,
    required this.child,
    this.section = SidebarSection.none,
    this.selectedSessionId,
    this.createRequest,
    this.createAgent,
    this.createWorkspace,
  });
  final Widget child;
  final SidebarSection section;

  /// The conversation the page shows, marked in the sidebar.
  final String? selectedSessionId;

  /// A request from Home to start a conversation, which the sidebar's list
  /// owns while it replaces the Conversations tab.
  final String? createRequest, createAgent, createWorkspace;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final regular = windowLayoutOf(context) == WindowLayout.regular;
    final side = sidebarWidthFor(size.width);
    return SidebarScope(
      visible: regular,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (regular) ...[
            SizedBox(
              width: side,
              child: ColumnMediaQuery(
                width: side,
                leading: true,
                child: _Sidebar(
                  section: section,
                  selectedSessionId: selectedSessionId,
                  createRequest: createRequest,
                  createAgent: createAgent,
                  createWorkspace: createWorkspace,
                ),
              ),
            ),
            SizedBox(
              width: 1,
              child: ColoredBox(color: AppColors.of(context).separator),
            ),
          ],
          Expanded(
            // Keyed so that the page keeps its state when the sidebar
            // appears or leaves beside it.
            key: const ValueKey('split-detail'),
            child: ColumnMediaQuery(
              width: regular ? size.width - side - 1 : null,
              child: child,
            ),
          ),
        ],
      ),
    );
  }
}

class _Sidebar extends ConsumerStatefulWidget {
  const _Sidebar({
    required this.section,
    this.selectedSessionId,
    this.createRequest,
    this.createAgent,
    this.createWorkspace,
  });
  final SidebarSection section;
  final String? selectedSessionId, createRequest, createAgent, createWorkspace;

  @override
  ConsumerState<_Sidebar> createState() => _SidebarState();
}

class _SidebarState extends ConsumerState<_Sidebar> {
  /// Every page brings its own sidebar; the list stays where it was left.
  static double _offset = 0;
  late final ScrollController _scroll = ScrollController(
    initialScrollOffset: _offset,
  )..addListener(_remember);

  void _remember() {
    if (_scroll.hasClients) _offset = _scroll.offset;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final waiting = ref.watch(inboxProvider).count;
    return ColoredBox(
      color: colors.surface2,
      child: SafeArea(
        right: false,
        left: false,
        child: Column(
          children: [
            Expanded(
              child: CatalogScreen(
                sidebar: true,
                scrollController: _scroll,
                selectedSessionId: widget.selectedSessionId,
                createRequest: widget.createRequest,
                createAgent: widget.createAgent,
                createWorkspace: widget.createWorkspace,
                leading: Column(
                  children: [
                    SidebarRow(
                      key: const ValueKey('sidebar-home'),
                      icon: Icons.home_outlined,
                      selectedIcon: Icons.home,
                      label: s.home,
                      badge: waiting == 0 ? null : '$waiting',
                      selected: widget.section == SidebarSection.home,
                      onTap: () => context.go('/inbox'),
                    ),
                    SidebarRow(
                      key: const ValueKey('sidebar-search'),
                      icon: Icons.search,
                      label: s.search,
                      onTap: () => context.push('/search'),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: SidebarRow(
                key: const ValueKey('sidebar-account'),
                icon: Icons.person_outline,
                selectedIcon: Icons.person,
                label: s.account,
                selected: widget.section == SidebarSection.account,
                onTap: () => context.go('/account'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A destination in the sidebar: an icon, its name and an optional count,
/// highlighted while the page beside the sidebar shows it.
class SidebarRow extends StatelessWidget {
  const SidebarRow({
    super.key,
    required this.icon,
    this.selectedIcon,
    required this.label,
    this.badge,
    this.selected = false,
    required this.onTap,
  });
  final IconData icon;
  final IconData? selectedIcon;
  final String label;
  final String? badge;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context),
        scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? scheme.surfaceContainerHighest : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.sm + 4),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    selected ? selectedIcon ?? icon : icon,
                    size: AppIconSize.regular,
                    color: colors.textPrimary,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.rowTitle.copyWith(
                        color: colors.textPrimary,
                        fontWeight: selected ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                  if (badge != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.error,
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                      ),
                      child: Text(
                        badge!,
                        style: AppText.meta.copyWith(
                          color: scheme.onError,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
