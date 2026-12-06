import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> show(
    WidgetTester tester,
    String content, {
    String kind = 'user-message',
    double width = 360,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: width,
                child: MessageCard(
                  paneWidth: width,
                  item: ConversationItem.fromJson({
                    'id': 'message',
                    'kind': kind,
                    'content': content,
                  }),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('user Markdown keeps ten rendered rows visible by default', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String paragraphs(int count) =>
        List.generate(count, (i) => '**Line ${i + 1}**').join('\n\n');
    final more = find.text('Show more').hitTestable();

    await show(tester, paragraphs(10));
    expect(more, findsNothing);

    await show(tester, paragraphs(11));
    final lastLine = find.text('Line 11');
    expect(more, findsOneWidget);
    expect(lastLine.hitTestable(), findsNothing);
    expect(find.text('Line 10').hitTestable(), findsOneWidget);

    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(lastLine.hitTestable(), findsOneWidget);
    await tester.tap(find.text('Show less'));
    await tester.pumpAndSettle();
    expect(lastLine.hitTestable(), findsNothing);
  });

  testWidgets('soft wraps count while assistant messages stay expanded', (
    tester,
  ) async {
    final oneSourceLine = List.filled(28, 'wide word ').join();
    final more = find.text('Show more').hitTestable();
    await show(tester, oneSourceLine, width: 220);
    expect(more, findsOneWidget);
    await show(tester, oneSourceLine, width: 700);
    expect(more, findsNothing);
    await show(tester, oneSourceLine, kind: 'agent-message', width: 220);
    expect(more, findsNothing);
  });
}
