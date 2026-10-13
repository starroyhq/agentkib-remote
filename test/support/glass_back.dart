import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

/// Taps the glass back action of the topmost page. Every pushed page draws its
/// own glass navigation bar, so the Material back button no longer exists.
Future<void> tapGlassBack(WidgetTester tester) async {
  final back = find.byWidgetPredicate(
    (widget) =>
        widget is LiquidGlassButton && widget.icon == Icons.arrow_back_ios_new,
  );
  expect(back, findsWidgets, reason: 'A glass back action is expected');
  await tester.tap(back.last);
}
