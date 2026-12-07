import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

const _deadline = Duration(seconds: 5);
final _envelope = jsonObject(
  jsonDecode(File('fixtures/task_summary.json').readAsStringSync()),
);
final _snapshot = jsonObject(_envelope['taskSummary']);
final _access = {...fixture('access'), 'taskSummaryVersion': 1};

http.StreamedResponse _json(Object? data) => http.StreamedResponse(
  Stream.value(utf8.encode(jsonEncode(data))),
  200,
  headers: {'content-type': 'application/json'},
);

List<int> _frame(String type, JsonMap data) =>
    utf8.encode('event: $type\ndata: ${jsonEncode(data)}\n\n');

http.StreamedResponse _stream(Stream<List<int>> frames) =>
    http.StreamedResponse(
      frames,
      200,
      headers: {'content-type': 'text/event-stream'},
    );

AgentKibClient _client(http.Client transport) {
  final client = AgentKibClient(
    connection: HostConnection.https(Uri.parse('https://host.example.invalid')),
    httpClient: transport,
    requestTimeout: _deadline,
    reconnectDelay: const Duration(milliseconds: 1),
  );
  addTearDown(client.closeAndWait);
  return client;
}

void main() {
  test('policy uses the host reason without hiding ACP-only history', () {
    for (final wire in [
      null,
      false,
      {'antigravity': 'antigravity-acp-disabled'},
      {'devin': true},
      {'devin': 'invalid'},
    ]) {
      final access = Access.fromJson({
        ...fixture('access'),
        'disabledSessionProviders': wire,
      });
      expect(access.disabledProviderIds, isEmpty);
    }
    final access = Access.fromJson({
      ...fixture('access'),
      'disabledSessionProviders': {
        'antigravity': 'antigravity-acp-disabled',
        'devin': 'session-unavailable',
      },
    });
    expect(access.disabledProviderIds, {'devin'});
  });

  test('task entries and their counts exclude disabled Providers together', () {
    final original = TaskSummary.tryFromJson(_snapshot)!;
    final entry = original.group(TaskKind.running).entries.single;
    final filtered = original.withoutProviders({entry.agent});
    expect(filtered.group(TaskKind.running).count, 0);
    expect(filtered.group(TaskKind.running).entries, isEmpty);
    expect(original.group(TaskKind.running).count, 1);
    expect(original.withoutProviders({'future-provider'}), same(original));
  });

  test('decodes six groups, result overlap and partial source coverage', () {
    final value = TaskSummary.tryFromJson(_snapshot)!;
    expect(value.version, 'synthetic-scope-1');
    expect(value.groups.keys, TaskKind.values);
    expect(value.groups.values.map((group) => group.count), [1, 1, 1, 1, 1, 1]);
    expect(value.group(TaskKind.pendingAnswer).entries.single.time, isNull);
    final running = value.group(TaskKind.running).entries.single;
    expect(running.place, 'terminal');
    expect(running.time, DateTime.utc(2026, 11, 24, 8, 2));
    final review = value.group(TaskKind.needsReview).entries.single;
    expect(review.outcome, 'completed');
    expect(
      value.group(TaskKind.completed).entries.single.sessionId,
      review.sessionId,
    );
    expect(value.group(TaskKind.failed).entries.single.outcome, 'failed');
    expect(value.coverage.complete, isFalse);
    expect(value.coverage.sources.first.complete, isTrue);
    expect(value.coverage.sources.last.reasons, [
      'source-partial',
      'read-state-stale',
    ]);
    expect(value.coverage.reasons, ['coverage-unknown']);
  });

  test('a malformed summary is unavailable, not a zero-count snapshot', () {
    final groups = jsonObject(_snapshot['groups']);
    for (final wire in [
      null,
      {..._snapshot, 'coverage': null},
      {
        ..._snapshot,
        'groups': {...groups}..remove('failed'),
      },
      {
        ..._snapshot,
        'groups': {
          ...groups,
          'failed': {'count': 1, 'entries': <Object?>[]},
        },
      },
    ]) {
      expect(TaskSummary.tryFromJson(wire), isNull);
    }
    expect(
      Access.fromJson({'taskSummaryVersion': '1'}).taskSummaryVersion,
      isNull,
    );
    expect(
      HostEvent(
        type: 'control-changed',
        data: {..._envelope, 'taskSummaryVersion': 'ignored'},
      ).taskSummary,
      isNull,
    );
  });

  test('opt-in GET leaves the ordinary catalog route untouched', () async {
    final queries = <Map<String, String>>[];
    final host = Harness(
      access: _access,
      handler: (request) async {
        expect(request.method, 'GET');
        expect(endpoint(request), 'catalog');
        queries.add(request.url.queryParameters);
        return response(
          request.url.queryParameters['taskSummary'] == '1'
              ? _envelope
              : fixture('catalog'),
        );
      },
    );
    addTearDown(host.client.closeAndWait);
    expect((await host.client.connect()).taskSummaryVersion, 1);
    expect((await host.client.taskSummary())?.version, 'synthetic-scope-1');
    expect((await host.client.catalog()).sessions, isNotEmpty);
    expect(queries, [
      {'taskSummary': '1'},
      <String, String>{},
    ]);
  });

  test('an unadvertised summary makes no extra request', () async {
    final host = Harness();
    addTearDown(host.client.closeAndWait);
    expect((await host.client.connect()).taskSummaryVersion, isNull);
    final requests = host.requests.length;
    expect(await host.client.taskSummary(), isNull);
    expect(host.requests, hasLength(requests));
  });

  test('a summary GET can exceed the ordinary catalog limit', () async {
    final body = jsonEncode({
      ..._envelope,
      'futureField': 'x' * (13 * 1024 * 1024),
    });
    final host = Harness(
      access: _access,
      handler: (_) async => http.Response(body, 200),
    );
    addTearDown(host.client.closeAndWait);
    await host.client.connect();
    expect((await host.client.taskSummary())?.version, 'synthetic-scope-1');
    await expectLater(
      host.client.catalog(),
      throwsA(apiError('response_too_large')),
    );
  });

  test('the summary GET stops at the dedicated 32 MiB limit', () async {
    final chunk = Uint8List(1024 * 1024);
    final client = _client(
      MockClient.streaming((request, _) async {
        return switch (endpoint(request)) {
          'info' => _json({...fixture('info'), 'transport': 'local'}),
          'access' => _json(_access),
          _ => http.StreamedResponse(
            Stream.fromIterable(List.filled(33, chunk)),
            200,
          ),
        };
      }),
    );
    await client.connect();
    await expectLater(
      client.taskSummary(),
      throwsA(apiError('response_too_large')),
    );
  });

  test(
    'global stream publishes snapshots, version-only updates and a new baseline',
    () async {
      final requests = <Map<String, String>>[];
      final client = _client(
        MockClient.streaming((request, _) async {
          switch (endpoint(request)) {
            case 'info':
              return _json({...fixture('info'), 'transport': 'local'});
            case 'access':
              return _json(_access);
            case 'stream':
              requests.add(request.url.queryParameters);
              return _stream(
                Stream.fromIterable(
                  requests.length == 1
                      ? [
                          _frame('session-ready', _envelope),
                          _frame('catalog-invalidated', const {}),
                          _frame('catalog-invalidated', {
                            'taskSummary': {
                              ..._snapshot,
                              'version': 'updated-snapshot',
                            },
                          }),
                          _frame('catalog-invalidated', {
                            'taskSummaryVersion': 'too-large',
                          }),
                        ]
                      : [
                          _frame('session-ready', {
                            'taskSummary': {
                              ..._snapshot,
                              'version': 'fresh-baseline',
                            },
                          }),
                        ],
                ),
              );
            default:
              fail('Unexpected request');
          }
        }),
      );
      await client.connect();
      final events = await client
          .watchSession('')
          .where((update) {
            return {
              'session-ready',
              'catalog-invalidated',
            }.contains(update.event.type);
          })
          .map((update) => update.event)
          .take(5)
          .toList()
          .timeout(_deadline);
      expect(requests, [
        {'protocolVersion': '2', 'taskSummary': '1'},
        {'protocolVersion': '2', 'taskSummary': '1'},
      ]);
      expect(events.map((event) => event.taskSummary?.version), [
        'synthetic-scope-1',
        null,
        'updated-snapshot',
        null,
        'fresh-baseline',
      ]);
      expect(events.map((event) => event.taskSummaryVersion), [
        null,
        null,
        null,
        'too-large',
        null,
      ]);
    },
  );

  test(
    'the catalog list can opt into v2 instead of the task summary',
    () async {
      final queries = <Map<String, String>>[];
      final client = _client(
        MockClient.streaming((request, _) async {
          if (endpoint(request) == 'stream') {
            queries.add(request.url.queryParameters);
          }
          return switch (endpoint(request)) {
            'info' => _json({...fixture('info'), 'transport': 'local'}),
            'access' => _json(_access),
            'stream' => _stream(
              Stream.fromIterable([
                _frame('session-ready', const {}),
                _frame('catalog-invalidated', {
                  'catalogPatch': {'updates': <Object?>[]},
                }),
              ]),
            ),
            _ => throw StateError('Unexpected request'),
          };
        }),
      );
      await client.connect();
      final received = await client
          .watchCatalogPatches()
          .firstWhere((update) => update.event.type == 'catalog-invalidated')
          .timeout(_deadline);
      expect(queries, [
        {'protocolVersion': '2', 'catalogPatch': '2'},
      ]);
      expect(received.event.data['catalogPatch'], {'updates': <Object?>[]});
    },
  );

  test('detail and legacy global streams keep their original query', () async {
    for (final (sessionId, access) in [
      ('', fixture('access')),
      ('test', _access),
    ]) {
      final client = _client(
        MockClient.streaming((request, _) async {
          switch (endpoint(request)) {
            case 'info':
              return _json({...fixture('info'), 'transport': 'local'});
            case 'access':
              return _json(access);
            case 'stream':
              expect(request.url.queryParameters, {
                'protocolVersion': '2',
                if (sessionId.isNotEmpty) 'sessionId': sessionId,
              });
              return _stream(Stream.value(_frame('session-ready', const {})));
            default:
              fail('Unexpected request');
          }
        }),
      );
      await client.connect();
      final ready = await client
          .watchSession(sessionId)
          .firstWhere((update) => update.event.type == 'session-ready')
          .timeout(_deadline);
      expect(ready.event.taskSummary, isNull);
    }
  });

  test(
    'a changed declaration replaces the existing global subscription',
    () async {
      final first = StreamController<List<int>>();
      final queries = <Map<String, String>>[];
      var access = fixture('access');
      final client = _client(
        MockClient.streaming((request, _) async {
          switch (endpoint(request)) {
            case 'info':
              return _json({...fixture('info'), 'transport': 'local'});
            case 'access':
              return _json(access);
            case 'stream':
              queries.add(request.url.queryParameters);
              return _stream(
                queries.length == 1
                    ? first.stream
                    : Stream.value(_frame('session-ready', _envelope)),
              );
            default:
              fail('Unexpected request');
          }
        }),
      );
      addTearDown(first.close);
      await client.connect();
      final legacyReady = Completer<void>();
      final upgradedSnapshot = Completer<TaskSummary>();
      final subscription = client.watchSession('').listen((update) {
        if (update.event.type != 'session-ready') return;
        if (update.event.taskSummary case final summary?) {
          if (!upgradedSnapshot.isCompleted) upgradedSnapshot.complete(summary);
        } else if (!legacyReady.isCompleted) {
          legacyReady.complete();
        }
      });
      addTearDown(subscription.cancel);
      first.add(_frame('session-ready', const {}));
      await legacyReady.future.timeout(_deadline);
      access = _access;
      await client.access();
      expect(
        (await upgradedSnapshot.future.timeout(_deadline)).version,
        'synthetic-scope-1',
      );
      expect(queries.take(2), [
        {'protocolVersion': '2'},
        {'protocolVersion': '2', 'taskSummary': '1'},
      ]);
    },
  );

  test('queued task events from the old reader scope are dropped', () async {
    final first = StreamController<List<int>>();
    final current = StreamController<List<int>>();
    final reconnected = Completer<void>();
    var access = {..._access, 'historySearchScope': 'old-reader'};
    var opens = 0;
    final client = _client(
      MockClient.streaming((request, _) async {
        switch (endpoint(request)) {
          case 'info':
            return _json({...fixture('info'), 'transport': 'local'});
          case 'access':
            return _json(access);
          case 'stream':
            if (++opens == 1) return _stream(first.stream);
            reconnected.complete();
            return _stream(current.stream);
          default:
            fail('Unexpected request');
        }
      }),
    );
    addTearDown(first.close);
    addTearDown(current.close);
    await client.connect();
    final initialReady = Completer<void>();
    final currentReady = Completer<void>();
    final versions = <String>[];
    final markers = <String>[];
    final sub = client.watchSession('').listen((update) {
      if (update.event.taskSummaryVersion case final version?) {
        markers.add(version);
      }
      final summary = update.event.taskSummary;
      if (summary == null) return;
      versions.add(summary.version);
      if (summary.version == _snapshot['version']) initialReady.complete();
      if (summary.version == 'current-reader') currentReady.complete();
    });
    addTearDown(sub.cancel);
    first.add(_frame('session-ready', _envelope));
    await initialReady.future.timeout(_deadline);
    sub.pause();
    access = {..._access, 'historySearchScope': 'current-reader'};
    first.add([
      ..._frame('catalog-invalidated', {
        'taskSummary': {..._snapshot, 'version': 'old-private-snapshot'},
      }),
      ..._frame('catalog-invalidated', {'taskSummaryVersion': 'old-marker'}),
      ..._frame('access-changed', const {}),
    ]);
    await reconnected.future.timeout(_deadline);
    current.add(
      _frame('session-ready', {
        'taskSummary': {..._snapshot, 'version': 'current-reader'},
      }),
    );
    sub.resume();
    await currentReady.future.timeout(_deadline);
    expect(versions, ['synthetic-scope-1', 'current-reader']);
    expect(markers, isEmpty);
  });

  test('queued catalog patches from the previous scope are dropped', () async {
    final first = StreamController<List<int>>();
    final second = StreamController<List<int>>();
    final connected = Completer<void>();
    var access = {..._access, 'historySearchScope': 'previous'};
    var opens = 0;
    final client = _client(
      MockClient.streaming((request, _) async {
        switch (endpoint(request)) {
          case 'info':
            return _json({...fixture('info'), 'transport': 'local'});
          case 'access':
            return _json(access);
          case 'stream':
            if (++opens == 1) return _stream(first.stream);
            connected.complete();
            return _stream(second.stream);
        }
        throw StateError('Unexpected request');
      }),
    );
    addTearDown(first.close);
    addTearDown(second.close);
    await client.connect();
    final ready = Completer<void>(), updated = Completer<void>();
    final patches = <Object?>[];
    final subscription = client.watchCatalogPatches().listen((update) {
      if (update.event.type == 'session-ready' && !ready.isCompleted) {
        ready.complete();
      }
      if (update.event.type == 'catalog-invalidated') {
        patches.add(update.event.data['catalogPatch']);
        if (patches.last == 'current') updated.complete();
      }
    });
    addTearDown(subscription.cancel);
    first.add(_frame('session-ready', const {}));
    await ready.future.timeout(_deadline);
    subscription.pause();
    access = {..._access, 'historySearchScope': 'current'};
    first.add([
      ..._frame('catalog-invalidated', {'catalogPatch': 'previous'}),
      ..._frame('access-changed', const {}),
    ]);
    await connected.future.timeout(_deadline);
    second.add(_frame('catalog-invalidated', {'catalogPatch': 'current'}));
    subscription.resume();
    await updated.future.timeout(_deadline);
    expect(patches, ['current']);
  });

  test('scope changes while an old summary GET is in flight', () async {
    final requested = Completer<void>();
    final oldReply = Completer<http.Response>();
    final host = Harness(
      access: {..._access, 'historySearchScope': 'old-reader'},
      handler: (_) {
        requested.complete();
        return oldReply.future;
      },
    );
    addTearDown(host.client.closeAndWait);
    await host.client.connect();
    final result = host.client.taskSummary();
    await requested.future.timeout(_deadline);
    host.accessValue = {..._access, 'historySearchScope': 'current-reader'};
    await host.client.access();
    oldReply.complete(response(_envelope));
    expect(await result, isNull);
  });
}
