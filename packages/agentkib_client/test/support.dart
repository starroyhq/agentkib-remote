import 'dart:convert';
import 'dart:io';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

final fixtures = jsonObject(
  jsonDecode(File('fixtures/remote.json').readAsStringSync()),
);
JsonMap fixture(String name) => jsonObject(fixtures[name]);
http.Response response(
  Object? data, {
  int status = 200,
  Map<String, String> headers = const {},
}) => http.Response(
  jsonEncode(data),
  status,
  headers: {'content-type': 'application/json', ...headers},
);
JsonMap requestBody(http.Request request) =>
    jsonObject(jsonDecode(request.body));
String endpoint(http.BaseRequest request) =>
    request.url.path.replaceFirst('/api/web/v1/', '');
Matcher apiError(String code, {String? outcome}) => isA<ApiException>()
    .having((v) => v.code, 'code', code)
    .having((v) => v.controlOutcome, 'outcome', outcome);

class Harness {
  Harness({
    HostConnection? connection,
    CredentialStore? credentials,
    PendingControlStore? pending,
    Duration? timeout,
    JsonMap? access,
    JsonMap? live,
    Future<http.Response> Function(http.Request request)? handler,
  }) {
    accessValue = access ?? fixture('access');
    liveValue = live ?? fixture('live');
    client = AgentKibClient(
      connection:
          connection ??
          HostConnection.https(Uri.parse('https://host.example.invalid')),
      credentialStore: credentials,
      pendingStore: pending,
      requestTimeout: timeout ?? const Duration(seconds: 2),
      requestIdFactory: () =>
          '00000000-0000-4000-8000-${(++sequence).toString().padLeft(12, '0')}',
      httpClient: MockClient((request) async {
        requests.add(request);
        final path = endpoint(request);
        if (path == 'info') {
          return response({
            ...fixture('info'),
            if (connection?.isLan != true) 'transport': 'local',
          });
        }
        if (path == 'access') return response(accessValue);
        if (path == 'live') return response(liveValue);
        return handler != null
            ? handler(request)
            : response({'accepted': true});
      }),
    );
  }
  late JsonMap accessValue;
  late JsonMap liveValue;
  late final AgentKibClient client;
  final List<http.Request> requests = [];
  int sequence = 0;
  Future<ControlContext> ready() async {
    final access = await client.connect();
    final live = await client.live('s1');
    return ControlContext.from(access, live);
  }
}

ConversationItem item(
  String id, {
  String? turn,
  String content = '',
  String kind = 'agent-message',
  bool ephemeral = false,
  bool truncated = false,
  String? phase,
  String? status,
  JsonMap? tool,
  JsonMap? turnMeta,
}) => ConversationItem.fromJson({
  'id': id,
  'kind': kind,
  'content': content,
  'turn_id': ?turn,
  'ephemeral': ephemeral,
  'truncated': truncated,
  'attachment_count': 0,
  'message_phase': ?phase,
  'tool_status': ?status,
  'tool': ?tool,
  'turn_meta': ?turnMeta,
});
SessionStreamEvent envelope(
  String type,
  int seq,
  JsonMap payload, {
  String boot = 'runtime-1',
  Object epoch = 1,
  String session = 's1',
}) => SessionStreamEvent.fromJson({
  'protocolVersion': 2,
  'subscriptionId': 'sub-1',
  'sessionId': session,
  'runtimeBootId': boot,
  'epoch': epoch,
  'seq': seq,
  'cursor': 'cursor-$boot-$epoch-$seq',
  'type': type,
  'payload': payload,
});
SessionStreamEvent snapshot(
  int seq, {
  List<ConversationItem> items = const [],
  JsonMap payload = const {},
  Object epoch = 1,
  String boot = 'runtime-1',
}) => envelope(
  'snapshot',
  seq,
  {
    'live': fixture('live'),
    'items': items.map((v) => v.json).toList(),
    ...payload,
  },
  epoch: epoch,
  boot: boot,
);
