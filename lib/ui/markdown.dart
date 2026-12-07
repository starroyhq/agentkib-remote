import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'app_theme.dart';
import 'tokens.dart';

/// Sizes each Markdown table column so header cells never wrap onto multiple
/// lines, normal cells keep their natural width instead of collapsing into
/// single-character strips, and very long body cells cap at [_maxWidth] so
/// wide 4–6 column tables scroll comfortably on phones.
///
/// Subclassing [IntrinsicColumnWidth] preserves `flutter_markdown_plus`'s
/// built-in horizontal [SingleChildScrollView] wrapper around the table.
class _BoundedTableColumnWidth extends IntrinsicColumnWidth {
  const _BoundedTableColumnWidth();

  static const double _maxWidth = 220;

  @override
  double maxIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) {
    if (cells.isEmpty) return 0;
    final raw = super.maxIntrinsicWidth(cells, containerWidth);
    final headerWidth = cells.first.getMaxIntrinsicWidth(double.infinity);
    final floor = math.max(
      headerWidth,
      super.minIntrinsicWidth(cells, containerWidth),
    );
    if (raw <= _maxWidth) return math.max(raw, floor);
    return math.max(_maxWidth, floor);
  }
}

/// The one Markdown style of the app, used for conversation text and for file
/// previews so the same document looks the same in both.
MarkdownStyleSheet appMarkdownStyle(BuildContext context) {
  final theme = Theme.of(context), colors = theme.colorScheme;
  final body = theme.textTheme.bodyLarge?.copyWith(
    fontSize: kChatFontSize,
    height: 1.55,
  );
  TextStyle? heading(double size) =>
      body?.copyWith(fontSize: size, fontWeight: FontWeight.w600, height: 1.3);
  // Code text and its block share one fill. The fill belongs to the text span,
  // so a different block colour would show as ragged per-line stripes.
  final codeFill = colors.surfaceContainerHigh;
  return MarkdownStyleSheet.fromTheme(theme).copyWith(
    p: body,
    listBullet: body,
    blockSpacing: 16,
    a: body?.copyWith(
      color: colors.onSurface,
      decoration: TextDecoration.underline,
      decorationColor: colors.onSurfaceVariant,
    ),
    h1: heading(22),
    h2: heading(20),
    h3: heading(kChatFontSize + 1),
    h4: heading(kChatFontSize),
    h5: heading(kChatFontSize),
    h6: heading(kChatFontSize),
    code: appMono.copyWith(
      fontSize: 14,
      color: colors.onSurface,
      backgroundColor: codeFill,
    ),
    codeblockPadding: const EdgeInsets.all(12),
    codeblockDecoration: BoxDecoration(
      color: codeFill,
      borderRadius: BorderRadius.circular(AppRadius.sm),
    ),
    blockquoteDecoration: BoxDecoration(
      color: colors.surfaceContainer,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      border: Border(left: BorderSide(color: colors.outline, width: 3)),
    ),
    tableHead: body?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      height: 1.35,
      color: colors.onSurface,
    ),
    tableBody: body?.copyWith(
      fontSize: 13,
      height: 1.45,
      color: colors.onSurface,
    ),
    tableHeadAlign: TextAlign.start,
    tableColumnWidth: const _BoundedTableColumnWidth(),
    tableHeadCellsPadding: const EdgeInsets.symmetric(
      horizontal: 12,
      vertical: 9,
    ),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    tableHeadCellsDecoration: BoxDecoration(
      color: colors.surfaceContainerHigh,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(AppRadius.sm),
      ),
    ),
    tableCellsDecoration: BoxDecoration(color: colors.surfaceContainerLow),
    tableBorder: TableBorder.all(
      color: colors.outlineVariant,
      borderRadius: BorderRadius.circular(AppRadius.sm),
    ),
    tableScrollbarThumbVisibility: false,
  );
}

/// Marks the right edge of every horizontally scrolling table and code block
/// below it while more content lies to the right. Only the painting fades:
/// scrolling, selection and copying work as before.
class MarkdownOverflowHints extends StatelessWidget {
  const MarkdownOverflowHints({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
    behavior: _OverflowHintBehavior(ScrollConfiguration.of(context)),
    child: child,
  );
}

class _OverflowHintBehavior extends ScrollBehavior {
  const _OverflowHintBehavior(this.parent);
  final ScrollBehavior parent;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final built = parent.buildScrollbar(context, child, details);
    return axisDirectionToAxis(details.direction) == Axis.horizontal
        ? HorizontalOverflowHint(child: built)
        : built;
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => parent.buildOverscrollIndicator(context, child, details);

  @override
  TargetPlatform getPlatform(BuildContext context) =>
      parent.getPlatform(context);

  @override
  Set<PointerDeviceKind> get dragDevices => parent.dragDevices;

  @override
  MultitouchDragStrategy getMultitouchDragStrategy(BuildContext context) =>
      parent.getMultitouchDragStrategy(context);

  @override
  Set<LogicalKeyboardKey> get pointerAxisModifiers =>
      parent.pointerAxisModifiers;

  @override
  GestureVelocityTrackerBuilder velocityTrackerBuilder(BuildContext context) =>
      parent.velocityTrackerBuilder(context);

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      parent.getScrollPhysics(context);

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) => parent.getKeyboardDismissBehavior(context);

  @override
  bool shouldNotify(covariant _OverflowHintBehavior oldDelegate) =>
      parent.runtimeType != oldDelegate.parent.runtimeType ||
      parent.shouldNotify(oldDelegate.parent);
}

/// Fades the trailing edge of one horizontal scroll view while it can still
/// scroll further. Opaque mode marks that edge with a line instead.
class HorizontalOverflowHint extends StatefulWidget {
  const HorizontalOverflowHint({super.key, required this.child});
  final Widget child;

  static const fadeWidth = 28.0;

  @override
  State<HorizontalOverflowHint> createState() => HorizontalOverflowHintState();
}

class HorizontalOverflowHintState extends State<HorizontalOverflowHint> {
  final _contentKey = GlobalKey();
  bool _more = false;

  /// More content lies past the trailing edge.
  bool get more => _more;

  bool _observe(ScrollNotification notification) {
    _update(notification.depth, notification.metrics);
    return false;
  }

  bool _observeMetrics(ScrollMetricsNotification notification) {
    _update(notification.depth, notification.metrics);
    return false;
  }

  void _update(int depth, ScrollMetrics metrics) {
    if (depth != 0 || metrics.axis != Axis.horizontal) return;
    final more = metrics.extentAfter > 0.5;
    if (more != _more && mounted) setState(() => _more = more);
  }

  @override
  Widget build(BuildContext context) {
    // The mask and the line use different parents. Reparent the scroll view
    // without losing its offset or selection when the accessibility mode flips.
    final content = KeyedSubtree(key: _contentKey, child: widget.child);
    final opaque = LiquidGlassTheme.modeOf(context) == LiquidGlassMode.opaque;
    final decorated = opaque
        ? Stack(
            children: [
              content,
              if (_more)
                PositionedDirectional(
                  top: 0,
                  bottom: 0,
                  end: 0,
                  child: IgnorePointer(
                    child: SizedBox(
                      width: 1 / MediaQuery.devicePixelRatioOf(context),
                      child: ColoredBox(
                        color: AppColors.of(context).textTertiary,
                      ),
                    ),
                  ),
                ),
            ],
          )
        : ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) {
              final rtl = Directionality.of(context) == TextDirection.rtl;
              final fade = !_more || bounds.width <= 0
                  ? 0.0
                  : math.min(
                      1.0,
                      HorizontalOverflowHint.fadeWidth / bounds.width,
                    );
              return LinearGradient(
                begin: rtl ? Alignment.centerRight : Alignment.centerLeft,
                end: rtl ? Alignment.centerLeft : Alignment.centerRight,
                colors: const [Colors.black, Colors.black, Colors.transparent],
                stops: [0, 1 - fade, 1],
              ).createShader(bounds);
            },
            child: content,
          );
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: _observeMetrics,
      child: NotificationListener<ScrollNotification>(
        onNotification: _observe,
        child: decorated,
      ),
    );
  }
}
