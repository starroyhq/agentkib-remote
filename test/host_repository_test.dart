import 'dart:async';
import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';

void main() {
  test(
    'manual and QR connections reject query credentials and unsafe HTTP destinations',
    () {
      expect(
        HostRepository.connection(
          'https://example.test/#/pair',
        ).baseUri.toString(),
        'https://example.test',
      );
      expect(HostRepository.connection('http://192.168.1.2:4222').isLan, true);
      for (final address in [
        'http://example.test:80',
        'http://127.0.0.1:4222',
        'http://192.168.1.2',
        'https://u:p@example.test',
        'https://example.test/?token=secret',
        'https://example.test/evil',
        'javascript:alert(1)',
        'https://example.test/#/evil',
      ]) {
        expect(
          () => HostRepository.connection(address),
          throwsA(anything),
          reason: address,
        );
      }
    },
  );
  test(
    'late connection cannot replace selected host or add its catalog',
    () async {
      final delayed = Completer<Access>(), clients = <FakeHostClient>[];
      final repo = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) {
          final client = FakeHostClient(connection);
          clients.add(client);
          if (clients.length == 1) client.onConnect = () => delayed.future;
          return client;
        },
      );
      addTearDown(repo.dispose);
      final first = repo.connect('https://one.example.test');
      await repo.connect('https://two.example.test');
      delayed.complete(approvedAccess('one'));
      await first;
      expect(repo.current!.address, 'https://two.example.test');
      expect(repo.access!.device!.id, 'phone');
      expect(repo.saved.map((v) => v.address), ['https://two.example.test']);
      expect(clients.first.closed, true);
    },
  );
  test('late logout of previous host does not disconnect new host', () async {
    final delayed = Completer<void>(), clients = <FakeHostClient>[];
    final repo = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        final client = FakeHostClient(connection);
        clients.add(client);
        return client;
      },
    );
    addTearDown(repo.dispose);
    await repo.connect('https://one.example.test');
    clients.first.onLogout = () => delayed.future;
    final logout = repo.endAccess();
    await repo.connect('https://two.example.test');
    delayed.complete();
    await logout;
    expect(repo.current!.address, 'https://two.example.test');
    expect(repo.access!.approved, true);
    expect(repo.saved.map((v) => v.address), ['https://two.example.test']);
  });
  test(
    'startup saved hosts cannot overwrite a connection selected during storage read',
    () async {
      final stored = Completer<String?>(), secrets = MemorySecrets();
      secrets.beforeRead = (_) => stored.future;
      final repo = HostRepository(
        secrets,
        clientFactory: (connection, _, _) => FakeHostClient(connection),
      );
      addTearDown(repo.dispose);
      final startup = repo.initialize();
      await repo.connect('https://new.example.test');
      stored.complete(
        jsonEncode([
          {'address': 'https://old.example.test', 'name': 'Old'},
        ]),
      );
      await startup;
      expect(repo.saved.single.address, 'https://new.example.test');
    },
  );
  test('revocation removes catalog immediately', () async {
    late FakeHostClient client;
    final repo = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = FakeHostClient(connection),
    );
    addTearDown(repo.dispose);
    await repo.connect('https://one.example.test');
    expect(repo.catalog, isNotNull);
    client.identity = Access.fromJson({'status': 'ended'});
    repo.synchronizeAccess();
    expect(repo.catalog, isNull);
    expect(repo.access!.approved, false);
  });
  test(
    'credential stores isolate hosts and do not retain secrets in pending controls',
    () async {
      final secrets = MemorySecrets(),
          credentials = SecureHostCredentials(MemorySecrets());
      await credentials.write(
        'host-one',
        HostCredentials(bearerToken: 'synthetic-token'),
      );
      expect(await credentials.read('host-two'), isNull);
      expect(
        (await credentials.read('host-one'))!.bearerToken,
        'synthetic-token',
      );
      final pending = SecurePendingControls(secrets);
      const request = PendingControl(
        requestId: '6a44f107-15e7-41ab-a66d-f85bd9a84ace',
        kind: 'send',
        sessionId: 'test',
      );
      await pending.write('scope', [request]);
      expect((await pending.read('scope')).single.requestId, request.requestId);
      expect(jsonDecode(secrets.values.values.single), [
        {'requestId': request.requestId, 'kind': 'send', 'sessionId': 'test'},
      ]);
    },
  );
  test(
    'the real pending store keeps a delete and skips a kind it does not know',
    () async {
      final secrets = MemorySecrets();
      final pending = SecurePendingControls(secrets);
      const id = '6a44f107-15e7-41ab-a66d-f85bd9a84ace';
      // Every action a session menu can send is a kind the store can read.
      for (final action in AgentKibClient.sessionActions) {
        await pending.write('scope', [
          PendingControl(requestId: id, kind: action, sessionId: 's'),
        ]);
        expect((await pending.read('scope')).single.kind, action);
      }
      await pending.write('scope', [
        const PendingControl(
          requestId: id,
          kind: 'delete',
          sessionId: 's',
          agent: 'codex',
        ),
      ]);
      final read = await pending.read('scope');
      expect(read.single.kind, 'delete');
      expect(read.single.agent, 'codex');
      // An unreadable record is dropped, the readable one stays.
      secrets.values[secrets.values.keys.single] = jsonEncode([
        {'requestId': id, 'kind': 'from-the-future', 'sessionId': 's'},
        {'requestId': id, 'kind': 'send', 'sessionId': 's'},
      ]);
      expect((await pending.read('scope')).map((v) => v.kind), ['send']);
    },
  );
}
