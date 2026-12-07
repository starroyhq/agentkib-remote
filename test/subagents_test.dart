import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart'
    show MessageCard;
import 'package:agentkib_remote/conversations/subagents.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

SubagentCatalog catalog(
  List<Map<String, Object?>> values, {
  bool partial = false,
}) => SubagentCatalog.fromJson({
  'version': 1,
  'sessionId': 'session-test',
  'agents': values,
  if (partial) 'partial': true,
});

Map<String, Object?> child(
  String id, {
  String agent = 'codex',
  String status = 'running',
  bool readable = true,
  String? parentId,
}) => {
  'id': id,
  'name': 'Review $id',
  'agent': agent,
  'status': status,
  'readable': readable,
  'parentId': ?parentId,
};

SubagentEventPage page(String id, String text, {String? cursor}) =>
    SubagentEventPage.fromJson({
      'version': 1,
      'sessionId': 'session-test',
      'subagentId': id,
      'events': [
        {'id': '$id:$text', 'kind': 'agent-message', 'content': text},
      ],
      'next_cursor': cursor,
    });

SubagentEventPage historyPage(
  int start, {
  int count = 50,
  String? epoch,
  String? cursor,
  String prefix = 'Record',
}) => SubagentEventPage.fromJson({
  'version': 1,
  'sessionId': 'session-test',
  'subagentId': 'one',
  'epoch': ?epoch,
  'events': [
    for (var index = start; index < start + count; index++)
      {
        'id': 'record-$index',
        'kind': 'agent-message',
        'content': '$prefix $index',
      },
  ],
  'next_cursor': cursor,
});

class SubagentClient extends FakeHostClient {
  SubagentClient(super.connection);
  SubagentCatalog children = catalog([child('one')]);
  Future<SubagentCatalog> Function()? readChildren;
  Future<SubagentEventPage> Function(String, String?)? readChild;
  int catalogReads = 0, historyReads = 0;

  @override
  Future<SubagentCatalog> subagents(String sessionId) async {
    catalogReads++;
    return readChildren == null ? children : readChildren!();
  }

  @override
  Future<SubagentEventPage> subagentEvents(
    String sessionId,
    String subagentId, {
    String? cursor,
  }) async {
    historyReads++;
    return readChild == null
        ? page(subagentId, 'Child report $subagentId')
        : readChild!(subagentId, cursor);
  }
}

void main() {
  late HostRepository host;
  late SubagentClient client;
  late ConversationController parent;

  setUp(() async {
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client = SubagentClient(connection),
    );
    await host.connect('https://synthetic.example.test');
    parent = ConversationController(
      host,
      testSession(),
      loadHistory: false,
      watch: false,
    );
    await parent.initialize();
  });

  tearDown(() {
    parent.dispose();
    host.dispose();
  });

  Future<SubagentWatch> observe(WidgetTester tester) async {
    final watch = SubagentWatch(parent);
    await tester.pumpWidget(_WatchOwner(watch: watch));
    return watch;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
  }

  testWidgets('counts only known active Codex and Claude children', (
    tester,
  ) async {
    client.children = catalog([
      child('one'),
      child('two', agent: 'claude-code', status: 'waiting-input'),
      child('done', status: 'completed'),
      child('unknown', status: 'unknown'),
    ]);
    final watch = await observe(tester);
    await tester.pump();
    expect(watch.activeCount, 2);
    expect(watch.waitingCount, 1);
    expect(watch.agents.length, 4);
    client.readChildren = () async =>
        throw const ApiException('network_unknown');
    await watch.refresh();
    expect(watch.stale, isTrue);
    expect(watch.agents.length, 4);
    expect(watch.activeCount, 0);
    client.readChildren = null;
    await watch.refresh();
    expect(watch.stale, isFalse);
    expect(watch.activeCount, 2);
  });

  testWidgets('unsupported old host silently removes the feature', (
    tester,
  ) async {
    client.readChildren = () async =>
        throw const ApiException('not_found', statusCode: 404);
    final watch = await observe(tester);
    await tester.pump();
    expect(watch.unsupported, isTrue);
    expect(watch.agents, isEmpty);
    await tester.pump(const Duration(seconds: 9));
    expect(client.catalogReads, 1);
  });

  testWidgets('background stops reads and ignores in-flight child results', (
    tester,
  ) async {
    final watch = await observe(tester);
    await tester.pump();
    watch.openSheet();
    final pending = Completer<SubagentEventPage>();
    client.readChild = (_, _) => pending.future;
    watch.select('one');
    await tester.pump();
    watch.didChangeAppLifecycleState(AppLifecycleState.paused);
    final calls = client.catalogReads;
    pending.complete(page('one', 'Late private text'));
    await tester.pump(const Duration(seconds: 9));
    expect(client.catalogReads, calls);
    expect(watch.history('one').items, isEmpty);
    expect(watch.stale, isTrue);
    watch.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    expect(client.catalogReads, calls + 1);
  });

  testWidgets('a background task neither counts as a child nor leaves a gap', (
    tester,
  ) async {
    parent.dispose();
    parent = ConversationController(
      host,
      testSession(agent: 'claude-code'),
      loadHistory: false,
      watch: false,
    );
    client.state = idleLive().merge({
      'executionMode': 'claude-managed',
      'activities': [
        {
          'id': 'background-one',
          'kind': 'background-task',
          'title': 'Synthetic dev server',
          'status': 'running',
        },
      ],
    });
    client.readChildren = () async => catalog([]);
    await parent.initialize();
    const panel = ValueKey('empty-subagent-panel');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SubagentPanel(key: panel, parent: parent),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('subagents-capsule')), findsNothing);
    expect(tester.getSize(find.byKey(panel)).height, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'changing child fences late history without changing parent state',
    (tester) async {
      client.children = catalog([
        child('one'),
        child('two', agent: 'claude-code'),
      ]);
      final watch = await observe(tester);
      await tester.pump();
      final pending = Completer<SubagentEventPage>();
      client.readChild = (id, _) => id == 'one'
          ? pending.future
          : Future.value(page('two', 'Claude report'));
      parent.updateDraft('Keep my draft');
      watch.openSheet();
      watch.select('one');
      watch.select('two');
      await tester.pump();
      pending.complete(page('one', 'Late Codex report'));
      await tester.pump();
      expect(watch.selectedId, 'two');
      expect(watch.history('two').items.single.content, 'Claude report');
      expect(watch.history('one').items, isEmpty);
      expect(parent.draftText, 'Keep my draft');
      expect(parent.connected, isTrue);
      expect(parent.suspended, isFalse);
      expect(client.sends, 0);
    },
  );

  testWidgets('revoked parent clears children and ignores delayed catalog', (
    tester,
  ) async {
    final pending = Completer<SubagentCatalog>();
    client.readChildren = () => pending.future;
    final watch = await observe(tester);
    parent.invalidate();
    pending.complete(catalog([child('one')]));
    await tester.pump();
    expect(watch.valid, isFalse);
    expect(watch.agents, isEmpty);
    expect(watch.selectedId, isNull);
  });

  testWidgets(
    'a newer parent stream projection wins over a delayed HTTP read',
    (tester) async {
      final watch = await observe(tester);
      await tester.pump();
      final delayed = Completer<SubagentCatalog>();
      client.readChildren = () => delayed.future;
      final reading = watch.refresh();
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'subagents': catalog([child('one', status: 'completed')]).json,
      });
      await parent.refreshLive();
      delayed.complete(catalog([child('one')]));
      await reading;
      expect(watch.agents.single.status, 'completed');
      expect(watch.activeCount, 0);
      expect(watch.stale, isFalse);
    },
  );

  testWidgets(
    'partial worker observations preserve native children and selected history',
    (tester) async {
      final watch = await observe(tester);
      await tester.pump();
      watch.openSheet();
      watch.select('one');
      await tester.pump();
      final retained = watch.history('one');
      expect(retained.items.single.content, 'Child report one');

      client.state = LiveState.fromJson({
        ...idleLive().json,
        'subagents': catalog([], partial: true).json,
      });
      await parent.refreshLive();
      expect(watch.agents.single.id, 'one');
      expect(watch.selectedId, 'one');
      expect(identical(watch.history('one'), retained), isTrue);

      client.state = LiveState.fromJson({
        ...idleLive().json,
        'subagents': catalog([
          child('two', agent: 'claude-code'),
          child('one', status: 'completed'),
        ], partial: true).json,
      });
      await parent.refreshLive();
      expect(watch.agents.map((v) => v.id), ['one', 'two']);
      expect(watch.agents.first.status, 'completed');
      expect(watch.selectedId, 'one');
      expect(retained.items.single.content, 'Child report one');

      client.children = catalog([child('two', agent: 'claude-code')]);
      await watch.refresh();
      expect(watch.agents.single.id, 'two');
      expect(watch.selectedId, isNull);
      expect(watch.history('one').items, isEmpty);
    },
  );

  testWidgets(
    'partial updates overlay a delayed full catalog without losing its archive',
    (tester) async {
      final delayed = Completer<SubagentCatalog>();
      client.readChildren = () => delayed.future;
      final watch = await observe(tester);
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'subagents': catalog([
          child('one', status: 'completed'),
          child('new', agent: 'claude-code'),
        ], partial: true).json,
      });
      await parent.refreshLive();
      delayed.complete(catalog([child('one'), child('historical')]));
      await tester.pump();
      expect(watch.agents.map((v) => v.id).toSet(), {
        'one',
        'new',
        'historical',
      });
      expect(watch.agents.firstWhere((v) => v.id == 'one').status, 'completed');
      expect(watch.activeCount, 2);
      expect(watch.stale, isFalse);
    },
  );

  testWidgets(
    'partial unreadability revokes retained history and rejects late text',
    (tester) async {
      final watch = await observe(tester);
      final delayed = Completer<SubagentEventPage>();
      client.readChild = (_, _) => delayed.future;
      watch.openSheet();
      watch.select('one');
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'subagents': catalog([
          child('one', readable: false),
        ], partial: true).json,
      });
      await parent.refreshLive();
      delayed.complete(page('one', 'Revoked child text'));
      await tester.pump();
      expect(watch.selected?.readable, isFalse);
      expect(watch.history('one').items, isEmpty);
    },
  );

  testWidgets(
    'unavailable snapshot preserves rows without claiming active state',
    (tester) async {
      final watch = await observe(tester);
      client.children = SubagentCatalog.fromJson({
        'version': 1,
        'sessionId': 'session-test',
        'available': false,
        'agents': <Object?>[],
      });
      await watch.refresh();
      expect(watch.agents.single.id, 'one');
      expect(watch.stale, isTrue);
      expect(watch.activeCount, 0);
    },
  );

  testWidgets(
    'native final replaces child stream overlay and an epoch change replaces old source',
    (tester) async {
      final watch = await observe(tester);
      var current = SubagentEventPage.fromJson({
        ...page('one', 'Streaming child').json,
        'epoch': 'memory-one',
        'events': [
          {
            'id': 'stream-one',
            'kind': 'agent-message',
            'content': 'Streaming child',
            'ephemeral': true,
          },
        ],
      });
      client.readChild = (_, _) async => current;
      watch.openSheet();
      watch.select('one');
      await tester.pump();
      current = SubagentEventPage.fromJson({
        ...page('one', 'Native final').json,
        'epoch': 'memory-one',
      });
      await watch.refreshHistory();
      expect(watch.history('one').items.map((v) => v.content), [
        'Native final',
      ]);
      current = SubagentEventPage.fromJson({
        ...page('one', 'Replacement transcript').json,
        'epoch': 'file-two',
      });
      await watch.refreshHistory();
      expect(watch.history('one').items.map((v) => v.content), [
        'Replacement transcript',
      ]);
      expect(watch.history('one').sourceEpoch, 'file-two');
    },
  );

  testWidgets(
    'visible child history merges updates and older pages without duplicates',
    (tester) async {
      final watch = await observe(tester);
      await tester.pump();
      client.readChild = (id, cursor) async => cursor == 'older'
          ? page(id, 'Older report')
          : page(id, 'Latest report', cursor: 'older');
      watch.openSheet();
      watch.select('one');
      await tester.pump();
      await watch.refreshHistory();
      expect(watch.history('one').items.length, 1);
      await watch.refreshHistory(older: true);
      expect(watch.history('one').items.map((v) => v.content), [
        'Older report',
        'Latest report',
      ]);
      watch.closeSheet();
      final calls = client.historyReads;
      await tester.pump(const Duration(seconds: 6));
      expect(client.historyReads, calls);
    },
  );

  testWidgets(
    'native epoch replaces a memory page and its incompatible cursor',
    (tester) async {
      final watch = await observe(tester);
      var native = false;
      final cursors = <String?>[];
      client.readChild = (_, cursor) async {
        cursors.add(cursor);
        if (!native) {
          return historyPage(
            950,
            cursor: 'memory-before-950',
            prefix: 'Memory',
          );
        }
        if (cursor != null) {
          expect(cursor, 'native-before-950');
          return historyPage(
            900,
            epoch: 'native-source',
            cursor: 'native-before-900',
            prefix: 'Native',
          );
        }
        return historyPage(
          950,
          epoch: 'native-source',
          cursor: 'native-before-950',
          prefix: 'Native',
        );
      };
      watch.openSheet();
      watch.select('one');
      await tester.pump();
      expect(watch.history('one').items.length, 50);
      expect(watch.history('one').nextCursor, 'memory-before-950');
      native = true;
      await watch.refreshHistory();
      expect(watch.history('one').sourceEpoch, 'native-source');
      expect(watch.history('one').nextCursor, 'native-before-950');
      await watch.refreshHistory(older: true);
      expect(cursors, [null, null, 'native-before-950']);
      expect(watch.history('one').items.length, 100);
      expect(
        watch
            .history('one')
            .items
            .every((item) => item.content.startsWith('Native')),
        isTrue,
      );
      expect(watch.history('one').nextCursor, 'native-before-900');
    },
  );

  testWidgets(
    'bounded older pagination keeps the requested page and latest restores a valid window',
    (tester) async {
      final watch = await observe(tester);
      final cursors = <String?>[];
      client.readChild = (_, cursor) async {
        cursors.add(cursor);
        final start = cursor == null ? 1950 : int.parse(cursor) - 50;
        return historyPage(start, epoch: 'source', cursor: '$start');
      };
      watch.openSheet();
      watch.select('one');
      await tester.pump();
      for (var index = 0; index < 20; index++) {
        await watch.refreshHistory(older: true);
      }
      final history = watch.history('one');
      expect(history.items.length, 1000);
      expect(history.items.first.id, 'record-950');
      expect(history.items.last.id, 'record-1949');
      expect(history.items.any((item) => item.id == 'record-1000'), isTrue);
      expect(history.nextCursor, '950');
      final calls = client.historyReads;
      await watch.refreshHistory();
      expect(client.historyReads, calls + 1);
      expect(history.items.first.id, 'record-950');
      await watch.jumpToLatest();
      expect(history.items.length, 50);
      expect(history.items.first.id, 'record-1950');
      expect(history.nextCursor, '1950');
      await watch.refreshHistory(older: true);
      expect(cursors.last, '1950');
      expect(history.items.first.id, 'record-1900');
      expect(history.items.last.id, 'record-1999');
    },
  );

  testWidgets(
    'a removed child rejects late text and reappears with an empty verified cache',
    (tester) async {
      final watch = await observe(tester);
      final delayed = Completer<SubagentEventPage>();
      client.readChild = (_, _) => delayed.future;
      watch.openSheet();
      watch.select('one');
      client.children = catalog([]);
      await watch.refresh();
      delayed.complete(page('one', 'Late removed text'));
      await tester.pump();
      expect(watch.selectedId, isNull);
      client.children = catalog([child('one')]);
      await watch.refresh();
      expect(watch.history('one').items, isEmpty);
      client.readChild = (_, _) async => page('one', 'New verified child text');
      watch.select('one');
      await tester.pump();
      expect(
        watch.history('one').items.single.content,
        'New verified child text',
      );
    },
  );

  testWidgets(
    'live terminal activities are visible even without child history access',
    (tester) async {
      parent.dispose();
      parent = ConversationController(
        host,
        testSession(agent: 'claude-code'),
        loadHistory: false,
        watch: false,
      );
      client.state = idleLive().merge({
        'executionMode': 'claude-follower',
        'activities': [
          {
            'id': 'terminal-only',
            'kind': 'subagent',
            'title': 'Read project files',
            'status': 'running',
          },
        ],
      });
      client.readChildren = () async =>
          throw const ApiException('not_found', statusCode: 404);
      await parent.initialize();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: SubagentPanel(parent: parent)),
        ),
      );
      await settle(tester);
      final capsule = find.byKey(const ValueKey('subagents-capsule'));
      expect(find.text('1 subagent'), findsOneWidget);

      await tester.tap(capsule);
      await settle(tester);
      expect(find.text('In progress'), findsOneWidget);
      final row = find.byKey(const ValueKey('subagent:terminal-only'));
      expect(row, findsOneWidget);
      expect(find.text('Read project files'), findsOneWidget);
      expect(tester.widget<ListTile>(row).onTap, isNull);
      expect(client.historyReads, 0);

      client.state = client.state.merge({'activities': []});
      await parent.refreshLive();
      await settle(tester);
      expect(row, findsNothing);
      expect(capsule, findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'live activity overlays a readable child without duplicating it',
    (tester) async {
      client.state = idleLive().merge({
        'activities': [
          {
            'id': 'live-one',
            'kind': 'subagent',
            'title': 'Review one',
            'status': 'waiting-input',
            'childId': 'one',
          },
        ],
      });
      await parent.refreshLive();
      final watch = await observe(tester);
      await tester.pump();

      expect(watch.displayAgents, hasLength(1));
      expect(watch.displayAgents.single.readable, isTrue);
      expect(watch.waitingCount, 1);
      watch.openSheet();
      watch.select('one');
      await tester.pump();
      expect(client.historyReads, 1);
      expect(watch.history('one').items.single.content, 'Child report one');
    },
  );

  testWidgets(
    'capsule opens list then read-only child sheet and preserves draft',
    (tester) async {
      final draft = TextEditingController(text: 'Unsent parent message');
      addTearDown(draft.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Column(
              children: [
                const Expanded(child: Text('Parent conversation')),
                SubagentPanel(parent: parent),
                TextField(controller: draft),
              ],
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.text('1 subagent'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subagents-capsule')));
      await settle(tester);
      expect(find.byKey(const ValueKey('subagent:one')), findsOneWidget);
      expect(find.byKey(const ValueKey('subagents-close')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('subagent:one')));
      await settle(tester);
      expect(find.text('Child report one'), findsOneWidget);
      expect(find.byKey(const ValueKey('subagent-back')), findsOneWidget);
      expect(client.sends, 0);
      expect(parent.connected, isTrue);
      await tester.tap(find.byKey(const ValueKey('subagent-back')));
      await settle(tester);
      expect(find.byKey(const ValueKey('subagent:one')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subagents-close')));
      await settle(tester);
      expect(draft.text, 'Unsent parent message');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'completed children retain a quiet history entry and unknown is not active',
    (tester) async {
      client.children = catalog([
        child('done', status: 'completed'),
        child('unknown', status: 'unknown', readable: false),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: SubagentPanel(parent: parent)),
        ),
      );
      await settle(tester);
      expect(find.text('2 subagents'), findsOneWidget);
      expect(find.textContaining('active subagents'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('subagents-capsule')));
      await settle(tester);
      expect(find.text('Status unknown'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subagent:unknown')));
      await settle(tester);
      expect(
        find.text('No verified conversation record is available yet'),
        findsOneWidget,
      );
      expect(client.historyReads, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'revoking access while a child sheet is open removes child text',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: SubagentPanel(parent: parent)),
        ),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('subagents-capsule')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('subagent:one')));
      await settle(tester);
      expect(find.text('Child report one'), findsOneWidget);
      parent.invalidate();
      await settle(tester);
      expect(find.text('Child report one'), findsNothing);
      expect(
        find.text(
          'Computer disconnected or changed. Return to the conversation list',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('subagents-capsule')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a Claude parent uses the same read-only child navigation', (
    tester,
  ) async {
    parent.dispose();
    parent = ConversationController(
      host,
      SessionSummary.fromJson({...testSession().json, 'agent': 'claude-code'}),
      loadHistory: false,
      watch: false,
    );
    await parent.initialize();
    client.children = catalog([
      child('one', agent: 'claude-code', status: 'completed'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: SubagentPanel(parent: parent)),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('subagents-capsule')));
    await settle(tester);
    expect(find.text('Completed'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('subagent:one')));
    await settle(tester);
    expect(find.text('Child report one'), findsOneWidget);
    expect(client.sends, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'scrolling up shows Latest immediately without a polling update',
    (tester) async {
      client.readChild = (_, _) async => historyPage(
        0,
        prefix:
            'A detailed child report with enough text to wrap on this screen',
      );
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: SubagentPanel(parent: parent)),
        ),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('subagents-capsule')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('subagent:one')));
      await settle(tester);
      final reads = client.historyReads;
      final history = find.byKey(
        const PageStorageKey('subagent-history:one:null'),
      );
      final scroll = tester.widget<ListView>(history).controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      scroll.jumpTo(
        (scroll.position.maxScrollExtent - 350).clamp(
          0.0,
          scroll.position.maxScrollExtent,
        ),
      );
      await tester.pump();
      expect(client.historyReads, reads);
      expect(find.byKey(const ValueKey('subagent-latest')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a covering route pauses child reads until the Sheet becomes visible',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: SubagentPanel(parent: parent)),
        ),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('subagents-capsule')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('subagent:one')));
      await settle(tester);
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Preview route')),
          ),
        ),
      );
      await settle(tester);
      final reads = client.historyReads;
      await tester.pump(const Duration(seconds: 6));
      expect(client.historyReads, reads);
      navigator.pop();
      await settle(tester);
      await tester.pump(const Duration(seconds: 3));
      expect(client.historyReads, greaterThan(reads));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a live-only child shows a neutral incomplete-record hint until native history arrives',
    (tester) async {
      var native = false;
      client.readChild = (_, _) async => SubagentEventPage.fromJson({
        ...page('one', 'Visible child report').json,
        'warnings': native ? <String>[] : ['SUBAGENT_LIVE_WINDOW'],
        if (native) 'epoch': 'native',
      });
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: SubagentPanel(parent: parent)),
        ),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('subagents-capsule')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('subagent:one')));
      await settle(tester);
      expect(
        find.text(
          'The complete record is not available yet; showing received content',
        ),
        findsOneWidget,
      );
      expect(find.text('SUBAGENT_LIVE_WINDOW'), findsNothing);
      native = true;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(
        find.text(
          'The complete record is not available yet; showing received content',
        ),
        findsNothing,
      );
      expect(find.text('Visible child report'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'child task messages retain a user bubble without a writable controller',
    (tester) async {
      client.readChild = (_, _) async => SubagentEventPage.fromJson({
        ...page('one', 'Child answer').json,
        'events': [
          {'id': 'task', 'kind': 'user-message', 'content': 'Delegated task'},
          {'id': 'answer', 'kind': 'agent-message', 'content': 'Child answer'},
        ],
      });
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: SubagentPanel(parent: parent)),
        ),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('subagents-capsule')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('subagent:one')));
      await settle(tester);
      expect(find.byType(MessageCard), findsOneWidget);
      final bubble = tester.widget<MessageCard>(find.byType(MessageCard));
      expect(bubble.item.content, 'Delegated task');
      expect(bubble.controller, isNull);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Child answer'), findsOneWidget);
      expect(client.sends, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final locale in const [
    Locale('en'),
    Locale('zh'),
    Locale('zh', 'Hant'),
    Locale('ja'),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'subagent navigation fits $locale $brightness with large text',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(390, 844));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          client.children = catalog([
            {
              ...child('one', agent: 'claude-code', status: 'completed'),
              'name': List.filled(12, '子代理检查').join(),
            },
          ]);
          await tester.pumpWidget(
            MaterialApp(
              locale: locale,
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              theme: ThemeData(brightness: brightness),
              builder: (context, value) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(2)),
                child: value!,
              ),
              home: Scaffold(
                body: Center(child: SubagentPanel(parent: parent)),
              ),
            ),
          );
          await settle(tester);
          await tester.tap(find.byKey(const ValueKey('subagents-capsule')));
          await settle(tester);
          await tester.tap(find.byKey(const ValueKey('subagent:one')));
          await settle(tester);
          expect(find.text('Child report one'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }
}

class _WatchOwner extends StatefulWidget {
  const _WatchOwner({required this.watch});
  final SubagentWatch watch;
  @override
  State<_WatchOwner> createState() => _WatchOwnerState();
}

class _WatchOwnerState extends State<_WatchOwner> {
  @override
  Widget build(BuildContext context) => const SizedBox();
  @override
  void dispose() {
    widget.watch.dispose();
    super.dispose();
  }
}
