import 'package:agentkib_remote/conversations/conversation_screen.dart'
    show SafeMarkdown;
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _wide = '''
| Component | State | Owner | Updated | Next step |
| --- | --- | --- | --- | --- |
| SessionStatusSlot | waiting | phone | 2026-11-30 | verify the narrow layout |
''';

const _code = '''
```
final value = SessionStatusSlot(placement: SessionStatusPlacement.composerDock, tone: SessionStatusTone.amber);
```
''';

const _short = '''
| A | B |
| --- | --- |
| 1 | 2 |

```
ok
```
''';

Future<void> _pump(WidgetTester tester, String text, Brightness brightness) =>
    tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(child: SizedBox(width: 320, child: SafeMarkdown(text))),
        ),
      ),
    );

List<HorizontalOverflowHintState> _hints(WidgetTester tester) => tester
    .stateList<HorizontalOverflowHintState>(find.byType(HorizontalOverflowHint))
    .toList();

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('a wide table and a long code line mark that more lies to '
        'the right, until scrolled there ($brightness)', (tester) async {
      await _pump(tester, '$_wide\n$_code', brightness);
      await tester.pumpAndSettle();
      final hints = _hints(tester);
      expect(hints, hasLength(2));
      expect(hints.map((hint) => hint.more), [true, true]);

      // A swipe that starts on the cell text scrolls the table on iOS.
      await tester.drag(
        find.textContaining('SessionStatusSlot').first,
        const Offset(-2000, 0),
      );
      await tester.pumpAndSettle();
      expect(_hints(tester).map((hint) => hint.more), [false, true]);
      // The fade is paint only: the text is still selectable.
      expect(
        find.descendant(
          of: find.byType(HorizontalOverflowHint).last,
          matching: find.byType(SelectableText),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets('content that fits has no fade', (tester) async {
    await _pump(tester, _short, Brightness.light);
    await tester.pumpAndSettle();
    expect(_hints(tester).map((hint) => hint.more), [false, false]);
  });
}
