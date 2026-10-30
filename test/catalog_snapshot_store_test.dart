import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/hosts/catalog_snapshot_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _one = 'https://one.synthetic.test';
const _two = 'https://two.synthetic.test';
final _fetchedAt = DateTime.utc(2026, 10, 16, 12);

JsonMap _session(String id, {String? origin = 'interactive'}) => {
  'id': id,
  'workspace_id': 'workspace-test',
  'agent': 'codex',
  'title': 'Synthetic $id',
  'availability': 'readable',
  'archived': false,
  'origin': ?origin,
};

ConversationCatalog _catalog({List<JsonMap>? sessions}) =>
    ConversationCatalog.fromJson({
      'sessions': sessions ?? [_session('session-test')],
      'workspaces': [
        {'id': 'workspace-test', 'name': 'Synthetic workspace'},
      ],
    });

Map<String, Object?> _record(MemorySecrets secrets) =>
    jsonDecode(secrets.values.values.single) as Map<String, Object?>;

class _ObservedSecrets extends MemorySecrets {
  final deleted = <String>[];
  bool failReads = false, failWrites = false;
  String? failingDelete;

  @override
  Future<String?> read(String key) async {
    if (failReads) throw StateError('Synthetic read failure');
    return super.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    if (failWrites) throw StateError('Synthetic write failure');
    await super.write(key, value);
  }

  @override
  Future<void> delete(String key) async {
    deleted.add(key);
    if (key == failingDelete) throw StateError('Synthetic delete failure');
    await super.delete(key);
  }
}

void main() {
  test(
    'stores only directory metadata and the approved host identity',
    () async {
      final secrets = MemorySecrets();
      final store = CatalogSnapshotStore(secrets);
      final catalog = ConversationCatalog.fromJson({
        'sessions': [
          {
            ..._session('session-test'),
            'pendingInteraction': true,
            'created_at': '2026-10-01T09:00:00Z',
            'updated_at': 1792123200000,
            'message_count': 12,
            'git_branch': 'synthetic-branch',
            'forked_from_session_id': 'parent-test',
            'spawned_by_session_id': 'spawner-test',
            'content': 'body-sentinel',
            'messages': ['body-sentinel'],
            'prompt': 'prompt-sentinel',
            'tool_output': 'tool-sentinel',
            'live': {'sendEnabled': true},
            'indexedSessionIds': ['unused-index-identity'],
          },
        ],
        'workspaces': [
          {
            'id': 'workspace-test',
            'name': 'Synthetic workspace',
            'path': '/private/path-sentinel',
            'prompt': 'workspace-prompt-sentinel',
          },
        ],
        'indexEnabled': true,
        'access': {'cookie': 'cookie-sentinel'},
      });
      final access = Access.fromJson({
        ...approvedAccess().json,
        'csrfToken': 'csrf-sentinel',
        'bearerToken': 'token-sentinel',
        'cookie': 'access-cookie-sentinel',
      });

      await store.write(_one, catalog, access: access, fetchedAt: _fetchedAt);
      final snapshot = (await store.read(_one))!;
      expect(snapshot.fetchedAt, _fetchedAt);
      expect(snapshot.bootId, 'boot-test');
      expect(snapshot.deviceId, 'phone');
      expect(snapshot.catalog.sessions.single.json, {
        ..._session('session-test'),
        'pendingInteraction': false,
        'created_at': '2026-10-01T09:00:00Z',
        'updated_at': 1792123200000,
        'message_count': 12,
        'git_branch': 'synthetic-branch',
        'forked_from_session_id': 'parent-test',
        'spawned_by_session_id': 'spawner-test',
      });
      expect(snapshot.catalog.workspaces!.single.json, {
        'id': 'workspace-test',
        'name': 'Synthetic workspace',
      });
      expect(snapshot.catalog.indexEnabled, false);
      final raw = secrets.values.values.single;
      for (final excluded in [
        'body-sentinel',
        'prompt-sentinel',
        'tool-sentinel',
        'path-sentinel',
        'cookie-sentinel',
        'csrf-sentinel',
        'token-sentinel',
        'sendEnabled',
        'unused-index-identity',
      ]) {
        expect(raw, isNot(contains(excluded)), reason: excluded);
      }
      expect(catalog.sessions.single.pendingInteraction, true);
      expect(_record(secrets).keys.toSet(), {
        'version',
        'address',
        'bootId',
        'deviceId',
        'fetchedAt',
        'catalog',
      });
    },
  );

  test('only explicit internal origins are excluded', () async {
    final secrets = MemorySecrets();
    final store = CatalogSnapshotStore(secrets);
    await store.write(
      _one,
      _catalog(
        sessions: [
          _session('interactive'),
          _session('unknown', origin: 'future-origin'),
          _session('missing-origin', origin: null),
          {
            ..._session('fork', origin: 'fork'),
            'title': 'Synthetic subagent-like title',
            'forked_from_session_id': 'parent',
            'spawned_by_session_id': 'parent',
            'sidechain': true,
          },
          _session('internal-auxiliary', origin: 'auxiliary'),
          _session('internal-execution', origin: 'execution'),
        ],
      ),
      access: approvedAccess(),
    );

    final snapshot = (await store.read(_one))!;
    expect(snapshot.catalog.sessions.map((value) => value.id), [
      'interactive',
      'unknown',
      'missing-origin',
      'fork',
    ]);
    final fork = snapshot.catalog.sessions.last;
    expect(fork.forkedFromSessionId, 'parent');
    expect(fork.spawnedBySessionId, 'parent');
    expect(secrets.values.values.single, isNot(contains('internal-')));
  });

  test(
    'read reapplies the whitelist and removes injected live state',
    () async {
      final secrets = MemorySecrets();
      final store = CatalogSnapshotStore(secrets);
      await store.write(_one, _catalog(), access: approvedAccess());
      final record = _record(secrets);
      record['access'] = approvedAccess().json;
      record['catalog'] = {
        'sessions': [
          {
            ..._session('injected'),
            'pendingInteraction': true,
            'prompt': 'injected-prompt',
            'live': {'sendEnabled': true},
            'truncated': true,
          },
          _session('hidden', origin: 'auxiliary'),
        ],
        'workspaces': [
          {'id': 'workspace-test', 'name': 'Synthetic', 'path': '/private'},
        ],
        'indexEnabled': true,
        'sendEnabled': true,
      };
      secrets.values[secrets.values.keys.single] = jsonEncode(record);

      final snapshot = (await store.read(_one))!;
      expect(snapshot.catalog.sessions.single.json, {
        ..._session('injected'),
        'pendingInteraction': false,
      });
      expect(snapshot.catalog.workspaces!.single.json, {
        'id': 'workspace-test',
        'name': 'Synthetic',
      });
      expect(snapshot.catalog.indexEnabled, false);
    },
  );

  test(
    'hosts have separate keys and copied records cannot cross hosts',
    () async {
      final secrets = MemorySecrets();
      final store = CatalogSnapshotStore(secrets);
      await store.write(_one, _catalog(), access: approvedAccess('device-one'));
      final firstKey = secrets.values.keys.single;
      final firstValue = secrets.values[firstKey]!;
      expect(await store.read(_two), isNull);
      await store.write(
        _two,
        _catalog(sessions: [_session('host-two')]),
        access: approvedAccess('device-two'),
      );
      expect(secrets.values, hasLength(2));
      expect((await store.read(_one))!.deviceId, 'device-one');
      expect((await store.read(_two))!.deviceId, 'device-two');

      final secondKey = secrets.values.keys.singleWhere(
        (key) => key != firstKey,
      );
      secrets.values[secondKey] = firstValue;
      expect(await store.read(_two), isNull);
      expect(
        (await store.read(_one))!.catalog.sessions.single.id,
        'session-test',
      );
    },
  );

  test(
    'remove waits for an in-flight write before a subsequent read',
    () async {
      final secrets = _ObservedSecrets();
      final store = CatalogSnapshotStore(secrets);
      final entered = Completer<void>(), release = Completer<void>();
      secrets.beforeWrite = (_, _) async {
        entered.complete();
        await release.future;
      };
      final writing = store.write(_one, _catalog(), access: approvedAccess());
      await entered.future;
      final removing = store.remove(_one);
      final reading = store.read(_one);
      expect(secrets.deleted, isEmpty);
      release.complete();
      await writing;
      await removing;
      expect(await reading, isNull);
      expect(secrets.deleted, hasLength(1));
      expect(secrets.values, isEmpty);
    },
  );

  test(
    'clear is queued after writes and removes every selected host',
    () async {
      final secrets = _ObservedSecrets();
      final store = CatalogSnapshotStore(secrets);
      await store.write(_two, _catalog(), access: approvedAccess());
      final entered = Completer<void>(), release = Completer<void>();
      secrets.beforeWrite = (_, _) async {
        entered.complete();
        await release.future;
      };
      final writing = store.write(_one, _catalog(), access: approvedAccess());
      await entered.future;
      final clearing = store.clear([_one, _two, _one]);
      final reading = store.read(_one);
      release.complete();
      await writing;
      await clearing;
      expect(await reading, isNull);
      expect(await store.read(_two), isNull);
      expect(secrets.deleted, hasLength(2));
      expect(secrets.values, isEmpty);
    },
  );

  test(
    'bad data, unknown versions, invalid types and identities fail closed',
    () async {
      final secrets = MemorySecrets();
      final store = CatalogSnapshotStore(secrets);
      await store.write(_one, _catalog(), access: approvedAccess());
      final key = secrets.values.keys.single;
      final valid = _record(secrets);
      for (final invalid in <Object?>[
        null,
        [],
        {...valid, 'version': 99},
        {...valid, 'version': '1'},
        {...valid, 'address': _two},
        {...valid, 'bootId': ''},
        {...valid, 'deviceId': 123},
        {...valid, 'fetchedAt': false},
        {...valid, 'fetchedAt': 'invalid'},
        {...valid, 'catalog': []},
        {
          ...valid,
          'catalog': {'sessions': 'invalid'},
        },
        {
          ...valid,
          'catalog': {
            'sessions': [
              {..._session('bad'), 'archived': 'false'},
            ],
          },
        },
        {
          ...valid,
          'catalog': {
            'sessions': [
              {..._session('bad'), 'message_count': -1},
            ],
          },
        },
        {
          ...valid,
          'catalog': {
            'sessions': [
              {..._session('bad'), 'updated_at': {}},
            ],
          },
        },
        {
          ...valid,
          'catalog': {
            'sessions': [
              {..._session('bad'), 'id': ''},
            ],
          },
        },
      ]) {
        secrets.values[key] = jsonEncode(invalid);
        expect(await store.read(_one), isNull);
      }
      secrets.values[key] = '{';
      expect(await store.read(_one), isNull);
      secrets.values[key] = jsonEncode(valid);
      expect(await store.read(_one), isNotNull);
    },
  );

  test(
    'oversized fields are rejected instead of truncated on read and write',
    () async {
      final secrets = MemorySecrets();
      final store = CatalogSnapshotStore(secrets);
      await store.write(_one, _catalog(), access: approvedAccess());
      final key = secrets.values.keys.single;
      final previous = secrets.values[key]!;
      for (final oversized in [
        {'id': 'x' * 513},
        {'title': 'x' * 4097, 'truncated': true},
        {'agent': 'x' * 129},
        {'origin': 'x' * 129},
        {'forked_from_session_id': 'x' * 513},
      ]) {
        final catalog = _catalog(
          sessions: [
            {..._session('oversized'), ...oversized},
          ],
        );
        await store.write(_one, catalog, access: approvedAccess());
        expect(secrets.values[key], previous);

        final record = jsonDecode(previous) as Map<String, Object?>;
        record['catalog'] = catalog.json;
        secrets.values[key] = jsonEncode(record);
        expect(await store.read(_one), isNull);
        secrets.values[key] = previous;
      }
    },
  );

  test(
    'entry and encoded byte limits reject the complete replacement',
    () async {
      final secrets = MemorySecrets();
      final store = CatalogSnapshotStore(secrets);
      await store.write(_one, _catalog(), access: approvedAccess());
      final key = secrets.values.keys.single;
      final previous = secrets.values[key]!;
      final tooMany = ConversationCatalog.fromJson({
        'sessions': List.generate(
          CatalogSnapshotStore.maxEntries + 1,
          (index) => {'id': 'session-$index'},
        ),
      });
      final tooLarge = _catalog(
        sessions: List.generate(
          200,
          (index) => {..._session('session-$index'), 'title': '界' * 4096},
        ),
      );
      for (final catalog in [tooMany, tooLarge]) {
        await store.write(_one, catalog, access: approvedAccess());
        expect(secrets.values[key], previous);
        final record = jsonDecode(previous) as Map<String, Object?>;
        record['catalog'] = catalog.json;
        secrets.values[key] = jsonEncode(record);
        expect(await store.read(_one), isNull);
        secrets.values[key] = previous;
      }
      secrets.values[key] = 'x' * (CatalogSnapshotStore.maxBytes + 1);
      expect(await store.read(_one), isNull);
    },
  );

  test('empty catalogs remain valid snapshots', () async {
    final secrets = MemorySecrets();
    final store = CatalogSnapshotStore(secrets);
    await store.write(
      _one,
      ConversationCatalog.fromJson({'sessions': [], 'workspaces': []}),
      access: approvedAccess(),
    );
    final snapshot = (await store.read(_one))!;
    expect(snapshot.catalog.sessions, isEmpty);
    expect(snapshot.catalog.workspaces, isEmpty);
  });

  test('unapproved or incomplete access cannot create a snapshot', () async {
    final secrets = MemorySecrets();
    final store = CatalogSnapshotStore(secrets);
    for (final access in [
      Access.fromJson({'status': 'ended'}),
      Access.fromJson({'status': 'approved', 'bootId': 'boot-test'}),
      Access.fromJson({
        'status': 'approved',
        'device': {'id': 'phone'},
      }),
    ]) {
      await store.write(_one, _catalog(), access: access);
      expect(secrets.values, isEmpty);
    }
  });

  test(
    'storage failures do not poison the queue or prevent other deletions',
    () async {
      final secrets = _ObservedSecrets();
      final store = CatalogSnapshotStore(secrets);
      secrets.failWrites = true;
      await store.write(_one, _catalog(), access: approvedAccess());
      secrets.failWrites = false;
      await store.write(_one, _catalog(), access: approvedAccess());
      final firstKey = secrets.values.keys.single;
      await store.write(_two, _catalog(), access: approvedAccess());
      secrets.failReads = true;
      expect(await store.read(_one), isNull);
      secrets.failReads = false;
      expect(await store.read(_one), isNotNull);

      secrets.failingDelete = firstKey;
      await store.clear([_one, _two]);
      expect(secrets.deleted, hasLength(2));
      expect(await store.read(_two), isNull);
      secrets.failingDelete = null;
      await store.remove(_one);
      expect(secrets.values, isEmpty);
      await store.write(_one, _catalog(), access: approvedAccess());
      expect(await store.read(_one), isNotNull);
    },
  );
}
