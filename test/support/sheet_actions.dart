import 'package:agentkib_remote/ui/sheets.dart';
import 'package:agentkib_remote/ui/solid_surface.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

/// The footer action of an open app sheet, by its id.
LiquidGlassAction sheetAction(WidgetTester tester, String id) {
  for (final bar in tester.widgetList<AppSheetActionBar>(
    find.byType(AppSheetActionBar),
  )) {
    for (final action in bar.actions) {
      if (action.id == id) return action;
    }
  }
  final button = tester
      .widgetList<AppSolidButton>(find.byType(AppSolidButton))
      .where((button) => button.id == id)
      .firstOrNull;
  if (button == null) throw StateError('No sheet action "$id" is on screen');
  return LiquidGlassAction(
    id: id,
    label: button.label,
    onPressed: button.onPressed,
  );
}

/// Whether the sheet action can currently be pressed.
bool sheetActionEnabled(WidgetTester tester, String id) =>
    sheetAction(tester, id).onPressed != null;

/// Taps the sheet action with [id]; a disabled action ignores the tap.
Future<void> tapSheetAction(WidgetTester tester, String id) =>
    tester.tap(find.byKey(ValueKey(id)));
