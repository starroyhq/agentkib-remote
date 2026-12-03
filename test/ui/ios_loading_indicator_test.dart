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
  testWidgets('a delayed spinner never creates a UIKit status view', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final creations = <Object?>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') creations.add(call.arguments);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: LiquidGlassTheme(
          data: _NativeTheme(),
          child: DelayedSpinner(size: 18),
        ),
      ),
    );
    expect(find.byType(LiquidGlassActivityIndicator), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));

    final indicator = find.byType(LiquidGlassActivityIndicator);
    expect(tester.getSize(indicator), const Size.square(18));
    expect(find.byType(UiKitView), findsNothing);
    expect(creations, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
