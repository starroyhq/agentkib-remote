import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'support.dart';

class StreamTransport extends http.BaseClient {
  final requests = <http.BaseRequest>[];
  final streams = <StreamController<List<int>>>[];
  final cancelledStreams = <int>[];
  final abortedStreams = <int>[];
  bool closed = false;
  bool honorAbort = true;
  bool loseSendResponse = false;
  bool receiptAccepted = false;
  Completer<void>? nextStreamHeaders;
  int nextStreamStatus = 200;
  JsonMap accessValue = fixture('access');
  Completer<JsonMap>? liveReply;
  void Function(StreamController<List<int>>)? onStreamOpened;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final path = endpoint(request);
    if (path == 'stream') {
      final index = streams.length;
      final controller = StreamController<List<int>>(
        onCancel: () => cancelledStreams.add(index),
      );
      streams.add(controller);
      onStreamOpened?.call(controller);
      final headers = nextStreamHeaders;
      final status = nextStreamStatus;
      nextStreamHeaders = null;
      nextStreamStatus = 200;
      if (request is http.Abortable) {
        unawaited(
          request.abortTrigger?.then((_) {
            abortedStreams.add(index);
            if (honorAbort && !controller.isClosed) {
              unawaited(controller.close());
            }
          }),
        );
      }
      await headers?.future;
      return http.StreamedResponse(
        controller.stream,
        status,
        headers: {'content-type': 'text/event-stream'},
      );
    }
    if (path == 'send' && loseSendResponse) {
      throw http.ClientException('synthetic response loss');
    }
    final value = path == 'access'
        ? accessValue
        : path.startsWith('requests/')
        ? {
            'found': receiptAccepted,
            'requestId': path.split('/').last,
            if (receiptAccepted) ...{
              'sessionId': 's1',
              'operation': 'send',
              'status': 'accepted',
            },
          }
        : path == 'live' && liveReply != null
        ? await liveReply!.future
        : fixture(path);
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(value))),
      200,
      headers: {'content-type': 'application/json'},
    );
  }

  @override
  void close() {
    closed = true;
    for (final stream in streams) {
      if (!stream.isClosed) unawaited(stream.close());
    }
  }
}

Future<void> eventually(bool Function() condition) async {
  for (var i = 0; i < 200; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail('condition timed out');
}

List<int> frame(String type, JsonMap data) =>
    utf8.encode('event: $type\ndata: ${jsonEncode(data)}\n\n');

void main() {
  for (final status in [401, 403]) {
    test('temporary stream $status retains pairing and reconnects', () async {
      final transport = StreamTransport()..nextStreamStatus = status;
      final store = MemoryCredentialStore();
      final connection = HostConnection.https(
        Uri.parse('https://host.example.invalid'),
      );
      await store.write(
        connection.storageKey,
        HostCredentials(bearerToken: 'saved-pairing'),
      );
      final client = AgentKibClient(
        connection: connection,
        credentialStore: store,
        httpClient: transport,
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final subscription = client.watchSession('s1').listen(updates.add);
      addTearDown(subscription.cancel);
      await eventually(() => transport.streams.isNotEmpty);
      transport.streams.first.add(
        utf8.encode(
          status == 401
              ? '<html>Proxy unavailable</html>'
              : '{"error":"permission_denied"}',
        ),
      );
      await transport.streams.first.close();
      await eventually(() => transport.streams.length == 2);
      expect(client.accessState!.approved, isTrue);
      expect(
        (await store.read(connection.storageKey))?.bearerToken,
        'saved-pairing',
      );
      expect(
        updates.any((value) => value.event.type == 'access-ended'),
        isFalse,
      );
    });
  }

  test('stream idle timeout defaults to three host heartbeat intervals', () {
    final client = AgentKibClient(
      connection: HostConnection.https(
        Uri.parse('https://host.example.invalid'),
      ),
      httpClient: StreamTransport(),
    );
    addTearDown(client.close);
    expect(client.streamIdleTimeout, const Duration(seconds: 45));
  });

  test(
    'only accepted proof in the current history window fences a delta',
    () async {
      final opened = Completer<StreamController<List<int>>>();
      final transport = StreamTransport()
        ..onStreamOpened = (stream) {
          if (!opened.isCompleted) opened.complete(stream);
        };
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
      );
      addTearDown(client.close);
      await client.connect();
      final baseline = Completer<ConversationState>();
      final accepted = Completer<ConversationState>();
      final otherScope = Completer<ConversationState>();
      final rejected = Completer<ConversationState>();
      final subscription = client.watchSession('s1').listen((update) {
        switch (update.event.sessionEvent?.seq) {
          case 0:
            baseline.complete(update.state);
          case 1:
            accepted.complete(update.state);
          case 2:
            otherScope.complete(update.state);
          case 3:
            rejected.complete(update.state);
        }
      });
      addTearDown(subscription.cancel);
      final stream = await opened.future;
      stream.add(
        frame(
          'session-event',
          snapshot(0, payload: {'historyCacheEpoch': 'current'}).json,
        ),
      );
      final scope = await baseline.future;
      const proof = {
        'scope': 'synthetic_snapshot_001',
        'message': 'synthetic_response_001',
        'index': 0,
        'kind': 'text',
      };
      ConversationItem authority(JsonMap identity) => ConversationItem.fromJson(
        {'id': 'native', 'kind': 'agent-message', 'block_identity': identity},
      );
      void latePreview(int seq, JsonMap identity) {
        stream.add(
          frame(
            'session-event',
            envelope('text-delta', seq, {
              'text': 'late preview fragment',
              'offset': 8,
              'itemId': 'temporary-wire-id',
              'turnId': 'fixture-turn',
              'ephemeral': true,
              'block_identity': identity,
            }).json,
          ),
        );
      }

      client.rememberSessionHistoryBlocks(scope, [authority(proof)]);
      latePreview(1, proof);
      final next = await accepted.future;
      expect(next.seq, 1);
      expect(next.resyncRequired, isNull);
      expect(next.items, isEmpty);

      client.rememberSessionHistoryBlocks(
        scope,
        [authority(proof)],
        latestScopes: {'fixture-turn': proof['scope']! as String},
      );
      latePreview(2, {...proof, 'scope': 'synthetic_snapshot_002'});
      final foreign = await otherScope.future;
      expect(foreign.seq, 2);
      expect(foreign.resyncRequired, isNull);
      expect(foreign.items, isEmpty);

      final otherBlock = {...proof, 'index': 1};
      client.rememberSessionHistoryBlocks(
        scope.copyWith(historyCacheEpoch: 'expired'),
        [authority(otherBlock)],
      );
      client.rememberSessionHistoryBlocks(
        scope.copyWith(subscriptionId: 'previous-subscription'),
        const [],
        latestScopes: {'fixture-turn': 'synthetic_snapshot_002'},
      );
      latePreview(3, otherBlock);
      final stale = await rejected.future;
      expect(stale.seq, 2);
      expect(stale.resyncRequired, 'text-offset-gap');
    },
  );

  test(
    'silent body aborts and reconnects from applied cursor, awaiting matching ready',
    () async {
      final transport = StreamTransport()..honorAbort = false;
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        streamIdleTimeout: const Duration(milliseconds: 80),
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final sub = client.watchSession('s1').listen(updates.add);
      addTearDown(sub.cancel);
      await eventually(() => transport.streams.isNotEmpty);
      final baseline = snapshot(0, items: [item('retained')]);
      transport.streams[0].add(frame('session-event', baseline.json));
      transport.streams[0].add(
        frame('session-ready', {'cursor': baseline.cursor}),
      );
      await eventually(() => updates.any((v) => v.state.ready));
      await eventually(() => transport.streams.length == 2);
      expect(transport.abortedStreams, contains(0));
      expect(transport.cancelledStreams, contains(0));
      expect(
        transport.requests.last.url.queryParameters['afterCursor'],
        baseline.cursor,
      );
      final disconnect = updates.firstWhere(
        (v) => v.event.type == 'disconnected',
      );
      expect(disconnect.event.data, {'reason': 'stream_idle_timeout'});
      expect(disconnect.state.items.single.id, 'retained');
      expect(disconnect.connected, isFalse);
      expect(disconnect.state.ready, isFalse);
      expect(updates.last.state.ready, isFalse);

      // A cancelled transport can still deliver buffered bytes; they must not
      // update the cursor or regain control eligibility on the replacement.
      transport.streams[0].add(
        frame('session-event', snapshot(50, items: [item('late')]).json),
      );
      transport.streams[1].add(
        frame('session-ready', {'cursor': 'not-applied'}),
      );
      await eventually(() => updates.last.event.type == 'session-ready');
      expect(updates.last.state.ready, isFalse);
      expect(updates.last.state.cursor, baseline.cursor);
      transport.streams[1].add(
        frame('session-ready', {'cursor': baseline.cursor}),
      );
      await eventually(() => updates.last.state.ready);
      expect(updates.last.state.items.single.id, 'retained');
    },
  );

  test(
    'comment heartbeats renew the raw body deadline without emitting frames',
    () async {
      final transport = StreamTransport();
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        streamIdleTimeout: const Duration(milliseconds: 150),
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final sub = client.watchSession('s1').listen(updates.add);
      addTearDown(sub.cancel);
      await eventually(() => transport.streams.isNotEmpty);
      final baseline = snapshot(0);
      transport.streams[0].add(frame('session-event', baseline.json));
      transport.streams[0].add(
        frame('session-ready', {'cursor': baseline.cursor}),
      );
      await eventually(() => updates.any((update) => update.state.ready));
      final updatesBeforeHeartbeats = updates.length;
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        transport.streams[0].add(utf8.encode(': heartbeat\n\n'));
      }
      expect(transport.streams, hasLength(1));
      expect(updates, hasLength(updatesBeforeHeartbeats));
      await eventually(() => transport.streams.length == 2);
      expect(
        updates
            .firstWhere((v) => v.event.type == 'disconnected')
            .event
            .data['reason'],
        'stream_idle_timeout',
      );
    },
  );

  test('empty chunks do not prevent first bytes timeout', () async {
    final transport = StreamTransport()..honorAbort = false;
    final client = AgentKibClient(
      connection: HostConnection.https(
        Uri.parse('https://host.example.invalid'),
      ),
      httpClient: transport,
      streamFirstBytesTimeout: const Duration(milliseconds: 80),
      reconnectDelay: const Duration(milliseconds: 1),
    );
    addTearDown(client.close);
    await client.connect();
    final failed = client.streamAttempts.firstWhere(
      (attempt) => attempt.state == StreamAttemptState.failed,
    );
    final sub = client.watchSession('s1').listen((_) {});
    addTearDown(sub.cancel);
    await eventually(() => transport.streams.isNotEmpty);
    final emptyChunks = Timer.periodic(
      const Duration(milliseconds: 10),
      (_) => transport.streams[0].add([]),
    );
    addTearDown(emptyChunks.cancel);
    await eventually(() => transport.streams.length == 2);
    expect((await failed).reason, 'stream_first_bytes_timeout');
    expect(transport.cancelledStreams, contains(0));
  });

  test(
    'partial UTF-8 bytes renew timeout before the decoder emits an emoji',
    () async {
      final transport = StreamTransport();
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        streamIdleTimeout: const Duration(milliseconds: 250),
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final sub = client.watchSession('s1').listen(updates.add);
      addTearDown(sub.cancel);
      await eventually(() => transport.streams.isNotEmpty);
      transport.streams[0].add(frame('session-event', snapshot(0).json));
      await eventually(() => updates.any((v) => v.state.seq == 0));
      final bytes = frame(
        'session-event',
        envelope('text-delta', 1, {'text': '😀', 'offset': 0}).json,
      );
      final emoji = bytes.indexOf(0xf0);
      expect(emoji, greaterThan(0));
      transport.streams[0].add(bytes.sublist(0, emoji + 1));
      for (var i = 1; i < 4; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        transport.streams[0].add([bytes[emoji + i]]);
      }
      transport.streams[0].add(bytes.sublist(emoji + 4));
      await eventually(() => updates.last.state.seq == 1);
      expect(updates.last.state.streamText, '😀');
      expect(transport.streams, hasLength(1));
    },
  );

  for (final closeClient in [false, true]) {
    test(
      '${closeClient ? 'client close' : 'subscription cancellation'} releases silent body and prevents reconnect',
      () async {
        final transport = StreamTransport()..honorAbort = false;
        final client = AgentKibClient(
          connection: HostConnection.https(
            Uri.parse('https://host.example.invalid'),
          ),
          httpClient: transport,
          streamIdleTimeout: const Duration(milliseconds: 80),
          reconnectDelay: const Duration(milliseconds: 1),
        );
        addTearDown(client.close);
        await client.connect();
        final updates = <ConversationUpdate>[];
        final sub = client.watchSession('s1').listen(updates.add);
        addTearDown(sub.cancel);
        await eventually(() => updates.isNotEmpty);
        if (closeClient) {
          client.close();
        } else {
          await sub.cancel();
        }
        await eventually(() => transport.cancelledStreams.contains(0));
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(transport.streams, hasLength(1));
        expect(updates.map((v) => v.event.type), ['connected']);
      },
    );
  }

  test(
    'late forbidden headers from cancelled grant cannot revoke new access',
    () async {
      final headers = Completer<void>();
      final transport = StreamTransport()
        ..honorAbort = false
        ..nextStreamHeaders = headers
        ..nextStreamStatus = 403;
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final sub = client.watchSession('s1').listen(updates.add);
      addTearDown(sub.cancel);
      await eventually(() => transport.streams.isNotEmpty);
      transport.accessValue = {
        ...fixture('access'),
        'device': {...jsonObject(fixture('access')['device']), 'send': false},
      };
      await client.access();
      headers.complete();
      await eventually(() => transport.streams.length == 2);
      expect(client.accessState!.approved, isTrue);
      expect(client.accessState!.device!.send, isFalse);
      expect(updates.any((v) => v.event.type == 'access-ended'), isFalse);
      expect(transport.cancelledStreams, contains(0));
    },
  );

  test(
    'idle recovery retains uncertain send and only queries its receipt',
    () async {
      final transport = StreamTransport()..loseSendResponse = true;
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        streamIdleTimeout: const Duration(milliseconds: 80),
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      final access = await client.connect();
      final updates = <ConversationUpdate>[];
      final sub = client.watchSession('s1').listen(updates.add);
      addTearDown(sub.cancel);
      await eventually(() => transport.streams.isNotEmpty);
      final baseline = snapshot(0);
      transport.streams[0].add(frame('session-event', baseline.json));
      transport.streams[0].add(
        frame('session-ready', {'cursor': baseline.cursor}),
      );
      await eventually(() => updates.any((update) => update.state.ready));
      final live = await client.live('s1');
      await expectLater(
        client.send(ControlContext.from(access, live), text: 'synthetic'),
        throwsA(apiError('connection_failed', outcome: 'unknown')),
      );
      await eventually(() => transport.streams.length == 2);
      expect(await client.reconcilePending(), hasLength(1));
      expect(
        transport.requests.where((r) => endpoint(r) == 'send'),
        hasLength(1),
      );
      transport.receiptAccepted = true;
      expect(await client.reconcilePending(), isEmpty);
      expect(
        transport.requests.where((r) => endpoint(r) == 'send'),
        hasLength(1),
      );
      expect(
        transport.requests.where((r) => endpoint(r).startsWith('requests/')),
        hasLength(2),
      );
    },
  );

  test(
    'late HTTP live cannot overwrite a newly delivered native baseline even after revision reset',
    () async {
      final transport = StreamTransport();
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final sub = client.watchSession('s1').listen(updates.add);
      addTearDown(sub.cancel);
      await eventually(() => transport.streams.isNotEmpty);
      transport.streams.first.add(frame('session-event', snapshot(0).json));
      await eventually(() => updates.any((v) => v.state.live != null));
      final old = transport.liveReply = Completer<JsonMap>();
      final pending = client.live('s1');
      await eventually(() => endpoint(transport.requests.last) == 'live');
      transport.streams.first.add(
        frame(
          'session-event',
          snapshot(
            0,
            epoch: 'new-owner',
            payload: {
              'live': {...fixture('live'), 'revision': 0},
            },
          ).json,
        ),
      );
      await eventually(() => updates.last.state.epoch == 'new-owner');
      old.complete(fixture('live'));
      expect((await pending).revision, 0);
    },
  );

  test(
    'unavailable disables controls while preserving readable projection',
    () async {
      final transport = StreamTransport();
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final sub = client.watchSession('s1').listen(updates.add);
      addTearDown(sub.cancel);
      await eventually(() => transport.streams.isNotEmpty);
      final initial = snapshot(0, items: [item('retained')]);
      transport.streams.first.add(frame('session-event', initial.json));
      transport.streams.first.add(
        frame('session-ready', {'cursor': initial.cursor}),
      );
      await eventually(() => updates.any((v) => v.state.ready));
      transport.streams.first.add(frame('unavailable', {}));
      await eventually(() => updates.last.event.type == 'unavailable');
      expect(updates.last.connected, isFalse);
      expect(updates.last.state.ready, isFalse);
      expect(updates.last.state.items.single.id, 'retained');
    },
  );

  test(
    'three malformed baseline attempts fail closed without cursor replay',
    () async {
      final transport = StreamTransport();
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      await client.connect();
      final errors = <Object>[];
      final done = Completer<void>();
      client
          .watchSession('s1')
          .listen((_) {}, onError: errors.add, onDone: done.complete);
      for (var i = 0; i < 3; i++) {
        await eventually(() => transport.streams.length > i);
        expect(
          transport.requests.last.url.queryParameters.containsKey(
            'afterCursor',
          ),
          isFalse,
        );
        transport.streams[i].add(
          utf8.encode('event: session-event\ndata: invalid-json\n\n'),
        );
      }
      await done.future.timeout(const Duration(seconds: 1));
      expect(errors.single, apiError('stream_recovery_failed'));
    },
  );

  test(
    'grant change discards later frames buffered from old stream identity',
    () async {
      final transport = StreamTransport();
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final sub = client.watchSession('s1').listen(updates.add);
      addTearDown(sub.cancel);
      await eventually(() => transport.streams.isNotEmpty);
      transport.accessValue = {
        ...fixture('access'),
        'device': {...jsonObject(fixture('access')['device']), 'send': false},
      };
      transport.streams.first.add([
        ...frame('access-changed', {}),
        ...frame(
          'session-event',
          snapshot(0, items: [item('stale-private')]).json,
        ),
      ]);
      await eventually(() => transport.streams.length == 2);
      expect(client.accessState!.device!.send, isFalse);
      expect(updates.every((v) => v.state.items.isEmpty), isTrue);
      expect(
        transport.requests.last.url.queryParameters.containsKey('afterCursor'),
        isFalse,
      );
    },
  );

  test(
    'incremental parser supports CRLF, BOM, comments, multiline and persistent ids',
    () {
      final result = <SseFrame>[];
      final parser = SseParser(result.add);
      for (final part in [
        '\uFEFF:ping\r\nid: cur',
        'sor\r\nevent: test\r\ndata: a\r',
        '\ndata: b\r\n\r\ndata: c\n\nid: bad\u0000id\ndata: d\n\n',
      ]) {
        parser.add(part);
      }
      expect(result.map((v) => v.data), ['a\nb', 'c', 'd']);
      expect(result.map((v) => v.id), ['cursor', 'cursor', 'cursor']);
      expect(result.map((v) => v.event), ['test', 'message', 'message']);
    },
  );

  test('parser bounds cursor, event and data without exposing content', () {
    expect(
      () => SseParser((_) {}).add('id: ${'a' * 4097}\n'),
      throwsFormatException,
    );
    expect(
      () => SseParser((_) {}).add('event: ${'a' * 129}\n'),
      throwsFormatException,
    );
    expect(
      () => SseParser((_) {}, maxBytes: 32).add('data: ${'a' * 33}'),
      throwsFormatException,
    );
  });

  test('UTF-8 network split and UTF-16 parser split retain emoji', () async {
    final bytes = utf8.encode('data: 😀\n\n');
    final frames = <SseFrame>[];
    final parser = SseParser(frames.add);
    await for (final chunk in Stream.fromIterable(
      bytes.map((v) => [v]),
    ).transform(utf8.decoder)) {
      parser.add(chunk);
    }
    expect(frames.single.data, '😀');
    final splitFrames = <SseFrame>[];
    final split = SseParser(splitFrames.add);
    split.add('data: ${String.fromCharCode(0xd83d)}');
    split.add('${String.fromCharCode(0xde00)}\n\n');
    expect(splitFrames.single.data, '😀');
  });

  test(
    'stream reconnect uses applied cursor and gap recovery requests baseline',
    () async {
      final transport = StreamTransport();
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        reconnectDelay: const Duration(milliseconds: 1),
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final sub = client.watchSession('s1').listen(updates.add);
      addTearDown(sub.cancel);
      await eventually(() => transport.streams.isNotEmpty);
      final first = snapshot(0, items: [item('initial')]);
      transport.streams[0].add(frame('session-event', first.json));
      transport.streams[0].add(
        frame('session-ready', {'cursor': first.cursor}),
      );
      await eventually(() => updates.any((v) => v.state.ready));
      await transport.streams[0].close();
      await eventually(() => transport.streams.length == 2);
      expect(
        transport.requests.last.url.queryParameters['afterCursor'],
        first.cursor,
      );
      transport.streams[1].add(
        frame('session-event', envelope('state', 3, {'revision': 8}).json),
      );
      await eventually(() => transport.streams.length == 3);
      expect(
        transport.requests.last.url.queryParameters.containsKey('afterCursor'),
        isFalse,
      );
      expect(
        updates.where((v) => v.state.resyncRequired != null).last.state.cursor,
        first.cursor,
      );
      final fresh = snapshot(4, items: [item('fresh')]);
      transport.streams[2].add(frame('session-event', fresh.json));
      transport.streams[2].add(
        frame('session-ready', {'cursor': fresh.cursor}),
      );
      await eventually(
        () => updates.any((v) => v.state.ready && v.state.seq == 4),
      );
      expect(updates.last.state.items.single.id, 'fresh');
      client.close();
      expect(transport.closed, isTrue);
    },
  );

  test(
    'access-ended stream clears visible state and stops reconnecting',
    () async {
      final transport = StreamTransport();
      final client = AgentKibClient(
        connection: HostConnection.https(
          Uri.parse('https://host.example.invalid'),
        ),
        httpClient: transport,
        reconnectDelay: Duration.zero,
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final done = Completer<void>();
      client.watchSession('s1').listen(updates.add, onDone: done.complete);
      await eventually(() => transport.streams.isNotEmpty);
      transport.streams.first.add(
        frame('session-event', snapshot(0, items: [item('private')]).json),
      );
      transport.streams.first.add(frame('access-ended', {}));
      await done.future.timeout(const Duration(seconds: 1));
      expect(client.accessState!.status, 'ended');
      expect(updates.last.event.type, 'access-ended');
      expect(updates.last.state.items, isEmpty);
      expect(transport.streams, hasLength(1));
    },
  );
}
