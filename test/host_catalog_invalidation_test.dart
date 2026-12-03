import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/testing.dart';

import 'support/fakes.dart';

class _Client extends FakeHostClient {
  _Client(super.connection);

  int accessReads = 0, catalogReads = 0, receiptChecks = 0, patchWatches = 0;
  String catalogTitle = 'Initial';
  Completer<void>? accessBarrier, catalogBarrier, receiptBarrier;
  Object? catalogError;

  @override
  Future<Access> access() async {
    ++accessReads;
    await accessBarrier?.future;
    return identity!;
  }

  @override
  Future<ConversationCatalog> catalog() async {
    ++catalogReads;
    final row = {...testSession().json, 'title': catalogTitle};
    await catalogBarrier?.future;
    if (catalogError case final error?) throw error;
    return ConversationCatalog.fromJson({
      'sessions': [row],
      'workspaces': [
        {'id': 'workspace-test', 'name': 'Synthetic'},
      ],
    });
  }

  @override
  Future<List<PendingControl>> reconcilePending() async {
    ++receiptChecks;
    await receiptBarrier?.future;
    return pending;
  }

  @override
  Stream<ConversationUpdate> watchCatalogPatches() {
    ++patchWatches;
    return super.watchCatalogPatches();
  }

  void patch(JsonMap fields) => emit(
    'catalog-invalidated',
    data: {
      'catalogPatch': {
        'updates': [
          {
            'sessionId': 'session-test',
            'workspaceId': 'workspace-test',
            'auxiliary': false,
            ...fields,
          },
        ],
      },
    },
  );

  void emit(String type, {JsonMap data = const {}}) => updates.add(
    ConversationUpdate(
      state: ConversationState(sessionId: ''),
      event: HostEvent(type: type, data: data),
    ),
  );
}

class _Harness {
  _Harness(WidgetTester tester, {AppDiagnostics? diagnostics}) {
    final clock = tester.binding.clock, start = clock.now();
    host = HostRepository(
      MemorySecrets(),
      diagnostics: diagnostics,
      catalogElapsed: () => clock.now().difference(start),
      clientFactory: (connection, _, _) => client = _Client(connection),
    );
  }

  late final HostRepository host;
  late _Client client;

  Future<void> connect() => host.connect('https://synthetic.example.test');

  String? get title => host.catalog?.sessions.single.title;
}

const interval = Duration(seconds: 5);

void main() {
  testWidgets(
    'a detail pushed over Home holds invalidations until Home returns',
    (tester) async {
      final h = _Harness(tester);
      await h.connect();
      final store = MemorySecrets();
      final account = AccountRepository(
        config: AppConfig(
          apiOrigin: Uri.parse('https://account.example.test'),
          accountOrigin: Uri.parse('https://account.example.test'),
          clientId: 'agentkib-remote-ios',
        ),
        store: store,
        client: MockClient((_) async => throw StateError('Unexpected request')),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(Duration.zero);
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            accountProvider.overrideWith((_) => account),
            hostProvider.overrideWith((_) => h.host),
            preferencesProvider.overrideWith(
              (_) => Preferences()..locale = const Locale('en'),
            ),
            secretStoreProvider.overrideWithValue(store),
          ],
          child: const AgentKibApp(),
        ),
      );
      await tester.pumpAndSettle();

      final router = GoRouter.of(tester.element(find.byType(InboxScreen)));
      unawaited(router.push<void>('/history'));
      await tester.pumpAndSettle();
      h.client.catalogTitle = 'Changed while covered';
      h.client.emit('catalog-invalidated');
      await tester.pump(interval);
      expect(h.client.catalogReads, 1);

      router.pop();
      await tester.pumpAndSettle();
      expect(h.client.catalogReads, 2);
      expect(h.title, 'Changed while covered');
    },
  );

  testWidgets(
    'hidden bursts wait for a visible list and are paced from the last read',
    (tester) async {
      final h = _Harness(tester);
      addTearDown(h.host.dispose);
      await h.connect();
      h.client.catalogTitle = 'Latest';
      for (var i = 0; i < 12; i++) {
        h.client.emit('catalog-invalidated');
        await tester.pump(const Duration(milliseconds: 800));
      }
      expect(h.client.catalogReads, 1);
      expect(h.client.accessReads, 0);
      expect(h.title, 'Initial');

      h.host.setCatalogVisible(true);
      await tester.pump(Duration.zero);
      expect(h.client.catalogReads, 2);
      expect(h.title, 'Latest');
      for (var i = 0; i < 4; i++) {
        h.client.emit('catalog-invalidated');
        await tester.pump(const Duration(seconds: 1));
      }
      expect(h.client.catalogReads, 2);
      expect(h.client.accessReads, 1);
      await tester.pump(const Duration(seconds: 1));
      expect(h.client.catalogReads, 3);
      expect(h.client.accessReads, 2);
    },
  );

  testWidgets(
    'known-row patches update visible activity without fetching a directory',
    (tester) async {
      final h = _Harness(tester);
      addTearDown(h.host.dispose);
      // The split-pane list can be visible even with a detail route selected.
      h.host.setCatalogSurface(Object(), visible: true);
      await h.connect();
      expect(h.client.patchWatches, 1);
      final before = h.host.catalogReadSnapshot;
      final order = h.host.catalogRequestOrder;
      h.host.dropDeletedSession('session-test');
      h.client.patch({
        'activityVersion': 2,
        'continuation': {'status': 'running', 'executionLocation': 'agentkib'},
        'externalTurn': null,
      });
      await tester.pump();
      expect(h.host.catalog!.sessions.single.continuation?.status, 'running');
      h.client.patch({
        'row': {
          ...testSession().json,
          'archived': false,
          'sidechain': false,
          'activityVersion': 1,
          'message_count': 42,
          'title': 'Updated in place',
        },
      });
      await tester.pump();
      expect(h.title, 'Updated in place');
      expect(h.host.catalog!.sessions.single.messageCount, 42);
      expect(h.host.catalog!.sessions.single.continuation?.status, 'running');
      h.client.patch({
        'activityVersion': 3,
        'continuation': null,
        'externalTurn': null,
      });
      await tester.pump();
      expect(h.host.catalog!.sessions.single.continuation, isNull);
      expect(h.host.catalogReadSnapshot, same(before));
      expect(h.host.catalogRequestOrder, order);
      expect(h.host.isSessionExcluded('session-test'), isTrue);
      expect(h.client.catalogReads, 1);
      expect(h.client.accessReads, 0);

      // Older hosts send a bare invalidation. Unknown rows also need a GET.
      h.client.catalogTitle = 'Confirmed by GET';
      h.client.patch({
        'sessionId': 'not-in-this-projection',
        'title': 'Unverified',
      });
      h.client.emit('catalog-invalidated');
      await tester.pump(const Duration(seconds: 4));
      expect(h.client.catalogReads, 1);
      await tester.pump(const Duration(seconds: 1));
      expect(h.client.catalogReads, 2);
      expect(h.title, 'Confirmed by GET');
      await tester.pump(interval);
      expect(h.client.catalogReads, 2);
    },
  );

  testWidgets(
    'activity stays current during a read-state fallback and after its reply',
    (tester) async {
      final h = _Harness(tester);
      addTearDown(h.host.dispose);
      h.host.setCatalogSurface(Object(), visible: true);
      await h.connect();
      final reply = h.client.catalogBarrier = Completer<void>();
      h.client.patch({'updatedAt': '2026-12-03T00:00:00Z'});
      await tester.pump(interval);
      expect(h.client.catalogReads, 2);

      h.client.patch({
        'activityVersion': 7,
        'continuation': {'status': 'running'},
        'externalTurn': null,
      });
      await tester.pump();
      expect(h.host.catalog!.sessions.single.continuation?.status, 'running');

      reply.complete();
      await tester.pump();
      expect(h.host.catalog!.sessions.single.continuation?.status, 'running');
      expect(h.host.catalogReadSnapshot!.sessions.single.continuation, isNull);
      await tester.pump(interval);
      expect(h.client.catalogReads, 2);
    },
  );

  testWidgets(
    'a notice during access is covered by the directory read it precedes',
    (tester) async {
      final h = _Harness(tester);
      addTearDown(h.host.dispose);
      await h.connect();
      h.host.setCatalogVisible(true);
      final barrier = h.client.accessBarrier = Completer<void>();
      h.client.emit('catalog-invalidated');
      await tester.pump(interval);
      expect(h.client.accessReads, 1);
      expect(h.client.catalogReads, 1);

      h.client.catalogTitle = 'Changed while checking access';
      h.client.emit('catalog-invalidated');
      await tester.pump(const Duration(seconds: 1));
      barrier.complete();
      await tester.pump();
      expect(h.title, 'Changed while checking access');
      expect(h.client.catalogReads, 2);
      await tester.pump(interval);
      expect(h.client.catalogReads, 2);
    },
  );

  testWidgets(
    'a change after a catalog request started gets one trailing read',
    (tester) async {
      final h = _Harness(tester);
      addTearDown(h.host.dispose);
      await h.connect();
      h.host.setCatalogVisible(true);
      final barrier = h.client.catalogBarrier = Completer<void>();
      h.client.catalogTitle = 'Before the last change';
      h.client.emit('catalog-invalidated');
      await tester.pump(interval);
      expect(h.client.catalogReads, 2);

      h.client.catalogTitle = 'After the last change';
      h.client.emit('catalog-invalidated');
      h.client.emit('catalog-invalidated');
      await tester.pump(const Duration(seconds: 3));
      expect(h.client.catalogReads, 2);
      barrier.complete();
      await tester.pump(Duration.zero);
      expect(h.title, 'Before the last change');
      expect(h.client.catalogReads, 2);

      await tester.pump(const Duration(seconds: 2));
      expect(h.title, 'After the last change');
      expect(h.client.catalogReads, 3);
      await tester.pump(interval);
      expect(h.client.catalogReads, 3);
    },
  );

  testWidgets(
    'control events reconcile receipts without a catalog or access read',
    (tester) async {
      final h = _Harness(tester);
      addTearDown(h.host.dispose);
      await h.connect();
      h.host.setCatalogVisible(true);
      h.client.pending = const [
        PendingControl(requestId: 'request-a', kind: 'send'),
      ];
      h.host.pending = h.client.pending;
      final barrier = h.client.receiptBarrier = Completer<void>();
      h.client.emit('control-changed');
      await tester.pump(Duration.zero);
      expect(h.client.receiptChecks, 1);
      h.host.setCatalogVisible(false);
      h.client.emit('control-changed');
      h.client.emit('control-changed');
      await tester.pump(Duration.zero);
      expect(h.client.receiptChecks, 1);

      h.client.pending = [];
      barrier.complete();
      await tester.pump(interval);
      expect(h.client.receiptChecks, 2);
      expect(h.host.pending, isEmpty);
      expect(h.client.catalogReads, 1);
      expect(h.client.accessReads, 0);
    },
  );

  testWidgets('a late receipt read cannot revive controls after revocation', (
    tester,
  ) async {
    final h = _Harness(tester);
    addTearDown(h.host.dispose);
    await h.connect();
    h.client.pending = const [
      PendingControl(requestId: 'request-a', kind: 'send'),
    ];
    h.host.pending = h.client.pending;
    final barrier = h.client.receiptBarrier = Completer<void>();
    h.client.emit('control-changed');
    await tester.pump(Duration.zero);
    expect(h.client.receiptChecks, 1);

    h.client.identity = Access.fromJson({'status': 'ended'});
    h.client.emit('access-ended');
    await tester.pump(Duration.zero);
    expect(h.host.pending, isEmpty);

    barrier.complete();
    await tester.pump(Duration.zero);
    expect(h.host.pending, isEmpty);
    expect(h.client.catalogReads, 1);
  });

  testWidgets(
    'a stream read failure obeys retry timing and waits while hidden',
    (tester) async {
      final h = _Harness(tester);
      addTearDown(h.host.dispose);
      await h.connect();
      h.host.setCatalogVisible(true);
      h.client.catalogError = const ApiException(
        'rate_limited',
        statusCode: 429,
      );
      h.client.emit('catalog-invalidated');
      await tester.pump(interval);
      expect(h.client.catalogReads, 2);

      h.host.setCatalogVisible(false);
      h.client.catalogError = null;
      h.client.catalogTitle = 'Recovered';
      h.client.emit('catalog-invalidated');
      await tester.pump(interval * 2);
      expect(h.client.catalogReads, 2);
      expect(h.title, 'Initial');
      h.host.setCatalogVisible(true);
      await tester.pump(Duration.zero);
      expect(h.client.catalogReads, 3);
      expect(h.title, 'Recovered');
    },
  );

  testWidgets(
    'catalog stream and actual GET failures have distinct diagnostics',
    (tester) async {
      final diagnostics = AppDiagnostics();
      final h = _Harness(tester, diagnostics: diagnostics);
      addTearDown(diagnostics.dispose);
      addTearDown(h.host.dispose);
      await h.connect();

      h.client.updates.addError(
        const ApiException('connection_failed', statusCode: 503),
      );
      await tester.pump(Duration.zero);
      await tester.pump(interval);
      expect(h.client.catalogReads, 1);

      h.client.catalogError = const ApiException(
        'rate_limited',
        statusCode: 429,
      );
      h.host.setCatalogVisible(true);
      await tester.pump(Duration.zero);
      expect(h.client.catalogReads, 2);

      final events = (diagnostics.snapshot()['events'] as List).cast<Map>();
      expect(
        events
            .where((event) => event['kind'] == 'error')
            .map((event) => (event['request'], event['httpStatus'])),
        [('catalogStream', 503), ('catalog', 429)],
      );

      h.client.catalogError = null;
      await tester.pump(interval);
      expect(h.client.catalogReads, 2);
      await tester.pump(interval);
      expect(h.client.catalogReads, 3);
    },
  );

  testWidgets('leaving during access preflight defers the actual catalog GET', (
    tester,
  ) async {
    final h = _Harness(tester);
    addTearDown(h.host.dispose);
    await h.connect();
    h.host.setCatalogVisible(true);
    final barrier = h.client.accessBarrier = Completer<void>();
    h.client.emit('catalog-invalidated');
    await tester.pump(interval);
    expect(h.client.accessReads, 1);
    expect(h.client.catalogReads, 1);

    h.host.setCatalogVisible(false);
    barrier.complete();
    await tester.pump(interval);
    expect(h.client.catalogReads, 1);

    h.host.setCatalogVisible(true);
    await tester.pump(Duration.zero);
    expect(h.client.catalogReads, 2);
  });

  testWidgets('a queued invalidation cannot transfer to another computer', (
    tester,
  ) async {
    final h = _Harness(tester);
    addTearDown(h.host.dispose);
    await h.connect();
    h.host.setCatalogVisible(true);
    final previous = h.client;
    previous.emit('catalog-invalidated');
    await tester.pump(Duration.zero);
    await h.host.connect('https://other.example.test');
    await tester.pump(interval);
    expect(previous.catalogReads, 1);
    expect(h.client.catalogReads, 1);
    expect(h.title, 'Initial');
  });
}
