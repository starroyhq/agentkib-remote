import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/ui/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

class _Config extends ChangeNotifier {
  _Config() {
    controllers.add(text);
  }

  TextEditingController text = TextEditingController();
  final controllers = <TextEditingController>[];
  final changes = <String>[];
  final expandedReports = <bool>[];
  final expansionPhases = <SchedulerPhase>[];
  ValueChanged<bool>? expandedListener;
  bool attached = false, showStop = false, enabled = true;
  bool disableAnimations = false;
  int adds = 0, sends = 0, stops = 0, models = 0, removed = 0;

  void change(VoidCallback update) {
    update();
    notifyListeners();
  }

  void replaceText(TextEditingController next) {
    controllers.add(next);
    change(() => text = next);
  }
}

void main() {
  final field = find.byType(TextField);
  final editor = find.byType(EditableText);
  final surface = find.byKey(const ValueKey('composer-surface'));
  final layout = find.byKey(const ValueKey('composer-layout'));
  final actions = find.byKey(const ValueKey('composer-actions'));
  final model = find.byKey(const ValueKey('composer-model'));
  final send = find.byKey(const ValueKey('composer-send'));
  final stop = find.byKey(const ValueKey('composer-stop'));
  final elsewhere = find.byKey(const ValueKey('outside-composer'));

  Future<_Config> mount(
    WidgetTester tester, {
    Size size = const Size(393, 852),
    double textScale = 1,
    Locale locale = const Locale('en'),
    String initialText = '',
    String modelName = 'GPT synthetic model · Ultra',
    String? modelEffort,
    bool attached = false,
    bool disableAnimations = false,
    bool reduceMotion = false,
    bool reportExpansion = false,
    bool reduceTransparency = false,
    bool highContrast = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final config = _Config()
      ..text.text = initialText
      ..attached = attached
      ..disableAnimations = disableAnimations;
    if (reportExpansion) {
      config.expandedListener = (value) {
        config.expandedReports.add(value);
        config.expansionPhases.add(SchedulerBinding.instance.schedulerPhase);
      };
    }
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      for (final controller in config.controllers) {
        controller.dispose();
      }
      config.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (context, child) => ListenableBuilder(
          listenable: config,
          builder: (context, _) => LiquidGlassTheme(
            data: LiquidGlassThemeData(
              reduceMotion: reduceMotion,
              reduceTransparency: reduceTransparency,
            ),
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(textScale),
                disableAnimations: config.disableAnimations,
                highContrast: highContrast,
              ),
              child: child!,
            ),
          ),
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                Expanded(
                  child: GestureDetector(
                    key: const ValueKey('outside-composer'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => FocusScope.of(context).unfocus(),
                    child: const SizedBox.expand(),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: ListenableBuilder(
                    // Deliberately do not listen to text: the composer's own
                    // listener must observe drafts restored outside onChanged.
                    listenable: config,
                    builder: (context, _) => ChatComposer(
                      text: config.text,
                      hint: context.strings.composerHint,
                      enabled: config.enabled,
                      attachments: [
                        if (config.attached)
                          ComposerAttachment(
                            label: 'Synthetic attachment',
                            icon: Icons.insert_drive_file_outlined,
                            onRemove: () => config.change(() {
                              config.attached = false;
                              config.removed++;
                            }),
                          ),
                      ],
                      onChanged: config.changes.add,
                      onExpandedChanged: config.expandedListener,
                      onAdd: (_) => config.adds++,
                      model: modelName,
                      modelEffort: modelEffort,
                      onModel: () => config.models++,
                      showStop: config.showStop,
                      onStop: () => config.stops++,
                      onSend: (_) => config.sends++,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return config;
  }

  void expectCompact(WidgetTester tester) {
    expect(surface, findsOneWidget);
    expect(layout, findsOneWidget);
    expect(model, findsNothing);
    expect(
      tester.getCenter(editor).dy,
      closeTo(tester.getCenter(actions).dy, 1),
    );
    final action = stop.evaluate().isEmpty ? send : stop;
    expect(
      tester.getCenter(editor).dy,
      closeTo(tester.getCenter(action).dy, 1),
    );
  }

  void expectExpanded(WidgetTester tester) {
    expect(model, findsOneWidget);
    expect(tester.widget<TextField>(field).minLines, greaterThanOrEqualTo(2));
    expect(
      tester.getRect(editor).bottom,
      lessThanOrEqualTo(tester.getRect(actions).top + 1),
    );
  }

  testWidgets(
    'the compact visual surface is narrower and both modes stay centered',
    (tester) async {
      await mount(tester);
      final compact = tester.getRect(surface);
      expect(compact.center.dx, closeTo(393 / 2, 0.5));
      await tester.tap(field);
      await tester.pumpAndSettle();
      final expanded = tester.getRect(surface);
      expect(compact.width, lessThan(expanded.width - 12));
      expect(expanded.width, closeTo(393 - 24, 0.5));
      expect(expanded.center.dx, closeTo(compact.center.dx, 0.5));
      await tester.tap(elsewhere);
      await tester.pumpAndSettle();
      expect(tester.getRect(surface).width, closeTo(compact.width, 0.5));
      expect(tester.getCenter(surface).dx, closeTo(compact.center.dx, 0.5));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the composer retains its published glass surface and accessible material preferences',
    (tester) async {
      await mount(tester);
      void expectPublishedSurface({required bool expanded}) {
        final glass = tester.widget<LiquidGlassSurface>(surface);
        expect(glass.radius, AppRadius.xl);
        expect(glass.padding, EdgeInsets.all(expanded ? 8 : 4));
        expect(glass.tint, isNull);
        expect(tester.widget<TextField>(field).decoration?.filled, isFalse);
      }

      expectPublishedSurface(expanded: false);
      // 0.10.0 planar fallback uses an opaque fill without BackdropFilter.
      expect(
        find.descendant(of: surface, matching: find.byType(BackdropFilter)),
        findsNothing,
      );
      expect(
        find
            .descendant(of: surface, matching: find.byType(DecoratedBox))
            .evaluate()
            .where((element) {
              final decoration = (element.widget as DecoratedBox).decoration;
              return decoration is BoxDecoration && decoration.color?.a == 1;
            }),
        isNotEmpty,
      );
      await tester.tap(field);
      await tester.pumpAndSettle();
      expectPublishedSurface(expanded: true);
      await tester.tap(elsewhere);
      await tester.pumpAndSettle();
      for (final contrast in [false, true]) {
        await mount(
          tester,
          reduceTransparency: !contrast,
          highContrast: contrast,
        );
        expectPublishedSurface(expanded: false);
        expect(
          find.descendant(of: surface, matching: find.byType(BackdropFilter)),
          findsNothing,
        );
        final bounds = tester.getRect(surface);
        final opaqueBackgrounds = find
            .descendant(of: surface, matching: find.byType(DecoratedBox))
            .evaluate()
            .where((element) {
              final rect = tester.getRect(
                find.byElementPredicate((e) => identical(e, element)),
              );
              final decoration = (element.widget as DecoratedBox).decoration;
              return (rect.topLeft - bounds.topLeft).distance < 0.5 &&
                  (rect.bottomRight - bounds.bottomRight).distance < 0.5 &&
                  decoration is BoxDecoration &&
                  decoration.color?.a == 1;
            });
        expect(opaqueBackgrounds, isNotEmpty);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'expansion reports the initial state and only real mode changes to its subscriber',
    (tester) async {
      final config = await mount(tester, reportExpansion: true);
      expect(config.expandedReports, [false]);
      config.change(() => config.enabled = true);
      await tester.pumpAndSettle();
      expect(config.expandedReports, [false]);
      await tester.tap(field);
      await tester.pumpAndSettle();
      expect(config.expandedReports, [false, true]);

      expect(
        config.expansionPhases,
        everyElement(SchedulerPhase.postFrameCallbacks),
      );
      await tester.enterText(field, 'Retained draft');
      await tester.pumpAndSettle();
      await tester.tap(elsewhere);
      await tester.pumpAndSettle();
      expect(config.expandedReports, [false, true]);

      final replacementReports = <bool>[];
      config.change(() => config.expandedListener = replacementReports.add);
      await tester.pumpAndSettle();
      expect(replacementReports, [true]);
      expect(config.expandedReports, [false, true]);
      config.text.clear();
      await tester.pumpAndSettle();
      expect(replacementReports, [true, false]);
      config.change(() => config.attached = true);
      await tester.pumpAndSettle();
      expect(replacementReports, [true, false, true]);
      config.change(() => config.attached = true);
      await tester.pumpAndSettle();
      expect(replacementReports, [true, false, true]);
      await tester.tap(find.byTooltip('Remove Synthetic attachment'));
      await tester.pumpAndSettle();
      expect(replacementReports, [true, false, true, false]);
      expect(tester.takeException(), isNull);
    },
  );

  for (final withAttachment in [false, true]) {
    testWidgets(
      'initial ${withAttachment ? 'attachment' : 'draft'} reports expanded once after layout',
      (tester) async {
        final config = await mount(
          tester,
          reportExpansion: true,
          attached: withAttachment,
          initialText: withAttachment ? '' : 'Restored draft',
        );
        expectExpanded(tester);
        expect(config.expandedReports, [true]);
        expect(config.expansionPhases, [SchedulerPhase.postFrameCallbacks]);
        config.change(() => config.enabled = true);
        await tester.pumpAndSettle();
        expect(config.expandedReports, [true]);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'empty composer expands on focus and collapses on blur without replacing the field',
    (tester) async {
      final config = await mount(tester);
      expectCompact(tester);
      final originalField = tester.element(field);
      final focus = tester.widget<EditableText>(editor).focusNode;
      final compactHeight = tester.getSize(surface).height;
      await tester.tap(field);
      await tester.pumpAndSettle();
      expectExpanded(tester);
      expect(tester.element(field), same(originalField));
      expect(tester.widget<EditableText>(editor).focusNode, same(focus));
      expect(focus.hasFocus, isTrue);
      expect(config.models, 0);
      expect(tester.getSize(surface).height, greaterThan(compactHeight + 20));
      await tester.tap(elsewhere);
      await tester.pumpAndSettle();
      expectCompact(tester);
      expect(tester.element(field), same(originalField));
      expect(tester.getSize(surface).height, closeTo(compactHeight, 0.1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a draft remains expanded after blur and collapses only when cleared',
    (tester) async {
      final config = await mount(tester);
      await tester.enterText(field, 'Keep this draft');
      await tester.pumpAndSettle();
      expectExpanded(tester);
      await tester.tap(elsewhere);
      await tester.pumpAndSettle();
      expectExpanded(tester);
      expect(config.text.text, 'Keep this draft');
      config.text.clear();
      await tester.pumpAndSettle();
      expectCompact(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'external restoration and controller replacement update the mode without stale listeners',
    (tester) async {
      final config = await mount(tester);
      final previous = config.text;
      previous.text = 'Restored externally';
      await tester.pumpAndSettle();
      expectExpanded(tester);
      expect(config.changes, isEmpty);
      final fieldElement = tester.element(field);
      config.replaceText(TextEditingController());
      await tester.pumpAndSettle();
      expectCompact(tester);
      expect(tester.element(field), same(fieldElement));
      previous.text = 'Late change on the retired controller';
      await tester.pumpAndSettle();
      expectCompact(tester);
      expect(tester.widget<TextField>(field).controller, same(config.text));
      config.text.text = 'New controller draft';
      await tester.pumpAndSettle();
      expectExpanded(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an attachment expands the empty composer and removing it restores the compact row',
    (tester) async {
      final config = await mount(tester, attached: true);
      expectExpanded(tester);
      expect(find.text('Synthetic attachment'), findsOneWidget);
      await tester.tap(find.byTooltip('Remove Synthetic attachment'));
      await tester.pumpAndSettle();
      expect(config.removed, 1);
      expectCompact(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'selection, composing text and focus survive an expansion while typing',
    (tester) async {
      final config = await mount(tester);
      final original = tester.element(field);
      final focus = tester.widget<EditableText>(editor).focusNode;
      await tester.tap(field);
      await tester.pumpAndSettle();
      const editing = TextEditingValue(
        text: '你好 composing',
        selection: TextSelection(baseOffset: 1, extentOffset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      tester.testTextInput.updateEditingValue(editing);
      await tester.pumpAndSettle();
      expectExpanded(tester);
      expect(tester.element(field), same(original));
      expect(tester.widget<EditableText>(editor).focusNode, same(focus));
      expect(focus.hasFocus, isTrue);
      expect(config.text.value, editing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reduced motion changes modes without replacing the editor or losing focus',
    (tester) async {
      final config = await mount(tester, disableAnimations: true);
      final original = tester.element(field);
      final focus = tester.widget<EditableText>(editor).focusNode;
      expectCompact(tester);
      await tester.tap(field);
      await tester.pumpAndSettle();
      expectExpanded(tester);
      expect(tester.element(field), same(original));
      expect(tester.widget<EditableText>(editor).focusNode, same(focus));
      expect(focus.hasFocus, isTrue);
      config.text.text = 'Draft with reduced motion';
      await tester.tap(elsewhere);
      await tester.pumpAndSettle();
      expectExpanded(tester);
      config.text.clear();
      await tester.pumpAndSettle();
      expectCompact(tester);
      expect(tester.element(field), same(original));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the app reduce-motion preference removes composer resizing animation',
    (tester) async {
      await mount(tester, reduceMotion: true);
      expectCompact(tester);
      expect(
        find.descendant(of: surface, matching: find.byType(AnimatedSize)),
        findsNothing,
      );
      await tester.tap(field);
      await tester.pump();
      expectExpanded(tester);
      final expandedHeight = tester.getSize(surface).height;
      await tester.pump(const Duration(milliseconds: 90));
      expect(tester.getSize(surface).height, expandedHeight);
      await tester.tap(elsewhere);
      await tester.pump();
      expectCompact(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'changing the system animation preference preserves the active editor and composing draft',
    (tester) async {
      final config = await mount(tester);
      final original = tester.element(field);
      final focus = tester.widget<EditableText>(editor).focusNode;
      await tester.tap(field);
      await tester.pumpAndSettle();
      const editing = TextEditingValue(
        text: '你好 composing',
        selection: TextSelection(baseOffset: 1, extentOffset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      config.text.value = editing;
      await tester.pumpAndSettle();
      for (final disabled in [true, false]) {
        config.change(() => config.disableAnimations = disabled);
        await tester.pumpAndSettle();
        expectExpanded(tester);
        expect(tester.element(field), same(original));
        expect(tester.widget<EditableText>(editor).focusNode, same(focus));
        expect(focus.hasFocus, isTrue);
        expect(config.text.value, editing);
      }
      config.text.clear();
      await tester.pumpAndSettle();
      for (final disabled in [true, false]) {
        config.change(() => config.disableAnimations = disabled);
        await tester.pumpAndSettle();
        expectExpanded(tester);
        expect(tester.element(field), same(original));
        expect(tester.widget<EditableText>(editor).focusNode, same(focus));
        expect(focus.hasFocus, isTrue);
        expect(config.text.text, isEmpty);
      }
      await tester.tap(elsewhere);
      await tester.pumpAndSettle();
      expectCompact(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'composer accessory taps preserve focus for touch and mouse input',
    (tester) async {
      final config = await mount(tester, reportExpansion: true);
      await tester.tap(field);
      await tester.pumpAndSettle();
      final focus = tester.widget<EditableText>(editor).focusNode;
      final bounds = tester.getRect(surface);
      for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
        for (final button in [
          find.byKey(const ValueKey('composer-attach')),
          model,
        ]) {
          await tester.tap(button, kind: kind);
          await tester.pumpAndSettle();
          expect(focus.hasFocus, isTrue);
          expect(tester.testTextInput.isVisible, isTrue);
          expect(tester.getRect(surface), bounds);
        }
      }
      expect(config.adds, 2);
      expect(config.models, 2);
      expect(config.expandedReports, [false, true]);
      await tester.tap(elsewhere);
      await tester.pumpAndSettle();
      expectCompact(tester);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'compact and expanded action buttons keep their actual callbacks',
    (tester) async {
      final config = await mount(tester);
      await tester.tap(send);
      expect(config.sends, 1);
      await tester.tap(find.byKey(const ValueKey('composer-attach')));
      expect(config.adds, 1);
      config.change(() => config.showStop = true);
      await tester.pumpAndSettle();
      expectCompact(tester);
      await tester.tap(stop);
      expect(config.stops, 1);
      await tester.tap(field);
      await tester.pumpAndSettle();
      expectExpanded(tester);
      await tester.tap(model);
      expect(config.models, 1);
      await tester.tap(stop);
      expect(config.stops, 2);
      config.change(() => config.showStop = false);
      await tester.pumpAndSettle();
      await tester.tap(send);
      expect(config.sends, 2);
      expect(tester.takeException(), isNull);
    },
  );

  for (final locale in [
    const Locale('en'),
    const Locale('zh'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    const Locale('ja'),
  ]) {
    testWidgets(
      'compact and expanded composer fit 320-wide large text in $locale',
      (tester) async {
        await mount(
          tester,
          size: const Size(320, 700),
          textScale: 1.8,
          locale: locale,
        );
        expectCompact(tester);
        await tester.tap(field);
        await tester.pumpAndSettle();
        expectExpanded(tester);
        expect(tester.takeException(), isNull);
        for (final button in [actions, model, send]) {
          final rect = tester.getRect(button);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(320));
        }
      },
    );
  }

  testWidgets('a narrow model button truncates the model before the effort', (
    tester,
  ) async {
    const name = 'GPT synthetic model with a very long suffix';
    final semantics = tester.ensureSemantics();
    await mount(
      tester,
      size: const Size(320, 700),
      textScale: 1.2,
      modelName: name,
      modelEffort: '高',
    );
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(find.text(' · 高'), findsOneWidget);
    expect(find.bySemanticsLabel('$name · 高'), findsOneWidget);
    expect(
      tester.getSize(find.text(name)).width,
      lessThan(
        tester.getSize(model).width -
            tester.getSize(find.text(' · 高')).width,
      ),
    );
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });
}
