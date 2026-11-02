import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/hosts/computer_switcher_sheet.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/computer_switcher.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _first = 'https://first.example.test';
const _second = 'https://second.example.test';

ConversationCatalog _catalog(String title) => ConversationCatalog.fromJson({
  'sessions': [
    {...testSession().json, 'title': title, 'pendingInteraction': true},
  ],
  'workspaces': [
    {'id': 'workspace-test', 'name': 'Synthetic'},
  ],
});

class _Client extends FakeHostClient {
  _Client(super.connection, {this.title = 'Fresh', this.offline = false}) {
    identity = null;
  }
  String title;
  bool offline;
  Object? catalogFailure;
  Completer<Access>? connectionResult, accessResult;
  Completer<ConversationCatalog>? catalogResult;
  int connections = 0, accessReads = 0;

  @override
  Future<Access> connect() async {
    ++connections;
    if (offline) throw const ApiException('connection_failed');
    final result =
        await (connectionResult?.future ?? Future.value(approvedAccess()));
    identity = result;
    return result;
  }

  @override
  Future<Access> access() async {
    ++accessReads;
    if (offline) throw const ApiException('connection_failed');
    if (accessResult case final result?) return identity = await result.future;
    return identity ??= approvedAccess();
  }

  @override
  Future<ConversationCatalog> catalog() async {
    if (catalogFailure != null) throw catalogFailure!;
    return catalogResult?.future ?? _catalog(title);
  }
}

Future<void> _until(bool Function() ready) async {
  for (var i = 0; i < 300; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail('Snapshot restore did not settle');
}

Future<void> _seed(MemorySecrets store, String address, String title) async {
  await SecureHostCredentials(store).write(
    HostRepository.connection(address).storageKey,
    HostCredentials(bearerToken: 'synthetic-pairing'),
  );
  final host = HostRepository(
    store,
    clientFactory: (c, _, _) => _Client(c, title: title),
  );
  await host.initialize();
  await host.connect(address, name: title);
  host.dispose();
}

void main() {
  test(
    'cold offline startup restores last selected computer and its directory',
    () async {
      final store = MemorySecrets();
      await _seed(store, _first, 'First computer');
      await _seed(store, _second, 'Second computer');
      // Selecting an offline saved computer still makes it the next default.
      final selector = HostRepository(
        store,
        clientFactory: (c, _, _) => _Client(c, offline: true),
      );
      await selector.initialize();
      await _until(() => selector.current != null && !selector.busy);
      await expectLater(selector.connect(_first), throwsA(isA<ApiException>()));
      selector.dispose();
      final host = HostRepository(
        store,
        clientFactory: (c, _, _) => _Client(c, offline: true),
      );
      addTearDown(host.dispose);
      await host.initialize();
      await _until(() => host.current != null && !host.busy);
      expect(host.current!.address, _first);
      expect(host.current!.name, 'First computer');
      expect(host.catalog!.sessions.single.title, 'First computer');
      expect(host.catalog!.sessions.single.pendingInteraction, false);
      expect(host.catalogIsStale, true);
      expect(host.access, isNull);
      expect(host.catalogFetchedAt, isNotNull);
    },
  );

  test(
    'snapshot appears before a slow network response, restores no '
    'permissions and is usable once connect() approves its boot and device',
    () async {
      final store = MemorySecrets();
      await _seed(store, _first, 'Old title');
      final response = Completer<Access>();
      final fresh = Completer<ConversationCatalog>();
      late _Client client;
      final host = HostRepository(
        store,
        clientFactory: (c, _, _) => client = _Client(c)
          ..connectionResult = response
          ..catalogResult = fresh,
      );
      addTearDown(host.dispose);
      await host.initialize();
      await _until(() => host.hasCatalogSnapshot && host.client != null);
      expect(host.catalog!.sessions.single.title, 'Old title');
      expect(host.busy, true);
      expect(host.access, isNull);
      // connect() 返回之前，快照只是导航元数据：仍显示正在连接。
      expect(host.catalogIsStale, true);
      expect(host.catalogIsCached, false);
      expect(computerConnection(host), ComputerConnection.connecting);
      final reading = host.ensureConnected();
      response.complete(approvedAccess());
      // 同一 boot 和设备获批：快照立即可用、电脑在线，新目录还在读。
      await _until(() => host.catalogIsCached);
      expect(host.catalog!.sessions.single.title, 'Old title');
      expect(host.catalog!.sessions.single.pendingInteraction, false);
      expect(host.catalogIsStale, false);
      expect(host.busy, true);
      expect(host.connecting, false);
      expect(computerConnection(host), ComputerConnection.online);
      fresh.complete(_catalog('Fresh'));
      await reading;
      expect(client.connections, 1);
      expect(host.catalog!.sessions.single.title, 'Fresh');
      expect(host.catalogIsStale, false);
      expect(host.catalogIsCached, false);
    },
  );

  test(
    'transient refresh failure preserves a successful directory snapshot',
    () async {
      late _Client client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (c, _, _) => client = _Client(c),
      );
      addTearDown(host.dispose);
      await host.connect(_first);
      final snapshot = host.catalog;
      client.offline = true;
      await expectLater(host.refresh(), throwsA(isA<ApiException>()));
      expect(host.catalog, same(snapshot));
      expect(host.catalogIsStale, true);
      client.offline = false;
      client.title = 'Updated';
      await host.ensureConnected();
      expect(host.catalog!.sessions.single.title, 'Updated');
      expect(host.catalogIsStale, false);
    },
  );

  test('a retry keeps stale rows gated until access is confirmed, then shows '
      'them until a fresh directory arrives', () async {
    late _Client client;
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (c, _, _) => client = _Client(c),
    );
    addTearDown(host.dispose);
    await host.connect(_first);
    client.offline = true;
    await expectLater(host.refresh(), throwsA(isA<ApiException>()));
    client.offline = false;
    final confirmed = Completer<Access>();
    final result = Completer<ConversationCatalog>();
    client
      ..accessResult = confirmed
      ..catalogResult = result;
    final retry = host.refresh();
    await _until(() => client.accessReads == 2);
    // 先前获批的访问不算数：这次读到访问之前，留下的行仍不可用。
    expect(host.error, isNull);
    expect(host.busy, true);
    expect(host.access?.approved, true);
    expect(host.catalogIsStale, true);
    // Loading feedback belongs to this manual read, not to computer health.
    expect(computerConnection(host), ComputerConnection.online);
    confirmed.complete(approvedAccess());
    // 同一 boot 和设备获批：留下的行重新可用、电脑在线，新目录还在读。
    await _until(() => host.catalogIsCached);
    expect(host.busy, true);
    expect(host.catalogIsStale, false);
    expect(computerConnection(host), ComputerConnection.online);
    expect(host.catalog!.sessions.single.title, 'Fresh');
    result.complete(_catalog('Verified'));
    await retry;
    expect(host.catalogIsStale, false);
    expect(host.catalogIsCached, false);
    expect(host.catalog!.sessions.single.title, 'Verified');
  });

  test('an old index write cannot replace a newer offline selection', () async {
    final store = MemorySecrets();
    await _seed(store, _first, 'First');
    await _seed(store, _second, 'Second');
    var secondOffline = false;
    final host = HostRepository(
      store,
      clientFactory: (c, _, _) => _Client(
        c,
        title: c.baseUri.origin == _second ? 'Second' : 'First',
        offline: c.baseUri.origin == _second && secondOffline,
      ),
    );
    addTearDown(host.dispose);
    await host.initialize();
    await _until(() => host.current != null && !host.busy);
    await host.connect(_first);
    final writeStarted = Completer<void>(), releaseWrite = Completer<void>();
    store.beforeWrite = (key, _) async {
      if (key == 'host.index.v1' && !writeStarted.isCompleted) {
        writeStarted.complete();
        await releaseWrite.future;
      }
    };
    final refreshingFirst = host.refresh();
    await writeStarted.future;
    // Switching to a known offline computer persists the selection before its
    // connection result, while the older refresh is still writing its index.
    secondOffline = true;
    final selection = expectLater(
      host.connect(_second),
      throwsA(isA<ApiException>()),
    );
    await _until(() => host.current?.address == _second);
    releaseWrite.complete();
    await refreshingFirst;
    await selection;
    await _until(() => store.values['host.selection.v1'] == _second);
    expect(store.values['host.selection.v1'], _second);
    expect(host.current!.address, _second);
    expect(host.catalog!.sessions.single.title, 'Second');
  });

  test(
    'a directory stream error stays stale until a retry confirms access',
    () async {
      late _Client client;
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (c, _, _) => client = _Client(c),
      );
      addTearDown(host.dispose);
      await host.connect(_first);
      client.updates.addError(const ApiException('stream_recovery_failed'));
      await _until(() => host.refreshError != null);
      expect(host.catalogIsStale, true);
      expect(host.error, isNull);
      expect(computerConnection(host), ComputerConnection.online);
      final confirmed = Completer<Access>();
      final result = Completer<ConversationCatalog>();
      client
        ..accessResult = confirmed
        ..catalogResult = result;
      final retry = host.refresh();
      await _until(() => client.accessReads == 1);
      expect(host.error, isNull);
      expect(host.catalogIsStale, true);
      confirmed.complete(approvedAccess());
      await _until(() => host.catalogIsCached);
      expect(host.catalogIsStale, false);
      result.complete(_catalog('Verified after stream error'));
      await retry;
      expect(host.catalogIsStale, false);
      expect(host.catalogIsCached, false);
      expect(
        host.catalog!.sessions.single.title,
        'Verified after stream error',
      );
    },
  );

  test(
    'account revocation clears an unselected computer snapshot only',
    () async {
      final store = MemorySecrets();
      await _seed(store, _first, 'First');
      await _seed(store, _second, 'Second');
      final host = HostRepository(
        store,
        clientFactory: (c, _, _) => _Client(c, offline: true),
      );
      addTearDown(host.dispose);
      await host.initialize();
      await _until(() => host.current != null && !host.busy);
      expect(host.current!.address, _second);
      await host.clearComputerSnapshot(_first);
      expect(host.current!.address, _second);
      expect(host.catalog!.sessions.single.title, 'Second');
      await expectLater(host.connect(_first), throwsA(isA<ApiException>()));
      expect(host.catalog, isNull);
      await expectLater(host.connect(_second), throwsA(isA<ApiException>()));
      expect(host.catalog!.sessions.single.title, 'Second');
      await host.clearComputerSnapshot(_second);
      expect(host.current, isNull);
      expect(host.catalog, isNull);
      await expectLater(host.connect(_second), throwsA(isA<ApiException>()));
      expect(host.catalog, isNull);
    },
  );

  test(
    'known revocation deletes the disk snapshot before next cold launch',
    () async {
      final store = MemorySecrets();
      await _seed(store, _first, 'Private metadata');
      late _Client client;
      final host = HostRepository(
        store,
        clientFactory: (c, _, _) => client = _Client(c),
      );
      await host.initialize();
      await _until(() => host.client != null && !host.busy);
      client.identity = Access.fromJson({'status': 'ended'});
      host.synchronizeAccess();
      expect(host.catalog, isNull);
      expect(host.requiresAuthorization, true);
      await _until(
        () => !store.values.keys.any(
          (key) => key.startsWith('host.catalog.snapshot.'),
        ),
      );
      host.dispose();
      final restored = HostRepository(
        store,
        clientFactory: (c, _, _) => _Client(c, offline: true),
      );
      addTearDown(restored.dispose);
      await restored.initialize();
      await _until(() => restored.current != null && !restored.busy);
      expect(restored.catalog, isNull);
    },
  );

  test(
    'removed pairing credentials prevent offline cache restoration',
    () async {
      final store = MemorySecrets();
      await _seed(store, _first, 'Do not restore');
      await SecureHostCredentials(
        store,
      ).write(HostRepository.connection(_first).storageKey, null);
      final host = HostRepository(
        store,
        clientFactory: (c, _, _) => _Client(c, offline: true),
      );
      addTearDown(host.dispose);
      await host.initialize();
      await _until(() => host.current != null && !host.busy);
      expect(host.catalog, isNull);
    },
  );

  test(
    'account invalidation clears all hosts including snapshots not loaded yet',
    () async {
      final store = MemorySecrets();
      await _seed(store, _first, 'First');
      await _seed(store, _second, 'Second');
      final host = HostRepository(store);
      addTearDown(host.dispose);
      host.disconnect(clearCatalogSnapshots: true);
      await _until(
        () => !store.values.keys.any(
          (key) => key.startsWith('host.catalog.snapshot.'),
        ),
      );
      expect(host.catalog, isNull);
      expect(host.current, isNull);
    },
  );

  test(
    'late catalog cannot resurrect metadata after account invalidation',
    () async {
      final store = MemorySecrets();
      final result = Completer<ConversationCatalog>();
      late _Client client;
      final host = HostRepository(
        store,
        clientFactory: (c, _, _) => client = _Client(c)..catalogResult = result,
      );
      addTearDown(host.dispose);
      final connecting = host.connect(_first);
      await _until(() => host.access?.approved == true);
      host.disconnect(clearCatalogSnapshots: true);
      result.complete(_catalog('Private late catalog'));
      await connecting;
      await Future<void>.delayed(Duration.zero);
      expect(host.catalog, isNull);
      expect(
        store.values.keys.where(
          (key) => key.startsWith('host.catalog.snapshot.'),
        ),
        isEmpty,
      );
      expect(client.connections, 1);
    },
  );

  test(
    'a new boot or pairing never mixes its old directory with a failed fetch',
    () async {
      final store = MemorySecrets();
      await _seed(store, _first, 'Old boot');
      final response = Completer<Access>();
      final host = HostRepository(
        store,
        clientFactory: (c, _, _) => _Client(c)
          ..connectionResult = response
          ..catalogFailure = const ApiException('connection_failed'),
      );
      addTearDown(host.dispose);
      await host.initialize();
      await _until(() => host.hasCatalogSnapshot);
      response.complete(
        Access.fromJson({...approvedAccess().json, 'bootId': 'new-boot'}),
      );
      await _until(() => !host.busy);
      expect(host.catalog, isNull);
      expect(host.error, isNotNull);
    },
  );

  test(
    'empty or damaged local records never restore a random computer',
    () async {
      final store = MemorySecrets()..values['host.index.v1'] = jsonEncode([]);
      final host = HostRepository(store);
      addTearDown(host.dispose);
      await host.initialize();
      expect(host.current, isNull);
      expect(host.restoringSelection, false);
      store.values['host.index.v1'] = '{broken';
      await host.initialize();
      expect(host.current, isNull);
      expect(host.error, isA<FormatException>());
    },
  );
}
