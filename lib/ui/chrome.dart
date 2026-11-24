import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'tokens.dart';

/// Large inline title of a tab root. Every tab uses this so titles keep one
/// size, weight and position when switching tabs, whether or not the page has
/// glass actions. Pass [padding] when the surrounding list already supplies
/// the horizontal gutter.
class AppLargeTitle extends StatelessWidget {
  const AppLargeTitle(
    this.title, {
    super.key,
    this.actions = const [],
    this.padding = const EdgeInsets.fromLTRB(
      AppSpace.gutter,
      12,
      AppSpace.gutter,
      8,
    ),
  });
  final String title;
  final List<LiquidGlassAction> actions;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: ConstrainedBox(
      // The glass capsule is 48 high; reserve the same height without actions
      // so the title does not jump between tabs.
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.headlineMedium?.merge(AppText.largeTitle),
              ),
            ),
          ),
          if (actions.isNotEmpty) LiquidGlassButtonGroup(actions: actions),
        ],
      ),
    ),
  );
}

/// The navigation bar of every pushed page: the system Back button, the title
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
  // The system Back button on iOS 26 and later.
  onBack: back && Navigator.canPop(context)
      ? () => Navigator.maybePop(context)
      : null,
  actions: actions,
);

/// The header of a pushed page that names what it shows, such as a
/// conversation: the navigation bar with the system Back button, the title
/// with a [detail] line below it, and the trailing actions. On iOS 26 and
/// later it is UIKit's navigation bar. [actions] receives the bar's context to
/// anchor menus to it; a system menu opens from the bar button pressed.
class AppPageHeader extends StatelessWidget {
  const AppPageHeader({
    super.key,
    required this.title,
    this.detail,
    required this.actions,
    this.actionsKey,
    this.back,
  });
  final String title;
  final String? detail;
  final List<LiquidGlassAction> Function(BuildContext anchor) actions;

  /// What Back does; by default it closes the page. Returning null leaves
  /// the bar without Back, as beside the sidebar.
  final VoidCallback? Function(BuildContext context)? back;

  /// Identifies the navigation bar, as it holds the actions.
  final Key? actionsKey;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (anchor) => LiquidGlassNavigationBar(
      key: actionsKey,
      title: title,
      subtitle: detail,
      onBack: back == null ? () => Navigator.maybePop(context) : back!(context),
      actions: actions(anchor),
    ),
  );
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
