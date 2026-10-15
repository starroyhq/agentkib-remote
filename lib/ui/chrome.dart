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

/// The navigation bar of every pushed page: a glass back action, the title
/// and optional trailing glass actions. Replaces Material's AppBar so pages
/// share one header whatever they contain.
LiquidGlassNavigationBar appNavigationBar(
  BuildContext context, {
  required String title,
  List<LiquidGlassAction> actions = const [],
  bool back = true,
}) => LiquidGlassNavigationBar(
  title: title,
  leading: [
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
