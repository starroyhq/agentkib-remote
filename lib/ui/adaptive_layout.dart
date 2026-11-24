import 'dart:ui' show DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import 'app_theme.dart';

bool usesSidebar(BuildContext context) {
  final window = MediaQuery.sizeOf(context);
  return window.width >= 600 && window.height >= 640;
}

bool _isAndroid(BuildContext context) =>
    Theme.of(context).platform == TargetPlatform.android;

bool usesAndroidNavigationRail(BuildContext context) =>
    _isAndroid(context) && MediaQuery.sizeOf(context).width >= 600;

const androidNavigationRailWidth = 72.0;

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
    final media = MediaQuery.of(context);
    final window = media.size;
    final regular = usesSidebar(context);
    final android = _isAndroid(context);
    final rail = usesAndroidNavigationRail(context);
    final windowBounds = Offset.zero & window;
    final leadingAtLeft = Directionality.of(context) == TextDirection.ltr;
    final fold = android ? _separatingFold(media) : null;
    final vertical = fold != null && fold.height >= window.height;
    final leading = vertical
        ? (leadingAtLeft ? fold.left : window.width - fold.right)
        : 0.0;
    final trailing = vertical
        ? (leadingAtLeft ? window.width - fold.right : fold.left)
        : 0.0;
    final splitAtFold = rail && vertical && leading >= 220 && trailing >= 280;
    final available = switch (fold) {
      null => windowBounds,
      _ when splitAtFold => windowBounds,
      _ when vertical =>
        fold.left >= window.width - fold.right
            ? Rect.fromLTRB(0, 0, fold.left, window.height)
            : Rect.fromLTRB(fold.right, 0, window.width, window.height),
      _ =>
        fold.top >= window.height - fold.bottom
            ? Rect.fromLTRB(0, 0, window.width, fold.top)
            : Rect.fromLTRB(0, fold.bottom, window.width, window.height),
    };
    final docked =
        splitAtFold || (regular && available.width >= (rail ? 840 : 900));
    final overlay = regular && !docked && _overlayOpen;
    final visible = (docked && (splitAtFold || _dockOpen)) || overlay;
    final width = splitAtFold
        ? leading
        : (available.width * .32).clamp(280.0, 340.0);
    final railWidth = rail ? androidNavigationRailWidth : 0.0;
    final detailStart = splitAtFold
        ? leading + fold.width
        : docked && visible
        ? width
        : railWidth;
    final detailBounds = Rect.fromLTRB(
      available.left + (leadingAtLeft ? detailStart : 0),
      available.top,
      available.right - (leadingAtLeft ? 0 : detailStart),
      available.bottom,
    );
    final sidebarWidth = visible ? width : railWidth;
    final sidebarBounds = Rect.fromLTRB(
      leadingAtLeft ? available.left : available.right - sidebarWidth,
      available.top,
      leadingAtLeft ? available.left + sidebarWidth : available.right,
      available.bottom,
    );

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
        usesNavigationRail: rail,
        showsCatalog: visible,
        action: regular && !splitAtFold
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
              padding: _paneInsets(window, detailBounds),
              child: ExcludeFocus(
                excluding: overlay,
                child: ExcludeSemantics(
                  excluding: overlay,
                  child: MediaQuery(
                    data: media.removeDisplayFeatures(detailBounds),
                    child: widget.child,
                  ),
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
            if (sidebarWidth > 0)
              Positioned(
                key: const ValueKey('adaptive-sidebar'),
                left: sidebarBounds.left,
                top: sidebarBounds.top,
                right: window.width - sidebarBounds.right,
                bottom: window.height - sidebarBounds.bottom,
                child: MediaQuery(
                  data: media.removeDisplayFeatures(sidebarBounds),
                  child: Material(
                    color: AppColors.of(context).surface2,
                    child: SafeArea(child: widget.sidebar),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

Rect? _separatingFold(MediaQueryData media) {
  final window = media.size;
  for (final feature in media.displayFeatures) {
    if (feature.type != DisplayFeatureType.hinge &&
        feature.type != DisplayFeatureType.fold) {
      continue;
    }
    final bounds = feature.bounds;
    // Match Flutter's dialog rule: a flat, zero-width crease is unobstructed.
    if (bounds.shortestSide == 0 &&
        feature.state != DisplayFeatureState.postureHalfOpened) {
      continue;
    }
    if (bounds.height >= window.height &&
            bounds.left > 0 &&
            bounds.right < window.width ||
        bounds.width >= window.width &&
            bounds.top > 0 &&
            bounds.bottom < window.height) {
      return bounds;
    }
  }
  return null;
}

EdgeInsets _paneInsets(Size window, Rect bounds) => EdgeInsets.fromLTRB(
  bounds.left,
  bounds.top,
  window.width - bounds.right,
  window.height - bounds.bottom,
);

class SidebarScope extends InheritedWidget {
  const SidebarScope({
    super.key,
    required this.action,
    required this.dismissOverlay,
    required this.overlaysDetail,
    required this.usesNavigationRail,
    required this.showsCatalog,
    required super.child,
  });

  final LiquidGlassAction? action;
  final VoidCallback dismissOverlay;
  final bool overlaysDetail;
  final bool usesNavigationRail;
  final bool showsCatalog;

  static SidebarScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SidebarScope>();

  @override
  bool updateShouldNotify(SidebarScope oldWidget) =>
      action != oldWidget.action ||
      dismissOverlay != oldWidget.dismissOverlay ||
      overlaysDetail != oldWidget.overlaysDetail ||
      usesNavigationRail != oldWidget.usesNavigationRail ||
      showsCatalog != oldWidget.showsCatalog;
}
