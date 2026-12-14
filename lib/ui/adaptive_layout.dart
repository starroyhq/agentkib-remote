import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import 'app_theme.dart';
import 'duo_layout.dart';
import 'motion_visibility.dart';
import 'tokens.dart';

bool usesSidebar(BuildContext context) {
  final geometry = LiquidGlassWindowGeometry.of(context);
  if (geometry.horizontalSizeClass == LiquidGlassWindowSizeClass.compact) {
    return false;
  }
  final window = geometry.size;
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
  const AppSplitView({
    super.key,
    required this.sidebar,
    required this.child,
    this.verticalTabs,
  });

  final Widget sidebar;
  final Widget child;
  final DuoVerticalTabs? verticalTabs;

  @override
  State<AppSplitView> createState() => _AppSplitViewState();
}

class _AppSplitViewState extends State<AppSplitView> {
  final _rail = DuoRailController();
  bool _dockOpen = true;
  bool _overlayOpen = false;

  @override
  void dispose() {
    _rail.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final window = media.size;
    final regular = usesSidebar(context);
    final android = _isAndroid(context);
    final rail = usesAndroidNavigationRail(context);
    final duo = DuoWindowLayout.of(context);
    final glass = LiquidGlassTheme.of(context);
    final leadingAtLeft = Directionality.of(context) == TextDirection.ltr;
    final contentFrame = duo.contentFrame;
    final fold = duo.fold;
    final vertical = duo.verticalFold;
    final leading = vertical && fold != null
        ? math.max(
            0.0,
            leadingAtLeft
                ? fold.left - contentFrame.left
                : contentFrame.right - fold.right,
          )
        : 0.0;
    final trailing = vertical && fold != null
        ? math.max(
            0.0,
            leadingAtLeft
                ? contentFrame.right - fold.right
                : fold.left - contentFrame.left,
          )
        : 0.0;
    final splitAtFold =
        (rail || regular) && vertical && leading >= 220 && trailing >= 280;
    final available = switch (fold) {
      null => contentFrame,
      _ when splitAtFold => contentFrame,
      _ when vertical =>
        fold.left - contentFrame.left >= contentFrame.right - fold.right
            ? Rect.fromLTRB(
                contentFrame.left,
                contentFrame.top,
                math.min(contentFrame.right, fold.left),
                contentFrame.bottom,
              )
            : Rect.fromLTRB(
                math.max(contentFrame.left, fold.right),
                contentFrame.top,
                contentFrame.right,
                contentFrame.bottom,
              ),
      _ =>
        fold.top - contentFrame.top >= contentFrame.bottom - fold.bottom
            ? Rect.fromLTRB(
                contentFrame.left,
                contentFrame.top,
                contentFrame.right,
                math.min(contentFrame.bottom, fold.top),
              )
            : Rect.fromLTRB(
                contentFrame.left,
                math.max(contentFrame.top, fold.bottom),
                contentFrame.right,
                contentFrame.bottom,
              ),
    };
    final docked =
        splitAtFold ||
        (regular &&
            (duo.hasVerticalBar
                ? window.width >= 900
                : available.width >= (rail ? 840 : 900)));
    final overlay = regular && !docked && _overlayOpen;
    final lockedDock = splitAtFold || (duo.hasVerticalBar && docked);
    final visible = (docked && (lockedDock || _dockOpen)) || overlay;
    final floatingOverlay = overlay && duo.isDuoFoldable && !android;
    final width = splitAtFold
        ? leading
        : duo.hasVerticalBar && docked
        ? 300.0
        : floatingOverlay
        ? math.min(312.0, math.max(260.0, available.width - 120.0))
        : (available.width * .32).clamp(280.0, 340.0);
    final railWidth = rail ? androidNavigationRailWidth : 0.0;
    final detailStart = splitAtFold
        ? leading + fold!.width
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
    final overlayTop = math.max(
      available.top + 8.0,
      media.padding.top + 8.0,
    );
    final overlayBottom = math.min(
      available.bottom - 12.0,
      window.height - math.max(media.padding.bottom, 12.0),
    );
    final sidebarBounds = floatingOverlay
        ? Rect.fromLTRB(
            leadingAtLeft
                ? available.left + 12.0
                : available.right - 12.0 - sidebarWidth,
            math.min(overlayTop, overlayBottom),
            leadingAtLeft
                ? available.left + 12.0 + sidebarWidth
                : available.right - 12.0,
            math.max(overlayTop, overlayBottom),
          )
        : Rect.fromLTRB(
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
    final colors = AppColors.of(context);
    return PopScope(
      canPop: !overlay,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && overlay) dismissOverlay();
      },
      child: SidebarScope(
        overlaysDetail: overlay,
        usesNavigationRail: rail,
        showsCatalog: visible,
        action: regular && !lockedDock
            ? LiquidGlassAction(
                id: 'sidebar-toggle',
                label: visible ? strings.hideSidebar : strings.showSidebar,
                icon: Icons.view_sidebar_outlined,
                sfSymbol: 'sidebar.left',
                onPressed: toggle,
              )
            : null,
        dismissOverlay: dismissOverlay,
        child: ColoredBox(
          color: Theme.of(context).scaffoldBackgroundColor,
          child: Stack(
            fit: StackFit.expand,
            children: [
            Padding(
              key: const ValueKey('adaptive-detail'),
              padding: paneInsets(window, detailBounds),
              child: MotionPauseScope(
                paused: overlay,
                child: ExcludeFocus(
                  excluding: overlay,
                  child: ExcludeSemantics(
                    excluding: overlay,
                    child: LiquidGlassTheme(
                      // Keep native controls beneath the overlay barrier in
                      // Flutter so the floating sidebar and scrim stay above them.
                      data: overlay && glass.mode != LiquidGlassMode.opaque
                          ? glass.copyWith(mode: LiquidGlassMode.fallback)
                          : glass,
                      child: MediaQuery(
                        data: paneMediaQuery(media, detailBounds),
                        child: DuoRailScope(
                          controller: _rail,
                          active: duo.hasVerticalBar,
                          showBack: !visible,
                          child: widget.child,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (duo.hasVerticalBar)
              Positioned(
                key: const ValueKey('duo-vertical-rail'),
                left: duo.railBounds!.left,
                top: duo.railBounds!.top,
                width: duo.railBounds!.width,
                height: duo.railBounds!.height,
                child: ExcludeFocus(
                  excluding: overlay,
                  child: ExcludeSemantics(
                    excluding: overlay,
                    child: DuoVerticalRail(
                      layout: duo,
                      controller: _rail,
                      verticalTabs: !visible ? widget.verticalTabs : null,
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
                  data: floatingOverlay
                      ? paneMediaQuery(
                          media,
                          sidebarBounds,
                        ).removePadding(removeTop: true, removeBottom: true)
                      : paneMediaQuery(media, sidebarBounds),
                  child: floatingOverlay
                      ? Material(
                          key: const ValueKey('duo-overlay-sidebar'),
                          color: colors.surface,
                          elevation: 12,
                          shadowColor: Colors.black.withValues(alpha: .22),
                          borderRadius: BorderRadius.circular(AppRadius.xl),
                          clipBehavior: Clip.antiAlias,
                          child: widget.sidebar,
                        )
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            border: BorderDirectional(
                              end: BorderSide(color: colors.separator),
                            ),
                          ),
                          child: Material(
                            color: colors.surface2,
                            child: SafeArea(child: widget.sidebar),
                          ),
                        ),
                ),
              ),
            ],
          ),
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
