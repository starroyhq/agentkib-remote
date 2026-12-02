import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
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

  int accessReads = 0, catalogReads = 0, receiptChecks = 0;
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

  void emit(String type) => updates.add(
    ConversationUpdate(
      state: ConversationState(sessionId: ''),
      event: HostEvent(type: type),
    ),
  );
}

class _Harness {
  _Harness(WidgetTester tester) {
    final clock = tester.binding.clock, start = clock.now();
    host = HostRepository(
      MemorySecrets(),
      catalogElapsed: () => clock.now().difference(start),
      clientFactory: (connection, _, _) => client = _Client(connection),
    );
  }

  late final HostRepository host;
  late _Client client;

  Future<void> connect() => host.connect('https://synthetic.example.test');

  String? get title => host.catalog?.sessions.single.title;
}

const interval = Duration(seconds: 10);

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

  testWidgets('sustained list invalidations cause at most six reads a minute', (
    tester,
  ) async {
    final h = _Harness(tester);
    addTearDown(h.host.dispose);
    await h.connect();
    h.host.setCatalogVisible(true);
    for (var tick = 0; tick < 30; tick++) {
      h.client.emit('catalog-invalidated');
      await tester.pump(const Duration(seconds: 2));
    }
    expect(h.client.catalogReads - 1, 6);
    expect(h.client.accessReads, 6);
  });

  testWidgets('opening Home returns to its five-second interval', (
    tester,
  ) async {
    final h = _Harness(tester);
    addTearDown(h.host.dispose);
    await h.connect();
    final list = Object(), home = Object();
    h.host.setCatalogSurface(list, visible: true);
    h.client.emit('catalog-invalidated');
    await tester.pump(const Duration(seconds: 6));
    expect(h.client.catalogReads, 1);

    h.host.setCatalogSurface(home, visible: true, home: true);
    await tester.pump(Duration.zero);
    expect(h.client.catalogReads, 2);

    h.client.emit('catalog-invalidated');
    await tester.pump(const Duration(seconds: 4));
    h.host.setCatalogSurface(home, visible: false);
    await tester.pump(const Duration(seconds: 5));
    expect(h.client.catalogReads, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(h.client.catalogReads, 3);
  });

  testWidgets(
    'hidden bursts wait for a visible list and are paced from the last read',
    (tester) async {
      final h = _Harness(tester);
      addTearDown(h.host.dispose);
      await h.connect();
      h.client.catalogTitle = 'Latest';
      for (var i = 0; i < 13; i++) {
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
      await tester.pump(interval - const Duration(seconds: 4));
      expect(h.client.catalogReads, 3);
      expect(h.client.accessReads, 2);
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

      await tester.pump(interval - const Duration(seconds: 3));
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
