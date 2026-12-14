import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'adaptive_layout.dart';
import 'duo_layout.dart';
import 'tokens.dart';

/// Large inline title of a tab root. Every tab uses this so titles keep one
/// size, weight and position when switching tabs, whether or not the page has
/// glass actions. Pass [padding] when the surrounding list already supplies
/// the horizontal gutter.
class AppLargeTitle extends StatelessWidget {
  const AppLargeTitle(
    this.title, {
    super.key,
    this.subtitle,
    this.subtitleMeta,
    this.subtitleMetaKey,
    this.subtitleKey,
    this.onSubtitleTap,
    this.actions = const [],
    this.actionsKey,
    this.showSidebar = true,
    this.padding = const EdgeInsets.fromLTRB(
      AppSpace.gutter,
      12,
      AppSpace.gutter,
      8,
    ),
  });
  final String title;
  final String? subtitle;
  final String? subtitleMeta;
  final Key? subtitleMetaKey;
  final Key? subtitleKey;
  final VoidCallback? onSubtitleTap;
  final List<LiquidGlassAction> actions;
  final Key? actionsKey;
  final bool showSidebar;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final sidebar = showSidebar ? _sidebarHeaderAction(context) : null;
    final rail = DuoRailScope.maybeOf(context);
    final mergeIntoRail = showSidebar && rail != null && rail.active;
    final theme = Theme.of(context);
    final sub = subtitle;
    final meta = subtitleMeta;
    final hasSub = sub != null && sub.isNotEmpty;
    final hasMeta = meta != null && meta.isNotEmpty;
    Widget? subtitleWidget;
    if (hasSub || hasMeta) {
      final metaStyle = AppText.meta.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      );
      final combinedLabel = [if (hasSub) sub, if (hasMeta) meta].join(' · ');
      final row = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasSub)
            Flexible(
              child: Text(
                sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: metaStyle,
              ),
            ),
          if (hasSub && hasMeta) Text(' · ', style: metaStyle),
          if (hasMeta)
            Flexible(
              child: Text(
                meta,
                key: subtitleMetaKey,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: metaStyle,
              ),
            ),
          if (onSubtitleTap != null) ...[
            const SizedBox(width: 2),
            Icon(
              Icons.keyboard_arrow_down,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ],
      );
      subtitleWidget = onSubtitleTap == null
          ? Padding(
              key: subtitleKey,
              padding: const EdgeInsets.only(top: 2),
              child: row,
            )
          : Semantics(
              button: true,
              label: combinedLabel,
              child: InkWell(
                key: subtitleKey,
                borderRadius: BorderRadius.circular(AppRadius.sm),
                onTap: onSubtitleTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: row,
                ),
              ),
            );
    }
    final header = Padding(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            // The glass capsule is 48 high; reserve the same height without actions
            // so the title does not jump between tabs.
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                if (sidebar != null) ...[
                  LiquidGlassButtonGroup(actions: [sidebar]),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      title,
                      key: const ValueKey('large-title-heading'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.headlineMedium?.merge(
                        AppText.largeTitle,
                      ),
                    ),
                  ),
                ),
                if (!mergeIntoRail && actions.isNotEmpty)
                  KeyedSubtree(
                    key: actionsKey,
                    child: LiquidGlassButtonGroup(actions: actions),
                  ),
              ],
            ),
          ),
          ?subtitleWidget,
        ],
      ),
    );
    if (!mergeIntoRail) return header;
    return DuoRailContribution(
      entry: DuoRailEntry(
        actionsBuilder: actions.isEmpty ? null : (_) => actions,
        actionsKey: actionsKey,
      ),
      child: header,
    );
  }
}

/// The navigation bar of every pushed page: a glass back action, the title
/// with an optional [subtitle] line, and optional trailing glass actions.
/// Replaces Material's AppBar so pages share one header whatever they
/// contain.
LiquidGlassNavigationBar appNavigationBar(
  BuildContext context, {
  required String title,
  String? subtitle,
  List<LiquidGlassAction> actions = const [],
  bool back = true,
}) => LiquidGlassNavigationBar(
  title: title,
  subtitle: subtitle,
  leading: [
    ?_sidebarHeaderAction(context),
    if (back && Navigator.canPop(context))
      LiquidGlassAction(
        id: 'back',
        label: MaterialLocalizations.of(context).backButtonTooltip,
        icon: Icons.arrow_back_ios_new,
        sfSymbol: 'chevron.left',
        onPressed: () => Navigator.maybePop(context),
      ),
  ],
  actions: actions,
);

/// Lets a surrounding layout adapt header actions to its presentation.
class AppPageHeaderActions extends InheritedWidget {
  const AppPageHeaderActions({
    super.key,
    this.adapt,
    this.showSidebar = true,
    required super.child,
  });

  final List<LiquidGlassAction> Function(List<LiquidGlassAction>)? adapt;
  final bool showSidebar;

  static AppPageHeaderActions? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppPageHeaderActions>();

  @override
  bool updateShouldNotify(AppPageHeaderActions oldWidget) =>
      adapt != oldWidget.adapt || showSidebar != oldWidget.showSidebar;
}

LiquidGlassAction? _sidebarHeaderAction(BuildContext context) =>
    AppPageHeaderActions.of(context)?.showSidebar == false
    ? null
    : SidebarScope.of(context)?.action;

/// The header of a pushed page that names what it shows, such as a
/// conversation: a glass back button, a centred title of at most two lines
/// with a [detail] line below it, and trailing glass actions in one capsule.
/// [actions] receives the capsule's context to anchor menus to it.
class AppPageHeader extends StatelessWidget {
  const AppPageHeader({
    super.key,
    required this.title,
    this.detail,
    this.detailContent,
    this.alignTitleStart = false,
    required this.actions,
    this.actionsKey,
    this.titleAction,
    this.statusDot,
  });
  final String title;
  final String? detail;
  final Widget? detailContent;
  final bool alignTitleStart;
  final List<LiquidGlassAction> Function(BuildContext anchor) actions;
  final Key? actionsKey;
  final ({String id, String label, ValueChanged<BuildContext> onTap})?
  titleAction;
  final ({Key? key, String label, Color color})? statusDot;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sidebar = _sidebarHeaderAction(context);
    final action = titleAction;
    final rail = DuoRailScope.maybeOf(context);
    final mergeIntoRail =
        AppPageHeaderActions.of(context)?.showSidebar != false &&
        rail != null &&
        rail.active;
    final leadingTitle = mergeIntoRail || alignTitleStart;
    final textAlign = leadingTitle ? TextAlign.start : TextAlign.center;
    final heading = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Flexible(
          child: Semantics(
            header: true,
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: textAlign,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        if (action != null)
          Icon(
            Icons.keyboard_arrow_down,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
      ],
    );
    final dot = statusDot;
    final dotWidget = dot == null
        ? null
        : Tooltip(
            message: dot.label,
            child: Semantics(
              key: dot.key,
              liveRegion: true,
              label: dot.label,
              child: Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: dot.color,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          );
    final titleContent = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: leadingTitle
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        heading,
        if (detailContent != null) ...[
          const SizedBox(height: 2),
          detailContent!,
        ] else if (detail != null) ...[
          const SizedBox(height: 2),
          Text(
            detail!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: textAlign,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
    final titleWidget = action == null
        ? titleContent
        : Builder(
            builder: (anchor) {
              void open() => action.onTap(anchor);
              return Semantics(
                key: ValueKey(action.id),
                identifier: action.id,
                label: action.label,
                value: detail == null ? title : '$title, $detail',
                button: true,
                onTap: open,
                excludeSemantics: true,
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  onTap: open,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Align(
                      alignment: mergeIntoRail
                          ? AlignmentDirectional.centerStart
                          : Alignment.center,
                      child: titleContent,
                    ),
                  ),
                ),
              );
            },
          );
    final canPop = Navigator.canPop(context);
    if (mergeIntoRail) {
      final backLabel = MaterialLocalizations.of(context).backButtonTooltip;
      return DuoRailContribution(
        entry: DuoRailEntry(
          backAction: rail.showBack && canPop
              ? LiquidGlassAction(
                  id: 'page-back',
                  label: backLabel,
                  icon: Icons.arrow_back_ios_new,
                  sfSymbol: 'chevron.left',
                  onPressed: () => Navigator.maybePop(context),
                )
              : null,
          actionsKey: actionsKey,
          actionsBuilder: (anchor) {
            final supplied = actions(anchor);
            return AppPageHeaderActions.of(anchor)?.adapt?.call(supplied) ??
                supplied;
          },
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.gutter,
            8,
            AppSpace.gutter,
            8,
          ),
          child: Row(
            children: [
              if (sidebar != null) ...[
                LiquidGlassButtonGroup(actions: [sidebar]),
                const SizedBox(width: 8),
              ],
              Expanded(child: titleWidget),
              if (dotWidget != null) ...[
                const SizedBox(width: 8),
                dotWidget,
              ],
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
        12,
        alignTitleStart ? 2 : 8,
        12,
        alignTitleStart ? 2 : 8,
      ),
      child: Row(
        children: [
          if (sidebar != null) ...[
            LiquidGlassButtonGroup(actions: [sidebar]),
            const SizedBox(width: 8),
          ],
          if (canPop) ...[
            LiquidGlassButton(
              id: 'page-back',
              semanticLabel: MaterialLocalizations.of(context).backButtonTooltip,
              sfSymbol: 'chevron.left',
              icon: Icons.arrow_back_ios_new,
              onPressed: () => Navigator.maybePop(context),
            ),
            const SizedBox(width: 8),
          ] else if (sidebar == null && !alignTitleStart)
            const SizedBox(width: 56),
          Expanded(child: titleWidget),
          if (dotWidget != null) ...[
            const SizedBox(width: 6),
            dotWidget,
          ],
          const SizedBox(width: 8),
          Builder(
            builder: (anchor) {
              final supplied = actions(anchor);
              final items =
                  AppPageHeaderActions.of(anchor)?.adapt?.call(supplied) ??
                  supplied;
              // Without actions, the same width keeps the title centred.
              return items.isEmpty
                  ? const SizedBox(width: 48)
                  : LiquidGlassButtonGroup(key: actionsKey, actions: items);
            },
          ),
        ],
      ),
    );
  }
}

/// A row of glass controls at the bottom of a page: [leading] at the start
/// and [trailing] at the end. When both do not fit, as with large text on a
/// narrow screen, the row scrolls sideways rather than squeezing the
/// buttons.
class AppBottomBar extends StatelessWidget {
  const AppBottomBar({super.key, required this.leading, this.trailing});
  final Widget leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: constraints.maxWidth.isFinite
              ? math.max(0, constraints.maxWidth - 32)
              : 0,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            leading,
            if (trailing != null) ...[const SizedBox(width: 12), trailing!],
          ],
        ),
      ),
    ),
  );
}

/// Shifts a text button toward the page gutter by the button's own padding, so
/// its label rather than its invisible edge lines up with the content above.
class AlignToGutter extends StatelessWidget {
  const AlignToGutter({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: Offset(
      Directionality.of(context) == TextDirection.rtl ? 16 : -16,
      0,
    ),
    child: child,
  );
}

/// Height of the gradual fade tail extending beneath a floating top header.
const double kTopScrollEdgeFadeTail = 44;

/// Continuous progressive scrim behind a floating top header.
///
/// Alpha decreases monotonically from `1` at the top edge to `0` at
/// `headerBottom + fadeTail` with no flat opaque shelf, while keeping the
/// status bar, title and subtitle legible over scrolled content.
LinearGradient progressiveTopEdgeGradient(
  Color background, {
  required double headerBottom,
  double fadeTail = kTopScrollEdgeFadeTail,
}) {
  final total = headerBottom + fadeTail;
  final split = total > 0 ? (headerBottom / total).clamp(0.2, 0.9) : 0.7;
  return LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      background,
      background.withValues(alpha: .97),
      background.withValues(alpha: .91),
      background.withValues(alpha: .78),
      background.withValues(alpha: .34),
      background.withValues(alpha: 0),
    ],
    stops: [
      0,
      split * 0.45,
      split * 0.78,
      split,
      split + (1 - split) * 0.45,
      1,
    ],
  );
}

/// Softens scrolled content beneath floating top and bottom glass chrome.
///
/// Delegates bottom progressive fade to [LiquidGlassScrollEdgeEffect] and
/// applies [progressiveTopEdgeGradient] at the top so header titles and
/// subtitles remain readable without an opaque block. Reduced transparency and
/// high contrast switch both edges to opaque bands with hairline dividers.
class AppScrollEdgeEffect extends StatefulWidget {
  const AppScrollEdgeEffect({
    super.key,
    required this.child,
    this.top = 0,
    this.bottom = 0,
    this.color,
  }) : assert(top >= 0 && bottom >= 0);

  final Widget child;
  final double top;
  final double bottom;
  final Color? color;

  @override
  State<AppScrollEdgeEffect> createState() => _AppScrollEdgeEffectState();
}

class _UserScrollAction extends ScrollAction {
  _UserScrollAction({
    required this.containsContext,
    required this.onVerticalUserScroll,
    required this.onCancelPendingReveal,
  });

  final bool Function(BuildContext) containsContext;
  final VoidCallback onVerticalUserScroll;
  final VoidCallback onCancelPendingReveal;

  ScrollableState? _targetScrollable(BuildContext? context) {
    if (context == null) return null;
    final state = Scrollable.maybeOf(context, axis: Axis.vertical);
    if (state != null && containsContext(state.context)) return state;
    final primary = PrimaryScrollController.maybeOf(context);
    if (primary == null || !primary.hasClients) return null;
    for (final position in primary.positions) {
      if (position.axis != Axis.vertical) continue;
      final notificationContext = position.context.notificationContext;
      if (notificationContext != null && containsContext(notificationContext)) {
        return Scrollable.maybeOf(notificationContext, axis: Axis.vertical);
      }
    }
    return null;
  }

  @override
  void invoke(ScrollIntent intent, [BuildContext? context]) {
    if (intent.direction == AxisDirection.up ||
        intent.direction == AxisDirection.down) {
      final state = _targetScrollable(context);
      final position = state?.position;
      if (position != null &&
          position.hasPixels &&
          position.hasViewportDimension &&
          (state!.resolvedPhysics == null ||
              state.resolvedPhysics!.shouldAcceptUserOffset(position))) {
        final increment = ScrollAction.getDirectionalIncrement(state, intent);
        final target = (position.pixels + increment).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((target - position.pixels).abs() > 0.5) {
          onVerticalUserScroll();
        } else {
          onCancelPendingReveal();
        }
      }
    }
    super.invoke(intent, context);
  }
}

class _AppScrollEdgeEffectState extends State<AppScrollEdgeEffect>
    with WidgetsBindingObserver {
  bool _underTop = false;
  bool _listeningFocus = false;
  bool _revealScheduled = false;
  bool _revealPending = false;
  bool _jumpingForReveal = false;
  bool _userScrollActive = false;
  bool _userScrollMoved = false;
  double? _userScrollStartPixels;
  FocusNode? _userScrolledFocus;
  late final _UserScrollAction _scrollAction = _UserScrollAction(
    containsContext: _containsContext,
    onVerticalUserScroll: _onUserScroll,
    onCancelPendingReveal: () => _revealPending = false,
  );

  bool get _hasOcclusion => widget.top > 0 || widget.bottom > 0;

  @override
  void initState() {
    super.initState();
    _syncFocusListener();
  }

  @override
  void didUpdateWidget(AppScrollEdgeEffect oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncFocusListener();
    if (widget.top != oldWidget.top || widget.bottom != oldWidget.bottom) {
      _scheduleFocusReveal();
    }
  }

  @override
  void dispose() {
    _revealPending = false;
    _userScrolledFocus = null;
    _resetUserScrollGesture();
    if (_listeningFocus) {
      FocusManager.instance.removeListener(_onFocusChanged);
      WidgetsBinding.instance.removeObserver(this);
      _listeningFocus = false;
    }
    super.dispose();
  }

  @override
  void handleStatusBarTap() {
    if (!mounted || !_hasOcclusion) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    final primary = PrimaryScrollController.maybeOf(context);
    if (primary == null || !primary.hasClients) return;
    for (final position in primary.positions) {
      final scrollCtx = position.context.notificationContext;
      if (scrollCtx != null &&
          position.axis == Axis.vertical &&
          position.hasPixels &&
          _containsContext(scrollCtx)) {
        if (position.pixels > position.minScrollExtent + 0.5) {
          _onUserScroll();
        } else {
          _revealPending = false;
        }
        return;
      }
    }
  }

  void _onUserScroll() {
    _revealPending = false;
    _userScrolledFocus = FocusManager.instance.primaryFocus;
  }

  void _resetUserScrollGesture() {
    _userScrollActive = false;
    _userScrollMoved = false;
    _userScrollStartPixels = null;
  }

  void _syncFocusListener() {
    final shouldListen = _hasOcclusion;
    if (shouldListen == _listeningFocus) return;
    if (shouldListen) {
      FocusManager.instance.addListener(_onFocusChanged);
      WidgetsBinding.instance.addObserver(this);
    } else {
      _revealPending = false;
      _userScrolledFocus = null;
      _resetUserScrollGesture();
      FocusManager.instance.removeListener(_onFocusChanged);
      WidgetsBinding.instance.removeObserver(this);
    }
    _listeningFocus = shouldListen;
  }

  bool _containsContext(BuildContext target) {
    if (!mounted) return false;
    var inside = false;
    target.visitAncestorElements((ancestor) {
      if (ancestor == context) {
        inside = true;
        return false;
      }
      return true;
    });
    return inside;
  }

  void _onFocusChanged() {
    if (!mounted || !_hasOcclusion) return;
    final focus = FocusManager.instance.primaryFocus;
    if (focus != _userScrolledFocus) {
      _userScrolledFocus = null;
    }
    if (focus == null || focus == _userScrolledFocus) return;
    final focusContext = focus.context;
    if (focusContext == null || !_containsContext(focusContext)) return;
    _scheduleFocusReveal();
  }

  void _scheduleFocusReveal() {
    if (!mounted || !_hasOcclusion) return;
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || focus == _userScrolledFocus) return;
    final focusContext = focus.context;
    if (focusContext == null || !_containsContext(focusContext)) return;
    final scrollable = Scrollable.maybeOf(focusContext, axis: Axis.vertical);
    final position =
        scrollable != null && _containsContext(scrollable.context)
            ? scrollable.position
            : null;
    if (position != null && position.isScrollingNotifier.value) {
      if (_userScrollMoved) {
        _onUserScroll();
      } else {
        _revealPending = false;
      }
      return;
    }
    _revealPending = true;
    if (_revealScheduled) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      final pending = _revealPending;
      _revealPending = false;
      if (!mounted || !pending) return;
      _revealFocused();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _revealFocused() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || focus == _userScrolledFocus) return;
    final focusContext = focus.context;
    if (focusContext == null ||
        !focusContext.mounted ||
        !_containsContext(focusContext)) {
      return;
    }
    final scrollable = Scrollable.maybeOf(focusContext, axis: Axis.vertical);
    if (scrollable == null || !_containsContext(scrollable.context)) {
      return;
    }
    final position = scrollable.position;
    if (!position.hasPixels || !position.hasViewportDimension) return;
    // Never interrupt an active scroll. Only lock focus when this scroll has
    // produced genuine user vertical displacement.
    if (position.isScrollingNotifier.value) {
      if (_userScrollMoved) {
        _onUserScroll();
      } else {
        _revealPending = false;
      }
      return;
    }
    final containerBox = context.findRenderObject() as RenderBox?;
    final focusBox = focusContext.findRenderObject() as RenderBox?;
    if (containerBox == null ||
        focusBox == null ||
        !containerBox.attached ||
        !focusBox.attached ||
        !containerBox.hasSize ||
        !focusBox.hasSize) {
      return;
    }
    final containerRect =
        containerBox.localToGlobal(Offset.zero) & containerBox.size;
    final focusRect = focusBox.localToGlobal(Offset.zero) & focusBox.size;
    final visibleTop = containerRect.top + widget.top;
    final visibleBottom = containerRect.bottom - widget.bottom;
    final visibleHeight = visibleBottom - visibleTop;
    if (visibleHeight <= 0) return;

    // Multi-line editors (such as a full-document read-only TextField) span
    // beyond the viewport; do not hijack scroll when already visible.
    if (focusRect.height >= visibleHeight - 1 &&
        focusRect.bottom > visibleTop &&
        focusRect.top < visibleBottom) {
      return;
    }

    var delta = 0.0;
    if (focusRect.bottom > visibleBottom + 0.5) {
      delta = focusRect.bottom - visibleBottom;
      final maxDown = focusRect.top - visibleTop;
      if (maxDown < delta) delta = math.max(0, maxDown);
    } else if (focusRect.top < visibleTop - 0.5) {
      delta = focusRect.top - visibleTop;
    }
    if (delta == 0) return;
    final target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((target - position.pixels).abs() > 0.5) {
      _jumpingForReveal = true;
      try {
        position.jumpTo(target);
      } finally {
        _jumpingForReveal = false;
      }
    }
  }

  ScrollableState? _focusedVerticalScrollable() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null ||
        !focusContext.mounted ||
        !_containsContext(focusContext)) {
      return null;
    }
    final scrollable = Scrollable.maybeOf(focusContext, axis: Axis.vertical);
    if (scrollable == null || !_containsContext(scrollable.context)) {
      return null;
    }
    return scrollable;
  }

  bool _matchesFocusedVerticalScrollable(BuildContext? notificationContext) {
    final focusedScrollable = _focusedVerticalScrollable();
    if (focusedScrollable == null) return true;
    if (notificationContext == null) return false;
    return identical(
      Scrollable.maybeOf(notificationContext, axis: Axis.vertical),
      focusedScrollable,
    );
  }

  double _clampedPixels(ScrollMetrics metrics) =>
      metrics.pixels.clamp(metrics.minScrollExtent, metrics.maxScrollExtent);

  bool _handleScrollNotification(ScrollNotification notification) {
    if (!_jumpingForReveal &&
        notification.metrics.axis == Axis.vertical &&
        _matchesFocusedVerticalScrollable(notification.context)) {
      final clamped = _clampedPixels(notification.metrics);
      if (notification is UserScrollNotification) {
        if (notification.direction == ScrollDirection.idle) {
          _resetUserScrollGesture();
        } else {
          _userScrollActive = true;
          _userScrollStartPixels ??= clamped;
          _revealPending = false;
        }
      } else if (notification is ScrollStartNotification) {
        if (notification.dragDetails != null) {
          _userScrollActive = true;
          _userScrollStartPixels ??= clamped;
          _revealPending = false;
        }
      } else if (notification is OverscrollNotification) {
        if (notification.dragDetails != null) {
          _revealPending = false;
        }
      } else if (notification is ScrollUpdateNotification) {
        if (_userScrollActive || notification.dragDetails != null) {
          _revealPending = false;
          final start = _userScrollStartPixels ?? clamped;
          _userScrollStartPixels = start;
          if ((clamped - start).abs() > 0.5) {
            _userScrollMoved = true;
            _onUserScroll();
          }
        }
      } else if (notification is ScrollEndNotification) {
        _resetUserScrollGesture();
      }
    }
    if (widget.top > 0 && notification.depth == 0) {
      return _observe(notification.metrics);
    }
    return false;
  }

  bool _observe(ScrollMetrics metrics) {
    final under = metrics.pixels > metrics.minScrollExtent + .5;
    if (under != _underTop) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _underTop = under);
      });
    }
    return false;
  }

  Widget _wrapUserScrollObservers(Widget child) => Actions(
    actions: <Type, Action<Intent>>{ScrollIntent: _scrollAction},
    child: Listener(
      behavior: HitTestBehavior.translucent,
      onPointerPanZoomStart: (_) => _revealPending = false,
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final content = LiquidGlassScrollEdgeEffect(
      bottom: widget.bottom,
      color: widget.color,
      child: widget.child,
    );
    if (!_hasOcclusion) return content;
    if (widget.top <= 0) {
      return _wrapUserScrollObservers(
        NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: content,
        ),
      );
    }
    final theme = Theme.of(context);
    final background = widget.color ?? theme.scaffoldBackgroundColor;
    final opaque =
        LiquidGlassTheme.modeOf(context) == LiquidGlassMode.opaque ||
        MediaQuery.highContrastOf(context);
    final duration =
        LiquidGlassTheme.of(context).reduceMotion ||
            MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return _wrapUserScrollObservers(
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) =>
            notification.depth == 0 ? _observe(notification.metrics) : false,
        child: NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              content,
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: _underTop ? 1 : 0,
                    duration: duration,
                    child: opaque
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ColoredBox(
                                color: background,
                                child: SizedBox(
                                  height: widget.top,
                                  width: double.infinity,
                                ),
                              ),
                              ColoredBox(
                                color: theme.dividerColor,
                                child: SizedBox(
                                  height:
                                      1 / MediaQuery.devicePixelRatioOf(context),
                                  width: double.infinity,
                                ),
                              ),
                            ],
                          )
                        : DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: progressiveTopEdgeGradient(
                                background,
                                headerBottom: widget.top,
                              ),
                            ),
                            child: SizedBox(
                              height: widget.top + kTopScrollEdgeFadeTail,
                              width: double.infinity,
                            ),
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

enum _FloatingBottomSlot { body, bar }

class _FloatingBottomConstraints extends BoxConstraints {
  _FloatingBottomConstraints.tight(super.size, {required this.barHeight})
    : assert(barHeight >= 0),
      super.tight();

  final double barHeight;

  @override
  bool operator ==(Object other) =>
      super == other &&
      other is _FloatingBottomConstraints &&
      other.barHeight == barHeight;

  @override
  int get hashCode => Object.hash(super.hashCode, barHeight);
}

class _FloatingBottomBarDelegate extends MultiChildLayoutDelegate {
  _FloatingBottomBarDelegate();

  @override
  void performLayout(Size size) {
    var barHeight = 0.0;
    if (hasChild(_FloatingBottomSlot.bar)) {
      final barSize = layoutChild(
        _FloatingBottomSlot.bar,
        BoxConstraints(
          minWidth: size.width,
          maxWidth: size.width,
          maxHeight: size.height,
        ),
      );
      barHeight = barSize.height;
      positionChild(_FloatingBottomSlot.bar, Offset(0, size.height - barHeight));
    }
    if (hasChild(_FloatingBottomSlot.body)) {
      layoutChild(
        _FloatingBottomSlot.body,
        _FloatingBottomConstraints.tight(size, barHeight: barHeight),
      );
      positionChild(_FloatingBottomSlot.body, Offset.zero);
    }
  }

  @override
  bool shouldRelayout(covariant _FloatingBottomBarDelegate oldDelegate) =>
      false;
}

/// Floats [bottomBar] over [bodyBuilder] and supplies its exact laid-out height
/// on the same frame so scroll padding and edge fades never rely on fixed
/// height guesses across text scales or dynamic bar states.
class FloatingBottomBarLayout extends StatelessWidget {
  const FloatingBottomBarLayout({
    super.key,
    required this.bodyBuilder,
    this.bottomBar,
  });

  final Widget Function(BuildContext context, double bottomBarHeight)
  bodyBuilder;
  final Widget? bottomBar;

  @override
  Widget build(BuildContext context) => CustomMultiChildLayout(
    delegate: _FloatingBottomBarDelegate(),
    children: [
      LayoutId(
        id: _FloatingBottomSlot.body,
        child: LayoutBuilder(
          builder: (context, constraints) => bodyBuilder(
            context,
            constraints is _FloatingBottomConstraints
                ? constraints.barHeight
                : 0,
          ),
        ),
      ),
      if (bottomBar case final bar?)
        LayoutId(id: _FloatingBottomSlot.bar, child: bar),
    ],
  );
}
