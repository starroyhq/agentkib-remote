import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

void main() {
  group('SessionSchedule & resolveSessionSchedule', () {
    test('decodes schedule on LiveState including requiresReconcile', () {
      final live = LiveState.fromJson({
        'sessionId': 's-1',
        'status': 'idle',
        'revision': 9,
        'executionMode': 'claude-managed',
        'sendEnabled': true,
        'schedule': {
          'paused': true,
          'reason': 'previous-turn-unconfirmed',
          'revision': 4,
          'requiresReconcile': true,
        },
      });
      final schedule = live.schedule;
      expect(schedule, isNotNull);
      expect(schedule!.paused, isTrue);
      expect(schedule.reason, 'previous-turn-unconfirmed');
      expect(schedule.revision, 4);
      expect(schedule.requiresReconcile, isTrue);
    });

    test('decodes schedule on SessionCapabilities and older hosts omit it', () {
      final caps = SessionCapabilities.fromJson({
        'sessionId': 's-1',
        'executionMode': 'claude-managed',
        'status': 'idle',
        'features': {
          'queue-resume': {'available': true},
          'reconcile': {'available': false},
        },
        'schedule': {
          'paused': true,
          'reason': 'manual-pause',
          'revision': 2,
        },
      });
      expect(caps.schedule?.paused, isTrue);
      expect(caps.schedule?.requiresReconcile, isFalse);
      expect(caps.schedule?.revision, 2);

      final legacy = LiveState.fromJson({
        'sessionId': 's-1',
        'status': 'idle',
        'revision': 1,
      });
      expect(legacy.schedule, isNull);
    });

    test('resolveSessionSchedule prefers newer revision and respects explicit null clear', () {
      final olderLive = LiveState.fromJson({
        'sessionId': 's-1',
        'status': 'idle',
        'revision': 5,
        'schedule': {
          'paused': true,
          'reason': 'unconfirmed',
          'revision': 2,
          'requiresReconcile': true,
        },
      });
      final newerCaps = SessionCapabilities.fromJson({
        'sessionId': 's-1',
        'executionMode': 'claude-managed',
        'status': 'idle',
        'schedule': {
          'paused': true,
          'reason': 'user-pause',
          'revision': 3,
        },
      });
      final picked = resolveSessionSchedule(olderLive, newerCaps);
      expect(picked?.revision, 3);
      expect(picked?.requiresReconcile, isFalse);

      // Stream state patch with schedule: null explicitly clears stale caps.
      final clearedLive = olderLive.merge({'schedule': null, 'revision': 6});
      expect(clearedLive.schedule, isNull);
      expect(resolveSessionSchedule(clearedLive, newerCaps), isNull);

      // Mismatched capability sessionId is ignored.
      final otherCaps = SessionCapabilities.fromJson({
        'sessionId': 's-other',
        'executionMode': 'claude-managed',
        'status': 'idle',
        'schedule': {'paused': true, 'revision': 99},
      });
      expect(
        resolveSessionSchedule(
          LiveState.fromJson({'sessionId': 's-1', 'status': 'idle', 'revision': 1}),
          otherCaps,
        ),
        isNull,
      );
    });
  });
}
