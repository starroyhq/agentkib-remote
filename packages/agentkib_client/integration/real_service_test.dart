import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/io_client.dart';
import 'package:test/test.dart';

void main() {
  test(
    'real TLS host + TypeScript runtime + isolated native Codex share reading state across clients and processes',
    () async {
      final source = Platform.environment['AGENTKIB_SOURCE'];
      if (source == null || source.isEmpty) {
        fail(
          'AGENTKIB_SOURCE and native Codex are required; this acceptance cannot be skipped',
        );
      }
      final process = await Process.start(
        'node',
        [File('../../tool/integration_host/start.mjs').absolute.path, source],
        environment: {'AGENTKIB_TEST_READ_STATE': '1'},
      );
      final output = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      final errors = StringBuffer();
      final stderr = process.stderr
          .transform(utf8.decoder)
          .listen(errors.write);
      addTearDown(() async {
        await process.stdin.close();
        try {
          await process.exitCode.timeout(const Duration(seconds: 10));
        } on TimeoutException {
          process.kill();
        }
        await output.cancel();
        await stderr.cancel();
      });
      expect(
        await output.moveNext().timeout(const Duration(seconds: 120)),
        isTrue,
        reason:
            'Native fixture must start without real accounts or conversations: $errors',
      );
      final config = jsonObject(jsonDecode(output.current));
      expect(config['event'], 'ready');
      final tls = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(config['certificate'] as String);
      AgentKibClient peer() => AgentKibClient(
        connection: HostConnection.https(Uri.parse(config['origin'] as String)),
        httpClient: IOClient(HttpClient(context: tls)),
      );
      final first = peer(), second = peer();
      addTearDown(first.closeAndWait);
      addTearDown(second.closeAndWait);
      await first.connect();
      expect(
        (await first.pair(
          code: config['code'] as String,
          deviceName: 'Synthetic read-state A',
        )).approved,
        isTrue,
      );
      final id = config['sessionId'] as String;
      final original = await first.readState(id);
      expect(original.source, 'codex-native');
      expect(original.current, isTrue);
      expect(original.unread, isTrue);
      expect(original.latestResult, isNotNull);
      final read = await first.acknowledgeReadState(
        id,
        expectedVersion: original.version!,
        seenResultId: original.latestResult!.id,
      );
      expect(read.status, 'read');
      expect(await first.pendingControls(), isEmpty);
      Future<JsonMap> command(JsonMap input) async {
        process.stdin.writeln(jsonEncode(input));
        expect(
          await output.moveNext().timeout(const Duration(seconds: 30)),
          isTrue,
        );
        final reply = jsonObject(jsonDecode(output.current));
        expect(reply['event'], input['operation']);
        return reply;
      }

      final pairing = await command({
        'operation': 'pair',
        'requestId': 'a' * 24,
      });
      await second.connect();
      await second.pair(
        code: pairing['code'] as String,
        deviceName: 'Synthetic read-state B',
      );
      expect((await second.readState(id)).status, 'read');
      Future<ConversationReadState> observeNativeReadState(
        String status,
      ) async {
        // Native app-servers are separate processes. The host can reuse its
        // directory receipt for two seconds before it queries native state again.
        final elapsed = Stopwatch()..start();
        while (true) {
          final state = await second.readState(id);
          if (state.current && state.status == status) return state;
          if (elapsed.elapsed >= const Duration(seconds: 8)) {
            fail(
              'Native read state did not become $status (last: ${state.status})',
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }

      await command({'operation': 'native-unread'});
      final unread = await observeNativeReadState('unread');
      expect(unread.unread, isTrue);
      expect(unread.firstUnread?['type'], 'threadStart');
      await expectLater(
        first.acknowledgeReadState(
          id,
          expectedVersion: original.version!,
          seenResultId: original.latestResult!.id,
        ),
        throwsA(
          isA<ApiException>().having(
            (error) => error.code,
            'code',
            'read_state_conflict',
          ),
        ),
      );
      await command({'operation': 'native-read'});
      await observeNativeReadState('read');
      expect(await second.pendingControls(), isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'real isolated WebAccessService: TLS pair, cookies, history, SSE, control receipt and revoke',
    () async {
      final longMessage =
          Platform.environment['AGENTKIB_TEST_LONG_MESSAGE'] == '1';
      final source = Platform.environment['AGENTKIB_SOURCE'];
      if (source == null || source.isEmpty) {
        fail(
          'Set AGENTKIB_SOURCE to the existing AgentKib repository with installed Node dependencies.',
        );
      }
      final harness = File(
        '../../tool/integration_host/start.mjs',
      ).absolute.path;
      final process = await Process.start('node', [harness, source]);
      final output = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      final errors = StringBuffer();
      final stderr = process.stderr
          .transform(utf8.decoder)
          .listen(errors.write);
      addTearDown(() async {
        await process.stdin.close();
        try {
          await process.exitCode.timeout(const Duration(seconds: 5));
        } on TimeoutException {
          process.kill();
        }
        await output.cancel();
        await stderr.cancel();
      });
      final ready = await output.moveNext().timeout(
        const Duration(seconds: 30),
      );
      if (!ready) fail('Fixture exited before ready: $errors');
      final config = jsonObject(jsonDecode(output.current));
      expect(config['event'], 'ready');
      // Trust only this fixture certificate; production TLS policy is unchanged.
      final context = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(config['certificate'] as String);
      final credentials = MemoryCredentialStore();
      final client = AgentKibClient(
        connection: HostConnection.https(Uri.parse(config['origin'] as String)),
        httpClient: IOClient(HttpClient(context: context)),
        credentialStore: credentials,
      );
      addTearDown(client.close);
      final unpaired = await client.connect();
      expect(unpaired.status, 'unpaired');
      final paired = await client.pair(
        code: config['code'] as String,
        deviceName: 'Synthetic Dart integration',
      );
      expect(paired.approved, isTrue);
      expect(paired.experimentalEnabled, isTrue);
      expect(paired.device!.send, isTrue);
      expect(paired.device!.accessMode, 'full');
      if (longMessage) {
        expect(
          paired.messageTextLimitBytes,
          AgentKibRemoteContract.sessionMessageLimits['bytes'],
        );
      }
      expect(
        (await credentials.read(
          client.connection.storageKey,
        ))!.cookies.single.secure,
        isTrue,
      );
      final catalog = await client.catalog();
      expect(catalog.sessions.single.id, 'integration-session');
      final sessionId = catalog.sessions.single.id;
      final history = await client.events(sessionId);
      expect(history.events.single.content, 'Synthetic integration history');
      final live = await client.live(sessionId);
      expect(live.revision, 4);
      final readyStream = Completer<void>(),
          reply = Completer<void>(),
          revoked = Completer<void>();
      final updates = <ConversationUpdate>[];
      final subscription = client
          .watchSession(sessionId)
          .listen(
            (update) {
              updates.add(update);
              if (update.state.ready && !readyStream.isCompleted) {
                readyStream.complete();
              }
              if (update.state.items.any(
                    (v) => v.content == 'Synthetic 😀 reply',
                  ) &&
                  !reply.isCompleted) {
                reply.complete();
              }
              if (update.event.type == 'access-ended' && !revoked.isCompleted) {
                revoked.complete();
              }
            },
            onError: (Object error) {
              if (!readyStream.isCompleted) readyStream.completeError(error);
              if (!reply.isCompleted) reply.completeError(error);
            },
          );
      addTearDown(subscription.cancel);
      await readyStream.future.timeout(const Duration(seconds: 5));
      final result = await client.send(
        ControlContext.from(paired, live),
        text: longMessage ? '简体中文' * 50000 : 'Synthetic hello',
      );
      expect(result.accepted, isTrue);
      expect(await client.pendingControls(), isEmpty);
      final receipt = await client.receipt(result.requestId!);
      expect(receipt.found, isTrue);
      expect(receipt.operation, 'send');
      expect(receipt.status, 'accepted');
      expect(receipt.completionObserved, isFalse);
      await reply.future.timeout(const Duration(seconds: 5));
      process.stdin.writeln(jsonEncode({'operation': 'stats'}));
      expect(
        await output.moveNext().timeout(const Duration(seconds: 5)),
        isTrue,
      );
      final stats = jsonObject(jsonDecode(output.current));
      expect(stats['sendCount'], 1);
      if (longMessage) expect(stats['longMessageMatched'], isTrue);
      process.stdin.writeln(
        jsonEncode({'operation': 'revoke', 'id': paired.device!.id}),
      );
      await revoked.future.timeout(const Duration(seconds: 5));
      expect(client.accessState!.status, 'ended');
      expect(updates.last.state.items, isEmpty);
      expect(await credentials.read(client.connection.storageKey), isNull);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'real TLS routes preserve pairing, SSE, anonymous artifacts and one control dispatch',
    () async {
      final source = Platform.environment['AGENTKIB_SOURCE'];
      if (source == null || source.isEmpty) {
        fail('Set AGENTKIB_SOURCE to the AgentKib source checkout');
      }
      final harness = File(
        '../../tool/integration_host/start.mjs',
      ).absolute.path;
      final process = await Process.start(
        'node',
        [harness, source],
        environment: {'AGENTKIB_TEST_DIRECT': '1'},
      );
      final output = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      final stderr = process.stderr.listen((_) {});
      addTearDown(() async {
        await process.stdin.close();
        try {
          await process.exitCode.timeout(const Duration(seconds: 5));
        } on TimeoutException {
          process.kill();
        }
        await output.cancel();
        await stderr.cancel();
      });
      expect(
        await output.moveNext().timeout(const Duration(seconds: 30)),
        true,
      );
      final config = jsonObject(jsonDecode(output.current));
      expect(config['event'], 'ready');
      Future<JsonMap> command(JsonMap value) async {
        process.stdin.writeln(jsonEncode(value));
        expect(
          await output.moveNext().timeout(const Duration(seconds: 5)),
          true,
        );
        final result = jsonObject(jsonDecode(output.current));
        expect(result['event'], value['operation']);
        return result;
      }

      final context = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(config['certificate'] as String);
      final connection = HostConnection.https(
        Uri.parse(config['origin'] as String),
      );
      final credentials = MemoryCredentialStore();
      var networkClock = DateTime.now();
      final client = AgentKibClient(
        connection: connection,
        credentialStore: credentials,
        enableDirectConnections: true,
        directSecurityContext: context,
        requestTimeout: const Duration(seconds: 2),
        directProbeTimeout: const Duration(milliseconds: 500),
        now: () => networkClock,
      );
      addTearDown(client.closeAndWait);
      expect((await client.connect()).approved, false);
      final paired = await client.pair(
        code: config['code'] as String,
        deviceName: 'Synthetic direct route integration',
      );
      expect(paired.approved, true);
      expect(paired.directConnection, isNotNull);
      final initialCredentials = (await credentials.read(
        connection.storageKey,
      ))!;
      expect(initialCredentials.cookies.single.secure, true);
      final session = (await client.catalog()).sessions.single;
      var targetRoute = ConnectionRouteState.public;
      var readiness = Completer<ConversationUpdate>();
      Future<ConversationUpdate> nextReady(ConnectionRouteState route) {
        targetRoute = route;
        readiness = Completer<ConversationUpdate>();
        return readiness.future.timeout(
          const Duration(seconds: 10),
          onTimeout: () =>
              fail('The ${route.name} session stream did not become ready'),
        );
      }

      final initialReady = nextReady(ConnectionRouteState.public);
      final streamClosed = Completer<void>();
      final subscription = client.watchSession(session.id).listen((update) {
        if (!readiness.isCompleted &&
            client.routeState == targetRoute &&
            update.event.type == 'session-ready' &&
            update.state.ready) {
          readiness.complete(update);
        }
      }, onDone: streamClosed.complete);
      addTearDown(subscription.cancel);
      final cursor = (await initialReady).state.cursor;
      // Finish the unsuccessful LAN probe while the fixture still rejects LAN.
      await client.networkChanged();
      expect(client.routeState, ConnectionRouteState.public);
      final lanReady = nextReady(ConnectionRouteState.lan);
      await command({'operation': 'route', 'direct': true});
      // A network change keeps a healthy public route's LAN probe cooldown.
      await client.networkChanged();
      expect(client.routeState, ConnectionRouteState.public);
      networkClock = networkClock.add(client.directFailureCooldown);
      await client.networkChanged();
      final lanState = (await lanReady).state;
      expect(client.connection.storageKey, connection.storageKey);
      expect(client.accessState!.device!.id, paired.device!.id);
      expect(lanState.cursor, cursor);
      expect(lanState.items.single.content, 'Synthetic integration history');

      final listing = await client.listFiles('integration-workspace');
      final html = listing.entries.singleWhere(
        (entry) => entry.name == 'preview.html',
      );
      final ticket = await client.artifactTicket(
        'integration-workspace',
        html.id,
        expectedRevision: html.revision,
      );
      expect(ticket.sourceRevision, html.revision);
      expect(ticket.kind, 'html');
      expect(
        ticket.manifest!.map((entry) => entry.path),
        containsAll(['preview.html', 'app.js', 'style.css']),
      );
      final preview = client.createPreviewHttpClient();
      addTearDown(preview.close);
      final document = await preview.get(ticket.url);
      expect(document.statusCode, 200);
      expect(document.body, contains('LAN fixture'));
      expect(
        document.headers['content-security-policy'],
        contains('sandbox allow-scripts'),
      );
      final script = await preview.get(
        ticket.url.resolve('app.js'),
        headers: {'Origin': 'null'},
      );
      expect(script.statusCode, 200);
      expect(script.body, contains('dataset.ready'));
      final stats = await command({'operation': 'stats'});
      expect(jsonObject(stats['routeRequests'])['previewDirect'], 2);
      expect(jsonObject(stats['routeRequests'])['previewPublic'], 0);

      final publicFallback = nextReady(ConnectionRouteState.public);
      await command({'operation': 'route', 'direct': false});
      await publicFallback;
      expect(client.accessState!.device!.id, paired.device!.id);
      expect(await client.pendingControls(), isEmpty);
      final lanFallback = nextReady(ConnectionRouteState.lan);
      await command({'operation': 'route', 'direct': true, 'public': false});
      networkClock = networkClock.add(client.directFailureCooldown);
      await client.networkChanged();
      await lanFallback;
      expect((await client.catalog()).sessions.single.id, session.id);
      await command({
        'operation': 'route',
        'public': true,
        'dropNextSendResponse': true,
      });
      final live = await client.live(session.id);
      final publicAfterSend = nextReady(ConnectionRouteState.public);
      await expectLater(
        client.send(
          ControlContext.from(client.accessState!, live),
          text: 'Synthetic exactly once',
        ),
        throwsA(
          isA<ApiException>().having(
            (error) => error.controlOutcome,
            'outcome',
            'unknown',
          ),
        ),
      );
      expect(await client.pendingControls(), hasLength(1));
      await publicAfterSend;
      expect(await client.reconcilePending(), isEmpty);
      expect((await command({'operation': 'stats'}))['sendCount'], 1);
      final finalCredentials = (await credentials.read(connection.storageKey))!;
      expect(
        finalCredentials.cookies.single.value,
        initialCredentials.cookies.single.value,
      );
      // Let the host end the verified replacement stream before disposing the client.
      await command({'operation': 'revoke', 'id': paired.device!.id});
      await streamClosed.future.timeout(const Duration(seconds: 10));
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
