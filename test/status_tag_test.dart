import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ui_harness.dart';

Finder _tag(AppStatus status) =>
    find.byWidgetPredicate((w) => w is StatusTag && w.status == status);

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'every status shows its label in its own colours (${brightness.name})',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpComponent(
          tester,
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final s in AppStatus.values) StatusTag(s)],
          ),
          brightness: brightness,
        );
        final tokens = tokensFor(brightness);
        for (final status in AppStatus.values) {
          final colors = tokens.status(status.tone);
          final text = tester.widget<Text>(
            find.descendant(of: _tag(status), matching: find.byType(Text)),
          );
          expect(text.data, isNotEmpty, reason: status.name);
          expect(text.style?.color, colors.text, reason: status.name);
          final capsule = tester.widget<DecoratedBox>(
            find
                .descendant(
                  of: _tag(status),
                  matching: find.byType(DecoratedBox),
                )
                .first,
          );
          expect(
            (capsule.decoration as ShapeDecoration).color,
            colors.soft,
            reason: status.name,
          );
          // Colour is never the only signal: the label is read aloud too.
          expect(tester.getSemantics(_tag(status)).label, text.data);
        }
        semantics.dispose();
      },
    );
  }

  testWidgets('labels are translated in all four languages', (tester) async {
    final english = <AppStatus, String>{};
    for (final locale in appLocales) {
      await pumpComponent(
        tester,
        Column(children: [for (final s in AppStatus.values) StatusTag(s)]),
        locale: locale,
      );
      for (final status in AppStatus.values) {
        final label = tester
            .widget<Text>(
              find.descendant(of: _tag(status), matching: find.byType(Text)),
            )
            .data!;
        expect(label.trim(), isNotEmpty);
        expect(label, isNot(endsWith('.')));
        expect(label, isNot(endsWith('。')));
        if (locale.languageCode == 'en') {
          english[status] = label;
        } else {
          expect(label, isNot(english[status]), reason: '$locale $status');
        }
      }
    }
    // A label override replaces the default text.
    await pumpComponent(
      tester,
      const StatusTag(AppStatus.waiting, label: 'Awaiting approval'),
    );
    expect(find.text('Awaiting approval'), findsOneWidget);
  });

  testWidgets('running turns its ring and holds still when motion is reduced', (
    tester,
  ) async {
    await pumpComponent(tester, const StatusTag(AppStatus.running));
    expect(find.byType(StatusMarkRing), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
    expect(StatusMarkClock.isRunning, isTrue);
    final startStep = StatusMarkClock.phase.value;
    await tester.pump(StatusMarkClock.stepInterval);
    expect(
      StatusMarkClock.phase.value,
      (startStep + 1) % StatusMarkClock.stepsPerTurn,
    );

    await pumpComponent(
      tester,
      const StatusTag(AppStatus.running),
      disableAnimations: true,
    );
    expect(find.byType(StatusMarkRing), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
    expect(StatusMarkClock.isRunning, isFalse);

    await pumpComponent(tester, const StatusTag(AppStatus.completed));
    expect(find.byType(StatusMarkRing), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
    expect(StatusMarkClock.isRunning, isFalse);
  });

  test('statuses map to the documented colour families', () {
    expect(AppStatus.waiting.tone, StatusTone.waiting);
    expect(AppStatus.running.tone, StatusTone.running);
    expect(AppStatus.completed.tone, StatusTone.completed);
    expect(AppStatus.failed.tone, StatusTone.failed);
    expect(AppStatus.verify.tone, StatusTone.verify);
    expect(AppStatus.idle.tone, StatusTone.neutral);
    expect(AppStatus.offline.tone, StatusTone.neutral);
  });
}
