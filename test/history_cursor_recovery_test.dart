import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

ConversationEventPage _page(List<String> ids, [String? next]) =>
    ConversationEventPage.fromJson({
      'events': [
        for (final id in ids) {'id': id, 'kind': 'user-message', 'content': id},
      ],
      'next_cursor': next,
    });

ConversationEventPage _sourcePage(String scope, String id, String next) =>
    ConversationEventPage.fromJson({
      'events': [
        {
          'id': id,
          'kind': 'agent-message',
          'turn_id': 'current-turn',
          'content': id,
        },
      ],
      'next_cursor': next,
      'block_source_scope': scope,
    });

void main() {
  late HostRepository host;
  late FakeHostClient client;
  late ConversationController controller;

  setUp(() async {
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = FakeHostClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    client.page = _page(['b', 'c'], 'expired');
    controller = ConversationController(host, testSession());
    await controller.initialize();
  });
  tearDown(() {
    controller.dispose();
    host.dispose();
  });

  test(
    'expired cursor resumes through overlap without moving newer rows earlier',
    () async {
      final cursors = <String?>[];
      client.onEvents = (cursor) async {
        cursors.add(cursor);
        return switch (cursor) {
          'expired' => throw const ApiException('invalid_cursor'),
          null => _page(['c', 'd'], 'overlap'),
          'overlap' => _page(['b', 'c'], 'older'),
          'older' => _page(['a', 'b']),
          _ => throw StateError('Unexpected read'),
        };
      };
      await controller.more();
      expect(cursors, ['expired', null, 'overlap', 'older']);
      expect(controller.items.map((item) => item.id), ['a', 'b', 'c', 'd']);
      expect(controller.nextCursor, isNull);
      expect(controller.error, isNull);
    },
  );

  test(
    'missing overlap starts a new history rather than mixing source snapshots',
    () async {
      client.onEvents = (cursor) async => cursor == null
          ? _page(['new'], 'new-older')
          : throw const ApiException('invalid_cursor');
      await controller.more();
      expect(controller.items.map((item) => item.id), ['new']);
      expect(controller.nextCursor, 'new-older');
    },
  );

  test(
    'late cursor recovery after changing computers cannot restore old text',
    () async {
      final latest = Completer<ConversationEventPage>();
      final reading = Completer<void>();
      client.onEvents = (cursor) async {
        if (cursor != null) throw const ApiException('invalid_cursor');
        reading.complete();
        return latest.future;
      };
      final flight = controller.more();
      await reading.future;
      await host.connect('https://other.example.test');
      latest.complete(_page(['secret']));
      await flight;
      expect(controller.valid, isFalse);
      expect(controller.items, isEmpty);
    },
  );

  for (final staleError in [false, true]) {
    test('a replaced transcript retires an in-flight older request '
        '(${staleError ? "stale cursor error" : "late page"})', () async {
      const oldSource = 'aaaaaaaaaaaaaaaaaaaaaa';
      const currentSource = 'bbbbbbbbbbbbbbbbbbbbbb';
      controller.history.clear();
      client.onEvents = (cursor) async => cursor == null
          ? _sourcePage(oldSource, 'old-current', 'older-a')
          : _page(['unaffected'], 'pending-a');
      await controller.readLatestForReceipt();
      await controller.more();
      expect(controller.items.map((item) => item.id), [
        'unaffected',
        'old-current',
      ]);

      final oldPage = Completer<ConversationEventPage>();
      final reading = Completer<void>();
      client.onEvents = (cursor) async {
        if (cursor == null) {
          return _sourcePage(currentSource, 'new-current', 'older-b');
        }
        if (cursor == 'older-b') {
          return _page(['b-earlier'], 'next-b');
        }
        expect(cursor, 'pending-a');
        reading.complete();
        return oldPage.future;
      };
      final flight = controller.more();
      await reading.future;
      await controller.readLatestForReceipt();
      expect(controller.nextCursor, 'older-b');
      if (staleError) {
        oldPage.completeError(const ApiException('invalid_cursor'));
      } else {
        oldPage.complete(_page(['stale-a'], 'stale-next-a'));
      }
      await flight;

      expect(controller.items.map((item) => item.id), [
        'unaffected',
        'new-current',
      ]);
      expect(controller.nextCursor, 'older-b');
      expect(controller.error, isNull);
      await controller.more();
      expect(controller.items.map((item) => item.id), [
        'unaffected',
        'b-earlier',
        'new-current',
      ]);
      expect(controller.nextCursor, 'next-b');
    });
  }

  test(
    'a repeated cursor is bounded so loading earlier cannot spin forever',
    () async {
      var reads = 0;
      client.onEvents = (cursor) async {
        reads++;
        return _page(['b', 'c'], 'loop');
      };
      await controller.more();
      expect(reads, lessThanOrEqualTo(20));
      expect(controller.loadingMore, isFalse);
      expect(controller.items.map((item) => item.id), ['b', 'c']);
    },
  );
}
