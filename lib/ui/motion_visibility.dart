import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

/// Single source of truth for reduced motion across the app: both the in-app
/// preference and the platform accessibility setting stop motion.
bool reduceMotionOf(BuildContext context) =>
    LiquidGlassTheme.of(context).reduceMotion ||
    MediaQuery.disableAnimationsOf(context);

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

/// Passive single-callback observer that runs only after frames Flutter already
/// draws (layout/paint/navigation). It never schedules idle frames itself.
abstract final class _FrameVisibilityObserver {
  static final _callbacks = <VoidCallback>{};
  static bool _registered = false;

  static void add(VoidCallback callback) {
    _callbacks.add(callback);
    if (_registered) return;
    _registered = true;
    SchedulerBinding.instance.addPersistentFrameCallback(_onFrame);
  }

  static void remove(VoidCallback callback) {
    _callbacks.remove(callback);
  }

  static void _onFrame(Duration _) {
    if (_callbacks.isEmpty) return;
    for (final callback in List<VoidCallback>.of(_callbacks)) {
      if (_callbacks.contains(callback)) callback();
    }
  }
}

/// Evaluates whether an ambient animation should actively run at this subtree.
///
/// Motion pauses whenever any of the following hold:
/// - [enabled] is false, or [reduceMotionOf] is true;
/// - the app lifecycle is not [AppLifecycleState.resumed];
/// - ancestor [TickerMode] is disabled (inactive tab or opaque route behind);
/// - any enclosing [ModalRoute] (including outer root navigators above a nested
///   navigator or ShellRoute) is covered (`!route.isCurrent`);
/// - an ancestor [MotionPauseScope] marks the pane covered by a modal scrim;
/// - the widget is outside an enclosing [Scrollable] viewport (whether via
///   scrolling, layout growth above it, or [KeepAliveParentDataMixin.keptAlive]).
///
/// [onActiveChanged] is invoked synchronously on state transitions (including
/// fast backgrounding when Flutter disables frames before another build runs).
class MotionVisibility extends StatefulWidget {
  const MotionVisibility({
    super.key,
    this.enabled = true,
    this.onActiveChanged,
    required this.builder,
  });

  final bool enabled;
  final ValueChanged<bool>? onActiveChanged;
  final Widget Function(BuildContext context, bool active) builder;

  @override
  State<MotionVisibility> createState() => _MotionVisibilityState();
}

class _MotionVisibilityState extends State<MotionVisibility>
    with WidgetsBindingObserver {
  final _scrollPositions = <ScrollPosition>[];
  List<Route<dynamic>> _routes = const [];
  bool _reduceMotion = false;
  bool _tickerEnabled = true;
  bool _routeCurrent = true;
  bool _panePaused = false;
  bool _inViewport = true;
  bool _rebuildScheduled = false;
  bool _builtActive = false;
  bool? _lastNotifiedActive;
  AppLifecycleState? _lifecycleState;

  bool get _lifecycleActive =>
      _lifecycleState == null || _lifecycleState == AppLifecycleState.resumed;

  bool get _active =>
      widget.enabled &&
      !_reduceMotion &&
      _lifecycleActive &&
      _tickerEnabled &&
      _routeCurrent &&
      !_panePaused &&
      _inViewport;

  void _notifyActive({bool force = false}) {
    final active = _active;
    if (!force && _lastNotifiedActive == active) return;
    _lastNotifiedActive = active;
    widget.onActiveChanged?.call(active);
  }

  @override
  void initState() {
    super.initState();
    _lifecycleState = WidgetsBinding.instance.lifecycleState;
    WidgetsBinding.instance.addObserver(this);
    _FrameVisibilityObserver.add(_recheckAfterFrame);
    // Run a one-shot post-layout check at the end of the mounting frame so the
    // very first MotionVisibility in a process still corrects offscreen mounts
    // even if SchedulerBinding snapshotted persistent callbacks before build.
    _scheduleRebuildCheck();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = reduceMotionOf(context);
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _panePaused = MotionPauseScope.isPausedOf(context);
    _routes = _collectAncestorRoutes(context);
    _routeCurrent = _routes.every((route) => route.isCurrent);
    _syncScrollListeners();
    _notifyActive();
  }

  @override
  void didUpdateWidget(MotionVisibility oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled != oldWidget.enabled ||
        widget.onActiveChanged != oldWidget.onActiveChanged) {
      _notifyActive(force: widget.onActiveChanged != oldWidget.onActiveChanged);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    _lifecycleState = state;
    // Notify synchronously before Flutter disables frames on hidden/paused so
    // timers and shared clocks stop immediately without awaiting a build frame.
    _notifyActive();
    if (_active != _builtActive) {
      setState(() {});
    }
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    _scheduleRebuildCheck();
  }

  @override
  void dispose() {
    _FrameVisibilityObserver.remove(_recheckAfterFrame);
    _detachScrollListeners();
    WidgetsBinding.instance.removeObserver(this);
    if (_lastNotifiedActive == true) {
      _lastNotifiedActive = false;
      widget.onActiveChanged?.call(false);
    }
    super.dispose();
  }

  List<Route<dynamic>> _collectAncestorRoutes(BuildContext context) {
    final routes = <Route<dynamic>>[];
    final visited = <Route<dynamic>>{};
    Route<dynamic>? route = ModalRoute.of(context);
    while (route != null && visited.add(route)) {
      routes.add(route);
      final navigator = route.navigator;
      if (navigator == null || !navigator.mounted) break;
      route = ModalRoute.of(navigator.context);
    }
    return routes;
  }

  void _syncScrollListeners() {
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

  void _onScrollChanged() => _scheduleRebuildCheck();

  void _scheduleRebuildCheck() {
    if (_rebuildScheduled || !mounted) return;
    _rebuildScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rebuildScheduled = false;
      if (!mounted) return;
      _applyCheck();
      if (_active != _builtActive) {
        setState(() {});
      }
    });
  }

  void _recheckAfterFrame() {
    if (!mounted) return;
    _applyCheck();
    if (_active != _builtActive) {
      _scheduleRebuildCheck();
    }
  }

  void _applyCheck() {
    final nextRouteCurrent = _routes.every((route) => route.isCurrent);
    final nextInViewport = _computeInViewport();
    if (nextRouteCurrent == _routeCurrent && nextInViewport == _inViewport) {
      return;
    }
    _routeCurrent = nextRouteCurrent;
    _inViewport = nextInViewport;
    _notifyActive();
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
  Widget build(BuildContext context) {
    _builtActive = _active;
    _notifyActive();
    return widget.builder(context, _builtActive);
  }
}
