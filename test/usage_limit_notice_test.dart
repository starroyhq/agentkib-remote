import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/usage_limit_notice.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ui_harness.dart';

final _now = DateTime(2026, 11, 16, 12);
UsageLimit _limit(Map<String, Object?> fields) => UsageLimit.fromJson({
  'agent': 'claude-code',
  'resetsAt': null,
  'kind': null,
  'scope': null,
  'message': '',
  'continueAt': null,
  'manual': null,
  'autoContinues': 0,
  ...fields,
});

int _at(DateTime t) => t.millisecondsSinceEpoch;

void main() {
  test('formats the reset time by language', () {
    final today = _at(DateTime(2026, 11, 16, 15, 30));
    final later = _at(DateTime(2026, 11, 19, 15, 30));
    final year = _at(DateTime(2027, 1, 2, 3, 30));
    expect(usageLimitTime(const Locale('zh'), today, now: _now), '15:30');
    expect(
      usageLimitTime(const Locale('ja'), later, now: _now),
      '11月19日 15:30',
    );
    expect(
      usageLimitTime(const Locale('zh'), year, now: _now),
      '2027年1月2日 03:30',
    );
    expect(usageLimitTime(const Locale('en'), today, now: _now), '3:30 PM');
    expect(
      usageLimitTime(const Locale('en'), later, now: _now),
      'Nov 19, 3:30 PM',
    );
    expect(
      usageLimitTime(const Locale('en'), year, now: _now),
      'Jan 2, 2027, 3:30 AM',
    );
  });

  testWidgets('says nothing while the continue is on its way', (tester) async {
    await pumpComponent(
      tester,
      UsageLimitNotice(
        limit: _limit({'kind': 'weekly'}),
        onCancel: () {},
        now: _now,
      ),
    );
    expect(find.byKey(const ValueKey('usage-limit-notice')), findsNothing);
  });

  testWidgets('armed: shows the limit, the reset and the cancel button', (
    tester,
  ) async {
    var cancelled = 0;
    await pumpComponent(
      tester,
      UsageLimitNotice(
        limit: _limit({
          'kind': 'five-hour',
          'resetsAt': _at(DateTime(2026, 11, 16, 15, 30)),
          'continueAt': _at(DateTime(2026, 11, 16, 15, 31)),
        }),
        onCancel: () => cancelled++,
        now: _now,
      ),
      locale: const Locale('zh'),
    );
    expect(find.text('已达到 5 小时使用上限，15:30 重置，重置后自动继续。'), findsOneWidget);
    await tester.tap(find.text('不自动继续'));
    expect(cancelled, 1);
  });

  testWidgets('no button without permission to send', (tester) async {
    await pumpComponent(
      tester,
      UsageLimitNotice(
        limit: _limit({'kind': 'weekly', 'continueAt': _at(_now)}),
        onCancel: null,
        now: _now,
      ),
    );
    expect(find.text("Don't continue automatically"), findsNothing);
    expect(
      find.text(
        "You've hit your weekly limit · continues automatically after the reset.",
      ),
      findsOneWidget,
    );
  });

  testWidgets('off with a future reset offers to arm the continue', (
    tester,
  ) async {
    var armed = 0;
    await pumpComponent(
      tester,
      UsageLimitNotice(
        limit: _limit({
          'kind': 'five-hour',
          'manual': 'off',
          'resetsAt': _at(DateTime(2026, 11, 16, 15, 30)),
        }),
        onCancel: () {},
        onArm: () => armed++,
        now: _now,
      ),
      locale: const Locale('zh'),
    );
    expect(find.text('已达到 5 小时使用上限，15:30 重置。重置后发送消息即可继续。'), findsOneWidget);
    await tester.tap(find.text('重置后自动继续'));
    expect(armed, 1);
    expect(find.text('不自动继续'), findsNothing);
  });

  test('arm label follows the reasons and the reset', () {
    final s = lookupAppLocalizations(const Locale('en'));
    final future = _at(DateTime(2026, 11, 16, 15, 30));
    String? arm(Map<String, Object?> f) =>
        usageLimitNotice(s, const Locale('en'), _limit(f), now: _now)?.arm;
    for (final m in [
      'off',
      'cancelled',
      'reset-too-far',
      'repeated',
      'restarted',
    ]) {
      expect(
        arm({'manual': m, 'resetsAt': future}),
        'Continue automatically after the reset',
      );
      expect(arm({'manual': m}), isNull);
      expect(
        arm({'manual': m, 'resetsAt': _at(DateTime(2026, 11, 16, 9))}),
        isNull,
      );
    }
    expect(arm({'manual': 'reset-unknown', 'resetsAt': future}), isNull);
    expect(arm({'continueAt': future, 'resetsAt': future}), isNull);
  });

  testWidgets('manual reasons, quota and a passed reset', (tester) async {
    Future<void> show(
      Map<String, Object?> fields,
      String text, {
      Locale locale = const Locale('en'),
    }) async {
      await pumpComponent(
        tester,
        UsageLimitNotice(limit: _limit(fields), onCancel: () {}, now: _now),
        locale: locale,
      );
      expect(find.text(text), findsOneWidget);
      expect(find.byKey(const ValueKey('usage-limit-cancel')), findsNothing);
    }

    await show({
      'manual': 'reset-unknown',
    }, "You've hit your usage limit. Try again later.");
    await show({
      'kind': 'quota',
      'manual': 'reset-unknown',
    }, 'Request quota exhausted.');
    await show(
      {'kind': 'quota', 'manual': 'reset-unknown'},
      '当前请求的额度已用尽。',
      locale: const Locale('zh'),
    );
    await show(
      {'kind': 'model', 'scope': 'Opus', 'manual': 'repeated'},
      "You've hit your Opus limit. Stopped continuing automatically after repeated limit hits.",
    );
    await show({
      'manual': 'stale',
    }, 'Your usage limit has reset. Send a message to continue.');
    await show({
      'manual': 'cancelled',
      'resetsAt': _at(DateTime(2026, 11, 16, 9)),
    }, 'Your usage limit has reset. Send a message to continue.');
    // A reset in the past with `repeated` still says why it stopped.
    await show(
      {'manual': 'repeated', 'resetsAt': _at(DateTime(2026, 11, 16, 9))},
      "You've hit your usage limit. Stopped continuing automatically after repeated limit hits.",
    );
    await show(
      {
        'manual': 'reset-too-far',
        'resetsAt': _at(DateTime(2026, 11, 20, 9, 5)),
      },
      "You've hit your usage limit · resets Nov 20, 9:05 AM. Send a message after the reset to continue.",
    );
  });
}
