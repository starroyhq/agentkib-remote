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
