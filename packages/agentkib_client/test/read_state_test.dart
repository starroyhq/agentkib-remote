import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'support.dart';

JsonMap reading({String status = 'unread', String source = 'codex-native'}) => {
  'source': source,
  'status': status,
  'freshness': 'current',
  'version': 'native:opaque-1',
  'firstUnread': status == 'unread'
      ? {'type': 'result', 'resultId': 'r1', 'turnId': 't1'}
      : null,
  'latestResult': {
    'id': 'r1',
    'turnId': 't1',
    'itemId': 'reply',
    'outcome': 'completed',
    'completedAt': '2026-11-03T10:00:00Z',
  },
};

void main() {
  test(
    'read state distinguishes unknown, native, fallback, and explicit terminal outcomes',
    () {
      for (final outcome in ['completed', 'failed', 'cancelled', 'ended']) {
        final data = reading(source: 'agentkib');
        data['latestResult'] = {
          ...jsonObject(data['latestResult']),
          'outcome': outcome,
        };
        final state = ConversationReadState.fromJson(data);
        expect(state.current, isTrue);
        expect(state.latestResult!.outcome, outcome);
        expect(state.stale.current, isFalse);
      }
      final empty = ConversationReadState.fromJson({
        ...reading(),
        'firstUnread': {'type': 'threadStart'},
        'latestResult': null,
      });
      expect(empty.emptyThreadUnread, isTrue);
      expect(
        ConversationReadState.fromJson({
          ...reading(),
          'status': 'unknown',
          'version': null,
        }).current,
        isFalse,
      );
      final deferred = ConversationReadState.fromJson({
        ...reading(),
        'canAcknowledge': false,
      });
      expect(deferred.current, isTrue);
      expect(deferred.canAcknowledge, isFalse);
      expect(deferred.canAutoAcknowledge, isFalse);
      final noVersion = ConversationReadState.fromJson({
        ...reading(),
        'version': null,
      });
      expect(noVersion.current, isFalse);
      expect(noVersion.canAutoAcknowledge, isFalse);
      expect(ConversationReadState.fromJson(reading()).canAutoAcknowledge, isTrue);
      expect(SessionSummary.fromJson({'id': 'old'}).readState, isNull);
      expect(Access.fromJson(fixture('access')).readStateVersion, isNull);
    },
  );
  test('malformed sources, cursors and result shapes fail closed', () {
    for (final patch in <JsonMap>[
      {'source': 'guess'},
      {'status': 'done'},
      {'version': 1},
      {'canAcknowledge': 'no'},
      {'freshness': 'cached'},
      {
        'firstUnread': {'type': 'unknown'},
      },
      {
        'latestResult': {'id': 'r1', 'outcome': 'running'},
      },
      {
        'latestResult': {
          ...jsonObject(reading()['latestResult']),
          'completedAt': 'bad',
        },
      },
    ]) {
      expect(
        () => ConversationReadState.fromJson({...reading(), ...patch}),
        throwsFormatException,
      );
    }
  });
  test(
    'GET and reading receipt use read access and never enter business pending controls',
    () async {
      var posts = 0;
      final h = Harness(
        access: {
          ...fixture('access'),
          'readStateVersion': 1,
          'device': {
            ...jsonObject(fixture('access')['device']),
            'send': false,
            'approve': false,
          },
        },
        handler: (request) async {
          expect(endpoint(request), 'read-state');
          if (request.method == 'POST') {
            posts++;
            expect(requestBody(request), {
              'sessionId': 's1',
              'expectedVersion': 'native:opaque-1',
              'seenResultId': 'r1',
            });
            expect(request.headers['x-csrf-token'], isNotEmpty);
            return response({'readState': reading(status: 'read')});
          }
          expect(request.url.queryParameters, {'sessionId': 's1'});
          return response({'readState': reading()});
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();
      expect((await h.client.readState('s1')).unread, isTrue);
      expect(
        (await h.client.acknowledgeReadState(
          's1',
          expectedVersion: 'native:opaque-1',
          seenResultId: 'r1',
        )).status,
        'read',
      );
      expect(await h.client.pendingControls(), isEmpty);
      expect(posts, 1);
    },
  );
  test(
    'conflicted reading receipt is never retried by the transport',
    () async {
      var posts = 0;
      final h = Harness(
        handler: (_) async {
          posts++;
          return response({'error': 'read_state_conflict'}, status: 409);
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();
      await expectLater(
        h.client.acknowledgeReadState(
          's1',
          expectedVersion: 'opaque',
          seenResultId: null,
        ),
        throwsA(
          isA<ApiException>().having(
            (e) => e.code,
            'code',
            'read_state_conflict',
          ),
        ),
      );
      expect(posts, 1);
      expect(await h.client.pendingControls(), isEmpty);
    },
  );
  test(
    'lost reading receipt response stays unknown without replay or pending controls',
    () async {
      var posts = 0;
      final h = Harness(
        handler: (request) async {
          expect(request.method, 'POST');
          posts++;
          throw http.ClientException('Synthetic response loss');
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();
      await expectLater(
        h.client.acknowledgeReadState(
          's1',
          expectedVersion: 'opaque',
          seenResultId: 'r1',
        ),
        throwsA(
          isA<ApiException>().having(
            (error) => error.controlOutcome,
            'outcome',
            'unknown',
          ),
        ),
      );
      expect(posts, 1);
      expect(await h.client.pendingControls(), isEmpty);
    },
  );

  test(
    'markReadState sends explicit mark and gates capability on readStateMarkVersion == 1',
    () async {
      final legacy = Access.fromJson(fixture('access'));
      expect(legacy.readStateMarkVersion, isNull);
      expect(legacy.supportsReadStateMark, isFalse);

      final enabled = Access.fromJson({
        ...fixture('access'),
        'readStateMarkVersion': 1,
      });
      expect(enabled.readStateMarkVersion, 1);
      expect(enabled.supportsReadStateMark, isTrue);

      final future = Access.fromJson({
        ...fixture('access'),
        'readStateMarkVersion': 2,
      });
      expect(future.supportsReadStateMark, isFalse);

      final bodies = <JsonMap>[];
      final h = Harness(
        access: {
          ...fixture('access'),
          'readStateVersion': 1,
          'readStateMarkVersion': 1,
          'device': {
            ...jsonObject(fixture('access')['device']),
            'send': false,
            'approve': false,
          },
        },
        handler: (request) async {
          expect(endpoint(request), 'read-state');
          expect(request.method, 'POST');
          final body = requestBody(request);
          bodies.add(body);
          final nextStatus = body['mark'] == 'unread' ? 'unread' : 'read';
          return response({
            'readState': {
              ...reading(status: nextStatus),
              if (nextStatus == 'unread')
                'firstUnread': {'type': 'threadStart'},
            },
          });
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();

      final unread = await h.client.markReadState(
        's1',
        expectedVersion: 'native:opaque-1',
        seenResultId: null,
        mark: 'unread',
      );
      expect(unread.unread, isTrue);
      expect(unread.firstUnread?['type'], 'threadStart');
      expect(bodies.last, {
        'sessionId': 's1',
        'expectedVersion': 'native:opaque-1',
        'seenResultId': null,
        'mark': 'unread',
      });

      final read = await h.client.markReadState(
        's1',
        expectedVersion: 'native:opaque-1',
        seenResultId: 'r1',
        mark: 'read',
      );
      expect(read.unread, isFalse);
      expect(bodies.last, {
        'sessionId': 's1',
        'expectedVersion': 'native:opaque-1',
        'seenResultId': 'r1',
        'mark': 'read',
      });

      await expectLater(
        h.client.markReadState(
          's1',
          expectedVersion: 'v1',
          seenResultId: null,
          mark: 'bogus',
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.code, 'code', 'invalid_input')
              .having((e) => e.controlOutcome, 'outcome', 'not-dispatched'),
        ),
      );
      expect(bodies, hasLength(2));
      expect(await h.client.pendingControls(), isEmpty);
    },
  );
}
