import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/pickers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

void main() {
  Future<void> mount(
    WidgetTester tester, {
    String? value,
    ValueChanged<String>? onChanged,
  }) async {
    final observer = LiquidGlassNavigatorObserver();
    addTearDown(observer.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        navigatorObservers: [observer],
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: AppPickerField<String>(
              label: 'Model',
              value: value,
              choices: const {'a': 'Alpha', 'b': 'Beta'},
              onChanged: onChanged,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows the label above the chosen value', (tester) async {
    await mount(tester, value: 'a', onChanged: (_) {});
    expect(find.text('Model'), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
  });

  testWidgets('an empty choice shows only the label', (tester) async {
    await mount(tester, onChanged: (_) {});
    expect(find.text('Model'), findsOneWidget);
    expect(find.text('Alpha'), findsNothing);
  });

  testWidgets('picking from the menu reports the value and keeps the field', (
    tester,
  ) async {
    final picked = <String>[];
    await mount(tester, value: 'a', onChanged: picked.add);
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget);
    await tester.tap(find.text('Beta'));
    await tester.pumpAndSettle();
    expect(picked, ['b']);
    expect(find.text('Beta'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a field without a handler cannot open its menu', (tester) async {
    await mount(tester, value: 'a');
    expect(
      find.descendant(
        of: find.byType(AppPickerField<String>),
        matching: find.byType(Opacity),
      ),
      findsNothing,
    );
    expect(
      tester.widget<Text>(find.text('Alpha')).style!.color,
      AppColors.light.textTertiary,
    );
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    expect(find.text('Beta'), findsNothing);
  });
}
