import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// The two layouts of the app. [compact] is the phone layout with tabs;
/// [regular] puts a sidebar beside the page, as on iPad, an open iPhone Duo
/// and the inner display of an Android foldable.
enum WindowLayout { compact, regular }

/// Read from the window, never the device: iPhone Duo and iPad resize the
/// app at any moment. Two columns need about UIKit's regular width, and the
/// height to keep a conversation readable above the keyboard: a phone, or a
/// closed iPhone Duo, held sideways stays compact.
WindowLayout windowLayoutOf(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width >= 600 && size.height >= 640
      ? WindowLayout.regular
      : WindowLayout.compact;
}

/// The sidebar's width in a window [width] points wide.
double sidebarWidthFor(double width) => (width * .32).clamp(280.0, 340.0);

/// The widest a page's reading content gets; wider pages centre it.
const double readableWidth = 720;

/// The side inset that keeps content of a page [width] wide within
/// [readableWidth], and at least [gutter].
double readableInset(double width, {double gutter = 16}) =>
    math.max(gutter, (width - readableWidth) / 2);

/// Whether the page below sits beside the app's sidebar, which then offers
/// what a phone reaches through Back and the tabs.
class SidebarScope extends InheritedWidget {
  const SidebarScope({super.key, required this.visible, required super.child});
  final bool visible;

  static bool visibleOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SidebarScope>()?.visible ??
      false;

  @override
  bool updateShouldNotify(SidebarScope oldWidget) =>
      visible != oldWidget.visible;
}

/// Gives [child] the window as a column [width] points wide sees it: its own
/// size, and no inset on the side another column covers. With a null [width]
/// the window passes through, so that switching layouts keeps the subtree.
class ColumnMediaQuery extends StatelessWidget {
  const ColumnMediaQuery({
    super.key,
    this.width,
    this.leading = false,
    required this.child,
  });
  final double? width;

  /// Whether the column is at the leading edge, so the trailing inset
  /// belongs to the column beside it; otherwise the leading one does.
  final bool leading;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final width = this.width;
    if (width == null) return MediaQuery(data: media, child: child);
    final ltr = Directionality.of(context) == TextDirection.ltr;
    // The other column sits at the right of a leading column in a
    // left-to-right layout.
    final right = leading == ltr;
    EdgeInsets trim(EdgeInsets value) =>
        right ? value.copyWith(right: 0) : value.copyWith(left: 0);
    return MediaQuery(
      data: media.copyWith(
        size: Size(width, media.size.height),
        padding: trim(media.padding),
        viewPadding: trim(media.viewPadding),
        viewInsets: trim(media.viewInsets),
      ),
      child: child,
    );
  }
}
