import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';
import 'support.dart';

void main() {
  ConversationState baseline({List<ConversationItem> items = const []}) =>
      reduceSessionEvent(
        ConversationState(sessionId: 's1'),
        snapshot(0, items: items),
      );

  test('UTF-16 emoji offsets, matching overlap and replay are lossless', () {
    var state = baseline();
    state = reduceSessionEvent(
      state,
      envelope('text-delta', 1, {'offset': 0, 'text': 'A😀'}),
    );
    state = reduceSessionEvent(
      state,
      envelope('text-delta', 2, {'offset': 1, 'text': '😀B'}),
    );
    expect(state.streamText, 'A😀B');
    expect(state.streamText.length, 4);
    final replay = reduceSessionEvent(
      state,
      envelope('text-delta', 2, {'offset': 1, 'text': '😀B'}),
    );
    expect(identical(replay, state), isTrue);
    expect(state.live!.revision, 7);
    expect(state.seq, 2);
  });

  test('conflicting overlap never advances applied cursor', () {
    var state = baseline();
    state = reduceSessionEvent(
      state,
      envelope('text-delta', 1, {'offset': 0, 'text': 'abc'}),
    );
    final conflict = reduceSessionEvent(
      state,
      envelope('text-delta', 2, {'offset': 1, 'text': 'X'}),
    );
    expect(conflict.resyncRequired, 'text-offset-conflict');
    expect(conflict.streamText, 'abc');
    expect(conflict.cursor, state.cursor);
    expect(conflict.seq, 1);
  });

  test('sequence gap requires fresh baseline before any subsequent delta', () {
    final old = baseline();
    final gap = reduceSessionEvent(
      old,
      envelope('text-delta', 3, {'offset': 0, 'text': 'bad'}),
    );
    expect(gap.resyncRequired, 'sequence-gap');
    expect(gap.cursor, old.cursor);
    expect(
      identical(
        reduceSessionEvent(gap, envelope('state', 1, {'revision': 8})),
        gap,
      ),
      isTrue,
    );
    final recovered = reduceSessionEvent(gap, snapshot(4));
    expect(recovered.resyncRequired, isNull);
    expect(recovered.seq, 4);
  });

  test(
    'new epoch replaces projection and retired boot/epoch cannot roll back',
    () {
      var state = baseline(items: [item('old')]);
      state = reduceSessionEvent(
        state,
        snapshot(0, epoch: 'replacement', items: [item('new')]),
      );
      expect(state.items.single.id, 'new');
      final old = reduceSessionEvent(
        state,
        snapshot(100, items: [item('stale')]),
      );
      expect(identical(old, state), isTrue);
      expect(state.retiredEpochs, hasLength(1));
      final unrelated = reduceSessionEvent(
        state,
        envelope('state', 1, {'revision': 100}, session: 'other'),
      );
      expect(identical(unrelated, state), isTrue);
    },
  );

  test(
    'same-epoch older baseline ignored; current baseline can shorten text',
    () {
      var state = baseline(items: [item('a', content: 'long text')]);
      state = reduceSessionEvent(
        state,
        envelope('item-upsert', 1, item('a', content: 'edited text').json),
      );
      final stale = reduceSessionEvent(
        state,
        snapshot(0, items: [item('a', content: 'old')]),
      );
      expect(stale.items.single.content, 'edited text');
      state = reduceSessionEvent(
        state,
        snapshot(2, items: [item('a', content: 'short')]),
      );
      expect(state.items.single.content, 'short');
    },
  );

  test(
    'identity keeps equal text separate and item deltas retain metadata',
    () {
      var state = baseline(
        items: [
          item('a', content: 'same'),
          item('b', content: 'same'),
        ],
      );
      state = reduceSessionEvent(
        state,
        envelope('text-delta', 1, {
          'itemId': 'b',
          'turnId': 't2',
          'offset': 4,
          'text': '!',
          'ephemeral': true,
        }),
      );
      expect(state.items.map((v) => v.content), ['same', 'same!']);
      expect(state.items.last.ephemeral, isTrue);
      expect(state.items.last.turnId, 't2');
      expect(state.streamText, isEmpty);
    },
  );

  test('invalidation domains deduplicate; invalid envelope is rejected', () {
    var state = baseline();
    state = reduceSessionEvent(
      state,
      envelope('invalidate', 1, {
        'domains': ['history', 'queue', 'history'],
      }),
    );
    expect(state.invalidatedDomains, ['history', 'queue']);
    final next = reduceSessionEvent(
      state,
      envelope('invalidate', 2, {
        'domains': ['history', 2],
      }),
    );
    expect(next.resyncRequired, 'invalid-invalidation');
    expect(next.seq, 1);
    final bad = SessionStreamEvent.fromJson({
      ...snapshot(2).json,
      'protocolVersion': 3,
    });
    expect(
      reduceSessionEvent(state, bad).resyncRequired,
      'incompatible-protocol',
    );
  });

  test('wire models deep freeze nested collections and unknown fields', () {
    final original = <String, Object?>{
      'sessionId': 's1',
      'approvals': <Object?>[],
      'additive': {'flag': true},
    };
    final live = LiveState.fromJson(original);
    (original['approvals'] as List).add(<String, Object?>{});
    expect(live.approvals, isEmpty);
    expect(() => live.json['sessionId'] = 'other', throwsUnsupportedError);
    expect(
      () => (live.json['additive'] as Map)['flag'] = false,
      throwsUnsupportedError,
    );
    expect(
      sameJson(
        {
          'a': [1, null],
        },
        {
          'a': [1, null],
        },
      ),
      isTrue,
    );
  });

  test('message validation applies both UTF-16 and UTF-8 limits', () {
    expect(validMessage('a' * 16000), isTrue);
    expect(validMessage('a' * 16001), isFalse);
    expect(validMessage('中' * 5500), isFalse);
    expect(validMessage('😀' * 4096), isTrue);
    expect(validMessage('😀' * 4097), isFalse);
  });

  test('ordered merge recovers old page before bounded tail, keeps suffix', () {
    final result = mergeOrderedHistory(
      [item('b'), item('c'), item('live')],
      [item('a'), item('b', content: 'new'), item('c'), item('d')],
    );
    expect(result.map((v) => v.id), ['a', 'b', 'c', 'd', 'live']);
    expect(result[1].content, 'new');
    expect(
      mergeOrderedHistory(
        [item('c')],
        [item('a'), item('b')],
        older: true,
      ).map((v) => v.id),
      ['a', 'b', 'c'],
    );
    expect(
      mergeOrderedHistory(
        [item('a'), item('d')],
        [item('b'), item('c')],
        beforeItemIds: ['d'],
      ).map((v) => v.id),
      ['a', 'b', 'c', 'd'],
    );
  });

  test(
    'bounded snapshot deletes declared items/turns but retains older history',
    () {
      final history = ConversationHistory();
      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [
            item('old', turn: 'old-turn').json,
            item('remove', turn: 'removed-turn').json,
            item('stale', turn: 'active-turn').json,
          ],
          'warnings': [],
          'next_cursor': 'older',
        }),
      );
      final event = snapshot(
        0,
        items: [item('new', turn: 'active-turn')],
        payload: {
          'replaceItems': true,
          'preserveItemsOutsideCoverage': true,
          'authoritativeTurnIds': ['active-turn'],
          'removedTurnIds': ['removed-turn'],
        },
      );
      history.applyStream(
        ConversationUpdate(
          state: reduceSessionEvent(ConversationState(sessionId: 's1'), event),
          event: HostEvent(type: 'session-event', data: event.json),
        ),
      );
      expect(history.items.map((v) => v.id), ['old', 'new']);
      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [item('remove', turn: 'removed-turn').json],
          'warnings': [],
        }),
        older: true,
      );
      expect(history.items.map((v) => v.id), ['old', 'new']);
    },
  );

  test('live state and fallback text bursts retain history list identity', () {
    final history = ConversationHistory();
    var state = baseline(items: [item('reply', content: 'persisted')]);
    void apply(SessionStreamEvent event) {
      state = reduceSessionEvent(state, event);
      history.applyStream(
        ConversationUpdate(
          state: state,
          event: HostEvent(type: 'session-event', data: event.json),
        ),
      );
    }

    apply(snapshot(0, items: state.items));
    final items = history.items;
    for (var i = 1; i <= 40; i++) {
      apply(envelope('state', i, {'streamText': 'text $i'}));
      expect(identical(history.items, items), isTrue);
    }
    apply(envelope('text-delta', 41, {'offset': 7, 'text': ' more'}));
    expect(identical(history.items, items), isTrue);
    expect(state.streamText, 'text 40 more');
    final invalidation = envelope('invalidate', 42, {
      'domains': ['history'],
    });
    state = reduceSessionEvent(state, invalidation);
    expect(
      history.applyStream(
        ConversationUpdate(
          state: state,
          event: HostEvent(type: 'session-event', data: invalidation.json),
        ),
      ),
      isTrue,
    );
    expect(identical(history.items, items), isTrue);
    apply(
      envelope('text-delta', 43, {
        'itemId': 'new',
        'offset': 0,
        'text': 'new reply',
      }),
    );
    expect(identical(history.items, items), isFalse);
    expect(history.items.last.content, 'new reply');
  });

  test(
    'a delayed final-answer page cannot shorten a newer streamed message',
    () {
      final history = ConversationHistory();
      final live = item(
        'reply',
        turn: 'turn',
        content: 'Hello 😀',
        ephemeral: true,
      );
      final event = snapshot(0, items: [live]);
      history.applyStream(
        ConversationUpdate(
          state: reduceSessionEvent(ConversationState(sessionId: 's1'), event),
          event: HostEvent(type: 'session-event', data: event.json),
        ),
      );
      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [
            item(
              'reply',
              turn: 'turn',
              content: 'Hello',
              phase: 'final_answer',
            ).json,
          ],
        }),
      );
      expect(history.items.single.content, 'Hello 😀');
      expect(history.items.single.ephemeral, isTrue);
      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [
            item(
              'reply',
              turn: 'turn',
              content: 'Hello 😀 finished',
              phase: 'final_answer',
            ).json,
          ],
        }),
      );
      expect(history.items.single.content, 'Hello 😀 finished');
      expect(history.items.single.ephemeral, isFalse);
    },
  );

  test(
    'replaceItems removes old live overlay but keeps persisted pages and rollback',
    () {
      final history = ConversationHistory();
      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [item('persisted').json],
          'warnings': [],
        }),
      );
      var state = ConversationState(sessionId: 's1');
      void apply(SessionStreamEvent event) {
        state = reduceSessionEvent(state, event);
        history.applyStream(
          ConversationUpdate(
            state: state,
            event: HostEvent(type: 'session-event', data: event.json),
          ),
        );
      }

      apply(
        snapshot(
          0,
          items: [item('temporary', content: 'long text', ephemeral: true)],
        ),
      );
      apply(
        snapshot(
          1,
          items: [item('temporary', content: 'short', ephemeral: true)],
          payload: {'replaceItems': true},
        ),
      );
      expect(history.items.map((v) => v.id), ['persisted', 'temporary']);
      expect(history.items.last.content, 'short');
      apply(snapshot(2, payload: {'replaceItems': true}));
      expect(history.items.map((v) => v.id), ['persisted']);
    },
  );

  test('cache epoch clears tombstones and rejects old page request once', () {
    final history = ConversationHistory();
    final captured = history.generation;
    var state = ConversationState(sessionId: 's1');
    bool apply(SessionStreamEvent event) {
      state = reduceSessionEvent(state, event);
      return history.applyStream(
        ConversationUpdate(
          state: state,
          event: HostEvent(type: 'session-event', data: event.json),
        ),
      );
    }

    expect(
      apply(snapshot(0, payload: {'historyCacheEpoch': 'cache-1'})),
      isTrue,
    );
    final page = ConversationEventPage.fromJson({
      'events': [item('fresh').json],
      'warnings': [],
    });
    expect(history.mergePage(page, generation: captured), isFalse);
    expect(history.mergePage(page, generation: history.generation), isTrue);
    expect(
      apply(snapshot(1, payload: {'historyCacheEpoch': 'cache-1'})),
      isFalse,
    );
    expect(history.items.single.id, 'fresh');
    expect(
      apply(snapshot(2, payload: {'historyCacheEpoch': 'cache-2'})),
      isTrue,
    );
    expect(history.items, isEmpty);
  });

  test(
    'truncated native matching prefix keeps full history, mismatched edit wins',
    () {
      final full = item('id', turn: 'turn', content: 'complete text');
      var coverage = NativeHistoryCoverage(
        items: [item('id', turn: 'turn', content: 'complete', truncated: true)],
        authoritativeTurnIds: {'turn'},
        preserveOutsideCoverage: true,
      );
      expect(
        mergeNativeCoverage([full], coverage).single.content,
        'complete text',
      );
      coverage = NativeHistoryCoverage(
        items: [item('id', turn: 'turn', content: 'changed', truncated: true)],
        authoritativeTurnIds: {'turn'},
        preserveOutsideCoverage: true,
      );
      expect(mergeNativeCoverage([full], coverage).single.content, 'changed');
    },
  );

  test(
    'bounded final-answer alone does not retire other ephemeral turn rows',
    () {
      final result = mergeOrderedHistory(
        [item('tool', turn: 't', ephemeral: true, kind: 'tool-summary')],
        [item('final', turn: 't', phase: 'final_answer')],
        preserveOutsideCoverage: true,
      );
      expect(result.map((v) => v.id), ['tool', 'final']);
      final finished = mergeOrderedHistory(result, [
        item('user', turn: 't', kind: 'user-message'),
        item('final', turn: 't', phase: 'final_answer'),
      ], preserveOutsideCoverage: true);
      expect(finished.map((v) => v.id), ['user', 'final']);
    },
  );

  for (final first in ['live', 'history']) {
    test(
      'keeps native tool order and completed state when $first arrives first',
      () {
        final history = ConversationHistory();
        var state = ConversationState(sessionId: 's1');
        bool apply(SessionStreamEvent event) {
          state = reduceSessionEvent(state, event);
          return history.applyStream(
            ConversationUpdate(
              state: state,
              event: HostEvent(type: 'session-event', data: event.json),
            ),
          );
        }

        final nativeTool = ConversationItem.fromJson({
          'id': 'native-tool',
          'kind': 'tool-summary',
          'turn_id': 'prompt-id',
          'content': 'ls -la',
          'tool_name': 'Bash',
          'tool_status': 'completed',
          'attachment_count': 0,
          'truncated': false,
        });
        final nextTool = ConversationItem.fromJson({
          ...nativeTool.json,
          'id': 'next-tool',
          'content': 'git status',
        });
        final preview = ConversationItem.fromJson({
          ...nativeTool.json,
          'id': '${claudeFollowerToolPrefix}native-tool',
          'turn_id': 'bridge-id',
          'tool_status': 'running',
          'ephemeral': true,
        });
        final liveOnlyPreview = ConversationItem.fromJson({
          ...preview.json,
          'id': '${claudeFollowerToolPrefix}live-only',
        });
        final page = ConversationEventPage.fromJson({
          'events': [nativeTool.json, nextTool.json],
          'warnings': [],
        });

        apply(snapshot(0, items: const []));
        if (first == 'history') {
          history.mergePage(page);
          apply(envelope('item-upsert', 1, preview.json));
        } else {
          apply(envelope('item-upsert', 1, preview.json));
          expect(history.items.map((v) => v.id), ['native-tool']);
          expect(history.items.single.ephemeral, isTrue);
          expect(
            sessionStreamItemWireId(state.items.single),
            '${claudeFollowerToolPrefix}native-tool',
          );
          history.mergePage(page);
        }

        expect(history.items.map((v) => v.id), ['native-tool', 'next-tool']);
        expect(history.items.first.ephemeral, isFalse);
        expect(history.items.first.toolStatus, 'completed');

        // A live-only preview arrives, then snapshot retires both preview wire IDs.
        apply(envelope('item-upsert', 2, liveOnlyPreview.json));
        expect(history.items.map((v) => v.id), [
          'native-tool',
          'next-tool',
          'live-only',
        ]);

        apply(
          snapshot(
            3,
            items: const [],
            payload: {
              'replaceItems': true,
              'preserveItemsOutsideCoverage': true,
              'removedItemIds': [
                '${claudeFollowerToolPrefix}live-only',
                '${claudeFollowerToolPrefix}native-tool',
              ],
            },
          ),
        );
        expect(history.items.map((v) => v.id), ['native-tool', 'next-tool']);
        expect(history.items.first.toolStatus, 'completed');
      },
    );
  }

  test(
    'full snapshot replaces previews by original wire ID without dropping completed HTTP tools',
    () {
      final history = ConversationHistory();
      var state = ConversationState(sessionId: 's1');
      void apply(SessionStreamEvent event) {
        state = reduceSessionEvent(state, event);
        history.applyStream(
          ConversationUpdate(
            state: state,
            event: HostEvent(type: 'session-event', data: event.json),
          ),
        );
      }

      final completedTool = ConversationItem.fromJson({
        'id': 'toolu_http',
        'kind': 'tool-summary',
        'turn_id': 'native-turn',
        'content': 'README.md',
        'tool_name': 'Read',
        'tool_status': 'completed',
        'attachment_count': 0,
        'truncated': false,
      });
      final preview = ConversationItem.fromJson({
        ...completedTool.json,
        'id': '${claudeFollowerToolPrefix}toolu_http',
        'turn_id': 'bridge-turn',
        'tool_status': 'running',
        'ephemeral': true,
      });

      apply(snapshot(0, items: const []));
      apply(envelope('item-upsert', 1, preview.json));
      expect(history.items.single.id, 'toolu_http');
      expect(history.items.single.ephemeral, isTrue);

      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [completedTool.json],
          'warnings': [],
        }),
      );
      expect(history.items.single.ephemeral, isFalse);
      expect(history.items.single.toolStatus, 'completed');

      apply(
        snapshot(
          2,
          items: [preview],
          payload: {
            'authoritativeTurnIds': <String>[],
            'replaceItems': true,
            'preserveItemsOutsideCoverage': false,
          },
        ),
      );
      expect(history.items.map((v) => v.id), ['toolu_http']);
      expect(history.items.single.ephemeral, isFalse);
      expect(history.items.single.toolStatus, 'completed');
    },
  );

  test(
    'removedEphemeralItemIds retires only ephemeral previews and preserves native history with same ID',
    () {
      final history = ConversationHistory();
      var state = ConversationState(sessionId: 's1');
      void apply(SessionStreamEvent event) {
        state = reduceSessionEvent(state, event);
        history.applyStream(
          ConversationUpdate(
            state: state,
            event: HostEvent(type: 'session-event', data: event.json),
          ),
        );
      }

      final persistedTool = ConversationItem.fromJson({
        'id': 'toolu_same',
        'kind': 'tool-summary',
        'turn_id': 'native-turn',
        'content': 'echo hi',
        'tool_name': 'Bash',
        'tool_status': 'completed',
        'attachment_count': 0,
        'truncated': false,
      });
      final previewOnly = ConversationItem.fromJson({
        'id': 'toolu_ephemeral',
        'kind': 'tool-summary',
        'turn_id': 'bridge-turn',
        'content': 'echo temp',
        'tool_name': 'Bash',
        'tool_status': 'running',
        'ephemeral': true,
        'attachment_count': 0,
        'truncated': false,
      });

      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [persistedTool.json],
          'warnings': [],
        }),
      );
      apply(snapshot(0, items: [previewOnly]));
      expect(history.items.map((v) => v.id), ['toolu_same', 'toolu_ephemeral']);

      apply(
        snapshot(
          1,
          items: const [],
          payload: {
            'removedEphemeralItemIds': ['toolu_same', 'toolu_ephemeral'],
            'preserveItemsOutsideCoverage': true,
          },
        ),
      );
      expect(history.items.map((v) => v.id), ['toolu_same']);
      expect(history.items.single.ephemeral, isFalse);
    },
  );

  test(
    'transcriptTurnId aligns streaming prefix, keeps unpersisted suffix and other turns, and clears on null',
    () {
      final initial = LiveState.fromJson({
        'sessionId': 's1',
        'status': 'running',
        'revision': 1,
        'turnId': 'bridge-turn-1',
        'transcriptTurnId': 'native-turn-2',
        'sendEnabled': false,
        'streamText': 'Checking repo.Running tests.Finalizing',
      });
      expect(initial.transcriptTurnId, 'native-turn-2');
      expect(initial.turnId, 'bridge-turn-1');

      final cleared = initial.merge({'transcriptTurnId': null});
      expect(cleared.transcriptTurnId, isNull);
      expect(cleared.turnId, 'bridge-turn-1');

      final persistedOtherTurn = item(
        'm0',
        turn: 'native-turn-1',
        content: 'Checking repo.Running tests.Finalizing',
      );
      final persisted1 = item(
        'm1',
        turn: 'native-turn-2',
        content: 'Checking repo.',
      );
      final persisted2 = item(
        'm2',
        turn: 'native-turn-2',
        content: 'Running tests.',
      );
      final cliOutput = ConversationItem.fromJson({
        ...item('m-cli', turn: 'native-turn-2', content: 'Finalizing').json,
        'cli_output': true,
      });

      // Same text in an earlier turn is not stripped for native-turn-2.
      expect(
        terminalStreamRemainder(
          'Checking repo.Running tests.Finalizing',
          [persistedOtherTurn],
          'native-turn-2',
        ),
        'Checking repo.Running tests.Finalizing',
      );
      // Only contiguous persisted prefix in native-turn-2 is stripped; cli_output ignored.
      expect(
        terminalStreamRemainder(
          'Checking repo.Running tests.Finalizing',
          [persistedOtherTurn, persisted1, persisted2, cliOutput],
          'native-turn-2',
        ),
        'Finalizing',
      );
      // Persisted reply already ahead of streamText yields empty remainder.
      expect(
        terminalStreamRemainder(
          'Checking',
          [persisted1],
          'native-turn-2',
        ),
        '',
      );
    },
  );
}
