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
  bool allowQueueMutations = true;
  final dispatched = <(String, Map<String, Object?>)>[];

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'queueActions': [
      'list',
      if (offersSteer) 'steer',
      'reorder',
      'update',
      'delete',
      'pause',
      'resume',
    ],
    'features': {
      'queue-list': {'available': true},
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
  }) async => SessionQueue.fromJson({
    'sessionId': sessionId,
    'paused': paused,
    'data': queueItems,
  });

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
    bool allowQueueMutations = true,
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
            ..allowQueueMutations = allowQueueMutations,
    );
    await host.connect('https://synthetic.example.test', name: 'MacBook Pro');
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((_) => host)],
        child: MaterialApp(
          locale: const Locale('zh'),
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

  testWidgets('hides queue dock when empty and not paused, and removes menu entry', (
    tester,
  ) async {
    await open(tester, items: const [], paused: false);
    expect(find.byKey(const ValueKey('queue-dock')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('conversation-controls')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-queue')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'collapses above composer without pushing it, expands to steer, edit and delete items',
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
      expect(find.text('排队中 · 2'), findsOneWidget);
      expect(find.text('Check dark mode spacing'), findsNothing);

      // Dock sits above the composer; composer bottom stays anchored.
      final composerBottomBefore = tester.getBottomLeft(composer).dy;
      expect(
        tester.getBottomLeft(dock).dy,
        lessThanOrEqualTo(tester.getTopLeft(composer).dy),
      );

      // Expand the dock: composer bottom does not move.
      await tester.tap(find.byKey(const ValueKey('queue-dock-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('Check dark mode spacing'), findsOneWidget);
      expect(find.text('Update release notes'), findsOneWidget);
      expect(tester.getBottomLeft(composer).dy, composerBottomBefore);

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
      expect(find.text('排队中 · 1'), findsOneWidget);

      // Delete remaining item -> dock disappears automatically.
      await tester.tap(find.byKey(const ValueKey('queue-dock-delete-q2')));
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
        await tester.tap(find.byKey(const ValueKey('queue-dock-toggle')));
        await tester.pumpAndSettle();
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
    await tester.tap(find.byKey(const ValueKey('queue-dock-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queue-dock-up-q2')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('queue-dock-up-q2')));
    await tester.pumpAndSettle();
    expect(env.client.dispatched.single.$1, 'queue-reorder');
    expect(env.client.dispatched.single.$2['queuedSubmissionIds'], [
      'q2',
      'q1',
    ]);
  });

  testWidgets('shows paused state with resume control and dims unavailable controls (U16)', (
    tester,
  ) async {
    final env = await open(
      tester,
      agent: 'claude-code',
      paused: true,
      items: const [
        {'id': 'q1', 'text': 'Waiting message', 'status': 'pending'},
      ],
    );
    expect(find.text('队列已暂停 · 1'), findsOneWidget);
    final resume = find.byKey(const ValueKey('queue-dock-resume'));
    expect(resume, findsOneWidget);
    await tester.tap(resume);
    await tester.pumpAndSettle();
    expect(env.client.dispatched.single.$1, 'queue-resume');
    expect(find.text('排队中 · 1'), findsOneWidget);

    // Offline dims actions silently without showing error prose (U16).
    await tester.tap(find.byKey(const ValueKey('queue-dock-toggle')));
    await tester.pumpAndSettle();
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
          .widget<IconButton>(find.byKey(const ValueKey('queue-dock-delete-q1')))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('queue-dock-edit-q1')))
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });
}
