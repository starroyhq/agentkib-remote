import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _device = '0123456789abcdef0123456789abcdef';
const _address = 'https://$_device.control.remote.agentkib.com';

Access _access({required bool paired, required bool bound}) => Access.fromJson({
  ...approvedAccess().json,
  'status': paired ? 'approved' : 'unpaired',
  'device': paired && bound ? approvedAccess().device!.json : null,
  'accountLogin': {
    'required': true,
    'bound': bound,
    'proofVersion': 1,
    'deviceId': _device,
    'challenge': 'h' * 43,
    if (bound) 'accountId': 'owner',
  },
});

DeviceLoginProof _proof() => DeviceLoginProof(
  code: 'c' * 43,
  codeVerifier: 'v' * 43,
  hostChallenge: 'h' * 43,
  redemptionId: 'r' * 43,
  expiresAt: DateTime.now().add(const Duration(minutes: 2)),
);

class _Host extends FakeHostClient {
  _Host(super.connection, {required this.paired}) {
    identity = _access(paired: paired, bound: false);
  }
  bool paired;
  int bindings = 0, pairingRequests = 0, catalogReads = 0;
  @override
  Future<AccountBinding> bindAccountProof({
    required String code,
    required String codeVerifier,
    required String hostChallenge,
    required String redemptionId,
  }) async {
    expect(code, 'c' * 43);
    expect(codeVerifier, 'v' * 43);
    expect(hostChallenge, 'h' * 43);
    expect(redemptionId, 'r' * 43);
    bindings++;
    identity = _access(paired: paired, bound: true);
    return AccountBinding.fromJson({'bound': true});
  }

  @override
  Future<Access> pair({
    required String code,
    required String deviceName,
  }) async {
    expect(identity!.accountLogin!.bound, isTrue);
    expect(code, '12345678');
    pairingRequests++;
    paired = true;
    return identity = _access(paired: true, bound: true);
  }

  @override
  Future<ConversationCatalog> catalog() {
    catalogReads++;
    expect(identity!.approved, isTrue);
    return super.catalog();
  }
}

void main() {
  for (final address in [
    'https://self-hosted.example.test',
    'https://$_device.control.remote.agentkib.com:8443',
    'https://${'f' * 32}.control.remote.agentkib.com',
  ]) {
    for (final bound in [false, true]) {
      test(
        'rejects proof forwarding through $address with bound=$bound',
        () async {
          var proofs = 0;
          late _Host client;
          final host = HostRepository(
            MemorySecrets(),
            requireOfficialAccount: true,
            accountId: () => 'owner',
            accountProof: (_) async {
              proofs++;
              return _proof();
            },
            clientFactory: (connection, _, _) {
              client = _Host(connection, paired: true)
                ..identity = _access(paired: true, bound: bound);
              return client;
            },
          );
          addTearDown(host.dispose);
          await expectLater(
            host.connect(address),
            throwsA(
              isA<ApiException>().having(
                (error) => error.code,
                'code',
                'invalid_login_challenge',
              ),
            ),
          );
          expect(proofs, 0);
          expect(client.bindings, 0);
          expect(client.catalogReads, 0);
          expect(host.saved, isEmpty);
        },
      );
    }
  }

  test(
    'official old hosts cannot omit the proof capability to bypass login',
    () async {
      late _Host client;
      final host = HostRepository(
        MemorySecrets(),
        requireOfficialAccount: true,
        accountId: () => 'owner',
        clientFactory: (connection, _, _) {
          client = _Host(connection, paired: true)..identity = approvedAccess();
          return client;
        },
      );
      addTearDown(host.dispose);
      await expectLater(
        host.connect(_address),
        throwsA(
          isA<ApiException>().having(
            (error) => error.code,
            'code',
            'account_service_update_required',
          ),
        ),
      );
      expect(client.catalogReads, 0);
      expect(host.saved, isEmpty);
    },
  );

  test(
    'official relay requires login even for an existing paired cookie',
    () async {
      late _Host client;
      final host = HostRepository(
        MemorySecrets(),
        requireOfficialAccount: true,
        accountId: () => null,
        clientFactory: (connection, _, _) =>
            client = _Host(connection, paired: true),
      );
      addTearDown(host.dispose);
      await expectLater(
        host.connect(_address),
        throwsA(
          isA<ApiException>().having(
            (error) => error.code,
            'code',
            'account_login_required',
          ),
        ),
      );
      expect(client.bindings, 0);
      expect(client.catalogReads, 0);
      expect(host.catalog, isNull);
    },
  );

  test(
    'old paired computer gains cloud proof without another eight-digit pairing',
    () async {
      late _Host client;
      final host = HostRepository(
        MemorySecrets(),
        requireOfficialAccount: true,
        accountId: () => 'owner',
        accountProof: (_) async => _proof(),
        clientFactory: (connection, _, _) =>
            client = _Host(connection, paired: true),
      );
      addTearDown(host.dispose);
      await host.connect(_address);
      expect(client.bindings, 1);
      expect(client.pairingRequests, 0);
      expect(host.access!.approved, isTrue);
      expect(client.catalogReads, 1);
      await host.refresh();
      expect(client.bindings, 1);
    },
  );

  test('cloud proof does not replace the computer pairing code', () async {
    late _Host client;
    final host = HostRepository(
      MemorySecrets(),
      requireOfficialAccount: true,
      accountId: () => 'owner',
      accountProof: (_) async => _proof(),
      clientFactory: (connection, _, _) =>
          client = _Host(connection, paired: false),
    );
    addTearDown(host.dispose);
    await host.connect(_address);
    expect(client.bindings, 1);
    expect(host.access!.approved, isFalse);
    expect(client.catalogReads, 0);
    expect(host.saved, isEmpty);
    await host.pair('12345678', 'Test phone');
    expect(client.pairingRequests, 1);
    expect(host.access!.approved, isTrue);
    expect(host.saved.single.address, _address);
  });

  test('a late proof cannot bind after account identity changes', () async {
    final pending = Completer<DeviceLoginProof>();
    var owner = 'owner';
    late _Host client;
    final host = HostRepository(
      MemorySecrets(),
      requireOfficialAccount: true,
      accountId: () => owner,
      accountProof: (_) => pending.future,
      clientFactory: (connection, _, _) =>
          client = _Host(connection, paired: true),
    );
    addTearDown(host.dispose);
    final connecting = host.connect(_address);
    final rejected = expectLater(connecting, throwsA(isA<ApiException>()));
    await Future<void>.delayed(Duration.zero);
    owner = 'another-account';
    pending.complete(_proof());
    await rejected;
    expect(client.bindings, 0);
    expect(client.catalogReads, 0);
  });

  test(
    'cloud verification outage retains existing pairing credentials',
    () async {
      final store = MemorySecrets();
      final connection = HostConnection.https(Uri.parse(_address));
      final credentials = SecureHostCredentials(store);
      await credentials.write(
        connection.storageKey,
        HostCredentials(
          cookies: [
            StoredCookie(
              name: 'pairing',
              value: 'synthetic',
              host: connection.baseUri.host,
            ),
          ],
        ),
      );
      final host = HostRepository(
        store,
        requireOfficialAccount: true,
        accountId: () => 'owner',
        accountProof: (_) async =>
            throw const AccountException('network_unknown', uncertain: true),
        clientFactory: (connection, _, _) => _Host(connection, paired: true),
      );
      host.saved = const [SavedHost(address: _address, name: 'Computer')];
      addTearDown(host.dispose);
      await expectLater(
        host.connect(_address),
        throwsA(isA<AccountException>()),
      );
      expect(
        (await credentials.read(connection.storageKey))!.cookies.single.value,
        'synthetic',
      );
      expect(host.saved.single.authorized, isTrue);
    },
  );
}
