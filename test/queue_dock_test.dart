import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/form_fields.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/sheet_actions.dart';

const _pendingSteer = PendingControl(
  requestId: '22445f10-15e7-41ab-a66d-f85bd9a84ace',
  kind: 'queue-steer',
  sessionId: 'session-test',
);

class _QueueClient extends FakeHostClient {
  _QueueClient(super.connection, {int? messageTextLimitBytes}) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'experimentalEnabled': true,
      'messageTextLimitBytes': ?messageTextLimitBytes,
      'device': {
        ...approvedAccess().device!.json,
        'send': true,
        'approve': true,
        'manage': true,
        'advancedControl': true,
      },
    });
    state = LiveState.fromJson({
      ...idleLive(5).json,
      'status': 'running',
      'turnId': 'turn-1',
    });
    page = ConversationEventPage.fromJson({
      'events': [
        {
          'id': 'u1',
          'kind': 'user-message',
          'turn_id': 'turn-1',
          'content': 'Run the migration tests',
        },
        {
          'id': 'a1',
          'kind': 'agent-message',
          'turn_id': 'turn-1',
          'content': 'Running migration tests now…',
        },
      ],
    });
  }

  List<Map<String, Object?>> queueItems = [];
  bool paused = false;
  bool offersSteer = true;
  bool offersStart = false;
  bool allowQueueMutations = true;
  bool loseSteerReply = false;
  int queueReads = 0;
  Future<SessionQueue> Function()? onQueue;
  Future<List<PendingControl>> Function()? onReconcilePending;
  final dispatched = <(String, Map<String, Object?>)>[];

  @override
  Future<List<PendingControl>> reconcilePending() =>
      onReconcilePending?.call() ?? super.reconcilePending();

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'queueActions': [
      'list',
      if (offersStart) 'start',
      if (offersSteer) 'steer',
      'reorder',
      'update',
      'delete',
      'pause',
      'resume',
    ],
    'features': {
      'queue-list': {'available': true},
      if (offersStart) 'queue-start': {'available': allowQueueMutations},
      if (offersSteer) 'queue-steer': {'available': allowQueueMutations},
      'queue-reorder': {'available': allowQueueMutations},
      'queue-update': {'available': allowQueueMutations},
      'queue-delete': {'available': allowQueueMutations},
      'queue-pause': {'available': allowQueueMutations},
      'queue-resume': {'available': allowQueueMutations},
    },
  });

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async {
    queueReads++;
    return onQueue?.call() ?? queueSnapshot();
  }

  SessionQueue queueSnapshot() => SessionQueue.fromJson({
    'sessionId': 'session-test',
    'paused': paused,
    'data': queueItems,
  });

  void updateLive(JsonMap patch, {List<String>? invalidatedDomains}) {
    state = state.merge(patch);
    final event = SessionStreamEvent.fromJson({
      'protocolVersion': 2,
      'subscriptionId': 'subscription',
      'sessionId': 'session-test',
      'runtimeBootId': 'boot-test',
      'epoch': 'epoch',
      'seq': state.revision,
      'cursor': '${state.revision}',
      'type': invalidatedDomains == null ? 'state' : 'invalidate',
      'payload': invalidatedDomains == null
          ? state.json
          : {'domains': invalidatedDomains},
    });
    updates.add(
      ConversationUpdate(
        state: ConversationState(
          sessionId: 'session-test',
          live: state,
          ready: true,
          seq: event.seq,
          cursor: event.cursor,
        ),
        event: HostEvent(type: 'session-event', data: event.json),
      ),
    );
  }

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    dispatched.add((action, Map<String, Object?>.of(parameters)));
    if (action == 'queue-delete') {
      final id = parameters['queuedSubmissionId'];
      queueItems.removeWhere((e) => e['id'] == id);
    } else if (action == 'queue-update') {
      final id = parameters['queuedSubmissionId'];
      final text = parameters['text'] as String?;
      for (final item in queueItems) {
        if (item['id'] == id && text != null) item['text'] = text;
      }
    } else if (action == 'queue-steer') {
      if (loseSteerReply) {
        pending = const [_pendingSteer];
        throw const ApiException('network_unknown', controlOutcome: 'unknown');
      }
      final id = parameters['queuedSubmissionId'];
      queueItems.removeWhere((e) => e['id'] == id);
    } else if (action == 'queue-reorder') {
      final ids = (parameters['queuedSubmissionIds'] as List).cast<String>();
      final byId = {for (final e in queueItems) e['id'] as String: e};
      queueItems = [for (final id in ids) ?byId[id]];
    } else if (action == 'queue-resume') {
      paused = false;
    } else if (action == 'queue-pause') {
      paused = true;
    }
    return ControlResult.fromJson({
      'accepted': true,
      'requestId': 'req-${dispatched.length}',
    });
  }
}

void main() {
  Future<({HostRepository host, _QueueClient client})> open(
    WidgetTester tester, {
    String agent = 'codex',
    List<Map<String, Object?>> items = const [],
    bool paused = false,
    bool offersSteer = true,
    bool offersStart = false,
    bool idle = false,
    bool allowQueueMutations = true,
    List<PendingControl> pending = const [],
    Locale locale = const Locale('zh'),
    int? messageTextLimitBytes,
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late _QueueClient client;
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) => client =
          _QueueClient(connection, messageTextLimitBytes: messageTextLimitBytes)
            ..queueItems = [
              for (final item in items) Map<String, Object?>.of(item),
            ]
            ..paused = paused
            ..offersSteer = offersSteer
            ..offersStart = offersStart
            ..pending = pending
            ..allowQueueMutations = allowQueueMutations,
    );
    await host.connect('https://synthetic.example.test', name: 'MacBook Pro');
    if (idle) client.state = idleLive(5);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((_) => host)],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: ConversationScreen(
            session: SessionSummary.fromJson({
              ...testSession().json,
              'agent': agent,
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
    return (host: host, client: client);
  }

  testWidgets(
    'hides queue dock when empty and not paused, and removes menu entry',
    (tester) async {
      await open(tester, items: const [], paused: false);
      expect(find.byKey(const ValueKey('queue-dock')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('conversation-controls')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('menu-queue')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('checks a lost steer receipt without showing a notice', (
    tester,
  ) async {
    void expectNoReceiptNotice() {
      expect(find.byKey(const ValueKey('queue-verify')), findsNothing);
      expect(find.text('结果未确认'), findsNothing);
      expect(find.text('核对中'), findsNothing);
    }

    final env = await open(
      tester,
      items: const [
        {
          'id': 'q1',
          'text': 'Queued item',
          'status': 'pending',
          'actions': {
            'steer': {'available': true},
          },
        },
      ],
    );
    env.client.loseSteerReply = true;
    await tester.tap(find.byKey(const ValueKey('queue-dock-steer-q1')));
    await tester.pumpAndSettle();

    expectNoReceiptNotice();
    expect(find.text('Queued item'), findsOneWidget);

    final lookup = Completer<List<PendingControl>>();
    var checking = false;
    env.client.onReconcilePending = () {
      checking = true;
      return lookup.future;
    };
    env.client.updates.add(
      ConversationUpdate(
        state: ConversationState(
          sessionId: testSession().id,
          live: env.client.state,
          ready: false,
        ),
        connected: false,
        event: const HostEvent(type: 'disconnected'),
      ),
    );
    await tester.pump();
    env.client.ready();
    await tester.pumpAndSettle();
    expect(checking, isTrue);
    expectNoReceiptNotice();

    lookup.complete(const []);
    await tester.pumpAndSettle();
    expectNoReceiptNotice();
    expect(env.client.dispatched.single.$1, 'queue-steer');
  });

  testWidgets('a pending receipt does not keep an empty queue dock open', (
    tester,
  ) async {
    await open(
      tester,
      idle: true,
      offersStart: true,
      pending: const [_pendingSteer],
    );

    expect(find.byKey(const ValueKey('queue-dock')), findsNothing);
    expect(find.text('结果未确认'), findsNothing);
    expect(find.text('核对中'), findsNothing);
  });

  testWidgets('distinguishes dispatched items from unknown outcomes', (
    tester,
  ) async {
    await open(
      tester,
      items: const [
        {'id': 'q1', 'text': 'Already dispatched', 'status': 'dispatched'},
        {'id': 'q2', 'text': 'Still queued', 'status': 'pending'},
        {'id': 'q3', 'text': 'Unknown outcome', 'status': 'unknown'},
      ],
    );

    Finder statusOf(String id) => find.descendant(
      of: find.byKey(ValueKey('queue-dock-item-$id')),
      matching: find.text('结果未确认'),
    );
    expect(find.text('Already dispatched'), findsOneWidget);
    expect(find.text('Still queued'), findsOneWidget);
    expect(statusOf('q1'), findsNothing);
    expect(statusOf('q3'), findsOneWidget);
  });

  for (final (locale, title) in [
    (const Locale('zh'), '排队中 · 1'),
    (
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      '排隊中 · 1',
    ),
    (const Locale('en'), 'Queued · 1'),
    (const Locale('ja'), 'キュー中 · 1'),
  ]) {
    testWidgets('shows queued items without a title in $locale', (
      tester,
    ) async {
      await open(
        tester,
        locale: locale,
        items: const [
          {'id': 'q1', 'text': 'Queued item', 'status': 'pending'},
        ],
      );
      expect(find.text(title), findsNothing);
      expect(find.text('Queued item'), findsOneWidget);
    });
  }

  testWidgets(
    'shows queued items above the anchored composer and can steer, edit and delete',
    (tester) async {
      final env = await open(
        tester,
        items: const [
          {
            'id': 'q1',
            'text': 'Check dark mode spacing',
            'status': 'pending',
            'actions': {
              'steer': {'available': true},
              'update': {'available': true},
              'delete': {'available': true},
            },
          },
          {
            'id': 'q2',
            'text': 'Update release notes',
            'status': 'pending',
            'actions': {
              'steer': {'available': true},
              'update': {'available': true},
              'delete': {'available': true},
            },
          },
        ],
      );

      final dock = find.byKey(const ValueKey('queue-dock'));
      final composer = find.byType(ChatComposer);
      expect(dock, findsOneWidget);
      expect(find.text('Check dark mode spacing'), findsOneWidget);
      expect(find.text('Update release notes'), findsOneWidget);

      // Dock sits above the composer; composer bottom stays anchored.
      final composerBottomBefore = tester.getBottomLeft(composer).dy;
      expect(
        tester.getBottomLeft(dock).dy,
        lessThanOrEqualTo(tester.getTopLeft(composer).dy),
      );

      // Edit second item.
      await tester.tap(find.byKey(const ValueKey('queue-dock-edit-q2')));
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(AppTextField),
        matching: find.byType(TextFormField),
      );
      await tester.enterText(field, 'Updated release notes');
      await tapSheetAction(tester, 'input-confirm');
      await tester.pumpAndSettle();
      expect(env.client.dispatched.last.$1, 'queue-update');
      expect(env.client.dispatched.last.$2['queuedSubmissionId'], 'q2');
      expect(env.client.dispatched.last.$2['text'], 'Updated release notes');
      expect(find.text('Updated release notes'), findsOneWidget);

      // Steer first item (插队).
      await tester.tap(find.byKey(const ValueKey('queue-dock-steer-q1')));
      await tester.pumpAndSettle();
      expect(env.client.dispatched.last.$1, 'queue-steer');
      expect(env.client.dispatched.last.$2['queuedSubmissionId'], 'q1');
      expect(find.text('Check dark mode spacing'), findsNothing);
      expect(find.text('Updated release notes'), findsOneWidget);
      expect(tester.getBottomLeft(composer).dy, composerBottomBefore);

      // Delete remaining item (after confirmation) -> dock disappears automatically.
      await tester.tap(find.byKey(const ValueKey('queue-dock-delete-q2')));
      await tester.pumpAndSettle();
      expect(find.text('移除此条待发送内容？'), findsOneWidget);
      await tester.tap(find.text('移除').last);
      await tester.pumpAndSettle();
      expect(env.client.dispatched.last.$1, 'queue-delete');
      expect(env.client.dispatched.last.$2['queuedSubmissionId'], 'q2');
      expect(find.byKey(const ValueKey('queue-dock')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'previews the assigned task while editing and steering the full item',
    (tester) async {
      const assigned =
          'Project Agent notice:\nRelease notice\n\nA second paragraph.\n\n'
          'Worker role: "Reviewer"\nReview changes.\n\n'
          'Task from your Project Agent:\nRun the queue tests.';
      const manual = 'Project Agent notice:\nAn ordinary draft.';
      final env = await open(
        tester,
        items: const [
          {
            'id': 'assigned',
            'text': assigned,
            'status': 'pending',
            'actions': {
              'steer': {'available': true},
            },
          },
          {
            'id': 'notice-only',
            'text':
                'Project Agent notice:\nRelease status.\n\n'
                'Task from your Project Agent:\nCheck the mobile build.',
            'status': 'pending',
          },
          {'id': 'manual', 'text': manual, 'status': 'pending'},
        ],
      );
      final toggle = find.byKey(const ValueKey('queue-dock-toggle'));
      if (toggle.evaluate().isNotEmpty) {
        await tester.tap(toggle);
        await tester.pumpAndSettle();
      }
      expect(find.text('Run the queue tests.'), findsOneWidget);
      expect(find.text('Check the mobile build.'), findsOneWidget);
      expect(find.textContaining('Release notice'), findsNothing);
      expect(find.text(manual), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('queue-dock-edit-assigned')));
      await tester.pumpAndSettle();
      final editor = find.byType(AppTextField);
      expect(tester.widget<AppTextField>(editor).controller.text, assigned);
      await tapSheetAction(tester, 'input-confirm');
      await tester.pumpAndSettle();
      final (edit, editParameters) = env.client.dispatched.single;
      expect(edit, 'queue-update');
      expect(editParameters, {
        'queuedSubmissionId': 'assigned',
        'text': assigned,
      });

      await tester.tap(find.byKey(const ValueKey('queue-dock-steer-assigned')));
      await tester.pumpAndSettle();
      final (dispatch, dispatchParameters) = env.client.dispatched.last;
      expect(dispatch, 'queue-steer');
      expect(dispatchParameters, {'queuedSubmissionId': 'assigned'});
    },
  );

  for (final shrinksWhileEditing in [false, true]) {
    testWidgets(
      shrinksWhileEditing
          ? 'a narrowed route limit preserves the queue edit'
          : 'an old host limit preserves the queue edit',
      (tester) async {
        final env = await open(
          tester,
          messageTextLimitBytes: shrinksWhileEditing
              ? AgentKibRemoteContract.sessionMessageLimits['bytes']
              : null,
          items: const [
            {'id': 'q1', 'text': 'Queued item', 'status': 'pending'},
          ],
        );
        await tester.tap(find.byKey(const ValueKey('queue-dock-edit-q1')));
        await tester.pumpAndSettle();

        final field = find.byType(AppTextField);
        final draft = '文' * (shrinksWhileEditing ? 9000 : 5500);
        await tester.enterText(find.byType(TextFormField), draft);
        await tester.pumpAndSettle();
        if (shrinksWhileEditing) {
          expect(sheetActionEnabled(tester, 'input-confirm'), isTrue);
          env.client.state = LiveState.fromJson({
            ...env.client.state.json,
            'messageTextLimitBytes': 24 * 1024,
          });
          env.client.updates.add(
            ConversationUpdate(
              state: ConversationState(
                sessionId: 'session-test',
                seq: 1,
                cursor: 'route-limit',
                ready: true,
                live: env.client.state,
              ),
              event: const HostEvent(
                type: 'session-event',
                data: {
                  'sessionId': 'session-test',
                  'seq': 1,
                  'cursor': 'route-limit',
                  'type': 'state',
                  'payload': {'messageTextLimitBytes': 24 * 1024},
                },
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        expect(sheetActionEnabled(tester, 'input-confirm'), isFalse);
        await tapSheetAction(tester, 'input-confirm');
        await tester.pumpAndSettle();
        expect(tester.widget<AppTextField>(field).controller.text, draft);
        expect(env.client.dispatched, isEmpty);

        final revised = shrinksWhileEditing ? '文' * 6000 : 'Revised item';
        await tester.enterText(find.byType(TextFormField), revised);
        await tester.pumpAndSettle();
        expect(sheetActionEnabled(tester, 'input-confirm'), isTrue);
        await tapSheetAction(tester, 'input-confirm');
        await tester.pumpAndSettle();
        expect(field, findsNothing);
        final (action, parameters) = env.client.dispatched.single;
        expect(action, 'queue-update');
        expect(parameters, {'queuedSubmissionId': 'q1', 'text': revised});
      },
    );
  }

  testWidgets('supports move-up reorder when steer is not offered', (
    tester,
  ) async {
    final env = await open(
      tester,
      offersSteer: false,
      items: const [
        {'id': 'q1', 'text': 'First item', 'status': 'pending'},
        {'id': 'q2', 'text': 'Second item', 'status': 'pending'},
      ],
    );
    expect(find.byKey(const ValueKey('queue-dock-up-q2')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('queue-dock-up-q2')));
    await tester.pumpAndSettle();
    expect(env.client.dispatched.single.$1, 'queue-reorder');
    expect(env.client.dispatched.single.$2['queuedSubmissionIds'], [
      'q2',
      'q1',
    ]);
  });

  testWidgets('pauses a running queue beside its first item (U243)', (
    tester,
  ) async {
    final env = await open(
      tester,
      agent: 'claude-code',
      items: const [
        {'id': 'q1', 'text': 'First message', 'status': 'pending'},
        {'id': 'q2', 'text': 'Second message', 'status': 'pending'},
      ],
    );

    final dock = find.byKey(const ValueKey('queue-dock'));
    final editFirst = find.byKey(const ValueKey('queue-dock-edit-q1'));
    final editSecond = find.byKey(const ValueKey('queue-dock-edit-q2'));
    final pause = find.byKey(const ValueKey('queue-dock-pause'));
    final deleteFirst = find.byKey(const ValueKey('queue-dock-delete-q1'));
    final deleteSecond = find.byKey(const ValueKey('queue-dock-delete-q2'));
    expect(tester.getCenter(deleteFirst).dx, tester.getCenter(deleteSecond).dx);
    expect(tester.getCenter(pause).dy, tester.getCenter(editFirst).dy);
    expect(
      tester.getCenter(pause).dy,
      lessThan(tester.getCenter(editSecond).dy),
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('queue-dock-item-q1'))).dy,
      tester.getTopLeft(dock).dy + 4,
    );
    expect(find.text('暂停队列'), findsNothing);
    expect(find.textContaining('条待发'), findsNothing);
    expect(tester.widget<IconButton>(pause).tooltip, '暂停队列');

    await tester.tap(pause);
    await tester.pumpAndSettle();
    expect(env.client.dispatched.single.$1, 'queue-pause');
    expect(pause, findsNothing);
    expect(find.byKey(const ValueKey('queue-dock-resume')), findsOneWidget);
    expect(find.text('First message'), findsOneWidget);
    expect(find.text('Second message'), findsOneWidget);
  });

  for (final (description, hasVisibleItems, latency) in [
    ('visible queue, immediate response', true, Duration.zero),
    ('visible queue, 250 ms response', true, const Duration(milliseconds: 250)),
    ('empty queue', false, Duration.zero),
  ]) {
    testWidgets('coalesces 40 output revisions for $description', (
      tester,
    ) async {
      final env = await open(
        tester,
        agent: 'claude-code',
        items: [
          if (hasVisibleItems)
            {'id': 'q1', 'text': 'Pending changes', 'status': 'pending'},
        ],
      );
      final client = env.client;
      final readsBefore = client.queueReads;
      client.onQueue = () async {
        if (latency > Duration.zero) await Future<void>.delayed(latency);
        return client.queueSnapshot();
      };

      for (var revision = 6; revision < 46; revision++) {
        client.updateLive({
          'revision': revision,
          'executionMode': 'claude-managed',
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(client.queueReads - readsBefore, 0);

      await tester.pump(const Duration(milliseconds: 299));
      expect(client.queueReads - readsBefore, 0);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(latency);
      await tester.pumpAndSettle();
      expect(client.queueReads - readsBefore, hasVisibleItems ? 1 : 0);

      if (!hasVisibleItems) {
        expect(find.byKey(const ValueKey('queue-dock')), findsNothing);
        client.queueItems = [
          {'id': 'q1', 'text': 'New item', 'status': 'pending'},
        ];
        client.updateLive({'revision': 46, 'turnId': 'turn-2'});
        await tester.pumpAndSettle();
        expect(client.queueReads - readsBefore, 1);
      }
      final edit = find.byKey(const ValueKey('queue-dock-edit-q1'));
      expect(tester.widget<IconButton>(edit).onPressed, isNotNull);
    });
  }

  testWidgets('a completed turn with the same ID rechecks the queue', (
    tester,
  ) async {
    final env = await open(
      tester,
      agent: 'claude-code',
      items: const [
        {'id': 'q1', 'text': 'Pending changes', 'status': 'pending'},
      ],
    );
    final client = env.client;
    final readsBefore = client.queueReads;
    final turnId = client.state.turnId;
    final edit = find.byKey(const ValueKey('queue-dock-edit-q1'));

    client.updateLive({'revision': 6, 'executionMode': 'claude-managed'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    client.updateLive({'revision': 7, 'status': 'idle'});
    await tester.pump();
    expect(client.state.turnId, turnId);
    expect(tester.widget<IconButton>(edit).onPressed, isNull);
    await tester.pump(const Duration(milliseconds: 399));
    expect(client.queueReads, readsBefore);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();

    expect(client.queueReads, readsBefore + 1);
    expect(tester.widget<IconButton>(edit).onPressed, isNotNull);
  });

  testWidgets('coalesces invalidations and cancels a pending quiet reread', (
    tester,
  ) async {
    final env = await open(
      tester,
      items: const [
        {'id': 'q1', 'text': 'Pending changes', 'status': 'pending'},
      ],
    );
    final client = env.client;
    final readsBefore = client.queueReads;
    final firstRead = Completer<SessionQueue>();
    client.onQueue = () => client.queueReads == readsBefore + 1
        ? firstRead.future
        : Future.value(client.queueSnapshot());
    final edit = find.byKey(const ValueKey('queue-dock-edit-q1'));
    final dock = find.byKey(const ValueKey('queue-dock'));

    client.updateLive({'revision': 6, 'turnId': 'turn-2'});
    await tester.pumpAndSettle();
    expect(client.queueReads, readsBefore + 1);
    expect(tester.widget<IconButton>(edit).onPressed, isNull);
    expect(find.byKey(const ValueKey('queue-dock-refresh')), findsNothing);
    expect(find.byKey(const ValueKey('queue-dock-retry')), findsNothing);

    client.updateLive({'revision': 7});
    client.updateLive({'revision': 8});
    await tester.pumpAndSettle();
    expect(client.queueReads, readsBefore + 1);
    firstRead.complete(
      SessionQueue.fromJson({
        'data': [
          {'id': 'q1', 'text': 'First read result', 'status': 'pending'},
        ],
      }),
    );
    await tester.pumpAndSettle();
    expect(client.queueReads, readsBefore + 1);
    expect(find.text('First read result'), findsOneWidget);
    expect(tester.widget<IconButton>(edit).onPressed, isNull);

    await tester.pump(const Duration(milliseconds: 200));
    expect(client.queueReads, readsBefore + 1);

    final invalidatedRead = Completer<SessionQueue>();
    client.onQueue = () => client.queueReads == readsBefore + 2
        ? invalidatedRead.future
        : Future.value(client.queueSnapshot());
    client.updateLive({'revision': 9}, invalidatedDomains: ['queue']);
    await tester.pumpAndSettle();
    expect(client.queueReads, readsBefore + 2);
    client.updateLive({'revision': 10}, invalidatedDomains: ['receipts']);
    client.updateLive({
      'revision': 11,
      'schedule': {'revision': 3},
    });
    await tester.pumpAndSettle();
    expect(client.queueReads, readsBefore + 2);
    invalidatedRead.complete(SessionQueue.fromJson({'data': []}));
    await tester.pumpAndSettle();

    await tester.pump(const Duration(milliseconds: 400));
    expect(client.queueReads, readsBefore + 3);
    expect(dock, findsOneWidget);
    expect(tester.widget<IconButton>(edit).onPressed, isNotNull);
    expect(find.text('Pending changes'), findsOneWidget);
  });

  testWidgets('offers inline retry only after reading the queue fails', (
    tester,
  ) async {
    final env = await open(
      tester,
      items: const [
        {'id': 'q1', 'text': 'Pending changes', 'status': 'pending'},
      ],
    );
    final client = env.client;
    final readsBefore = client.queueReads;
    client.onQueue = () async => throw const ApiException('request_failed');
    client.updateLive({'revision': 6, 'turnId': 'turn-2'});
    await tester.pumpAndSettle();
    client.updateLive({'revision': 7});
    await tester.pumpAndSettle();
    expect(client.queueReads, readsBefore + 1);

    final retry = find.byKey(const ValueKey('queue-dock-retry'));
    final edit = find.byKey(const ValueKey('queue-dock-edit-q1'));
    expect(tester.widget<IconButton>(retry).tooltip, '重试');
    expect(tester.getCenter(retry).dy, tester.getCenter(edit).dy);
    expect(tester.widget<IconButton>(edit).onPressed, isNull);
    expect(find.text('重试'), findsNothing);
    client.onQueue = null;
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(client.queueReads, readsBefore + 2);
    expect(retry, findsNothing);
    expect(tester.widget<IconButton>(edit).onPressed, isNotNull);
  });

  for (final failure in [
    const ApiException('auth_required', statusCode: 401),
    const ApiException('forbidden', statusCode: 403),
    const ApiException('queue_too_large', statusCode: 409),
  ]) {
    testWidgets('does not show inline retry for ${failure.code}', (
      tester,
    ) async {
      final env = await open(
        tester,
        items: const [
          {'id': 'q1', 'text': 'Pending changes', 'status': 'pending'},
        ],
      );
      final readsBefore = env.client.queueReads;
      env.client.onQueue = () async => throw failure;
      env.client.updateLive({'revision': 6, 'turnId': 'turn-2'});
      await tester.pumpAndSettle();
      expect(env.client.queueReads, readsBefore + 1);
      expect(find.text('Pending changes'), findsOneWidget);
      expect(find.byKey(const ValueKey('queue-dock-retry')), findsNothing);
    });
  }

  testWidgets('retry takes the same slot as a permitted schedule resume', (
    tester,
  ) async {
    final env = await open(
      tester,
      agent: 'claude-code',
      paused: true,
      idle: true,
      items: const [
        {'id': 'q1', 'text': 'Pending changes', 'status': 'pending'},
      ],
    );
    final resume = find.byKey(const ValueKey('queue-dock-resume'));
    final retry = find.byKey(const ValueKey('queue-dock-retry'));
    final pause = find.byKey(const ValueKey('queue-dock-pause'));
    final originalPosition = tester.getCenter(resume);
    env.client.onQueue = () async => throw const ApiException('request_failed');
    env.client.updateLive({
      'revision': 6,
      'executionMode': 'claude-managed',
      'schedule': {'paused': true, 'reason': 'manual-pause', 'revision': 3},
    });
    await tester.pumpAndSettle();

    expect(retry, findsOneWidget);
    expect(tester.getCenter(retry), originalPosition);
    expect(resume, findsNothing);
    expect(pause, findsNothing);
    expect(find.byKey(const ValueKey('slot-b-queue-resume')), findsNothing);
    env.client.onQueue = null;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(tester.widget<IconButton>(resume).tooltip, '恢复队列');
    expect(tester.getCenter(resume), originalPosition);
  });

  testWidgets('an automatic continuation does not hide queue pause', (
    tester,
  ) async {
    final env = await open(
      tester,
      agent: 'claude-code',
      items: const [
        {'id': 'q1', 'text': 'Waiting message', 'status': 'pending'},
      ],
    );
    final readsBefore = env.client.queueReads;
    env.client.updateLive({
      'revision': 6,
      'executionMode': 'claude-managed',
      'schedule': {'paused': true, 'reason': 'usage-limit', 'revision': 3},
      'usageLimit': {
        'continueAt': DateTime.now()
            .add(const Duration(hours: 1))
            .millisecondsSinceEpoch,
      },
    });
    await tester.pumpAndSettle();
    expect(env.client.queueReads, readsBefore + 1);

    final pause = find.byKey(const ValueKey('queue-dock-pause'));
    expect(tester.widget<IconButton>(pause).onPressed, isNotNull);
    expect(find.byKey(const ValueKey('queue-dock-resume')), findsNothing);
    await tester.tap(pause);
    await tester.pumpAndSettle();
    expect(env.client.dispatched.single.$1, 'queue-pause');
  });

  testWidgets('keeps start reachable on an idle queue without a title', (
    tester,
  ) async {
    final env = await open(
      tester,
      idle: true,
      offersStart: true,
      items: const [
        {'id': 'q1', 'text': 'Waiting message', 'status': 'pending'},
      ],
    );

    final start = find.byKey(const ValueKey('queue-dock-start'));
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(env.client.dispatched.single.$1, 'queue-start');
  });

  testWidgets('a long queue stays scrollable above the keyboard', (
    tester,
  ) async {
    await open(
      tester,
      items: [
        for (var i = 1; i <= 16; i++)
          {'id': 'q$i', 'text': 'Queue item $i', 'status': 'pending'},
      ],
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 560);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();

    final dock = find.byKey(const ValueKey('queue-dock'));
    final composer = find.byType(ChatComposer);
    final lastItem = find.text('Queue item 16');
    expect(tester.getTopLeft(dock).dy, greaterThan(0));
    expect(
      tester.getBottomLeft(dock).dy,
      lessThanOrEqualTo(tester.getTopLeft(composer).dy),
    );
    expect(lastItem.hitTestable(), findsNothing);
    await tester.ensureVisible(lastItem);
    await tester.pumpAndSettle();
    expect(lastItem.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'shows paused state with resume control and dims unavailable controls (U16)',
    (tester) async {
      final env = await open(
        tester,
        agent: 'claude-code',
        paused: true,
        items: const [
          {'id': 'q1', 'text': 'Waiting message', 'status': 'pending'},
        ],
      );
      expect(find.text('队列已暂停'), findsNothing);
      expect(find.text('恢复'), findsNothing);
      final resume = find.byKey(const ValueKey('queue-dock-resume'));
      final edit = find.byKey(const ValueKey('queue-dock-edit-q1'));
      expect(tester.widget<IconButton>(resume).tooltip, '恢复队列');
      expect(tester.getCenter(resume).dy, tester.getCenter(edit).dy);
      final actionPosition = tester.getCenter(resume);
      await tester.tap(resume);
      await tester.pumpAndSettle();
      expect(env.client.dispatched.single.$1, 'queue-resume');
      expect(find.text('Waiting message'), findsOneWidget);
      final pause = find.byKey(const ValueKey('queue-dock-pause'));
      expect(tester.widget<IconButton>(pause).onPressed, isNotNull);
      expect(tester.widget<IconButton>(pause).tooltip, '暂停队列');
      expect(tester.getCenter(pause), actionPosition);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('queue-dock-item-q1')),
          matching: pause,
        ),
        findsNothing,
      );
      expect(find.text('暂停队列'), findsNothing);

      // Offline dims actions silently without showing error prose (U16).
      env.client.updates.add(
        ConversationUpdate(
          state: ConversationState(
            sessionId: 'session-test',
            live: env.client.state,
          ),
          event: const HostEvent(type: 'disconnected'),
          connected: false,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('queue-dock-delete-q1')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('queue-dock-edit-q1')),
            )
            .onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
