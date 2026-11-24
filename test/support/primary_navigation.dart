import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

final primaryNavigation = find.byWidgetPredicate(
  (widget) => widget is LiquidGlassTabBar || widget is NavigationRail,
);

Finder primaryNavigationIcon(IconData icon) =>
    find.descendant(of: primaryNavigation, matching: find.byIcon(icon));
