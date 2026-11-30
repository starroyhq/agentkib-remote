import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/usage_limit_notice.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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

  LiveState live(Map<String, Object?> fields, {String status = 'idle'}) =>
      LiveState.fromJson({
        'sessionId': 'session',
        'revision': 1,
        'status': status,
        'executionMode': 'claude-managed',
        ...fields,
      });
  Map<String, Object?> limit(Map<String, Object?> fields) =>
      _limit(fields).json;

  const locales = [
    (Locale('en'), 'Waiting for quota · ', 'Quota exhausted', 'Retrying'),
    (Locale('zh'), '等待额度 · ', '额度已用完', '重试中'),
    (
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      '等待額度 · ',
      '額度已用完',
      '重試中',
    ),
    (Locale('ja'), '利用枠の回復待ち · ', '利用枠切れ', '再試行中'),
  ];

  for (final (locale, waiting, exhausted, retrying) in locales) {
    test('short states beside the title in $locale', () {
      final s = lookupAppLocalizations(locale);
      String? status(LiveState value) =>
          sessionTurnStatus(s, locale, value, now: _now);
      final today = _at(DateTime(2026, 11, 16, 18, 30));
      final tomorrow = _at(DateTime(2026, 11, 17, 18, 30));
      final future = _at(DateTime(2026, 11, 16, 15));
      expect(
        status(
          live({
            'usageLimit': limit({'continueAt': today}),
          }),
        ),
        waiting + usageLimitTime(locale, today, now: _now),
      );
      // Across midnight the date is part of the time.
      final nextDay = status(
        live({
          'usageLimit': limit({'continueAt': tomorrow}),
        }),
      );
      expect(nextDay, waiting + usageLimitTime(locale, tomorrow, now: _now));
      expect(nextDay, contains('17'));
      for (final manual in [
        'off',
        'restarted',
        'repeated',
        'reset-too-far',
        'cancelled',
      ]) {
        expect(
          status(
            live({
              'usageLimit': limit({'resetsAt': future, 'manual': manual}),
            }),
          ),
          exhausted,
          reason: manual,
        );
      }
      expect(
        status(
          live({
            'usageLimit': limit({'kind': 'credits', 'manual': 'reset-unknown'}),
          }),
        ),
        exhausted,
      );
      expect(
        status(
          live({
            'apiRetry': {'attempt': 2, 'maxRetries': 10, 'status': 529},
          }, status: 'running'),
        ),
        retrying,
      );
    });
  }

  test('says nothing when the limit is over or nothing holds the session', () {
    final s = lookupAppLocalizations(const Locale('zh'));
    String? status(LiveState value) =>
        sessionTurnStatus(s, const Locale('zh'), value, now: _now);
    final passed = _at(DateTime(2026, 11, 16, 11));
    expect(status(live({})), isNull);
    // Neither armed nor stopped: AgentKib's continue is on its way.
    expect(
      status(
        live({
          'usageLimit': limit({'kind': 'weekly'}),
        }),
      ),
      isNull,
    );
    expect(
      status(
        live({
          'usageLimit': limit({'manual': 'stale'}),
        }),
      ),
      isNull,
    );
    expect(
      status(
        live({
          'usageLimit': limit({'resetsAt': passed, 'manual': 'off'}),
        }),
      ),
      isNull,
    );
    // Three limits in a row stay stopped after the reset.
    expect(
      status(
        live({
          'usageLimit': limit({'resetsAt': passed, 'manual': 'repeated'}),
        }),
      ),
      '额度已用完',
    );
    // A running turn is not limited; a retry only counts for managed turns.
    expect(
      status(
        live({
          'usageLimit': limit({'manual': 'off'}),
        }, status: 'running'),
      ),
      isNull,
    );
    expect(
      status(
        LiveState.fromJson({
          'sessionId': 'session',
          'revision': 1,
          'status': 'running',
          'executionMode': 'claude-follower',
          'apiRetry': {'attempt': 1},
        }),
      ),
      isNull,
    );
    expect(
      status(
        live({
          'apiRetry': {'attempt': 1},
        }),
      ),
      isNull,
    );
  });
}
