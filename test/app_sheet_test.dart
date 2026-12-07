import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:agentkib_remote/ui/solid_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

void main() {
  const surface = ValueKey('liquid-glass-sheet-surface');
  const handle = ValueKey('liquid-glass-sheet-handle');

  Future<void> host(
    WidgetTester tester,
    Future<Object?> Function(BuildContext context) open, {
    Size size = const Size(390, 844),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => open(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('a short form is only as tall as its content', (tester) async {
    await host(
      tester,
      (context) => inputDialog(context, 'Name', const [
        InputField('name', 'Session name', required: true),
      ]),
    );
    final panel = tester.getRect(find.byKey(surface));
    expect(panel.height, lessThan(844 * .5));
    // Resting on the bottom margin, not floating at the top of a tall sheet.
    expect(panel.bottom, 844 - 8);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'content and the footer use solid surfaces, with confirm filled',
    (tester) async {
      await host(
        tester,
        (context) => inputDialog(context, 'Name', const [
          InputField('name', 'Session name'),
        ]),
      );
      expect(
        tester
            .widget<AppSheetActionBar>(find.byType(AppSheetActionBar))
            .actions
            .map((action) => action.id),
        ['input-cancel', 'input-confirm'],
      );
      expect(
        tester
            .widget<AppSolidButton>(find.byKey(const ValueKey('input-confirm')))
            .primary,
        isTrue,
      );
      expect(tester.widget(find.byKey(surface)), isA<AppSolidSurface>());
      expect(find.byType(LiquidGlassButtonGroup), findsNothing);
      expect(find.byType(LiquidGlassSurface), findsNothing);
      expect(
        tester.getRect(find.byKey(const ValueKey('input-confirm'))).right,
        greaterThan(
          tester.getRect(find.byKey(const ValueKey('input-cancel'))).right,
        ),
      );
    },
  );

  testWidgets('a long form scrolls above a footer that stays reachable', (
    tester,
  ) async {
    await host(
      tester,
      (context) => inputDialog(context, 'Many fields', [
        for (var i = 0; i < 14; i++) InputField('field$i', 'Field $i'),
      ]),
    );
    expect(
      tester.getSize(find.byKey(surface)).height,
      closeTo((844 - 12 - 8) * LiquidGlassSheetDetent.large.fraction, .01),
    );
    expect(
      find.byKey(const ValueKey('input-confirm')).hitTestable(),
      findsOneWidget,
    );
    expect(find.text('Field 13'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Field 13'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(AppSheetPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('Field 13'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a sheet that must be read has no handle and ignores the '
      'barrier', (tester) async {
    var closed = false;
    await host(
      tester,
      (context) => showAppSheet<void>(
        context,
        title: 'Read this',
        dismissible: false,
        builder: (sheetContext) => AppSheetPage(
          title: 'Read this',
          actions: [
            LiquidGlassAction(
              id: 'understood',
              label: 'Understood',
              onPressed: () {
                closed = true;
                Navigator.pop(sheetContext);
              },
            ),
          ],
          children: const [Text('Important')],
        ),
      ),
    );
    expect(find.byKey(handle), findsNothing);
    await tester.tapAt(const Offset(195, 20));
    await tester.pumpAndSettle();
    expect(find.text('Important'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('understood')));
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    expect(find.text('Important'), findsNothing);
  });

  testWidgets('the handle and the barrier dismiss an ordinary sheet', (
    tester,
  ) async {
    Map<String, String>? result = {'unset': 'unset'};
    await host(
      tester,
      (context) async => result = await inputDialog(context, 'Name', const [
        InputField('name', 'Session name'),
      ]),
    );
    await tester.drag(find.byKey(handle), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(find.text('Session name'), findsNothing);
    expect(result, isNull);
    result = {'unset': 'unset'};
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(195, 20));
    await tester.pumpAndSettle();
    expect(find.text('Session name'), findsNothing);
    expect(result, isNull);
  });
}
