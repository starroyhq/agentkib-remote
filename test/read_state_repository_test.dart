import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/read_state_repository.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';
import 'support/read_state_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HostRepository host;
  late ReadingClient client;
  late ReadStateRepository reading;
  var account = 0;
  setUp(() async {
    account = 0;
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = ReadingClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    reading = ReadStateRepository(host, accountGeneration: () => account);
  });
  tearDown(() {
    reading.dispose();
    host.dispose();
  });
  test(
    'visible ACK updates shared unread cache without touching pending business controls',
    () async {
      expect(reading.unreadSessions, hasLength(1));
      await reading.acknowledge('session-test', reading.state('session-test')!);
      expect(reading.unreadSessions, isEmpty);
      expect(host.pending, isEmpty);
      expect(client.readingPosts, 1);
    },
  );
  for (final code in ['read_state_conflict', 'connection_failed']) {
    test('$code permits only GET recovery for the same presentation', () async {
      final shown = reading.state('session-test')!;
      client.onAcknowledge = (_, _) async =>
          throw ApiException(code, controlOutcome: 'unknown');
      await reading.acknowledge('session-test', shown);
      await reading.acknowledge('session-test', shown);
      expect(client.readingPosts, 1);
      expect(client.readingGets, 1);
      expect(reading.state('session-test')!.unread, isTrue);
      expect(host.pending, isEmpty);
    });
  }
  test(
    'a new explicit route can retry after fresh display even while an older route is covered',
    () async {
      final releaseFirst = reading.observe('session-test');
      final shown = reading.state('session-test')!;
      client.onAcknowledge = (_, _) async => throw const ApiException(
        'connection_failed',
        controlOutcome: 'unknown',
      );
      await reading.acknowledge('session-test', shown);
      final releaseSecond = reading.observe('session-test');
      await reading.refresh('session-test');
      await reading.acknowledge('session-test', reading.state('session-test')!);
      expect(client.readingPosts, 2);
      releaseSecond();
      releaseFirst();
    },
  );
  List<SessionSummary> directoryRows({bool newResults = false}) => [
    for (var i = 0; i < 300; i++)
      SessionSummary.fromJson({
        ...testSession().json,
        'id': 'session-$i',
        'readState': newResults && i < 3
            ? readingState(version: 'new-$i', result: 'result-$i').json
            : readingState(status: 'read').json,
      }),
  ];

  test('foregrounding a 300-row directory makes no individual reads', () async {
    client.rows = directoryRows();
    await host.refresh();
    host.setForeground(false);
    host.synchronizeAccess();
    expect(reading.state('session-0')?.current, isFalse);
    await host.resume();
    expect(client.readingGets, 0);
    expect(reading.state('session-0')?.current, isTrue);
    expect(reading.unreadSessions, isEmpty);
  });

  test(
    'three new directory results become unread without individual reads',
    () async {
      client.rows = directoryRows();
      await host.refresh();
      client.rows = directoryRows(newResults: true);
      var notifications = 0;
      reading.addListener(() => notifications++);
      await host.refresh();
      expect(client.readingGets, 0);
      expect(notifications, 1);
      expect(reading.unreadSessions.map((session) => session.id).toSet(), {
        'session-0',
        'session-1',
        'session-2',
      });
    },
  );

  test('an earlier catalog cannot undo a local acknowledgement', () async {
    final old = client.session;
    final started = Completer<void>();
    final catalog = Completer<ConversationCatalog>();
    client.onCatalog = () {
      started.complete();
      return catalog.future;
    };
    final refresh = host.refresh();
    await started.future;
    await reading.acknowledge(old.id, reading.state(old.id)!);
    final read = Completer<ConversationReadState>();
    client.onRead = () => read.future;
    catalog.complete(
      ConversationCatalog.fromJson({
        'sessions': [old.json],
      }),
    );
    await refresh;

    expect(client.readingGets, 1);
    expect(reading.state(old.id)?.unread, isFalse);
    read.complete(client.reading);
    await reading.refresh(old.id);
    expect(reading.state(old.id)?.unread, isFalse);

    client.onCatalog = null;
    client.reading = readingState(version: 'new-after-local-write');
    await host.refresh();
    expect(client.readingGets, 1);
    expect(reading.state(old.id)?.unread, isTrue);
  });

  test('five route recoveries do not fan out directory reads', () async {
    client.rows = directoryRows();
    await host.refresh();
    for (var i = 0; i < 5; i++) {
      client.route = ConnectionRouteState.recovering;
      host.synchronizeAccess();
      expect(reading.state('session-0')?.current, isFalse);
      client.route = i.isEven
          ? ConnectionRouteState.lan
          : ConnectionRouteState.public;
      await host.refresh();
      expect(reading.state('session-0')?.current, isTrue);
    }
    expect(client.readingGets, 0);
  });

  test(
    'an unknown acknowledgement reconciles once after foregrounding',
    () async {
      final old = reading.state('session-test')!;
      final response = Completer<ConversationReadState>();
      client.onAcknowledge = (_, _) => response.future;
      final ack = reading.acknowledge('session-test', old);
      host.setForeground(false);
      host.synchronizeAccess();
      response.completeError(
        const ApiException('connection_failed', controlOutcome: 'unknown'),
      );
      await ack;
      expect(client.readingGets, 0);
      client.onRead = () async =>
          readingState(status: 'read', version: 'proved');
      await host.resume();
      await reading.refresh('session-test');
      expect(client.readingGets, 1);
      expect(client.readingPosts, 1);
      expect(reading.state('session-test')?.unread, isFalse);
    },
  );

  test(
    'read backs share two slots and pause together after a refusal',
    () async {
      final old = [
        for (var i = 0; i < 20; i++)
          SessionSummary.fromJson({
            ...testSession().json,
            'id': 'session-$i',
            'readState': readingState().json,
          }),
      ];
      client.rows = old;
      await host.refresh();
      final started = Completer<void>();
      final catalog = Completer<ConversationCatalog>();
      client.onCatalog = () {
        started.complete();
        return catalog.future;
      };
      final refresh = host.refresh();
      await started.future;
      final marked = readingState(status: 'read', version: 'local-write');
      client.onAcknowledge = (_, _) async => marked;
      for (final row in old) {
        await reading.acknowledge(row.id, reading.state(row.id)!);
      }

      final attempts = <String>[];
      final resumed = Completer<void>();
      final gates = <String, Completer<ConversationReadState>>{};
      client.onReadFor = (id) {
        attempts.add(id);
        if (attempts.length == 6) resumed.complete();
        return (gates[id] = Completer<ConversationReadState>()).future;
      };
      catalog.complete(
        ConversationCatalog.fromJson({
          'sessions': old.map((row) => row.json).toList(),
        }),
      );
      await refresh;
      expect(attempts, hasLength(2));
      Future<void> settle(String id, {bool refuse = false}) async {
        final read = reading.refresh(id);
        final gate = gates.remove(id)!;
        if (refuse) {
          gate.completeError(
            const ApiException('rate_limited', statusCode: 429),
          );
        } else {
          gate.complete(marked);
        }
        await read;
        await Future<void>.microtask(() {});
      }

      await settle(attempts[0]);
      await settle(attempts[1]);
      await settle(attempts[2]);
      expect(attempts, hasLength(5));
      final fifth = attempts[4];
      await settle(fifth, refuse: true);
      await settle(attempts[3]);
      expect(attempts, hasLength(5));
      expect(reading.error(fifth), isNull);
      await resumed.future;
      expect(attempts, hasLength(7));
      while (gates.isNotEmpty) {
        expect(gates.length, lessThanOrEqualTo(2));
        await settle(gates.keys.first);
      }
      expect(attempts, hasLength(21));
      expect(attempts.toSet(), old.map((row) => row.id).toSet());
      expect(attempts.where((id) => id == fifth), hasLength(2));
      expect(client.readingPosts, 20);
      expect(reading.unreadSessions, isEmpty);
    },
  );

  testWidgets('an observed conversation keeps its five-second refresh', (
    tester,
  ) async {
    final observed = ReadStateRepository(host, now: tester.binding.clock.now);
    addTearDown(observed.dispose);
    final release = observed.observe('session-test');
    await tester.pump();
    expect(client.readingGets, 1);
    await tester.pump(const Duration(milliseconds: 4999));
    expect(client.readingGets, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(client.readingGets, 2);
    release();
  });

  test('old GET cannot restore unread after a successful ACK', () async {
    final delayed = Completer<ConversationReadState>();
    final old = reading.state('session-test')!;
    client.onRead = () => delayed.future;
    final get = reading.refresh('session-test');
    await reading.acknowledge('session-test', old);
    delayed.complete(old);
    await get;
    expect(reading.state('session-test')!.status, 'read');
  });
  test(
    'conflict reads new result without acknowledging it with the old displayed cursor',
    () async {
      final shown = reading.state('session-test')!;
      client.onAcknowledge = (_, _) async {
        client.reading = readingState(version: 'v2', result: 'r2');
        throw const ApiException('read_state_conflict', statusCode: 409);
      };
      await reading.acknowledge('session-test', shown);
      await reading.acknowledge('session-test', shown);
      expect(reading.state('session-test')!.latestResult!.id, 'r2');
      expect(client.readingPosts, 1);
    },
  );
  test(
    'account generation fences late ACK and clears the old shared projection',
    () async {
      final delayed = Completer<ConversationReadState>();
      client.onAcknowledge = (_, _) => delayed.future;
      final ack = reading.acknowledge(
        'session-test',
        reading.state('session-test')!,
      );
      account++;
      reading.reset();
      delayed.complete(readingState(status: 'read'));
      await ack;
      expect(reading.state('session-test'), isNull);
    },
  );
  test(
    'switching computers fences old reads even when session IDs match',
    () async {
      final delayed = Completer<ConversationReadState>();
      client.onRead = () => delayed.future;
      final get = reading.refresh('session-test');
      await host.connect('https://another.example.test');
      delayed.complete(readingState(status: 'read', version: 'old-host'));
      await get;
      expect(reading.state('session-test')!.version, 'v1');
    },
  );
  test(
    'native read change from a refreshed catalog removes pending review',
    () async {
      client.reading = readingState(status: 'read', version: 'native-read');
      await host.refresh();
      await reading.refresh('session-test');
      expect(reading.unreadSessions, isEmpty);
    },
  );
  test(
    'temporary catalog failure retains stale unread and cannot ACK',
    () async {
      client.catalogFailure = const ApiException('connection_failed');
      await expectLater(host.refresh(), throwsA(isA<ApiException>()));
      expect(reading.state('session-test')!.freshness, 'stale');
      await reading.acknowledge('session-test', reading.state('session-test')!);
      expect(client.readingPosts, 0);
      expect(reading.unreadSessions, hasLength(1));
    },
  );
  test(
    'unknown native state retains last unread without enabling a fallback ACK',
    () async {
      client.onRead = () async => ConversationReadState.fromJson({
        'source': 'codex-native',
        'status': 'unknown',
        'freshness': 'stale',
        'version': null,
        'firstUnread': null,
        'latestResult': null,
      });
      await reading.refresh('session-test');
      expect(reading.state('session-test')!.unread, isTrue);
      expect(reading.state('session-test')!.freshness, 'stale');
      expect(reading.hasUnconfirmed, isTrue);
      expect(reading.hasFallback, isFalse);
      await reading.acknowledge('session-test', reading.state('session-test')!);
      expect(client.readingPosts, 0);
      client.onRead = null;
      client.reading = readingState(
        status: 'read',
        version: 'native-fresh-read',
      );
      await reading.refresh('session-test');
      expect(reading.unreadSessions, isEmpty);
    },
  );
  test(
    'a changed account cannot reuse the previous account catalog before a fresh directory',
    () async {
      account++;
      reading.reset();
      final before = client.readingGets;
      await reading.refresh('session-test');
      expect(reading.state('session-test'), isNull);
      expect(client.readingGets, before);
      await host.refresh();
      expect(reading.state('session-test')!.version, 'v1');
    },
  );
  test(
    'an old endpoint keeps stale unread and exposes an upgrade requirement',
    () async {
      client.onRead = () async =>
          throw const ApiException('read_state_unsupported', statusCode: 404);
      await reading.refresh('session-test');
      expect(reading.hasUnsupported, isTrue);
      expect(reading.unreadSessions, hasLength(1));
      expect(reading.state('session-test')!.current, isFalse);
    },
  );
  test(
    'concurrent and short-window refreshes coalesce to one GET and serialize forced reads',
    () async {
      var now = DateTime(2026, 11, 28, 12);
      final timed = ReadStateRepository(
        host,
        accountGeneration: () => account,
        now: () => now,
      );
      addTearDown(timed.dispose);
      final firstGate = Completer<ConversationReadState>();
      var active = 0, maxActive = 0;
      client.onRead = () async {
        active++;
        if (active > maxActive) maxActive = active;
        try {
          if (client.readingGets == 1) return await firstGate.future;
          return client.reading;
        } finally {
          active--;
        }
      };
      final a = timed.refresh('session-test');
      final b = timed.refresh('session-test');
      final forced = timed.refresh('session-test', force: true);
      expect(client.readingGets, 1);
      firstGate.complete(readingState(version: 'v1'));
      await Future.wait([a, b, forced]);
      expect(maxActive, 1);
      expect(client.readingGets, 2);
      // Immediate repeat within reuseWindow reuses the fresh snapshot.
      now = now.add(const Duration(milliseconds: 200));
      await timed.refresh('session-test');
      await timed.refresh('session-test');
      expect(client.readingGets, 2);
      // Once reuseWindow elapses, a new GET is issued.
      now = now.add(const Duration(milliseconds: 200));
      await timed.refresh('session-test');
      expect(client.readingGets, 3);
    },
  );
  test(
    'rate-limit and busy ACK refusals stay retryable without consuming the attempt',
    () async {
      for (final error in const [
        ApiException('rate_limited', statusCode: 429),
        ApiException('operation_busy', statusCode: 409),
        ApiException(
          'request_timeout',
          statusCode: 503,
          controlOutcome: 'not-dispatched',
        ),
      ]) {
        final shown = reading.state('session-test')!;
        client.onAcknowledge = (_, _) async => throw error;
        final outcome = await reading.acknowledge('session-test', shown);
        expect(outcome, ReadAckOutcome.retryable);
        expect(reading.state('session-test')!.unread, isTrue);
      }
      client.onAcknowledge = null;
      final beforePosts = client.readingPosts;
      final ok = await reading.acknowledge(
        'session-test',
        reading.state('session-test')!,
      );
      expect(ok, ReadAckOutcome.acknowledged);
      expect(reading.state('session-test')!.unread, isFalse);
      expect(client.readingPosts, beforePosts + 1);
      // Already acknowledged: further calls are ignored.
      final again = await reading.acknowledge(
        'session-test',
        readingState(version: 'v1'),
      );
      expect(again, ReadAckOutcome.ignored);
      expect(client.readingPosts, beforePosts + 1);
    },
  );
  test(
    'canAcknowledge false or empty version blocks ACK without consuming opportunity',
    () async {
      client.reading = readingState(canAcknowledge: false);
      await reading.refresh('session-test', force: true);
      expect(
        await reading.acknowledge(
          'session-test',
          reading.state('session-test')!,
        ),
        ReadAckOutcome.ignored,
      );
      expect(client.readingPosts, 0);

      client.reading = readingState(version: null);
      await reading.refresh('session-test', force: true);
      expect(
        await reading.acknowledge(
          'session-test',
          reading.state('session-test')!,
        ),
        ReadAckOutcome.ignored,
      );
      expect(client.readingPosts, 0);

      client.reading = readingState(version: 'v1', canAcknowledge: true);
      await reading.refresh('session-test', force: true);
      expect(
        await reading.acknowledge(
          'session-test',
          reading.state('session-test')!,
        ),
        ReadAckOutcome.acknowledged,
      );
      expect(client.readingPosts, 1);
    },
  );
}
