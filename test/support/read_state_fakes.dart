import 'package:agentkib_client/agentkib_client.dart';
import 'fakes.dart';

ConversationReadState readingState({
  String status = 'unread',
  String? version = 'v1',
  String result = 'r1',
  String outcome = 'completed',
  String source = 'codex-native',
  bool empty = false,
  String freshness = 'current',
  bool? canAcknowledge,
}) => ConversationReadState.fromJson({
  'source': source,
  'status': status,
  'freshness': freshness,
  'version': version,
  'canAcknowledge': ?canAcknowledge,
  'firstUnread': status != 'unread'
      ? null
      : empty
      ? {'type': 'threadStart'}
      : {'type': 'result', 'resultId': result, 'turnId': 'turn'},
  'latestResult': empty
      ? null
      : {
          'id': result,
          'turnId': 'turn',
          'itemId': 'reply',
          'outcome': outcome,
          'completedAt': '2026-11-03T10:00:00Z',
        },
});

class ReadingClient extends FakeHostClient {
  ReadingClient(super.connection) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'readStateVersion': 1,
    });
    page = ConversationEventPage.fromJson({
      'events': [
        {
          'id': 'question',
          'kind': 'user-message',
          'content': 'Synthetic request',
          'turn_id': 'turn',
        },
        {
          'id': 'reply',
          'kind': 'agent-message',
          'content': 'Synthetic result',
          'turn_id': 'turn',
          'turn_meta': {'outcome': 'completed'},
        },
      ],
      'next_cursor': null,
    });
  }
  ConversationReadState reading = readingState();
  Future<ConversationReadState> Function()? onRead;
  Future<ConversationReadState> Function(String)? onReadFor;
  ConnectionRouteState route = ConnectionRouteState.public;
  @override
  ConnectionRouteState get routeState => route;
  Future<ConversationReadState> Function(String, String?)? onAcknowledge;
  Object? catalogFailure;
  Future<ConversationCatalog> Function()? onCatalog;
  List<SessionSummary>? rows;
  int readingGets = 0, readingPosts = 0;
  SessionSummary get session => SessionSummary.fromJson({
    ...testSession().json,
    'pendingInteraction': false,
    'readState': reading.json,
  });
  @override
  Future<ConversationCatalog> catalog() async {
    if (catalogFailure case final error?) throw error;
    if (onCatalog case final load?) return load();
    return ConversationCatalog.fromJson({
      'sessions': [
        for (final row in rows ?? [session]) row.json,
      ],
      'workspaces': [],
    });
  }

  @override
  Future<ConversationReadState> readState(String sessionId) async {
    readingGets++;
    if (onReadFor case final load?) return load(sessionId);
    return onRead != null ? onRead!() : reading;
  }

  @override
  Future<ConversationReadState> acknowledgeReadState(
    String sessionId, {
    required String expectedVersion,
    required String? seenResultId,
  }) async {
    readingPosts++;
    if (onAcknowledge != null) {
      return onAcknowledge!(expectedVersion, seenResultId);
    }
    return reading = readingState(
      status: 'read',
      version: 'read:$expectedVersion',
    );
  }
}
