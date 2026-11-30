import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

const _device = '0123456789abcdef0123456789abcdef';
final _origin = Uri.parse('https://$_device.control.remote.agentkib.com');
final _preview = 'https://$_device.preview.remote.agentkib.com';
final _challenge = 'h' * 43;

JsonMap _access({bool bound = true, String phone = 'paired-phone'}) => {
  ...fixture('access'),
  'status': 'approved',
  'bootId': 'fresh-boot',
  'device': {...jsonObject(fixture('access')['device']), 'id': phone},
  'accountLogin': {
    'required': true,
    'bound': bound,
    'deviceId': _device,
    'accountId': 'owner-account',
    'challenge': _challenge,
    'proofVersion': 1,
  },
  'directConnection': {
    'version': 1,
    'controlOrigin': _origin.origin,
    'previewOrigin': _preview,
    'candidates': [
      {'address': '192.168.1.5', 'controlPort': 7443, 'previewPort': 7444},
    ],
  },
};

HostCredentials _saved({DateTime? expiry}) => HostCredentials(
  cookies: [
    StoredCookie(
      name: 'pairing',
      value: 'synthetic-pairing',
      host: _origin.host,
      expiresAt: expiry,
    ),
  ],
  directHint: DirectConnectionHint(
    info: DirectConnectionInfo.fromJson(
      jsonObject(_access()['directConnection']),
    ),
    deviceId: 'paired-phone',
  ),
);

void main() {
  test('cloud challenge never grants pairing approval by itself', () {
    expect(Access.fromJson(_access(bound: false)).approved, isFalse);
    expect(Access.fromJson(_access()).approved, isTrue);
    expect(
      () => Access.fromJson({
        ..._access(),
        'accountLogin': {'required': true, 'bound': true},
      }).approved,
      throwsFormatException,
    );
  });

  test(
    'official binding sends PKCE proof and no cloud token or session ID',
    () async {
      final h = Harness(
        connection: HostConnection.https(_origin),
        access: _access(bound: false),
        handler: (request) async {
          expect(endpoint(request), 'account-binding');
          expect(request.headers['authorization'], isNull);
          expect(requestBody(request), {
            'code': 'c' * 43,
            'codeVerifier': 'v' * 43,
            'hostChallenge': _challenge,
            'redemptionId': 'r' * 43,
          });
          return response({'bound': true});
        },
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();
      expect(
        (await h.client.bindAccountProof(
          code: 'c' * 43,
          codeVerifier: 'v' * 43,
          hostChallenge: _challenge,
          redemptionId: 'r' * 43,
        )).bound,
        isTrue,
      );
      final sent = h.requests.length;
      await expectLater(
        h.client.bindAccountSession('11111111-1111-4111-8111-111111111111'),
        throwsA(
          apiError('account_binding_required', outcome: 'not-dispatched'),
        ),
      );
      expect(h.requests, hasLength(sent));
    },
  );

  test(
    'account login required stops permissions without deleting pairing',
    () async {
      final credentials = MemoryCredentialStore();
      final connection = HostConnection.https(_origin);
      await credentials.write(connection.storageKey, _saved());
      final h = Harness(
        connection: connection,
        credentials: credentials,
        access: _access(),
        handler: (_) async =>
            response({'error': 'account_login_required'}, status: 401),
      );
      addTearDown(h.client.closeAndWait);
      await h.client.connect();
      await expectLater(
        h.client.catalog(),
        throwsA(apiError('account_login_required')),
      );
      expect(h.client.accessState!.approved, isFalse);
      final saved = await credentials.read(connection.storageKey);
      expect(saved!.cookies.single.value, 'synthetic-pairing');
      expect(saved.directHint, isNotNull);
    },
  );

  test(
    'cloud rejection fences late approved access and private reads without losing pairing',
    () async {
      final credentials = MemoryCredentialStore();
      final connection = HostConnection.https(_origin);
      await credentials.write(connection.storageKey, _saved());
      final oldAccess = Completer<http.Response>();
      final oldLive = Completer<http.Response>();
      final oldCatalog = Completer<http.Response>();
      final started = Completer<void>();
      var accessReads = 0, delayedReads = 0;
      final client = AgentKibClient(
        connection: connection,
        credentialStore: credentials,
        httpClient: MockClient((request) async {
          final path = endpoint(request);
          if (path == 'info') {
            return response({...fixture('info'), 'transport': 'local'});
          }
          if (path == 'history/status') {
            return response({'error': 'account_login_required'}, status: 401);
          }
          if (path == 'access' && ++accessReads != 2) {
            return response(
              accessReads == 1
                  ? _access()
                  : {
                      ..._access(bound: false),
                      'status': 'unpaired',
                      'device': null,
                    },
            );
          }
          if (++delayedReads == 3) started.complete();
          return switch (path) {
            'access' => oldAccess.future,
            'live' => oldLive.future,
            'catalog' => oldCatalog.future,
            _ => throw StateError('unexpected endpoint'),
          };
        }),
      );
      addTearDown(client.closeAndWait);
      await client.connect();
      final pending = [client.access(), client.live('s1'), client.catalog()];
      final rejected = pending
          .map((read) => expectLater(read, throwsA(apiError('stale_response'))))
          .toList();
      await started.future;
      await expectLater(
        client.historyStatus(),
        throwsA(apiError('account_login_required')),
      );
      expect(client.accessState!.approved, isFalse);
      // A fresh bootstrap must not join the old approved /access single flight.
      final fresh = client.access();
      await Future<void>.delayed(Duration.zero);
      final staleCookie = {'set-cookie': 'pairing=stale; Secure; Path=/'};
      oldAccess.complete(response(_access(), headers: staleCookie));
      oldLive.complete(response(fixture('live'), headers: staleCookie));
      oldCatalog.complete(response(fixture('catalog'), headers: staleCookie));
      await Future.wait(rejected);
      expect((await fresh).approved, isFalse);
      expect(client.accessState!.approved, isFalse);
      final saved = await credentials.read(connection.storageKey);
      expect(saved!.cookies.single.value, 'synthetic-pairing');
      expect(saved.directHint, isNotNull);
    },
  );

  test('cloud rejection never replays an already dispatched control', () async {
    final pending = MemoryPendingControlStore();
    final oldControl = Completer<http.Response>();
    final dispatched = Completer<void>();
    var writes = 0;
    final h = Harness(
      connection: HostConnection.https(_origin),
      pending: pending,
      access: _access(),
      handler: (request) async {
        if (endpoint(request) == 'managed/create') {
          writes++;
          dispatched.complete();
          return oldControl.future;
        }
        return response({'error': 'account_login_required'}, status: 401);
      },
    );
    addTearDown(h.client.closeAndWait);
    await h.client.connect();
    final operation = h.client.managedAction('create', workspaceId: 'w1');
    final unknown = expectLater(
      operation,
      throwsA(apiError('stale_response', outcome: 'unknown')),
    );
    await dispatched.future;
    await expectLater(
      h.client.historyStatus(),
      throwsA(apiError('account_login_required')),
    );
    oldControl.complete(response({'accepted': true}));
    await unknown;
    expect(writes, 1);
    expect(
      await pending.read(
        jsonEncode([h.client.connection.storageKey, 'paired-phone']),
      ),
      hasLength(1),
    );
  });

  for (final rejection in ['catalog', 'stream']) {
    test(
      'cloud $rejection rejection clears private stream state and keeps pairing',
      () async {
        final credentials = MemoryCredentialStore();
        final connection = HostConnection.https(_origin);
        await credentials.write(connection.storageKey, _saved());
        final stream = StreamController<List<int>>.broadcast();
        addTearDown(stream.close);
        final opened = Completer<void>();
        final client = AgentKibClient(
          connection: connection,
          credentialStore: credentials,
          httpClient: MockClient.streaming((request, _) async {
            final path = endpoint(request);
            if (path == 'stream' && rejection == 'catalog') {
              opened.complete();
              return http.StreamedResponse(
                stream.stream,
                200,
                headers: {'content-type': 'text/event-stream'},
              );
            }
            final data = path == 'access'
                ? _access()
                : path == 'info'
                ? {...fixture('info'), 'transport': 'local'}
                : {'error': 'account_login_required'};
            return http.StreamedResponse(
              Stream.value(utf8.encode(jsonEncode(data))),
              path == 'catalog' || path == 'stream' ? 401 : 200,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        addTearDown(client.closeAndWait);
        await client.connect();
        final updates = <ConversationUpdate>[];
        final changed = Completer<void>();
        final subscription = client.watchSession('s1').listen((update) {
          updates.add(update);
          if (update.event.type == 'access-changed' && !changed.isCompleted) {
            changed.complete();
          }
        }, onError: (Object _) {});
        addTearDown(subscription.cancel);
        if (rejection == 'catalog') {
          await opened.future;
          for (var i = 0; i < 200 && !stream.hasListener; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 2));
          }
          expect(stream.hasListener, isTrue);
          final baseline = snapshot(
            0,
            items: [item('private-message', content: 'private')],
          );
          stream.add(
            utf8.encode(
              'event: session-event\ndata: ${jsonEncode(baseline.json)}\n\n',
            ),
          );
          stream.add(
            utf8.encode(
              'event: session-ready\ndata: ${jsonEncode({'cursor': baseline.cursor})}\n\n',
            ),
          );
          for (
            var i = 0;
            i < 200 && !updates.any((update) => update.state.ready);
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 2));
          }
          expect(
            updates.any(
              (update) => update.state.ready && update.state.items.isNotEmpty,
            ),
            isTrue,
          );
          await expectLater(
            client.catalog(),
            throwsA(apiError('account_login_required')),
          );
        }
        await changed.future.timeout(const Duration(seconds: 1));
        final state = updates
            .firstWhere((update) => update.event.type == 'access-changed')
            .state;
        expect(state.items, isEmpty);
        expect(state.live, isNull);
        expect(state.cursor, isNull);
        expect(state.ready, isFalse);
        expect(client.accessState!.approved, isFalse);
        final saved = await credentials.read(connection.storageKey);
        expect(saved!.cookies.single.value, 'synthetic-pairing');
        expect(saved.directHint, isNotNull);
      },
    );
  }

  test(
    'cold process verifies saved LAN hint while public relay is unavailable',
    () async {
      final connection = HostConnection.https(_origin);
      final credentials = MemoryCredentialStore();
      // Serialize like the App's secure store: there is no cached Access grant.
      await credentials.write(
        connection.storageKey,
        HostCredentials.fromJson(
          jsonObject(jsonDecode(jsonEncode(_saved().toJson()))),
        ),
      );
      var probes = 0;
      final client = AgentKibClient(
        connection: connection,
        credentialStore: credentials,
        enableDirectConnections: true,
        httpClient: MockClient(
          (_) async => throw const SocketException('offline'),
        ),
        publicHttpClientFactory: () =>
            MockClient((_) async => throw const SocketException('offline')),
        directHttpClientFactory: (candidate, preview) =>
            MockClient((request) async {
              probes++;
              expect(candidate.address, '192.168.1.5');
              expect(request.url.origin, _origin.origin);
              expect(request.method, 'GET');
              expect(request.headers['cookie'], 'pairing=synthetic-pairing');
              return response(
                _access(),
                headers: {
                  'set-cookie':
                      'pairing=renewed-pairing; Secure; Path=/; Max-Age=86400',
                },
              );
            }),
      );
      addTearDown(client.closeAndWait);
      expect(client.accessState, isNull);
      final access = await client.connect();
      expect(probes, 1);
      expect(access.approved, isTrue);
      expect(access.bootId, 'fresh-boot');
      expect(client.routeState, ConnectionRouteState.lan);
      final saved = await credentials.read(connection.storageKey);
      expect(saved!.cookies.single.value, 'renewed-pairing');
      expect(saved.directHint, isNotNull);
    },
  );

  test(
    'cold saved LAN bootstrap waits for runtime when the relay is unavailable',
    () async {
      final connection = HostConnection.https(_origin);
      final credentials = MemoryCredentialStore();
      await credentials.write(connection.storageKey, _saved());
      var probes = 0;
      final client = AgentKibClient(
        connection: connection,
        credentialStore: credentials,
        enableDirectConnections: true,
        httpClient: MockClient(
          (_) async => throw const SocketException('offline'),
        ),
        publicHttpClientFactory: () =>
            MockClient((_) async => throw const SocketException('offline')),
        directHttpClientFactory: (_, _) => MockClient((request) async {
          expect((request.method, endpoint(request)), ('GET', 'access'));
          expect(request.headers['cookie'], 'pairing=synthetic-pairing');
          if (++probes < 3) {
            return response(
              {'error': 'runtime_unavailable'},
              status: 503,
              headers: {'retry-after': '1'},
            );
          }
          return response(_access());
        }),
      );
      addTearDown(client.closeAndWait);

      final access = await client.connect();
      expect(probes, 3);
      expect(access.approved, isTrue);
      expect(access.bootId, 'fresh-boot');
      expect(client.routeState, ConnectionRouteState.lan);
    },
  );

  test(
    'saved LAN locator cannot authorize another pairing or an expired cookie',
    () async {
      for (final expired in [false, true]) {
        final connection = HostConnection.https(_origin);
        final credentials = MemoryCredentialStore();
        await credentials.write(
          connection.storageKey,
          _saved(expiry: expired ? DateTime.utc(2000) : null),
        );
        var probes = 0;
        final client = AgentKibClient(
          connection: connection,
          credentialStore: credentials,
          enableDirectConnections: true,
          httpClient: MockClient(
            (_) async => throw const SocketException('offline'),
          ),
          publicHttpClientFactory: () =>
              MockClient((_) async => throw const SocketException('offline')),
          directHttpClientFactory: (_, _) => MockClient((_) async {
            probes++;
            return response(_access(phone: 'another-pairing'));
          }),
        );
        addTearDown(client.closeAndWait);
        await expectLater(client.connect(), throwsA(isA<ApiException>()));
        expect(client.accessState?.approved, isNot(true));
        if (expired) expect(probes, 0);
      }
    },
  );

  test(
    'cold probes are bounded to two and a later reachable candidate can win',
    () async {
      final connection = HostConnection.https(_origin);
      final credentials = MemoryCredentialStore();
      final value = _access();
      final info = {...jsonObject(value['directConnection'])};
      info['candidates'] = [
        for (var i = 1; i <= 3; i++)
          {'address': '192.168.1.$i', 'controlPort': 7443, 'previewPort': 7444},
      ];
      value['directConnection'] = info;
      await credentials.write(
        connection.storageKey,
        HostCredentials(
          cookies: _saved().cookies,
          directHint: DirectConnectionHint(
            info: DirectConnectionInfo.fromJson(info),
            deviceId: 'paired-phone',
          ),
        ),
      );
      final release = Completer<void>();
      var active = 0, maxActive = 0;
      final client = AgentKibClient(
        connection: connection,
        credentialStore: credentials,
        enableDirectConnections: true,
        httpClient: MockClient(
          (_) async => throw const SocketException('offline'),
        ),
        publicHttpClientFactory: () =>
            MockClient((_) async => throw const SocketException('offline')),
        directHttpClientFactory: (candidate, _) => MockClient((_) async {
          active++;
          if (active > maxActive) maxActive = active;
          if (candidate.address != '192.168.1.3') {
            await release.future;
            active--;
            throw const SocketException('stale address');
          }
          active--;
          return response(value);
        }),
      );
      addTearDown(client.closeAndWait);
      final connecting = client.connect();
      await Future<void>.delayed(Duration.zero);
      expect(active, 2);
      release.complete();
      expect((await connecting).approved, isTrue);
      expect(maxActive, 2);
      expect(client.routeState, ConnectionRouteState.lan);
    },
  );
}
