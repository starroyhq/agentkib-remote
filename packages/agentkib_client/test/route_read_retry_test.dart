import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

class _Handover {
  _Handover({Duration timeout = const Duration(seconds: 2)}) {
    client = AgentKibClient(
      connection: HostConnection.https(Uri.parse('https://control.test')),
      enableDirectConnections: true,
      requestTimeout: timeout,
      httpClient: MockClient((request) async {
        publicRequests.add(request);
        if (endpoint(request) == 'access') {
          if (publicAccessResponse != null) {
            accessSent.complete();
            return publicAccessResponse!.future;
          }
          return response(access);
        }
        if (endpoint(request) == 'live') return response(fixture('live'));
        if (!sent.isCompleted) sent.complete();
        return oldResponse.future;
      }),
      directHttpClientFactory: (_, _) => MockClient((request) async {
        lanRequests.add(request);
        if (endpoint(request) == 'access') {
          await probe.future;
          return response(access);
        }
        return newResponse?.future ?? response(fixture('catalog'));
      }),
      publicHttpClientFactory: () => MockClient((_) async => response(access)),
    );
  }

  JsonMap access = {
    ...fixture('access'),
    'directConnection': {
      'version': 1,
      'controlOrigin': 'https://control.test',
      'previewOrigin': 'https://preview.test',
      'candidates': [
        {'address': '192.168.1.10', 'controlPort': 7443, 'previewPort': 7444},
      ],
    },
  };
  late final AgentKibClient client;
  final publicRequests = <http.Request>[], lanRequests = <http.Request>[];
  final sent = Completer<void>(), probe = Completer<void>();
  final accessSent = Completer<void>();
  final oldResponse = Completer<http.Response>();
  Completer<http.Response>? newResponse, publicAccessResponse;

  Future<void> switchToLan() async {
    final selected = client.routeChanges.firstWhere(
      (route) => route == ConnectionRouteState.lan,
    );
    probe.complete();
    await selected;
  }
}

void main() {
  test('repeated handovers stop after two replacement GETs', () async {
    final capability = {
      ...fixture('access'),
      'directConnection': {
        'version': 1,
        'controlOrigin': 'https://control.test',
        'previewOrigin': 'https://preview.test',
        'candidates': [
          {'address': '192.168.1.10', 'controlPort': 7443, 'previewPort': 7444},
        ],
      },
    };
    JsonMap access = capability;
    final initialProbe = Completer<void>();
    final sent = List.generate(3, (_) => Completer<void>());
    final replies = List.generate(3, (_) => Completer<http.Response>());
    var reads = 0;
    http.Client transport(bool lan) => MockClient((request) async {
      if (endpoint(request) == 'access') {
        if (lan) await initialProbe.future;
        return response(access);
      }
      expect(endpoint(request), 'catalog');
      final index = reads++;
      if (index >= replies.length) fail('GET replay exceeded its bound');
      sent[index].complete();
      return replies[index].future;
    });
    final client = AgentKibClient(
      connection: HostConnection.https(Uri.parse('https://control.test')),
      enableDirectConnections: true,
      httpClient: transport(false),
      publicHttpClientFactory: () => transport(false),
      directHttpClientFactory: (_, _) => transport(true),
    );
    addTearDown(client.close);
    await client.connect();
    final result = client.catalog();
    final outcome = expectLater(result, throwsA(apiError('stale_response')));
    await sent[0].future;
    var selected = client.routeChanges.firstWhere(
      (route) => route == ConnectionRouteState.lan,
    );
    initialProbe.complete();
    await selected;
    replies[0].complete(response(fixture('catalog')));

    await sent[1].future;
    access = fixture('access');
    selected = client.routeChanges.firstWhere(
      (route) => route == ConnectionRouteState.public,
    );
    await client.access(); // Remove the locator and drain LAN back to public.
    await selected;
    replies[1].complete(response(fixture('catalog')));

    await sent[2].future;
    access = capability;
    selected = client.routeChanges.firstWhere(
      (route) => route == ConnectionRouteState.lan,
    );
    await client.access();
    await selected;
    replies[2].complete(response(fixture('catalog')));
    await outcome;
    expect(reads, 3);
  });

  test(
    'superseded access read is not retried even when its route changed',
    () async {
      final h = _Handover();
      addTearDown(h.client.close);
      await h.client.connect();
      h.publicAccessResponse = Completer<http.Response>();
      final oldAccess = h.client.access();
      final outcome = expectLater(
        oldAccess,
        throwsA(apiError('stale_response')),
      );
      await h.accessSent.future;
      await h.switchToLan();
      await h.client.networkChanged(); // Newer validation of the same grant.
      h.publicAccessResponse!.complete(response(h.access));
      await outcome;
      expect(h.lanRequests.where((r) => endpoint(r) == 'access'), hasLength(2));
      expect(h.client.routeState, ConnectionRouteState.lan);
    },
  );

  test(
    'catalog retries on the verified LAN and ignores the old data and cookie',
    () async {
      final h = _Handover();
      addTearDown(h.client.close);
      await h.client.connect();
      final catalog = h.client.catalog();
      await h.sent.future;
      await h.switchToLan();
      h.oldResponse.complete(
        response(
          {'sessions': <JsonMap>[], 'workspaces': <JsonMap>[]},
          headers: {'set-cookie': 'obsolete=ignored; Secure; Path=/'},
        ),
      );
      expect((await catalog).sessions.single.id, 's1');
      expect(
        h.publicRequests.where((r) => endpoint(r) == 'catalog'),
        hasLength(1),
      );
      final reads = h.lanRequests.where((r) => endpoint(r) == 'catalog');
      expect(reads, hasLength(1));
      expect(reads.single.headers['cookie'], isNull);
      expect(h.client.routeState, ConnectionRouteState.lan);
    },
  );

  for (final action in ['background', 'close', 'revoke', 'boot', 'grant']) {
    test(
      '$action prevents a stale catalog from being retried across identities',
      () async {
        final h = _Handover();
        addTearDown(h.client.close);
        await h.client.connect();
        final catalog = h.client.catalog();
        final outcome = expectLater(
          catalog,
          throwsA(
            apiError(action == 'close' ? 'client_closed' : 'stale_response'),
          ),
        );
        await h.sent.future;
        await h.switchToLan();
        switch (action) {
          case 'background':
            h.client.setForeground(false);
          case 'close':
            h.client.close();
          case 'revoke':
            h.access = {...h.access, 'status': 'ended'};
            await h.client.access();
          case 'boot':
            h.access = {...h.access, 'bootId': 'new-boot'};
            await h.client.access();
          case 'grant':
            h.access = {
              ...h.access,
              'device': {...jsonObject(h.access['device']), 'send': false},
            };
            await h.client.access();
        }
        h.oldResponse.complete(response(fixture('catalog')));
        await outcome;
        expect(h.lanRequests.where((r) => endpoint(r) == 'catalog'), isEmpty);
      },
    );
  }

  test(
    'cancelled file read does not start a replacement LAN request',
    () async {
      final h = _Handover(), cancellation = CancellationToken();
      addTearDown(h.client.close);
      await h.client.connect();
      final read = h.client.fileText(
        'w1',
        'file1',
        'revision1',
        cancellation: cancellation,
      );
      final outcome = expectLater(read, throwsA(apiError('request_cancelled')));
      await h.sent.future;
      await h.switchToLan();
      cancellation.cancel();
      h.oldResponse.complete(response({'text': 'obsolete'}));
      await outcome;
      expect(h.lanRequests.where((r) => endpoint(r) == 'files/text'), isEmpty);
    },
  );

  test(
    'a dispatched POST completes on its original route without replay',
    () async {
      final h = _Handover();
      addTearDown(h.client.close);
      final access = await h.client.connect();
      final context = ControlContext.from(access, await h.client.live('s1'));
      final operation = h.client.send(context, text: 'synthetic');
      await h.sent.future;
      await h.switchToLan();
      h.oldResponse.complete(response({'accepted': true}));
      await operation;
      expect(h.publicRequests.where((r) => r.method == 'POST'), hasLength(1));
      expect(h.lanRequests.where((r) => r.method == 'POST'), isEmpty);
      expect(await h.client.pendingControls(), isEmpty);
    },
  );

  test('replacement read shares the original request deadline', () async {
    final h = _Handover(timeout: const Duration(milliseconds: 200));
    h.newResponse = Completer<http.Response>();
    addTearDown(h.client.close);
    await h.client.connect();
    final catalog = h.client.catalog();
    final outcome = expectLater(
      catalog,
      throwsA(apiError('connection_failed')),
    );
    await h.sent.future;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await h.switchToLan();
    h.oldResponse.complete(response(fixture('catalog')));
    final timer = Timer(const Duration(milliseconds: 120), () {
      h.newResponse!.complete(response(fixture('catalog')));
    });
    addTearDown(timer.cancel);
    await outcome;
    expect(h.lanRequests.where((r) => endpoint(r) == 'catalog'), hasLength(1));
  });
}
