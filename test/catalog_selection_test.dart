import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/catalog_screen.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/testing.dart';

import 'support/fakes.dart';

SessionSummary _session(String? origin, {bool fork = false}) =>
    SessionSummary.fromJson({
      ...testSession().json,
      'origin': ?origin,
      if (fork) 'forked_from_session_id': 'parent-session',
    });

// The computer reports the row as not waiting, so the inbox leaves it alone
// and every read counted here comes from the route under test.
ConversationCatalog _catalog(SessionSummary session) =>
    ConversationCatalog.fromJson({
      'sessions': [
        {...session.json, 'pendingInteraction': false},
      ],
      'workspaces': [
        {'id': 'workspace-test', 'name': 'Synthetic'},
      ],
    });

class _CatalogClient extends FakeHostClient {
  _CatalogClient(super.connection, this.pendingStore) {
    sessionUpdates = StreamController<ConversationUpdate>.broadcast(
      onCancel: () => streamCancellations++,
    );
  }
  static const pendingScope = 'synthetic-selection-scope';
  final PendingControlStore pendingStore;
  late final StreamController<ConversationUpdate> sessionUpdates;
  ConversationCatalog listing = _catalog(_session('interactive'));
  Stream<ConversationUpdate>? nextSessionStream;
  int streamReads = 0, streamCancellations = 0, stops = 0;

  @override
  Future<ConversationCatalog> catalog() async => listing;

  @override
  Future<List<PendingControl>> pendingControls() =>
      pendingStore.read(pendingScope);

  @override
  Future<List<PendingControl>> reconcilePending() => pendingControls();

  @override
  Stream<ConversationUpdate> watchSession(String sessionId) {
    if (sessionId.isEmpty) return updates.stream;
    ++streamReads;
    final next = nextSessionStream;
    nextSessionStream = null;
    if (next != null) return next;
    return sessionUpdates.stream;
  }

  @override
  void ready() => sessionUpdates.add(
    ConversationUpdate(
      state: ConversationState(
        sessionId: 'session-test',
        live: state,
        ready: true,
      ),
      event: const HostEvent(type: 'session-ready'),
    ),
  );

  @override
  Future<ControlResult> stop(ControlContext context) async {
    ++stops;
    return ControlResult.fromJson({'accepted': true});
  }

  @override
  void close() {
    if (closed) return;
    unawaited(sessionUpdates.close());
    super.close();
  }
}

Future<GoRouter> _mount(WidgetTester tester, HostRepository host) async {
  final account = AccountRepository(
    config: AppConfig(
      apiOrigin: Uri.https('api.example.test'),
      accountOrigin: Uri.https('account.example.test'),
      clientId: 'agentkib-remote-ios',
    ),
    store: host.store,
    client: MockClient((_) async => throw StateError('Unexpected request')),
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        accountProvider.overrideWith((_) => account),
        hostProvider.overrideWith((_) => host),
        preferencesProvider.overrideWith(
          (_) => Preferences()..locale = const Locale('en'),
        ),
        secretStoreProvider.overrideWithValue(host.store),
      ],
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  return GoRouter.of(tester.element(find.byType(InboxScreen)));
}

void main() {
  late HostRepository host;
  late _CatalogClient client;
  Future<void> connect() async {
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, pending) =>
          client = _CatalogClient(connection, pending),
    );
    await host.connect('https://first.example.test');
  }

  for (final origin in ['auxiliary', 'execution']) {
    testWidgets('$origin old links cannot use stale interactive extras', (
      tester,
    ) async {
      await connect();
      client.listing = _catalog(_session(origin));
      await host.refresh();
      final router = await _mount(tester, host);
      for (final extra in [null, _session('interactive')]) {
        router.go('/conversation/session-test', extra: extra);
        await tester.pumpAndSettle();
        expect(router.routeInformationProvider.value.uri.path, '/sessions');
        expect(find.byType(ConversationScreen), findsNothing);
        expect(find.byType(CatalogScreen), findsOneWidget);
      }
      expect(client.eventReads, 0);
      expect(client.liveReads, 0);
      expect(client.streamReads, 0);
      expect(client.sends, 0);
    });
  }

  testWidgets('an excluded extra outside the latest catalog cannot open', (
    tester,
  ) async {
    await connect();
    client.listing = ConversationCatalog.fromJson({
      'sessions': [],
      'workspaces': [],
    });
    await host.refresh();
    final router = await _mount(tester, host);
    router.go('/conversation/session-test', extra: _session('auxiliary'));
    await tester.pumpAndSettle();
    expect(router.routeInformationProvider.value.uri.path, '/sessions');
    expect(client.eventReads, 0);
    expect(client.liveReads, 0);
    expect(client.streamReads, 0);
  });

  for (final session in [
    _session(null),
    _session('future'),
    _session('interactive', fork: true),
  ]) {
    testWidgets(
      'unknown origins and normal forks remain readable: ${session.json}',
      (tester) async {
        await connect();
        client.listing = _catalog(session);
        await host.refresh();
        final router = await _mount(tester, host);
        // Latest metadata also replaces a stale excluded row after promotion.
        router.go('/conversation/session-test', extra: _session('auxiliary'));
        await tester.pumpAndSettle();
        expect(
          router.routeInformationProvider.value.uri.path,
          '/conversation/session-test',
        );
        expect(find.byType(ConversationScreen), findsOneWidget);
        expect(client.eventReads, 1);
        expect(client.liveReads, 1);
        expect(client.streamReads, 1);
      },
    );
  }

  for (final leftOut in [false, true]) {
    testWidgets('catalog reclassification closes the selected route and stream '
        '(${leftOut ? 'row left out' : 'row marked auxiliary'})', (
      tester,
    ) async {
      await connect();
      final router = await _mount(tester, host);
      router.go('/conversation/session-test', extra: _session('interactive'));
      await tester.pumpAndSettle();
      expect(client.streamReads, 1);
      // 电脑不再下发子 agent 行：行直接从目录里消失，与标为 auxiliary 同样处理。
      client.listing = leftOut
          ? ConversationCatalog.fromJson({'sessions': [], 'workspaces': []})
          : _catalog(_session('auxiliary'));
      await host.refresh();
      await tester.pumpAndSettle();
      expect(router.routeInformationProvider.value.uri.path, '/sessions');
      expect(find.byType(ConversationScreen), findsNothing);
      expect(client.streamCancellations, 1);
      client.ready();
      await tester.pumpAndSettle();
      expect(find.byType(ConversationScreen), findsNothing);
      expect(client.sends, 0);
      expect(client.stops, 0);
    });
  }

  testWidgets(
    'changing hosts does not reopen an old route extra automatically',
    (tester) async {
      await connect();
      final router = await _mount(tester, host);
      router.go('/conversation/session-test', extra: _session('interactive'));
      await tester.pumpAndSettle();
      final previousClient = client;
      expect(previousClient.eventReads, 1);
      await host.connect('https://second.example.test');
      await tester.pumpAndSettle();
      expect(previousClient.streamCancellations, 1);
      expect(client.eventReads, 0);
      expect(client.liveReads, 0);
      expect(client.streamReads, 0);

      router.go('/sessions');
      await tester.pumpAndSettle();
      router.go('/conversation/session-test');
      await tester.pumpAndSettle();
      expect(client.eventReads, 1);
      expect(client.liveReads, 1);
      expect(client.streamReads, 1);
    },
  );

  test(
    'late history cannot start live or stream after reclassification',
    () async {
      await connect();
      final controller = ConversationController(host, _session('interactive'));
      addTearDown(controller.dispose);
      addTearDown(host.dispose);
      final delayed = Completer<ConversationEventPage>();
      client.onEvents = (_) => delayed.future;
      final initialization = controller.initialize();
      await Future<void>.delayed(Duration.zero);
      client.listing = _catalog(_session('execution'));
      await host.refresh();
      delayed.complete(client.page);
      await initialization;
      expect(controller.valid, isFalse);
      expect(controller.items, isEmpty);
      expect(client.liveReads, 0);
      expect(client.streamReads, 0);
      await expectLater(controller.send('late'), throwsA(isA<ApiException>()));
      expect(client.sends, 0);
    },
  );

  test(
    'reclassification keeps pending identities and never stops or replays',
    () async {
      await connect();
      final controller = ConversationController(host, _session('interactive'));
      addTearDown(controller.dispose);
      addTearDown(host.dispose);
      await controller.initialize();
      client.ready();
      await Future<void>.delayed(Duration.zero);
      expect(controller.canSend, isTrue);
      final reply = Completer<ControlResult>();
      client.onSend = () async {
        await client.pendingStore.write(_CatalogClient.pendingScope, [
          const PendingControl(
            requestId: '11111111-2222-3333-4444-555555555555',
            kind: 'send',
            sessionId: 'session-test',
          ),
        ]);
        return reply.future;
      };
      final flight = controller.send('submitted once');
      await Future<void>.delayed(Duration.zero);
      expect(client.sends, 1);
      client.listing = _catalog(_session('auxiliary'));
      await host.refresh();
      expect(controller.valid, isFalse);
      expect(client.streamCancellations, 1);
      final failure = expectLater(flight, throwsA(isA<ApiException>()));
      reply.complete(ControlResult.fromJson({'accepted': true}));
      await failure;
      client.ready();
      await Future<void>.delayed(Duration.zero);
      await controller.initialize();
      await expectLater(controller.send('again'), throwsA(isA<ApiException>()));
      expect(controller.items, isEmpty);
      expect(controller.live, isNull);
      expect(controller.canSend, isFalse);
      expect(controller.draftAcknowledgement, 0);
      expect(client.sends, 1);
      expect(client.stops, 0);
      expect(
        (await client.pendingControls()).single.requestId,
        '11111111-2222-3333-4444-555555555555',
      );
    },
  );

  test('excluded ids are scoped to the current catalog and host', () async {
    await connect();
    addTearDown(host.dispose);
    client.listing = _catalog(_session('auxiliary'));
    await host.refresh();
    expect(host.isSessionExcluded('session-test'), isTrue);
    host.catalog = null;
    expect(host.isSessionExcluded('session-test'), isFalse);
    await host.refresh();
    expect(host.isSessionExcluded('session-test'), isTrue);
    // 列出过、如今目录不再列出的会话同样排除，重新出现后恢复；从没列出过的不排除。
    client.listing = ConversationCatalog.fromJson({
      'sessions': [],
      'workspaces': [],
    });
    await host.refresh();
    expect(host.isSessionExcluded('session-test'), isTrue);
    expect(host.isSessionExcluded('never-listed'), isFalse);
    client.listing = _catalog(_session('interactive'));
    await host.refresh();
    expect(host.isSessionExcluded('session-test'), isFalse);
    await host.connect('https://second.example.test');
    expect(host.isSessionExcluded('session-test'), isFalse);
    final controller = ConversationController(host, _session('interactive'));
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(controller.valid, isTrue);
    expect(client.eventReads, 1);
    expect(client.liveReads, 1);
    expect(client.streamReads, 1);
  });

  test(
    'reclassification during stream cancellation prevents the next read',
    () async {
      await connect();
      addTearDown(host.dispose);
      final cancelled = Completer<void>();
      final previous = StreamController<ConversationUpdate>(
        onCancel: () => cancelled.future,
      );
      client.nextSessionStream = previous.stream;
      final controller = ConversationController(host, _session('interactive'));
      addTearDown(controller.dispose);
      await controller.initialize();
      expect(client.eventReads, 1);
      final resumed = controller.initialize();
      await Future<void>.delayed(Duration.zero);
      client.listing = _catalog(_session('auxiliary'));
      await host.refresh();
      cancelled.complete();
      await resumed;
      await previous.close();
      expect(controller.valid, isFalse);
      expect(controller.items, isEmpty);
      expect(client.eventReads, 1);
      expect(client.liveReads, 1);
      expect(client.streamReads, 1);
    },
  );
}
