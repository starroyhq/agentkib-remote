import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

/// Marks a subtree as covered by a same-route modal overlay (such as an
/// overlay sidebar or modal inspector) so ambient indicators beneath the
/// scrim pause without altering ancestor [TickerMode] consumers.
///
/// Nested scopes combine monotonically: an inner `paused: false` cannot resume
/// motion while an enclosing scope is paused.
class MotionPauseScope extends StatelessWidget {
  const MotionPauseScope({
    super.key,
    required this.paused,
    required this.child,
  });

  final bool paused;
  final Widget child;

  static bool isPausedOf(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<_MotionPauseData>();
    return scope?.paused ?? false;
  }

  @override
  Widget build(BuildContext context) => _MotionPauseData(
    paused: paused || isPausedOf(context),
    child: child,
  );
}

class _MotionPauseData extends InheritedWidget {
  const _MotionPauseData({
    required this.paused,
    required super.child,
  });

  final bool paused;

  @override
  bool updateShouldNotify(_MotionPauseData oldWidget) =>
      paused != oldWidget.paused;
}

/// Evaluates whether an ambient animation should actively run at this subtree.
///
/// Motion pauses whenever any of the following hold:
/// - [enabled] is false, or system/app reduce-motion is enabled;
/// - the app lifecycle is not [AppLifecycleState.resumed];
/// - ancestor [TickerMode] is disabled (inactive tab or opaque route behind);
/// - any enclosing [ModalRoute] is covered (`!route.isCurrent`);
/// - an ancestor [MotionPauseScope] marks the pane covered by a modal scrim;
/// - the widget is scrolled outside an enclosing [Scrollable] viewport or
///   parked offscreen by [KeepAliveParentDataMixin.keptAlive].
class MotionVisibility extends StatefulWidget {
  const MotionVisibility({
    super.key,
    this.enabled = true,
    required this.builder,
  });

  final bool enabled;
  final Widget Function(BuildContext context, bool active) builder;

  @override
  State<MotionVisibility> createState() => _MotionVisibilityState();
}

class _MotionVisibilityState extends State<MotionVisibility>
    with WidgetsBindingObserver {
  final _scrollPositions = <ScrollPosition>[];
  bool _reduceMotion = false;
  bool _tickerEnabled = true;
  bool _routeCurrent = true;
  bool _panePaused = false;
  bool _inViewport = true;
  bool _viewportCheckScheduled = false;

  bool get _lifecycleActive {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  bool get _active =>
      widget.enabled &&
      !_reduceMotion &&
      _lifecycleActive &&
      _tickerEnabled &&
      _routeCurrent &&
      !_panePaused &&
      _inViewport;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleViewportCheck();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion =
        LiquidGlassTheme.of(context).reduceMotion ||
        MediaQuery.disableAnimationsOf(context);
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _panePaused = MotionPauseScope.isPausedOf(context);
    _routeCurrent = _areAncestorRoutesCurrent(context);
    _syncScrollListeners();
    _scheduleViewportCheck();
  }

  @override
  void didUpdateWidget(MotionVisibility oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled != oldWidget.enabled) {
      _scheduleViewportCheck();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) setState(() {});
  }

  @override
  void didChangeMetrics() {
    _scheduleViewportCheck();
  }

  @override
  void dispose() {
    _detachScrollListeners();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool _areAncestorRoutesCurrent(BuildContext context) {
    Route<dynamic>? route = ModalRoute.of(context);
    final visited = <Route<dynamic>>{};
    while (route != null && visited.add(route)) {
      if (!route.isCurrent) return false;
      final navigator = route.navigator;
      route = navigator == null ? null : ModalRoute.of(navigator.context);
    }
    return true;
  }

  void _syncScrollListeners() {
    // Register a dependency on the nearest Scrollable so position replacements
    // re-trigger didChangeDependencies.
    Scrollable.maybeOf(context);
    final next = <ScrollPosition>[];
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        final scrollable = element.state as ScrollableState;
        if (scrollable.mounted) next.add(scrollable.position);
      }
      return true;
    });
    if (_samePositions(next)) return;
    _detachScrollListeners();
    _scrollPositions.addAll(next);
    for (final position in _scrollPositions) {
      position.addListener(_onScrollChanged);
    }
  }

  bool _samePositions(List<ScrollPosition> next) {
    if (next.length != _scrollPositions.length) return false;
    for (var i = 0; i < next.length; i++) {
      if (!identical(next[i], _scrollPositions[i])) return false;
    }
    return true;
  }

  void _detachScrollListeners() {
    for (final position in _scrollPositions) {
      position.removeListener(_onScrollChanged);
    }
    _scrollPositions.clear();
  }

  void _onScrollChanged() => _scheduleViewportCheck();

  void _onPainted() {
    if (!_inViewport) _scheduleViewportCheck();
  }

  void _scheduleViewportCheck() {
    if (_viewportCheckScheduled || !mounted) return;
    _viewportCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewportCheckScheduled = false;
      if (!mounted) return;
      final visible = _computeInViewport();
      if (visible != _inViewport) {
        setState(() => _inViewport = visible);
      }
    });
  }

  bool _computeInViewport() {
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox ||
        !renderObject.attached ||
        !renderObject.hasSize) {
      return true;
    }
    if (renderObject.size.isEmpty) return false;
    RenderObject? cursor = renderObject;
    while (cursor != null) {
      final parentData = cursor.parentData;
      if (parentData is KeepAliveParentDataMixin && parentData.keptAlive) {
        return false;
      }
      if (cursor is RenderSliver &&
          cursor.geometry != null &&
          !cursor.geometry!.visible) {
        return false;
      }
      final parent = cursor.parent;
      if (parent is RenderBox &&
          parent is RenderAbstractViewport &&
          parent.attached &&
          parent.hasSize) {
        final transform = renderObject.getTransformTo(parent);
        final bounds = MatrixUtils.transformRect(
          transform,
          Offset.zero & renderObject.size,
        );
        if (bounds.isFinite && !bounds.overlaps(Offset.zero & parent.size)) {
          return false;
        }
      }
      cursor = parent;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) => _PaintVisibilityObserver(
    onPainted: _onPainted,
    child: widget.builder(context, _active),
  );
}

class _PaintVisibilityObserver extends SingleChildRenderObjectWidget {
  const _PaintVisibilityObserver({
    required this.onPainted,
    required super.child,
  });

  final VoidCallback onPainted;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPaintVisibilityObserver(onPainted);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPaintVisibilityObserver renderObject,
  ) {
    renderObject.onPainted = onPainted;
  }
}

class _RenderPaintVisibilityObserver extends RenderProxyBox {
  _RenderPaintVisibilityObserver(this.onPainted);

  VoidCallback onPainted;

  @override
  void paint(PaintingContext context, Offset offset) {
    onPainted();
    super.paint(context, offset);
  }
}
