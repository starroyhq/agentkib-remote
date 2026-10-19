import 'package:agentkib_remote/conversations/composer_strings.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ui_harness.dart';

/// The empty states of flow 16.4 and the revoked computer of 16.5, as
/// (title, message) pairs.
List<(String, String)> _emptyStates(AppLocalizations s) => [
  (s.noSessionsTitle, s.noSessionsHint),
  (s.noTitleMatches, s.noTitleMatchesHint),
  (s.allClear, s.allClearHint),
  (s.cameraUnavailableTitle, s.cameraUnavailableHint),
  (s.revokedComputerTitle, s.revokedComputerPair),
];

void main() {
  for (final locale in appLocales) {
    final s = lookupAppLocalizations(locale);
    for (final (title, message) in _emptyStates(s)) {
      testWidgets('empty state "$title" fits 320 wide with 1.8x text', (
        tester,
      ) async {
        await pumpComponent(
          tester,
          SizedBox(
            height: 560,
            child: EmptyState(
              icon: Icons.chat_bubble_outline,
              title: title,
              message: message,
              action: LiquidGlassButton(
                icon: Icons.refresh,
                label: s.refresh,
                onPressed: () {},
              ),
            ),
          ),
          locale: locale,
          size: const Size(320, 640),
          textScale: 1.8,
        );
        expect(find.text(title), findsOneWidget);
        expect(find.text(message), findsOneWidget);
        expect(find.text(s.refresh), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('error banner keeps its action reachable ($locale)', (
      tester,
    ) async {
      for (final scale in [1.0, 1.8]) {
        await pumpComponent(
          tester,
          ErrorNotice(StateError('synthetic'), retry: () {}),
          locale: locale,
          size: const Size(320, 640),
          textScale: scale,
        );
        final message = find.text(s.errorText(StateError('synthetic')));
        final refresh = find.byKey(const ValueKey('error-refresh'));
        expect(message, findsOneWidget);
        expect(refresh, findsOneWidget);
        if (scale > 1.3) {
          // Large text puts the action below the message.
          expect(
            tester.getTopLeft(refresh).dy,
            greaterThanOrEqualTo(tester.getBottomLeft(message).dy),
          );
        } else {
          expect(
            tester.getTopLeft(refresh).dx,
            greaterThan(tester.getTopRight(message).dx),
          );
        }
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('read-only notice and changed computer fit ($locale)', (
      tester,
    ) async {
      await pumpComponent(
        tester,
        Column(
          children: [
            ComposerNotice(
              s.composerStatus(ComposerAvailability.readOnlyPermission),
            ),
            const SizedBox(height: 420, child: HostChangedState()),
          ],
        ),
        locale: locale,
        size: const Size(320, 900),
        textScale: 1.8,
      );
      expect(
        find.text(s.composerStatus(ComposerAvailability.readOnlyPermission)),
        findsOneWidget,
      );
      expect(find.text(s.hostChangedTitle), findsOneWidget);
      expect(find.text(s.hostChangedHint), findsOneWidget);
      expect(find.byKey(const ValueKey('host-changed-back')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
