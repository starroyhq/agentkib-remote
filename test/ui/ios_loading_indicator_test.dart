import 'package:agentkib_remote/ui/activity_indicator.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final creations = <Object?>[];

  setUp(() {
    creations.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async {
        if (call.method == 'create') creations.add(call.arguments);
        return null;
      },
    );
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      null,
    );
  });

  testWidgets('a delayed spinner never creates a UIKit status view', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: LiquidGlassTheme(
          data: _NativeTheme(),
          child: DelayedSpinner(size: 18),
        ),
      ),
    );
    expect(find.byType(AppActivityIndicator), findsNothing);
    expect(find.byType(LiquidGlassActivityIndicator), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));

    final indicator = find.byType(AppActivityIndicator);
    expect(tester.getSize(indicator), const Size.square(18));
    expect(find.byType(LiquidGlassActivityIndicator), findsNothing);
    expect(find.byType(UiKitView), findsNothing);
    expect(creations, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an inline app spinner keeps its size and color in Flutter', (
    tester,
  ) async {
    const color = Color(0xff315a91);
    await tester.pumpWidget(
      const MaterialApp(
        home: LiquidGlassTheme(
          data: _NativeTheme(),
          child: Center(child: AppActivityIndicator(size: 14, color: color)),
        ),
      ),
    );

    final indicator = find.byType(AppActivityIndicator);
    expect(tester.getSize(indicator), const Size.square(14));
    expect(tester.widget<AppActivityIndicator>(indicator).color, color);
    expect(find.byType(LiquidGlassActivityIndicator), findsNothing);
    expect(find.byType(UiKitView), findsNothing);
    expect(creations, isEmpty);
  });

  testWidgets('an app progress bar draws rounded progress without UIKit', (
    tester,
  ) async {
    const color = Color(0xff315a91);
    const trackColor = Color(0xffd7e4f3);

    Future<void> showProgress(double progress) => tester.pumpWidget(
      MaterialApp(
        home: LiquidGlassTheme(
          data: const _NativeTheme(),
          child: Center(
            child: AppProgressView(
              progress: progress,
              height: 3,
              color: color,
              trackColor: trackColor,
              semanticLabel: 'Loading page',
              semanticValue: '${(progress * 100).round()}%',
            ),
          ),
        ),
      ),
    );

    await showProgress(.4);
    final indicator = find.byType(LinearProgressIndicator);
    final bar = tester.widget<LinearProgressIndicator>(indicator);
    expect(bar.value, .4);
    expect(bar.minHeight, 3);
    expect(bar.borderRadius, BorderRadius.circular(1.5));
    expect(bar.color, color);
    expect(bar.backgroundColor, trackColor);

    await showProgress(.75);
    expect(tester.widget<LinearProgressIndicator>(indicator).value, .75);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Loading page')).value,
      '75%',
    );
    expect(find.byType(UiKitView), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(creations, isEmpty);
  });
}
