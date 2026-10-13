import 'package:agentkib_remote/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

Future<String> _format(
  WidgetTester tester,
  Locale locale,
  Object? value,
  DateTime now,
) async {
  late String text;
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      supportedLocales: [locale],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Builder(
        builder: (context) {
          text = displayTime(context, value, now: now);
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  return text;
}

void main() {
  final now = DateTime(2026, 10, 13, 18, 0);
  for (final entry in {
    const Locale('en'): ('Today', 'Yesterday'),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'): (
      '今天',
      '昨天',
    ),
    const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'): (
      '今天',
      '昨天',
    ),
    const Locale('ja'): ('今日', '昨日'),
  }.entries) {
    testWidgets('time is relative for two days then a date in ${entry.key}', (
      tester,
    ) async {
      final (today, yesterday) = entry.value;
      expect(
        await _format(
          tester,
          entry.key,
          DateTime(2026, 10, 13, 16).toIso8601String(),
          now,
        ),
        startsWith(today),
      );
      expect(
        await _format(
          tester,
          entry.key,
          DateTime(2026, 10, 12, 8, 30).millisecondsSinceEpoch,
          now,
        ),
        startsWith(yesterday),
      );
      final sameYear = await _format(
        tester,
        entry.key,
        DateTime(2026, 3, 2, 9).toIso8601String(),
        now,
      );
      expect(sameYear, isNot(contains('2026')));
      expect(sameYear, contains('2'));
      expect(
        await _format(
          tester,
          entry.key,
          DateTime(2025, 12, 31, 23).toIso8601String(),
          now,
        ),
        contains('2025'),
      );
    });
  }

  testWidgets('an unreadable time is a dash, never raw wire data', (
    tester,
  ) async {
    for (final value in [null, '', 'not-a-time']) {
      expect(await _format(tester, const Locale('en'), value, now), '—');
    }
  });
}
