import 'dart:math' as math;

import 'package:flutter/material.dart';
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
