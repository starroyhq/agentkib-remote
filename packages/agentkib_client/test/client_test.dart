import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'support.dart';

void main() {
  test('a missing waiting mark is unknown, not false', () {
    SessionSummary row(Map<String, Object?> extra) => SessionSummary.fromJson({
      'id': 'session',
      'workspace_id': 'workspace',
      'agent': 'codex',
      'availability': 'readable',
      ...extra,
    });
    expect(row({}).pendingInteraction, isFalse);
    expect(row({}).reportsPendingInteraction, isFalse);
    expect(
      row({'pendingInteraction': false}).reportsPendingInteraction,
      isTrue,
    );
    expect(row({'pendingInteraction': true}).pendingInteraction, isTrue);
    expect(
      row({'pendingInteraction': 'yes'}).reportsPendingInteraction,
      isFalse,
    );
  });

  test('HTTPS origin validation and private LAN allowlist', () {
    for (final value in [
      'http://host.invalid',
      'https://name:secret@host.invalid',
      'https://host.invalid/path',
      'https://host.invalid?q=1',
    ]) {
      expect(
        () => HostConnection.https(Uri.parse(value)),
        throwsFormatException,
      );
    }
    for (final value in [
      'http://127.0.0.1:4200',
      'http://8.8.8.8:4200',
      'http://10.0.0.1',
      'http://192.168.001.2:4200',
      'http://172.32.0.1:4200',
      'http://192.168.1.2:65536',
    ]) {
      expect(
        () => HostConnection.lan(Uri.parse(value)),
        throwsFormatException,
        reason: value,
      );
    }
    final lan = HostConnection.lan(Uri.parse('http://192.168.1.2:4200'));
    expect(lan.origin.origin, 'https://remote.agentkib.com');
    expect(
      lan.endpoint('events', {'sessionId': 'a/b'}).queryParameters['sessionId'],
      'a/b',
    );
  });

  test(
    'LAN access bootstraps bearer, never shares cookie or public token',
    () async {
      final store = MemoryCredentialStore();
      final lan = HostConnection.lan(Uri.parse('http://10.0.0.2:4200'));
      await store.write(
        lan.storageKey,
        HostCredentials(
          cookies: [
            const StoredCookie(
              name: 'old',
              value: 'synthetic',
              host: '10.0.0.2',
              secure: false,
            ),
          ],
        ),
      );
      final h = Harness(
        connection: lan,
        credentials: store,
        access: {...fixture('access'), 'bearerToken': 'synthetic-lan'},
      );
      addTearDown(h.client.close);
      final ctx = await h.ready();
      await h.client.send(ctx, text: 'fixture');
      final request = h.requests.last;
      expect(request.headers['origin'], 'https://remote.agentkib.com');
      expect(request.headers['authorization'], 'Bearer synthetic-lan');
      expect(request.headers.containsKey('cookie'), isFalse);
      expect(request.headers['x-csrf-token'], 'synthetic-csrf');
      expect(request.headers['x-agentkib-protocol'], '2');
      expect(h.client.accessState!.json.containsKey('bearerToken'), isFalse);
      expect(
        '${await store.read(lan.storageKey)}',
        isNot(contains('synthetic-lan')),
      );
    },
  );

  test(
    'cookie jar accepts own host and path, rejects foreign domain, persists securely',
    () async {
      final store = MemoryCredentialStore();
      var calls = 0;
      final h = Harness(
        credentials: store,
        handler: (request) async {
          if (++calls == 1) {
            return response(
              fixture('catalog'),
              headers: {
                'set-cookie':
                    'session=synthetic-cookie; Secure; HttpOnly; Path=/api/web/v1, '
                    'foreign=reject; Secure; Domain=other.invalid; Path=/, '
                    'otherpath=hidden; Secure; Path=/elsewhere',
              },
            );
          }
          return response(fixture('catalog'));
        },
      );
      addTearDown(h.client.close);
      await h.client.connect();
      await h.client.catalog();
      await h.client.catalog();
      expect(h.requests.last.headers['cookie'], 'session=synthetic-cookie');
      expect(h.requests.last.headers['origin'], 'https://host.example.invalid');
      final saved = await store.read(h.client.connection.storageKey);
      expect(saved!.cookies.map((c) => c.name), ['session', 'otherpath']);
      expect('${saved.cookies.first}', isNot(contains('synthetic-cookie')));
      await h.client.logout();
      expect(await store.read(h.client.connection.storageKey), isNull);
      expect(h.client.accessState!.status, 'ended');
    },
  );

  test(
    'legacy access allows history and receipts but no writes or SSE',
    () async {
      final h = Harness(
        access: {...fixture('access')}..remove('protocolVersion'),
        handler: (request) async => response(
          endpoint(request) == 'events'
              ? fixture('events')
              : {'found': false, 'requestId': 'legacy'},
        ),
      );
      addTearDown(h.client.close);
      final ctx = await h.ready();
      expect(
        (await h.client.events('s1')).events.single.content,
        'Test question',
      );
      expect((await h.client.receipt('legacy')).found, isFalse);
      expect(
        () => h.client.send(ctx, text: 'hello'),
        throwsA(apiError('control_not_ready', outcome: 'not-dispatched')),
      );
      await expectLater(
        h.client.watchSession('s1'),
        emitsError(apiError('control_not_ready')),
      );
      expect(h.requests.where((r) => endpoint(r) == 'send'), isEmpty);
    },
  );

  test('send carries CAS revision, request identity and no turnId', () async {
    final h = Harness();
    addTearDown(h.client.close);
    final ctx = await h.ready();
    final result = await h.client.send(ctx, text: 'hi', resourceIds: ['r1']);
    expect(result.accepted, isTrue);
    expect(requestBody(h.requests.last), {
      'sessionId': 's1',
      'bootId': 'boot-fixture',
      'expectedRevision': 7,
      'text': 'hi',
      'resourceIds': ['r1'],
      'requestId': '00000000-0000-4000-8000-000000000001',
    });
    expect(await h.client.pendingControls(), isEmpty);
    expect(
      () => h.client.send(
        const ControlContext(
          sessionId: 's1',
          bootId: 'boot-fixture',
          expectedRevision: 6,
        ),
        text: 'hi',
      ),
      throwsA(apiError('revision_conflict', outcome: 'not-dispatched')),
    );
  });

  test(
    'unknown write is never retried, retained durably, and blocks another command',
    () async {
      final store = MemoryPendingControlStore();
      final h = Harness(
        pending: store,
        handler: (request) async {
          if (endpoint(request) == 'send') {
            throw http.ClientException('synthetic transport failure');
          }
          return response({'found': false, 'requestId': 'missing'});
        },
      );
      addTearDown(h.client.close);
      final ctx = await h.ready();
      await expectLater(
        h.client.send(ctx, text: 'private prompt'),
        throwsA(apiError('connection_failed', outcome: 'unknown')),
      );
      expect(h.requests.where((r) => endpoint(r) == 'send').length, 1);
      final pending = await h.client.pendingControls();
      expect(pending, hasLength(1));
      expect(
        jsonEncode(pending.single.toJson()),
        isNot(contains('private prompt')),
      );
      await expectLater(
        h.client.stop(ctx),
        throwsA(
          apiError('control_outcome_unconfirmed', outcome: 'not-dispatched'),
        ),
      );
      expect(await h.client.reconcilePending(), hasLength(1));
    },
  );

  test(
    'timeout is unknown, aborts transport request, and keeps one pending identity',
    () async {
      final h = Harness(
        timeout: const Duration(milliseconds: 20),
        handler: (_) => Completer<http.Response>().future,
      );
      addTearDown(h.client.close);
      final ctx = await h.ready();
      await expectLater(
        h.client.send(ctx, text: 'fixture'),
        throwsA(apiError('connection_failed', outcome: 'unknown')),
      );
      expect(await h.client.pendingControls(), hasLength(1));
      expect(h.requests.where((r) => endpoint(r) == 'send'), hasLength(1));
    },
  );

  test(
    'same-device restart reconciles exact receipt without resubmission',
    () async {
      final store = MemoryPendingControlStore();
      final first = Harness(
        pending: store,
        handler: (_) async => throw http.ClientException('lost'),
      );
      final ctx = await first.ready();
      await expectLater(
        first.client.send(ctx, text: 'fixture'),
        throwsA(isA<ApiException>()),
      );
      final id = (await first.client.pendingControls()).single.requestId;
      first.client.close();
      var wrong = true;
      final second = Harness(
        pending: store,
        handler: (_) async => response({
          'found': true,
          'requestId': id,
          'sessionId': wrong ? 'wrong-session' : 's1',
          'status': 'accepted',
          'operation': 'send',
          'completionObserved': false,
        }),
      );
      addTearDown(second.client.close);
      await second.client.connect();
      expect(await second.client.reconcilePending(), hasLength(1));
      wrong = false;
      expect(await second.client.reconcilePending(), isEmpty);
      expect(second.requests.any((r) => endpoint(r) == 'send'), isFalse);
    },
  );

  test(
    'legacy-prepared receipt only clears exact request and explicit false completion',
    () async {
      final h = Harness(
        handler: (r) async {
          if (endpoint(r) == 'send') throw http.ClientException('lost');
          return response({
            'found': true,
            'requestId': endpoint(r).split('/').last,
            'status': 'not-dispatched',
            'recovery': 'legacy-prepared',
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
      expect(await h.client.reconcilePending(), isEmpty);
    },
  );

  test(
    'not-dispatched response removes pending; redirects are not followed',
    () async {
      var redirect = false;
      final h = Harness(
        handler: (_) async => redirect
            ? response(
                {},
                status: 302,
                headers: {'location': 'https://other.invalid'},
              )
            : response({
                'code': 'revision_conflict',
                'controlOutcome': 'not-dispatched',
              }, status: 409),
      );
      addTearDown(h.client.close);
      final ctx = await h.ready();
      await expectLater(
        h.client.send(ctx, text: 'fixture'),
        throwsA(apiError('revision_conflict', outcome: 'not-dispatched')),
      );
      expect(await h.client.pendingControls(), isEmpty);
      redirect = true;
      await expectLater(
        h.client.send(ctx, text: 'fixture'),
        throwsA(apiError('redirect_rejected', outcome: 'unknown')),
      );
      expect(await h.client.pendingControls(), hasLength(1));
    },
  );

  test('parallel sessions do not lose durable pending entries', () async {
    final h = Harness(handler: (_) async => throw http.ClientException('lost'));
    addTearDown(h.client.close);
    final one = await h.ready();
    final two = ControlContext(
      sessionId: 's2',
      bootId: one.bootId,
      expectedRevision: 1,
    );
    await Future.wait(
      [one, two].map((ctx) async {
        await expectLater(
          h.client.send(ctx, text: 'fixture'),
          throwsA(apiError('connection_failed', outcome: 'unknown')),
        );
      }),
    );
    expect((await h.client.pendingControls()).map((v) => v.sessionId).toSet(), {
      's1',
      's2',
    });
  });

  test(
    'full reviewed approval snapshot and extended grant confirmation are required',
    () async {
      final h = Harness();
      addTearDown(h.client.close);
      final ctx = await h.ready();
      final approval = LiveState.fromJson(fixture('live')).approvals.single;
      expect(
        () => h.client.approve(
          ctx,
          approval: Approval.fromJson({...approval.json, 'command': 'changed'}),
          decision: 'accept',
        ),
        throwsA(apiError('approval_changed', outcome: 'not-dispatched')),
      );
      expect(
        () => h.client.approve(
          ctx,
          approval: approval,
          nativeDecision: {'acceptForSession': <String, Object?>{}},
        ),
        throwsA(
          apiError(
            'extended_scope_confirmation_required',
            outcome: 'not-dispatched',
          ),
        ),
      );
      await h.client.approve(
        ctx,
        approval: approval,
        nativeDecision: {'acceptForSession': <String, Object?>{}},
        confirmExtendedScope: true,
      );
      expect(requestBody(h.requests.last)['approvalId'], 12);
      expect(requestBody(h.requests.last)['nativeDecision'], {
        'acceptForSession': <String, Object?>{},
      });
    },
  );

  test(
    'question choices, unsupported/changed state and answer bounds are validated',
    () async {
      final h = Harness();
      addTearDown(h.client.close);
      final ctx = await h.ready();
      final question = LiveState.fromJson(fixture('live')).questions.single;
      expect(
        () => h.client.answer(
          ctx,
          question: question,
          answers: {
            'choice': ['C'],
          },
        ),
        throwsA(apiError('invalid_answers', outcome: 'not-dispatched')),
      );
      await h.client.answer(
        ctx,
        question: question,
        answers: {
          'choice': ['A'],
        },
      );
      expect(requestBody(h.requests.last)['questionId'], 'q1');
      expect(requestBody(h.requests.last)['answers'], {
        'choice': ['A'],
      });
    },
  );

  test(
    'Codex and Claude actions use exact route and preserve explicit null budget/effort',
    () async {
      final h = Harness();
      addTearDown(h.client.close);
      final ctx = await h.ready();
      await h.client.sessionAction(
        'goal-set',
        ctx,
        parameters: {'objective': 'fixture', 'tokenBudget': null},
      );
      expect(endpoint(h.requests.last), 'codex/goal-set');
      expect(requestBody(h.requests.last).containsKey('tokenBudget'), isTrue);
      await h.client.sessionAction(
        'settings',
        ctx,
        agent: 'claude-code',
        parameters: {'effort': null},
      );
      expect(endpoint(h.requests.last), 'managed/action');
      expect(requestBody(h.requests.last)['operation'], 'settings');
      expect(requestBody(h.requests.last).containsKey('effort'), isTrue);
      await expectLater(
        h.client.sessionAction('queue-pause', ctx),
        throwsA(apiError('operation_unavailable', outcome: 'not-dispatched')),
      );
      await expectLater(
        h.client.sessionAction('settings', ctx, parameters: {'effort': null}),
        throwsA(apiError('operation_unavailable', outcome: 'not-dispatched')),
      );
      await h.client.sessionAction('inspect', ctx);
      expect(endpoint(h.requests.last), 'codex/inspect');
      expect(h.requests.last.method, 'POST');
      await h.client.sessionAction('inspect', ctx, agent: 'claude-code');
      expect(endpoint(h.requests.last), 'managed/inspect');
      expect(h.requests.last.method, 'GET');
      await h.client.sessionAction('compact', ctx);
      expect(endpoint(h.requests.last), 'codex/compact');
      await h.client.sessionAction('terminals-clean', ctx);
      expect(endpoint(h.requests.last), 'codex/terminals-clean');
      await h.client.sessionAction('usage-limit-cancel', ctx);
      expect(endpoint(h.requests.last), 'codex/usage-limit-cancel');
      await h.client.sessionAction(
        'usage-limit-cancel',
        ctx,
        agent: 'claude-code',
      );
      expect(endpoint(h.requests.last), 'managed/action');
      expect(requestBody(h.requests.last)['operation'], 'usage-limit-cancel');
      expect(requestBody(h.requests.last)['agent'], 'claude-code');
      await h.client.sessionAction('usage-limit-continue', ctx);
      expect(endpoint(h.requests.last), 'codex/usage-limit-continue');
      await h.client.sessionAction(
        'usage-limit-continue',
        ctx,
        agent: 'claude-code',
      );
      expect(endpoint(h.requests.last), 'managed/action');
      expect(requestBody(h.requests.last)['operation'], 'usage-limit-continue');
      await expectLater(
        h.client.sessionAction(
          'settings',
          ctx,
          parameters: {'requestId': 'override'},
        ),
        throwsA(apiError('invalid_operation', outcome: 'not-dispatched')),
      );
    },
  );

  test(
    'managed adoption requires reviewed handoff fingerprint for Claude',
    () async {
      final h = Harness();
      addTearDown(h.client.close);
      await h.ready();
      expect(
        () => h.client.managedAction(
          'adopt',
          sessionId: 's1',
          agent: 'claude-code',
          handoffConfirmed: true,
        ),
        throwsA(
          apiError('handoff_confirmation_required', outcome: 'not-dispatched'),
        ),
      );
      await h.client.managedAction(
        'adopt',
        sessionId: 's1',
        agent: 'claude-code',
        handoffConfirmed: true,
        handoffFingerprint: 'reviewed-fixture',
        expectedRevision: 7,
      );
      expect(endpoint(h.requests.last), 'managed/adopt');
      expect(
        requestBody(h.requests.last)['handoffFingerprint'],
        'reviewed-fixture',
      );
    },
  );

  test(
    'capabilities, settings, queue, goal and resources deserialize typed contracts',
    () async {
      final h = Harness(
        handler: (r) async {
          final path = endpoint(r);
          return response(
            fixture(
              path.endsWith('capabilities')
                  ? 'capabilities'
                  : path.endsWith('settings')
                  ? 'settings'
                  : path.endsWith('queue')
                  ? 'queue'
                  : path.endsWith('goals')
                  ? 'goals'
                  : 'resources',
            ),
          );
        },
      );
      addTearDown(h.client.close);
      await h.client.connect();
      expect(
        (await h.client.sessionCapabilities('s1')).allows('fork'),
        isFalse,
      );
      expect(
        (await h.client.sessionSettings('s1')).current.modelId,
        'fixture-model',
      );
      expect((await h.client.sessionQueue('s1')).items.single.id, 'queued-1');
      expect((await h.client.sessionGoals('s1')).goal!.tokenBudget, 100);
      expect(
        (await h.client.sessionResources(
          's1',
          agent: 'claude-code',
        )).resources.single.navigationId,
        'nav1',
      );
      expect(h.requests.last.url.queryParameters['agent'], 'claude-code');
    },
  );

  test(
    'upload bytes/progress and delete version follow public contract',
    () async {
      final h = Harness(handler: (r) async => response(fixture('attachment')));
      addTearDown(h.client.close);
      await h.ready();
      final progress = <int>[];
      final result = await h.client.uploadAttachment(
        's1',
        name: 'fixture.txt',
        mime: 'text/plain',
        bytes: [1, 2, 3],
        onProgress: (sent, total) {
          expect(total, 3);
          progress.add(sent);
        },
      );
      expect(result.version, 'v1');
      expect(progress, [3]);
      expect(
        h.requests.last.headers['content-type'],
        'application/octet-stream',
      );
      expect(h.requests.last.bodyBytes, [1, 2, 3]);
      await h.client.deleteAttachment('s1', result.id, version: result.version);
      expect(requestBody(h.requests.last), {
        'sessionId': 's1',
        'attachmentId': 'attachment-1',
        'version': 'v1',
      });
    },
  );

  test(
    'history body stays out of URL; read failure has no unknown write outcome',
    () async {
      final h = Harness(
        handler: (r) async {
          if (requestBody(r)['query'] == 'fail') {
            throw http.ClientException('lost');
          }
          return response({
            'hits': <Object?>[],
            'nextCursor': null,
            'limited': false,
            'status': fixture('historyStatus'),
          });
        },
      );
      addTearDown(h.client.close);
      await h.client.connect();
      expect(
        (await h.client.historySearch(
          const HistorySearchQuery(query: 'private query'),
        )).hits,
        isEmpty,
      );
      expect(h.requests.last.url.query, isEmpty);
      expect(requestBody(h.requests.last)['query'], 'private query');
      await expectLater(
        h.client.historySearch(const HistorySearchQuery(query: 'fail')),
        throwsA(apiError('connection_failed')),
      );
      expect(await h.client.pendingControls(), isEmpty);
    },
  );

  test(
    'file APIs preserve opaque identities; preview tickets are never fetched with credentials',
    () async {
      final h = Harness(
        handler: (r) async => response(switch (endpoint(r)) {
          'files/list' => fixture('listing'),
          'files/text' => {'text': 'abc'},
          'artifact-tickets' => fixture('ticket'),
          'diff' => {'patch': '+fixture'},
          _ => {},
        }),
      );
      addTearDown(h.client.close);
      await h.client.connect();
      expect(
        (await h.client.listFiles(
          'w1',
          directoryId: 'opaque/a',
        )).entries.single.id,
        'artifact-1',
      );
      expect(h.requests.last.url.queryParameters['directoryId'], 'opaque/a');
      expect(await h.client.fileText('w1', 'artifact-1', 'r1'), 'abc');
      expect((await h.client.diff('w1'))!.patch, '+fixture');
      expect(h.requests.last.url.queryParameters['kind'], 'worktree');
      expect(h.requests.last.url.queryParameters['context'], isNull);
      expect(
        (await h.client.diff('w1', includeContext: true))!.patch,
        '+fixture',
      );
      expect(h.requests.last.url.queryParameters['context'], '1');
      expect(
        (await h.client.artifactTicket('w1', 'artifact-1')).url.host,
        'preview.example.invalid',
      );
      expect(
        h.requests.every((v) => v.url.host == 'host.example.invalid'),
        isTrue,
      );
    },
  );

  test('late response cannot restore cookies after logout', () async {
    final pending = Completer<http.Response>();
    final store = MemoryCredentialStore();
    final h = Harness(
      credentials: store,
      handler: (r) async =>
          endpoint(r) == 'catalog' ? pending.future : response({}),
    );
    addTearDown(h.client.close);
    await h.client.connect();
    final catalog = h.client.catalog();
    await Future<void>.delayed(Duration.zero);
    await h.client.logout();
    pending.complete(
      response(
        fixture('catalog'),
        headers: {'set-cookie': 'stale=synthetic; Secure; Path=/'},
      ),
    );
    await expectLater(catalog, throwsA(apiError('stale_response')));
    expect(await store.read(h.client.connection.storageKey), isNull);
  });

  test('proxy 401 retains pairing and a later request can recover', () async {
    final store = MemoryCredentialStore();
    final connection = HostConnection.https(
      Uri.parse('https://host.example.invalid'),
    );
    await store.write(
      connection.storageKey,
      HostCredentials(bearerToken: 'saved-pairing'),
    );
    var unavailable = true;
    final h = Harness(
      connection: connection,
      credentials: store,
      handler: (_) async => unavailable
          ? http.Response('Unauthorized', 401)
          : response(fixture('catalog')),
    );
    await h.client.connect();
    await expectLater(
      h.client.catalog(),
      throwsA(apiError('invalid_response')),
    );
    expect(h.client.accessState!.approved, isTrue);
    expect(
      (await store.read(connection.storageKey))?.bearerToken,
      'saved-pairing',
    );
    unavailable = false;
    await h.client.catalog();
    h.client.close();
    h.client.close();
    await expectLater(
      h.client.catalog(),
      throwsA(apiError('client_closed', outcome: 'not-dispatched')),
    );
  });

  test('explicit host revocation still removes saved pairing', () async {
    final store = MemoryCredentialStore();
    final connection = HostConnection.https(
      Uri.parse('https://host.example.invalid'),
    );
    await store.write(
      connection.storageKey,
      HostCredentials(bearerToken: 'saved-pairing'),
    );
    final h = Harness(
      connection: connection,
      credentials: store,
      handler: (_) async => response({'error': 'access_ended'}, status: 401),
    );
    addTearDown(h.client.close);
    await h.client.connect();
    await expectLater(h.client.catalog(), throwsA(apiError('access_ended')));
    expect(h.client.accessState!.status, 'ended');
    expect(await store.read(connection.storageKey), isNull);
  });
}
