import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

JsonMap _live(Object? usageLimit) => {
  'sessionId': 's1',
  'status': 'idle',
  'revision': 1,
  'usageLimit': ?usageLimit,
};

void main() {
  test('reads a usage limit', () {
    final limit = LiveState.fromJson(
      _live({
        'agent': 'claude-code',
        'resetsAt': 1800000000000,
        'kind': 'five-hour',
        'scope': null,
        'message': 'limit',
        'continueAt': 1800000060000,
        'manual': null,
        'autoContinues': 2,
      }),
    ).usageLimit!;
    expect(limit.agent, 'claude-code');
    expect(limit.resetsAt, 1800000000000);
    expect(limit.kind, 'five-hour');
    expect(limit.scope, isNull);
    expect(limit.message, 'limit');
    expect(limit.continueAt, 1800000060000);
    expect(limit.manual, isNull);
    expect(limit.autoContinues, 2);
  });

  test('reads the off setting as a manual reason', () {
    final limit = LiveState.fromJson(
      _live({'kind': 'weekly', 'manual': 'off', 'resetsAt': 1800000000000}),
    ).usageLimit!;
    expect(limit.manual, 'off');
  });

  test('is absent from older computers and tolerates unknown values', () {
    expect(LiveState.fromJson(_live(null)).usageLimit, isNull);
    expect(
      LiveState.fromJson({..._live(null), 'usageLimit': null}).usageLimit,
      isNull,
    );
    final limit = LiveState.fromJson(
      _live({'kind': 'daily', 'manual': 'newer-reason', 'resetsAt': null}),
    ).usageLimit!;
    expect(limit.kind, isNull);
    expect(limit.manual, isNull);
    expect(limit.resetsAt, isNull);
    expect(limit.continueAt, isNull);
    expect(limit.autoContinues, 0);
    expect(limit.message, '');
  });
}
