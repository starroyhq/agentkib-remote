import 'dart:async';
import 'dart:convert';

import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'account_repository_test.dart' as fixture;
import 'support/diagnostic_terminal.dart';
import 'support/fakes.dart';

const _owner = 'synthetic-original';
const _successor = 'synthetic-successor';
const _historical = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _target = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _successorTarget = 'cccccccccccccccccccccccccccccccc';
const _checkpoint = 'diagnostics.computerAliases.v1';
const _events = 'diagnostics.events.v1';
const _failures = 'diagnostics.sendFailures.v1';
const _firstHost = 'first-computer.example.test';
const _secondHost = 'second-computer.example.test';
final _relay = AppConfig(
  apiOrigin: Uri.https('api.agentkib.com'),
  accountOrigin: Uri.https('account.agentkib.com'),
  clientId: 'agentkib-remote-ios',
);

Map<String, Object> _directory({bool revoked = false}) => {
  'devices': [
    {'deviceId': _historical, 'revoked': true},
    {'deviceId': _target, 'revoked': revoked},
  ],
};

class _WireReply {
  final entered = Completer<void>();
  final _response = Completer<http.Response>();
  var completed = false;

  Future<void> get requestStarted =>
      entered.future.timeout(const Duration(seconds: 2));

  Future<http.Response> get held {
    entered.complete();
    return _response.future;
  }

  void complete(Object payload, [int status = 200]) {
    completed = true;
    _response.complete(fixture.response(payload, status));
  }

  void close() {
    if (!completed) complete({'error': 'unavailable'}, 503);
  }
}

class _Run {
  _Run({DiagnosticDisk? image})
    : prefs = DiagnosticPreferences(image?.prefs),
      secrets = fixture.MemorySecretStore()
        ..values.addAll(image?.secrets ?? const {}) {
    log = AppDiagnostics(
      now: () => DateTime.utc(2026, 12, 15, 9),
      loadStore: () async => prefs,
      secretStore: secrets,
      loadDiagnosticLogin: () =>
          AccountRepository.readDiagnosticLoginContinuity(secrets, _relay),
    );
    provider = ProviderContainer(
      overrides: [
        configProvider.overrideWithValue(_relay),
        diagnosticsProvider.overrideWithValue(log),
        secretStoreProvider.overrideWithValue(secrets),
      ],
    );
  }

  final DiagnosticPreferences prefs;
  final fixture.MemorySecretStore secrets;
  late final AppDiagnostics log;
  late final ProviderContainer provider;
  late AccountRepository account;
  late HostRepository hosts;
  final _requests = <(String, String, String)>[];
  final _delayed = <(String, String, String), _WireReply>{};
  final _wires = <_WireReply>[];
  var revoked = false;
  var successorRevoked = false;
  var _closed = false;

  Future<void> start() => http.runWithClient(() async {
    hosts = provider.read(hostProvider);
    account = provider.read(accountProvider);
    await account.initialize();
    await hosts.savedComputersReady;
    await pumpEventQueue(times: 3);
  }, () => MockClient(_respond));

  DiagnosticDisk get disk =>
      (secrets: Map.of(secrets.values), prefs: Map.of(prefs.values));

  Future<http.Response> _respond(http.Request request) async {
    final uri = request.url;
    final key = (uri.host, request.method, uri.pathSegments.last);
    _requests.add(key);
    if (_delayed.remove(key) case final pending?) return pending.held;
    if (uri.origin == _relay.apiOrigin.origin) {
      final owner =
          request.headers['authorization'] == 'Bearer ${fixture.token('b')}'
          ? _successor
          : _owner;
      return switch ((request.method, uri.path)) {
        ('POST', '/v1/auth/native/login') => _tokens(fixture.payload(request)),
        ('POST', '/v1/auth/reauth') => fixture.response({'ok': true}),
        ('GET', '/v1/account') => fixture.response(fixture.account(owner)),
        ('GET', '/v1/account/sessions') => fixture.response({
          'sessions': [
            {
              'id': owner == _owner
                  ? '11111111-1111-4111-8111-111111111111'
                  : '22222222-2222-4222-8222-222222222222',
              'current': true,
            },
          ],
        }),
        ('GET', '/v1/account/devices') => fixture.response(
          owner == _owner
              ? _directory(revoked: revoked)
              : {
                  'devices': [
                    {'deviceId': _successorTarget, 'revoked': successorRevoked},
                  ],
                },
        ),
        _ => throw StateError('Unexpected account request ${request.url.path}'),
      };
    }
    if (uri.host != _firstHost && uri.host != _secondHost) {
      throw StateError('Not a synthetic computer');
    }
    return switch (uri.pathSegments.last) {
      'access' => fixture.response(approvedAccess(uri.host).json),
      'catalog' => fixture.response({'sessions': [], 'workspaces': []}),
      'stream' => fixture.response({'error': 'not_found'}, 404),
      'account-binding' => fixture.response({'bound': true}),
      'logout' => fixture.response({'ok': true}),
      _ => throw StateError('Unexpected computer request ${request.url.path}'),
    };
  }

  http.Response _tokens(Map<String, Object?> data) {
    final username = data['username']! as String;
    return fixture.response(
      fixture.tokens(
        id: username,
        access: username == _owner ? 'a' : 'b',
        refresh: username == _owner ? 'r' : 's',
      ),
    );
  }

  _WireReply hold(String host, String method, String endpoint) {
    final call = _WireReply();
    final key = (host, method, endpoint);
    expect(_delayed[key], isNull);
    _delayed[key] = call;
    _wires.add(call);
    return call;
  }

  _WireReply holdDirectory() => hold(_relay.apiOrigin.host, 'GET', 'devices');
  _WireReply holdRevoke([String id = _target]) =>
      hold(_relay.apiOrigin.host, 'DELETE', id);

  int calls(String method, String path) =>
      _requests.where((key) => key.$2 == method && key.$3 == path).length;

  Future<void> signIn([String user = _owner]) async {
    await account.login(username: user, password: 'synthetic');
    await pumpEventQueue(times: 3);
    expect(account.profile?.id, user);
    expect(account.diagnosticCheckpointBound, true);
  }

  Future<void> connect([String address = _firstHost]) => http.runWithClient(
    () => hosts.connect(Uri.https(address).origin),
    () => MockClient(_respond),
  );

  Future<void> readDirectory() async {
    await account.devices();
    await pumpEventQueue(times: 3);
  }

  Future<void> replaceLogin() async {
    await account.forgetLocalLogin();
    await signIn(_successor);
  }

  void record(DiagnosticReceiptOutcome outcome) {
    final connection = hosts.client;
    log.recordReceipt(
      hostKey:
          connection?.connection.baseUri.origin ??
          Uri.https(_secondHost).origin,
      operation: DiagnosticOperation.send,
      outcome: outcome,
      computer: log.computerScope(connection),
    );
  }

  List<String> attempts() => _hostAttempts(jsonDecode(log.exportJson()) as Map);
  int get settled =>
      (jsonDecode(secrets.values[_checkpoint] ?? '{}') as Map)['revokedCount']
          as int? ??
      0;

  void close() {
    if (_closed) return;
    _closed = true;
    for (final wire in _wires) {
      wire.close();
    }
    provider.dispose();
    log.dispose();
  }
}

Future<_Run> _mount({
  DiagnosticDisk? image,
  bool revoked = false,
  bool successorRevoked = false,
}) async {
  final run = _Run(image: image)
    ..revoked = revoked
    ..successorRevoked = successorRevoked;
  addTearDown(run.close);
  await run.log.initialize();
  await run.start();
  if (image == null) await run.signIn();
  return run;
}

List<String> _hostAttempts(Map doc) => (doc['events'] as List)
    .cast<Map>()
    .where((row) => row['channel'] == 'host' && row.containsKey('attempt'))
    .map((row) => row['state'] as String)
    .toList();

List<String> _operationOutcomes(List rows) => rows
    .cast<Map>()
    .where((row) => row['kind'] == 'receipt' && row['operation'] == 'send')
    .map((row) => row['outcome'] as String)
    .toList();

void _contents(Map payload, List<String> expected, String reason) {
  expect(
    _operationOutcomes(payload['events'] as List),
    expected,
    reason: '$reason ordinary receipts',
  );
  expect(
    _operationOutcomes(payload['sendFailureEvents'] as List? ?? []),
    expected,
    reason: '$reason send failure copies',
  );
}

Future<void> _verifySavedAndCold(
  _Run run,
  DiagnosticShareProbe share, {
  required List<String> expected,
  required int count,
  required String owner,
  bool revoked = false,
}) async {
  await pumpEventQueue(times: 4);
  final document = await share.deliver(
    run.log.captureExport(),
    reason: 'Current',
  );
  _contents(document, expected, 'Current file');
  expect(
    _operationOutcomes(
      jsonDecode(run.prefs.getString(_events) ?? '[]') as List,
    ),
    expected,
    reason: 'Persisted ordinary receipts',
  );
  expect(
    _operationOutcomes(
      jsonDecode(run.prefs.getString(_failures) ?? '[]') as List,
    ),
    expected,
    reason: 'Persisted failure copies',
  );
  expect(run.settled, count, reason: 'Original persisted count');
  final snapshot = run.disk;
  run.close();
  final restored = await _mount(
    image: snapshot,
    revoked: revoked,
    successorRevoked: run.successorRevoked,
  );
  expect(restored.account.profile?.id, owner);
  expect(restored.settled, count, reason: 'Cold persisted count');
  final after = await share.deliver(
    restored.log.captureExport(),
    reason: 'Cold',
  );
  _contents(after, expected, 'Cold file');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const old = DiagnosticReceiptOutcome.unknown;
  const fresh = DiagnosticReceiptOutcome.notFound;

  for (final directoryFirst in [false, true]) {
    test('revoke × connection admits only qualifying attempt under a held '
        'startup read (directory first: $directoryFirst)', () async {
      final share = DiagnosticShareProbe();
      addTearDown(share.close);
      final seed = await _mount();
      expect(seed.settled, 1);
      final run = _Run(image: seed.disk);
      addTearDown(run.close);
      seed.close();
      final releaseCheckpoint = Completer<void>();
      final clean = run.secrets.values[_checkpoint]!;
      run.secrets.onRead = (key) async {
        if (key != _checkpoint) return run.secrets.values[key];
        await releaseCheckpoint.future;
        return clean;
      };
      final restore = run.log.initialize();
      final directory = run.holdDirectory();
      await run.start();
      await directory.requestStarted;
      run.record(old);
      final pending = await share.holdWritten(run.log.captureExport());
      final opened = run.hold(_firstHost, 'GET', 'access');
      Future<void> revokeFromDirectory() async {
        run.revoked = true;
        directory.complete(_directory(revoked: true));
        await pumpEventQueue(times: 3);
        expect(run.account.cachedDevices.last.revoked, isTrue);
      }

      try {
        if (directoryFirst) await revokeFromDirectory();
        final connecting = run.connect();
        await opened.requestStarted;
        if (!directoryFirst) await revokeFromDirectory();
        run.secrets.onRead = null;
        releaseCheckpoint.complete();
        await restore;
        opened.complete(approvedAccess(_firstHost).json);
        await connecting;
        final states = run.attempts();
        expect(run.hosts.access?.approved, isTrue);
        expect(states, directoryFirst ? ['connecting', 'connected'] : isEmpty);
        expect(run.log.computerScope(run.hosts.client) != null, directoryFirst);
        expect(await pending.finish(), isNull);
        run.record(fresh);
        await _verifySavedAndCold(
          run,
          share,
          expected: ['notFound'],
          count: 2,
          owner: _owner,
          revoked: true,
        );
      } finally {
        if (!releaseCheckpoint.isCompleted) releaseCheckpoint.complete();
        await pending.finish();
      }
    });
  }

  for (final loginFirst in [false, true]) {
    test('revoke × accepted login settles only the matching identity '
        '(login first: $loginFirst)', () async {
      final run = await _mount();
      final share = DiagnosticShareProbe();
      addTearDown(share.close);
      run.record(old);
      final held = await share.holdWritten(run.log.captureExport());
      if (loginFirst) await run.replaceLogin();
      final target = loginFirst ? _successorTarget : _target;
      final wire = run.holdRevoke(target);
      final revoking = run.account
          .revokeDevice(target)
          .then<Object?>((value) => value, onError: (Object error) => error);
      await wire.requestStarted;
      if (loginFirst) {
        run.record(fresh);
        run.successorRevoked = true;
      } else {
        run.revoked = true;
      }
      wire.complete({'revoked': true});
      expect(await revoking, containsPair('revoked', true));
      expect(run.settled, loginFirst ? 1 : 2);
      if (!loginFirst) {
        await run.replaceLogin();
        run.record(fresh);
      }
      expect(await held.finish(), isNull);
      expect(run.calls('DELETE', target), 1);
      await _verifySavedAndCold(
        run,
        share,
        expected: ['notFound'],
        count: loginFirst ? 1 : 0,
        owner: _successor,
      );
    });
  }

  for (final receiptFirst in [false, true]) {
    for (final refused in [false, true]) {
      test('revoke × refresh protects unconfirmed coverage '
          '(receipt first: $receiptFirst, refused: $refused)', () async {
        final run = await _mount();
        final share = DiagnosticShareProbe();
        addTearDown(share.close);
        final wire = run.holdRevoke();
        final revoking = run.account
            .revokeDevice(_target)
            .then<Object?>((value) => value, onError: (Object error) => error);
        await wire.requestStarted;
        run.record(old);
        final held = await share.holdWritten(run.log.captureExport());
        Future<void> receipt() async {
          wire.complete(
            refused ? {'error': 'permission_denied'} : {'revoked': true},
            refused ? 403 : 200,
          );
          expect(
            await revoking,
            refused ? isA<AccountException>() : containsPair('revoked', true),
          );
        }

        if (receiptFirst) await receipt();
        run.revoked = true;
        await run.readDirectory();
        // Without the receipt, the directory cannot prove that the first
        // dispatch owns this revoke. Check the actual already-written file.
        final shared = await held.finish();
        if (receiptFirst && !refused) {
          expect(shared, isNotNull);
          _contents(shared!, ['unknown'], 'Confirmed delivery');
        } else {
          expect(shared, isNull);
        }
        run.record(fresh);
        if (!receiptFirst) await receipt();
        expect(run.calls('DELETE', _target), 1);
        await _verifySavedAndCold(
          run,
          share,
          expected: [if (!refused) 'unknown', 'notFound'],
          count: 2,
          owner: _owner,
          revoked: true,
        );
      });
    }
  }

  for (final loginFirst in [false, true]) {
    test('connection × accepted login retains only new attempts '
        '(login first: $loginFirst)', () async {
      final run = _Run();
      addTearDown(run.close);
      await run.log.initialize();
      await run.start();
      final share = DiagnosticShareProbe();
      addTearDown(share.close);
      run.record(old);
      final held = await share.holdWritten(run.log.captureExport());
      if (loginFirst) await run.signIn();
      final wire = run.hold(_firstHost, 'GET', 'access');
      final connecting = run.connect();
      await wire.requestStarted;
      if (!loginFirst) await run.signIn();
      wire.complete(approvedAccess(_firstHost).json);
      await connecting;
      expect(
        run.attempts(),
        loginFirst ? ['connecting', 'connected'] : isEmpty,
      );
      expect(await held.finish(), isNull);
      run.record(fresh);
      await _verifySavedAndCold(
        run,
        share,
        expected: ['notFound'],
        count: 1,
        owner: _owner,
      );
    });
  }

  for (final refreshFirst in [false, true]) {
    test('connection × refresh cannot end a replacement computer '
        '(refresh first: $refreshFirst)', () async {
      final run = await _mount();
      final share = DiagnosticShareProbe();
      addTearDown(share.close);
      await run.connect();
      run.record(old);
      final held = await share.holdWritten(run.log.captureExport());
      final wire = run.hold(_firstHost, 'GET', 'access');
      final refreshing = run.hosts.refresh().then<Object?>(
        (_) => null,
        onError: (Object error) => error,
      );
      await wire.requestStarted;
      Future<void> endOldAccess() async {
        wire.complete({
          'status': 'ended',
          'protocolVersion': 2,
          'bootId': 'boot-test',
        });
        await refreshing;
      }

      if (refreshFirst) await endOldAccess();
      final connecting = run.connect(_secondHost);
      expect(run.hosts.current?.address, Uri.https(_secondHost).origin);
      if (!refreshFirst) await endOldAccess();
      await connecting;
      run.record(fresh);
      expect(run.hosts.current?.address, Uri.https(_secondHost).origin);
      expect(run.hosts.access?.approved, isTrue);
      final shared = await held.finish();
      if (refreshFirst) {
        expect(shared, isNull);
      } else {
        expect(shared, isNotNull);
        _contents(shared!, ['unknown'], 'Replacement has not ended access');
      }
      await _verifySavedAndCold(
        run,
        share,
        expected: [if (!refreshFirst) 'unknown', 'notFound'],
        count: 1,
        owner: _owner,
      );
    });
  }

  for (final loginFirst in [false, true]) {
    test('accepted login × directory refresh fences prior account evidence '
        '(login first: $loginFirst)', () async {
      final run = await _mount();
      final share = DiagnosticShareProbe();
      addTearDown(share.close);
      run.record(old);
      final held = await share.holdWritten(run.log.captureExport());
      final wire = run.holdDirectory();
      final refreshing = run.account.devices().then<Object?>(
        (value) => value,
        onError: (Object error) => error,
      );
      await wire.requestStarted;
      if (loginFirst) {
        await run.replaceLogin();
        run.record(fresh);
      }
      wire.complete(_directory(revoked: true));
      if (loginFirst) {
        expect(await refreshing, isA<AccountException>());
        expect(run.account.cachedDevices.map((device) => device.id), [
          _successorTarget,
        ]);
      } else {
        final accepted = await refreshing;
        expect(accepted, isA<List<AccountDevice>>());
        expect((accepted! as List<AccountDevice>).last.revoked, isTrue);
        expect(await held.finish(), isNull);
        await run.replaceLogin();
        run.record(fresh);
      }
      expect(await held.finish(), isNull);
      await _verifySavedAndCold(
        run,
        share,
        expected: ['notFound'],
        count: 0,
        owner: _successor,
      );
    });
  }
}
