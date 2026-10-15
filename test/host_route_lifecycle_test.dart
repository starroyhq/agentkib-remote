import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';

class _RouteClient extends FakeHostClient {
  _RouteClient(super.connection);
  final routes = StreamController<ConnectionRouteState>.broadcast(sync: true);
  final failures = StreamController<ConnectionRouteFailure>.broadcast(
    sync: true,
  );
  bool retainFailureStream = false;
  ConnectionRouteState currentRoute = ConnectionRouteState.public;
  int networkEvents = 0;
  bool foreground = true;
  @override
  ConnectionRouteState get routeState => currentRoute;
  @override
  Stream<ConnectionRouteState> get routeChanges => routes.stream;
  @override
  Stream<ConnectionRouteFailure> get routeFailures => failures.stream;
  @override
  Future<void> networkChanged() async => networkEvents++;
  @override
  void setForeground(bool value) => foreground = value;
  void changeRoute(ConnectionRouteState value) {
    currentRoute = value;
    routes.add(value);
  }

  @override
  void close() {
    if (closed) return;
    routes.close();
    if (!retainFailureStream) failures.close();
    super.close();
  }
}

void main() {
  test(
    'route failures are anonymized and old host subscriptions are released',
    () async {
      final clients = <_RouteClient>[];
      final diagnostics = AppDiagnostics();
      final host = HostRepository(
        MemorySecrets(),
        diagnostics: diagnostics,
        clientFactory: (connection, _, _) {
          final client = _RouteClient(connection);
          clients.add(client);
          return client;
        },
      );
      addTearDown(host.dispose);
      addTearDown(diagnostics.dispose);
      const failure = ConnectionRouteFailure(
        route: ConnectionRouteState.lan,
        stage: ConnectionRouteFailureStage.candidateProbe,
        category: ConnectionRouteFailureCategory.tls,
      );
      await host.connect('https://one.synthetic.test');
      final first = clients.single;
      first.retainFailureStream = true;
      addTearDown(first.failures.close);
      first.failures.add(failure);
      await host.connect('https://two.synthetic.test');
      expect(first.failures.hasListener, false);
      first.failures.add(failure);
      clients.last.failures.add(failure);
      final events = (diagnostics.snapshot()['events'] as List)
          .cast<Map<String, dynamic>>()
          .where((event) => event['kind'] == 'routeFailure')
          .toList();
      expect(events, hasLength(2));
      expect(events.first['computer'], isNot(events.last['computer']));
      expect(events.last['route'], 'lan');
      expect(events.last['stage'], 'candidateProbe');
      expect(events.last['category'], 'tls');
      expect(diagnostics.exportJson(), isNot(contains('synthetic.test')));
      host.disconnect();
      expect(clients.last.failures.hasListener, false);
    },
  );

  test(
    'route changes preserve the logical host and pending operation scope',
    () async {
      late _RouteClient client;
      final diagnostics = AppDiagnostics();
      final host = HostRepository(
        MemorySecrets(),
        diagnostics: diagnostics,
        clientFactory: (connection, _, _) => client = _RouteClient(connection),
      );
      addTearDown(host.dispose);
      addTearDown(diagnostics.dispose);
      await host.connect('https://synthetic.example.test');
      final identity = host.generation;
      final catalog = host.catalog;
      final credentialsScope = client.connection.storageKey;
      host.pending = const [PendingControl(requestId: 'once', kind: 'send')];
      client.changeRoute(ConnectionRouteState.recovering);
      expect(host.routeState, ConnectionRouteState.recovering);
      client.changeRoute(ConnectionRouteState.lan);
      expect(host.client, same(client));
      expect(host.generation, identity);
      expect(host.catalog, same(catalog));
      expect(client.connection.storageKey, credentialsScope);
      expect(host.pending.single.requestId, 'once');
      final exported = diagnostics.exportJson();
      expect(exported, contains('"kind": "route"'));
      expect(exported, contains('"state": "lan"'));
      expect(exported, isNot(contains('synthetic.example.test')));
    },
  );

  test(
    'network callbacks pause in background and move to the new host only',
    () async {
      final networks = StreamController<void>.broadcast(sync: true);
      final clients = <_RouteClient>[];
      final host = HostRepository(
        MemorySecrets(),
        networkChanges: networks.stream,
        clientFactory: (connection, _, _) {
          final client = _RouteClient(connection);
          clients.add(client);
          return client;
        },
      );
      addTearDown(networks.close);
      addTearDown(host.dispose);
      await host.connect('https://one.example.test');
      networks.add(null);
      expect(clients.first.networkEvents, 1);
      host.setForeground(false);
      networks.add(null);
      expect(clients.first.foreground, false);
      expect(clients.first.networkEvents, 1);
      host.setForeground(true);
      networks.add(null);
      expect(clients.first.networkEvents, 2);
      await host.connect('https://two.example.test');
      networks.add(null);
      expect(clients.first.networkEvents, 2);
      expect(clients.last.networkEvents, 1);
      host.disconnect();
      networks.add(null);
      expect(clients.last.networkEvents, 1);
      expect(networks.hasListener, false);
    },
  );
}
