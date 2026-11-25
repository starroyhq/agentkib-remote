import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import 'duo_layout.dart';
import 'status_tag.dart';
import 'tokens.dart';

/// Marks an editor accessory popup so its nested pickers also keep the editor's
/// focus. Other dialogs and forms retain their normal focus behavior.
class EditorPopupScope extends InheritedWidget {
  const EditorPopupScope({super.key, required super.child});

  static bool preservesFocusOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EditorPopupScope>() != null;

  @override
  bool updateShouldNotify(EditorPopupScope oldWidget) => false;
}

/// The complete editor surface that accessory menus must leave visible.
/// Anchoring only to its bottom-row buttons lets a tall menu cover the input.
class EditorPopupAnchor extends InheritedWidget {
  const EditorPopupAnchor({super.key, required super.child});

  static BuildContext? maybeOf(BuildContext context) =>
      context.getElementForInheritedWidgetOfExactType<EditorPopupAnchor>();

  @override
  bool updateShouldNotify(EditorPopupAnchor oldWidget) => false;
}

/// An accessory of the active editor, rather than a new editing destination.
/// A menu follows [anchorContext]; without an anchor this opens a content-sized
/// sheet above the keyboard. Fields inside may still explicitly take focus.
Future<T?> showEditorPopup<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  BuildContext? anchorContext,
  String? semanticLabel,
  double width = 300,
}) {
  assert(width.isFinite && width > 0);
  if (anchorContext != null && !anchorContext.mounted) return Future.value();
  final navigator = Navigator.of(context, rootNavigator: true);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final glass = LiquidGlassTheme.of(context);
  final localGlass = glass == LiquidGlassTheme.of(navigator.context)
      ? null
      : glass;
  final anchored = anchorContext != null;
  final focused = FocusManager.instance.primaryFocus?.context;
  final editorContext =
      (anchorContext == null
          ? null
          : EditorPopupAnchor.maybeOf(anchorContext)) ??
      (focused == null ? null : EditorPopupAnchor.maybeOf(focused));
  final reduceMotion = reduceMotionOf(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final anchorPoint = DuoWindowLayout.of(context).modalPaneBounds?.center;
  return showGeneralDialog<T>(
    context: context,
    anchorPoint: anchorPoint,
    requestFocus: false,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(
      alpha: anchored ? .08 : (dark ? .48 : .2),
    ),
    transitionDuration: reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 220),
    transitionBuilder: (context, animation, _, child) {
      if (reduceMotionOf(context)) return child;
      final curve = animation.drive(CurveTween(curve: Curves.easeOutCubic));
      return FadeTransition(
        opacity: curve,
        child: anchored
            ? child
            : SlideTransition(
                position: Tween(
                  begin: const Offset(0, .08),
                  end: Offset.zero,
                ).animate(curve),
                child: child,
              ),
      );
    },
    pageBuilder: (context, _, _) {
      final popup = EditorPopupScope(
        child: _EditorPopup(
          anchorContext: anchorContext,
          editorContext: editorContext,
          semanticLabel: semanticLabel,
          width: width,
          builder: builder,
        ),
      );
      return themes.wrap(
        Builder(
          builder: (context) {
            final glass = localGlass ?? LiquidGlassTheme.of(context);
            // This route keeps the text input active on the covered page.
            // A new UIKit glass surface above it can clip the editor's Flutter
            // layer. Keep accessories in Flutter's compositor, including their
            // nested controls, while preserving glass and accessibility settings.
            return LiquidGlassTheme(
              data: glass.copyWith(
                mode: glass.mode == LiquidGlassMode.opaque
                    ? LiquidGlassMode.opaque
                    : LiquidGlassMode.fallback,
              ),
              child: popup,
            );
          },
        ),
      );
    },
  );
}

class _EditorPopup extends StatefulWidget {
  const _EditorPopup({
    required this.anchorContext,
    required this.editorContext,
    required this.semanticLabel,
    required this.width,
    required this.builder,
  });

  final BuildContext? anchorContext;
  final BuildContext? editorContext;
  final String? semanticLabel;
  final double width;
  final WidgetBuilder builder;

  @override
  State<_EditorPopup> createState() => _EditorPopupState();
}

class _EditorPopupState extends State<_EditorPopup>
    with SingleTickerProviderStateMixin {
  Rect? _anchor;
  Rect? _editor;
  late final AnimationController _pulled;

  @override
  void initState() {
    super.initState();
    _pulled = AnimationController.unbounded(vsync: this);
    if (widget.anchorContext != null || widget.editorContext != null) {
      WidgetsBinding.instance.addPostFrameCallback(_followAnchor);
    }
  }

  @override
  void dispose() {
    _pulled.dispose();
    super.dispose();
  }

  void _close() {
    final route = ModalRoute.of(context)!;
    if (!route.isActive) return;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  void _pull(DragUpdateDetails details) {
    _pulled.stop();
    _pulled.value = math.max(0, _pulled.value + details.delta.dy);
  }

  void _release([DragEndDetails? details]) {
    if (_pulled.value > 72 || (details?.primaryVelocity ?? 0) > 700) {
      _close();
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

  // Observe existing frames without scheduling an idle polling animation.
  void _followAnchor(Duration _) {
    if (!mounted) return;
    final overlay = Navigator.of(context).overlay?.context.findRenderObject();
    Rect? boundsOf(BuildContext? source) {
      if (source == null || !source.mounted || overlay is! RenderBox) {
        return null;
      }
      final box = source.findRenderObject();
      if (box is! RenderBox ||
          !box.attached ||
          !box.hasSize ||
          !overlay.attached) {
        return null;
      }
      final rect = MatrixUtils.transformRect(
        box.getTransformTo(overlay),
        Offset.zero & box.size,
      );
      return rect.isFinite ? rect : null;
    }

    final anchor = boundsOf(widget.anchorContext);
    final editor = boundsOf(widget.editorContext);
    if (widget.anchorContext != null && anchor == null ||
        widget.editorContext != null && editor == null) {
      _close();
      return;
    }
    if (anchor != _anchor || editor != _editor) {
      setState(() {
        _anchor = anchor;
        _editor = editor;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback(_followAnchor);
  }

  Widget _content(BuildContext context) => PrimaryScrollController.none(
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
  );

  Widget _surface(BuildContext context) => Semantics(
    scopesRoute: true,
    namesRoute: true,
    explicitChildNodes: true,
    label:
        widget.semanticLabel ?? MaterialLocalizations.of(context).dialogLabel,
    child: TextFieldTapRegion(
      child: LiquidGlassSurface(
        key: const ValueKey('editor-popup-surface'),
        radius: widget.anchorContext == null ? AppRadius.xl : AppRadius.lg,
        child: Material(
          type: MaterialType.transparency,
          child: widget.anchorContext != null
              ? _content(context)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GestureDetector(
                      key: const ValueKey('editor-popup-drag-handle'),
                      behavior: HitTestBehavior.opaque,
                      onVerticalDragUpdate: _pull,
                      onVerticalDragEnd: _release,
                      onVerticalDragCancel: _release,
                      child: SizedBox(
                        height: 28,
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 5,
                            decoration: BoxDecoration(
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurface.withValues(alpha: .25),
                              borderRadius: BorderRadius.circular(AppRadius.sm),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Flexible(child: _content(context)),
                  ],
                ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final duo = DuoWindowLayout.of(context);
    final railLeft = duo.hasVerticalBar && !duo.barOnRight
        ? duo.railBounds!.width
        : 0.0;
    final railRight = duo.hasVerticalBar && duo.barOnRight
        ? duo.railBounds!.width
        : 0.0;
    final anchored = widget.anchorContext != null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final leftInset = math.max(media.padding.left, railLeft);
        final rightInset = math.max(media.padding.right, railRight);
        final top = math.min(media.padding.top + 12, constraints.maxHeight / 2);
        final bounds = Rect.fromLTRB(
          math.min(leftInset + 12, constraints.maxWidth / 2),
          top,
          math.max(
            constraints.maxWidth / 2,
            constraints.maxWidth - rightInset - 12,
          ),
          math.max(
            top,
            math.min(
              constraints.maxHeight -
                  math.max(media.padding.bottom, media.viewInsets.bottom) -
                  12,
              _editor == null ? double.infinity : _editor!.top - 8,
            ),
          ),
        );
        if (anchored && _anchor == null ||
            widget.editorContext != null && _editor == null) {
          return const SizedBox.expand();
        }
        return CustomSingleChildLayout(
          delegate: _EditorPopupLayout(
            bounds: bounds,
            anchor: _anchor,
            width: anchored ? widget.width : 640,
          ),
          child: anchored
              ? _surface(context)
              : AnimatedBuilder(
                  animation: _pulled,
                  child: _surface(context),
                  builder: (context, child) => Transform.translate(
                    offset: Offset(0, _pulled.value),
                    child: child,
                  ),
                ),
        );
      },
    );
  }
}

class _EditorPopupLayout extends SingleChildLayoutDelegate {
  const _EditorPopupLayout({
    required this.bounds,
    required this.anchor,
    required this.width,
  });

  final Rect bounds;
  final Rect? anchor;
  final double width;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: math.min(width, bounds.width),
        maxWidth: math.min(width, bounds.width),
        maxHeight: anchor == null
            ? bounds.height * .92
            : math.min(480, bounds.height),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final anchor = this.anchor;
    if (anchor == null) {
      return Offset(
        bounds.center.dx - childSize.width / 2,
        bounds.bottom - childSize.height,
      );
    }
    final below = bounds.bottom - anchor.bottom - 8;
    final above = anchor.top - bounds.top - 8;
    return Offset(
      anchor.left.clamp(bounds.left, bounds.right - childSize.width),
      (below >= childSize.height || below >= above
              ? anchor.bottom + 8
              : anchor.top - 8 - childSize.height)
          .clamp(bounds.top, bounds.bottom - childSize.height),
    );
  }

  @override
  bool shouldRelayout(_EditorPopupLayout oldDelegate) =>
      bounds != oldDelegate.bounds ||
      anchor != oldDelegate.anchor ||
      width != oldDelegate.width;
}
