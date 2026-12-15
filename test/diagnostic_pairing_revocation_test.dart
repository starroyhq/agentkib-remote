import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const _firstAddress = 'https://first.example.test';
const _secondAddress = 'https://second.example.test';
const _oldLifecycle = DiagnosticLifecycleState.paused;
const _newLifecycle = DiagnosticLifecycleState.resumed;
const _failuresKey = 'diagnostics.sendFailures.v1';

Iterable<String> _lifecycleStates(AppDiagnostics diagnostics) sync* {
  for (final event in diagnostics.snapshot()['events'] as List<Object?>) {
    if (event is Map && event['kind'] == 'lifecycle') {
      yield event['state'] as String;
    }
  }
}

void main() {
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
}
