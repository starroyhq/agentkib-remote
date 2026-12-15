import 'dart:math' as math;
import 'dart:ui' show DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'app_theme.dart';
import 'solid_surface.dart';
import 'status_tag.dart';
import 'tokens.dart';

/// Minimum logical width reserved for the Duo vertical safe-area rail.
const duoVerticalRailMinWidth = 76.0;

/// Resolved window geometry for Duo vertical bars, active occlusions, and
/// separating folds across iOS Duo and Android foldables.
@immutable
class DuoWindowLayout {
  const DuoWindowLayout({
    required this.window,
    required this.verticalBarEdge,
    required this.barOnRight,
    required this.isDuoFoldable,
    required this.railBounds,
    required this.railTop,
    required this.railBottom,
    required this.contentFrame,
    required this.fold,
    required this.verticalFold,
    required this.modalPaneBounds,
  });

  final Size window;
  final LiquidGlassVerticalBarEdge? verticalBarEdge;
  final bool barOnRight;
  final bool isDuoFoldable;
  final Rect? railBounds;
  final double railTop;
  final double railBottom;
  final Rect contentFrame;
  final Rect? fold;
  final bool verticalFold;

  /// Unobstructed pane where alerts, menus, sheets, and toasts should live
  /// when a vertical bar or active fold divides the window. Null on standard
  /// single-pane windows (iPhone, iPad, unfolded Android) to keep existing
  /// presentation untouched.
  final Rect? modalPaneBounds;

  bool get hasVerticalBar => verticalBarEdge != null && railBounds != null;

  static DuoWindowLayout of(BuildContext context) {
    final geometry = LiquidGlassWindowGeometry.of(context);
    final media = MediaQuery.of(context);
    final direction = Directionality.of(context);
    final android = Theme.of(context).platform == TargetPlatform.android;
    return resolve(
      geometry: geometry,
      media: media,
      direction: direction,
      android: android,
    );
  }

  static DuoWindowLayout resolve({
    required LiquidGlassWindowGeometry geometry,
    required MediaQueryData media,
    required TextDirection direction,
    required bool android,
  }) {
    final window = media.size;
    final windowBounds = Offset.zero & window;
    final edge = android ? null : geometry.verticalBarEdge;
    final ltr = direction == TextDirection.ltr;
    final barOnRight = switch (edge) {
      LiquidGlassVerticalBarEdge.trailing => ltr,
      LiquidGlassVerticalBarEdge.leading => !ltr,
      null => false,
    };
    final hasDivisionRegion =
        !android &&
        geometry.reservedRegions.any(
          (region) => region.kind == LiquidGlassReservedRegionKind.division,
        );
    final isDuoFoldable = edge != null || hasDivisionRegion;

    Rect? railBounds;
    var railTop = math.max(geometry.safeArea.top, 12.0);
    var railBottom = math.max(
      railTop,
      window.height - math.max(geometry.safeArea.bottom, 12.0),
    );
    var contentFrame = windowBounds;

    if (edge != null && window.width > 0 && window.height > 0) {
      final edgeSafe = barOnRight
          ? geometry.safeArea.right
          : geometry.safeArea.left;
      var maxOcclusionSpan = 0.0;
      for (final region in geometry.reservedRegions) {
        if (region.kind != LiquidGlassReservedRegionKind.occlusion ||
            !region.isActive ||
            region.bounds.isEmpty) {
          continue;
        }
        final b = region.bounds;
        if (barOnRight && b.right >= window.width - 12 && b.left > window.width * .5) {
          maxOcclusionSpan = math.max(maxOcclusionSpan, window.width - b.left);
        } else if (!barOnRight && b.left <= 12 && b.right < window.width * .5) {
          maxOcclusionSpan = math.max(maxOcclusionSpan, b.right);
        }
      }
      final railWidth = math.min(
        window.width * .32,
        math.max(duoVerticalRailMinWidth, math.max(edgeSafe, maxOcclusionSpan)),
      );
      railBounds = barOnRight
          ? Rect.fromLTRB(window.width - railWidth, 0, window.width, window.height)
          : Rect.fromLTRB(0, 0, railWidth, window.height);
      contentFrame = barOnRight
          ? Rect.fromLTRB(0, 0, railBounds.left, window.height)
          : Rect.fromLTRB(railBounds.right, 0, window.width, window.height);

      for (final region in geometry.reservedRegions) {
        if (region.kind != LiquidGlassReservedRegionKind.occlusion ||
            !region.isActive ||
            region.bounds.isEmpty) {
          continue;
        }
        final b = region.bounds;
        final overlapsRail =
            b.left < railBounds.right && b.right > railBounds.left;
        if (!overlapsRail) continue;
        if (b.center.dy <= window.height * .5) {
          railTop = math.max(railTop, b.bottom + 8.0);
        } else {
          railBottom = math.min(railBottom, b.top - 8.0);
        }
      }
      if (railTop > railBottom) {
        railTop = math.min(railTop, window.height);
        railBottom = railTop;
      }
    }

    final fold = separatingFold(geometry);
    final verticalFold =
        fold != null &&
        fold.height >= window.height - 1.0 &&
        fold.height >= fold.width;

    Rect? modalPaneBounds;
    if (fold != null) {
      if (verticalFold) {
        final trailingHalf = ltr
            ? Rect.fromLTRB(
                math.max(contentFrame.left, fold.right),
                contentFrame.top,
                contentFrame.right,
                contentFrame.bottom,
              )
            : Rect.fromLTRB(
                contentFrame.left,
                contentFrame.top,
                math.min(contentFrame.right, fold.left),
                contentFrame.bottom,
              );
        final leadingHalf = ltr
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
              );
        // On half-open book posture, keep alerts, menus, and sheets in the
        // conversation/trailing half when it has usable width; otherwise fall
        // back to the wider half.
        modalPaneBounds = trailingHalf.width >= 240 ||
                trailingHalf.width >= leadingHalf.width
            ? trailingHalf
            : leadingHalf;
      } else {
        modalPaneBounds = fold.top >= window.height - fold.bottom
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
              );
      }
    } else if (railBounds != null) {
      modalPaneBounds = contentFrame;
    }

    return DuoWindowLayout(
      window: window,
      verticalBarEdge: edge,
      barOnRight: barOnRight,
      isDuoFoldable: isDuoFoldable,
      railBounds: railBounds,
      railTop: railTop,
      railBottom: railBottom,
      contentFrame: contentFrame,
      fold: fold,
      verticalFold: verticalFold,
      modalPaneBounds: modalPaneBounds,
    );
  }
}

/// Finds an active separating fold or hinge spanning the full height or width.
Rect? separatingFold(LiquidGlassWindowGeometry geometry) {
  final window = geometry.size;
  for (final feature in geometry.displayFeatures) {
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
    final spansHeight =
        bounds.height >= window.height - 1.0 &&
        bounds.left > 0 &&
        bounds.right < window.width;
    final spansWidth =
        bounds.width >= window.width - 1.0 &&
        bounds.top > 0 &&
        bounds.bottom < window.height;
    if (spansHeight || spansWidth) return bounds;
  }
  return null;
}

/// Outer edge insets that position a widget within [bounds] inside [window].
EdgeInsets paneInsets(Size window, Rect bounds) => EdgeInsets.fromLTRB(
  math.max(0.0, bounds.left),
  math.max(0.0, bounds.top),
  math.max(0.0, window.width - bounds.right),
  math.max(0.0, window.height - bounds.bottom),
);

/// Adjusts [media] for a sub-pane occupying [bounds] within the window:
/// removes display features outside [bounds] and trims padding already
/// consumed by outer pane insets while keeping [MediaQueryData.size] equal
/// to the full window size so window-level geometry lookups remain valid.
MediaQueryData paneMediaQuery(MediaQueryData media, Rect bounds) {
  final trimmed = media.removeDisplayFeatures(bounds);
  final consumed = paneInsets(media.size, bounds);
  EdgeInsets reduce(EdgeInsets padding) => EdgeInsets.fromLTRB(
    math.max(0.0, padding.left - consumed.left),
    math.max(0.0, padding.top - consumed.top),
    math.max(0.0, padding.right - consumed.right),
    math.max(0.0, padding.bottom - consumed.bottom),
  );
  return trimmed.copyWith(
    padding: reduce(trimmed.padding),
    viewPadding: reduce(trimmed.viewPadding),
  );
}

double _paneBottomInset(MediaQueryData media, Rect pane) {
  final bottom = media.viewInsets.bottom;
  if (!bottom.isFinite) return 0.0;
  return math.max(0.0, bottom - (media.size.height - pane.bottom));
}

/// Clamps transient negative or non-finite platform insets (such as spring
/// keyboard dismissal overshoot on iOS) to zero before descendants pass them
/// into [Padding] or layout constraints.
class NonNegativeViewInsets extends StatelessWidget {
  const NonNegativeViewInsets({super.key, required this.child});

  final Widget child;

  static EdgeInsets _clampNonNegative(EdgeInsets insets) =>
      insets.isNonNegative &&
          insets.left.isFinite &&
          insets.top.isFinite &&
          insets.right.isFinite &&
          insets.bottom.isFinite
      ? insets
      : EdgeInsets.fromLTRB(
          insets.left.isFinite ? math.max(0.0, insets.left) : 0.0,
          insets.top.isFinite ? math.max(0.0, insets.top) : 0.0,
          insets.right.isFinite ? math.max(0.0, insets.right) : 0.0,
          insets.bottom.isFinite ? math.max(0.0, insets.bottom) : 0.0,
        );

  /// Returns [data] unchanged when all insets are finite and non-negative, or
  /// a copy with negative or non-finite edges clamped to zero.
  static MediaQueryData sanitize(MediaQueryData data) {
    final viewInsets = _clampNonNegative(data.viewInsets);
    final padding = _clampNonNegative(data.padding);
    final viewPadding = _clampNonNegative(data.viewPadding);
    if (identical(viewInsets, data.viewInsets) &&
        identical(padding, data.padding) &&
        identical(viewPadding, data.viewPadding)) {
      return data;
    }
    return data.copyWith(
      viewInsets: viewInsets,
      padding: padding,
      viewPadding: viewPadding,
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return MediaQuery(data: sanitize(media), child: child);
  }
}

/// Tab navigation configuration merged into the Duo vertical rail on compact
/// outer-screen tab roots (Artboard 17.1).
@immutable
class DuoVerticalTabs {
  const DuoVerticalTabs({
    required this.selectedIndex,
    required this.items,
    required this.onSelected,
    this.searchAction,
  });

  final int selectedIndex;
  final List<LiquidGlassTabItem> items;
  final ValueChanged<int> onSelected;
  final LiquidGlassAction? searchAction;
}

/// Page-level back and header actions contributed to the Duo vertical rail.
@immutable
class DuoRailEntry {
  const DuoRailEntry({
    this.backAction,
    this.actionsBuilder,
    this.actionsKey,
  });

  final LiquidGlassAction? backAction;
  final List<LiquidGlassAction> Function(BuildContext anchor)? actionsBuilder;
  final Key? actionsKey;
}

/// Holds the active detail page's rail actions without rebuilding the page.
class DuoRailController extends ChangeNotifier {
  final Map<Object, DuoRailEntry> _entries = <Object, DuoRailEntry>{};
  bool _notifyScheduled = false;
  bool _disposed = false;

  DuoRailEntry? get current => _entries.isEmpty ? null : _entries.values.last;

  void set(Object token, DuoRailEntry entry, {bool notify = true}) {
    _entries[token] = entry;
    if (notify) _scheduleNotify();
  }

  void remove(Object token) {
    if (_entries.remove(token) != null) _scheduleNotify();
  }

  void _scheduleNotify() {
    if (_disposed || _notifyScheduled) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      notifyListeners();
      return;
    }
    _notifyScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _notifyScheduled = false;
      if (!_disposed) notifyListeners();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    _entries.clear();
    super.dispose();
  }
}

/// Exposes the Duo vertical rail slot only to the detail pane so sidebar
/// widgets never hijack the conversation's vertical rail.
class DuoRailScope extends InheritedWidget {
  const DuoRailScope({
    super.key,
    required this.controller,
    required this.active,
    required this.showBack,
    required super.child,
  });

  final DuoRailController controller;
  final bool active;
  final bool showBack;

  static DuoRailScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DuoRailScope>();

  @override
  bool updateShouldNotify(DuoRailScope oldWidget) =>
      controller != oldWidget.controller ||
      active != oldWidget.active ||
      showBack != oldWidget.showBack;
}

/// Registers [entry] with the nearest active [DuoRailScope] for the lifetime
/// of this widget.
class DuoRailContribution extends StatefulWidget {
  const DuoRailContribution({
    super.key,
    required this.entry,
    required this.child,
  });

  final DuoRailEntry entry;
  final Widget child;

  @override
  State<DuoRailContribution> createState() => _DuoRailContributionState();
}

class _DuoRailContributionState extends State<DuoRailContribution> {
  final Object _token = Object();
  DuoRailController? _controller;

  void _sync({required bool notify}) {
    final scope = DuoRailScope.maybeOf(context);
    final next = scope != null && scope.active ? scope.controller : null;
    if (!identical(_controller, next)) {
      _controller?.remove(_token);
      _controller = next;
    }
    _controller?.set(_token, widget.entry, notify: notify);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync(notify: true);
  }

  @override
  void didUpdateWidget(DuoRailContribution oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync(notify: true);
  }

  @override
  void dispose() {
    _controller?.remove(_token);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Keep the latest closures immediately visible to sibling rail builds on
    // the same frame without triggering a synchronous rebuild during build.
    _controller?.set(_token, widget.entry, notify: false);
    return widget.child;
  }
}

/// Safe-area vertical rail on Duo windows where UIKit reports a vertical bar
/// edge. Hosts back, page actions, and (on compact tab roots) tabs + search,
/// staying strictly below/above active system occlusions.
class DuoVerticalRail extends StatelessWidget {
  const DuoVerticalRail({
    super.key,
    required this.layout,
    required this.controller,
    this.verticalTabs,
  });

  final DuoWindowLayout layout;
  final DuoRailController controller;
  final DuoVerticalTabs? verticalTabs;

  @override
  Widget build(BuildContext context) {
    final topInset = layout.railTop;
    final bottomInset = math.max(0.0, layout.window.height - layout.railBottom);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final entry = controller.current;
        final back = entry?.backAction;
        final tabs = verticalTabs;
        return Padding(
          padding: EdgeInsets.fromLTRB(6, topInset, 6, bottomInset),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final topSection = Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (back != null) ...[
                    _RailIconButton(action: back),
                    const SizedBox(height: 10),
                  ],
                  if (entry?.actionsBuilder case final buildActions?)
                    Builder(
                      builder: (anchor) {
                        final actions = buildActions(anchor);
                        if (actions.isEmpty) return const SizedBox.shrink();
                        if (actions.length == 1) {
                          return KeyedSubtree(
                            key: entry?.actionsKey,
                            child: _RailIconButton(action: actions.first),
                          );
                        }
                        return _VerticalActionCapsule(
                          key: entry?.actionsKey,
                          actions: actions,
                        );
                      },
                    ),
                ],
              );

              final bottomSection = tabs == null
                  ? null
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _VerticalTabCapsule(tabs: tabs),
                        if (tabs.searchAction case final search?) ...[
                          const SizedBox(height: 10),
                          _RailIconButton(
                            key: const ValueKey('duo-vertical-search'),
                            action: search,
                          ),
                        ],
                      ],
                    );

              if (bottomSection == null) {
                return SingleChildScrollView(
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: topSection,
                  ),
                );
              }

              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: constraints.maxHeight.isFinite
                        ? constraints.maxHeight
                        : 0,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      topSection,
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: bottomSection,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _RailIconButton extends StatelessWidget {
  const _RailIconButton({super.key, required this.action});

  final LiquidGlassAction action;

  @override
  Widget build(BuildContext context) {
    final enabled = action.onPressed != null || action.onLongPress != null;
    final foreground =
        LiquidGlassTheme.of(context).colors.foreground ??
        Theme.of(context).colorScheme.onSurface;
    return Tooltip(
      message: action.label,
      triggerMode: action.onLongPress == null
          ? null
          : TooltipTriggerMode.manual,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: action.label,
        excludeSemantics: true,
        onTap: action.onPressed == null
            ? null
            : () {
                Feedback.forTap(context);
                action.onPressed!();
              },
        onLongPress: action.onLongPress,
        onLongPressHint: action.longPressSemanticLabel,
        child: LiquidGlassSurface(
          radius: AppRadius.xl,
          style: LiquidGlassSurfaceStyle.control,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: ValueKey(action.id),
              borderRadius: BorderRadius.circular(AppRadius.xl),
              onTap: action.onPressed,
              onLongPress: action.onLongPress,
              child: SizedBox.square(
                dimension: 56,
                child: Center(
                  child: Icon(
                    action.icon ?? Icons.more_horiz,
                    size: 22,
                    color: enabled
                        ? foreground
                        : AppColors.of(context).textTertiary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _VerticalActionCapsule extends StatelessWidget {
  const _VerticalActionCapsule({super.key, required this.actions});

  final List<LiquidGlassAction> actions;

  @override
  Widget build(BuildContext context) {
    final foreground =
        LiquidGlassTheme.of(context).colors.foreground ??
        Theme.of(context).colorScheme.onSurface;
    return LiquidGlassSurface(
      radius: 26,
      style: LiquidGlassSurfaceStyle.control,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final action in actions)
            Tooltip(
              message: action.label,
              triggerMode: action.onLongPress == null
                  ? null
                  : TooltipTriggerMode.manual,
              child: Semantics(
                button: true,
                enabled: action.onPressed != null || action.onLongPress != null,
                label: action.label,
                excludeSemantics: true,
                onTap: action.onPressed == null
                    ? null
                    : () {
                        Feedback.forTap(context);
                        action.onPressed!();
                      },
                onLongPress: action.onLongPress,
                onLongPressHint: action.longPressSemanticLabel,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    key: ValueKey(action.id),
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    onTap: action.onPressed,
                    onLongPress: action.onLongPress,
                    child: SizedBox(
                      width: 56,
                      height: 48,
                      child: Center(
                        child: Icon(
                          action.icon ?? Icons.more_horiz,
                          size: 22,
                          color:
                              action.onPressed == null &&
                                  action.onLongPress == null
                              ? AppColors.of(context).textTertiary
                              : foreground,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _VerticalTabCapsule extends StatelessWidget {
  const _VerticalTabCapsule({required this.tabs});

  final DuoVerticalTabs tabs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = AppColors.of(context);
    final glassColors = LiquidGlassTheme.of(context).colors;
    final selectedAccent =
        glassColors.selectedForeground ??
        glassColors.accent ??
        colors.running.main;
    final unselectedColor =
        glassColors.foreground ?? theme.colorScheme.onSurface;
    final dark = theme.brightness == Brightness.dark;
    final solid = LiquidGlassTheme.modeOf(context) == LiquidGlassMode.opaque;
    return LiquidGlassSurface(
      key: const ValueKey('duo-vertical-tab-bar'),
      radius: 28,
      style: LiquidGlassSurfaceStyle.control,
      padding: const EdgeInsets.all(4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < tabs.items.length; i++)
            _VerticalTabButton(
              item: tabs.items[i],
              selected: i == tabs.selectedIndex,
              selectedColor: selectedAccent,
              unselectedColor: unselectedColor,
              selectedFill: solid
                  ? colors.surface2
                  : theme.colorScheme.onSurface.withValues(
                      alpha: dark ? .14 : .08,
                    ),
              onTap: () => tabs.onSelected(i),
            ),
        ],
      ),
    );
  }
}

class _VerticalTabButton extends StatelessWidget {
  const _VerticalTabButton({
    required this.item,
    required this.selected,
    required this.selectedColor,
    required this.unselectedColor,
    required this.selectedFill,
    required this.onTap,
  });

  final LiquidGlassTabItem item;
  final bool selected;
  final Color selectedColor;
  final Color unselectedColor;
  final Color selectedFill;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final iconColor = selected ? selectedColor : unselectedColor;
    final icon = Icon(
      selected ? (item.selectedIcon ?? item.icon) : item.icon,
      size: 22,
      color: iconColor,
    );
    return Tooltip(
      message: item.label,
      child: Semantics(
        button: true,
        selected: selected,
        label: item.badge == null ? item.label : '${item.label}, ${item.badge}',
        excludeSemantics: true,
        onTap: onTap,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            onTap: onTap,
            child: Container(
              width: 48,
              height: 48,
              decoration: selected
                  ? BoxDecoration(color: selectedFill, shape: BoxShape.circle)
                  : null,
              alignment: Alignment.center,
              child: item.badge == null
                  ? icon
                  : Badge(label: Text(item.badge!), child: icon),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shows a solid alert, constrained to the active pane on a split display.
Future<T?> showPaneAwareAlert<T>({
  required BuildContext context,
  required List<LiquidGlassAlertAction<T>> actions,
  Widget? title,
  Widget? content,
  LiquidGlassAlertStyle style = LiquidGlassAlertStyle.alert,
  bool barrierDismissible = true,
  String? semanticLabel,
}) {
  final stableActions = List<LiquidGlassAlertAction<T>>.unmodifiable(actions);
  return _showPaneDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: _modalBarrierColor(context),
    slide: false,
    builder: (dialogContext) => _PaneAlert<T>(
      title: title,
      content: content,
      actions: stableActions,
      style: style,
      semanticLabel: semanticLabel,
    ),
  );
}

/// Shows a solid sheet constrained to the active pane on a split display.
Future<T?> showPaneAwareSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  String? semanticLabel,
  bool barrierDismissible = true,
  bool enableDrag = true,
  bool showDragHandle = true,
  bool allowGlassControls = false,
}) {
  return _showPaneDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: _modalBarrierColor(context),
    slide: true,
    builder: (_) => _PaneSheet(
      builder: builder,
      enableDrag: enableDrag,
      showDragHandle: showDragHandle,
      semanticLabel: semanticLabel,
      allowGlassControls: allowGlassControls,
    ),
  );
}

/// Shows a glass popover constrained to the active detail pane when a
/// separating fold or Duo vertical bar is present, and delegates directly to
/// [showLiquidGlassPopover] otherwise.
Future<T?> showPaneAwarePopover<T>({
  required BuildContext context,
  required BuildContext anchorContext,
  required WidgetBuilder builder,
  double width = 320,
  double maxHeight = 480,
  double gap = 8,
  bool fitContent = false,
  String? semanticLabel,
  bool solid = false,
}) {
  if (!anchorContext.mounted) return Future<T?>.value();
  if (!solid && DuoWindowLayout.of(context).modalPaneBounds == null) {
    return showLiquidGlassPopover<T>(
      context: context,
      anchorContext: anchorContext,
      width: width,
      maxHeight: maxHeight,
      gap: gap,
      fitContent: fitContent,
      semanticLabel: semanticLabel,
      // Keep the underlying controls in their static replacements while the
      // floating glass panel is visible.
      builder: (context) =>
          LiquidGlassOverlayGuard(child: Builder(builder: builder)),
    );
  }
  return _showPaneDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierColor: Colors.black.withValues(alpha: .08),
    slide: false,
    builder: (_) => _PanePopover(
      anchorContext: anchorContext,
      builder: builder,
      width: width,
      maxHeight: maxHeight,
      gap: gap,
      fitContent: fitContent,
      semanticLabel: semanticLabel,
      solid: solid,
    ),
  );
}

Color _modalBarrierColor(BuildContext context) => Colors.black.withValues(
  alpha: Theme.of(context).brightness == Brightness.dark ? .48 : .2,
);

Future<T?> _showPaneDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required bool barrierDismissible,
  required Color barrierColor,
  required bool slide,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final glass = LiquidGlassTheme.of(context);
  final localGlass = glass == LiquidGlassTheme.of(navigator.context)
      ? null
      : glass;
  final reduceMotion = reduceMotionOf(context);
  return navigator.push<T>(
    _PanePopupRoute<T>(
      builder: builder,
      dismissible: barrierDismissible,
      label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: barrierColor,
      themes: themes,
      localGlass: localGlass,
      reduceMotion: reduceMotion,
      slide: slide,
    ),
  );
}

/// Full-window popup route whose child positions itself inside
/// [DuoWindowLayout.modalPaneBounds] instead of letting [DisplayFeatureSubScreen]
/// lock it to the leading sub-screen.
class _PanePopupRoute<T> extends PopupRoute<T> {
  _PanePopupRoute({
    required this.builder,
    required this.dismissible,
    required this.label,
    required this.barrierColor,
    required this.themes,
    required this.localGlass,
    required this.reduceMotion,
    required this.slide,
  }) : super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);

  final WidgetBuilder builder;
  final bool dismissible;
  final String label;
  @override
  final Color barrierColor;
  final CapturedThemes themes;
  final LiquidGlassThemeData? localGlass;
  final bool reduceMotion;
  final bool slide;

  @override
  bool get barrierDismissible => dismissible;

  @override
  String get barrierLabel => label;

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : const Duration(milliseconds: 220);

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : const Duration(milliseconds: 180);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    Widget result = LiquidGlassOverlayGuard(child: Builder(builder: builder));
    if (localGlass case final local?) {
      final root = LiquidGlassTheme.of(context);
      result = LiquidGlassTheme(
        data: local.copyWith(
          reduceTransparency: root.reduceTransparency,
          reduceMotion: root.reduceMotion,
        ),
        child: result,
      );
    }
    return themes.wrap(result);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (reduceMotion || reduceMotionOf(context)) return child;
    final curve = animation.drive(CurveTween(curve: Curves.easeOutCubic));
    return FadeTransition(
      opacity: curve,
      child: slide
          ? SlideTransition(
              position: Tween(
                begin: const Offset(0, .08),
                end: Offset.zero,
              ).animate(curve),
              child: child,
            )
          : child,
    );
  }
}

class _PaneAlert<T> extends StatelessWidget {
  const _PaneAlert({
    required this.title,
    required this.content,
    required this.actions,
    required this.style,
    required this.semanticLabel,
  });

  final Widget? title;
  final Widget? content;
  final List<LiquidGlassAlertAction<T>> actions;
  final LiquidGlassAlertStyle style;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final media = MediaQuery.of(context);
    final duo = DuoWindowLayout.of(context);
    final pane = duo.modalPaneBounds ?? (Offset.zero & media.size);
    final paneMedia = paneMediaQuery(media, pane);
    final isSheet = style == LiquidGlassAlertStyle.actionSheet;
    final sideBySide =
        !isSheet && actions.length == 2 && media.textScaler.scale(17) <= 22;
    final hasText = title != null || content != null;

    Widget button(LiquidGlassAlertAction<T> action) => TextButton(
      onPressed: action.enabled
          ? () => Navigator.of(
              context,
            ).pop<T>(action.cancel ? null : action.value)
          : null,
      style: TextButton.styleFrom(
        enableFeedback: false,
        minimumSize: const Size(48, 52),
        foregroundColor: action.destructive
            ? theme.colorScheme.error
            : LiquidGlassTheme.of(context).colors.accent ??
                  theme.colorScheme.primary,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: const RoundedRectangleBorder(),
        textStyle: theme.textTheme.titleMedium?.copyWith(
          fontWeight: action.cancel ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      child: Text(action.label, textAlign: TextAlign.center),
    );

    final orderedPair = sideBySide
        ? (actions.first.cancel || !actions.last.cancel
              ? actions
              : actions.reversed.toList())
        : actions;

    final paneBottomInset = _paneBottomInset(media, pane);
    return Padding(
      padding: paneInsets(media.size, pane),
      child: MediaQuery(
        data: paneMedia,
        child: Padding(
          padding: EdgeInsets.only(bottom: paneBottomInset),
          child: SafeArea(
            minimum: const EdgeInsets.all(16),
            child: Align(
              alignment: isSheet ? Alignment.bottomCenter : Alignment.center,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: isSheet ? 480 : 360),
                child: Semantics(
                  scopesRoute: true,
                  namesRoute: true,
                  label:
                      semanticLabel ??
                      MaterialLocalizations.of(context).alertDialogLabel,
                  explicitChildNodes: true,
                  child: AppSolidSurface(
                    key: const ValueKey('duo-pane-alert-surface'),
                    radius: 28,
                    child: Material(
                      color: Colors.transparent,
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (hasText)
                              Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (title != null)
                                      DefaultTextStyle.merge(
                                        style: theme.textTheme.titleLarge,
                                        textAlign: TextAlign.center,
                                        child: title!,
                                      ),
                                    if (title != null && content != null)
                                      const SizedBox(height: 12),
                                    ?content,
                                  ],
                                ),
                              ),
                            if (sideBySide) ...[
                              const Divider(height: 1),
                              IntrinsicHeight(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(child: button(orderedPair.first)),
                                    const VerticalDivider(width: 1),
                                    Expanded(child: button(orderedPair.last)),
                                  ],
                                ),
                              ),
                            ] else
                              for (final action in actions) ...[
                                if (hasText || action != actions.first)
                                  const Divider(height: 1),
                                button(action),
                              ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PaneSheet extends StatefulWidget {
  const _PaneSheet({
    required this.builder,
    required this.enableDrag,
    required this.showDragHandle,
    required this.semanticLabel,
    required this.allowGlassControls,
  });

  final WidgetBuilder builder;
  final bool enableDrag;
  final bool showDragHandle;
  final String? semanticLabel;
  final bool allowGlassControls;

  @override
  State<_PaneSheet> createState() => _PaneSheetState();
}

class _PaneSheetState extends State<_PaneSheet>
    with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  late final AnimationController _pulled = AnimationController.unbounded(
    vsync: this,
  );
  bool _closing = false;

  @override
  void dispose() {
    _pulled.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _dismiss() {
    if (_closing || !mounted || !ModalRoute.of(context)!.isCurrent) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  void _pull(DragUpdateDetails details) {
    if (_closing) return;
    _pulled.value = (_pulled.value + details.delta.dy).clamp(
      0.0,
      double.infinity,
    );
  }

  void _release([DragEndDetails? details]) {
    if (_closing) return;
    final split = DuoWindowLayout.of(context).modalPaneBounds != null;
    final height =
        (_panel.currentContext?.findRenderObject() as RenderBox?)?.size.height;
    if (_pulled.value > (split ? 72 : (height ?? 0) * .25) ||
        (details?.primaryVelocity ?? 0) > (split ? 700 : 900)) {
      _dismiss();
    } else if (reduceMotionOf(context)) {
      _pulled.value = 0;
    } else {
      _pulled.animateTo(
        0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    }
  }

  final _panel = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final duo = DuoWindowLayout.of(context);
    final pane = duo.modalPaneBounds ?? (Offset.zero & media.size);
    final paneMedia = paneMediaQuery(media, pane);
    final paneBottomInset = _paneBottomInset(media, pane);
    return Padding(
      padding: paneInsets(media.size, pane),
      child: MediaQuery(
        data: paneMedia,
        child: Padding(
          padding: EdgeInsets.only(bottom: paneBottomInset),
          child: SafeArea(
            minimum: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: LayoutBuilder(
              builder: (context, constraints) => Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 640,
                    maxHeight: constraints.maxHeight * .92,
                  ),
                  child: AnimatedBuilder(
                    animation: _pulled,
                    builder: (context, child) => Transform.translate(
                      offset: Offset(0, _pulled.value),
                      child: child,
                    ),
                    child: Semantics(
                      key: _panel,
                      scopesRoute: true,
                      namesRoute: true,
                      label:
                          widget.semanticLabel ??
                          MaterialLocalizations.of(context).dialogLabel,
                      explicitChildNodes: true,
                      child: AppSolidSurface(
                        key: const ValueKey('liquid-glass-sheet-surface'),
                        radius: 28,
                        allowGlassControls: widget.allowGlassControls,
                        child: Material(
                          color: Colors.transparent,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (widget.showDragHandle)
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onVerticalDragUpdate: widget.enableDrag
                                      ? _pull
                                      : null,
                                  onVerticalDragEnd: widget.enableDrag
                                      ? _release
                                      : null,
                                  onVerticalDragCancel: widget.enableDrag
                                      ? _release
                                      : null,
                                  child: SizedBox(
                                    key: const ValueKey(
                                      'liquid-glass-sheet-handle',
                                    ),
                                    height: 32,
                                    width: double.infinity,
                                    child: Center(
                                      child: Container(
                                        height: 5,
                                        width: 36,
                                        decoration: BoxDecoration(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurface
                                              .withValues(alpha: .25),
                                          borderRadius: BorderRadius.circular(
                                            AppRadius.sm,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              Flexible(
                                child: PrimaryScrollController(
                                  controller: _scroll,
                                  child: MediaQuery.removePadding(
                                    context: context,
                                    removeTop: true,
                                    removeBottom: true,
                                    child: MediaQuery.removeViewInsets(
                                      context: context,
                                      removeBottom: true,
                                      child: Builder(builder: widget.builder),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PanePopover extends StatefulWidget {
  const _PanePopover({
    required this.anchorContext,
    required this.builder,
    required this.width,
    required this.maxHeight,
    required this.gap,
    required this.fitContent,
    required this.semanticLabel,
    required this.solid,
  });

  final BuildContext anchorContext;
  final WidgetBuilder builder;
  final double width;
  final double maxHeight;
  final double gap;
  final bool fitContent;
  final String? semanticLabel;
  final bool solid;

  @override
  State<_PanePopover> createState() => _PanePopoverState();
}

class _PanePopoverState extends State<_PanePopover> {
  Rect? _anchor;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(_updateAnchor);
  }

  void _updateAnchor([Duration? _]) {
    if (!mounted || _closing) return;
    final source = widget.anchorContext;
    final box = source.mounted ? source.findRenderObject() : null;
    final overlay = Navigator.of(context).overlay?.context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        overlay is! RenderBox ||
        !overlay.attached) {
      _closing = true;
      final route = ModalRoute.of(context)!;
      if (!route.isActive) return;
      final navigator = Navigator.of(context);
      if (route.isCurrent) {
        navigator.pop();
      } else {
        navigator.removeRoute(route);
      }
      return;
    }
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(overlay),
      Offset.zero & box.size,
    );
    if (rect.isFinite && _anchor != rect) {
      setState(() => _anchor = rect);
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final duo = DuoWindowLayout.of(context);
    final pane = duo.modalPaneBounds ?? (Offset.zero & media.size);
    final anchor = _anchor;
    if (anchor == null) return const SizedBox.expand();
    final safeTop = math.max(pane.top + 12, media.padding.top + 12);
    final safeBottom = math.min(
      pane.bottom - 12,
      media.size.height -
          math.max(media.padding.bottom, media.viewInsets.bottom) -
          12,
    );
    final safeLeft = math.max(pane.left + 12, media.padding.left + 12);
    final safeRight = math.min(
      pane.right - 12,
      media.size.width - media.padding.right - 12,
    );
    final bounds = Rect.fromLTRB(
      math.min(safeLeft, safeRight),
      math.min(safeTop, safeBottom),
      math.max(safeLeft, safeRight),
      math.max(safeTop, safeBottom),
    );
    final content = Material(
      color: Colors.transparent,
      child: Builder(builder: widget.builder),
    );
    const surfaceKey = ValueKey('liquid-glass-popover-surface');
    return CustomSingleChildLayout(
      delegate: _PanePopoverLayout(
        anchor: anchor,
        bounds: bounds,
        width: widget.width,
        maxHeight: widget.maxHeight,
        gap: widget.gap,
        fitContent: widget.fitContent,
        direction: Directionality.of(context),
      ),
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        label:
            widget.semanticLabel ??
            MaterialLocalizations.of(context).popupMenuLabel,
        explicitChildNodes: true,
        child: widget.solid
            ? AppSolidSurface(key: surfaceKey, radius: 24, child: content)
            : LiquidGlassSurface(key: surfaceKey, radius: 24, child: content),
      ),
    );
  }
}

class _PanePopoverLayout extends SingleChildLayoutDelegate {
  const _PanePopoverLayout({
    required this.anchor,
    required this.bounds,
    required this.width,
    required this.maxHeight,
    required this.gap,
    required this.fitContent,
    required this.direction,
  });

  final Rect anchor;
  final Rect bounds;
  final double width;
  final double maxHeight;
  final double gap;
  final bool fitContent;
  final TextDirection direction;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxWidth = math.min(width, bounds.width);
    return BoxConstraints(
      minWidth: fitContent ? math.min(160, maxWidth) : maxWidth,
      maxWidth: maxWidth,
      maxHeight: math.min(maxHeight, bounds.height),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final below = bounds.bottom - anchor.bottom - gap;
    final above = anchor.top - bounds.top - gap;
    final useBelow = below >= childSize.height || below >= above;
    final x = direction == TextDirection.ltr
        ? anchor.left
        : anchor.right - childSize.width;
    final y = useBelow
        ? anchor.bottom + gap
        : anchor.top - gap - childSize.height;
    return Offset(
      x.clamp(
        bounds.left,
        math.max(bounds.left, bounds.right - childSize.width),
      ),
      y.clamp(
        bounds.top,
        math.max(bounds.top, bounds.bottom - childSize.height),
      ),
    );
  }

  @override
  bool shouldRelayout(_PanePopoverLayout oldDelegate) =>
      anchor != oldDelegate.anchor ||
      bounds != oldDelegate.bounds ||
      width != oldDelegate.width ||
      maxHeight != oldDelegate.maxHeight ||
      gap != oldDelegate.gap ||
      fitContent != oldDelegate.fitContent ||
      direction != oldDelegate.direction;
}
