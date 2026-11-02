import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

Map<String, Object?> child({String status = 'running'}) => {
  'id': 'opaque-child',
  'name': 'Synthetic reviewer',
  'agent': 'codex',
  'status': status,
  'readable': true,
};

void main() {
  test('Unicode child names use code points rather than UTF-16 units', () {
    final value = {...child(), 'name': '👩' * 160};
    expect(SubagentSummary.fromJson(value).name, '👩' * 160);
    expect(
      () => SubagentSummary.fromJson({...value, 'name': '👩' * 257}),
      throwsFormatException,
    );
  });

  test('invalid child rendering fields fail at the read boundary', () {
    for (final invalid in <Map<String, Object?>>[
      {'content': 7},
      {'tool_status': <Object?>[]},
      {'duration_ms': 'fast'},
      {'attachment_count': 'many'},
      {
        'tool': {'kind': 1},
      },
      {
        'tool': {
          'agent': {'action': 1},
        },
      },
      {
        'tool': {
          'mcp': {'server': <Object?>[]},
        },
      },
      {
        'tool': {
          'locations': [
            {'path': 1},
          ],
        },
      },
      {
        'tool': {
          'content': [
            {'type': 'text', 'text': 1},
          ],
        },
      },
      {
        'tool': {
          'content': [
            {'type': 'terminal', 'output': false},
          ],
        },
      },
      {
        'tool': {
          'content': [
            {'type': 'diff', 'added': 'many'},
          ],
        },
      },
    ]) {
      expect(
        () => SubagentEventPage.fromJson({
          'version': 1,
          'sessionId': 'parent',
          'subagentId': 'child',
          'events': [
            {'id': 'item', 'kind': 'tool-summary', ...invalid},
          ],
        }),
        throwsFormatException,
        reason: '$invalid',
      );
    }
    final future = SubagentEventPage.fromJson({
      'version': 1,
      'sessionId': 'parent',
      'subagentId': 'child',
      'events': [
        {
          'id': 'item',
          'kind': 'future-item',
          'tool': {
            'content': [
              {'type': 'future-content'},
            ],
          },
        },
      ],
    });
    expect(future.events.single.tool!.content, isEmpty);
  });

  test('only explicitly live statuses count as active', () {
    for (final state in [
      'starting',
      'running',
      'waiting-input',
      'waiting-approval',
    ]) {
      expect(SubagentSummary.fromJson(child(status: state)).active, isTrue);
    }
    for (final state in [
      'unknown',
      'completed',
      'failed',
      'stopped',
      'future-status',
    ]) {
      expect(SubagentSummary.fromJson(child(status: state)).active, isFalse);
    }
    expect(
      SubagentSummary.fromJson(child(status: 'future-status')).status,
      'unknown',
    );
  });

  test('rejects incompatible, duplicate and oversized child lists', () {
    final valid = <String, Object?>{
      'version': 1,
      'sessionId': 'parent',
      'agents': [child()],
    };
    expect(SubagentCatalog.fromJson(valid).agents.single.id, 'opaque-child');
    expect(SubagentCatalog.fromJson(valid).partial, isFalse);
    expect(
      SubagentCatalog.fromJson({...valid, 'partial': true}).partial,
      isTrue,
    );
    for (final changes in [
      {'version': 2},
      {'partial': 'yes'},
      {
        'agents': [child(), child()],
      },
      {'agents': List.filled(257, child())},
      {
        'agents': [
          {...child(), 'parentId': 'opaque-child'},
        ],
      },
      {
        'agents': [
          {...child(), 'parentId': 'second'},
          {...child(), 'id': 'second', 'parentId': 'opaque-child'},
        ],
      },
      {
        'agents': [
          {...child(), 'readable': 'yes'},
        ],
      },
    ]) {
      expect(
        () => SubagentCatalog.fromJson({...valid, ...changes}),
        throwsFormatException,
      );
    }
  });

  test(
    'list and history stay read-only and bound to both requested identities',
    () async {
      var wrongParent = false, wrongChild = false;
      final h = Harness(
        handler: (request) async {
          final path = endpoint(request);
          expect(request.method, 'GET');
          expect(request.url.queryParameters['sessionId'], 'parent');
          if (path == 'subagents') {
            return response({
              'version': 1,
              'sessionId': wrongParent ? 'different' : 'parent',
              'agents': [child()],
            });
          }
          expect(path, 'subagent/events');
          expect(request.url.queryParameters['subagentId'], 'opaque-child');
          expect(request.url.queryParameters['cursor'], 'cursor/with+symbols');
          return response({
            'version': 1,
            'sessionId': wrongParent ? 'different' : 'parent',
            'subagentId': wrongChild ? 'other-child' : 'opaque-child',
            'events': [item('message', content: 'Synthetic child text').json],
            'next_cursor': null,
            'warnings': <String>[],
          });
        },
      );
      addTearDown(h.client.close);
      await h.client.connect();
      expect(
        (await h.client.subagents('parent')).agents.single.readable,
        isTrue,
      );
      Future<SubagentEventPage> read() => h.client.subagentEvents(
        'parent',
        'opaque-child',
        cursor: 'cursor/with+symbols',
      );
      expect((await read()).events.single.content, 'Synthetic child text');
      wrongChild = true;
      await expectLater(read(), throwsA(apiError('session_mismatch')));
      wrongParent = true;
      await expectLater(
        h.client.subagents('parent'),
        throwsA(apiError('session_mismatch')),
      );
      await expectLater(read(), throwsA(apiError('session_mismatch')));
    },
  );

  test(
    'old host failure is returned without issuing a mutation or fallback control',
    () async {
      final h = Harness(
        handler: (_) async => response({'error': 'not_found'}, status: 404),
      );
      addTearDown(h.client.close);
      await h.client.connect();
      await expectLater(
        h.client.subagents('parent'),
        throwsA(apiError('not_found')),
      );
      expect(h.requests.where((r) => r.method == 'POST'), isEmpty);
    },
  );
}
