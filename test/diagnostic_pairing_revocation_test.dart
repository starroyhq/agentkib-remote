import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostic_revocation_facts.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/diagnostic_terminal.dart';
import 'support/fakes.dart';

const _firstAddress = 'https://first.example.test';
const _secondAddress = 'https://second.example.test';
const _oldLifecycle = DiagnosticLifecycleState.paused;
const _newLifecycle = DiagnosticLifecycleState.resumed;
const _failuresKey = 'diagnostics.sendFailures.v1';
const _aliasKey = 'diagnostics.computerAliases.v1';

enum _AccessEnd { local, remote, retryDiagnostics }

Iterable<String> _lifecycleStates(AppDiagnostics diagnostics) sync* {
  for (final event in diagnostics.snapshot()['events'] as List<Object?>) {
    if (event is Map && event['kind'] == 'lifecycle') {
      yield event['state'] as String;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDiagnostics diagnostics;
  late HostRepository repository;
  late Map<String, FakeHostClient> clients;
  late SharedPreferences preferences;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    diagnostics = AppDiagnostics(loadStore: () async => preferences);
    clients = {};
    repository = HostRepository(
      MemorySecrets(),
      diagnostics: diagnostics,
      clientFactory: (connection, _, _) =>
          clients[connection.baseUri.origin] = FakeHostClient(connection),
    );
    await diagnostics.initialize();
    addTearDown(repository.dispose);
    addTearDown(diagnostics.dispose);
  });

  test(
    'confirmed access loss retires previous diagnostics across restart',
    () async {
      await repository.connect(_firstAddress);
      diagnostics.recordLifecycle(_oldLifecycle);
      diagnostics.recordReceipt(
        hostKey: _firstAddress,
        operation: DiagnosticOperation.send,
        outcome: DiagnosticReceiptOutcome.unknown,
      );
      await Future<void>.delayed(Duration.zero);
      expect(preferences.getString(_failuresKey), contains('unknown'));

      final previous = AppDiagnostics(loadStore: () async => preferences);
      addTearDown(previous.dispose);
      await previous.initialize();
      expect(_lifecycleStates(previous), [_oldLifecycle.name]);
      await Future<void>.delayed(Duration.zero);

      final client = clients[_firstAddress]!;
      client.identity = Access.fromJson({'status': 'unpaired'});
      repository.synchronizeAccess();
      expect(_lifecycleStates(diagnostics), [_oldLifecycle.name]);

      client.identity = Access.fromJson({'status': 'ended'});
      await repository.refresh();
      expect(_lifecycleStates(diagnostics), isEmpty);
      expect(diagnostics.exportJson(), isNot(contains('sendFailureEvents')));
      final generation = diagnostics.generation;
      diagnostics.recordLifecycle(_newLifecycle);
      repository.synchronizeAccess();
      expect(diagnostics.generation, generation);
      await Future<void>.delayed(Duration.zero);

      final restored = AppDiagnostics(loadStore: () async => preferences);
      addTearDown(restored.dispose);
      await restored.initialize();
      expect(_lifecycleStates(restored), [_newLifecycle.name]);
      expect(preferences.containsKey(_failuresKey), isFalse);
      expect(restored.exportJson(), isNot(contains('sendFailureEvents')));
    },
  );

  test(
    'settling an account revocation preserves diagnostics started after dispatch',
    () async {
      await repository.connect(_firstAddress);
      await repository.connect(_secondAddress);
      diagnostics.recordLifecycle(_newLifecycle);
      final generation = diagnostics.generation;

      await repository.clearComputerSnapshot(_firstAddress);

      expect(diagnostics.generation, generation);
      expect(_lifecycleStates(diagnostics), [_newLifecycle.name]);
      expect(repository.current?.address, _secondAddress);
    },
  );

  test('explicit unpairing clears before the remote response', () async {
    await repository.connect(_firstAddress);
    diagnostics.recordLifecycle(_oldLifecycle);
    final response = Completer<void>();
    clients[_firstAddress]!.onLogout = () => response.future;
    final logout = expectLater(
      repository.endAccess(),
      throwsA(
        isA<ApiException>().having((e) => e.code, 'code', 'connection_failed'),
      ),
    );
    expect(_lifecycleStates(diagnostics), isEmpty);

    await repository.connect(_secondAddress);
    diagnostics.recordLifecycle(_newLifecycle);
    response.completeError(const ApiException('connection_failed'));
    await logout;

    expect(_lifecycleStates(diagnostics), [_newLifecycle.name]);
    expect(repository.current?.address, _secondAddress);
  });

  for (final path in _AccessEnd.values) {
    test(
      'an unconfirmed checkpoint does not replace an access cut ($path)',
      () async {
        final secrets = MemorySecrets();
        final log = AppDiagnostics(
          loadStore: () async => preferences,
          secretStore: secrets,
        );
        final host = HostRepository(
          secrets,
          diagnostics: log,
          clientFactory: (connection, _, _) => FakeHostClient(connection),
        );
        addTearDown(log.dispose);
        addTearDown(host.dispose);
        await log.initialize();
        expect(
          await log.clearForAcceptedLogin(allowAccountAliases: true),
          isTrue,
        );

        void directory(int request, {required bool revoked}) {
          log.applyAccountRevocation(
            DiagnosticDirectoryFact(
              request: request,
              rows: {'other-device': revoked},
              complete: true,
              compatibleRelay: true,
              bound: true,
              mayBind: true,
              comparisonLost: () {},
              checkpointEstablished: () {},
            ),
          );
        }

        directory(1, revoked: false);
        final revoke = Object();
        log.applyAccountRevocation(
          DiagnosticRevokeDispatch(revoke, 'other-device'),
        );
        await pumpEventQueue();
        await host.connect(_firstAddress);
        final client = host.client! as FakeHostClient;
        log.recordReceipt(
          hostKey: _firstAddress,
          operation: DiagnosticOperation.send,
          outcome: DiagnosticReceiptOutcome.unknown,
          computer: log.computerScope(client),
        );
        await pumpEventQueue();
        var failed = false;
        secrets.beforeWrite = (key, value) async {
          if (!failed &&
              key == _aliasKey &&
              jsonDecode(value)['revokedCount'] == 1) {
            failed = true;
            throw StateError('simulated checkpoint write failure');
          }
        };
        directory(2, revoked: true);
        await log.applyAccountRevocation(
          DiagnosticRevokeCompletion(
            revoke,
            'other-device',
            2,
            DiagnosticRevokeOutcome.confirmed,
          ),
        );
        await pumpEventQueue();
        expect(failed, isTrue);
        expect(log.clearFailed, isTrue);
        final share = DiagnosticShareProbe();
        addTearDown(share.close);
        final snapshot = log.captureExport();
        final pending = await share.holdWritten(snapshot);
        addTearDown(pending.finish);

        secrets.beforeWrite = null;
        switch (path) {
          case _AccessEnd.local:
            final reply = Completer<void>();
            client.onLogout = () async {
              await reply.future;
              client.identity = Access.fromJson({'status': 'ended'});
              host.synchronizeAccess();
            };
            final ending = host.endAccess();
            expect(snapshot.isCurrent(), isFalse);
            log.recordLifecycle(_newLifecycle);
            reply.complete();
            await ending;
          case _AccessEnd.remote:
            client.identity = Access.fromJson({'status': 'ended'});
            host.synchronizeAccess();
            expect(snapshot.isCurrent(), isFalse);
            log.recordLifecycle(_newLifecycle);
          case _AccessEnd.retryDiagnostics:
            log.clear();
            expect(snapshot.isCurrent(), isTrue);
        }
        final retained = path == _AccessEnd.retryDiagnostics;
        final delivered = await pending.finish();
        if (retained) {
          expect(delivered?['sendFailureEvents'], hasLength(1));
        } else {
          expect(delivered, isNull);
          expect(_lifecycleStates(log), [_newLifecycle.name]);
        }
        await pumpEventQueue();
        final fresh = await share.deliver(
          log.captureExport(),
          reason: 'after the real end or an explicit diagnostic retry',
        );
        expect(fresh['sendFailureEvents'], retained ? hasLength(1) : isNull);
        final disk =
            jsonDecode(preferences.getString(_failuresKey) ?? '[]') as List;
        expect(disk, hasLength(retained ? 1 : 0));
      },
    );
  }
}
