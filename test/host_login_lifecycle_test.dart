import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _first = 'https://one.example.test';
const _second = 'https://two.example.test';
const _oldLogin = AccountLogin(
  accountId: 'account',
  sessionId: '11111111-1111-4111-8111-111111111111',
);
const _newLogin = AccountLogin(
  accountId: 'account',
  sessionId: '22222222-2222-4222-8222-222222222222',
);

class _Client extends FakeHostClient {
  _Client(super.connection, this.credentials);
  final CredentialStore credentials;
  Future<AccountBinding> Function()? binding;
  int bindings = 0, logouts = 0;
  @override
  Future<AccountBinding> bindAccountSession(String sessionId) async {
    ++bindings;
    return binding?.call() ?? AccountBinding.fromJson({'bound': true});
  }

  @override
  Future<Access> pair({
    required String code,
    required String deviceName,
  }) async {
    await credentials.write(
      connection.storageKey,
      HostCredentials(bearerToken: 'new-pairing'),
    );
    return identity = approvedAccess('new-pairing');
  }

  @override
  Future<void> logout() async {
    ++logouts;
    await onLogout?.call();
    if (!closed) await credentials.write(connection.storageKey, null);
    identity = Access.fromJson({'status': 'ended'});
  }
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'same-account recovery keeps pairing across sessions and restart',
    () async {
      final store = MemorySecrets();
      AccountLogin? login = _oldLogin;
      final clients = <_Client>[];
      HostRepository createHost() => HostRepository(
        store,
        accountLogin: () async => login,
        clientFactory: (connection, credentials, _) {
          final client = _Client(connection, credentials);
          clients.add(client);
          return client;
        },
      );
      final host = createHost();
      await host.connect(_first);
      await host.pair('12345678', 'phone');
      await _settle();
      await host.endLogin(definite: false);
      login = _newLogin;
      await host.adoptLogin();
      expect(host.saved.single.authorized, isTrue);
      expect(host.saved.single.login, _newLogin);
      expect(clients.every((client) => client.logouts == 0), isTrue);
      expect(
        (await SecureHostCredentials(
          store,
        ).read(HostRepository.connection(_first).storageKey))?.bearerToken,
        'new-pairing',
      );
      host.dispose();
      final restored = createHost();
      addTearDown(restored.dispose);
      await restored.initialize();
      expect(restored.saved.single.authorized, isTrue);
      expect(restored.saved.single.login, _newLogin);
      login = const AccountLogin(
        accountId: 'other-account',
        sessionId: 'new-session',
      );
      await restored.adoptLogin();
      expect(restored.saved.single.authorized, isFalse);
      expect(
        await SecureHostCredentials(
          store,
        ).read(HostRepository.connection(_first).storageKey),
        isNull,
      );
    },
  );

  test('an unbound response retries on the next refresh', () async {
    late _Client client;
    final host = HostRepository(
      MemorySecrets(),
      accountLogin: () async => _oldLogin,
      clientFactory: (connection, credentials, _) {
        client = _Client(connection, credentials)
          ..binding = () async => AccountBinding.fromJson({
            'bound': false,
            'reason': 'computer_signed_out',
          });
        return client;
      },
    );
    addTearDown(host.dispose);
    await host.connect(_first);
    await _settle();
    expect(client.bindings, 1);
    client.binding = () async => AccountBinding.fromJson({'bound': true});
    await host.refresh();
    await _settle();
    expect(client.bindings, 2);
    await host.refresh();
    await _settle();
    expect(client.bindings, 2);
  });

  test(
    'an old computer without account binding is not asked repeatedly',
    () async {
      late _Client client;
      final host = HostRepository(
        MemorySecrets(),
        accountLogin: () async => _oldLogin,
        clientFactory: (connection, credentials, _) {
          client = _Client(connection, credentials)
            ..binding = () async =>
                throw const ApiException('not_found', statusCode: 404);
          return client;
        },
      );
      addTearDown(host.dispose);
      await host.connect(_first);
      await _settle();
      await host.refresh();
      await _settle();
      expect(client.bindings, 1);
      expect(host.saved.single.login, _oldLogin);
    },
  );

  test(
    'a late account ending cannot end a new pairing on the same computer',
    () async {
      final store = MemorySecrets(), clients = <_Client>[];
      AccountLogin? login = _oldLogin;
      final host = HostRepository(
        store,
        accountLogin: () async => login,
        clientFactory: (connection, credentials, _) {
          final client = _Client(connection, credentials);
          clients.add(client);
          return client;
        },
      );
      addTearDown(host.dispose);
      await host.connect(_first);
      await _settle();
      final reply = Completer<void>();
      clients.first.onLogout = () => reply.future;
      login = null;
      final ending = host.endLogin(definite: true);
      await _settle();
      final reconnect = host.connect(_first);
      final repair = reconnect.then((_) => host.pair('12345678', 'phone'));
      await _settle();
      login = _newLogin;
      reply.complete();
      await Future.wait([ending, repair]);
      await _settle();
      expect(host.saved.single.authorized, isTrue);
      expect(host.saved.single.login, _newLogin);
      expect(host.access?.approved, isTrue);
      expect(
        (await SecureHostCredentials(
          store,
        ).read(HostRepository.connection(_first).storageKey))?.bearerToken,
        'new-pairing',
      );
    },
  );

  test(
    'ending multiple old pairings never logs out a successor client',
    () async {
      final store = MemorySecrets(), clients = <_Client>[];
      AccountLogin? login = _oldLogin;
      final host = HostRepository(
        store,
        accountLogin: () async => login,
        clientFactory: (connection, credentials, _) {
          final client = _Client(connection, credentials);
          clients.add(client);
          return client;
        },
      );
      addTearDown(host.dispose);
      await host.connect(_second);
      await _settle();
      await host.connect(_first);
      await _settle();
      final reply = Completer<void>();
      clients.last.onLogout = () => reply.future;
      login = null;
      final ending = host.endLogin(definite: true);
      await _settle();
      final reconnect = host.connect(_second);
      await _settle();
      login = _newLogin;
      reply.complete();
      await Future.wait([ending, reconnect]);
      await host.pair('12345678', 'phone');
      await _settle();
      expect(clients.last.logouts, 0);
      final next = host.saved.firstWhere((entry) => entry.address == _second);
      expect(next.authorized, isTrue);
      expect(next.login, _newLogin);
    },
  );

  test(
    'a stale account adoption cannot link an independent new pairing',
    () async {
      final clients = <_Client>[];
      AccountLogin? login = _newLogin;
      final host = HostRepository(
        MemorySecrets(),
        accountLogin: () async => login,
        clientFactory: (connection, credentials, _) {
          final client = _Client(connection, credentials);
          clients.add(client);
          return client;
        },
      );
      addTearDown(host.dispose);
      // Another account's old pairing makes adoption await a remote logout.
      await host.connect(_first);
      await _settle();
      host.saved = [
        const SavedHost(
          address: _first,
          name: 'One',
          login: AccountLogin(accountId: 'other', sessionId: 'old-session'),
        ),
        const SavedHost(address: _second, name: 'Two'),
      ];
      final reply = Completer<void>();
      clients.last.onLogout = () => reply.future;
      final adopting = host.adoptLogin();
      await _settle();
      login = null;
      await host.endLogin(definite: false);
      final reconnect = host.connect(_second);
      reply.complete();
      await Future.wait([adopting, reconnect]);
      await host.pair('12345678', 'phone');
      await _settle();
      expect(
        host.saved.firstWhere((entry) => entry.address == _second).login,
        isNull,
      );
    },
  );

  test(
    'startup account ending does not remove a pairing made while the index was loading',
    () async {
      final store = MemorySecrets(), read = Completer<String?>();
      store.beforeRead = (key) async =>
          key == 'host.index.v1' ? read.future : store.values[key];
      final credentials = SecureHostCredentials(store);
      await credentials.write(
        HostRepository.connection(_second).storageKey,
        HostCredentials(bearerToken: 'old-other-computer'),
      );
      final host = HostRepository(
        store,
        clientFactory: (connection, credentials, _) =>
            _Client(connection, credentials),
      );
      addTearDown(host.dispose);
      final initializing = host.initialize();
      final ending = host.endLogin(definite: true);
      await host.connect(_first);
      await host.pair('12345678', 'phone');
      read.complete(
        jsonEncode([
          const SavedHost(
            address: _first,
            name: 'Old',
            login: _oldLogin,
          ).toJson(),
          const SavedHost(
            address: _second,
            name: 'Other',
            login: _oldLogin,
          ).toJson(),
        ]),
      );
      await Future.wait([initializing, ending]);
      expect(
        host.saved.firstWhere((entry) => entry.address == _first).authorized,
        isTrue,
      );
      expect(
        host.saved.firstWhere((entry) => entry.address == _second).authorized,
        isFalse,
      );
      expect(host.access?.approved, isTrue);
      expect(
        (await SecureHostCredentials(
          store,
        ).read(HostRepository.connection(_first).storageKey))?.bearerToken,
        'new-pairing',
      );
      expect(
        await credentials.read(HostRepository.connection(_second).storageKey),
        isNull,
      );
    },
  );

  test(
    'startup account invalidation still cleans the saved host index',
    () async {
      final store = MemorySecrets(), read = Completer<String?>();
      store.beforeRead = (key) async =>
          key == 'host.index.v1' ? read.future : store.values[key];
      final credentials = SecureHostCredentials(store);
      final connection = HostRepository.connection(_first);
      await credentials.write(
        connection.storageKey,
        HostCredentials(bearerToken: 'old-pairing'),
      );
      final host = HostRepository(
        store,
        clientFactory: (connection, credentials, _) =>
            _Client(connection, credentials),
      );
      addTearDown(host.dispose);
      final initializing = host.initialize();
      // main.dart disconnects as soon as refresh rejects the restored account.
      host.disconnect(clearCatalogSnapshots: true);
      final ending = host.endLogin(definite: true);
      read.complete(
        jsonEncode([
          const SavedHost(
            address: _first,
            name: 'One',
            login: _oldLogin,
          ).toJson(),
        ]),
      );
      await Future.wait([initializing, ending]);
      expect(host.saved.single.authorized, isFalse);
      expect(host.saved.single.login, isNull);
      expect(await credentials.read(connection.storageKey), isNull);
      expect(host.client, isNull);
    },
  );
}
