import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/fakes.dart';

Future<void> _until(
  String description,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final elapsed = Stopwatch()..start();
  while (elapsed.elapsed < timeout) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Foreground route recovery timed out waiting for $description');
}

class _Network {
  bool publicOnline = true, lanOnline = true, ready = true;
  bool revoked = false;
  bool readOnly = false;
  String? computerName;
  bool historyUnavailable = false;
  bool dropSendReply = false, acknowledge = false;
  String? sendId;
  final receipts = <String>[];
  Completer<void>? historyRead;
  Completer<http.StreamedResponse>? catalogReply;
  Completer<http.StreamedResponse>? liveReply;
  final failedReads = <String>[];
  bool limitNextCatalog = false;
  bool limitNextLanAccess = false;
  bool lanAccessUnavailable = false;
  Duration? publicHandoverLimitAt;
  bool limitNextPublicStream = false;
  Duration? lanHandoverLimitAt;
  bool limitNextLanStream = false;
  Completer<bool>? lanSessionHandover;
  int candidateCount = 1;
  Completer<void>? secondLan;
  bool lateSecondLanSucceeds = false;
  final sinceLanLimit = Stopwatch();
  Duration? lanLimitAt;
  Duration? nextLanAttempt;
  Completer<http.StreamedResponse>? publicAccess;
  Completer<http.StreamedResponse>? lanAccessReply;
  Completer<void>? lanAccess;
  final clients = <_Transport>[];
  final requests = <(bool, String, String)>[];
  final clock = Stopwatch()..start();
  final accessStarts = <(bool, Duration)>[];
  final directClients = <String>[];
  final changes = StreamController<void>.broadcast();

  JsonMap access(Uri origin) => {
    ...approvedAccess().json,
    if (computerName != null) 'computerName': computerName,
    if (revoked) 'status': 'ended',
    if (readOnly) 'device': {...approvedAccess().device!.json, 'send': false},
    if (origin.scheme == 'http')
      'bearerToken': 'synthetic'
    else if (candidateCount > 0)
      'directConnection': {
        'version': 1,
        'controlOrigin': origin.origin,
        'previewOrigin': 'https://preview.synthetic.test',
        'candidates': [
          for (var i = 0; i < candidateCount; i++)
            {
              'address': '192.168.20.${5 + i}',
              'controlPort': 7443,
              'previewPort': 7444,
            },
        ],
      },
  };

  _Transport transport(Uri origin, bool lan, {bool second = false}) {
    final client = _Transport(this, origin, lan, second);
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
  int reads(String path) => requests
      .where((request) => request.$2 == 'GET' && request.$3 == path)
      .length;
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
    if (lanAccessReply != null && !lanAccessReply!.isCompleted) {
      lanAccessReply!.complete(json({'error': 'offline'}, status: 503));
    }
    if (catalogReply != null && !catalogReply!.isCompleted) {
      catalogReply!.complete(json({'error': 'offline'}, status: 503));
    }
    if (liveReply != null && !liveReply!.isCompleted) {
      liveReply!.complete(json({'error': 'offline'}, status: 503));
    }
    if (lanAccess != null && !lanAccess!.isCompleted) lanAccess!.complete();
    if (historyRead != null && !historyRead!.isCompleted) {
      historyRead!.complete();
    }
    if (secondLan != null && !secondLan!.isCompleted) secondLan!.complete();
    await changes.close();
  }
}

class _Transport extends http.BaseClient {
  _Transport(this.network, this.origin, this.lan, this.second);
  final bool second;
  final _Network network;
  final Uri origin;
  final bool lan;
  bool closed = false, rejectRequests = false;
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
    if (path == 'access') {
      network.accessStarts.add((lan, network.clock.elapsed));
    }
    if (network.dropSendReply && path == 'send' && request.method == 'POST') {
      final body = jsonDecode(await request.finalize().bytesToString());
      network.sendId = body['requestId'] as String;
      throw http.ClientException('synthetic lost reply');
    }
    if (path.startsWith('requests/')) {
      network.receipts.add(path.split('/').last);
      await request.finalize().drain<void>();
      return network.json({
        'found': network.acknowledge,
        if (network.acknowledge) ...{
          'requestId': network.sendId,
          'sessionId': 'session-test',
          'operation': 'send',
          'status': 'accepted',
        },
      });
    }
    if (!lan && path == 'access' && network.publicAccess != null) {
      // Intentionally ignores cancellation to model an old route's late reply.
      return network.publicAccess!.future;
    }
    if (lan && path == 'access') {
      if (network.lanAccessUnavailable) {
        throw http.ClientException('synthetic LAN access unavailable');
      }
      if (second && network.secondLan != null) {
        await network.secondLan!.future;
        if (network.lateSecondLanSucceeds) {
          return network.json(network.access(origin));
        }
        throw http.ClientException('second LAN unavailable');
      }
      if (network.sinceLanLimit.isRunning) {
        network.nextLanAttempt ??= network.sinceLanLimit.elapsed;
      }
      if (network.lanAccessReply case final reply?) return reply.future;
      await network.lanAccess?.future;
      if (network.limitNextLanAccess) {
        network.limitNextLanAccess = false;
        network.lanLimitAt = network.clock.elapsed;
        network.sinceLanLimit.start();
        return http.StreamedResponse(
          const Stream.empty(),
          429,
          headers: {'retry-after': '1'},
        );
      }
    }
    if (closed ||
        rejectRequests ||
        !(lan ? network.lanOnline : network.publicOnline)) {
      throw http.ClientException('synthetic offline');
    }
    if (network.failedReads.isNotEmpty && network.failedReads.first == path) {
      network.failedReads.removeAt(0);
      return network.json({'error': 'offline'}, status: 503);
    }
    if (path == 'catalog' && network.catalogReply != null) {
      return network.catalogReply!.future;
    }
    if (path == 'catalog' && network.limitNextCatalog) {
      network.limitNextCatalog = false;
      return network.json({'error': 'rate_limited'}, status: 429);
    }
    if (path == 'live' && network.liveReply != null) {
      return network.liveReply!.future;
    }
    if (path == 'stream') {
      if (lan ? network.limitNextLanStream : network.limitNextPublicStream) {
        if (lan) {
          network.limitNextLanStream = false;
          network.lanHandoverLimitAt = network.clock.elapsed;
        } else {
          network.limitNextPublicStream = false;
          network.publicHandoverLimitAt = network.clock.elapsed;
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"error":"rate_limited"}')),
          429,
          headers: {'retry-after': '1'},
        );
      }
      final session = request.url.queryParameters['sessionId'] ?? '';
      if (network.lanSessionHandover case final handover?
          when lan && session.isNotEmpty) {
        network.lanSessionHandover = null;
        if (!await handover.future) {
          return http.StreamedResponse(
            const Stream.empty(),
            429,
            headers: {'retry-after': '1'},
          );
        }
      }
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
    if (path == 'events') await network.historyRead?.future;
    await request.finalize().drain<void>();
    return network.json(switch (path) {
      'info' => {
        'protocolVersion': 1,
        'conversationProtocolVersion': 2,
        'transport': 'lan',
        'capabilities': {'read': true, 'send': true, 'approve': true},
      },
      'access' => network.access(origin),
      'catalog' => {
        'sessions': [testSession().json],
        'workspaces': [
          {'id': 'workspace-test', 'name': 'Synthetic'},
        ],
      },
      'events' => {
        if (network.historyUnavailable) 'warnings': ['dsh-history-unavailable'],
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

  Future<void> start({
    Duration timeout = const Duration(seconds: 2),
    Duration? probeTimeout,
    Duration refreshInterval = const Duration(hours: 1),
    Duration rateLimitDelay = const Duration(seconds: 1),
    Duration reconnectDelay = const Duration(milliseconds: 10),
    int candidateCount = 1,
    bool manualLan = false,
    bool holdInitialLan = false,
    bool historyUnavailable = false,
    DateTime Function()? now,
  }) async {
    network = _Network()
      ..historyUnavailable = historyUnavailable
      ..candidateCount = candidateCount;
    if (holdInitialLan) network.lanAccess = Completer<void>();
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
        directHttpClientFactory: (candidate, _) {
          network.directClients.add(candidate.address);
          return network.transport(
            connection.baseUri,
            true,
            second: candidate.address == '192.168.20.6',
          );
        },
        requestTimeout: timeout,
        directProbeTimeout: probeTimeout ?? timeout,
        directRefreshInterval: refreshInterval,
        hostRateLimitDelay: rateLimitDelay,
        reconnectDelay: reconnectDelay,
        now: now,
      ),
    );
    addTearDown(() async {
      host.dispose();
      await network.close();
    });
    await host.connect(
      manualLan ? 'http://192.168.20.5:7443' : 'https://control.synthetic.test',
    );
    if (!manualLan && !holdInitialLan && candidateCount > 0) {
      await _until(
        'initial LAN route',
        () => host.routeState == ConnectionRouteState.lan,
      );
    }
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

  Future<void> startWithDefaultRecovery({
    int candidateCount = 1,
    bool holdInitialLan = false,
    DateTime Function()? now,
    Duration refreshInterval = const Duration(seconds: 30),
  }) => start(
    timeout: const Duration(seconds: 25),
    probeTimeout: const Duration(seconds: 5),
    refreshInterval: refreshInterval,
    rateLimitDelay: const Duration(minutes: 1),
    reconnectDelay: const Duration(seconds: 2),
    candidateCount: candidateCount,
    holdInitialLan: holdInitialLan,
    now: now,
  );

  http.StreamedResponse offline() =>
      network.json({'error': 'offline'}, status: 503);

  http.StreamedResponse rateLimited([int seconds = 1]) => http.StreamedResponse(
    const Stream.empty(),
    429,
    headers: {'retry-after': '$seconds'},
  );

  Future<(_Transport, Completer<http.StreamedResponse>)>
  lanWinsWhileRelayIsPending({
    Duration refreshInterval = const Duration(seconds: 30),
  }) async {
    await startWithDefaultRecovery(
      candidateCount: 2,
      refreshInterval: refreshInterval,
    );
    background();
    final client = host.client!;
    final firstLan = network.lanAccess = Completer<void>();
    final secondLan = network.secondLan = Completer<void>();
    final firstPublic = network.publicAccess =
        Completer<http.StreamedResponse>();
    final before = network.accessStarts.length;
    final resume = conversation.resume(fromLifecycle: true);
    await _until(
      'the three initial probes',
      () => network.accessStarts.length == before + 3,
    );
    final secondPublic = network.publicAccess =
        Completer<http.StreamedResponse>();
    final failure = client.routeFailures.firstWhere(
      (event) => event.route == ConnectionRouteState.public,
    );
    firstPublic.complete(offline());
    await failure.timeout(const Duration(seconds: 1));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    network.limitNextLanAccess = true;
    firstLan.complete();
    await _until(
      'first LAN 429',
      () => client.requestBackoffRemaining > Duration.zero,
    );
    await Future<void>.delayed(
      client.requestBackoffRemaining + const Duration(milliseconds: 150),
    );
    final oldPublic = network.clients.lastWhere((transport) => !transport.lan);
    secondLan.complete();
    await _until('LAN wins before the second relay reply', () {
      return host.routeState == ConnectionRouteState.lan &&
          conversation.canSend;
    });
    await resume;
    expect(network.activeSessionStreams, 1);
    expect(oldPublic.closed, isFalse);
    addTearDown(() {
      if (!secondPublic.isCompleted) secondPublic.complete(offline());
    });
    return (oldPublic, secondPublic);
  }

  test(
    'three brief focus losses keep the verified streams and snapshots',
    () async {
      await start();
      final before = network.requests.length;
      for (var i = 0; i < 3; i++) {
        // The app and the visible page both see resumed, with no hidden/paused.
        await Future.wait([
          host.resume(),
          conversation.resume(fromLifecycle: true),
        ]);
        expect(conversation.canSend, isTrue);
        expect(network.activeSessionStreams, 1);
      }
      expect(network.sessionStreams, 1);
      expect(network.reads('stream'), 2);
      expect(network.reads('catalog'), 1);
      expect(network.reads('events'), 1);
      expect(network.reads('live'), 1);
      expect(network.reads('codex/capabilities'), 1);
      expect(network.requests.skip(before).map((r) => r.$3), [
        'access',
        'access',
        'access',
      ]);
      expect(conversation.draftText, 'synthetic draft');
      expect(conversation.readingPosition.itemId, 'history-1');
    },
  );

  test(
    'refocus 503 clears after a newer directory without reloading healthy SSE',
    () async {
      await start(manualLan: true);
      network.failedReads.add('access');
      await conversation.resume(fromLifecycle: true);
      expect(conversation.error, isA<ApiException>());
      expect(host.catalogIsStale, isTrue);
      expect(network.activeSessionStreams, 1);
      await _until(
        'automatic directory recovery',
        () =>
            !host.catalogIsStale &&
            network.reads('catalog') == 2 &&
            !conversation.resuming,
        timeout: const Duration(seconds: 8),
      );
      expect(conversation.error, isNull);
      expect(conversation.canSend, isTrue);
      expect(network.sessionStreams, 1);
      expect(network.reads('events'), 1);
      expect(network.reads('live'), 1);
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    },
  );

  test(
    'refocus 503 clears on a successful access check without losing unrelated errors',
    () async {
      await start(manualLan: true, historyUnavailable: true);
      network.failedReads.add('access');
      await conversation.resume(fromLifecycle: true);
      expect(conversation.error, isA<ApiException>());
      await conversation.resume(fromLifecycle: true);
      expect(conversation.error, isNull);
      expect(conversation.historyWarnings, ['dsh-history-unavailable']);

      final other = StateError('unrelated operation');
      conversation.error = other;
      network.failedReads.add('access');
      await conversation.resume(fromLifecycle: true);
      await host.refresh(background: true);
      await _until('successful recheck', () => !conversation.resuming);
      expect(conversation.error, same(other));
      expect(conversation.historyWarnings, ['dsh-history-unavailable']);
      expect(network.sessionStreams, 1);
      expect(network.reads('events'), 1);
    },
  );

  test(
    'refocus 503 followed by a grant change requires a new baseline',
    () async {
      await start(manualLan: true);
      network.failedReads.add('access');
      await conversation.resume(fromLifecycle: true);
      network.readOnly = true;
      await host.refresh(background: true);
      await _until('updated grant', () => !conversation.resuming);
      expect(conversation.canSend, isFalse);
      expect(network.reads('events'), 2);
      expect(network.activeSessionStreams, 1);
      expect(conversation.error, isNull);
    },
  );

  test('refocus reloads when permissions change on the same device', () async {
    await start(manualLan: true);
    expect(conversation.canSend, isTrue);
    network.readOnly = true;
    await Future.wait([
      host.resume(),
      conversation.resume(fromLifecycle: true),
    ]);
    expect(host.access!.approved, isTrue);
    expect(conversation.canSend, isFalse);
    expect(network.reads('catalog'), 2);
    expect(network.sessionStreams, 2);
    expect(network.activeSessionStreams, 1);
  });

  test(
    'a changed access snapshot refreshes both baselines even with the same grants',
    () async {
      await start(manualLan: true);
      network.computerName = 'Renamed';
      await conversation.resume(fromLifecycle: true);
      expect(network.reads('catalog'), 2);
      expect(network.reads('events'), 2);
      expect(network.activeSessionStreams, 1);
    },
  );

  test('brief loss of focus still checks for revocation', () async {
    await start(manualLan: true);
    network.revoked = true;
    await Future.wait([
      host.resume(),
      conversation.resume(fromLifecycle: true),
    ]);
    expect(host.access!.approved, isFalse);
    expect(conversation.valid, isFalse);
    expect(conversation.draftText, isEmpty);
    expect(conversation.canSend, isFalse);
    expect(network.sessionStreams, 1);
  });

  test(
    'explicit refresh joining a brief refocus still reads the catalog',
    () async {
      await start();
      network.lanAccess = Completer<void>();
      final resume = host.resume();
      final refresh = host.refresh();
      network.lanAccess!.complete();
      await Future.wait([resume, refresh]);
      expect(network.reads('catalog'), 2);
    },
  );

  for (final refocusFirst in [true, false]) {
    test('concurrent history retry (refocus first: $refocusFirst)', () async {
      await start(historyUnavailable: true);
      expect(conversation.historyWarnings, ['dsh-history-unavailable']);
      final firstAccess = network.lanAccessRequests;
      final access = network.lanAccess = Completer<void>();
      final history = network.historyRead = Completer<void>();
      network.historyUnavailable = false;
      final first = conversation.resume(fromLifecycle: refocusFirst);
      await _until(
        'access check',
        () => network.lanAccessRequests > firstAccess,
      );
      var done = 0;
      final second = conversation.resume(fromLifecycle: !refocusFirst);
      final both = Future.wait([
        first.then((_) => done++),
        second.then((_) => done++),
      ]);
      access.complete();
      await _until(
        'retry or premature completion',
        () => network.reads('events') == 2 || done > 0,
      );
      expect(done, 0);
      history.complete();
      await both;
      expect(done, 2);
      expect(conversation.historyWarnings, isEmpty);
      expect(network.lanAccessRequests, firstAccess + 1);
      expect(network.reads('catalog'), 2);
      expect(network.reads('events'), 2);
      expect(network.activeSessionStreams, 1);
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    });
  }

  for (final recovery in [
    'catalog',
    'receipt',
    'refocus',
    'manual first',
    'leave',
    'switch',
  ]) {
    test('history retry joins a failed refocus: $recovery', () async {
      await start(manualLan: true, historyUnavailable: true);
      final pending = recovery == 'receipt';
      if (pending) {
        network.dropSendReply = true;
        conversation.updateDraft('send once');
        await expectLater(
          conversation.send('send once'),
          throwsA(isA<ApiException>()),
        );
        await _until(
          'initial receipt checks',
          () => network.receipts.length == 2,
        );
        expect(conversation.hasUncertainSend, isTrue);
        conversation.updateDraft('synthetic draft');
      }
      final original = network.reads('access');
      final access = network.publicAccess = Completer<http.StreamedResponse>();
      final manualFirst = recovery == 'manual first';
      final first = conversation.resume(fromLifecycle: !manualFirst);
      await _until('shared access', () => network.reads('access') > original);
      final second = conversation.resume(fromLifecycle: manualFirst);
      network.publicAccess = null;
      access.complete(network.json({'error': 'offline'}, status: 503));
      await Future.wait([first, second]);
      expect(network.reads('access'), original + 1);
      expect(conversation.error, isNotNull);
      expect(conversation.historyWarnings, ['dsh-history-unavailable']);
      expect(network.reads('events'), 1);
      expect(host.catalogIsStale, isTrue);
      network.historyUnavailable = false;
      network.acknowledge = true;
      if (recovery == 'switch') {
        await host.connect('http://192.168.20.7:7443');
        expect(conversation.valid, isFalse);
        expect(network.reads('events'), 1);
        expect(network.activeSessionStreams, 0);
        expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
        return;
      }
      if (recovery == 'leave') conversation.suspend();
      if (recovery == 'refocus') {
        await conversation.resume(fromLifecycle: true);
      } else if (recovery == 'catalog' || pending) {
        await _until(
          'automatic directory retry',
          () => !host.catalogIsStale,
          timeout: const Duration(seconds: 8),
        );
      } else {
        await host.refresh(background: true);
      }
      await _until('settled recovery', () => !conversation.resuming);
      expect(network.reads('catalog'), 2);
      expect(network.reads('access'), original + 2);
      expect(conversation.draftText, 'synthetic draft');
      expect(
        network.requests.where((r) => r.$2 == 'POST'),
        hasLength(pending ? 1 : 0),
      );
      if (recovery == 'leave') {
        expect(conversation.suspended, isTrue);
        expect(network.reads('events'), 1);
        expect(network.activeSessionStreams, 0);
        return;
      }
      expect(network.reads('events'), 2);
      expect(conversation.historyWarnings, isEmpty);
      if (pending) {
        await _until(
          'original receipt only',
          () => !conversation.hasUncertainSend,
        );
        expect(network.receipts, List.filled(4, network.sendId));
      }
      expect(conversation.error, isNull);
      expect(network.activeSessionStreams, 1);
      expect(network.sessionStreams, 1);
      expect(conversation.canSend, isTrue);
      await conversation.resume(fromLifecycle: true);
      expect(network.reads('events'), 2);
      expect(network.receipts, hasLength(pending ? 4 : 0));
      expect(
        network.requests.where((r) => r.$2 == 'POST'),
        hasLength(pending ? 1 : 0),
      );
    });
  }

  test('suspension cancels a history retry joined to a focus check', () async {
    await start(historyUnavailable: true);
    final access = network.lanAccess = Completer<void>();
    final before = network.lanAccessRequests;
    final refocus = conversation.resume(fromLifecycle: true);
    await _until('access check', () => network.lanAccessRequests > before);
    final retry = conversation.resume();
    background();
    access.complete();
    await Future.wait([refocus, retry]);
    expect(network.reads('events'), 1);
    expect(network.activeSessionStreams, 0);
    expect(conversation.suspended, isTrue);
    expect(conversation.draftText, 'synthetic draft');
  });

  for (final later in ['none', 'operation error', 'current page']) {
    test('a successful history retry after HTTP 503 (later: $later)', () async {
      await start(manualLan: true, historyUnavailable: true);
      network.failedReads.add('events');
      await conversation.resume();
      final failure = conversation.error;
      expect(
        failure,
        isA<ApiException>().having((e) => e.statusCode, 'statusCode', 503),
      );
      expect(network.reads('events'), 2);
      expect(conversation.historyWarnings, ['dsh-history-unavailable']);

      network.historyUnavailable = false;
      final history = network.historyRead = Completer<void>();
      final retry = conversation.resume();
      await _until('third history read', () => network.reads('events') == 3);
      expect(conversation.error, same(failure));
      final laterError = StateError('independent operation');
      if (later == 'operation error') conversation.error = laterError;
      final latestGate = Completer<void>();
      Future<ConversationEventPage?>? latest;
      if (later == 'current page') {
        network.historyRead = latestGate;
        latest = conversation.readLatestForReceipt();
        await _until(
          'current history read',
          () => network.reads('events') == 4,
        );
      }
      history.complete();
      await retry;
      if (latest != null) {
        expect(conversation.error, same(failure));
        latestGate.complete();
        expect(await latest, isNotNull);
      }

      expect(
        conversation.error,
        later == 'operation error' ? same(laterError) : isNull,
      );
      expect(conversation.historyWarnings, isEmpty);
      expect(network.reads('events'), latest == null ? 3 : 4);
      expect(network.sessionStreams, 1);
      expect(network.activeSessionStreams, 1);
      expect(conversation.canSend, isTrue);
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    });
  }

  test('rate-limited resume can use LAN when the relay is down', () async {
    await start();
    network.limitNextCatalog = true;
    await expectLater(
      host.refresh(background: true),
      throwsA(isA<ApiException>()),
    );
    background();
    network.publicOnline = false;
    final before = network.lanAccessRequests;
    final resume = conversation.resume(fromLifecycle: true);
    await host.client!.networkChanged();
    expect(network.lanAccessRequests, before);
    await resume;
    await _until('LAN recovery after rate limit', () => conversation.canSend);
    expect(host.routeState, ConnectionRouteState.lan);
    expect(network.lanAccessRequests, before + 1);
    expect(network.activeSessionStreams, 1);
    expect(conversation.draftText, 'synthetic draft');
    expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
  });

  for (final order in ['public first', 'LAN first', 'suspend', 'public wins']) {
    test('LAN 429 during foreground recovery: $order', () async {
      await start(timeout: const Duration(seconds: 6));
      network.limitNextCatalog = true;
      await expectLater(
        host.refresh(background: true),
        throwsA(isA<ApiException>()),
      );
      background();
      final client = host.client!;
      final before = network.lanAccessRequests;
      final public = network.publicAccess = Completer<http.StreamedResponse>();
      final lan = network.lanAccess = Completer<void>();
      network.limitNextLanAccess = true;
      final resume = conversation.resume(fromLifecycle: true);
      await _until(
        'concurrent LAN probe',
        () => network.lanAccessRequests > before,
      );

      Future<void> limitLan() async {
        lan.complete();
        await _until(
          'LAN 429',
          () => client.requestBackoffRemaining > Duration.zero,
        );
      }

      if (order == 'public wins') {
        // The new grant has no direct candidates. Only the stale LAN probe
        // can still return, even though its transport has been closed.
        public.complete(network.json(approvedAccess().json));
        await _until('public session readiness', () => conversation.canSend);
        await limitLan();
      } else {
        if (order == 'LAN first') await limitLan();
        final failure = client.routeFailures.first;
        network.publicAccess = null;
        network.publicOnline = false;
        public.complete(network.json({'error': 'offline'}, status: 503));
        await failure.timeout(const Duration(seconds: 1));
        if (order != 'LAN first') await limitLan();
      }
      if (order == 'suspend') background();
      expect(network.lanAccessRequests, before + 1);
      if (order == 'public wins' || order == 'suspend') {
        await Future<void>.delayed(
          client.requestBackoffRemaining + const Duration(milliseconds: 100),
        );
        expect(network.lanAccessRequests, before + 1);
        expect(network.activeSessionStreams, order == 'public wins' ? 1 : 0);
        expect(conversation.canSend, order == 'public wins');
      } else {
        // The ordinary periodic probe is an hour away. No network event or
        // manual refresh may be needed to beat the foreground timeout.
        await _until(
          'LAN recovery before foreground timeout',
          () => conversation.canSend,
          timeout: const Duration(seconds: 3),
        );
        expect(
          network.nextLanAttempt,
          greaterThanOrEqualTo(const Duration(seconds: 1)),
        );
        expect(host.routeState, ConnectionRouteState.lan);
        expect(network.lanAccessRequests, before + 2);
        expect(network.activeSessionStreams, 1);
      }
      await resume;
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    });
  }

  test(
    'a rate-limited relay can retry while the LAN is still probing',
    () async {
      await start(
        timeout: const Duration(seconds: 25),
        probeTimeout: const Duration(seconds: 5),
        refreshInterval: const Duration(seconds: 30),
      );
      background();
      final lan = network.lanAccess = Completer<void>();
      final relay = network.publicAccess = Completer<http.StreamedResponse>();
      final before = network.requests.length;
      int attempts(bool direct) => network.requests
          .skip(before)
          .where((r) => r == (direct, 'GET', 'access'))
          .length;
      final resume = conversation.resume(fromLifecycle: true);
      await _until(
        'parallel probes',
        () => attempts(true) == 1 && attempts(false) == 1,
      );
      network.publicAccess = null;
      final limited = Stopwatch()..start();
      relay.complete(
        http.StreamedResponse(
          const Stream.empty(),
          429,
          headers: {'retry-after': '1'},
        ),
      );
      await _until(
        'relay retry before LAN finishes',
        () => attempts(false) == 2,
      );
      expect(limited.elapsed, greaterThanOrEqualTo(const Duration(seconds: 1)));
      await _until('usable relay', () => conversation.canSend);
      await resume;
      expect(lan.isCompleted, isFalse);
      expect(host.routeState, ConnectionRouteState.public);
      expect(network.activeSessionStreams, 1);
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    },
  );

  for (final relayLimited in [true, false]) {
    test(
      'relay recovery with a slow LAN and ${relayLimited ? "relay 429" : "LAN 429"}',
      () async {
        final candidates = relayLimited ? 3 : 2;
        await start(
          timeout: const Duration(seconds: 25),
          probeTimeout: const Duration(seconds: 5),
          refreshInterval: const Duration(seconds: 30),
          candidateCount: candidates,
        );
        if (!relayLimited) {
          network.limitNextCatalog = true;
          await expectLater(
            host.refresh(background: true),
            throwsA(isA<ApiException>()),
          );
        }
        background();
        final first = network.lanAccess = Completer<void>();
        final second = network.secondLan = Completer<void>();
        final relay = network.publicAccess = Completer<http.StreamedResponse>();
        final before = network.requests.length;
        final initialAccessCount = network.accessStarts.length;
        final initialDirectClientCount = network.directClients.length;
        int attempts(bool direct) => network.requests
            .skip(before)
            .where((r) => r == (direct, 'GET', 'access'))
            .length;
        final resume = conversation.resume(fromLifecycle: true);
        await _until(
          'three parallel probes',
          () => attempts(true) == 2 && attempts(false) == 1,
        );

        final client = host.client!;
        final limited = network.clock.elapsed;
        network.publicAccess = null;
        if (relayLimited) {
          relay.complete(
            http.StreamedResponse(
              const Stream.empty(),
              429,
              headers: {'retry-after': '1'},
            ),
          );
          await _until(
            'relay 429 applies',
            () => client.requestBackoffRemaining > Duration.zero,
          );
          network.lanOnline = false;
        } else {
          final failed = client.routeFailures.first;
          relay.complete(network.json({'error': 'offline'}, status: 503));
          await failed.timeout(const Duration(seconds: 1));
          network.limitNextLanAccess = true;
        }
        // In the first case A fails after the relay's 429. C is next in the
        // scan, but cannot enter the transport before the deadline.
        first.complete();
        await _until(
          'shared budget is active',
          () => client.requestBackoffRemaining > Duration.zero,
        );
        // The replacement public grant has no candidates. Only the old LAN B
        // can return after the public winner is installed.
        network.candidateCount = 0;
        if (relayLimited) {
          await _until(
            'third candidate considered',
            () => network.directClients
                .skip(initialDirectClientCount)
                .contains('192.168.20.7'),
          );
          expect(attempts(true), 2);
        }
        await _until(
          'public retry before B finishes',
          () => attempts(false) == 2,
        );
        final secondPublic = network.accessStarts
            .skip(initialAccessCount)
            .where((attempt) => !attempt.$1)
            .elementAt(1);
        expect(
          secondPublic.$2 - limited,
          greaterThanOrEqualTo(const Duration(seconds: 1)),
        );
        await _until('public route is usable', () => conversation.canSend);
        await resume;
        expect(second.isCompleted, isFalse);
        expect(attempts(true), 2);
        expect(host.routeState, ConnectionRouteState.public);
        network.lateSecondLanSucceeds = true;
        second.complete();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(attempts(true), 2);
        expect(host.routeState, ConnectionRouteState.public);
        expect(network.activeSessionStreams, 1);
        expect(conversation.draftText, 'synthetic draft');
        expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
      },
    );
  }

  for (final relayRetry in [
    'in flight',
    'in flight after two 429s',
    'fails',
    'both routes fail',
    'wins',
    'background',
  ]) {
    test('LAN retry after the relay wakes: $relayRetry', () async {
      await start(
        timeout: const Duration(seconds: 25),
        probeTimeout: const Duration(seconds: 5),
        refreshInterval: const Duration(seconds: 30),
        rateLimitDelay: const Duration(minutes: 1),
        reconnectDelay: const Duration(seconds: 2),
        candidateCount: 2,
      );
      background();
      final firstLan = network.lanAccess = Completer<void>();
      final secondLan = network.secondLan = Completer<void>();
      final firstPublic = network.publicAccess =
          Completer<http.StreamedResponse>();
      final before = network.accessStarts.length;
      Iterable<Duration> attempts(bool lan) => network.accessStarts
          .skip(before)
          .where((request) => request.$1 == lan)
          .map((request) => request.$2);

      final client = host.client!;
      final resume = conversation.resume(fromLifecycle: true);
      await _until(
        'initial LAN and relay probes',
        () => attempts(true).length == 2 && attempts(false).length == 1,
      );
      final secondPublic = network.publicAccess =
          Completer<http.StreamedResponse>();
      http.StreamedResponse relayOffline() =>
          network.json({'error': 'offline'}, status: 503);
      if (relayRetry == 'in flight after two 429s') {
        firstPublic.complete(
          http.StreamedResponse(
            const Stream.empty(),
            429,
            headers: {'retry-after': '1'},
          ),
        );
        await _until(
          'first relay budget',
          () => client.requestBackoffRemaining > Duration.zero,
        );
      } else {
        final relayFailure = client.routeFailures.firstWhere(
          (event) => event.route == ConnectionRouteState.public,
        );
        firstPublic.complete(relayOffline());
        await relayFailure.timeout(const Duration(seconds: 1));
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
      network.limitNextLanAccess = true;
      firstLan.complete();
      await _until(
        'relay retry reaches transport',
        () => attempts(false).length == 2,
      );
      expect(
        attempts(false).last - network.lanLimitAt!,
        greaterThanOrEqualTo(const Duration(seconds: 1)),
      );
      expect(attempts(true), hasLength(2));
      expect(conversation.canSend, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 150));

      final released = network.clock.elapsed;
      if (relayRetry == 'background') background();
      if (relayRetry == 'wins' || relayRetry == 'background') {
        network.publicAccess = null;
        secondPublic.complete(network.json(approvedAccess().json));
        if (relayRetry == 'wins') {
          await _until(
            'relay wins while B is still held',
            () => conversation.canSend,
          );
          expect(host.routeState, ConnectionRouteState.public);
        }
        network.lateSecondLanSucceeds = true;
        secondLan.complete();
        expect(attempts(true), hasLength(2));
      } else {
        final bothFail = relayRetry == 'both routes fail';
        if (relayRetry == 'fails' || bothFail) {
          final failed = client.routeFailures.firstWhere(
            (event) => event.route == ConnectionRouteState.public,
          );
          secondPublic.complete(relayOffline());
          await failed.timeout(const Duration(seconds: 1));
          expect(attempts(true), hasLength(2));
        }
        if (bothFail) network.lanOnline = false;
        secondLan.complete();
        await _until(
          'LAN retry reaches transport',
          () => attempts(true).length == 3,
          timeout: const Duration(seconds: 1),
        );
        expect(attempts(true).last, greaterThanOrEqualTo(released));
        if (bothFail) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          expect(conversation.canSend, isFalse);
          expect(attempts(true), hasLength(3));
          expect(attempts(false), hasLength(2));
          background();
        } else {
          await _until('LAN ready', () => conversation.canSend);
          expect(host.routeState, ConnectionRouteState.lan);
          if (!secondPublic.isCompleted) {
            // A valid but late reply from P2 must not replace the new route.
            secondPublic.complete(network.json(approvedAccess().json));
          }
        }
      }
      await resume;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final suspended =
          relayRetry == 'background' || relayRetry == 'both routes fail';
      final stayedPublic = relayRetry == 'wins';
      expect(attempts(false), hasLength(2));
      expect(
        attempts(true),
        hasLength(stayedPublic || relayRetry == 'background' ? 2 : 3),
      );
      expect(conversation.canSend, !suspended);
      expect(network.activeSessionStreams, suspended ? 0 : 1);
      if (!suspended) {
        expect(
          host.routeState,
          stayedPublic ? ConnectionRouteState.public : ConnectionRouteState.lan,
        );
      }
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    });
  }

  for (final timing in [
    'LAN date at expiry',
    'LAN date before expiry',
    'LAN cleanup crosses expiry',
    'LAN cleanup before expiry',
    'public date at expiry',
    'public cleanup crosses expiry',
    'public retry fails during LAN cleanup',
    'background during cleanup',
  ]) {
    test('probe refusal retains its deadline wake: $timing', () async {
      final refusedOnLan =
          !timing.startsWith('public date') &&
          !timing.startsWith('public cleanup');
      final withCleanup = timing.contains('cleanup');
      final shortCleanup = timing == 'LAN cleanup before expiry';
      final retryFails = timing == 'public retry fails during LAN cleanup';
      final suspended = timing == 'background during cleanup';
      final delay = withCleanup
          ? const Duration(seconds: 1)
          : timing.endsWith('before expiry')
          ? const Duration(milliseconds: 20)
          : const Duration(microseconds: 1);
      final refusalDate = DateTime.utc(2026, 12, 14, 22);
      await startWithDefaultRecovery(now: () => refusalDate.subtract(delay));
      background();
      final client = host.client!;
      final firstLan = network.lanAccessReply =
          Completer<http.StreamedResponse>();
      final firstPublic = network.publicAccess =
          Completer<http.StreamedResponse>();
      final before = network.accessStarts.length;
      Iterable<Duration> attempts(bool lan) => network.accessStarts
          .skip(before)
          .where((r) => r.$1 == lan)
          .map((r) => r.$2);
      final resume = conversation.resume(fromLifecycle: true);
      await _until(
        'the two initial probes',
        () => attempts(true).length == 1 && attempts(false).length == 1,
      );
      final failed = client.routeFailures.firstWhere(
        (event) =>
            event.route ==
            (refusedOnLan
                ? ConnectionRouteState.public
                : ConnectionRouteState.lan),
      );
      (refusedOnLan ? firstPublic : firstLan).complete(offline());
      await failed.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      network.lanOnline = false;
      network.lanAccessReply = null;
      network.candidateCount = 0;
      final retryPublic = retryFails
          ? Completer<http.StreamedResponse>()
          : null;
      network.publicAccess = retryPublic;

      final cleanup = Completer<void>();
      final cleanupStarted = Completer<void>();
      final responseBody = withCleanup
          ? StreamController<List<int>>(
              onCancel: () {
                cleanupStarted.complete();
                return cleanup.future;
              },
            )
          : null;
      addTearDown(() {
        if (!cleanup.isCompleted) cleanup.complete();
        unawaited(responseBody?.close());
      });
      final refusalAt = network.clock.elapsed;
      (refusedOnLan ? firstLan : firstPublic).complete(
        http.StreamedResponse(
          responseBody?.stream ?? const Stream.empty(),
          429,
          headers: {
            'retry-after': withCleanup ? '1' : 'Mon, 14 Dec 2026 22:00:00 GMT',
          },
        ),
      );
      Duration? cleanupAt;
      if (withCleanup) {
        await cleanupStarted.future.timeout(const Duration(seconds: 1));
        expect(client.requestBackoffRemaining, greaterThan(Duration.zero));
        if (suspended) background();
        await Future<void>.delayed(
          Duration(milliseconds: shortCleanup ? 20 : 1150),
        );
        if (retryPublic != null) {
          await _until(
            'relay retry during LAN cleanup',
            () => attempts(false).length == 2,
          );
          final failedRetry = client.routeFailures.firstWhere(
            (event) => event.route == ConnectionRouteState.public,
          );
          retryPublic.complete(offline());
          await failedRetry.timeout(const Duration(seconds: 1));
        }
        cleanupAt = network.clock.elapsed;
        cleanup.complete();
      }

      if (suspended) {
        expect(attempts(false), hasLength(1));
        expect(attempts(true), hasLength(1));
      } else {
        await _until(
          'relay retry reaches transport',
          () => attempts(false).length == 2,
          timeout: const Duration(seconds: 2),
        );
        expect(attempts(false).last - refusalAt, greaterThanOrEqualTo(delay));
        if (cleanupAt != null && !shortCleanup) {
          if (refusedOnLan) {
            expect(attempts(false).last, lessThan(cleanupAt));
          } else {
            expect(attempts(false).last, greaterThanOrEqualTo(cleanupAt));
          }
        }
        if (retryFails) {
          await _until(
            'LAN retry after releasing its slot',
            () => attempts(true).length == 2,
          );
          await Future<void>.delayed(const Duration(milliseconds: 150));
          expect(attempts(false), hasLength(2));
          expect(conversation.canSend, isFalse);
          background();
        } else {
          await _until('public route is usable', () => conversation.canSend);
          expect(host.routeState, ConnectionRouteState.public);
        }
      }
      await resume;
      expect(attempts(false), hasLength(suspended ? 1 : 2));
      expect(network.activeSessionStreams, suspended || retryFails ? 0 : 1);
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    });
  }

  for (final oldRelayFinished in [false, true]) {
    test(
      'one network change after LAN wins (old relay finished: $oldRelayFinished)',
      () async {
        final (oldPublic, secondPublic) = await lanWinsWhileRelayIsPending();
        if (oldRelayFinished) {
          secondPublic.complete(network.json(approvedAccess().json));
          await _until('old relay finishes', () => oldPublic.closed);
        }
        // Changing the path only makes new LAN requests fail. The old stream
        // remains half-open until the route changes, so it will not wake us.
        await Future<void>.delayed(const Duration(milliseconds: 250));
        network.lanOnline = false;
        network.candidateCount = 0;
        network.publicAccess = null;
        final readsBeforeChange = network.accessStarts.length;
        final signalAt = network.clock.elapsed;
        network.changes.add(null);
        await _until(
          'one network notification reaches the new relay',
          () => host.routeState == ConnectionRouteState.public,
          timeout: const Duration(milliseconds: 1200),
        );
        final checks = network.accessStarts.skip(readsBeforeChange).toList();
        expect(checks.map((request) => request.$1), [true, true, false]);
        expect(
          checks.first.$2 - signalAt,
          greaterThanOrEqualTo(const Duration(milliseconds: 250)),
        );
        expect(
          checks[1].$2 - checks.first.$2,
          greaterThanOrEqualTo(const Duration(milliseconds: 500)),
        );
        if (!oldRelayFinished) {
          expect(secondPublic.isCompleted, isFalse);
          secondPublic.complete(
            network.json({...approvedAccess().json, 'status': 'ended'}),
          );
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        await _until(
          'conversation on the new relay',
          () => conversation.canSend,
        );
        expect(host.routeState, ConnectionRouteState.public);
        expect(host.access!.approved, isTrue);
        expect(network.activeSessionStreams, 1);
        expect(conversation.draftText, 'synthetic draft');
        expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
      },
    );
  }

  test(
    'a new network change uses LAN while an old public network check is held',
    () async {
      await startWithDefaultRecovery(holdInitialLan: true);
      expect(host.routeState, ConnectionRouteState.public);
      final oldCheck = network.publicAccess =
          Completer<http.StreamedResponse>();
      final beforeFirstChange = network.accessStarts.length;
      network.changes.add(null);
      await _until(
        'first public network check',
        () => network.accessStarts.length == beforeFirstChange + 1,
      );
      final checking = network.clients.lastWhere((transport) => !transport.lan);
      network.lanAccess!.complete();
      await _until(
        'LAN wins the handover',
        () => host.routeState == ConnectionRouteState.lan,
      );
      expect(checking.closed, isFalse);
      network.lanAccessUnavailable = true;
      final failures = <ConnectionRouteFailure>[];
      final subscription = host.client!.routeFailures.listen(failures.add);
      addTearDown(subscription.cancel);
      network.candidateCount = 0;
      network.publicAccess = null;
      final beforeSecondChange = network.accessStarts.length;
      // Repeated platform notifications during debounce still yield one check.
      network.changes.add(null);
      network.changes.add(null);
      await _until(
        'relay after checking the LAN',
        () => host.routeState == ConnectionRouteState.public,
        timeout: const Duration(milliseconds: 1200),
      );
      expect(network.accessStarts.skip(beforeSecondChange).map((r) => r.$1), [
        true,
        true,
        false,
      ]);
      expect(
        failures.map((failure) => (failure.route, failure.stage)),
        List.filled(2, (
          ConnectionRouteState.lan,
          ConnectionRouteFailureStage.networkProbe,
        )),
      );
      expect(oldCheck.isCompleted, isFalse);
      oldCheck.complete(
        network.json({...approvedAccess().json, 'status': 'ended'}),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await _until('one usable stream', () => conversation.canSend);
      expect(host.access!.approved, isTrue);
      expect(network.activeSessionStreams, 1);
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    },
  );

  test('a timed-out relay refusal does not create another wake', () async {
    await start(
      timeout: const Duration(seconds: 25),
      probeTimeout: const Duration(milliseconds: 350),
      refreshInterval: const Duration(seconds: 30),
    );
    background();
    final client = host.client!;
    final lan = network.lanAccess = Completer<void>();
    final oldPublic = network.publicAccess = Completer<http.StreamedResponse>();
    final before = network.accessStarts.length;
    int relayAttempts() => network.accessStarts
        .skip(before)
        .where((request) => !request.$1)
        .length;
    final resume = conversation.resume(fromLifecycle: true);
    await _until(
      'initial attempts',
      () => network.accessStarts.length == before + 2,
    );
    final currentPublic = network.publicAccess =
        Completer<http.StreamedResponse>();
    final timeout = client.routeFailures.firstWhere(
      (event) =>
          event.route == ConnectionRouteState.public &&
          event.category == ConnectionRouteFailureCategory.timeout,
    );
    network.lanOnline = false;
    network.limitNextLanAccess = true;
    lan.complete();
    await timeout.timeout(const Duration(seconds: 1));
    await _until(
      'relay after the first budget wait',
      () => relayAttempts() == 2,
    );

    // The old request can still return headers despite the transport abort.
    // Its shared budget is counted but it can no longer defer a recovery.
    oldPublic.complete(
      http.StreamedResponse(
        const Stream.empty(),
        429,
        headers: {'retry-after': '1'},
      ),
    );
    await _until(
      'late refusal is counted',
      () => client.requestBackoffRemaining > Duration.zero,
    );
    final failed = client.routeFailures.firstWhere(
      (event) => event.route == ConnectionRouteState.public,
    );
    currentPublic.complete(offline());
    await failed.timeout(const Duration(seconds: 1));
    await Future<void>.delayed(
      client.requestBackoffRemaining + const Duration(milliseconds: 150),
    );
    expect(relayAttempts(), 2);
    expect(conversation.canSend, isFalse);
    expect(conversation.draftText, 'synthetic draft');
    expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    background();
    await resume;
  });

  for (final refusal in [
    'candidate first',
    'candidate last',
    'finite read',
    'finite last',
  ]) {
    test('a refusal during transport recovery: $refusal', () async {
      final finite = refusal.startsWith('finite');
      await startWithDefaultRecovery(candidateCount: finite ? 1 : 0);
      final client = host.client!;
      final oldRoute = host.routeState;
      final catalog = network.catalogReply = Completer<http.StreamedResponse>();
      final beforeCatalog = network.reads('catalog');
      final beforeAccess = network.accessStarts.length;
      List<Duration> relayReads() => network.accessStarts
          .skip(beforeAccess)
          .where((request) => !request.$1)
          .map((request) => request.$2)
          .toList();
      network.candidateCount = finite ? 0 : 1;
      final candidate = network.lanAccessReply =
          Completer<http.StreamedResponse>();
      final read = expectLater(
        finite ? client.catalog() : host.refresh(),
        throwsA(isA<ApiException>()),
      );
      await _until(
        'catalog GET actually started',
        () => network.reads('catalog') > beforeCatalog,
      );
      network.catalogReply = null;
      final firstRelay = network.publicAccess =
          Completer<http.StreamedResponse>();
      if (finite) {
        network.lanOnline = false;
        await expectLater(
          client.live('session-test'),
          throwsA(isA<ApiException>()),
        );
      } else {
        catalog.completeError(
          http.ClientException('synthetic catalog offline'),
        );
        await read;
        await _until(
          'the first direct candidate',
          () => network.accessStarts.skip(beforeAccess).any((r) => r.$1),
        );
      }

      final previousRelayReads = finite ? 1 : 2;
      await _until(
        'relay recovery started behind the old route',
        () => relayReads().length == previousRelayReads,
      );
      expect(host.routeState, oldRoute);
      expect(network.activeSessionStreams, 1);
      network.publicAccess = null;
      network.candidateCount = 0;
      network.lanAccessReply = null;
      network.lanAccessUnavailable = true;
      final first = !refusal.endsWith('last');
      if (!first) {
        firstRelay.complete(offline());
        await _until('first relay failed', () {
          return host.routeState == ConnectionRouteState.recovering;
        });
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final limitedAt = network.clock.elapsed;
      if (finite) {
        catalog.complete(rateLimited());
        await read;
      } else {
        candidate.complete(rateLimited());
      }
      await _until(
        'current response charged the host budget',
        () => client.requestBackoffRemaining > Duration.zero,
      );
      if (first) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        firstRelay.complete(offline());
      }
      await _until(
        'second relay request after the actual deadline',
        () => relayReads().length > previousRelayReads,
      );
      expect(
        relayReads()[previousRelayReads] - limitedAt,
        greaterThanOrEqualTo(const Duration(seconds: 1)),
      );
      await _until('recovered ready stream', () {
        return host.routeState == ConnectionRouteState.public &&
            conversation.canSend;
      });
      expect(network.activeSessionStreams, 1);
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    });
  }

  for (final phase in ['first in flight', 'retry in flight', 'retry failed']) {
    test('one network notice verifies the current LAN: $phase', () async {
      await startWithDefaultRecovery(
        refreshInterval: const Duration(seconds: 1),
      );
      final client = host.client!;
      final streams = network.sessionStreams;
      final beforeAccess = network.accessStarts.length;
      int relayReads() => network.accessStarts
          .skip(beforeAccess)
          .where((request) => !request.$1)
          .length;
      network.lanOnline = false;
      network.publicOnline = false;
      final firstRelay = network.publicAccess =
          Completer<http.StreamedResponse>();
      await expectLater(
        client.live('session-test'),
        throwsA(isA<ApiException>()),
      );
      await _until('first relay recovery request', () => relayReads() == 1);
      var heldRelay = firstRelay;
      if (phase != 'first in flight') {
        heldRelay = network.publicAccess = Completer<http.StreamedResponse>();
        firstRelay.complete(offline());
        await _until(
          'recovering on the current LAN',
          () => host.routeState == ConnectionRouteState.recovering,
        );
        await _until('periodic relay retry request', () => relayReads() == 2);
      }

      network.publicAccess = null;
      addTearDown(() {
        if (!heldRelay.isCompleted) heldRelay.complete(offline());
      });
      if (phase == 'retry failed') {
        final failure = client.routeFailures.firstWhere(
          (event) => event.route == ConnectionRouteState.public,
        );
        heldRelay.complete(offline());
        await failure.timeout(const Duration(seconds: 1));
      }

      // The one path notice must verify the selected LAN while the public
      // request is still awaiting a reply, just as when it has already failed.
      final lanReads = network.lanAccessRequests;
      network.lanOnline = true;
      network.changes.add(null);
      await _until('selected LAN is verified and usable', () {
        return network.lanAccessRequests > lanReads &&
            host.routeState == ConnectionRouteState.lan &&
            conversation.canSend;
      });

      // The transport returns even if the old request was already cancelled.
      if (!heldRelay.isCompleted) heldRelay.complete(offline());
      await Future<void>.delayed(Duration.zero);
      expect(host.routeState, ConnectionRouteState.lan);
      expect(conversation.canSend, isTrue);
      expect(network.sessionStreams, streams);
      expect(network.activeSessionStreams, 1);
      expect(conversation.draftText, 'synthetic draft');
      expect(
        network.requests.where((request) => request.$2 == 'POST'),
        isEmpty,
      );
    });
  }

  test('transport recovery can be requested during an existing wait', () async {
    await startWithDefaultRecovery();
    final client = host.client!;
    final beforeLive = network.reads('live');
    final beforeAccess = network.accessStarts.length;
    final publicClients = network.clients
        .where((transport) => !transport.lan)
        .length;
    final live = network.liveReply = Completer<http.StreamedResponse>();
    final failedRead = expectLater(
      client.live('session-test'),
      throwsA(isA<ApiException>()),
    );
    await _until(
      'original LAN live GET',
      () => network.reads('live') > beforeLive,
    );
    network.catalogReply = Completer<http.StreamedResponse>()
      ..complete(rateLimited());
    await expectLater(client.catalog(), throwsA(isA<ApiException>()));
    network.catalogReply = null;
    final earliest = network.clock.elapsed + client.requestBackoffRemaining;
    network.lanAccessUnavailable = true;
    network.candidateCount = 0;
    network.liveReply = null;
    live.completeError(http.ClientException('synthetic live offline'));
    await failedRead;
    expect(host.routeState, ConnectionRouteState.lan);
    expect(network.accessStarts, hasLength(beforeAccess));
    await _until('one recovery after the shared wait', () {
      return host.routeState == ConnectionRouteState.public &&
          conversation.canSend;
    });
    final probes = network.accessStarts.skip(beforeAccess);
    expect(probes.every((r) => !r.$1), isTrue);
    expect(
      probes.first.$2,
      greaterThanOrEqualTo(earliest - const Duration(milliseconds: 1)),
    );
    expect(
      network.clients.where((transport) => !transport.lan),
      hasLength(publicClients + 1),
    );
    expect(network.activeSessionStreams, 1);
    expect(conversation.draftText, 'synthetic draft');
    expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
  });

  test(
    'a periodic health check survives a host wait without a path notice',
    () async {
      await startWithDefaultRecovery(
        refreshInterval: const Duration(seconds: 3),
      );
      final client = host.client!;
      final before = network.accessStarts.length;
      network.catalogReply = Completer<http.StreamedResponse>()
        ..complete(rateLimited(4));
      await expectLater(client.catalog(), throwsA(isA<ApiException>()));
      network.catalogReply = null;
      final earliest = network.clock.elapsed + client.requestBackoffRemaining;
      await Future<void>.delayed(client.requestBackoffRemaining);
      await _until(
        'deferred periodic check',
        () => network.accessStarts.length > before,
        timeout: const Duration(milliseconds: 850),
      );
      final check = network.accessStarts.skip(before).single;
      expect(check.$1, isTrue);
      expect(
        check.$2,
        greaterThanOrEqualTo(earliest - const Duration(milliseconds: 1)),
      );
      expect(host.routeState, ConnectionRouteState.lan);
      expect(network.activeSessionStreams, 1);
      expect(conversation.canSend, isTrue);
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    },
  );

  for (final timing in [
    'before first check',
    'before refresh',
    'past refresh',
    'prewarm',
    'suspend',
  ]) {
    test(
      'an old relay refusal preserves the current verification: $timing',
      () async {
        const refresh = Duration(seconds: 3);
        final (_, oldRelay) = await lanWinsWhileRelayIsPending(
          refreshInterval: timing == 'prewarm'
              ? const Duration(seconds: 30)
              : refresh,
        );
        final client = host.client!;
        await Future<void>.delayed(const Duration(milliseconds: 250));
        network.lanAccessUnavailable = true;
        network.candidateCount = 0;
        final replacement = timing == 'prewarm'
            ? Completer<http.StreamedResponse>()
            : null;
        network.publicAccess = replacement;
        final failures = <ConnectionRouteFailure>[];
        final subscription = client.routeFailures.listen(failures.add);
        addTearDown(subscription.cancel);
        final before = network.accessStarts.length;
        final pause = timing == 'past refresh' ? 3 : 1;
        final beforeFirst = timing == 'before first check';
        if (beforeFirst) oldRelay.complete(rateLimited(pause));
        network.changes.add(null);
        if (!beforeFirst) {
          await _until(
            'LAN verification already failed',
            () => failures.any(
              (failure) =>
                  failure.stage == ConnectionRouteFailureStage.networkProbe,
            ),
          );
          if (replacement != null) {
            await _until(
              'new relay already at access',
              () => network.accessStarts.length == before + 3,
            );
          } else {
            // The review reply came 385ms after the network event.
            await Future<void>.delayed(const Duration(milliseconds: 130));
          }
          oldRelay.complete(rateLimited(pause));
        }
        await _until(
          'late relay moved the shared deadline',
          () => client.requestBackoffRemaining > Duration.zero,
        );
        if (timing == 'suspend') {
          background();
          await Future<void>.delayed(
            client.requestBackoffRemaining + const Duration(milliseconds: 150),
          );
          expect(network.accessStarts.skip(before).map((r) => r.$1), [true]);
          expect(network.activeSessionStreams, 0);
          expect(conversation.draftText, 'synthetic draft');
          expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
          return;
        }
        final earliest = network.clock.elapsed + client.requestBackoffRemaining;
        if (replacement != null) {
          network.publicAccess = null;
          replacement.complete(network.json(approvedAccess().json));
        }
        await Future<void>.delayed(client.requestBackoffRemaining);
        await _until(
          'confirmed LAN loss reached the relay after the deadline',
          () =>
              host.routeState == ConnectionRouteState.public &&
              conversation.canSend,
          timeout: const Duration(milliseconds: 1050),
        );
        final reads = network.accessStarts.skip(before).toList();
        expect(reads.map((r) => r.$1), [
          true,
          true,
          false,
          if (replacement != null) false,
        ]);
        expect(
          reads[beforeFirst
                  ? 0
                  : replacement != null
                  ? 3
                  : 1]
              .$2,
          greaterThanOrEqualTo(earliest - const Duration(milliseconds: 1)),
        );
        expect(
          reads[1].$2 - reads[0].$2,
          greaterThanOrEqualTo(const Duration(milliseconds: 500)),
        );
        expect(
          failures.map((failure) => (failure.route, failure.stage)),
          List.filled(2, (
            ConnectionRouteState.lan,
            ConnectionRouteFailureStage.networkProbe,
          )),
        );
        expect(network.activeSessionStreams, 1);
        expect(conversation.draftText, 'synthetic draft');
        expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
      },
    );
  }

  test(
    'a successful access clears the previous LAN verification miss',
    () async {
      await startWithDefaultRecovery();
      final client = host.client!;
      final before = network.accessStarts.length;
      network.lanAccessUnavailable = true;
      await client.networkChanged();
      expect(network.accessStarts.length, before + 1);

      network.lanAccessUnavailable = false;
      final access = network.lanAccessReply =
          Completer<http.StreamedResponse>();
      final verified = client.access();
      await _until('current authorization GET', () {
        return network.accessStarts.length == before + 2;
      });
      network.catalogReply = Completer<http.StreamedResponse>()
        ..complete(rateLimited());
      await expectLater(client.catalog(), throwsA(isA<ApiException>()));
      network.catalogReply = null;
      network.lanAccessUnavailable = true;
      network.lanAccessReply = null;
      access.complete(network.json(network.access(client.connection.baseUri)));
      expect((await verified).approved, isTrue);

      await Future<void>.delayed(
        client.requestBackoffRemaining + const Duration(milliseconds: 180),
      );
      expect(network.accessStarts.skip(before).map((r) => r.$1), [true, true]);
      expect(host.routeState, ConnectionRouteState.lan);
      expect(network.activeSessionStreams, 1);
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    },
  );

  test(
    'a parked relay verification also handles a real transport failure',
    () async {
      await startWithDefaultRecovery(candidateCount: 0);
      final client = host.client!;
      final before = network.accessStarts.length;
      final streams = network.sessionStreams;
      final failures = <ConnectionRouteFailure>[];
      final subscription = client.routeFailures.listen(failures.add);
      addTearDown(subscription.cancel);
      network.publicAccess = Completer<http.StreamedResponse>()
        ..complete(offline());
      await client.networkChanged();
      expect(network.accessStarts.length, before + 1);

      final second = network.publicAccess = Completer<http.StreamedResponse>();
      await _until('second network verification reached the relay', () {
        return network.accessStarts.length == before + 2;
      });
      final beforeLive = network.reads('live');
      final live = network.liveReply = Completer<http.StreamedResponse>();
      final failedLive = expectLater(
        client.live('session-test'),
        throwsA(isA<ApiException>()),
      );
      await _until('existing stream route used for live GET', () {
        return network.reads('live') > beforeLive;
      });
      network.catalogReply = Completer<http.StreamedResponse>()
        ..complete(rateLimited());
      await expectLater(client.catalog(), throwsA(isA<ApiException>()));
      network.catalogReply = null;
      network.publicAccess = null;
      second.complete(offline());
      await _until(
        'two failed network verifications',
        () => failures.length == 2,
      );
      expect(
        failures.map((event) => event.stage),
        List.filled(2, ConnectionRouteFailureStage.networkProbe),
      );
      expect(network.accessStarts.length, before + 2);
      network.liveReply = null;
      live.completeError(http.ClientException('synthetic relay offline'));
      await failedLive;
      expect(client.requestBackoffRemaining, greaterThan(Duration.zero));

      await _until('failed transport replaced after the budget', () {
        return network.sessionStreams > streams &&
            network.activeSessionStreams == 1 &&
            conversation.canSend;
      });
      expect(failures.map((event) => event.stage), [
        ConnectionRouteFailureStage.networkProbe,
        ConnectionRouteFailureStage.networkProbe,
        ConnectionRouteFailureStage.transport,
      ]);
      expect(host.routeState, ConnectionRouteState.public);
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    },
  );

  test(
    'a current handover refusal still wakes recovery after the shared wait',
    () async {
      await startWithDefaultRecovery();
      final client = host.client!;
      expect(network.activeSessionStreams, 1);
      network.lanOnline = false;
      // A failed finite read starts recovery while the old event stream is
      // still present and will need a prepared replacement.
      final public = network.publicAccess = Completer<http.StreamedResponse>();
      final before = network.accessStarts.length;
      await expectLater(client.catalog(), throwsA(isA<ApiException>()));
      await _until(
        'first relay attempt',
        () => network.accessStarts.length > before,
      );
      public.complete(offline());
      await _until(
        'recovering with an old stream',
        () => host.routeState == ConnectionRouteState.recovering,
      );
      expect(network.activeSessionStreams, 1);
      network.publicAccess = null;
      network.candidateCount = 0;
      network.limitNextPublicStream = true;
      network.changes.add(null);
      await _until(
        'new stream refused',
        () => network.publicHandoverLimitAt != null,
      );
      final readsAtRefusal = network.accessStarts.length;
      await _until(
        'relay retries the handover',
        () => host.routeState == ConnectionRouteState.public,
        timeout: const Duration(seconds: 2),
      );
      final nextAccess = network.accessStarts.skip(readsAtRefusal).first;
      expect(nextAccess.$1, isFalse);
      expect(
        nextAccess.$2 - network.publicHandoverLimitAt!,
        greaterThanOrEqualTo(const Duration(seconds: 1)),
      );
      await _until('one healthy stream', () => conversation.canSend);
      expect(network.activeSessionStreams, 1);
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    },
  );

  for (final holdRelay in [false, true]) {
    test(
      'LAN prewarm refusal retries its own route (relay held: $holdRelay)',
      () async {
        await startWithDefaultRecovery(holdInitialLan: true);
        final client = host.client!;
        expect(host.routeState, ConnectionRouteState.public);
        expect(network.activeSessionStreams, 1);
        // Remain on the initial public route until the network notice below.
        final initialLanFailure = client.routeFailures.firstWhere(
          (event) =>
              event.route == ConnectionRouteState.lan &&
              event.stage == ConnectionRouteFailureStage.candidateProbe,
        );
        network.lanOnline = false;
        network.lanAccess!.complete();
        await initialLanFailure.timeout(const Duration(seconds: 1));

        final firstRelay = network.publicAccess =
            Completer<http.StreamedResponse>();
        final before = network.accessStarts.length;
        network.publicOnline = false;
        await expectLater(client.catalog(), throwsA(isA<ApiException>()));
        await _until(
          'first relay recovery request',
          () => network.accessStarts.length > before,
        );
        final relayRetry = network.publicAccess =
            Completer<http.StreamedResponse>();
        firstRelay.complete(offline());
        await _until(
          'recovering with the previous stream',
          () => host.routeState == ConnectionRouteState.recovering,
        );
        expect(network.activeSessionStreams, 1);

        final beforeNotice = network.accessStarts.length;
        network.lanOnline = true;
        network.limitNextLanStream = true;
        network.changes.add(null);
        await _until('LAN prewarm and relay retry started', () {
          return network.lanHandoverLimitAt != null &&
              network.accessStarts
                  .skip(beforeNotice)
                  .any((request) => !request.$1);
        });
        final refusedAt = network.lanHandoverLimitAt!;
        final beforeRetry = network.accessStarts.length;
        network.publicAccess = null;
        addTearDown(() {
          if (!relayRetry.isCompleted) relayRetry.complete(offline());
        });
        if (!holdRelay) relayRetry.complete(offline());

        await _until('LAN is usable after its own prewarm wait', () {
          return host.routeState == ConnectionRouteState.lan &&
              conversation.canSend;
        });
        final nextLan = network.accessStarts
            .skip(beforeRetry)
            .firstWhere((request) => request.$1);
        expect(
          nextLan.$2 - refusedAt,
          greaterThanOrEqualTo(const Duration(seconds: 1)),
        );
        if (!relayRetry.isCompleted) relayRetry.complete(offline());
        await Future<void>.delayed(Duration.zero);
        expect(host.routeState, ConnectionRouteState.lan);
        expect(conversation.canSend, isTrue);
        expect(network.activeSessionStreams, 1);
        expect(conversation.draftText, 'synthetic draft');
        expect(
          network.requests.where((request) => request.$2 == 'POST'),
          isEmpty,
        );
      },
    );
  }

  for (final confirming in [false, true]) {
    for (final refreshWhilePaused in [false, true]) {
      test('a locally blocked refresh preserves LAN verification '
          '(confirming=$confirming, refresh=$refreshWhilePaused)', () async {
        await startWithDefaultRecovery();
        final client = host.client!;
        final failures = <ConnectionRouteFailure>[];
        addTearDown(client.routeFailures.listen(failures.add).cancel);
        final before = network.accessStarts.length;
        if (confirming) {
          network.lanAccessUnavailable = true;
          await client.networkChanged();
          network.lanAccessUnavailable = false;
          expect(failures, hasLength(1));
        }

        final held = network.lanAccessReply =
            Completer<http.StreamedResponse>();
        if (!confirming) network.changes.add(null);
        await _until('LAN verification dispatched', () {
          return network.accessStarts.length == before + (confirming ? 2 : 1);
        });
        expect(network.accessStarts.last.$1, isTrue);
        network.catalogReply = Completer<http.StreamedResponse>()
          ..complete(rateLimited());
        await expectLater(client.catalog(), throwsA(isA<ApiException>()));
        network.catalogReply = null;
        final blockedAt = network.requests.length;
        if (refreshWhilePaused) {
          await expectLater(
            host.refresh(),
            throwsA(
              isA<ApiException>().having(
                (error) => error.code,
                'code',
                'request_budget_paused',
              ),
            ),
          );
        }
        expect(network.requests.length, blockedAt);

        final beforeRetry = network.accessStarts.length;
        network.lanAccessReply = null;
        network.lanAccessUnavailable = true;
        network.candidateCount = 0;
        final refusedAt = network.clock.elapsed;
        held.complete(rateLimited());
        await _until(
          'relay recovered after the same verification phase',
          () =>
              host.routeState == ConnectionRouteState.public &&
              conversation.canSend,
          timeout: const Duration(milliseconds: 2500),
        );
        final retries = network.accessStarts.skip(beforeRetry).toList();
        expect(retries.map((start) => start.$1), [
          if (!confirming) true,
          true,
          false,
        ]);
        expect(
          retries.first.$2 - refusedAt,
          greaterThanOrEqualTo(const Duration(seconds: 1)),
        );
        if (!confirming) {
          expect(
            retries[1].$2 - retries[0].$2,
            greaterThanOrEqualTo(const Duration(milliseconds: 500)),
          );
        }
        expect(
          failures.map((failure) => (failure.route, failure.stage)),
          List.filled(2, (
            ConnectionRouteState.lan,
            ConnectionRouteFailureStage.networkProbe,
          )),
        );
        expect(conversation.draftText, 'synthetic draft');
        expect(network.activeSessionStreams, 1);
        expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
      });
    }
  }

  for (final transportFails in [false, true]) {
    test('an in-flight relay verification observes current pool failure '
        '(fails=$transportFails)', () async {
      await startWithDefaultRecovery(candidateCount: 0);
      final client = host.client!;
      final oldPool = network.clients.first;
      final before = network.accessStarts.length;
      final streams = network.sessionStreams;
      final failures = <ConnectionRouteFailure>[];
      addTearDown(client.routeFailures.listen(failures.add).cancel);
      network.publicAccess = Completer<http.StreamedResponse>()
        ..complete(offline());
      await client.networkChanged();

      final second = network.publicAccess = Completer<http.StreamedResponse>();
      await _until('second relay verification dispatched', () {
        return network.accessStarts.length == before + 2;
      });
      final beforeLive = network.reads('live');
      final live = network.liveReply = Completer<http.StreamedResponse>();
      final rejected = transportFails
          ? expectLater(
              client.live('session-test'),
              throwsA(isA<ApiException>()),
            )
          : null;
      if (transportFails) {
        await _until('live request dispatched on original pool', () {
          return network.reads('live') > beforeLive;
        });
      }
      final checking = network.publicAccess =
          Completer<http.StreamedResponse>();
      second.complete(offline());
      await _until('out-of-band relay request dispatched', () {
        return network.accessStarts.length == before + 3;
      });
      final verifyingPool = network.clients.last;
      if (transportFails) {
        oldPool.rejectRequests = true;
        network.liveReply = null;
        live.completeError(
          http.ClientException('synthetic original pool failure'),
        );
        await rejected;
        await _until('original pool reported transport failure', () {
          return failures.length == 3;
        });
      }
      network.liveReply = null;
      network.publicAccess = null;
      checking.complete(
        network.json(network.access(client.connection.baseUri)),
      );

      await _until(
        'verification settled against the actual pool condition',
        () {
          return transportFails
              ? oldPool.closed &&
                    network.sessionStreams > streams &&
                    conversation.canSend
              : verifyingPool.closed;
        },
      );
      expect(oldPool.closed, transportFails);
      expect(network.sessionStreams > streams, transportFails);
      expect(network.accessStarts.length, before + 3);
      expect(failures.map((failure) => failure.stage), [
        ConnectionRouteFailureStage.networkProbe,
        ConnectionRouteFailureStage.networkProbe,
        if (transportFails) ConnectionRouteFailureStage.transport,
      ]);
      await client.live('session-test');
      expect(conversation.draftText, 'synthetic draft');
      expect(network.activeSessionStreams, 1);
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    });
  }

  for (final lanWins in [false, true]) {
    test('relay replacement remains owed while LAN owns stream preparation '
        '(LAN wins=$lanWins)', () async {
      await startWithDefaultRecovery(candidateCount: 0);
      final client = host.client!;
      final oldPool = network.clients.first;
      final before = network.accessStarts.length;
      List<(bool, Duration)> relayStarts() => network.accessStarts
          .skip(before)
          .where((start) => !start.$1)
          .toList();
      final beforeCatalog = network.reads('catalog');
      final catalog = network.catalogReply = Completer<http.StreamedResponse>();
      final lanPreparation = network.lanSessionHandover = Completer<bool>();
      addTearDown(() {
        if (!lanPreparation.isCompleted) lanPreparation.complete(false);
      });
      network.candidateCount = 1;
      final refresh = expectLater(host.refresh(), throwsA(isA<ApiException>()));
      await _until('LAN session preparation and original catalog request', () {
        return network.lanSessionHandover == null &&
            network.reads('catalog') > beforeCatalog;
      });

      final verified = network.publicAccess =
          Completer<http.StreamedResponse>();
      oldPool.rejectRequests = true;
      network.catalogReply = null;
      catalog.completeError(
        http.ClientException('synthetic original catalog failure'),
      );
      await refresh;
      await _until('forced relay authorization dispatched', () {
        return relayStarts().length == 2;
      });
      final declinedPool = network.clients.lastWhere((pool) => !pool.lan);
      expect(declinedPool.closed, isFalse);
      network.publicAccess = null;
      if (!lanWins) {
        network.candidateCount = 0;
        network.lanAccessUnavailable = true;
      }
      verified.complete(
        network.json(network.access(client.connection.baseUri)),
      );
      await _until('verified relay could not take the occupied slot', () {
        return declinedPool.closed;
      });
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(relayStarts(), hasLength(2));
      expect(oldPool.closed, isFalse);

      final publicPoolsBeforeRelease = network.clients
          .where((pool) => !pool.lan)
          .length;
      final releasedAt = network.clock.elapsed;
      lanPreparation.complete(lanWins);
      if (lanWins) {
        await _until('LAN took ownership', () {
          return host.routeState == ConnectionRouteState.lan &&
              conversation.canSend;
        });
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(relayStarts(), hasLength(2));
      } else {
        await _until('LAN stream refusal charged the shared host budget', () {
          return client.requestBackoffRemaining > Duration.zero;
        });
        await _until('relay installation without another trigger', () {
          return oldPool.closed &&
              host.routeState == ConnectionRouteState.public &&
              conversation.canSend;
        });
        // Confirm only one replacement pool. The installed pool may also
        // get the repository's normal authorization refresh.
        expect(
          network.clients.where((pool) => !pool.lan),
          hasLength(publicPoolsBeforeRelease + 1),
        );
        expect(
          relayStarts()[2].$2 - releasedAt,
          greaterThanOrEqualTo(const Duration(seconds: 1)),
        );
      }
      await client.live('session-test');
      expect(conversation.draftText, 'synthetic draft');
      expect(network.activeSessionStreams, 1);
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    });
  }

  for (final slow in [
    'late relay failure',
    'relay stays hung',
    'second LAN',
    'background',
    'relay wins',
  ]) {
    test('expired backoff with an outstanding probe: $slow', () async {
      final dual = slow == 'second LAN' || slow == 'relay wins';
      await start(
        timeout: const Duration(seconds: 25),
        probeTimeout: const Duration(seconds: 5),
        refreshInterval: const Duration(seconds: 30),
        candidateCount: dual ? 2 : 1,
      );
      network.limitNextCatalog = true;
      await expectLater(
        host.refresh(background: true),
        throwsA(isA<ApiException>()),
      );
      background();
      final before = network.lanAccessRequests;
      final lan = network.lanAccess = Completer<void>();
      final relay = network.publicAccess = Completer<http.StreamedResponse>();
      if (dual) network.secondLan = Completer<void>();
      network.limitNextLanAccess = true;
      final client = host.client!;
      final resume = conversation.resume(fromLifecycle: true);
      final initial = before + (dual ? 2 : 1);
      await _until(
        'parallel candidates',
        () => network.lanAccessRequests == initial,
      );
      void failRelay() {
        network.publicAccess = null;
        network.publicOnline = false;
        relay.complete(network.json({'error': 'offline'}, status: 503));
      }

      if (slow == 'second LAN') {
        final failure = client.routeFailures.first;
        failRelay();
        await failure.timeout(const Duration(seconds: 1));
      }
      lan.complete();
      await _until(
        'second rate limit',
        () => client.requestBackoffRemaining > Duration.zero,
      );
      if (slow == 'background') background();
      if (dual || slow == 'background') {
        await Future<void>.delayed(
          client.requestBackoffRemaining + const Duration(milliseconds: 150),
        );
        expect(client.requestBackoffRemaining, Duration.zero);
        expect(network.lanAccessRequests, initial);
        expect(network.activeSessionStreams, 0);
      }

      if (slow == 'background' || slow == 'relay wins') {
        if (slow == 'relay wins') {
          network.publicAccess = null;
          relay.complete(network.json(approvedAccess().json));
          await _until(
            'public winner while LAN B is held',
            () => conversation.canSend,
          );
          network.lateSecondLanSucceeds = true;
          network.secondLan!.complete();
        } else {
          failRelay();
        }
        await resume;
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(network.lanAccessRequests, initial);
        expect(network.activeSessionStreams, slow == 'background' ? 0 : 1);
        expect(conversation.canSend, slow == 'relay wins');
      } else {
        if (dual) network.secondLan!.complete();
        // The LAN slot and the shared budget determine the transport start.
        // A still-running public probe does not own either.
        await _until(
          'post-budget LAN transport',
          () => network.nextLanAttempt != null,
        );
        expect(
          network.nextLanAttempt,
          greaterThanOrEqualTo(const Duration(seconds: 1)),
        );
        await _until('usable LAN', () => conversation.canSend);
        await resume;
        expect(host.routeState, ConnectionRouteState.lan);
        expect(network.lanAccessRequests, initial + 1);
        expect(network.activeSessionStreams, 1);
        if (!dual) expect(relay.isCompleted, isFalse);
        if (slow == 'late relay failure') {
          failRelay();
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(host.routeState, ConnectionRouteState.lan);
        }
      }
      expect(conversation.draftText, 'synthetic draft');
      expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
    });
  }

  for (final failed in ['access', 'catalog']) {
    test(
      'same-route catalog recovery after failed $failed resumes once',
      () async {
        await start(manualLan: true);
        background();
        network.failedReads.add(failed);
        network.ready = false;
        await conversation.resume(fromLifecycle: true);
        expect(host.catalogIsStale, isTrue);
        expect(conversation.suspended, isTrue);
        expect(network.activeSessionStreams, 0);
        final catalogs = network.reads('catalog');
        if (failed == 'catalog') {
          // Let the background retry run, without a network change or a tap.
          await _until(
            'automatic directory retry',
            () => !host.catalogIsStale && !host.catalogIsCached,
            timeout: const Duration(seconds: 8),
          );
        } else {
          await host.refresh(background: true);
        }
        expect(host.routeRecovery, 0);
        expect(host.catalogIsStale, isFalse);
        await _until(
          'the visible session stream',
          () => network.activeSessionStreams == 1,
        );
        expect(conversation.canSend, isFalse);
        network.makeReady();
        await _until(
          'session after a fresh baseline',
          () => conversation.canSend,
        );
        expect(network.sessionStreams, 2);
        expect(network.reads('catalog'), catalogs + 1);
        expect(network.reads('events'), 2);
        expect(network.reads('live'), 2);
        expect(conversation.draftText, 'synthetic draft');
        expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
      },
    );
  }

  for (final relay in [true, false]) {
    test(
      'two failed catalog reads on HTTPS (relay: $relay) recover without another route event',
      () async {
        await start();
        background();
        network.lanOnline = !relay;
        network.failedReads.addAll(['catalog', 'catalog']);
        await conversation.resume(fromLifecycle: true);
        await _until(
          'second failed read',
          () =>
              network.failedReads.isEmpty &&
              host.catalogIsStale &&
              !conversation.resuming,
        );
        final recovery = host.routeRecovery;
        expect(network.activeSessionStreams, 0);
        expect(network.reads('catalog'), 3);
        await host.refresh(background: true);
        await _until(
          'ready after directory recovery',
          () => conversation.canSend,
        );
        expect(
          host.routeState,
          relay ? ConnectionRouteState.public : ConnectionRouteState.lan,
        );
        expect(host.routeRecovery, recovery);
        expect(network.reads('catalog'), 4);
        expect(network.activeSessionStreams, 1);
        expect(network.sessionStreams, 2);
        expect(conversation.draftText, 'synthetic draft');
        expect(network.requests.where((r) => r.$2 == 'POST'), isEmpty);
      },
    );
  }

  test(
    'a pending catalog invalidation refreshes only the directory on refocus',
    () async {
      await start(manualLan: true);
      final stream = network.clients
          .expand((c) => c.streams)
          .singleWhere((s) => s.$1.isEmpty)
          .$2;
      stream.add(utf8.encode('event: catalog-invalidated\ndata: {}\n\n'));
      await Future<void>.delayed(Duration.zero);
      await Future.wait([
        host.resume(),
        conversation.resume(fromLifecycle: true),
      ]);
      expect(network.reads('catalog'), 2);
      expect(network.sessionStreams, 1);
      expect(network.reads('events'), 1);
      expect(network.reads('live'), 1);
      await conversation.resume(fromLifecycle: true);
      expect(network.reads('catalog'), 2);
    },
  );

  test('same-route refresh cannot resume a released conversation', () async {
    await start(manualLan: true);
    background();
    network.failedReads.add('catalog');
    await conversation.resume(fromLifecycle: true);
    conversation.suspend();
    await host.refresh(background: true);
    expect(host.catalogIsStale, isFalse);
    expect(conversation.suspended, isTrue);
    expect(network.sessionStreams, 1);
    expect(network.activeSessionStreams, 0);
  });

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
