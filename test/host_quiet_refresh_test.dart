import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _Client extends FakeHostClient {
  _Client(super.connection);
  Completer<Access>? accessReply;
  Object? accessError, catalogError;
  int accessReads = 0;
  ConnectionRouteState route = ConnectionRouteState.public;
  final routes = StreamController<ConnectionRouteState>.broadcast(sync: true);
  final failures = StreamController<ConnectionRouteFailure>.broadcast(
    sync: true,
  );

  @override
  ConnectionRouteState get routeState => route;
  @override
  Stream<ConnectionRouteState> get routeChanges => routes.stream;
  @override
  Stream<ConnectionRouteFailure> get routeFailures => failures.stream;

  void setRoute(ConnectionRouteState value) {
    route = value;
    routes.add(value);
  }

  void failRoute(ConnectionRouteFailureStage stage) => failures.add(
    ConnectionRouteFailure(
      route: route,
      stage: stage,
      category: ConnectionRouteFailureCategory.network,
    ),
  );

  @override
  void close() {
    if (closed) return;
    routes.close();
    failures.close();
    super.close();
  }

  @override
  Future<Access> access() async {
    accessReads++;
    if (accessError case final error?) throw error;
    final result = await (accessReply?.future ?? Future.value(identity!));
    identity = result;
    return result;
  }

  @override
  Future<ConversationCatalog> catalog() async {
    if (catalogError case final error?) throw error;
    return super.catalog();
  }
}

void main() {
  late MemorySecrets store;
  late HostRepository host;
  late _Client client;

  Future<void> prepare({Duration Function()? catalogElapsed}) async {
    store = MemorySecrets();
    host = HostRepository(
      store,
      catalogElapsed: catalogElapsed,
      clientFactory: (connection, _, _) => client = _Client(connection),
    )..setCatalogVisible(true);
    await host.connect('https://synthetic.example.test');
  }

  setUp(() => prepare());
  tearDown(() => host.dispose());

  Future<void> prepareInWidgetZone(WidgetTester tester) async {
    // Futures owning the repository's storage queues must use the same fake
    // clock as the retry timers, rather than the outer setUp zone.
    host.dispose();
    final clock = tester.binding.clock, start = clock.now();
    await prepare(catalogElapsed: () => clock.now().difference(start));
  }

  test(
    'automatic refresh retains verified contents without visible busy',
    () async {
      final snapshot = host.catalog;
      client.accessReply = Completer<Access>();
      final reading = host.refresh(background: true);
      expect(host.busy, isFalse);
      expect(host.canDisplayConnectedContent, isTrue);
      expect(host.catalog, same(snapshot));
      client.accessReply!.complete(approvedAccess());
      await reading;
      expect(host.busy, isFalse);
      expect(host.refreshError, isNull);
    },
  );

  test(
    'one failed connection read is quiet; repeated failures and recovery are distinct',
    () async {
      final snapshot = host.catalog;
      client.accessError = const ApiException('connection_failed');
      await expectLater(
        host.refresh(background: true),
        throwsA(isA<ApiException>()),
      );
      expect(host.refreshError, isA<ApiException>());
      expect(host.error, isNull);
      expect(host.catalog, same(snapshot));
      expect(
        host.catalogIsStale,
        isTrue,
      ); // Data/action gates remain conservative.
      expect(host.canDisplayConnectedContent, isTrue);
      expect(host.connectionIsOffline, isFalse);
      await expectLater(
        host.refresh(background: true),
        throwsA(isA<ApiException>()),
      );
      expect(host.connectionIsOffline, isTrue);
      client.accessError = null;
      await host.refresh(background: true);
      expect(host.connectionIsOffline, isFalse);
      expect(host.refreshError, isNull);
      expect(host.catalogIsStale, isFalse);
    },
  );

  test(
    'a directory HTTP error cannot turn successful access reads into offline',
    () async {
      client.catalogError = const ApiException('rate_limited', statusCode: 429);
      for (var i = 0; i < 3; i++) {
        await expectLater(
          host.refresh(background: true),
          throwsA(isA<ApiException>()),
        );
        expect(host.connectionIsOffline, isFalse);
        expect(host.canDisplayConnectedContent, isTrue);
        expect(host.error, isNull);
      }
    },
  );

  test(
    'local index storage failure is diagnostic, not a connection failure',
    () async {
      store.beforeWrite = (_, _) async =>
          throw StateError('Synthetic storage failure');
      await expectLater(host.refresh(background: true), throwsStateError);
      expect(host.connectionIsOffline, isFalse);
      expect(host.catalog, isNotNull);
      expect(host.refreshError, isA<StateError>());
      expect(host.error, isNull);
      store.beforeWrite = null;
    },
  );

  test(
    'a user joining an automatic refresh gets feedback without a duplicate read',
    () async {
      client.accessReply = Completer<Access>();
      final background = host.refresh(background: true);
      expect(host.busy, isFalse);
      final manual = host.refresh();
      expect(host.busy, isTrue);
      expect(client.accessReads, 1);
      client.accessReply!.complete(approvedAccess());
      await Future.wait([background, manual]);
      expect(host.busy, isFalse);
    },
  );

  test(
    'a new host cannot inherit a previous host quiet failure or verified presentation',
    () async {
      client.accessError = const ApiException('connection_failed');
      await expectLater(
        host.refresh(background: true),
        throwsA(isA<ApiException>()),
      );
      final old = client;
      await host.connect('https://other.example.test');
      expect(old.closed, isTrue);
      expect(host.current!.address, 'https://other.example.test');
      expect(host.refreshError, isNull);
      expect(host.connectionIsOffline, isFalse);
    },
  );

  test(
    'a reboot or revoked access immediately invalidates retained presentation',
    () async {
      client.identity = Access.fromJson({
        ...approvedAccess().json,
        'bootId': 'new-boot',
      });
      host.synchronizeAccess();
      expect(host.canDisplayConnectedContent, isFalse);
      expect(host.catalog, isNull);
      client.identity = Access.fromJson({'status': 'ended'});
      host.synchronizeAccess();
      expect(host.requiresAuthorization, isTrue);
      expect(host.canDisplayConnectedContent, isFalse);
    },
  );

  test('late automatic response cannot revive a disconnected host', () async {
    client.accessReply = Completer<Access>();
    final reply = client.accessReply!;
    final background = host.refresh(background: true);
    host.disconnect();
    reply.complete(approvedAccess());
    await background;
    expect(host.current, isNull);
    expect(host.canDisplayConnectedContent, isFalse);
    expect(host.catalog, isNull);
    expect(host.refreshError, isNull);
  });

  test(
    'a manual read paused in background cannot leave a spinner on quiet resume',
    () async {
      final oldReply = client.accessReply = Completer<Access>();
      final oldRead = host.refresh();
      expect(host.busy, isTrue);
      host.setForeground(false);
      expect(host.busy, isFalse);
      host.setForeground(true);
      final newReply = client.accessReply = Completer<Access>();
      final current = host.refresh(background: true);
      expect(host.busy, isFalse);
      oldReply.complete(approvedAccess());
      await oldRead;
      expect(host.busy, isFalse);
      newReply.complete(approvedAccess());
      await current;
      expect(host.busy, isFalse);
    },
  );

  testWidgets(
    'quiet failure retries a safe read without waiting for another catalog event',
    (tester) async {
      await prepareInWidgetZone(tester);
      client.catalogError = const ApiException('rate_limited', statusCode: 429);
      await expectLater(
        host.refresh(background: true),
        throwsA(isA<ApiException>()),
      );
      expect(host.catalogIsStale, isTrue);
      client.catalogError = null;
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(client.accessReads, 2);
      expect(host.catalogIsStale, isFalse);
      expect(host.refreshError, isNull);
      expect(host.busy, isFalse);
    },
  );

  testWidgets(
    'background retries back off and pause cancels the pending retry',
    (tester) async {
      await prepareInWidgetZone(tester);
      client.accessError = const ApiException('connection_failed');
      await expectLater(
        host.refresh(background: true),
        throwsA(isA<ApiException>()),
      );
      await tester.pump(const Duration(seconds: 5));
      expect(client.accessReads, 2);
      await tester.pump(const Duration(seconds: 9));
      expect(client.accessReads, 2);
      await tester.pump(const Duration(seconds: 1));
      expect(client.accessReads, 3);
      host.setForeground(false);
      await tester.pump(const Duration(seconds: 100));
      expect(client.accessReads, 3);
    },
  );

  testWidgets('switching computers cancels the old background retry', (
    tester,
  ) async {
    await prepareInWidgetZone(tester);
    client.accessError = const ApiException('connection_failed');
    await expectLater(
      host.refresh(background: true),
      throwsA(isA<ApiException>()),
    );
    final old = client;
    await host.connect('https://other.example.test');
    await tester.pump(const Duration(seconds: 50));
    expect(old.accessReads, 1);
    expect(client.accessReads, 0);
    expect(host.refreshError, isNull);
    expect(host.connectionIsOffline, isFalse);
  });

  testWidgets('a failed catalog stream also recovers through a quiet read', (
    tester,
  ) async {
    await prepareInWidgetZone(tester);
    client.updates.addError(const ApiException('stream_recovery_failed'));
    await tester.pump();
    expect(host.refreshError, isA<ApiException>());
    expect(host.error, isNull);
    expect(host.catalogIsStale, isTrue);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(client.accessReads, 1);
    expect(host.catalogIsStale, isFalse);
    expect(host.busy, isFalse);
  });

  test('foreground resume starts a new computer-level failure count', () {
    client.setRoute(ConnectionRouteState.recovering);
    void failRecovery() =>
        client.failRoute(ConnectionRouteFailureStage.recovery);

    failRecovery();
    failRecovery();
    expect(host.hasRepeatedConnectionFailures, isTrue);
    host.setForeground(true);
    expect(host.hasRepeatedConnectionFailures, isTrue);

    host.setForeground(false);
    final reported = <bool>[];
    host.addListener(() => reported.add(host.hasRepeatedConnectionFailures));
    host.setForeground(true);
    expect(host.hasRepeatedConnectionFailures, isFalse);
    expect(reported, [false]);
    expect(host.routeState, ConnectionRouteState.recovering);
    expect(host.canDisplayConnectedContent, isTrue);

    failRecovery();
    host.setForeground(true);
    expect(host.hasRepeatedConnectionFailures, isFalse);
    failRecovery();
    expect(host.hasRepeatedConnectionFailures, isTrue);
  });

  test('terminal route recovery failures count once per failed round', () async {
    client.setRoute(ConnectionRouteState.recovering);
    client.failRoute(ConnectionRouteFailureStage.candidateProbe);
    client.failRoute(ConnectionRouteFailureStage.transport);
    expect(host.connectionIsOffline, isFalse);
    client.failRoute(ConnectionRouteFailureStage.recovery);
    expect(host.connectionIsOffline, isFalse);
    // A waiting access call times out during the same round, not a second loss.
    client.accessError = TimeoutException('Synthetic waiting access');
    await expectLater(
      host.refresh(background: true),
      throwsA(isA<TimeoutException>()),
    );
    expect(host.connectionIsOffline, isFalse);
    client.failRoute(ConnectionRouteFailureStage.recovery);
    expect(host.connectionIsOffline, isTrue);
    client.accessError = null;
    client.setRoute(ConnectionRouteState.public);
    await Future<void>.delayed(Duration.zero);
    expect(host.connectionIsOffline, isFalse);
  });
}
