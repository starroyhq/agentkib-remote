import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/request_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('U68 shortened copy removes instructions and disabled-reason prose across 4 locales', () {
    final zh = lookupAppLocalizations(const Locale('zh'));
    final zhHant = lookupAppLocalizations(
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    );
    final ja = lookupAppLocalizations(const Locale('ja'));
    final en = lookupAppLocalizations(const Locale('en'));

    expect(zh.inboxOverflow(2), '还有 2 个在等你');
    expect(zhHant.inboxOverflow(2), '還有 2 個在等你');
    expect(ja.inboxOverflow(2), 'ほか 2 件が待機中');
    expect(en.inboxOverflow(1), '1 more waiting');
    expect(en.inboxOverflow(3), '3 more waiting');

    expect(zh.noFilterResults, '没有匹配的会话');
    expect(zhHant.noFilterResults, '沒有符合的對話');
    expect(ja.noFilterResults, '一致する会話はありません');
    expect(en.noFilterResults, 'No matching conversations');

    expect(zh.queueAttachments, '含附件');
    expect(zhHant.queueAttachments, '含附件');
    expect(ja.queueAttachments, '添付ファイルあり');
    expect(en.queueAttachments, 'With attachments');
  });

  testWidgets('U68 TerminalHandoverBar renders takeover action without explanatory prose', (
    tester,
  ) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: TerminalHandoverBar(onHandover: () => tapped++),
          ),
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey('card-terminal-handover-reason')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('card-terminal-handover')));
    expect(tapped, 1);
  });
}
