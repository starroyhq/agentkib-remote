import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/fakes.dart';

final _origin = Uri.parse('https://control.synthetic.test');

JsonMap _access() => {
  ...approvedAccess().json,
  'directConnection': {
    'version': 1,
    'controlOrigin': _origin.origin,
    'previewOrigin': 'https://preview.synthetic.test',
    'candidates': [
      {'address': '192.168.1.10', 'controlPort': 7443, 'previewPort': 7444},
    ],
  },
};

class _CatalogTransport extends http.BaseClient {
  _CatalogTransport({required this.title, this.accessGate, this.catalogGate});

  String title;
  final Completer<void>? accessGate, catalogGate;
  final catalogRequested = Completer<void>();
  final streamOpened = Completer<void>();
  final requests = <http.BaseRequest>[];
  final streams = <StreamController<List<int>>>[];

  int get catalogReads =>
      requests.where((request) => request.url.path.endsWith('/catalog')).length;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    await request.finalize().drain<void>();
    switch (request.url.path) {
      case '/api/web/v1/access':
        await accessGate?.future;
        return _json(_access());
      case '/api/web/v1/catalog':
        if (!catalogRequested.isCompleted) catalogRequested.complete();
        await catalogGate?.future;
        return _json({
          'sessions': [
            {...testSession().json, 'title': title},
          ],
          'workspaces': [
            {'id': 'workspace-test', 'name': 'Synthetic workspace'},
          ],
        });
      case '/api/web/v1/stream':
        final stream = StreamController<List<int>>();
        streams.add(stream);
        if (request is http.Abortable) {
          unawaited(request.abortTrigger?.then((_) => stream.close()));
        }
        if (!streamOpened.isCompleted) streamOpened.complete();
        return http.StreamedResponse(
          stream.stream,
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      default:
        throw StateError('Unexpected test endpoint: ${request.url.path}');
    }
  }

  static http.StreamedResponse _json(JsonMap data) => http.StreamedResponse(
    Stream.value(utf8.encode(jsonEncode(data))),
    200,
    headers: {'content-type': 'application/json'},
  );

  void invalidateCatalog() => streams.single.add(
    utf8.encode('event: catalog-invalidated\ndata: {}\n\n'),
  );

  @override
  void close() {
    for (final stream in streams) {
      if (!stream.isClosed) unawaited(stream.close());
    }
  }
}

class _HandoverHarness {
  _HandoverHarness() {
    host = HostRepository(
      MemorySecrets(),
      diagnostics: diagnostics,
      catalogElapsed: () => elapsed,
      clientFactory: (connection, credentials, pending) =>
          client = AgentKibClient(
            connection: connection,
            credentialStore: credentials,
            pendingStore: pending,
            httpClient: public,
            enableDirectConnections: true,
            directHttpClientFactory: (_, _) => lan,
            publicHttpClientFactory: () => throw StateError(
              'A healthy public-to-LAN handover must not recreate public HTTP',
            ),
          ),
    );
  }

  final diagnostics = AppDiagnostics();
  Duration elapsed = Duration.zero;
  final lanProbe = Completer<void>();
  final oldCatalog = Completer<void>();
  late final public = _CatalogTransport(
    title: 'Stale public catalog',
    catalogGate: oldCatalog,
  );
  late final lan = _CatalogTransport(
    title: 'Current LAN catalog',
    accessGate: lanProbe,
  );
  late final HostRepository host;
  late final AgentKibClient client;

  Future<void> selectLan() async {
    await public.catalogRequested.future.timeout(const Duration(seconds: 2));
    final selected = client.routeChanges.firstWhere(
      (route) => route == ConnectionRouteState.lan,
    );
    lanProbe.complete();
    await selected.timeout(const Duration(seconds: 2));
  }

  void dispose() {
    if (!lanProbe.isCompleted) lanProbe.complete();
    if (!oldCatalog.isCompleted) oldCatalog.complete();
    host.dispose();
    diagnostics.dispose();
  }
}

void main() {
  test(
    'initial catalog handover retries on LAN and keeps catalog invalidations live',
    () async {
      final harness = _HandoverHarness();
      addTearDown(harness.dispose);
      final connected = harness.host.connect(_origin.origin);

      // The LAN probe wins only after the first catalog GET has been sent on
      // public HTTP. Its later response must not prevent catalog subscription.
      await harness.selectLan();
      harness.oldCatalog.complete();
      await connected;
      await harness.lan.streamOpened.future.timeout(const Duration(seconds: 2));

      expect(harness.host.error, isNull);
      expect(harness.host.busy, false);
      expect(harness.host.client, same(harness.client));
      expect(harness.host.routeState, ConnectionRouteState.lan);
      expect(
        harness.host.catalog!.sessions.single.title,
        'Current LAN catalog',
      );
      expect(harness.public.catalogReads, 1);
      expect(harness.lan.catalogReads, 1);
      expect(harness.public.streams, isEmpty);
      expect(harness.lan.streams, hasLength(1));

      final refreshed = Completer<void>();
      harness.host.addListener(() {
        if (harness.host.catalog?.sessions.single.title ==
                'Updated LAN catalog' &&
            !refreshed.isCompleted) {
          refreshed.complete();
        }
      });
      harness.lan.title = 'Updated LAN catalog';
      harness.elapsed += const Duration(seconds: 10);
      harness.host.setCatalogVisible(true);
      harness.lan.invalidateCatalog();
      await refreshed.future.timeout(const Duration(seconds: 2));

      expect(harness.lan.catalogReads, 2);
      expect(harness.public.catalogReads, 1);
      expect(harness.host.error, isNull);
    },
  );

  test(
    'disconnect during handover never retries or publishes the old catalog',
    () async {
      final harness = _HandoverHarness();
      addTearDown(harness.dispose);
      final connected = harness.host.connect(_origin.origin);
      final cancelled = expectLater(connected, throwsA(isA<ApiException>()));
      await harness.selectLan();

      harness.host.disconnect();
      harness.oldCatalog.complete();
      await cancelled;

      expect(harness.host.client, isNull);
      expect(harness.host.catalog, isNull);
      expect(harness.host.current, isNull);
      expect(harness.host.error, isNull);
      expect(harness.public.catalogReads, 1);
      expect(harness.lan.catalogReads, 0);
      expect(harness.lan.streams, isEmpty);
    },
  );
}
