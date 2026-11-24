import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

JsonMap summaryJson(String version) => {
  'version': version,
  'groups': {
    for (final kind in TaskKind.values)
      kind.name: {'count': 0, 'entries': <Object?>[]},
  },
  'coverage': {'complete': true, 'sources': <Object?>[]},
};

class _Read {
  _Read(this.cancellation);

  final CancellationToken? cancellation;
  final result = Completer<TaskSummary?>();

  void complete(String version) =>
      result.complete(TaskSummary.tryFromJson(summaryJson(version))!);
}

class _SummaryClient extends FakeHostClient {
  _SummaryClient(super.connection, {required bool supported}) {
    if (supported) {
      identity = Access.fromJson({...identity!.json, 'taskSummaryVersion': 1});
    }
  }

  final reads = <_Read>[];

  @override
  Future<TaskSummary?> taskSummary({CancellationToken? cancellation}) {
    final read = _Read(cancellation);
    reads.add(read);
    return read.result.future;
  }

  void summaryEvent(String type, [JsonMap data = const {}]) => updates.add(
    ConversationUpdate(
      state: ConversationState(sessionId: ''),
      event: HostEvent(type: type, data: data),
    ),
  );
}

Future<void> settled() => Future<void>.delayed(Duration.zero);

void main() {
  final clients = <_SummaryClient>[];
  late HostRepository host;

  setUp(() {
    clients.clear();
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        final client = _SummaryClient(
          connection,
          supported: connection.baseUri.host != 'legacy.example.test',
        );
        clients.add(client);
        return client;
      },
    );
  });
  tearDown(() => host.dispose());

  test('legacy host relies on the ordinary catalog', () async {
    await host.connect('https://legacy.example.test');
    final client = clients.single;
    client.summaryEvent('session-ready', {
      'taskSummary': summaryJson('not-advertised'),
    });
    await host.refreshTaskSummary();
    await settled();
    expect(host.catalog, isNotNull);
    expect(host.supportsTaskSummary, isFalse);
    expect(host.taskSummary, isNull);
    expect(host.taskSummaryCurrent, isFalse);
    expect(client.reads, isEmpty);
  });

  test('a stream snapshot supersedes a GET already in flight', () async {
    await host.connect('https://one.example.test');
    final client = clients.single;
    final previousRead = client.reads.single;
    client.summaryEvent('session-ready', {
      'taskSummary': summaryJson('from-stream'),
    });
    await settled();
    expect(previousRead.cancellation!.isCancelled, isTrue);
    previousRead.complete('older-http');
    await settled();
    expect(host.taskSummary?.version, 'from-stream');
    expect(host.taskSummaryCurrent, isTrue);
    expect(client.reads, hasLength(1));
  });

  test('duplicate version notices coalesce behind an in-flight GET', () async {
    await host.connect('https://one.example.test');
    final client = clients.single;
    client.reads.single.complete('previous-summary');
    await settled();
    final refreshing = host.refreshTaskSummary();
    final previousRead = client.reads.last;
    client.summaryEvent('catalog-invalidated', {
      'taskSummaryVersion': 'oversized',
    });
    client.summaryEvent('catalog-invalidated', {
      'taskSummaryVersion': 'oversized',
    });
    await settled();
    expect(host.taskSummary?.version, 'previous-summary');
    expect(host.taskSummaryCurrent, isFalse);
    expect(client.reads, hasLength(2));
    expect(previousRead.cancellation!.isCancelled, isTrue);

    previousRead.complete('obsolete-read');
    await refreshing;
    await settled();
    expect(client.reads, hasLength(3));
    client.reads.last.complete('oversized');
    await settled();
    expect(host.taskSummary?.version, 'oversized');
    expect(host.taskSummaryCurrent, isTrue);

    client.summaryEvent('catalog-invalidated', {
      'taskSummaryVersion': 'oversized',
    });
    await settled();
    expect(client.reads, hasLength(3));
  });

  test(
    'disconnect retains the authorized snapshot until a new baseline',
    () async {
      await host.connect('https://one.example.test');
      final client = clients.single;
      client.reads.single.complete('z-old');
      await settled();
      client.summaryEvent('disconnected');
      await settled();
      expect(host.taskSummary?.version, 'z-old');
      expect(host.taskSummaryCurrent, isFalse);
      client.summaryEvent('session-ready', {
        'taskSummary': summaryJson('a-new'),
      });
      await settled();
      expect(host.taskSummary?.version, 'a-new');
      expect(host.taskSummaryCurrent, isTrue);
    },
  );

  test(
    'switching and losing access discard previous computer contents',
    () async {
      await host.connect('https://one.example.test');
      final oldClient = clients.single;
      oldClient.reads.single.complete('first-scope');
      await settled();
      final late = host.refreshTaskSummary();
      final lateRead = oldClient.reads.last;
      final switching = host.connect('https://two.example.test');
      expect(host.taskSummary, isNull);
      await switching;
      final current = clients.last;
      current.reads.single.complete('second-scope');
      await settled();
      lateRead.complete('old-scope-read-finished');
      await late;
      expect(host.taskSummary?.version, 'second-scope');

      current.identity = Access.fromJson({'status': 'ended'});
      current.summaryEvent('access-ended');
      await settled();
      expect(host.taskSummary, isNull);
      expect(host.taskSummaryCurrent, isFalse);
      expect(host.supportsTaskSummary, isFalse);
    },
  );
}
