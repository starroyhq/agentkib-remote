import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// Every tab root uses one large title: 34 / 700 at the same place, whether
/// or not the page has glass actions beside it.
void main() {
  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    for (final locale in const [
      Locale('en'),
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      Locale('ja'),
    ]) {
      testWidgets(
        'tab titles keep one size and position (${mode.name}, $locale)',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final secrets = MemorySecrets();
          final host = HostRepository(
            secrets,
            clientFactory: (connection, _, _) => FakeHostClient(connection),
          );
          await host.connect('https://synthetic.example.test', name: 'Mac');
          final preferences = Preferences()
            ..theme = mode
            ..locale = locale;
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                secretStoreProvider.overrideWithValue(secrets),
                hostProvider.overrideWith((ref) => host),
                preferencesProvider.overrideWith((ref) => preferences),
              ],
              child: const AgentKibApp(),
            ),
          );
          await tester.pumpAndSettle();
          final tabs = tester
              .widget<LiquidGlassTabBar>(find.byType(LiquidGlassTabBar))
              .items
              .map((item) => item.label)
              .toList();
          final rects = <Rect>[];
          for (final tab in tabs) {
            await tester.tap(
              find.descendant(
                of: find.byType(LiquidGlassTabBar),
                matching: find.text(tab),
              ),
            );
            await tester.pumpAndSettle();
            final title = find.descendant(
              of: find.byType(AppLargeTitle),
              matching: find.byKey(const ValueKey('large-title-heading')),
            );
            final style = tester.widget<Text>(title).style;
            expect(style?.fontSize, 34);
            expect(style?.fontWeight, FontWeight.w700);
            rects.add(tester.getRect(title));
          }
          expect(rects.map((rect) => rect.left).toSet(), hasLength(1));
          expect(rects.map((rect) => rect.top).toSet(), hasLength(1));
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
