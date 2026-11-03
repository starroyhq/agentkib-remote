import 'dart:convert';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/read_state_repository.dart';
import 'package:agentkib_remote/hosts/catalog_snapshot_store.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';
import 'support/read_state_fakes.dart';

void main() {
  test(
    'snapshot retains only stale read-state metadata, never reader scope or result bodies',
    () async {
      final secrets = MemorySecrets();
      final snapshots = CatalogSnapshotStore(secrets);
      await snapshots.write(
        'https://synthetic.example.test',
        ConversationCatalog.fromJson({
          'sessions': [
            {
              ...testSession().json,
              'readState': {
                ...readingState().json,
                'readerScope': 'scope-sentinel',
                'body': 'body-sentinel',
                'latestResult': {
                  ...readingState().latestResult!.json,
                  'text': 'text-sentinel',
                },
              },
            },
          ],
        }),
        access: approvedAccess(),
      );
      final restored = await snapshots.read('https://synthetic.example.test');
      expect(restored!.catalog.sessions.single.readState!.unread, isTrue);
      expect(restored.catalog.sessions.single.readState!.freshness, 'stale');
      final raw = jsonEncode(secrets.values);
      for (final sentinel in [
        'scope-sentinel',
        'body-sentinel',
        'text-sentinel',
        'csrfToken',
        'sendEnabled',
      ]) {
        expect(raw, isNot(contains(sentinel)));
      }
    },
  );
  test(
    'cold offline restored directory retains unread as stale without HTTP or ACK',
    () async {
      final secrets = MemorySecrets();
      const address = 'https://synthetic.example.test';
      final connection = HostRepository.connection(address);
      await SecureHostCredentials(secrets).write(
        connection.storageKey,
        HostCredentials(bearerToken: 'synthetic-pairing'),
      );
      final seed = HostRepository(
        secrets,
        clientFactory: (connection, _, _) => ReadingClient(connection),
      );
      await seed.connect(address);
      seed.dispose();
      late ReadingClient client;
      final host = HostRepository(
        secrets,
        clientFactory: (connection, _, _) {
          client = ReadingClient(connection)
            ..identity = null
            ..onConnect = () async =>
                throw const ApiException('connection_failed');
          return client;
        },
      );
      final repository = ReadStateRepository(host);
      addTearDown(repository.dispose);
      addTearDown(host.dispose);
      await host.initialize();
      for (var i = 0; i < 200 && (host.current == null || host.busy); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(host.access, isNull);
      expect(repository.supported, isTrue);
      expect(repository.state('session-test')!.unread, isTrue);
      expect(repository.state('session-test')!.freshness, 'stale');
      expect(repository.hasUnconfirmed, isTrue);
      await repository.acknowledge(
        'session-test',
        repository.state('session-test')!,
      );
      expect(client.readingGets, 0);
      expect(client.readingPosts, 0);
    },
  );
}
