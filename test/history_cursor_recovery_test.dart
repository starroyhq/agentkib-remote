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

const _stale = ApiException('stale_cursor', statusCode: 409);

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
          'expired' => throw _stale,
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
      client.onEvents = (cursor) async =>
          cursor == null ? _page(['new'], 'new-older') : throw _stale;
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
        if (cursor != null) throw _stale;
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

  for (final failure in [
    const ApiException('access_changed', statusCode: 403),
    const ApiException('rate_limited', statusCode: 429),
    const ApiException('history-source-unavailable', statusCode: 410),
    const ApiException(
      'request_failed',
      statusCode: 500,
      reason: SessionHistoryReadReason.transcriptCursorStale,
    ),
    const ApiException('request_cancelled'),
    const ApiException('invalid_cursor', statusCode: 400),
  ]) {
    test('keeps the current page and exposes ${failure.code}', () async {
      final cursors = <String?>[];
      client.onEvents = (cursor) async {
        cursors.add(cursor);
        if (cursor != null) throw failure;
        return _page(['replacement']);
      };

      await controller.more();

      expect(cursors, ['expired']);
      expect(controller.items.map((item) => item.id), ['b', 'c']);
      expect(controller.nextCursor, 'expired');
      expect(controller.error, same(failure));
      expect(controller.loadingMore, isFalse);
    });
  }

  test('reports a stale cursor that persists after rebuilding once', () async {
    final cursors = <String?>[];
    final stillStale = ApiException('stale_cursor', statusCode: 409);
    client.onEvents = (cursor) async {
      cursors.add(cursor);
      return switch (cursor) {
        'expired' => throw _stale,
        null => _page(['b', 'c'], 'rebuilt'),
        'rebuilt' => throw stillStale,
        _ => throw StateError('Unexpected read'),
      };
    };

    await controller.more();

    expect(cursors, ['expired', null, 'rebuilt']);
    expect(controller.items.map((item) => item.id), ['b', 'c']);
    expect(controller.error, same(stillStale));
    expect(controller.loadingMore, isFalse);
  });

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
