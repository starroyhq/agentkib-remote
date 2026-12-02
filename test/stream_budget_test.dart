// 整个 App 对一台电脑最多两条事件流：目录流和正在看的会话。收件箱只读实时
// 状态、不开流；切换会话先关掉上一条。合成电脑和真实宿主一样，每台设备第三条
// 流回 429；这里用真实协议客户端走一遍，确认一次都没有被拒。
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/approval_choices.dart';
import 'package:agentkib_remote/conversations/conversation_state_store.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/fakes.dart';

const _sessions = 8;

JsonMap _row(int index) => {
  'id': 'session-$index',
  'workspace_id': 'workspace-test',
  'agent': 'codex',
  'title': 'Synthetic $index',
  'availability': 'readable',
  // 当前电脑不报告 pendingInteraction，收件箱自查最新的会话。
  'updated_at': DateTime.utc(2026, 10, 1 + index).toIso8601String(),
};

JsonMap _approval(String id) => {
  'requestId': id,
  'turnId': 'turn',
  'method': 'item/commandExecution/requestApproval',
  'supported': true,
  'command': 'flutter build ios',
  'availableDecisions': ['accept', 'decline'],
  'decisionOptions': [
    {
      'id': 'once',
      'label': 'Allow once',
      'scope': 'once',
      'decision': 'accept',
    },
    {'id': 'deny', 'label': 'Deny', 'scope': 'once', 'decision': 'decline'},
  ],
};

JsonMap _question(String id) => {
  'requestId': id,
  'turnId': 'turn',
  'method': 'item/tool/requestUserInput',
  'supported': true,
  'questions': [
    {
      'id': 'style',
      'question': 'Which navigation style?',
      'options': [
        {'label': 'Native tabs'},
        {'label': 'Drawn bar'},
      ],
    },
  ],
};

/// 合成电脑：每台设备最多两条事件流，多出的回 429 stream_limit。
class _Computer extends http.BaseClient {
  final lives = <String, JsonMap>{
    for (var i = 0; i < _sessions; i++)
      'session-$i': {
        'sessionId': 'session-$i',
        'revision': 3,
        'status': 'idle',
        'turnId': 'turn',
        'sendEnabled': true,
        'stopEnabled': false,
      },
  };
  final open = <String>[];
  final log = <String>[];
  final posts = <(String, JsonMap)>[];
  final _streams = <String, StreamController<List<int>>>{};
  int maxOpen = 0, refused = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path.replaceFirst('/api/web/v1/', '');
    if (path == 'stream') return _stream(request);
    final body = await request.finalize().bytesToString();
    final id = request.url.queryParameters['sessionId'];
    if (request.method == 'POST') {
      final data = jsonObject(jsonDecode(body));
      posts.add((path, data));
      // 电脑收下决定后，这个请求从实时状态里消失。
      final sessionId = data['sessionId'] as String;
      lives[sessionId] = {
        ...lives[sessionId]!,
        'revision': (lives[sessionId]!['revision'] as int) + 1,
        'approvals': <Object?>[],
      };
      return _json({'accepted': true, 'sessionId': sessionId});
    }
    return _json(switch (path) {
      'access' => {
        ...approvedAccess().json,
        'device': {...approvedAccess().device!.json, 'extendedApproval': true},
      },
      'catalog' => {
        'sessions': [for (var i = 0; i < _sessions; i++) _row(i)],
        'workspaces': [
          {'id': 'workspace-test', 'name': 'Synthetic'},
        ],
      },
      'live' => lives[id]!,
      'events' => {'events': <Object?>[]},
      'codex/capabilities' => {
        'sessionId': id,
        'features': <String, Object?>{},
      },
      _ => throw StateError('Unexpected request: $path'),
    });
  }

  http.StreamedResponse _stream(http.BaseRequest request) {
    final id = request.url.queryParameters['sessionId'] ?? '';
    if (open.length >= 2) {
      refused++;
      log.add('refused:$id');
      return _json({'error': 'stream_limit'}, status: 429);
    }
    open.add(id);
    log.add('open:$id');
    maxOpen = max(maxOpen, open.length);
    var released = false;
    void release() {
      if (released) return;
      released = true;
      open.remove(id);
      log.add('close:$id');
    }

    late final StreamController<List<int>> stream;
    stream = StreamController<List<int>>(
      onListen: () {
        final cursor = 'cursor-${id.isEmpty ? 'catalog' : id}';
        if (id.isNotEmpty) {
          _frame(stream, 'session-event', {
            'protocolVersion': 2,
            'subscriptionId': 'subscription-$id',
            'sessionId': id,
            'runtimeBootId': 'runtime',
            'epoch': 1,
            'seq': 0,
            'cursor': cursor,
            'type': 'snapshot',
            'payload': {'live': lives[id], 'items': <Object?>[]},
          });
        }
        _frame(stream, 'session-ready', {'cursor': cursor});
      },
      onCancel: release,
    );
    _streams[id] = stream;
    if (request is http.Abortable) {
      unawaited(
        request.abortTrigger?.then((_) {
          release();
          if (!stream.isClosed) unawaited(stream.close());
        }),
      );
    }
    return http.StreamedResponse(
      stream.stream,
      200,
      headers: {'content-type': 'text/event-stream'},
    );
  }

  void invalidateCatalog() =>
      _frame(_streams['']!, 'catalog-invalidated', const {});

  static void _frame(
    StreamController<List<int>> stream,
    String type,
    JsonMap data,
  ) => stream.add(utf8.encode('event: $type\ndata: ${jsonEncode(data)}\n\n'));

  static http.StreamedResponse _json(Object value, {int status = 200}) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(value))),
        status,
        headers: {'content-type': 'application/json'},
      );

  @override
  void close() {
    for (final stream in _streams.values) {
      if (!stream.isClosed) unawaited(stream.close());
    }
  }
}

Future<void> _until(bool Function() condition, String reason) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail(reason);
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

SessionSummary _summary(int index) => SessionSummary.fromJson(_row(index));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the whole app keeps at most two streams per computer', () async {
    final computer = _Computer();
    // 最新的会话里有一个审批，第二新的里会出现一个问题。
    computer.lives['session-7'] = {
      ...computer.lives['session-7']!,
      'approvals': [_approval('a1')],
    };
    final diagnostics = AppDiagnostics();
    var catalogElapsed = Duration.zero;
    final host = HostRepository(
      MemorySecrets(),
      diagnostics: diagnostics,
      catalogElapsed: () => catalogElapsed,
      clientFactory: (connection, credentials, pending) => AgentKibClient(
        connection: connection,
        credentialStore: credentials,
        pendingStore: pending,
        httpClient: computer,
      ),
    );
    await host.connect('https://synthetic.example.test');
    await _until(() => computer.open.contains(''), 'catalog stream');
    final inbox = InboxController(host);
    final store = ConversationStateStore(host);
    addTearDown(() {
      store.dispose();
      inbox.dispose();
      host.dispose();
      diagnostics.dispose();
    });

    await _until(
      () => inbox.sessions.length == InboxController.limit && !inbox.loading,
      'inbox checks the newest conversations',
    );
    expect(inbox.count, 1);
    expect(inbox.waitingSessionIds, {'session-7'});
    // 关注六个会话，一条流都没开。
    expect(computer.open, ['']);

    final first = store.acquire(_summary(0));
    await first.initialize();
    await _until(() => first.connected, 'first conversation stream');
    expect(computer.open, unorderedEquals(['', 'session-0']));

    // 打开另一个会话：先关掉上一个会话的流，再开新的。
    final second = store.acquire(_summary(1));
    await second.initialize();
    await _until(() => second.connected, 'second conversation stream');
    expect(computer.open, unorderedEquals(['', 'session-1']));
    expect(
      computer.log.indexOf('close:session-0'),
      lessThan(computer.log.indexOf('open:session-1')),
    );

    // 电脑报告目录变化：收件箱重读关注的会话，看到新问题，仍不开流。
    computer.lives['session-6'] = {
      ...computer.lives['session-6']!,
      'revision': 4,
      'questions': [_question('q1')],
    };
    catalogElapsed += const Duration(seconds: 10);
    host.setCatalogVisible(true);
    computer.invalidateCatalog();
    await _until(() => inbox.count == 2, 'inbox reads the change');
    expect(inbox.waitingSessionIds, {'session-6', 'session-7'});

    // 收件箱里的决定走同一条控制路径：新的请求 ID、boot ID 和期望 revision。
    final follower = inbox.sessions.firstWhere(
      (c) => c.session.id == 'session-7',
    );
    final approval = follower.live!.approvals.single;
    final result = await inbox.approve(
      follower,
      approval,
      ApprovalChoices.of(approval, extended: true).once!,
    );
    expect(result.accepted, isTrue);
    final (path, body) = computer.posts.single;
    expect(path, 'approve');
    expect(body['sessionId'], 'session-7');
    expect(body['bootId'], 'boot-test');
    expect(body['expectedRevision'], 3);
    expect(body['approvalId'], 'a1');
    expect(body['nativeDecision'], 'accept');
    expect(body['requestId'], matches(RegExp(r'^[0-9a-f-]{36}$')));
    await _until(
      () => follower.live?.approvals.isEmpty == true,
      'the decided conversation is read again',
    );
    expect(await host.client!.pendingControls(), isEmpty);
    expect(inbox.waitingSessionIds, {'session-6'});

    expect(computer.open, unorderedEquals(['', 'session-1']));
    expect(computer.maxOpen, 2);
    expect(computer.refused, 0);
  });
}
