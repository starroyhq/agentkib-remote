import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/ui/pickers.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/sheet_actions.dart';

// Exercise the published package's native widgets without requiring UIKit on
// the test host. Popup copyWith must still resolve its own Flutter material.
class _NativeTheme extends LiquidGlassThemeData {
  const _NativeTheme({super.mode});

  @override
  LiquidGlassMode resolve({
    required bool nativeAvailable,
    bool highContrast = false,
    bool disableAnimations = false,
  }) => mode == LiquidGlassMode.opaque || highContrast
      ? LiquidGlassMode.opaque
      : LiquidGlassMode.native;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const lifecycle = MethodChannel('flutter_adaptive_liquid_glass/lifecycle');
  const menuChannel = MethodChannel('flutter_adaptive_liquid_glass/menu');
  final channels = <String>{};
  final calls = <String>[];
  final menuCalls = <String>[];

  setUp(() {
    calls.clear();
    menuCalls.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(lifecycle, (
      call,
    ) async {
      calls.add(call.method);
      return null;
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(menuChannel, (
      call,
    ) async {
      menuCalls.add(call.method);
      if (call.method == 'showMenu') {
        final args = call.arguments as Map;
        final items = (args['items'] as List).cast<Map>();
        for (final item in items) {
          if (item['label'] == 'Second model') return item['id'] as int;
        }
        return items.isEmpty ? null : items.first['id'] as int;
      }
      return null;
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async {
        if (call.method == 'create') {
          final arguments = call.arguments as Map;
          final name = '${arguments['viewType']}/${arguments['id']}';
          channels.add(name);
          binding.defaultBinaryMessenger.setMockMethodCallHandler(
            MethodChannel(name),
            (call) async =>
                call.method == 'intrinsicSize' ? {'width': 48.0} : null,
          );
        }
        return null;
      },
    );
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(lifecycle, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(menuChannel, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      null,
    );
    for (final channel in channels) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel(channel),
        null,
      );
    }
    channels.clear();
  });

  final composer = find.byType(ChatComposer);
  final field = find.descendant(of: composer, matching: find.byType(TextField));
  final editor = find.descendant(
    of: field,
    matching: find.byType(EditableText),
  );
  final popup = find.byKey(const ValueKey('editor-popup-surface'));
  final menuPopover = find.byKey(const ValueKey('liquid-glass-popover-surface'));

  Future<void> mount(
    WidgetTester tester, {
    required Brightness brightness,
    bool opaque = false,
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    final text = TextEditingController();
    final model = ValueNotifier('first');
    final observer = LiquidGlassNavigatorObserver.debug(nativeAvailable: true);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      observer.dispose();
      text.dispose();
      model.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        navigatorObservers: [observer],
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (_, child) => LiquidGlassTheme(
          data: _NativeTheme(
            mode: opaque ? LiquidGlassMode.opaque : LiquidGlassMode.auto,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: ChatComposer(
                  text: text,
                  hint: 'Synthetic message',
                  enabled: true,
                  attachments: const [],
                  onChanged: (_) {},
                  model: 'First model',
                  onAdd: (anchor) => showLiquidGlassMenu<String>(
                    context: context,
                    anchorContext: anchor,
                    fitContent: true,
                    items: const [
                      LiquidGlassMenuItem(
                        value: 'file',
                        label: 'Synthetic file',
                      ),
                    ],
                  ),
                  onModel: () => showAppSheet<void>(
                    context,
                    preserveEditorFocus: true,
                    builder: (context) => AppSheetPage(
                      title: 'Synthetic models',
                      actions: [
                        LiquidGlassAction(
                          id: 'close-models',
                          label: 'Done',
                          onPressed: () => Navigator.pop(context),
                        ),
                      ],
                      children: [
                        ValueListenableBuilder(
                          valueListenable: model,
                          builder: (_, value, _) => AppPickerRow<String>(
                            label: 'Model',
                            value: value,
                            choices: const {
                              'first': 'First model',
                              'second': 'Second model',
                            },
                            onChanged: (next) => model.value = next,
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
      ),
    );
    await tester.pumpAndSettle();
  }

  void expectPopupMode(WidgetTester tester, LiquidGlassMode mode) {
    expect(popup, findsWidgets);
    for (final element in popup.evaluate()) {
      expect(LiquidGlassTheme.modeOf(element), mode);
    }
  }

  for (final brightness in Brightness.values) {
    for (final opaque in [false, true]) {
      testWidgets(
        'editor popups and native menus keep source editing in $brightness opaque=$opaque',
        (tester) async {
          await mount(tester, brightness: brightness, opaque: opaque);
          final nativeViews = find.descendant(
            of: composer,
            matching: find.byType(UiKitView, skipOffstage: false),
          );
          if (!opaque) expect(nativeViews, findsWidgets);
          await tester.tap(field);
          await tester.pumpAndSettle();
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          await tester.pumpAndSettle();
          final original = tester.state<EditableTextState>(editor);
          final focus = original.widget.focusNode;
          final bounds = tester.getRect(
            find.byKey(const ValueKey('composer-surface')),
          );
          void expectEditing() {
            expect(tester.state(editor), same(original));
            expect(focus.hasFocus, isTrue);
            expect(tester.testTextInput.isVisible, isTrue);
            expect(
              tester.getRect(find.byKey(const ValueKey('composer-surface'))),
              bounds,
            );
            for (final element in popup.evaluate()) {
              expect(
                tester.getRect(find.byWidget(element.widget)).bottom,
                lessThanOrEqualTo(bounds.top - 8),
                reason:
                    'Accessory popups must leave the entire composer visible',
              );
            }
          }

          void expectSourceNativeVisibility(bool visible) {
            if (opaque) return;
            for (final view in nativeViews.evaluate()) {
              final visibility = find.ancestor(
                of: find.byWidget(view.widget, skipOffstage: false),
                matching: find.byType(Visibility, skipOffstage: false),
              );
              expect(
                tester.widget<Visibility>(visibility.first).visible,
                visible,
              );
            }
          }

          void expectSourceMaterial() {
            final backgrounds = find
                .descendant(
                  of: find.byKey(const ValueKey('composer-surface')),
                  matching: find.byType(DecoratedBox),
                )
                .evaluate()
                .where((element) {
                  final decoration =
                      (element.widget as DecoratedBox).decoration;
                  return decoration is BoxDecoration &&
                      decoration.color?.a == 1 &&
                      tester.getRect(find.byWidget(element.widget)) == bounds;
                });
            expect(backgrounds, isNotEmpty);
            expect(find.text('Synthetic message'), findsOneWidget);
          }

          await tester.tap(find.byKey(const ValueKey('composer-actions')));
          await tester.pumpAndSettle();
          expectEditing();
          if (opaque) {
            expect(menuCalls, isEmpty);
            expect(menuPopover, findsOneWidget);
            await tester.tap(find.text('Synthetic file'));
            await tester.pumpAndSettle();
            expect(menuPopover, findsNothing);
          } else {
            expect(menuCalls, ['showMenu']);
            expect(menuPopover, findsNothing);
            expectSourceNativeVisibility(true);
            expect(nativeViews, findsWidgets);
          }
          expectEditing();

          await tester.tap(find.byKey(const ValueKey('composer-model')));
          await tester.pumpAndSettle();
          expectEditing();
          expectSourceNativeVisibility(false);
          expectSourceMaterial();
          expectPopupMode(
            tester,
            opaque ? LiquidGlassMode.opaque : LiquidGlassMode.native,
          );
          if (!opaque) expect(calls, contains('suppressGlassEffects'));
          await tester.tap(find.byType(AppPickerRow<String>));
          await tester.pumpAndSettle();
          if (opaque) {
            expect(menuPopover, findsOneWidget);
            expectEditing();
            await tester.tap(find.text('Second model').hitTestable());
            await tester.pumpAndSettle();
            expect(menuPopover, findsNothing);
          } else {
            expect(menuCalls, ['showMenu', 'showMenu']);
          }
          expect(find.text('Second model'), findsOneWidget);
          expectEditing();
          if (opaque) {
            await tester.tap(find.byKey(const ValueKey('close-models')));
          } else {
            sheetAction(tester, 'close-models').onPressed!();
          }
          await tester.pumpAndSettle();
          expect(popup, findsNothing);
          expectEditing();
          expectSourceNativeVisibility(true);
          if (!opaque) {
            expect(nativeViews, findsWidgets);
            expect(calls.last, 'unsuppressGlassEffects');
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
