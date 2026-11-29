import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

JsonMap envelope(
  JsonMap frame,
  String sessionId,
  int seq, {
  String subscription = 'fixture-subscription',
}) => {
  'protocolVersion': 2,
  'subscriptionId': subscription,
  'sessionId': frame['sessionId'] ?? sessionId,
  'runtimeBootId': 'fixture-runtime',
  'epoch': 'fixture-epoch',
  'seq': seq,
  'cursor': 'fixture-epoch:$seq',
  ...frame,
};

void main() {
  final fixture = jsonObject(
    jsonDecode(
      File('fixtures/conversation-block-replay.json').readAsStringSync(),
    ),
  );
  for (final rawCase in fixture['cases'] as List) {
    final scenario = jsonObject(rawCase);
    test('replays the shared conversation fixture: ${scenario['name']}', () {
      expect(fixture['version'], 1);
      var sessionId = scenario['sessionId'] as String;
      var state = ConversationState(sessionId: sessionId);
      final history = ConversationHistory();
      final frames = <JsonMap>[];
      final checkpoints = <ConversationState>[];
      final readGenerations = <int?>[];

      void apply(JsonMap frame) {
        final old = state;
        final event = SessionStreamEvent.fromJson(frame);
        state = reduceSessionEvent(state, event);
        expect(state.resyncRequired, isNull);
        if (identical(old, state)) return;
        if (history.applyStream(
          ConversationUpdate(
            state: state,
            event: HostEvent(type: 'session-event', data: frame),
          ),
        )) {
          readGenerations.add(history.generation);
        }
      }

      for (final rawStep in scenario['steps'] as List) {
        final step = jsonObject(rawStep);
        switch (step['kind']) {
          case 'frame':
            final frame = envelope(
              jsonObject(step['frame']),
              sessionId,
              frames.length,
            );
            apply(frame);
            if (frame['sessionId'] == sessionId) {
              frames.add(frame);
              checkpoints.add(state);
            }
          case 'history':
            final read = step['read'] as int?;
            final index = read == null
                ? readGenerations.indexWhere((generation) => generation != null)
                : read - 1;
            expect(index, isNonNegative);
            final generation = readGenerations[index]!;
            readGenerations[index] = null;
            final page = ConversationEventPage.fromJson(
              jsonObject(step['page']),
            );
            final accepted = history.mergePage(page, generation: generation);
            expect(accepted, generation == history.generation);
            if (accepted) state = state.rememberNativeBlocks(page.events);
          case 'resume':
            final after = step['after']! as int;
            state = after > 0
                ? checkpoints[after - 1]
                : ConversationState(sessionId: sessionId);
            for (final frame in frames.skip(after)) {
              apply({...frame, 'subscriptionId': 'fixture-reconnect'});
            }
          case 'select':
            sessionId = step['sessionId']! as String;
            state = ConversationState(sessionId: sessionId);
            history.clear();
            frames.clear();
            checkpoints.clear();
            readGenerations.clear();
          case 'check':
            final items = history.items;
            final expected = (step['items'] as List).map(jsonObject).toList();
            expect(
              items.map((item) => item.id),
              expected.map((row) => row['id']),
            );
            for (var i = 0; i < items.length; i++) {
              for (final field in expected[i].entries) {
                expect(
                  items[i].json[field.key],
                  field.value,
                  reason: field.key,
                );
              }
            }
            final identities = items.map((item) => item.blockIdentity).nonNulls;
            expect(identities.toSet().length, identities.length);
            final cursor = step['cursor'];
            if (cursor != null) expect(history.nextCursor, cursor);
          default:
            fail('Unexpected replay step');
        }
      }
    });
  }

  test('settled proofs survive eviction but are reset on a history change', () {
    const session = 'fixture-session';
    const identity = {
      'scope': 'synthetic_snapshot_001',
      'message': 'synthetic_response_001',
      'index': 0,
      'kind': 'text',
    };
    const preview = {
      'id': 'preview',
      'kind': 'agent-message',
      'ephemeral': true,
      'block_identity': identity,
    };
    final authority = {...preview, 'id': 'native', 'ephemeral': false};
    var state = ConversationState(sessionId: session);
    void snapshot(int seq, List<JsonMap> items, String generation) {
      state = reduceSessionEvent(
        state,
        SessionStreamEvent.fromJson(
          envelope(
            {
              'type': 'snapshot',
              'payload': {
                'live': {'sessionId': session, 'status': 'running'},
                'items': items,
                'historyCacheEpoch': generation,
              },
            },
            session,
            seq,
          ),
        ),
      );
    }

    snapshot(0, [authority], 'original');
    snapshot(1, [], 'original');
    snapshot(2, [preview], 'original');
    expect(state.items, isEmpty);
    expect(state.seq, 2);
    snapshot(3, [
      {
        ...preview,
        'block_identity': {...identity, 'scope': 'synthetic_snapshot_002'},
      },
    ], 'replacement');
    expect(state.items.single.id, 'preview');
    expect(state.settledBlocks, isEmpty);
  });
}
