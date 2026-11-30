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
      final olderReadGenerations = <int, int>{};
      var generationReads = 0;

      void apply(JsonMap frame) {
        final old = state;
        final event = SessionStreamEvent.fromJson(frame);
        state = reduceSessionEvent(state, event);
        expect(state.resyncRequired, isNull);
        if (identical(old, state)) return;
        final generation = history.generation;
        if (history.applyStream(
          ConversationUpdate(
            state: state,
            event: HostEvent(type: 'session-event', data: frame),
          ),
        )) {
          readGenerations.add(history.generation);
          if (event.type == 'snapshot' && history.generation == generation) {
            generationReads++;
          }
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
            final older = step['older'] == true;
            final int generation;
            if (older) {
              generation = olderReadGenerations.remove(read)!;
            } else {
              final index = read == null
                  ? readGenerations.indexWhere(
                      (generation) => generation != null,
                    )
                  : read - 1;
              expect(index, isNonNegative);
              generation = readGenerations[index]!;
              readGenerations[index] = null;
            }
            final page = ConversationEventPage.fromJson(
              jsonObject(step['page']),
            );
            final current = generation == history.generation;
            final accepted = history.mergePage(
              page,
              older: older,
              generation: generation,
            );
            expect(accepted, current);
            if (accepted) {
              state = state.rememberNativeBlocks(
                page.events,
                latestScopes: history.provedHistoryScopes,
                blockSourceScope: history.provedBlockSourceScope,
              );
            }
          case 'page-read':
            expect(history.nextCursor, step['cursor']);
            olderReadGenerations[step['read']! as int] = history.generation;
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
            olderReadGenerations.clear();
            generationReads = 0;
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
            if (step['historyReads'] case final int expectedReads) {
              expect(generationReads, expectedReads);
            }
          default:
            fail('Unexpected replay step');
        }
      }
    });
  }

  test('a same-boot foreign cache token cannot retire newer HTTP history', () {
    const session = 'fixture-session';
    const currentSource = 'aaaaaaaaaaaaaaaaaaaaaa';
    const previousSource = 'bbbbbbbbbbbbbbbbbbbbbb';
    final history = ConversationHistory();
    var state = ConversationState(sessionId: session);
    bool snapshot(int seq, String cache, List<JsonMap> rows) {
      final frame = envelope(
        {
          'type': 'snapshot',
          if (rows.isNotEmpty) 'epoch': 'reconnected-transport',
          'payload': {
            'live': {'sessionId': session, 'status': 'running'},
            'historyCacheEpoch': cache,
            'items': rows,
            'replaceItems': true,
            if (rows.isNotEmpty) 'removedItemIds': ['reply'],
          },
        },
        session,
        seq,
      );
      state = reduceSessionEvent(state, SessionStreamEvent.fromJson(frame));
      return history.applyStream(
        ConversationUpdate(
          state: state,
          event: HostEvent(type: 'session-event', data: frame),
        ),
      );
    }

    expect(snapshot(0, 'current-cache', []), isTrue);
    final page = ConversationEventPage.fromJson({
      'block_source_scope': currentSource,
      'events': [
        {'id': 'reply', 'kind': 'agent-message', 'content': 'New'},
      ],
      'next_cursor': 'current-cursor',
    });
    expect(history.mergePage(page), isTrue);
    state = state.rememberNativeBlocks(
      page.events,
      blockSourceScope: history.provedBlockSourceScope,
    );
    final generation = history.generation;
    expect(
      snapshot(1, 'old-cache', [
        {
          'id': 'reply',
          'kind': 'agent-message',
          'content': 'Old',
          'block_identity': {
            'scope': previousSource,
            'message': previousSource,
            'index': 0,
            'kind': 'text',
          },
        },
      ]),
      isTrue,
    );
    expect(state.historyCacheEpoch, 'current-cache');
    expect(state.items, isEmpty);
    expect(history.historyCacheEpoch, 'current-cache');
    expect(history.generation, generation);
    expect(history.items.single.content, 'New');
    expect(history.nextCursor, 'current-cursor');
  });

  test(
    'empty coverage already delivered is retired by the first HTTP proof',
    () {
      const session = 'fixture-session';
      const currentSource = 'aaaaaaaaaaaaaaaaaaaaaa';
      const previousSource = 'bbbbbbbbbbbbbbbbbbbbbb';
      final history = ConversationHistory();
      var state = ConversationState(sessionId: session);
      void snapshot(int seq, String source) {
        final frame = envelope(
          {
            'type': 'snapshot',
            'payload': {
              'live': {'sessionId': session, 'status': 'running'},
              'blockSourceScope': source,
              'items': <JsonMap>[],
              'replaceItems': true,
              'authoritativeTurnIds': ['reply-turn'],
              if (source == previousSource) 'removedItemIds': ['reply'],
            },
          },
          session,
          seq,
        );
        state = reduceSessionEvent(state, SessionStreamEvent.fromJson(frame));
        history.applyStream(
          ConversationUpdate(
            state: state,
            event: HostEvent(type: 'session-event', data: frame),
          ),
        );
      }

      snapshot(0, previousSource);
      final page = ConversationEventPage.fromJson({
        'block_source_scope': currentSource,
        'events': [
          {
            'id': 'reply',
            'kind': 'agent-message',
            'turn_id': 'reply-turn',
            'content': 'New',
          },
        ],
      });
      expect(history.mergePage(page), isTrue);
      state = state.rememberNativeBlocks(
        page.events,
        blockSourceScope: history.provedBlockSourceScope,
      );
      expect(history.items.single.content, 'New');

      snapshot(1, currentSource);
      expect(history.items, isEmpty);
    },
  );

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

  test('a new runtime cannot mix a stamped snapshot with old history', () {
    const session = 'fixture-session';
    const original = 'aaaaaaaaaaaaaaaaaaaaaa';
    const replacement = 'bbbbbbbbbbbbbbbbbbbbbb';
    final history = ConversationHistory();
    var state = ConversationState(sessionId: session);
    JsonMap row(String id) => {
      'id': id,
      'kind': 'agent-message',
      'content': id,
    };
    bool snapshot(String boot, String source, String id, {String? epoch}) {
      final frame = envelope(
        {
          'type': 'snapshot',
          'runtimeBootId': boot,
          'epoch': ?epoch,
          'payload': {
            'live': {'sessionId': session, 'status': 'idle'},
            'blockSourceScope': source,
            'items': [row(id)],
          },
        },
        session,
        0,
      );
      state = reduceSessionEvent(state, SessionStreamEvent.fromJson(frame));
      return history.applyStream(
        ConversationUpdate(
          state: state,
          event: HostEvent(type: 'session-event', data: frame),
        ),
      );
    }

    expect(snapshot('old-runtime', original, 'old-stream'), isFalse);
    expect(
      history.mergePage(
        ConversationEventPage.fromJson({
          'block_source_scope': original,
          'events': [row('old-history')],
          'next_cursor': 'old-cursor',
        }),
      ),
      isTrue,
    );
    expect(history.items.map((item) => item.id), ['old-stream', 'old-history']);
    expect(snapshot('new-runtime', replacement, 'new-stream'), isTrue);
    expect(history.items.single.id, 'new-stream');
    expect(history.nextCursor, isNull);
    expect(snapshot('new-runtime', replacement, 'new-stream'), isFalse);
    expect(
      snapshot('old-runtime', original, 'late-old-stream', epoch: 'old-epoch'),
      isFalse,
    );
    expect(history.items.single.id, 'new-stream');
  });

  test(
    'latest proof withdraws an older scope without dropping same-scope previews',
    () {
      const session = 'fixture-session';
      const oldScope = 'synthetic_snapshot_001';
      const newScope = 'synthetic_snapshot_002';
      JsonMap row(String id, String scope, int index, {bool preview = false}) =>
          {
            'id': id,
            'kind': 'agent-message',
            'turn_id': 'fixture-turn',
            'content': id,
            'ephemeral': preview,
            'block_identity': {
              'scope': scope,
              'message': 'synthetic_response_001',
              'index': index,
              'kind': 'text',
            },
          };
      final oldPreview = row('old-preview', oldScope, 0, preview: true);
      final newPreview = row('new-preview', newScope, 1, preview: true);
      final oldNative = row('older-page-native', oldScope, 1);
      final oldConfirmed = row('old-covered-native', oldScope, 3);
      final newNative = row('current-native', newScope, 0);
      final history = ConversationHistory();
      var state = ConversationState(sessionId: session);

      void send(String type, int seq, JsonMap payload) {
        final frame = envelope(
          {'type': type, 'payload': payload},
          session,
          seq,
        );
        state = reduceSessionEvent(state, SessionStreamEvent.fromJson(frame));
        expect(state.seq, seq);
        expect(state.resyncRequired, isNull);
        history.applyStream(
          ConversationUpdate(
            state: state,
            event: HostEvent(type: 'session-event', data: frame),
          ),
        );
      }

      JsonMap snapshot(List<JsonMap> items) => {
        'live': {'sessionId': session, 'status': 'running'},
        'items': items,
      };
      ConversationEventPage page(JsonMap item) =>
          ConversationEventPage.fromJson({
            'events': [item],
          });
      Iterable<String> visible() => history.items.map((item) => item.id);

      send('snapshot', 0, snapshot([oldPreview, oldConfirmed, newPreview]));
      expect(visible(), ['old-preview', 'old-covered-native', 'new-preview']);

      final generation = history.generation;
      final stale = history.beginLatestPageRead();
      final current = history.beginLatestPageRead();
      expect(
        history.mergePage(
          page(newNative),
          generation: generation,
          latestRead: current,
        ),
        isTrue,
      );
      state = state.rememberNativeBlocks(
        page(newNative).events,
        latestScopes: history.provedHistoryScopes,
      );
      expect(visible(), ['current-native', 'new-preview']);
      expect(state.items.map((item) => item.id), ['new-preview']);

      expect(
        history.mergePage(
          page(oldNative),
          generation: generation,
          latestRead: stale,
        ),
        isFalse,
      );
      expect(
        history.mergePage(page(oldNative), older: true, generation: generation),
        isTrue,
      );
      expect(history.provedHistoryScopes, {'fixture-turn': newScope});
      expect(visible(), ['older-page-native', 'current-native', 'new-preview']);
      final reusedNative = row('current-native', oldScope, 0);
      expect(
        history.mergePage(
          page(reusedNative),
          older: true,
          generation: generation,
        ),
        isTrue,
      );
      expect(visible(), ['older-page-native', 'current-native', 'new-preview']);
      expect(history.items[1].blockIdentity!.scope, newScope);
      final otherTurnPreview = {
        ...row('next-turn-preview', oldScope, 2, preview: true),
        'turn_id': 'fixture-next-turn',
      };

      send('text-delta', 1, {
        'text': 'late content of the old preview',
        'offset': 8,
        'itemId': 'old-preview',
        'turnId': 'fixture-turn',
        'ephemeral': true,
        'block_identity': oldPreview['block_identity'],
      });
      send('item-upsert', 2, oldPreview);
      // A complete wire baseline can still arrive with evidence from the old
      // scope. It has no authority over the more recent HTTP window.
      send('snapshot', 3, snapshot([oldPreview, reusedNative, newPreview]));
      expect(state.items.map((item) => item.id), ['new-preview']);
      expect(visible(), ['older-page-native', 'current-native', 'new-preview']);
      expect(history.items[1].blockIdentity!.scope, newScope);
      send('item-upsert', 4, otherTurnPreview);
      expect(state.items.map((item) => item.id), [
        'new-preview',
        'next-turn-preview',
      ]);
      expect(visible(), [
        'older-page-native',
        'current-native',
        'new-preview',
        'next-turn-preview',
      ]);
      send('item-upsert', 5, {...newNative, 'content': 'Confirmed amendment'});
      expect(
        history.items
            .singleWhere((item) => item.id == 'current-native')
            .content,
        'Confirmed amendment',
      );

      history.clear();
      expect(
        history.mergePage(page(oldNative), generation: generation),
        isFalse,
      );
      expect(history.provedHistoryScopes, isEmpty);
    },
  );
}
