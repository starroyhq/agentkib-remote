import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import 'app_theme.dart';

bool usesSidebar(BuildContext context) {
  final window = MediaQuery.sizeOf(context);
  return window.width >= 600 && window.height >= 640;
}

/// The detail keeps the same element and Navigator when the window changes.
/// Below the docking width the sidebar overlays the detail and starts closed.
class AppSplitView extends StatefulWidget {
  const AppSplitView({super.key, required this.sidebar, required this.child});

  final Widget sidebar;
  final Widget child;

  @override
  State<AppSplitView> createState() => _AppSplitViewState();
}

class _AppSplitViewState extends State<AppSplitView> {
  bool _dockOpen = true;
  bool _overlayOpen = false;

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.sizeOf(context);
    final regular = usesSidebar(context);
    final docked = regular && window.width >= 900;
    final overlay = regular && !docked && _overlayOpen;
    final visible = docked && _dockOpen || overlay;
    final width = (window.width * .32).clamp(280.0, 340.0);

    void dismissOverlay() {
      if (_overlayOpen) setState(() => _overlayOpen = false);
    }

    void toggle() {
      setState(() {
        if (docked) {
          _dockOpen = !_dockOpen;
        } else {
          _overlayOpen = !_overlayOpen;
        }
      });
    }

    final strings = context.strings;
    return PopScope(
      canPop: !overlay,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && overlay) dismissOverlay();
      },
      child: SidebarScope(
        overlaysDetail: overlay,
        action: regular
            ? LiquidGlassAction(
                id: 'sidebar-toggle',
                label: visible ? strings.hideSidebar : strings.showSidebar,
                icon: Icons.view_sidebar_outlined,
                sfSymbol: 'sidebar.left',
                onPressed: toggle,
              )
            : null,
        dismissOverlay: dismissOverlay,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              key: const ValueKey('adaptive-detail'),
              padding: EdgeInsetsDirectional.only(
                start: docked && visible ? width : 0,
              ),
              child: ExcludeFocus(
                excluding: overlay,
                child: ExcludeSemantics(
                  excluding: overlay,
                  child: widget.child,
                ),
              ),
            ),
            if (overlay)
              ModalBarrier(
                key: const ValueKey('sidebar-dismiss'),
                color: Colors.black.withValues(alpha: .28),
                dismissible: true,
                semanticsLabel: strings.hideSidebar,
                onDismiss: dismissOverlay,
              ),
            if (visible)
              PositionedDirectional(
                key: const ValueKey('adaptive-sidebar'),
                start: 0,
                top: 0,
                bottom: 0,
                width: width,
                child: Material(
                  color: AppColors.of(context).surface2,
                  child: SafeArea(child: widget.sidebar),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class SidebarScope extends InheritedWidget {
  const SidebarScope({
    super.key,
    required this.action,
    required this.dismissOverlay,
    required this.overlaysDetail,
    required super.child,
  });

  final LiquidGlassAction? action;
  final VoidCallback dismissOverlay;
  final bool overlaysDetail;

  static SidebarScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SidebarScope>();

  @override
  bool updateShouldNotify(SidebarScope oldWidget) =>
      action != oldWidget.action ||
      dismissOverlay != oldWidget.dismissOverlay ||
      overlaysDetail != oldWidget.overlaysDetail;
}
