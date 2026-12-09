import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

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

  group('stop-pauses-queue shared fixture and codex-managed dispatch', () {
    final samples = jsonObject(
      jsonDecode(
        File('fixtures/queue-pause-on-person-stop.json').readAsStringSync(),
      ),
    );

    test(
      'decodes stop-pauses-queue capability and queue pause reasons across all fixture scenarios',
      () {
        final sessionCaps = jsonObject(
          AgentKibRemoteContract.remoteCapabilities['session'],
        );
        expect(sessionCaps['stopPausesQueue'], 'stop-pauses-queue');

        final running = SessionCapabilities.fromJson(
          jsonObject(samples['runningHostQueue']),
        );
        expect(running.stopPausesQueue, isTrue);
        expect(running.allows('stop'), isTrue);
        expect(running.allows('queue-pause'), isTrue);
        expect(running.allows('queue-resume'), isFalse);

        final stopped = jsonObject(samples['stoppedHostQueue']);
        final stoppedCaps = SessionCapabilities.fromJson(
          jsonObject(stopped['capabilities']),
        );
        final stoppedQueue = SessionQueue.fromJson(
          jsonObject(stopped['queue']),
        );
        expect(stoppedCaps.executionMode, 'codex-managed');
        expect(stoppedCaps.status, 'idle');
        expect(stoppedCaps.stopPausesQueue, isTrue);
        expect(stoppedCaps.allows('queue-resume'), isTrue);
        expect(stoppedQueue.paused, isTrue);
        expect(stoppedQueue.requiresResume, isTrue);
        expect(stoppedQueue.reason, 'cancelled');

        final unconfirmed = jsonObject(samples['unconfirmedHostQueue']);
        final unconfirmedCaps = SessionCapabilities.fromJson(
          jsonObject(unconfirmed['capabilities']),
        );
        final unconfirmedQueue = SessionQueue.fromJson(
          jsonObject(unconfirmed['queue']),
        );
        expect(unconfirmedCaps.stopPausesQueue, isTrue);
        expect(unconfirmedCaps.allows('queue-resume'), isFalse);
        expect(
          unconfirmedCaps.features['queue-resume']?.reason,
          'control-outcome-unconfirmed',
        );
        expect(unconfirmedQueue.paused, isTrue);
        expect(unconfirmedQueue.requiresResume, isTrue);
        expect(unconfirmedQueue.reason, 'control-outcome-unconfirmed');

        final olderHost = SessionCapabilities.fromJson(
          jsonObject(samples['olderHost']),
        );
        expect(olderHost.stopPausesQueue, isFalse);
        expect(olderHost.allows('queue-pause'), isTrue);

        final unsupported = SessionCapabilities.fromJson(
          jsonObject(samples['unsupportedMode']),
        );
        expect(unsupported.executionMode, 'codex-follower');
        expect(unsupported.stopPausesQueue, isFalse);
        expect(unsupported.allows('queue-resume'), isFalse);

        final leased = LiveState.fromJson({
          'sessionId': 's-1',
          'status': 'idle',
          'revision': 2,
          'state': {
            'lease': {'reason': 'takeover-unconfirmed'},
          },
        });
        expect(leased.leaseReason, 'takeover-unconfirmed');
      },
    );

    test(
      'codex-managed dispatches queue-resume via managed/action while native codex stays blocked',
      () async {
        final managed = Harness(
          live: {
            ...fixture('live'),
            'executionMode': 'codex-managed',
            'status': 'idle',
          },
        );
        addTearDown(managed.client.close);
        final managedCtx = await managed.ready();
        await managed.client.sessionAction(
          'queue-resume',
          managedCtx,
          agent: 'codex',
        );
        expect(endpoint(managed.requests.last), 'managed/action');
        expect(requestBody(managed.requests.last)['agent'], 'codex');
        expect(requestBody(managed.requests.last)['operation'], 'queue-resume');

        final native = Harness(
          live: {
            ...fixture('live'),
            'executionMode': 'codex-follower',
            'status': 'idle',
          },
        );
        addTearDown(native.client.close);
        final nativeCtx = await native.ready();
        await expectLater(
          native.client.sessionAction('queue-resume', nativeCtx, agent: 'codex'),
          throwsA(apiError('operation_unavailable', outcome: 'not-dispatched')),
        );
      },
    );
  });
}
