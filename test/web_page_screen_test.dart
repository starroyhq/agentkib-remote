import 'package:agentkib_remote/conversations/conversation_screen.dart'
    show SafeMarkdown;
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/ui/web_page_screen.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Taps the link labelled [label] in the rendered Markdown.
void _tapLink(WidgetTester tester, String label) {
  final roots = <InlineSpan>[
    for (final text in tester.widgetList<RichText>(find.byType(RichText)))
      text.text,
    for (final text in tester.widgetList<SelectableText>(
      find.byType(SelectableText),
    ))
      ?text.textSpan,
  ];
  for (final root in roots) {
    TapGestureRecognizer? link;
    root.visitChildren((span) {
      if (span is TextSpan &&
          span.text == label &&
          span.recognizer is TapGestureRecognizer) {
        link = span.recognizer! as TapGestureRecognizer;
        return false;
      }
      return true;
    });
    if (link case final link?) {
      link.onTap!();
      return;
    }
  }
  fail('No link "$label"');
}

void main() {
  test("addresses on the computer itself are told apart", () {
    for (final address in [
      'http://localhost:5173/',
      'http://LOCALHOST:3000',
      'http://app.localhost:8080',
      'http://127.0.0.1:8000/docs',
      'http://127.1.2.3',
      'http://0.0.0.0:3000',
      'http://[::1]:4000/',
    ]) {
      expect(
        WebPageScreen.onComputer(Uri.parse(address)),
        isTrue,
        reason: address,
      );
    }
    for (final address in [
      'https://example.com',
      // Addresses on the local network open from a phone on it.
      'http://192.168.1.10:5173/',
      'http://10.0.0.2:3000',
      'https://localhost.example.com',
    ]) {
      expect(
        WebPageScreen.onComputer(Uri.parse(address)),
        isFalse,
        reason: address,
      );
    }
  });

  testWidgets(
    "a link to the computer's own address says why it does not open",
    (tester) async {
      // Without full control of a connected computer there is no live
      // preview, so the link explains itself.
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: const Scaffold(
              body: SafeMarkdown(
                'Open [the dev server](http://localhost:5173/) to check it',
              ),
            ),
          ),
        ),
      );
      _tapLink(tester, 'the dev server');
      await tester.pump();
      expect(
        find.text(
          'This address is on the computer itself, so it does not open on '
          'the phone',
        ),
        findsOneWidget,
      );
      expect(find.byType(WebPageScreen), findsNothing);
      // Let the notice go away.
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
