import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/secret_store.dart';

class MemorySecrets implements SecretStore {
  final values = <String, String>{};
  Future<String?> Function(String)? beforeRead;
  Future<void> Function(String, String)? beforeWrite;
  @override
  Future<String?> read(String key) async => beforeRead != null ? beforeRead!(key) : values[key];
  @override
  Future<void> write(String key, String value) async { await beforeWrite?.call(key, value); values[key] = value; }
  @override
  Future<void> delete(String key) async { values.remove(key); }
}

Access approvedAccess([String id = 'phone']) => Access.fromJson({
  'status': 'approved', 'bootId': 'boot-test', 'protocolVersion': 2, 'csrfToken': 'test-csrf', 'experimentalEnabled': true,
  'device': {'id': id, 'name': id, 'send': true, 'approve': true, 'manage': true, 'files': true, 'attachments': true},
});
LiveState idleLive([int revision = 1]) => LiveState.fromJson({
  'sessionId': 'session-test', 'revision': revision, 'status': 'idle', 'sendEnabled': true, 'stopEnabled': false,
});
SessionSummary testSession({String agent = 'codex'}) => SessionSummary.fromJson({'id': 'session-test', 'workspace_id': 'workspace-test', 'agent': agent, 'title': 'Synthetic conversation', 'availability': 'readable'});

class FakeHostClient extends AgentKibClient {
  FakeHostClient(HostConnection connection) : super(connection: connection);
  Access? identity = approvedAccess();
  final updates = StreamController<ConversationUpdate>.broadcast();
  ConversationEventPage page = ConversationEventPage.fromJson({'events': [{'id': 'one', 'kind': 'user-message', 'content': 'Hello'}], 'next_cursor': null});
  LiveState state = idleLive();
  List<PendingControl> pending = [];
  Future<Access> Function()? onConnect;
  Future<void> Function()? onLogout;
  Future<ConversationEventPage> Function(String?)? onEvents;
  Future<ControlResult> Function()? onSend;
  int sends = 0, eventReads = 0, liveReads = 0;
  Map<String, List<String>>? lastAnswers;
  Map<String, String>? lastAnswerNotes;
  bool closed = false;
  @override
  Access? get accessState => identity;
  @override
  bool get isClosed => closed;
  @override
  bool get supportsControl => identity?.protocolVersion == 2;
  @override
  Future<Access> connect() async => onConnect != null ? onConnect!() : identity!;
  @override
  Future<Access> access() async => identity!;
  @override
  Future<void> logout() async { await onLogout?.call(); identity = Access.fromJson({'status': 'ended'}); }
  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({'sessions': [testSession().json], 'workspaces': [{'id': 'workspace-test', 'name': 'Synthetic'}]});
  @override
  Future<SubagentCatalog> subagents(String sessionId) async => SubagentCatalog.fromJson({'version': 1, 'sessionId': sessionId, 'agents': <Object?>[]});
  @override
  Future<SubagentEventPage> subagentEvents(String sessionId, String subagentId, {String? cursor}) async => SubagentEventPage.fromJson({'version': 1, 'sessionId': sessionId, 'subagentId': subagentId, 'events': <Object?>[], 'next_cursor': null});
  @override
  Future<ConversationEventPage> events(String sessionId, {String? cursor}) async { eventReads++; return onEvents != null ? onEvents!(cursor) : page; }
  @override
  Future<LiveState> live(String sessionId) async { liveReads++; return state; }
  @override
  Future<SessionCapabilities> sessionCapabilities(String sessionId, {String agent = 'codex'}) async => SessionCapabilities.fromJson({'sessionId': sessionId, 'features': {}});
  @override
  Future<List<PendingControl>> pendingControls() async => pending;
  @override
  Future<List<PendingControl>> reconcilePending() async => pending;
  @override
  Stream<ConversationUpdate> watchSession(String sessionId) => updates.stream;
  @override
  Stream<ConversationUpdate> watchCatalogPatches() => watchSession('');
  @override
  Future<ControlResult> send(ControlContext context, {String text = '', List<String> attachmentIds = const [], List<String> resourceIds = const [], List<HistoryReference> historyReferences = const []}) async { sends++; return onSend != null ? onSend!() : ControlResult.fromJson({'accepted': true, 'requestId': 'send-test'}); }
  @override
  Future<ControlResult> answer(ControlContext context, {required UserQuestionRequest question, required Map<String, List<String>> answers, Map<String, String>? answerNotes}) async {
    if (!state.questions.any((value) => sameJson(value.json, question.json))) throw const ApiException('question_changed', controlOutcome: 'not-dispatched');
    lastAnswers = answers;
    lastAnswerNotes = answerNotes;
    return ControlResult.fromJson({'accepted': true});
  }
  @override
  Future<ControlResult> answerInteraction(ControlContext context, {required UserQuestionRequest question, required Map<String, List<String>> answers, Map<String, String>? answerNotes, required InteractionDecision interactionDecision}) =>
      answer(context, question: question, answers: answers, answerNotes: answerNotes);
  void ready() => updates.add(ConversationUpdate(state: ConversationState(sessionId: 'session-test', live: state, ready: true), event: const HostEvent(type: 'session-ready')));
  @override
  void close() { if (closed) return; closed = true; updates.close(); super.close(); }
}
