import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

final control = Uri.parse('https://control.synthetic.test');
final preview = Uri.parse('https://preview.synthetic.test');
JsonMap candidate([String address = '192.168.1.10']) => {
  'address': address,
  'controlPort': 7443,
  'previewPort': 7444,
};
JsonMap accessWithDirect({List<JsonMap>? candidates}) => {
  ...fixture('access'),
  'directConnection': {
    'version': 1,
    'controlOrigin': control.origin,
    'previewOrigin': preview.origin,
    'candidates': candidates ?? [candidate()],
  },
};

Future<void> until(bool Function() ready) async {
  for (var i = 0; i < 300; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail('Expected route condition was not reached');
}

class RouteFixture extends http.BaseClient {
  RouteFixture(this.accessValue);
  JsonMap accessValue;
  bool closed = false,
      loseAccess = false,
      loseSend = false,
      loseCatalog = false,
      receiptAccepted = false;
  int streamStatus = 200;
  Completer<void>? accessBarrier, sendBarrier, streamHeaders;
  final requests = <http.BaseRequest>[];
  final streams = <StreamController<List<int>>>[];
  final cancelledStreams = <int>[];
  final closedSignal = Completer<void>();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final path = endpoint(request);
    if (path == 'stream') {
      if (streamStatus != 200) {
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"error":"stream_limit"}')),
          streamStatus,
        );
      }
      final index = streams.length;
      final stream = StreamController<List<int>>(
        onCancel: () => cancelledStreams.add(index),
      );
      streams.add(stream);
      if (request is http.Abortable) {
        unawaited(
          request.abortTrigger?.then((_) {
            if (!stream.isClosed) unawaited(stream.close());
          }),
        );
      }
      await streamHeaders?.future;
      return http.StreamedResponse(
        stream.stream,
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    }
    await request.finalize().drain<void>();
    if (path == 'access' && accessBarrier != null) {
      await Future.any([accessBarrier!.future, closedSignal.future]);
      if (closed) throw http.ClientException('closed');
    }
    if (path == 'access' && loseAccess) {
      throw http.ClientException('synthetic probe loss');
    }
    if (path == 'send') {
      await sendBarrier?.future;
      if (loseSend) throw http.ClientException('synthetic response loss');
    }
    if (path == 'catalog' && loseCatalog) {
      throw http.ClientException('synthetic catalog connection loss');
    }
    final value = path == 'access'
        ? accessValue
        : path == 'live'
        ? fixture('live')
        : path == 'catalog'
        ? fixture('catalog')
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
        : {'accepted': true};
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(value))),
      200,
      headers: {'content-type': 'application/json'},
    );
  }

  @override
  void close() {
    closed = true;
    if (!closedSignal.isCompleted) closedSignal.complete();
    for (final stream in streams) {
      if (!stream.isClosed) unawaited(stream.close());
    }
  }
}

List<int> event(String name, JsonMap json) =>
    utf8.encode('event: $name\ndata: ${jsonEncode(json)}\n\n');

void main() {
  test(
    'candidate capability rejects public, loopback, malformed and mixed origins',
    () {
      for (final address in [
        '127.0.0.1',
        '8.8.8.8',
        '192.168.01.1',
        '::1',
        '10.0.0.256',
      ]) {
        expect(
          () => DirectConnectionCandidate.fromJson(candidate(address)),
          throwsFormatException,
        );
      }
      expect(DirectConnectionCandidate.fromJson(candidate()).controlPort, 7443);
      final value = jsonObject(accessWithDirect()['directConnection']);
      for (final change in [
        {'controlOrigin': 'http://control.synthetic.test'},
        {'previewOrigin': control.origin},
        {'version': 9},
        {
          'candidates': [candidate()..['controlPort'] = 0],
        },
      ]) {
        expect(
          () => DirectConnectionInfo.fromJson({...value, ...change}),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'LAN keeps logical origin, credentials and anonymous preview pools separate',
    () async {
      final public = RouteFixture(accessWithDirect());
      final lan = RouteFixture(accessWithDirect());
      final previewRequests = <http.Request>[];
      final store = MemoryCredentialStore();
      final connection = HostConnection.https(control);
      await store.write(
        connection.storageKey,
        HostCredentials(
          cookies: [
            StoredCookie(
              name: 'ak_web_secure',
              value: 'synthetic',
              host: control.host,
            ),
          ],
        ),
      );
      final client = AgentKibClient(
        connection: connection,
        httpClient: public,
        credentialStore: store,
        enableDirectConnections: true,
        publicHttpClientFactory: () => RouteFixture(accessWithDirect()),
        directHttpClientFactory: (_, isPreview) => isPreview
            ? MockClient((request) async {
                previewRequests.add(request);
                return http.Response('image', 200);
              })
            : lan,
      );
      addTearDown(client.close);
      await client.connect();
      await until(() => client.routeState == ConnectionRouteState.lan);
      await client.catalog();
      expect(client.connection.storageKey, connection.storageKey);
      expect(client.connection.isLan, false);
      expect(lan.requests.last.url.origin, control.origin);
      expect(lan.requests.last.headers['Cookie'], 'ak_web_secure=synthetic');
      expect(lan.requests.last.headers['Origin'], control.origin);
      final content = client.createPreviewHttpClient();
      expect(await content.read(preview.resolve('/p/test/file.png')), 'image');
      expect(previewRequests.single.headers.containsKey('cookie'), false);
      expect(
        previewRequests.single.headers.containsKey('authorization'),
        false,
      );
      await expectLater(
        content.get(control),
        throwsA(isA<http.ClientException>()),
      );
      await expectLater(
        content.get(preview, headers: {'Cookie': 'bad'}),
        throwsA(isA<http.ClientException>()),
      );
      content.close();
      expect(lan.closed, false);
      await client.catalog();
    },
  );

  test(
    'response loss switches route, retains one request and never repeats POST',
    () async {
      final public = RouteFixture(accessWithDirect());
      final fallback = RouteFixture(accessWithDirect())..receiptAccepted = true;
      final lan = RouteFixture(accessWithDirect())..loseSend = true;
      var probes = 0;
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: public,
        enableDirectConnections: true,
        publicHttpClientFactory: () => fallback,
        directHttpClientFactory: (_, _) {
          probes++;
          return lan;
        },
      );
      addTearDown(client.close);
      final access = await client.connect();
      await until(() => client.routeState == ConnectionRouteState.lan);
      final context = ControlContext.from(access, await client.live('s1'));
      await expectLater(
        client.send(context, text: 'synthetic'),
        throwsA(apiError('connection_failed', outcome: 'unknown')),
      );
      await until(() => client.routeState == ConnectionRouteState.public);
      expect(await client.pendingControls(), hasLength(1));
      expect(lan.requests.where((r) => r.method == 'POST'), hasLength(1));
      expect(fallback.requests.where((r) => r.method == 'POST'), isEmpty);
      expect(probes, 1, reason: 'failed LAN remains in cooldown');
      expect(await client.reconcilePending(), isEmpty);
      expect(
        fallback.requests.where((r) => endpoint(r).startsWith('requests/')),
        hasLength(1),
      );
    },
  );

  for (final phase in ['headers', 'body']) {
    test(
      'retired preview $phase error cannot fail a reused candidate route',
      () async {
        final started = Completer<void>();
        final delayed = Completer<http.StreamedResponse>();
        final body = StreamController<List<int>>(
          onListen: () {
            if (!started.isCompleted) started.complete();
          },
        );
        var previewPools = 0, failures = 0, previewFailures = 0;
        var failCurrent = false;
        final owner = RoutedHostHttpClient(
          controlOrigin: control,
          publicClient: MockClient((_) async => http.Response('public', 200)),
          publicFactory: () =>
              MockClient((_) async => http.Response('public', 200)),
          directFactory: (_, isPreview) {
            if (!isPreview) {
              return MockClient((_) async => http.Response('control', 200));
            }
            if (++previewPools == 1) {
              return MockClient.streaming((_, requestBody) async {
                await requestBody.drain<void>();
                if (phase == 'headers') {
                  started.complete();
                  return delayed.future;
                }
                return http.StreamedResponse(body.stream, 200);
              });
            }
            return MockClient((_) async {
              if (failCurrent) {
                throw http.ClientException('current preview failed');
              }
              return http.Response('current', 200);
            });
          },
          onFailure: (_) => failures++,
          onPreviewFailure: () => previewFailures++,
        )..previewOrigin = preview;
        addTearDown(owner.close);
        final route = DirectConnectionCandidate.fromJson(candidate());
        owner.select(route);
        final content = owner.createPreviewClient();
        addTearDown(content.close);
        final oldRequest = content.read(preview.resolve('/p/old/file.png'));
        final outcome = expectLater(
          oldRequest,
          throwsA(isA<http.ClientException>()),
        );
        await started.future;
        owner.select(null);
        owner.select(route);
        expect(
          await content.read(preview.resolve('/p/current/file.png')),
          'current',
        );
        if (phase == 'headers') {
          delayed.completeError(http.ClientException('retired preview failed'));
        } else {
          body.addError(http.ClientException('retired preview failed'));
          await body.close();
        }
        await outcome;
        expect(
          previewFailures,
          0,
          reason: 'same candidate has a different route generation',
        );
        failCurrent = true;
        await expectLater(
          content.read(preview.resolve('/p/current/file.png')),
          throwsA(isA<http.ClientException>()),
        );
        expect(
          previewFailures,
          1,
          reason: 'current preview pool still reports physical failures',
        );
        expect(failures, 0, reason: 'preview failure stays a path hint');
      },
    );
  }

  test(
    'cached LAN recovery can fail again while old public access is still pending',
    () async {
      final original = accessWithDirect();
      final public = RouteFixture(original);
      final blockedPublic = RouteFixture(original)
        ..accessBarrier = Completer<void>();
      final fallback = RouteFixture(original);
      final lan = RouteFixture(original);
      var probes = 0, publicPools = 0;
      var now = DateTime.utc(2026, 1, 1);
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: public,
        enableDirectConnections: true,
        requestTimeout: const Duration(seconds: 2),
        now: () => now,
        directHttpClientFactory: (_, _) => ++probes == 1
            ? RouteFixture({...original, 'bootId': 'obsolete'})
            : lan,
        publicHttpClientFactory: () =>
            ++publicPools == 1 ? blockedPublic : fallback,
      );
      addTearDown(client.close);
      await client.connect();
      await until(() => probes == 1);
      // Let the initial mismatched probe finish without selecting LAN.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Recovery may reuse the cached locator after its rejection cools down.
      now = now.add(const Duration(seconds: 30));
      public.loseCatalog = true;
      await expectLater(
        client.catalog(),
        throwsA(apiError('connection_failed')),
      );
      await until(() => client.routeState == ConnectionRouteState.lan);
      expect(blockedPublic.requests.any((r) => endpoint(r) == 'access'), true);
      expect(blockedPublic.accessBarrier!.isCompleted, false);
      lan.loseCatalog = true;
      await expectLater(
        client.catalog(),
        throwsA(apiError('connection_failed')),
      );
      await until(() => client.routeState == ConnectionRouteState.public);
      expect(publicPools, 2);
      expect(lan.closed, true);
      expect(
        blockedPublic.accessBarrier!.isCompleted,
        false,
        reason: 'second recovery cannot wait for the abandoned public read',
      );
      expect((await client.catalog()).sessions, isNotEmpty);
    },
  );

  test(
    'planned switch lets an already dispatched control complete on old pool',
    () async {
      final barrier = Completer<void>();
      final public = RouteFixture(accessWithDirect())
        ..sendBarrier = Completer<void>();
      final lan = RouteFixture(accessWithDirect())..accessBarrier = barrier;
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: public,
        enableDirectConnections: true,
        directHttpClientFactory: (_, _) => lan,
      );
      addTearDown(client.close);
      final access = await client.connect();
      final context = ControlContext.from(access, await client.live('s1'));
      final operation = client.send(context, text: 'synthetic');
      await until(() => public.requests.any((r) => endpoint(r) == 'send'));
      barrier.complete();
      await until(() => client.routeState == ConnectionRouteState.lan);
      expect(public.closed, false);
      public.sendBarrier!.complete();
      expect((await operation).accepted, true);
      expect(await client.pendingControls(), isEmpty);
      expect(public.closed, true);
      expect(lan.requests.any((r) => endpoint(r) == 'send'), false);
    },
  );

  test(
    'SSE route handover keeps the old stream until the replacement is ready',
    () async {
      final public = RouteFixture(accessWithDirect());
      final lan = RouteFixture(accessWithDirect())
        ..accessBarrier = Completer<void>()
        ..streamHeaders = Completer<void>();
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: public,
        enableDirectConnections: true,
        directHttpClientFactory: (_, _) => lan,
        reconnectDelay: const Duration(seconds: 20),
      );
      addTearDown(client.close);
      final access = await client.connect();
      final updates = <ConversationUpdate>[];
      final sub = client.watchSession('s1').listen(updates.add);
      addTearDown(sub.cancel);
      await until(() => public.streams.isNotEmpty);
      final baseline = snapshot(0, items: [item('kept')]);
      public.streams.single.add(event('session-event', baseline.json));
      public.streams.single.add(
        event('session-ready', {'cursor': baseline.cursor}),
      );
      await until(() => updates.isNotEmpty && updates.last.state.ready);
      lan.accessBarrier!.complete();
      await until(() => lan.streams.isNotEmpty);
      expect(client.routeState, ConnectionRouteState.public);
      expect(public.cancelledStreams, isEmpty);
      expect(updates.last.state.ready, true);
      lan.streamHeaders!.complete();
      expect(
        lan.requests.last.url.queryParameters['afterCursor'],
        baseline.cursor,
      );
      expect(updates.last.state.items.single.id, 'kept');
      final context = ControlContext.from(
        access,
        LiveState.fromJson(fixture('live')),
      );
      lan.streams.single.add(event('session-ready', {'cursor': 'wrong'}));
      await Future<void>.delayed(Duration.zero);
      expect(client.routeState, ConnectionRouteState.public);
      expect(public.cancelledStreams, isEmpty);
      expect(updates.last.state.ready, true);
      expect(
        (await client.send(context, text: 'while verifying')).accepted,
        true,
      );
      lan.streams.single.add(
        event('session-ready', {'cursor': baseline.cursor}),
      );
      await until(() => public.cancelledStreams.isNotEmpty);
      expect(public.cancelledStreams, [0]);
      await until(() => updates.last.state.ready);
      expect((await client.send(context, text: 'ready')).accepted, true);
      expect(lan.streams, hasLength(1), reason: 'reuses the prepared stream');
    },
  );

  test(
    'probes have concurrency two, timeout, cooldown and cancellation',
    () async {
      final values = [for (var i = 1; i <= 4; i++) candidate('192.168.1.$i')];
      final access = accessWithDirect(candidates: values);
      final probes = <RouteFixture>[];
      var maximum = 0;
      var now = DateTime.utc(2026, 1, 1);
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: RouteFixture(access),
        enableDirectConnections: true,
        directProbeTimeout: const Duration(milliseconds: 20),
        directRefreshInterval: const Duration(milliseconds: 100),
        now: () => now,
        publicHttpClientFactory: () => RouteFixture(access),
        directHttpClientFactory: (_, _) {
          final probe = RouteFixture(access)..accessBarrier = Completer<void>();
          probes.add(probe);
          final active = probes.where((p) => !p.closed).length;
          if (active > maximum) maximum = active;
          return probe;
        },
      );
      addTearDown(client.close);
      await client.connect();
      await until(() => probes.length == 4 && probes.every((p) => p.closed));
      expect(maximum, 2);
      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(
        probes,
        hasLength(4),
        reason: 'cooldown is not reset by periodic reads',
      );
      now = now.add(const Duration(seconds: 30));
      final changed = client.networkChanged();
      await until(() => probes.length > 4);
      client.setForeground(false);
      await changed;
      expect(probes.every((p) => p.closed), true);
      final count = probes.length;
      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(probes.length, count);
    },
  );

  test(
    'different boot or device probe cannot replace authenticated route',
    () async {
      final access = accessWithDirect();
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: RouteFixture(access),
        enableDirectConnections: true,
        directHttpClientFactory: (_, _) =>
            RouteFixture({...access, 'bootId': 'other'}),
      );
      addTearDown(client.close);
      await client.connect();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(client.routeState, ConnectionRouteState.public);
      expect(client.accessState!.bootId, fixture('access')['bootId']);
    },
  );

  for (final mismatch in ['authorization', 'boot', 'device', 'protocol']) {
    test(
      'rejected $mismatch probe stays in cooldown across network hints',
      () async {
        final access = accessWithDirect();
        final rejected = {
          ...access,
          ...switch (mismatch) {
            'authorization' => {'status': 'ended'},
            'boot' => {'bootId': 'other-boot'},
            'device' => {
              'device': {...jsonObject(access['device']), 'id': 'other-device'},
            },
            _ => {'protocolVersion': 99},
          },
        };
        var now = DateTime.utc(2026, 1, 1);
        final probes = <RouteFixture>[];
        final client = AgentKibClient(
          connection: HostConnection.https(control),
          httpClient: RouteFixture(access),
          enableDirectConnections: true,
          now: () => now,
          directRefreshInterval: const Duration(hours: 1),
          publicHttpClientFactory: () => RouteFixture(access),
          directHttpClientFactory: (_, _) {
            final probe = RouteFixture(rejected);
            probes.add(probe);
            return probe;
          },
        );
        addTearDown(client.close);
        await client.connect();
        await until(() => probes.length == 1 && probes.single.closed);

        now = now.add(const Duration(seconds: 29));
        await client.access();
        await Future<void>.delayed(Duration.zero);
        expect(
          probes,
          hasLength(1),
          reason: 'safe access reads retain cooldown',
        );
        expect(client.routeState, ConnectionRouteState.public);
        expect(sameJson(client.accessState!.json, access), true);

        now = now.add(const Duration(seconds: 1));
        await client.access();
        await until(() => probes.length == 2 && probes.last.closed);
        expect(client.routeState, ConnectionRouteState.public);

        await client.networkChanged();
        expect(
          probes,
          hasLength(2),
          reason: 'path hints do not bypass cooldown',
        );
        now = now.add(const Duration(seconds: 30));
        await client.networkChanged();
        await until(() => probes.length == 3 && probes.last.closed);
        expect(client.routeState, ConnectionRouteState.public);
        expect(sameJson(client.accessState!.json, access), true);
      },
    );
  }

  test(
    'late rejected probe does not cool down a newer authorized probe',
    () async {
      final access = accessWithDirect();
      final first = Completer<http.Response>();
      final second = Completer<http.Response>();
      var probes = 0;
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: RouteFixture(access),
        enableDirectConnections: true,
        directRefreshInterval: const Duration(hours: 1),
        directHttpClientFactory: (_, _) {
          final probe = ++probes;
          return MockClient(
            (_) => switch (probe) {
              1 => first.future,
              2 => second.future,
              _ => Future.value(response(access)),
            },
          );
        },
      );
      addTearDown(() {
        client.close();
        if (!second.isCompleted) second.complete(response(access));
      });
      await client.connect();
      await until(() => probes == 1);
      await client
          .access(); // Cancels the first probe and validates a new grant.
      await until(() => probes == 2);
      first.complete(response({...access, 'bootId': 'superseded-boot'}));
      await Future<void>.delayed(Duration.zero);
      await client.access();
      await until(() => client.routeState == ConnectionRouteState.lan);
      expect(probes, 3, reason: 'cancelled results cannot impose a cooldown');
    },
  );

  test(
    'artifact source revision and bundle manifest keep distinct identities',
    () {
      final ticket = ArtifactTicket.fromJson({
        'sourceRevision': 'file-revision',
        'revision': 'bundle-revision',
        'manifest': [
          {'path': 'assets/a.js', 'mime': 'text/javascript', 'size': 12},
        ],
      });
      expect(ticket.sourceRevision, 'file-revision');
      expect(ticket.revision, 'bundle-revision');
      expect(ticket.manifest!.single.path, 'assets/a.js');
      expect(ticket.manifest!.single.size, 12);
      expect(ArtifactTicket.fromJson({}).manifest, null);
    },
  );

  test(
    'network event storm probes once without interrupting healthy SSE or POST',
    () async {
      final public = RouteFixture(accessWithDirect());
      final lan = RouteFixture(accessWithDirect())
        ..sendBarrier = Completer<void>();
      final probes = <RouteFixture>[];
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: public,
        enableDirectConnections: true,
        directHttpClientFactory: (_, _) {
          final value = probes.isEmpty ? lan : RouteFixture(accessWithDirect());
          probes.add(value);
          return value;
        },
      );
      addTearDown(client.close);
      final access = await client.connect();
      await until(() => client.routeState == ConnectionRouteState.lan);
      final updates = <ConversationUpdate>[];
      final subscription = client.watchSession('s1').listen(updates.add);
      addTearDown(subscription.cancel);
      await until(() => lan.streams.isNotEmpty);
      final baseline = snapshot(0);
      lan.streams.single.add(event('session-event', baseline.json));
      lan.streams.single.add(
        event('session-ready', {'cursor': baseline.cursor}),
      );
      await until(() => updates.isNotEmpty && updates.last.state.ready);
      final operation = client.send(
        ControlContext.from(access, LiveState.fromJson(fixture('live'))),
        text: 'synthetic',
      );
      await until(() => lan.requests.any((r) => endpoint(r) == 'send'));
      final callbacks = [for (var i = 0; i < 12; i++) client.networkChanged()];
      await Future.wait(callbacks);
      expect(probes, hasLength(2), reason: 'one initial and one health probe');
      expect(lan.closed, false);
      expect(lan.cancelledStreams, isEmpty);
      expect(lan.streams, hasLength(1));
      expect(updates.last.state.ready, true);
      expect(client.routeState, ConnectionRouteState.lan);
      lan.sendBarrier!.complete();
      expect((await operation).accepted, true);
      expect(lan.requests.where((r) => r.method == 'POST'), hasLength(1));
    },
  );

  test('one failed network probe keeps the working LAN SSE and POST', () async {
    final accessJson = accessWithDirect();
    final public = RouteFixture(accessJson);
    final lan = RouteFixture(accessJson)..sendBarrier = Completer<void>();
    final failedProbe = RouteFixture(accessJson)..loseAccess = true;
    var candidates = 0, fallbackPools = 0;
    final client = AgentKibClient(
      connection: HostConnection.https(control),
      httpClient: public,
      enableDirectConnections: true,
      directRefreshInterval: const Duration(hours: 1),
      directHttpClientFactory: (_, _) => ++candidates == 1 ? lan : failedProbe,
      publicHttpClientFactory: () {
        fallbackPools++;
        return RouteFixture(accessJson);
      },
    );
    addTearDown(client.close);
    final access = await client.connect();
    await until(() => client.routeState == ConnectionRouteState.lan);
    final updates = <ConversationUpdate>[];
    final subscription = client.watchSession('s1').listen(updates.add);
    addTearDown(subscription.cancel);
    await until(() => lan.streams.isNotEmpty);
    final baseline = snapshot(0);
    lan.streams.single.add(event('session-event', baseline.json));
    lan.streams.single.add(event('session-ready', {'cursor': baseline.cursor}));
    await until(() => updates.isNotEmpty && updates.last.state.ready);
    final operation = client.send(
      ControlContext.from(access, LiveState.fromJson(fixture('live'))),
      text: 'synthetic',
    );
    await until(
      () => lan.requests.any((request) => endpoint(request) == 'send'),
    );
    await client.networkChanged();
    expect(failedProbe.closed, true);
    expect(fallbackPools, 0);
    expect(client.routeState, ConnectionRouteState.lan);
    expect(lan.cancelledStreams, isEmpty);
    expect(updates.last.state.ready, true);
    lan.sendBarrier!.complete();
    expect((await operation).accepted, true);
    expect(
      lan.requests.where((request) => request.method == 'POST'),
      hasLength(1),
    );
  });

  test(
    'a public route verified again after two probe misses stays open',
    () async {
      final access = fixture('access');
      final public = RouteFixture(access);
      final probes = <RouteFixture>[];
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: public,
        enableDirectConnections: true,
        directRefreshInterval: const Duration(hours: 1),
        publicHttpClientFactory: () {
          final probe = RouteFixture(access)..loseAccess = probes.length < 2;
          probes.add(probe);
          return probe;
        },
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final subscription = client.watchSession('s1').listen(updates.add);
      addTearDown(subscription.cancel);
      await until(() => public.streams.isNotEmpty);
      final baseline = snapshot(0);
      public.streams.single.add(event('session-event', baseline.json));
      public.streams.single.add(
        event('session-ready', {'cursor': baseline.cursor}),
      );
      await until(() => updates.isNotEmpty && updates.last.state.ready);
      await client.networkChanged();
      await until(() => probes.length == 3 && probes.last.closed);
      expect(client.routeState, ConnectionRouteState.public);
      expect(public.closed, false);
      expect(public.cancelledStreams, isEmpty);
      expect(probes.last.streams, isEmpty);
      expect(updates.last.state.ready, true);
    },
  );

  test(
    'an overlapping stream refusal leaves the ready route and stream intact',
    () async {
      final public = RouteFixture(accessWithDirect());
      final lan = RouteFixture(accessWithDirect())
        ..accessBarrier = Completer<void>()
        ..streamStatus = 429;
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: public,
        enableDirectConnections: true,
        directRefreshInterval: const Duration(hours: 1),
        directHttpClientFactory: (_, _) => lan,
      );
      addTearDown(client.close);
      await client.connect();
      final updates = <ConversationUpdate>[];
      final subscription = client.watchSession('s1').listen(updates.add);
      addTearDown(subscription.cancel);
      await until(() => public.streams.isNotEmpty);
      final baseline = snapshot(0);
      public.streams.single.add(event('session-event', baseline.json));
      public.streams.single.add(
        event('session-ready', {'cursor': baseline.cursor}),
      );
      await until(() => updates.isNotEmpty && updates.last.state.ready);
      lan.accessBarrier!.complete();
      await until(() => lan.closed);
      expect(client.routeState, ConnectionRouteState.public);
      expect(public.closed, false);
      expect(public.cancelledStreams, isEmpty);
      expect(updates.last.state.ready, true);
    },
  );

  test(
    'late candidate cannot restore permissions after access downgrade',
    () async {
      final original = accessWithDirect();
      final downgraded = {
        ...original,
        'csrfToken': 'rotated-synthetic-csrf',
        'device': {...jsonObject(original['device']), 'send': false},
      };
      final public = RouteFixture(original);
      final delayed = Completer<http.Response>();
      var probes = 0;
      final client = AgentKibClient(
        connection: HostConnection.https(control),
        httpClient: public,
        enableDirectConnections: true,
        directHttpClientFactory: (_, _) {
          final first = probes++ == 0;
          return MockClient(
            (_) => first ? delayed.future : Future.value(response(original)),
          );
        },
      );
      addTearDown(client.close);
      await client.connect();
      await until(() => probes == 1);
      public.accessValue = downgraded;
      await client.access();
      delayed.complete(response(original));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(client.accessState!.device!.send, false);
      expect(client.accessState!.csrfToken, 'rotated-synthetic-csrf');
      expect(client.routeState, ConnectionRouteState.public);
    },
  );

  test('old route POST timeout cannot fail the newly selected LAN', () async {
    final public = RouteFixture(accessWithDirect())
      ..sendBarrier = Completer<void>();
    final lan = RouteFixture(accessWithDirect())
      ..accessBarrier = Completer<void>();
    final client = AgentKibClient(
      connection: HostConnection.https(control),
      httpClient: public,
      requestTimeout: const Duration(milliseconds: 100),
      enableDirectConnections: true,
      directHttpClientFactory: (_, _) => lan,
    );
    addTearDown(client.close);
    final access = await client.connect();
    final live = await client.live('s1');
    final operation = client.send(
      ControlContext.from(access, live),
      text: 'synthetic',
    );
    final outcome = expectLater(
      operation,
      throwsA(apiError('request_timeout', outcome: 'unknown')),
    );
    await until(() => public.requests.any((r) => endpoint(r) == 'send'));
    lan.accessBarrier!.complete();
    await until(() => client.routeState == ConnectionRouteState.lan);
    await outcome;
    expect(client.routeState, ConnectionRouteState.lan);
    expect(lan.closed, false);
    expect(await client.pendingControls(), hasLength(1));
    expect(lan.requests.where((r) => r.method == 'POST'), isEmpty);
    public.sendBarrier!.complete();
  });

  test(
    'late access cannot restore credentials or permissions after network validation',
    () async {
      final original = fixture('access');
      final downgraded = {
        ...original,
        'device': {...jsonObject(original['device']), 'send': false},
      };
      final delayed = Completer<http.Response>();
      var reads = 0;
      final store = MemoryCredentialStore();
      final connection = HostConnection.https(control);
      final client = AgentKibClient(
        connection: connection,
        credentialStore: store,
        httpClient: MockClient(
          (_) async => ++reads == 1 ? response(original) : delayed.future,
        ),
        enableDirectConnections: true,
        publicHttpClientFactory: () =>
            MockClient((_) async => response(downgraded)),
      );
      addTearDown(client.close);
      await client.connect();
      final obsolete = client.access();
      final outcome = expectLater(
        obsolete,
        throwsA(apiError('stale_response')),
      );
      await client.networkChanged();
      delayed.complete(
        response(
          original,
          headers: {'set-cookie': 'ak_web_secure=obsolete; Secure; Path=/'},
        ),
      );
      await outcome;
      expect(client.accessState!.device!.send, false);
      expect((await store.read(connection.storageKey))?.cookies ?? [], isEmpty);
    },
  );

  test('silent LAN stream triggers immediate public recovery', () async {
    final fallback = RouteFixture(accessWithDirect());
    final lan = RouteFixture(accessWithDirect());
    final client = AgentKibClient(
      connection: HostConnection.https(control),
      httpClient: RouteFixture(accessWithDirect()),
      enableDirectConnections: true,
      streamFirstBytesTimeout: const Duration(milliseconds: 40),
      reconnectDelay: const Duration(seconds: 20),
      publicHttpClientFactory: () => fallback,
      directHttpClientFactory: (_, _) => lan,
    );
    addTearDown(client.close);
    await client.connect();
    await until(() => client.routeState == ConnectionRouteState.lan);
    final subscription = client.watchSession('s1').listen((_) {});
    addTearDown(subscription.cancel);
    await until(() => fallback.streams.isNotEmpty);
    expect(client.routeState, ConnectionRouteState.public);
    expect(lan.closed, true);
    expect(lan.cancelledStreams, [0]);
  });

  test(
    'LAN uses real TLS with logical SNI and rejects wrong host and trust root',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'agentkib-tls-fixture-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final key = '${directory.path}/key.pem',
          cert = '${directory.path}/cert.pem';
      final generated = await Process.run('openssl', [
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-days',
        '1',
        '-subj',
        '/CN=control.synthetic.test',
        '-addext',
        'subjectAltName=DNS:control.synthetic.test',
        '-addext',
        'basicConstraints=critical,CA:TRUE',
        '-addext',
        'keyUsage=critical,digitalSignature,keyEncipherment,keyCertSign',
        '-addext',
        'extendedKeyUsage=serverAuth',
        '-keyout',
        key,
        '-out',
        cert,
      ]);
      expect(generated.exitCode, 0, reason: 'Synthetic TLS fixture generation');
      final serverContext = SecurityContext()
        ..usePrivateKey(key)
        ..useCertificateChain(cert);
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        serverContext,
      );
      addTearDown(() => server.close(force: true));
      final seenHosts = <String?>[];
      server.listen((request) async {
        seenHosts.add(request.headers.value('host'));
        request.response.write('encrypted');
        await request.response.close();
      }, onError: (Object _) {});
      final trusted = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(cert);
      final endpoint = DirectConnectionCandidate.fromJson(candidate());
      http.Client make(Uri origin, SecurityContext? trust) =>
          directConnectionHttpClient(
            origin,
            endpoint,
            preview: false,
            securityContext: trust,
            socketConnector: (_, _) =>
                Socket.startConnect(InternetAddress.loopbackIPv4, server.port),
          );
      final good = make(control, trusted);
      addTearDown(good.close);
      expect(await good.read(control.resolve('/test')), 'encrypted');
      expect(seenHosts, [control.host]);
      final wrong = make(preview, trusted);
      addTearDown(wrong.close);
      await expectLater(
        wrong.get(preview).timeout(const Duration(seconds: 3)),
        throwsA(isA<Exception>()),
      );
      final untrusted = make(control, SecurityContext(withTrustedRoots: false));
      addTearDown(untrusted.close);
      await expectLater(
        untrusted.get(control).timeout(const Duration(seconds: 3)),
        throwsA(isA<Exception>()),
      );
      expect(
        seenHosts,
        hasLength(1),
        reason: 'No HTTP request before valid TLS',
      );
    },
  );
}
