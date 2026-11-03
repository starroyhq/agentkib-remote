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
}
