import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/fakes.dart';

Future<void> _until(String description, bool Function() condition) async {
  for (var i = 0; i < 400; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Foreground route recovery timed out waiting for $description');
}

class _Network {
  bool publicOnline = true, lanOnline = true, ready = true;
  bool revoked = false;
  Completer<http.StreamedResponse>? publicAccess;
  Completer<void>? lanAccess;
  final clients = <_Transport>[];
  final requests = <(bool, String, String)>[];
  final changes = StreamController<void>.broadcast();

  JsonMap access(Uri origin) => {
    ...approvedAccess().json,
    if (revoked) 'status': 'ended',
    'directConnection': {
      'version': 1,
      'controlOrigin': origin.origin,
      'previewOrigin': 'https://preview.synthetic.test',
      'candidates': [
        {'address': '192.168.20.5', 'controlPort': 7443, 'previewPort': 7444},
      ],
    },
  };

  _Transport transport(Uri origin, bool lan) {
    final client = _Transport(this, origin, lan);
    clients.add(client);
    return client;
  }

  http.StreamedResponse json(Object value, {int status = 200}) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(value))),
        status,
        headers: {'content-type': 'application/json'},
      );

  int get sessionStreams => clients.fold(
    0,
    (count, client) =>
        count + client.streams.where((stream) => stream.$1.isNotEmpty).length,
  );
  int get lanAccessRequests =>
      requests.where((request) => request == (true, 'GET', 'access')).length;
  int get activeSessionStreams => clients.fold(
    0,
    (count, client) =>
        count +
        client.streams
            .where(
              (stream) =>
                  stream.$1.isNotEmpty &&
                  !stream.$2.isClosed &&
                  stream.$2.hasListener,
            )
            .length,
  );

  void makeReady() {
    ready = true;
    for (final client in clients) {
      for (final stream in client.streams) {
        if (stream.$1.isNotEmpty) client.ready(stream.$1, stream.$2);
      }
    }
  }

  Future<void> close() async {
    for (final client in clients) {
      client.close();
    }
    if (publicAccess != null && !publicAccess!.isCompleted) {
      publicAccess!.complete(json({'error': 'offline'}, status: 503));
    }
    if (lanAccess != null && !lanAccess!.isCompleted) lanAccess!.complete();
    await changes.close();
  }
}

class _Transport extends http.BaseClient {
  _Transport(this.network, this.origin, this.lan);
  final _Network network;
  final Uri origin;
  final bool lan;
  bool closed = false;
  final streams = <(String, StreamController<List<int>>)>[];

  void ready(String session, StreamController<List<int>> stream) {
    if (stream.isClosed) return;
    void add(String type, JsonMap data) =>
        stream.add(utf8.encode('event: $type\ndata: ${jsonEncode(data)}\n\n'));
    // A directory stream reports readiness even when the selected session
    // has not emitted a baseline. The desktop sends a cursor for both.
    if (session.isEmpty) {
      add('session-ready', {'cursor': 'synthetic-catalog-cursor'});
      return;
    }
    if (!network.ready) return;
    add('session-event', {
      'protocolVersion': 2,
      'subscriptionId': 'synthetic-subscription',
      'sessionId': session,
      'runtimeBootId': 'synthetic-runtime',
      'epoch': 1,
      'seq': 0,
      'cursor': 'synthetic-cursor',
      'type': 'snapshot',
      'payload': {'live': idleLive().json, 'items': []},
    });
    add('session-ready', {'cursor': 'synthetic-cursor'});
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path.replaceFirst('/api/web/v1/', '');
    network.requests.add((lan, request.method, path));
    if (!lan && path == 'access' && network.publicAccess != null) {
      // Intentionally ignores cancellation to model an old route's late reply.
      return network.publicAccess!.future;
    }
    if (lan && path == 'access') await network.lanAccess?.future;
    if (closed || !(lan ? network.lanOnline : network.publicOnline)) {
      throw http.ClientException('synthetic offline');
    }
    if (path == 'stream') {
      final session = request.url.queryParameters['sessionId'] ?? '';
      late final StreamController<List<int>> stream;
      stream = StreamController<List<int>>(
        onListen: () => ready(session, stream),
      );
      streams.add((session, stream));
      if (request is http.Abortable) {
        unawaited(
          request.abortTrigger?.then((_) {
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
    await request.finalize().drain<void>();
    return network.json(switch (path) {
      'access' => network.access(origin),
      'catalog' => {
        'sessions': [testSession().json],
        'workspaces': [
          {'id': 'workspace-test', 'name': 'Synthetic'},
        ],
      },
      'events' => {
        'events': [
          {'id': 'history-1', 'kind': 'user-message', 'content': 'Synthetic'},
        ],
      },
      'live' => idleLive().json,
      'codex/capabilities' => {'sessionId': 'session-test', 'features': {}},
      'codex/session-settings' => {'sessionId': 'session-test', 'revision': 1},
      _ => throw StateError('Unexpected request: $path'),
    });
  }

  @override
  void close() {
    closed = true;
    for (final stream in streams) {
      if (!stream.$2.isClosed) unawaited(stream.$2.close());
    }
  }
}

void main() {
  late _Network network;
  late HostRepository host;
  late ConversationController conversation;

  Future<void> start({Duration timeout = const Duration(seconds: 2)}) async {
    network = _Network();
    host = HostRepository(
      MemorySecrets(),
      networkChanges: network.changes.stream,
      clientFactory: (connection, credentials, pending) => AgentKibClient(
        connection: connection,
        credentialStore: credentials,
        pendingStore: pending,
        httpClient: network.transport(connection.baseUri, false),
        enableDirectConnections: true,
        publicHttpClientFactory: () =>
            network.transport(connection.baseUri, false),
        directHttpClientFactory: (_, _) =>
            network.transport(connection.baseUri, true),
        requestTimeout: timeout,
        directProbeTimeout: timeout,
        directRefreshInterval: const Duration(hours: 1),
        reconnectDelay: const Duration(milliseconds: 10),
      ),
    );
    addTearDown(() async {
      host.dispose();
      await network.close();
    });
    await host.connect('https://control.synthetic.test');
    await _until(
      'initial LAN route',
      () => host.routeState == ConnectionRouteState.lan,
    );
    conversation = ConversationController(host, testSession());
    addTearDown(conversation.dispose);
    await conversation.initialize();
    await _until('initial conversation readiness', () => conversation.canSend);
    conversation.updateDraft('synthetic draft');
    conversation.readingPosition.followLatest = false;
    conversation.readingPosition.itemId = 'history-1';
  }

  void background() {
    host.setForeground(false);
    conversation.suspend();
  }

  test(
    'verified LAN resumes without waiting for public and keeps ready gating',
    () async {
      await start();
      background();
      network.publicAccess = Completer<http.StreamedResponse>();
      network.ready = false;
      final first = host.resume();
      await conversation.resume().timeout(const Duration(milliseconds: 600));
      await first.timeout(const Duration(milliseconds: 600));
      expect(network.publicAccess!.isCompleted, false);
      await _until(
        'one active session stream',
        () => network.activeSessionStreams == 1,
      );
      expect(host.routeState, ConnectionRouteState.lan);
      expect(conversation.suspended, false);
      expect(conversation.canSend, false);
      expect(conversation.draftText, 'synthetic draft');
      expect(conversation.readingPosition.itemId, 'history-1');
      network.makeReady();
      await _until(
        'conversation readiness after its baseline',
        () => conversation.canSend,
      );
      network.publicAccess!.complete(
        network.json({'error': 'revoked'}, status: 401),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        host.access!.approved,
        true,
        reason: 'old route cannot revoke a newer verified grant',
      );
      expect(host.routeState, ConnectionRouteState.lan);
      expect(conversation.canSend, true);
      expect(network.activeSessionStreams, 1);
      expect(
        network.requests.where((request) => request.$2 == 'POST'),
        isEmpty,
      );
    },
  );

  test(
    'all offline then network returns resumes the visible conversation automatically',
    () async {
      await start(timeout: const Duration(milliseconds: 100));
      background();
      network.publicOnline = network.lanOnline = false;
      await conversation.resume();
      expect(conversation.suspended, true);
      expect(conversation.draftText, 'synthetic draft');
      expect(conversation.canSend, false);
      network.lanOnline = true;
      network.changes.add(null);
      await _until(
        'visible conversation readiness after reconnect',
        () => conversation.canSend,
      );
      expect(host.routeState, ConnectionRouteState.lan);
      expect(network.activeSessionStreams, 1);
      expect(conversation.draftText, 'synthetic draft');
      expect(
        network.requests.where((request) => request.$2 == 'POST'),
        isEmpty,
      );
    },
  );

  test(
    'background during resume fences a late LAN probe and permits a later resume',
    () async {
      await start();
      background();
      network.publicOnline = false;
      network.lanAccess = Completer<void>();
      final previousProbes = network.lanAccessRequests;
      final attempt = conversation.resume();
      await _until(
        'the delayed LAN probe',
        () => network.lanAccessRequests > previousProbes,
      );
      background();
      network.lanAccess!.complete();
      await attempt;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(host.isForeground, false);
      expect(conversation.suspended, true);
      expect(network.activeSessionStreams, 0);
      expect(conversation.draftText, 'synthetic draft');
      network.lanAccess = null;
      await conversation.resume();
      await _until(
        'conversation readiness after the next resume',
        () => conversation.canSend,
      );
      expect(network.activeSessionStreams, 1);
    },
  );

  test(
    'leaving the conversation while offline does not restart its SSE later',
    () async {
      await start(timeout: const Duration(milliseconds: 100));
      background();
      network.publicOnline = network.lanOnline = false;
      await conversation.resume();
      conversation.suspend(); // ConversationStateStore.release uses this path.
      final before = network.sessionStreams;
      network.lanOnline = true;
      network.changes.add(null);
      await _until(
        'LAN recovery after leaving the conversation',
        () => host.routeState == ConnectionRouteState.lan,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(conversation.suspended, true);
      expect(network.sessionStreams, before);
      expect(network.activeSessionStreams, 0);
    },
  );

  test(
    'revocation on resume clears the draft and never restores controls',
    () async {
      await start();
      background();
      network.revoked = true;
      await conversation.resume();
      expect(host.access!.approved, false);
      expect(conversation.valid, false);
      expect(conversation.draftText, isEmpty);
      expect(conversation.canSend, false);
      expect(network.activeSessionStreams, 0);
    },
  );

  test(
    'switching host during a delayed resume cannot reopen the old conversation',
    () async {
      await start();
      background();
      network.publicOnline = false;
      network.lanAccess = Completer<void>();
      final previousProbes = network.lanAccessRequests;
      final attempt = conversation.resume();
      await _until(
        'the old host LAN probe',
        () => network.lanAccessRequests > previousProbes,
      );
      network.publicOnline = true;
      await host.connect('https://second.synthetic.test');
      network.lanAccess!.complete();
      await attempt;
      expect(host.current!.address, 'https://second.synthetic.test');
      expect(conversation.valid, false);
      expect(conversation.draftText, isEmpty);
      expect(network.activeSessionStreams, 0);
    },
  );
}
