// Synthetic iOS compositor acceptance; no accounts, files or host connections.
import 'dart:io';

import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/pickers.dart';
import 'package:agentkib_remote/ui/popover_menu.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('native composer stays visible behind editor accessory popups', (
    tester,
  ) async {
    expect(Platform.isIOS && liquidGlassNativeAvailable, isTrue);
    final text = TextEditingController();
    final observer = LiquidGlassNavigatorObserver();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      text.dispose();
      observer.dispose();
    });

    for (final brightness in [Brightness.light, Brightness.dark]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          navigatorObservers: [observer],
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  const Expanded(
                    child: Center(child: Text('Synthetic conversation')),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: ChatComposer(
                      text: text,
                      hint: 'Keep this input visible',
                      enabled: true,
                      attachments: const [],
                      onChanged: (_) {},
                      onAdd: (anchor) => showPopoverMenu<String>(
                        context,
                        anchorContext: anchor,
                        preserveEditorFocus: true,
                        sections: const [
                          [
                            PopoverMenuItem(value: 'file', label: 'File'),
                            PopoverMenuItem(value: 'photo', label: 'Photo'),
                            PopoverMenuItem(value: 'camera', label: 'Camera'),
                          ],
                        ],
                      ),
                      model: 'Synthetic model',
                      onModel: () => showAppSheet<void>(
                        context,
                        preserveEditorFocus: true,
                        builder: (context) => AppSheetPage(
                          title: 'Synthetic settings',
                          actions: [
                            LiquidGlassAction(
                              id: 'fixture-done',
                              label: 'Done',
                              onPressed: () => Navigator.pop(context),
                            ),
                          ],
                          children: [
                            AppPickerRow<String>(
                              label: 'Model',
                              value: 'one',
                              choices: const {
                                'one': 'Model one',
                                'two': 'Model two',
                              },
                              onChanged: (_) {},
                            ),
                          ],
                        ),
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
      final field = find.byType(TextField);
      await tester.tap(field);
      await tester.pumpAndSettle();
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (tester.view.viewInsets.bottom == 0 &&
          DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.view.viewInsets.bottom, greaterThan(0));
      await tester.pumpAndSettle();
      final editable = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      final state = tester.state<EditableTextState>(editable);
      expect(
        LiquidGlassTheme.modeOf(tester.element(field)),
        LiquidGlassMode.native,
      );
      final bounds = tester.getRect(
        find.byKey(const ValueKey('composer-surface')),
      );

      Future<void> capture(String phase) async {
        expect(state.widget.focusNode.hasFocus, isTrue);
        expect(tester.state(editable), same(state));
        expect(
          tester.getRect(find.byKey(const ValueKey('composer-surface'))),
          bounds,
        );
        expect(tester.takeException(), isNull);
        for (final popup
            in find.byKey(const ValueKey('editor-popup-surface')).evaluate()) {
          expect(
            tester.getRect(find.byWidget(popup.widget)).bottom,
            lessThanOrEqualTo(bounds.top - 8),
          );
        }
        await binding.takeScreenshot(
          'glass-app-flow-composer-${brightness.name}-$phase',
        );
      }

      await capture('before');
      // This rendering probe invokes the composer's callback; it does not
      // claim to exercise a UIKit button gesture.
      tester.widget<ChatComposer>(find.byType(ChatComposer)).onAdd!(
        tester.element(find.byKey(const ValueKey('composer-actions'))),
      );
      await tester.pumpAndSettle();
      await capture('attachments');
      await tester.tap(find.text('File'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-model')));
      await tester.pumpAndSettle();
      await capture('settings');
      await tester.tap(find.byType(AppPickerRow<String>));
      await tester.pumpAndSettle();
      await capture('models');
      await tester.tap(find.text('Model two'));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.text('Synthetic settings'))).pop();
      await tester.pumpAndSettle();
      await capture('closed');
    }
  });
}
