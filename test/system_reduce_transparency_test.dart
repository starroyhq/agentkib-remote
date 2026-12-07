import 'package:agentkib_remote/conversations/conversation_header.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/system_reduce_transparency.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('system, app and high-contrast settings update the glass theme', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final settings = StateProvider<bool>((ref) => true);
    final preferences = Preferences()..locale = const Locale('en');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secretStoreProvider.overrideWithValue(MemorySecrets()),
          preferencesProvider.overrideWith((ref) => preferences),
          systemReduceTransparencyProvider.overrideWith(
            (ref) => ref.watch(settings),
          ),
        ],
        child: const AgentKibApp(),
      ),
    );
    await tester.pumpAndSettle();
    final app = find.byType(AgentKibApp);
    final providers = ProviderScope.containerOf(tester.element(app));
    BuildContext tabContext() => tester.element(find.byType(LiquidGlassTabBar));
    bool opaque() => LiquidGlassTheme.of(tabContext()).reduceTransparency;
    void expectHighContrast() {
      final colors = AppColors.of(tabContext());
      final theme = Theme.of(tabContext());
      expect(theme.dividerColor, colors.textSecondary);
      expect(theme.colorScheme.onSurfaceVariant, colors.textSecondary);
      final luminance = colors.textSecondary.computeLuminance() + 0.05;
      for (final surface in [
        colors.background,
        colors.surface,
        colors.surface2,
        theme.colorScheme.surfaceContainerHighest,
      ]) {
        final ratio = luminance / (surface.computeLuminance() + 0.05);
        expect(ratio < 1 ? 1 / ratio : ratio, greaterThanOrEqualTo(7));
      }
    }

    expect(opaque(), true);
    providers.read(settings.notifier).state = false;
    await tester.pumpAndSettle();
    expect(opaque(), false);

    await preferences.update(opaque: true);
    await tester.pumpAndSettle();
    expect(opaque(), true);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(highContrast: true);
    await preferences.update(opaque: false);
    await tester.pumpAndSettle();
    expect(opaque(), true);
    expectHighContrast();

    await preferences.update(theme: ThemeMode.dark);
    await tester.pumpAndSettle();
    expectHighContrast();
    expect(AppColors.of(tabContext()).waiting.soft.a, 1);

    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    await tester.pumpAndSettle();
    expect(opaque(), false);
    expect(AppColors.of(tabContext()).waiting.soft.a, lessThan(1));
    expect(
      AppColors.of(tabContext()).textSecondary,
      AppColors.dark.textSecondary,
    );
  });

  testWidgets('visible scroll edges switch from fades to one-pixel dividers', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final theme = buildAppTheme(Brightness.light);

    Widget preview({required bool opaque}) => MaterialApp(
      theme: theme,
      home: LiquidGlassTheme(
        data: LiquidGlassThemeData(reduceTransparency: opaque),
        child: Scaffold(
          body: Stack(
            children: [
              LiquidGlassScrollEdgeEffect(
                bottom: 64,
                child: ListView(
                  controller: scroll,
                  children: const [SizedBox(height: 1200)],
                ),
              ),
              ConversationHeaderBackdrop(scroll: scroll, headerBottom: 64),
            ],
          ),
        ),
      ),
    );

    await tester.pumpWidget(preview(opaque: false));
    scroll.jumpTo(96);
    await tester.pumpAndSettle();
    expect(scroll.offset, 96);
    final fades = find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).gradient is LinearGradient,
    );
    expect(fades, findsNWidgets(2));

    await tester.pumpWidget(preview(opaque: true));
    await tester.pumpAndSettle();
    expect(fades, findsNothing);
    final topLine = find.byWidgetPredicate(
      (widget) => widget is ColoredBox && widget.color == theme.dividerColor,
    );
    expect(tester.getSize(topLine).height, 0.5);
    final bottomEdge = find.byWidgetPredicate((widget) {
      if (widget is! DecoratedBox) return false;
      final decoration = widget.decoration;
      if (decoration is! BoxDecoration) return false;
      final border = decoration.border;
      return decoration.color == theme.scaffoldBackgroundColor &&
          border is Border &&
          border.top == BorderSide(color: theme.dividerColor, width: 0.5);
    });
    expect(bottomEdge, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
