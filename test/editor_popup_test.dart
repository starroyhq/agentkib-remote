import 'package:agentkib_remote/ui/editor_popup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

class _NativeTheme extends LiquidGlassThemeData {
  const _NativeTheme();

  @override
  LiquidGlassMode resolve({
    required bool nativeAvailable,
    bool highContrast = false,
    bool disableAnimations = false,
  }) => LiquidGlassMode.native;
}

void main() {
  Future<FocusNode> mount(
    WidgetTester tester, {
    required bool anchored,
    LiquidGlassThemeData glass = const LiquidGlassThemeData(),
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final focus = FocusNode();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      focus.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            LiquidGlassTheme(data: glass, child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: TextFieldTapRegion(
                  child: Row(
                    children: [
                      Expanded(child: TextField(focusNode: focus)),
                      Builder(
                        builder: (anchor) => TextButton(
                          key: const ValueKey('open-editor-popup'),
                          onPressed: () => showEditorPopup<void>(
                            context,
                            anchorContext: anchored ? anchor : null,
                            semanticLabel: 'Synthetic editor options',
                            builder: (context) {
                              assert(
                                EditorPopupScope.preservesFocusOf(context),
                              );
                              return SingleChildScrollView(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Text('Synthetic options'),
                                    TextButton(
                                      onPressed: () => Navigator.pop(context),
                                      child: const Text('Done'),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                          child: const Text('Open'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return focus;
  }

  for (final anchored in [false, true]) {
    testWidgets(
      'native page ${anchored ? 'popover' : 'sheet'} keeps the accessory in the Flutter compositor',
      (tester) async {
        final focus = await mount(
          tester,
          anchored: anchored,
          glass: const _NativeTheme(),
        );
        final field = find.byType(TextField);
        await tester.tap(field);
        await tester.pumpAndSettle();
        final editor = tester.state(find.byType(EditableText));
        expect(
          LiquidGlassTheme.modeOf(tester.element(field)),
          LiquidGlassMode.native,
        );
        await tester.tap(find.byKey(const ValueKey('open-editor-popup')));
        await tester.pumpAndSettle();
        final popup = find.byKey(const ValueKey('editor-popup-surface'));
        expect(
          LiquidGlassTheme.modeOf(tester.element(popup)),
          LiquidGlassMode.fallback,
        );
        expect(find.byType(UiKitView), findsNothing);
        expect(find.byType(BackdropFilter), findsWidgets);
        expect(tester.state(find.byType(EditableText)), same(editor));
        expect(focus.hasFocus, isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();
        expect(
          LiquidGlassTheme.modeOf(tester.element(field)),
          LiquidGlassMode.native,
        );
        expect(focus.hasFocus, isTrue);
      },
    );
  }

  testWidgets('editor popups preserve explicit opaque accessibility material', (
    tester,
  ) async {
    await mount(
      tester,
      anchored: true,
      glass: const LiquidGlassThemeData(mode: LiquidGlassMode.opaque),
    );
    await tester.tap(find.byKey(const ValueKey('open-editor-popup')));
    await tester.pumpAndSettle();
    final popup = find.byKey(const ValueKey('editor-popup-surface'));
    expect(
      LiquidGlassTheme.modeOf(tester.element(popup)),
      LiquidGlassMode.opaque,
    );
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
  });

  for (final anchored in [false, true]) {
    final kind = anchored ? 'popover' : 'sheet';
    testWidgets('$kind preserves the editor focus and visible keyboard', (
      tester,
    ) async {
      final focus = await mount(tester, anchored: anchored);
      expect(
        EditorPopupScope.preservesFocusOf(
          tester.element(find.byType(TextField)),
        ),
        isFalse,
      );
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      final originalEditor = tester.state(find.byType(EditableText));
      expect(focus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.tap(find.byKey(const ValueKey('open-editor-popup')));
      await tester.pumpAndSettle();
      expect(find.text('Synthetic options'), findsOneWidget);
      expect(focus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.state(find.byType(EditableText)), same(originalEditor));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('editor-popup-surface')),
          matching: find.byType(LiquidGlassSurface),
          matchRoot: true,
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Synthetic options'), findsNothing);
      expect(focus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$kind fits above the keyboard and honors safe bounds', (
      tester,
    ) async {
      await mount(tester, anchored: anchored);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.view.resetPadding);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('open-editor-popup')));
      await tester.pumpAndSettle();
      final bounds = tester.getRect(
        find.byKey(const ValueKey('editor-popup-surface')),
      );
      expect(bounds.left, greaterThanOrEqualTo(12));
      expect(bounds.right, lessThanOrEqualTo(381));
      expect(bounds.top, greaterThanOrEqualTo(56));
      expect(bounds.bottom, lessThanOrEqualTo(540));
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'the sheet handle returns after a small pull and closes on drag',
    (tester) async {
      final focus = await mount(tester, anchored: false);
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('open-editor-popup')));
      await tester.pumpAndSettle();
      final surface = find.byKey(const ValueKey('editor-popup-surface'));
      final handle = find.byKey(const ValueKey('editor-popup-drag-handle'));
      final resting = tester.getRect(surface);

      final gesture = await tester.startGesture(tester.getCenter(handle));
      await gesture.moveBy(const Offset(0, 24));
      await tester.pump(const Duration(milliseconds: 200));
      await gesture.moveBy(const Offset(0, 12));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.getRect(surface).top, greaterThan(resting.top));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.getRect(surface), resting);
      expect(focus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.drag(handle, const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(find.text('Synthetic options'), findsNothing);
      expect(focus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
