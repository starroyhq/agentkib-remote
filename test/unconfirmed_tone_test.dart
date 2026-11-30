import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('结果未确认 reads amber, not purple ($brightness)', (tester) async {
      late AppColors colors;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          home: Builder(
            builder: (context) {
              colors = AppColors.of(context);
              return const SizedBox();
            },
          ),
        ),
      );
      final unconfirmed = colors.status(AppStatus.verify.tone);
      expect(unconfirmed.main, colors.waiting.main);
      expect(unconfirmed.text, colors.waiting.text);
      expect(unconfirmed.main, isNot(colors.verify.main));
    });
  }
}
