import 'dart:math' as math;

import 'package:agentkib_remote/conversations/tool_details.dart'
    show DiffPreview;
import 'package:agentkib_remote/files/diff.dart';
import 'package:agentkib_remote/files/diff_view.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _patch = '''
diff --git a/sample.txt b/sample.txt
--- a/sample.txt
+++ b/sample.txt
@@ -601,1 +901,1 @@
-old text
+new text
''';

double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  return (math.max(a, b) + .05) / (math.min(a, b) + .05);
}

void main() {
  for (final brightness in Brightness.values) {
    final colors = brightness == Brightness.light
        ? AppColors.light
        : AppColors.dark;
    testWidgets('diff row numbers and inline diff retain AA ($brightness)', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: DiffBody(
                    file: parseUnifiedDiff(_patch).single,
                    wrap: true,
                  ),
                ),
                const DiffPreview(text: '-removed\n+added'),
              ],
            ),
          ),
        ),
      );

      for (final (label, tone) in [
        ('601', colors.failed),
        ('901', colors.completed),
      ]) {
        final text = find.text(label);
        final foreground = tester.widget<Text>(text).style!.color!;
        final fill = tester
            .widget<ColoredBox>(
              find.ancestor(
                of: text,
                matching: find.byWidgetPredicate(
                  (widget) => widget is ColoredBox && widget.color == tone.soft,
                ),
              ),
            )
            .color;
        expect(
          _contrast(foreground, Color.alphaBlend(fill, colors.surface)),
          greaterThanOrEqualTo(4.5),
          reason: label,
        );
      }
      for (final (label, tone) in [
        ('-removed', colors.failed),
        ('+added', colors.completed),
      ]) {
        final text = find.text(label);
        final foreground = tester.widget<Text>(text).style!.color!;
        final fill = tester
            .widget<Container>(
              find.ancestor(
                of: text,
                matching: find.byWidgetPredicate(
                  (widget) => widget is Container && widget.color == tone.soft,
                ),
              ),
            )
            .color!;
        expect(
          _contrast(foreground, Color.alphaBlend(fill, colors.surface2)),
          greaterThanOrEqualTo(4.5),
          reason: label,
        );
      }
    });

    test('soft status fills and their text reach AA ($brightness)', () {
      for (final tone in StatusTone.values) {
        final status = colors.status(tone);
        for (final base in [
          colors.background,
          colors.surface,
          colors.surface2,
        ]) {
          expect(
            _contrast(status.text, Color.alphaBlend(status.soft, base)),
            greaterThanOrEqualTo(4.5),
            reason: '$tone over $base',
          );
        }
      }
    });
  }
}
