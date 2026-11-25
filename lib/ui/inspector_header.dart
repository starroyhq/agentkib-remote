import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

typedef InspectorHeaderBuilder =
    PreferredSizeWidget Function(
      BuildContext context, {
      String? title,
      List<LiquidGlassAction> Function(BuildContext anchor)? actions,
      required bool showBack,
    });

/// Lets the active page supply its controls to the inspector toolbar.
class InspectorHeaderScope extends InheritedWidget {
  const InspectorHeaderScope({
    super.key,
    required this.buildHeader,
    required super.child,
  });

  final InspectorHeaderBuilder buildHeader;

  /// Returns null for pages presented outside the inspector.
  static PreferredSizeWidget? maybeBuild(
    BuildContext context, {
    String? title,
    List<LiquidGlassAction> Function(BuildContext anchor)? actions,
    bool? showBack,
  }) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<InspectorHeaderScope>();
    return scope?.buildHeader(
      context,
      title: title,
      actions: actions,
      showBack: showBack ?? ModalRoute.canPopOf(context) ?? false,
    );
  }

  @override
  bool updateShouldNotify(InspectorHeaderScope oldWidget) =>
      buildHeader != oldWidget.buildHeader;
}
