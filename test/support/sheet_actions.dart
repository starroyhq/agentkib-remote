import 'package:flutter/widgets.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

/// The glass footer action of an open app sheet, by its id.
LiquidGlassAction sheetAction(WidgetTester tester, String id) => tester
    .widgetList<LiquidGlassToolbar>(find.byType(LiquidGlassToolbar))
    .expand((toolbar) => toolbar.groups.expand((group) => group))
    .firstWhere(
      (action) => action.id == id,
      orElse: () => throw StateError('No sheet action "$id" is on screen'),
    );

/// Whether the sheet action can currently be pressed.
bool sheetActionEnabled(WidgetTester tester, String id) =>
    sheetAction(tester, id).onPressed != null;

/// Taps the sheet action with [id]; a disabled action ignores the tap.
Future<void> tapSheetAction(WidgetTester tester, String id) =>
    tester.tap(find.byKey(ValueKey(id)));
