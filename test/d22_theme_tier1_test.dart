import 'dart:io';

import 'package:agentkib_remote/conversations/composer_attachments.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrastRatio(Color foreground, Color background) {
  final effectiveFg = foreground.a < 1
      ? Color.alphaBlend(foreground, background)
      : foreground;
  final l1 = effectiveFg.computeLuminance();
  final l2 = background.computeLuminance();
  final (lighter, darker) = l1 >= l2 ? (l1, l2) : (l2, l1);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  group('D22 Tier 1 text contrast and visual hierarchy', () {
    for (final brightness in Brightness.values) {
      for (final opaque in [false, true]) {
        test(
          'text tokens meet AA and preserve primary > secondary > tertiary hierarchy ($brightness, opaque=$opaque)',
          () {
            final theme = buildAppTheme(brightness, opaque: opaque);
            final colors = theme.extension<AppColors>()!;
            final surfaces = [colors.background, colors.surface, colors.surface2];

            for (final surface in surfaces) {
              final cPrimary = _contrastRatio(colors.textPrimary, surface);
              final cSecondary = _contrastRatio(colors.textSecondary, surface);
              final cTertiary = _contrastRatio(colors.textTertiary, surface);

              expect(
                cPrimary,
                greaterThan(cSecondary),
                reason: 'primary must be higher contrast than secondary on $surface',
              );
              expect(
                cSecondary,
                greaterThanOrEqualTo(cTertiary + 0.8),
                reason:
                    'secondary ($cSecondary) must stay visibly stronger than tertiary ($cTertiary) on $surface',
              );
              expect(
                cTertiary,
                greaterThanOrEqualTo(4.8),
                reason: 'tertiary ($cTertiary) must exceed WCAG AA on $surface',
              );
            }

            // Every status family text must meet AA over its soft fill on
            // both card and inset surfaces.
            for (final tone in StatusTone.values) {
              final family = colors.status(tone);
              for (final base in [colors.surface, colors.surface2]) {
                final softFill = Color.alphaBlend(family.soft, base);
                final ratio = _contrastRatio(family.text, softFill);
                expect(
                  ratio,
                  greaterThanOrEqualTo(4.5),
                  reason: '$tone text on soft fill over $base was $ratio',
                );
              }
            }
          },
        );
      }
    }

    test('preserves Tier 1 mobile surfaces (iOS grouped grey & OLED black)', () {
      expect(AppColors.light.background, const Color(0xfff2f2f5));
      expect(AppColors.light.surface, const Color(0xffffffff));
      expect(AppColors.light.prominent, const Color(0xff0b0b0c));

      expect(AppColors.dark.background, const Color(0xff000000));
      expect(AppColors.dark.surface, const Color(0xff1c1c1e));
      expect(AppColors.dark.prominent, const Color(0xfff5f5f7));
    });
  });

  group('D22 Tier 1 verify amber consolidation and decorative purple separation', () {
    for (final brightness in Brightness.values) {
      for (final opaque in [false, true]) {
        test(
          'verify token and status map directly to amber waiting ($brightness, opaque=$opaque)',
          () {
            final theme = buildAppTheme(brightness, opaque: opaque);
            final colors = theme.extension<AppColors>()!;
            expect(colors.verify, colors.waiting);
            expect(colors.status(StatusTone.verify), colors.waiting);
            expect(colors.verify.main, isNot(const Color(0xff7c3aed)));
            expect(colors.verify.main, isNot(const Color(0xffa78bfa)));
          },
        );
      }

      testWidgets('StatusTag(AppStatus.verify) renders amber mark and text ($brightness)', (
        tester,
      ) async {
        late AppColors palette;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Builder(
              builder: (context) {
                palette = AppColors.of(context);
                return const Scaffold(
                  body: StatusTag(AppStatus.verify, label: '结果未确认'),
                );
              },
            ),
          ),
        );
        final text = tester.widget<Text>(find.text('结果未确认'));
        expect(text.style?.color, palette.waiting.text);
        final dot = tester.widget<DecoratedBox>(
          find.descendant(
            of: find.byType(StatusMark),
            matching: find.byType(DecoratedBox),
          ),
        );
        expect((dot.decoration as BoxDecoration).color, palette.waiting.main);
      });

      testWidgets(
        'audio and video attachment icons keep decorative purple instead of verify amber ($brightness)',
        (tester) async {
          late Color audioColor;
          late Color videoColor;
          late AppColors palette;
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              home: Builder(
                builder: (context) {
                  palette = AppColors.of(context);
                  audioColor = attachmentAccentColor(
                    context,
                    AttachmentIconKind.audio,
                  );
                  videoColor = attachmentAccentColor(
                    context,
                    AttachmentIconKind.video,
                  );
                  return const SizedBox.shrink();
                },
              ),
            ),
          );
          final expectedPurple = brightness == Brightness.dark
              ? const Color(0xffa78bfa)
              : const Color(0xff7c3aed);
          expect(audioColor, expectedPurple);
          expect(videoColor, expectedPurple);
          expect(audioColor, isNot(palette.verify.main));
        },
      );
    }

    test('decorative purple callers no longer read colors.verify.main', () {
      for (final path in [
        'lib/conversations/composer_attachments.dart',
        'lib/conversations/subagents.dart',
      ]) {
        final content = File(path).readAsStringSync();
        expect(
          content,
          isNot(contains('.verify.main')),
          reason: '$path must use decorative purple token, not .verify.main',
        );
      }
    });

    test('disabled Effort heading avoids translucent alpha text', () {
      final content = File('lib/conversations/advanced_screen.dart')
          .readAsStringSync();
      expect(content, isNot(contains('.textPrimary.withValues(alpha:')));
    });
  });
}
