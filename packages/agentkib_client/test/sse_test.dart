import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'support.dart';

class StreamTransport extends http.BaseClient {
  final requests = <http.BaseRequest>[];
  final streams = <StreamController<List<int>>>[];
  bool closed = false;
  JsonMap accessValue = fixture('access');
  Completer<JsonMap>? liveReply;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final path = endpoint(request);
    if (path == 'stream') {
      final controller = StreamController<List<int>>();
      streams.add(controller);
      if (request is http.Abortable) {
        unawaited(
          request.abortTrigger?.then((_) {
            if (!controller.isClosed) unawaited(controller.close());
          }),
        );
      }
      return http.StreamedResponse(
        controller.stream,
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    }
    final value = path == 'access'
        ? accessValue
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
