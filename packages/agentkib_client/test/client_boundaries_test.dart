import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'support.dart';

class FailingPendingStore implements PendingControlStore {
  @override
  Future<List<PendingControl>> read(String scope) async => [];
  @override
  Future<void> write(String scope, List<PendingControl> entries) async =>
      throw StateError('secure storage locked');
}

class DelayedCredentialStore implements CredentialStore {
  HostCredentials? value;
  final writing = Completer<void>(), release = Completer<void>();
  @override
  Future<HostCredentials?> read(String key) async => value;
  @override
  Future<void> write(String key, HostCredentials? credentials) async {
    if (credentials != null) {
      writing.complete();
      await release.future;
    }
    value = credentials;
  }
}

void main() {
  test(
    'late logout of closed client cannot delete successor credentials',
    () async {
      final store = MemoryCredentialStore();
      final reply = Completer<http.Response>();
      final h = Harness(credentials: store, handler: (_) => reply.future);
      await h.client.connect();
      final logout = h.client.logout();
      final expected = expectLater(
        logout,
        throwsA(apiError('client_closed', outcome: 'unknown')),
      );
      await Future<void>.delayed(Duration.zero);
      await h.client.closeAndWait();
      await store.write(
        h.client.connection.storageKey,
        HostCredentials(bearerToken: 'synthetic-new-pairing'),
      );
      reply.complete(response({}));
      await expected;
      expect(
        (await store.read(h.client.connection.storageKey))!.bearerToken,
        'synthetic-new-pairing',
      );
    },
  );

  test(
    'closeAndWait fences an already started storage write before replacement',
    () async {
      final store = DelayedCredentialStore();
      final h = Harness(
        credentials: store,
        handler: (_) async => response(
          fixture('catalog'),
          headers: {'set-cookie': 'fixture=synthetic-old; Secure; Path=/'},
        ),
      );
      await h.client.connect();
      final pending = h.client.catalog();
      final expected = expectLater(pending, throwsA(apiError('client_closed')));
      await store.writing.future;
      var closed = false;
      final closing = h.client.closeAndWait().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      store.release.complete();
      await closing;
      await expected;
      expect(closed, isTrue);
      // The replacement's storage operation starts only beyond the fence.
      store.value = HostCredentials(bearerToken: 'synthetic-new');
      await Future<void>.delayed(Duration.zero);
      expect(store.value!.bearerToken, 'synthetic-new');
    },
  );

  test(
    'close after send dispatch preserves unknown pending instead of claiming not dispatched',
    () async {
      final reply = Completer<http.Response>();
      final h = Harness(handler: (_) => reply.future);
      final ctx = await h.ready();
      final operation = h.client.send(ctx, text: 'fixture');
      final expected = expectLater(
        operation,
        throwsA(apiError('client_closed', outcome: 'unknown')),
      );
      await Future<void>.delayed(Duration.zero);
      await h.client.closeAndWait();
      reply.complete(response({'accepted': true}));
      await expected;
      expect(await h.client.pendingControls(), hasLength(1));
    },
  );

  test(
    'experimental disabled cannot dispatch controls even with device send grant',
    () async {
      final h = Harness(
        access: {...fixture('access'), 'experimentalEnabled': false},
      );
      addTearDown(h.client.close);
      final ctx = await h.ready();
      expect(
        () => h.client.send(ctx, text: 'fixture'),
        throwsA(apiError('control_not_ready', outcome: 'not-dispatched')),
      );
      expect(
        () => h.client.managedAction('create', workspaceId: 'w1'),
        throwsA(apiError('permission_denied', outcome: 'not-dispatched')),
      );
    },
  );

  test(
    'normal approval decisions obey agent-specific allowlist and reviewed ACP options',
    () async {
      final h = Harness();
      addTearDown(h.client.close);
      final ctx = await h.ready();
      Future<Approval> setApproval(JsonMap data) async {
        h.liveValue = {
          ...fixture('live'),
          'approvals': [data],
        };
        return (await h.client.live('s1')).approvals.single;
      }

      final claude = await setApproval({
        'requestId': 'a',
        'turnId': 'turn-1',
        'method': 'claude/can_use_tool',
        'supported': true,
        'availableDecisions': ['allow', 'deny', 'accept'],
      });
      expect(
        () => h.client.approve(ctx, approval: claude, decision: 'accept'),
        throwsA(apiError('invalid_decision', outcome: 'not-dispatched')),
      );
      await h.client.approve(ctx, approval: claude, decision: 'allow');
      expect(requestBody(h.requests.last)['decision'], 'allow');
      final acp = await setApproval({
        'requestId': 'a',
        'turnId': 'turn-1',
        'method': 'session/request_permission',
        'supported': true,
        'availableDecisions': ['native-once', 'native-unknown'],
        'options': [
          {
            'optionId': 'native-once',
            'name': 'Allow once',
            'kind': 'allow_once',
          },
        ],
      });
      expect(
        () => h.client.approve(ctx, approval: acp, decision: 'native-unknown'),
        throwsA(apiError('invalid_decision', outcome: 'not-dispatched')),
      );
      await h.client.approve(ctx, approval: acp, decision: 'native-once');
      expect(requestBody(h.requests.last)['decision'], 'native-once');
    },
  );

  test(
    'all native decisions require extended approval grant, including once scope',
    () async {
      final h = Harness(
        access: {
          ...fixture('access'),
          'device': {
            ...jsonObject(fixture('access')['device']),
            'extendedApproval': false,
          },
        },
      );
      addTearDown(h.client.close);
      final ctx = await h.ready();
      final approval = LiveState.fromJson(fixture('live')).approvals.single;
      expect(
        () => h.client.approve(
          ctx,
          approval: approval,
          nativeDecision: {'accept': <String, Object?>{}},
        ),
        throwsA(apiError('permission_denied', outcome: 'not-dispatched')),
      );
    },
  );

  test(
    'HTTPS uses access directly; explicit info accepts actual local service contract',
    () async {
      final h = Harness();
      addTearDown(h.client.close);
      await h.client.connect();
      expect(h.requests.map(endpoint), ['access']);
      final info = await h.client.info();
      expect(info.transport, 'local');
      expect(info.compatible, isTrue);
    },
  );

  test(
    'LAN rejects local or incompatible info before sending access credentials',
    () async {
      final requests = <http.Request>[];
      final client = AgentKibClient(
        connection: HostConnection.lan(Uri.parse('http://10.0.0.1:4200')),
        httpClient: MockClient((r) async {
          requests.add(r);
          return response({...fixture('info'), 'transport': 'local'});
        }),
      );
      addTearDown(client.close);
      await expectLater(
        client.connect(),
        throwsA(apiError('incompatible_protocol', outcome: 'not-dispatched')),
      );
      expect(requests.map(endpoint), ['info']);
    },
  );

  test(
    'older HTTPS host with no info or live still exposes catalog, history and receipts',
    () async {
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://legacy.example.invalid'),
        ),
        httpClient: MockClient(
          (r) async => switch (endpoint(r)) {
            'access' => response(
              {...fixture('access')}..remove('protocolVersion'),
            ),
            'events' => response(fixture('events')),
            'catalog' => response(fixture('catalog')),
            _ => response({'code': 'not_found'}, status: 404),
          },
        ),
      );
      addTearDown(client.close);
      await client.connect();
      expect(client.supportsControl, isFalse);
      expect((await client.catalog()).sessions.single.readable, isTrue);
      final history = await client.events('s1');
      await expectLater(client.live('s1'), throwsA(apiError('not_found')));
      expect(history.events.single.id, 'history-1');
    },
  );

  test(
    'pairing posts exact eight-digit code then rereads approval status',
    () async {
      late Harness h;
      h = Harness(
        access: {...fixture('access'), 'status': 'unpaired'},
        handler: (r) async {
          h.accessValue = fixture('access');
          return response({'status': 'approved'});
        },
      );
      addTearDown(h.client.close);
      await h.client.connect();
      await expectLater(
        h.client.pair(code: 'ABC123', deviceName: 'Phone'),
        throwsA(apiError('invalid_pairing_input', outcome: 'not-dispatched')),
      );
      expect(
        (await h.client.pair(code: '12345678', deviceName: ' Phone ')).approved,
        isTrue,
      );
      final pair = h.requests.singleWhere((r) => endpoint(r) == 'pair');
      expect(requestBody(pair), {'code': '12345678', 'name': 'Phone'});
      expect(pair.headers['x-csrf-token'], 'synthetic-csrf');
      expect(endpoint(h.requests.last), 'access');
    },
  );

  test('unavailable pending storage prevents network dispatch', () async {
    final h = Harness(pending: FailingPendingStore());
    addTearDown(h.client.close);
    final ctx = await h.ready();
    await expectLater(
      h.client.send(ctx, text: 'fixture'),
      throwsA(
        apiError('pending_storage_unavailable', outcome: 'not-dispatched'),
      ),
    );
    expect(h.requests.where((r) => endpoint(r) == 'send'), isEmpty);
  });

  test('receipt must match operation, not only request and session', () async {
    var operation = 'stop';
    final h = Harness(
      handler: (r) async {
        if (endpoint(r) == 'send') throw http.ClientException('lost');
        return response({
          'found': true,
          'requestId': endpoint(r).split('/').last,
          'sessionId': 's1',
          'operation': operation,
          'status': 'accepted',
          'completionObserved': false,
        });
      },
    );
    addTearDown(h.client.close);
    final ctx = await h.ready();
    await expectLater(
      h.client.send(ctx, text: 'fixture'),
      throwsA(isA<ApiException>()),
    );
    expect(await h.client.reconcilePending(), hasLength(1));
    operation = 'send';
    expect(await h.client.reconcilePending(), isEmpty);
  });

  test(
    'unknown create receipt can introduce newly created session identity',
    () async {
      final h = Harness(
        handler: (r) async {
          if (endpoint(r) == 'managed/create') {
            throw http.ClientException('lost');
          }
          return response({
            'found': true,
            'requestId': endpoint(r).split('/').last,
            'sessionId': 'new-session',
            'workspaceId': 'w1',
            'operation': 'create',
            'status': 'accepted',
            'completionObserved': false,
          });
        },
      );
      addTearDown(h.client.close);
      await h.client.connect();
      await expectLater(
        h.client.managedAction('create', workspaceId: 'w1', name: 'fixture'),
        throwsA(isA<ApiException>()),
      );
      expect(await h.client.reconcilePending(), isEmpty);
    },
  );

  test(
    'credential write ordering leaves logout final even with slow cookie persistence',
    () async {
      final store = DelayedCredentialStore();
      final h = Harness(
        credentials: store,
        handler: (r) async => endpoint(r) == 'catalog'
            ? response(
                fixture('catalog'),
                headers: {'set-cookie': 'fixture=synthetic; Secure; Path=/'},
              )
            : response({}),
      );
      addTearDown(h.client.close);
      await h.client.connect();
      final catalog = h.client.catalog();
      // Install an error handler before allowing either concurrent request to finish.
      final expected = expectLater(
        catalog,
        throwsA(apiError('stale_response')),
      );
      await store.writing.future;
      final logout = h.client.logout();
      await Future<void>.delayed(Duration.zero);
      store.release.complete();
      await Future.wait([expected, logout]);
      expect(store.value, isNull);
      expect(h.client.accessState!.status, 'ended');
    },
  );

  test(
    'stalled upload source is cancelled promptly without waiting for next byte',
    () async {
      final h = Harness();
      addTearDown(h.client.close);
      await h.ready();
      final cancelled = Completer<void>();
      final source = StreamController<List<int>>(onCancel: cancelled.complete);
      final token = CancellationToken();
      final operation = h.client.uploadAttachment(
        's1',
        name: 'fixture.txt',
        mime: 'text/plain',
        stream: source.stream,
        length: 3,
        cancellation: token,
      );
      final expected = expectLater(
        operation,
        throwsA(apiError('request_cancelled')),
      );
      await Future<void>.delayed(Duration.zero);
      token.cancel();
      await expected.timeout(const Duration(seconds: 1));
      await cancelled.future.timeout(const Duration(seconds: 1));
      await source.close();
    },
  );

  test(
    'history locate/reference preserve UTF-16 span and source/hash identities',
    () async {
      final location = HistoryLocation.fromJson(fixture('location'));
      final reference = HistoryReference(
        location: location,
        start: 1,
        end: 3,
        contentHash: 'synthetic-hash',
      );
      final h = Harness(
        handler: (r) async => response(
          endpoint(r) == 'history/locate'
              ? {
                  'location': location.json,
                  'content': 'A😀B',
                  'contentHash': 'synthetic-hash',
                  'title': null,
                  'timestamp': null,
                  'agent': 'codex',
                  'kind': 'assistant',
                  'toolName': null,
                  'workspaceId': 'w1',
                  'before': null,
                  'after': null,
                }
              : {
                  'references': [
                    {
                      'reference': reference.json,
                      'content': '😀',
                      'title': null,
                      'agent': 'codex',
                      'kind': 'assistant',
                      'toolName': null,
                    },
                  ],
                  'text': 'synthetic resolved reference',
                },
        ),
      );
      addTearDown(h.client.close);
      await h.client.connect();
      final record = await h.client.historyLocate(location);
      expect(record.content.substring(reference.start, reference.end), '😀');
      expect(requestBody(h.requests.last), location.json);
      final resolved = await h.client.historyReferences([reference]);
      expect(resolved.references.single.reference.sourceRevision, 'source-1');
      expect(resolved.references.single.content, '😀');
      expect(requestBody(h.requests.last)['references'], [reference.json]);
    },
  );

  test(
    'pending deserialization strips unknown input and rejects unsupported identities',
    () {
      final valid = {
        'requestId': '00000000-0000-4000-8000-000000000001',
        'kind': 'send',
        'sessionId': 's1',
      };
      final pending = PendingControl.fromJson({
        ...valid,
        'text': 'must not persist',
      });
      expect(pending.toJson().containsKey('text'), isFalse);
      expect(
        () => PendingControl.fromJson({...valid, 'kind': 'arbitrary'}),
        throwsFormatException,
      );
      expect(
        () => PendingControl.fromJson({...valid, 'sessionId': ''}),
        throwsFormatException,
      );
      expect(
        () => PendingControl.fromJson({...valid, 'agent': 'untrusted'}),
        throwsFormatException,
      );
    },
  );
}
