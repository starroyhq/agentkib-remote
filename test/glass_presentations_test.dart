import 'package:agentkib_remote/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

void main() {
  testWidgets('confirmation cancel and back never authorize an action', (
    tester,
  ) async {
    final root = GlobalKey<NavigatorState>();
    final observer = LiquidGlassNavigatorObserver();
    addTearDown(observer.dispose);
    final results = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        navigatorKey: root,
        navigatorObservers: [observer],
        home: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  results.add(
                    await confirmAction(
                      context,
                      'Remove connection',
                      'Synthetic computer',
                      destructive: true,
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(
      ModalRoute.of(tester.element(find.text('Remove connection')))?.navigator,
      same(root.currentState),
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(results, [false]);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    root.currentState!.pop();
    await tester.pumpAndSettle();
    expect(results, [false, false]);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(results, [false, false, true]);
  });

  for (final locale in [
    const Locale('en'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    const Locale('ja'),
  ]) {
    testWidgets(
      'input sheet retains editing with keyboard and theme in $locale',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);
        final theme = ValueNotifier(ThemeMode.light);
        addTearDown(theme.dispose);
        final observer = LiquidGlassNavigatorObserver();
        addTearDown(observer.dispose);
        Map<String, String>? result;
        await tester.pumpWidget(
          ValueListenableBuilder(
            valueListenable: theme,
            builder: (_, mode, _) => MaterialApp(
              themeMode: mode,
              darkTheme: ThemeData.dark(),
              locale: locale,
              supportedLocales: [locale],
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              navigatorObservers: [observer],
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(1.5)),
                child: child!,
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () async => result = await inputDialog(
                      context,
                      'Edit',
                      [const InputField('text', 'Text', required: true)],
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        final editor = tester
            .widget<TextFormField>(find.byType(TextFormField))
            .controller!;
        const draft = '中文 👩🏽‍💻 draft';
        await tester.enterText(find.byType(TextFormField), draft);
        editor.value = const TextEditingValue(
          text: draft,
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 0, end: 2),
        );
        tester.view.viewInsets = FakeViewPadding(bottom: 280);
        theme.value = ThemeMode.dark;
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextFormField>(find.byType(TextFormField)).controller,
          same(editor),
        );
        expect(editor.value.composing, const TextRange(start: 0, end: 2));
        final handle = find.byKey(const ValueKey('liquid-glass-sheet-handle'));
        final gesture = await tester.startGesture(tester.getCenter(handle));
        await gesture.moveBy(const Offset(0, 24));
        await tester.pump();
        await gesture.moveBy(const Offset(0, 370));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(handle, findsOneWidget);
        await gesture.moveBy(const Offset(0, -394));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(editor.value.composing, const TextRange(start: 0, end: 2));
        final confirm = find.byKey(const ValueKey('input-confirm'));
        expect(confirm.hitTestable(), findsOneWidget);
        expect(tester.getBottomRight(confirm).dy, lessThanOrEqualTo(844 - 280));
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(result, {'text': draft});
        expect(find.byType(TextFormField), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
