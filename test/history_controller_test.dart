import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_mobile/history/history_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'files_test_support.dart';

void main() {
  test(
    'references preserve UTF-16 and CRLF, rejecting split surrogates and stale hashes',
    () {
      final record = contentRecord();
      final reference = referenceFromSelection(record, 6, 8);
      expect(record.content.substring(reference.start, reference.end), '😀');
      expect(referenceFromSelection(record, 10, 15).start, 10);
      for (final range in [(6, 7), (7, 8), (-1, 5), (0, 0), (0, 100)]) {
        expect(
          () => referenceFromSelection(record, range.$1, range.$2),
          throwsA(isA<ApiException>()),
        );
      }
      final changed = HistoryLocatedRecord.fromJson({
        ...record.json,
        'content': 'changed',
      });
      expect(
        () => referenceFromSelection(changed, 0, 5),
        throwsA(isA<ApiException>()),
      );
      expect(
        () => referenceFromSelection(contentRecord('字' * 2731), 0, 2731),
        throwsA(isA<ApiException>()),
      );
      expect(
        referenceFromSelection(contentRecord('a' * 8192), 0, 8192).end,
        8192,
      );
    },
  );
  test(
    'search sends selected filters, paginates and resets when index generation changes',
    () async {
      final client = ContentClient();
      final host = contentHost(client);
      final model = HistoryController(host);
      await model.refreshStatus();
      client.searchHistory = (query) async {
        expect(query.workspaceIds, ['workspace-a']);
        expect(query.agents, ['codex']);
        expect(query.kinds, ['assistant']);
        expect(query.archived, false);
        return HistorySearchResult.fromJson({
          'hits': [contentHit(query.cursor == null ? 'first' : 'second').json],
          'status': client.index.json,
          if (query.cursor == null) 'nextCursor': 'next',
        });
      };
      const query = HistorySearchQuery(
        query: 'hello',
        workspaceIds: ['workspace-a'],
        agents: ['codex'],
        kinds: ['assistant'],
        archived: false,
      );
      await model.search(query);
      await model.search(query, more: true);
      expect(model.hits.length, 2);
      await model.locate(contentLocation());
      expect(model.located, isNotNull);
      client.index = contentStatus(generation: 'index-b');
      await model.refreshStatus();
      expect(model.hits, isEmpty);
      expect(model.located, isNull);
      expect(model.cursor, isNull);
      model.dispose();
      host.dispose();
    },
  );
  test('disabled index rejects an in-flight located record', () async {
    final client = ContentClient();
    final host = contentHost(client);
    final model = HistoryController(host);
    await model.refreshStatus();
    final deferred = Completer<HistoryLocatedRecord>();
    client.locateHistory = (_) => deferred.future;
    final locate = model.locate(contentLocation());
    client.index = contentStatus(enabled: false);
    await model.refreshStatus();
    deferred.complete(contentRecord());
    await locate;
    expect(model.located, isNull);
    expect(model.status!.enabled, false);
    model.dispose();
    host.dispose();
  });
  test(
    'changed history scope clears content and rejects late search results',
    () async {
      final client = ContentClient();
      final host = contentHost(client);
      final model = HistoryController(host);
      await model.refreshStatus();
      final deferred = Completer<HistorySearchResult>();
      client.searchHistory = (_) => deferred.future;
      final search = model.search(const HistorySearchQuery(query: 'hello'));
      client.identity = contentAccess(scope: 'new-scope');
      host.synchronizeAccess();
      deferred.complete(
        HistorySearchResult.fromJson({
          'hits': [contentHit().json],
          'status': client.index.json,
        }),
      );
      await search;
      expect(model.hits, isEmpty);
      expect(model.located, isNull);
      expect(model.ended, true);
      model.dispose();
      host.dispose();
    },
  );
  test(
    'reference resolution must return the exact selected identity and source bytes',
    () async {
      final client = ContentClient();
      final host = contentHost(client);
      final model = HistoryController(host);
      await model.refreshStatus();
      await model.locate(contentLocation());
      expect(await model.reference(0, 5), isNotNull);
      client.resolveReferences = (values) async =>
          HistoryReferencesResult.fromJson({
            'references': [
              {'reference': values.single.json, 'content': 'different'},
            ],
          });
      expect(await model.reference(0, 5), isNull);
      expect((model.error as ApiException).code, 'invalid_history_reference');
      client.identity = contentAccess(send: false);
      host.synchronizeAccess();
      expect(await model.reference(0, 5), isNull);
      model.dispose();
      host.dispose();
    },
  );
}
