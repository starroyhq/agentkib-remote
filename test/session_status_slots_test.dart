import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_controls.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_status.dart';
import 'package:agentkib_remote/conversations/session_status_slot.dart';
import 'package:agentkib_remote/conversations/usage_limit_notice.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/chrome.dart';
import 'package:agentkib_remote/ui/form_fields.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _SlotTestClient extends FakeHostClient {
  _SlotTestClient(super.connection) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'experimentalEnabled': true,
      'device': {
        ...approvedAccess().device!.json,
        'accessMode': 'full',
        'send': true,
        'approve': true,
        'manage': true,
        'advancedControl': true,
        'settings': true,
      },
    });
    state = LiveState.fromJson({
      ...idleLive(12).json,
      'executionMode': 'claude-managed',
      'sendEnabled': true,
    });
    page = ConversationEventPage.fromJson({
      'events': [
        {
          'id': 'u1',
          'kind': 'user-message',
          'turn_id': 'turn-1',
          'content': 'Check the deployment queue',
        },
        {
          'id': 'a1',
          'kind': 'agent-message',
          'turn_id': 'turn-1',
          'content': 'Ready to continue.',
        },
      ],
    });
  }

  SessionCapabilities? capsOverride;
  Future<SessionCapabilities> Function(String sessionId)? onCapabilities;
  ConversationCatalog? catalogOverride;
  List<Map<String, Object?>> queueItems = const [];
  bool queuePaused = false;
  Future<SessionQueue> Function()? onQueue;
  int queueReads = 0;
  Future<ControlResult> Function()? onReconcile;
  Future<List<PendingControl>> Function()? onReconcilePending;
  Future<ProjectAgentStatus> Function(String sessionId, String operation)?
  onManageProjectAgent;
  final List<(String action, int expectedRevision, Map<String, Object?> params)>
  dispatched = [];
  int reconcileCalls = 0;
  final endWriterRevisions = <int?>[];
  final List<String> projectAgentOps = [];

  @override
  Future<List<PendingControl>> reconcilePending() async {
    if (onReconcilePending != null) return onReconcilePending!();
    return super.reconcilePending();
  }

  @override
  Future<ConversationCatalog> catalog() async =>
      catalogOverride ?? super.catalog();

  @override
  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionSettings.fromJson({
    'sessionId': sessionId,
    'revision': state.revision,
    'available': true,
    'current': {'modelId': 'claude-sonnet', 'effort': 'medium'},
    'options': {
      'models': [
        {'id': 'claude-sonnet', 'name': 'Claude Sonnet'},
      ],
      'policies': <Object?>[],
      'permissionModes': <Object?>[],
    },
  });

  @override
  Future<ConversationReadState> readState(String sessionId) async =>
      ConversationReadState.fromJson({
        'sessionId': sessionId,
        'status': 'read',
        'version': 'v1',
        'canAcknowledge': true,
      });

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async {
    if (onCapabilities != null) return onCapabilities!(sessionId);
    return capsOverride ??
        SessionCapabilities.fromJson({
          'sessionId': sessionId,
          'executionMode': state.executionMode ?? 'claude-managed',
          'status': state.status,
          'queueActions': ['list', 'pause', 'resume', 'delete', 'update'],
          'features': {
            'queue-list': {'available': true},
            'queue-pause': {'available': true},
            'queue-resume': {'available': true},
            'queue-delete': {'available': true},
            'queue-update': {'available': true},
            'reconcile': {'available': true},
          },
        });
  }

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async {
    queueReads++;
    return onQueue?.call() ??
        SessionQueue.fromJson({
          'sessionId': sessionId,
          'paused': queuePaused,
          'data': queueItems,
        });
  }

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    dispatched.add((
      action,
      context.expectedRevision,
      Map<String, Object?>.of(parameters),
    ));
    if (action == 'queue-resume') {
      queuePaused = false;
      state = state.merge({'schedule': null, 'revision': state.revision + 1});
    }
    return ControlResult.fromJson({
      'accepted': true,
      'requestId': 'req-${dispatched.length}',
      'live': state.json,
    });
  }

  @override
  Future<ControlResult> managedAction(
    String action, {
    String agent = 'codex',
    String? sessionId,
    String? workspaceId,
    String? policyId,
    String? model,
    String? effort,
    String? permissionMode,
    String? agentPreset,
    String? name,
    String? prompt,
    int? expectedRevision,
    bool endOwnedProcess = false,
  }) async {
    if (action == 'reconcile') {
      reconcileCalls++;
      if (endOwnedProcess) endWriterRevisions.add(expectedRevision);
      if (onReconcile != null) return onReconcile!();
      state = state.merge({'schedule': null, 'revision': state.revision + 1});
      return ControlResult.fromJson({
        'accepted': true,
        'reconciled': true,
        'live': state.json,
      });
    }
    return super.managedAction(
      action,
      agent: agent,
      sessionId: sessionId,
      workspaceId: workspaceId,
      policyId: policyId,
      model: model,
      effort: effort,
      permissionMode: permissionMode,
      agentPreset: agentPreset,
      name: name,
      prompt: prompt,
      expectedRevision: expectedRevision,
      endOwnedProcess: endOwnedProcess,
    );
  }

  @override
  Future<ProjectAgentStatus> manageProjectAgent(
    String sessionId,
    String operation, {
    Map<String, Object?>? scope,
    String? worker,
    WorkerRoleInput? role,
    bool clearRole = false,
  }) async {
    projectAgentOps.add(operation);
    if (onManageProjectAgent != null) {
      return onManageProjectAgent!(sessionId, operation);
    }
    return ProjectAgentStatus.fromJson({'capable': true});
  }
}

void main() {
  Future<({HostRepository host, _SlotTestClient client})> openSession(
    WidgetTester tester, {
    String agent = 'claude-code',
    LiveState? live,
    SessionCapabilities? capabilities,
    List<Map<String, Object?>> queueItems = const [],
    bool queuePaused = false,
    Future<SessionQueue> Function()? onQueue,
    Map<String, Object?>? orchestration,
    Map<String, Object?>? deviceOverrides,
    List<PendingControl> pending = const [],
    Locale locale = const Locale('zh'),
    Brightness brightness = Brightness.light,
    Size size = const Size(393, 852),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final session = SessionSummary.fromJson({
      ...testSession().json,
      'agent': agent,
      'orchestration': ?orchestration,
    });

    late _SlotTestClient client;
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        client = _SlotTestClient(connection)
          ..queueItems = queueItems
          ..queuePaused = queuePaused
          ..onQueue = onQueue
          ..pending = pending
          ..catalogOverride = ConversationCatalog.fromJson({
            'sessions': [session.json],
          });
        if (live != null) client.state = live;
        if (capabilities != null) client.capsOverride = capabilities;
        if (deviceOverrides != null) {
          final currentIdentity = client.identity!;
          client.identity = Access.fromJson({
            ...currentIdentity.json,
            'device': {
              ...currentIdentity.device!.json,
              ...deviceOverrides,
            },
          });
        }
        return client;
      },
    );
    await host.connect('https://synthetic.example.test', name: 'MacBook Pro');
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((_) => host)],
        child: MaterialApp(
          locale: locale,
          theme: buildAppTheme(brightness),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: ConversationScreen(session: session),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
    return (host: host, client: client);
  }

  group('D20 writer restart', () {
    final locked = LiveState.fromJson({
      ...idleLive(12).json,
      'executionMode': 'claude-managed',
      'status': 'outcome-unknown',
      'sendEnabled': false,
    });
    SessionCapabilities capabilities([Map<String, Object?> extra = const {}]) =>
        SessionCapabilities.fromJson({
          'sessionId': 'session-test',
          'executionMode': 'claude-managed',
          'status': 'outcome-unknown',
          'features': {
            'writer-cleanup-restart': {'available': true},
            ...extra,
          },
        });
    final lock = find.byKey(const ValueKey('composer-writer-lock'));
    final draftChip = find.byKey(const ValueKey('writer-lock-draft'));
    final editor = find.descendant(
      of: find.byType(ChatComposer),
      matching: find.byType(TextField),
    );

    testWidgets(
      'replaces the editor, shows the draft, and restores it on unlock',
      (tester) async {
        final fixture = await openSession(tester, capabilities: capabilities());
        await tester.enterText(editor, '保留这份草稿');
        fixture.client.state = locked;
        fixture.client.ready();
        await tester.pumpAndSettle();

        expect(lock, findsOneWidget);
        expect(find.byType(ChatComposer), findsNothing);
        expect(
          find.byKey(const ValueKey('session-status-slot-b')),
          findsNothing,
        );
        expect(find.text('写入锁定 · 需重启电脑'), findsOneWidget);
        expect(find.text('保留这份草稿'), findsNothing);
        await tester.tap(draftChip);
        await tester.pumpAndSettle();
        expect(find.text('保留这份草稿'), findsOneWidget);
        expect(find.text('复制'), findsOneWidget);
        Navigator.of(tester.element(find.text('保留这份草稿'))).pop();
        await tester.pumpAndSettle();

        fixture.client.state = idleLive(
          13,
        ).merge({'executionMode': 'claude-managed'});
        fixture.client.ready();
        await tester.pumpAndSettle();
        expect(lock, findsNothing);
        expect(tester.widget<TextField>(editor).controller!.text, '保留这份草稿');
        expect(fixture.client.sends, 0);
      },
    );

    testWidgets('no send permission puts View only below the restart header', (
      tester,
    ) async {
      final fixture = await openSession(
        tester,
        live: locked,
        capabilities: capabilities({
          'recovery-fork': {'available': true},
          'fork': {'available': true},
        }),
        deviceOverrides: {'send': false, 'organize': true},
      );
      expect(lock, findsOneWidget);
      expect(find.byType(ChatComposer), findsNothing);
      expect(find.text('仅可查看'), findsOneWidget);
      expect(find.byType(AppPageHeader), findsOneWidget);
      expect(
        find.descendant(of: find.byType(AppPageHeader), matching: find.text('需重启电脑')),
        findsOneWidget,
      );
      expect(find.text('写入锁定 · 需重启电脑'), findsNothing);
      expect(find.byKey(const ValueKey('conversation-status')), findsNothing);
      expect(find.byKey(const ValueKey('writer-lock-fork')), findsNothing);
      expect(fixture.client.dispatched, isEmpty);
    });

    testWidgets('restart offers a fork and never offers to end the process', (
      tester,
    ) async {
      final fixture = await openSession(
        tester,
        live: locked,
        capabilities: capabilities({
          'end-process': {'available': true},
          'recovery-fork': {'available': true},
          'fork': {'available': true},
        }),
        deviceOverrides: {'organize': true},
      );
      final end = find.byKey(const ValueKey('writer-lock-end-process'));
      final fork = find.byKey(const ValueKey('writer-lock-fork'));
      expect(end, findsNothing);
      expect(find.byKey(const ValueKey('slot-b-end-process')), findsNothing);
      expect(fork, findsOneWidget);
      expect(find.text('重试'), findsNothing);
      expect(fixture.client.endWriterRevisions, isEmpty);

      fixture.client.identity = Access.fromJson({
        ...fixture.client.identity!.json,
        'device': {...fixture.client.identity!.device!.json, 'manage': false},
      });
      fixture.host.synchronizeAccess();
      fixture.client.ready();
      await tester.pumpAndSettle();
      expect(lock, findsOneWidget);
      expect(end, findsNothing);
      expect(fork, findsNothing);
    });

    testWidgets(
      'an older host and contradictory lease never request a restart',
      (tester) async {
        final fixture = await openSession(tester, live: locked);
        expect(lock, findsNothing);
        expect(find.byType(ChatComposer), findsOneWidget);

        fixture.client.capsOverride = capabilities();
        fixture.client.state = locked.merge({
          'state': {
            'lease': {'reason': 'takeover-unconfirmed'},
          },
        });
        final controller = tester
            .widget<ConversationStatusStrip>(
              find.byType(ConversationStatusStrip),
            )
            .controller;
        await controller.refreshCapabilities();
        fixture.client.ready();
        await tester.pumpAndSettle();
        expect(lock, findsNothing);
        expect(find.byType(ChatComposer), findsOneWidget);
      },
    );
  });

  group('M670 owned writer recovery', () {
    final fenced = idleLive(12).merge({
      'executionMode': 'claude-managed',
      'status': 'outcome-unknown',
      'sendEnabled': false,
      'state': {
        'lease': {'reason': 'writer-unconfirmed'},
      },
    });

    SessionCapabilities capabilities({bool available = true}) =>
        SessionCapabilities.fromJson({
          'sessionId': 'session-test',
          'executionMode': 'claude-managed',
          'features': {
            'end-process': {'available': available},
          },
        });

    final end = find.byKey(const ValueKey('slot-b-end-process'));

    testWidgets('manage without send can end the writer once at its revision', (
      tester,
    ) async {
      final env = await openSession(
        tester,
        live: fenced,
        capabilities: capabilities(),
        deviceOverrides: {'send': false},
      );
      final result = Completer<ControlResult>();
      env.client.onReconcile = () => result.future;
      expect(find.byKey(const ValueKey('composer-writer-lock')), findsNothing);
      expect(end, findsOneWidget);
      expect(find.text('后台进程'), findsOneWidget);
      expect(find.byKey(const ValueKey('slot-b-fork-continue')), findsNothing);

      await tester.tap(end);
      await tester.pump();
      expect(env.client.endWriterRevisions, [12]);
      await tester.tap(end);
      await tester.pump();
      expect(env.client.endWriterRevisions, [12]);

      env.client.state = idleLive(
        13,
      ).merge({'executionMode': 'claude-managed'});
      result.complete(
        ControlResult.fromJson({
          'accepted': true,
          'reconciled': true,
          'live': env.client.state.json,
        }),
      );
      await tester.pumpAndSettle();
      expect(end, findsNothing);
      expect(env.client.endWriterRevisions, [12]);
    });

    for (final (label, manage, available, live) in [
      ('no manage grant', false, true, fenced),
      ('capability unavailable', true, false, fenced),
      ('writer no longer fenced', true, true, idleLive(13)),
      (
        'writer already reconciling',
        true,
        true,
        fenced.merge({
          'reconciliation': {'phase': 'reconciling'},
        }),
      ),
    ]) {
      testWidgets('no end process action when $label', (tester) async {
        final env = await openSession(
          tester,
          live: live,
          capabilities: capabilities(available: available),
          deviceOverrides: {'manage': manage},
        );
        expect(end, findsNothing);
        expect(env.client.endWriterRevisions, isEmpty);
      });
    }

    testWidgets('a pending reconcile receipt prevents another end request', (
      tester,
    ) async {
      final env = await openSession(
        tester,
        live: fenced,
        capabilities: capabilities(),
        pending: const [
          PendingControl(
            requestId: 'pending-end',
            kind: 'reconcile',
            sessionId: 'session-test',
          ),
        ],
      );
      expect(end, findsNothing);
      expect(env.client.endWriterRevisions, isEmpty);
    });
  });

  group('Slot B — reconcile & #514 schedule states', () {
    testWidgets(
      'U140: reconciles a queue control in the background without taking Slot B',
      (tester) async {
        final env = await openSession(
          tester,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': true,
            'schedule': {
              'paused': true,
              'reason': 'previous-turn-unconfirmed',
              'revision': 5,
              'requiresReconcile': true,
            },
          }),
          pending: const [
            PendingControl(
              requestId: 'req-pending-1',
              kind: 'queue-resume',
              sessionId: 'session-test',
            ),
          ],
        );

        final slotB = find.byKey(const ValueKey('session-status-slot-b'));
        expect(slotB, findsNothing);
        expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
        expect(find.byKey(const ValueKey('slot-b-reconcile')), findsNothing);
        expect(find.text('结果未确认'), findsNothing);
        expect(find.text('核对'), findsNothing);
        expect(find.text('重试核对'), findsNothing);
        expect(find.text('核对失败'), findsNothing);

        // Composer remains usable when idle/sendEnabled (does not lock typing).
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.enabled, isTrue);

        // Hold the reconnection's automatic receipt lookup across the old
        // display delay to verify it cannot open a passive composer slot.
        final pendingFlight = Completer<List<PendingControl>>();
        final lookupStarted = Completer<void>();
        env.client.onReconcilePending = () {
          if (!lookupStarted.isCompleted) lookupStarted.complete();
          return pendingFlight.future;
        };

        env.client.updates.add(
          ConversationUpdate(
            state: ConversationState(
              sessionId: 'session-test',
              live: env.client.state,
              ready: false,
            ),
            connected: false,
            event: const HostEvent(type: 'disconnected'),
          ),
        );
        await tester.pump();
        env.client.ready();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        expect(lookupStarted.isCompleted, isTrue);
        expect(slotB, findsNothing);
        expect(find.byKey(const ValueKey('status-slot-spinner')), findsNothing);
        expect(find.text('核对中'), findsNothing);

        pendingFlight.complete(env.client.pending);
        await tester.pumpAndSettle();

        expect(slotB, findsNothing);
        expect(find.text('结果未确认'), findsNothing);
        expect(find.text('核对'), findsNothing);
        expect(find.text('核对失败'), findsNothing);
        expect(env.client.dispatched, isEmpty);
        await tester.enterText(find.byType(TextField), 'Independent message');
        await tester.pump();
        expect(
          tester
              .widget<ComposerCircleButton>(
                find.byKey(const ValueKey('composer-send')),
              )
              .onPressed,
          isNotNull,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'resumes beside the first pending item with live.revision and keeps manual send unlocked',
      (tester) async {
        final env = await openSession(
          tester,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': true,
            'schedule': {
              'paused': true,
              'reason': 'manual-pause',
              'revision': 4,
            },
          }),
          queuePaused: true,
          queueItems: const [
            {'id': 'q1', 'text': 'Follow-up A', 'status': 'pending'},
            {'id': 'q2', 'text': 'Follow-up B', 'status': 'pending'},
          ],
        );

        expect(
          find.byKey(const ValueKey('session-status-slot-b')),
          findsNothing,
        );
        expect(find.text('排队已暂停'), findsNothing);
        expect(find.text('2 条待发'), findsNothing);
        expect(find.text('恢复'), findsNothing);
        final resume = find.byKey(const ValueKey('queue-dock-resume'));
        final edit = find.byKey(const ValueKey('queue-dock-edit-q1'));
        expect(tester.widget<IconButton>(resume).tooltip, '恢复队列');
        expect(tester.getCenter(resume).dy, tester.getCenter(edit).dy);

        // Composer remains unlocked for manual send.
        await tester.enterText(find.byType(TextField), 'Send right now');
        await tester.pump();
        expect(
          tester
              .widget<ComposerCircleButton>(
                find.byKey(const ValueKey('composer-send')),
              )
              .onPressed,
          isNotNull,
        );

        // Tapping 恢复 dispatches queue-resume with live.revision (12), NOT schedule.revision (4).
        await tester.tap(resume);
        await tester.pumpAndSettle();
        expect(env.client.dispatched.single.$1, 'queue-resume');
        expect(env.client.dispatched.single.$2, 12);
        expect(
          find.byKey(const ValueKey('session-status-slot-b')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    for (final reason in ['manual-pause', 'previous-turn-unconfirmed']) {
      testWidgets('a scheduled quota continuation leaves $reason resumable', (
        tester,
      ) async {
        final continueAt = DateTime.now()
            .add(const Duration(hours: 2))
            .millisecondsSinceEpoch;
        final env = await openSession(
          tester,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': true,
            'usageLimit': {
              'agent': 'claude-code',
              'kind': 'five-hour',
              'resetsAt': continueAt,
              'continueAt': continueAt,
            },
            'schedule': {'paused': true, 'reason': reason, 'revision': 3},
          }),
          queuePaused: true,
          queueItems: const [
            {'id': 'q1', 'text': 'Follow-up A', 'status': 'pending'},
          ],
        );

        final resume = find.byKey(const ValueKey('queue-dock-resume'));
        expect(find.text('排队已暂停'), findsNothing);
        expect(tester.widget<IconButton>(resume).onPressed, isNotNull);

        await tester.tap(resume);
        await tester.pumpAndSettle();
        expect(env.client.dispatched.single.$1, 'queue-resume');
      });
    }

    testWidgets('hides an ordinary pause once the queue confirms it is empty', (
      tester,
    ) async {
      await openSession(
        tester,
        live: LiveState.fromJson({
          ...idleLive(12).json,
          'executionMode': 'claude-managed',
          'sendEnabled': true,
          'schedule': {'paused': true, 'reason': 'manual-pause', 'revision': 3},
        }),
        capabilities: SessionCapabilities.fromJson({
          'sessionId': 'session-test',
          'executionMode': 'claude-managed',
          'status': 'idle',
          'queueActions': ['list', 'resume'],
          'features': {
            'queue-list': {'available': true},
            'queue-resume': {'available': false},
          },
        }),
      );

      expect(find.text('排队已暂停'), findsNothing);
      expect(find.byKey(const ValueKey('slot-b-queue-resume')), findsNothing);
    });

    LiveState pausedQueue(String reason, {bool? requiresReconcile}) =>
        idleLive(12).merge({
          'executionMode': 'claude-managed',
          'schedule': {
            'paused': true,
            'revision': 3,
            'reason': reason,
            'requiresReconcile': ?requiresReconcile,
          },
        });

    for (final reason in [
      'scheduled-input-unconfirmed',
      'scheduled-dispatch-unconfirmed',
    ]) {
      testWidgets(
        'offers resume for $reason once the host stops requiring reconciliation',
        (tester) async {
          final env = await openSession(
            tester,
            live: pausedQueue(reason, requiresReconcile: true),
            queueItems: const [
              {'id': 'q1', 'text': 'Follow-up', 'status': 'pending'},
            ],
          );
          final resume = find.byKey(const ValueKey('queue-dock-resume'));
          expect(find.text('排队已暂停'), findsNothing);
          expect(resume, findsNothing);

          env.client.state = pausedQueue(reason).merge({'revision': 13});
          expect(
            env.client.state.schedule!.json.containsKey('requiresReconcile'),
            isFalse,
          );
          env.client.ready();
          await tester.pumpAndSettle();
          expect(find.text('排队已暂停'), findsNothing);
          expect(tester.widget<IconButton>(resume).onPressed, isNotNull);

          await tester.tap(resume);
          await tester.pumpAndSettle();
          expect(env.client.dispatched.single.$1, 'queue-resume');
          expect(env.client.dispatched.single.$2, 13);
          expect(find.text('排队已暂停'), findsNothing);
        },
      );
    }

    testWidgets('a device without advanced control has no pause slot', (
      tester,
    ) async {
      final env = await openSession(
        tester,
        live: pausedQueue('user-paused'),
        deviceOverrides: {'advancedControl': false},
      );
      expect(env.client.queueReads, 0);
      expect(find.text('排队已暂停'), findsNothing);
      expect(find.byKey(const ValueKey('slot-b-queue-resume')), findsNothing);
      expect(find.byKey(const ValueKey('queue-dock-resume')), findsNothing);
    });

    testWidgets(
      'a failed queue read keeps the pause and the permitted resume',
      (tester) async {
        final env = await openSession(
          tester,
          live: pausedQueue('user-paused'),
          onQueue: () async => throw const ApiException('request_failed'),
        );
        expect(env.client.queueReads, greaterThan(0));
        expect(find.text('排队已暂停'), findsOneWidget);
        expect(find.text('0 条待发'), findsNothing);
        final resume = find.byKey(const ValueKey('slot-b-queue-resume'));
        expect(tester.widget<InkWell>(resume).onTap, isNotNull);
        await tester.tap(resume);
        await tester.pumpAndSettle();
        expect(env.client.dispatched.single.$1, 'queue-resume');
        expect(find.text('排队已暂停'), findsNothing);
      },
    );

    testWidgets(
      'keeps the pause until the in-flight list confirms an empty queue',
      (tester) async {
        final response = Completer<SessionQueue>();
        final env = await openSession(
          tester,
          live: pausedQueue('user-paused'),
          onQueue: () => response.future,
        );
        expect(env.client.queueReads, greaterThan(0));
        expect(find.text('排队已暂停'), findsOneWidget);
        response.complete(
          SessionQueue.fromJson({'sessionId': 'session-test', 'data': []}),
        );
        await tester.pumpAndSettle();
        expect(find.text('排队已暂停'), findsNothing);
      },
    );

    testWidgets('an incomplete empty list cannot dismiss a pause', (
      tester,
    ) async {
      await openSession(
        tester,
        live: pausedQueue('user-paused'),
        onQueue: () async => SessionQueue.fromJson({
          'sessionId': 'session-test',
          'data': [],
          'complete': false,
        }),
      );
      expect(find.text('排队已暂停'), findsOneWidget);
    });

    testWidgets(
      'a pause awaiting reconciliation stays out of the composer during quota wait',
      (tester) async {
        await openSession(
          tester,
          live: pausedQueue('usage-limit', requiresReconcile: true).merge({
            'usageLimit': {
              'agent': 'claude-code',
              'kind': 'five-hour',
              'continueAt': DateTime(2027).millisecondsSinceEpoch,
            },
          }),
        );
        expect(find.text('排队已暂停'), findsNothing);
        expect(find.byKey(const ValueKey('slot-b-queue-resume')), findsNothing);
      },
    );

    for (final locale in const [
      Locale('zh'),
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      Locale('ja'),
      Locale('en'),
    ]) {
      final strings = lookupAppLocalizations(locale);
      final inTwoHours = DateTime.now()
          .add(const Duration(hours: 2))
          .millisecondsSinceEpoch;
      for (final (name, limit, armed) in <(String, Map<String, Object?>, bool)>[
        ('scheduled', {'resetsAt': inTwoHours, 'continueAt': inTwoHours}, true),
        ('global setting off', {'resetsAt': inTwoHours, 'manual': 'off'}, false),
        (
          'balance used up',
          {'kind': 'credits', 'manual': 'reset-unknown'},
          false,
        ),
        ('AgentKib restarted', {'resetsAt': inTwoHours, 'manual': 'restarted'}, false),
        (
          'stopped after three in a row',
          {'resetsAt': inTwoHours, 'manual': 'repeated', 'autoContinues': 3},
          false,
        ),
      ]) {
        testWidgets(
          'usage limit, $name ($locale): title word, no notice above the '
          'composer, resume only without a scheduled continue, send open',
          (tester) async {
            final env = await openSession(
              tester,
              locale: locale,
              live: LiveState.fromJson({
                ...idleLive(12).json,
                'executionMode': 'claude-managed',
                'sendEnabled': true,
                'usageLimit': {
                  'agent': 'claude-code',
                  'kind': 'five-hour',
                  'resetsAt': null,
                  'continueAt': null,
                  'manual': null,
                  'message': 'Synthetic limit detail',
                  ...limit,
                },
                'schedule': {
                  'paused': true,
                  'reason': 'usage-limit',
                  'revision': 3,
                },
              }),
              queuePaused: true,
              queueItems: const [
                {'id': 'q1', 'text': 'Follow-up A', 'status': 'pending'},
              ],
            );

            final word = armed
                ? strings.usageLimitWaiting(
                    usageLimitTime(locale, inTwoHours),
                  )
                : strings.usageLimitExhausted;
            expect(
              find.descendant(
                of: find.byType(AppPageHeader),
                matching: find.textContaining(word),
              ),
              findsOneWidget,
            );
            expect(find.byType(InlineNotice), findsNothing);
            expect(find.textContaining('Synthetic limit detail'), findsNothing);
            final resume = find.byKey(const ValueKey('queue-dock-resume'));
            expect(find.text(strings.statusSlotQueuePaused), findsNothing);
            if (armed) {
              expect(resume, findsNothing);
              expect(
                find.byKey(const ValueKey('session-status-slot-b')),
                findsNothing,
              );
            } else {
              expect(tester.widget<IconButton>(resume).onPressed, isNotNull);
            }

            await tester.enterText(find.byType(TextField), 'Continue now');
            await tester.pump();
            expect(
              tester
                  .widget<ComposerCircleButton>(
                    find.byKey(const ValueKey('composer-send')),
                  )
                  .onPressed,
              isNotNull,
            );
            if (!armed) {
              await tester.tap(resume);
              await tester.pumpAndSettle();
              expect(env.client.dispatched.single.$1, 'queue-resume');
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets('a scheduled continue on another day shows its date', (
      tester,
    ) async {
      final tomorrow = DateTime.now()
          .add(const Duration(days: 1))
          .millisecondsSinceEpoch;
      await openSession(
        tester,
        live: LiveState.fromJson({
          ...idleLive(12).json,
          'executionMode': 'claude-managed',
          'sendEnabled': true,
          'usageLimit': {
            'agent': 'claude-code',
            'kind': 'weekly',
            'resetsAt': tomorrow,
            'continueAt': tomorrow,
          },
        }),
      );
      final time = usageLimitTime(const Locale('zh'), tomorrow);
      expect(time, contains('月'));
      expect(find.textContaining('等待额度 · $time'), findsOneWidget);
    });

    testWidgets('a retrying turn reads 重试中 beside the title', (tester) async {
      await openSession(
        tester,
        live: LiveState.fromJson({
          ...idleLive(12).json,
          'status': 'running',
          'executionMode': 'claude-managed',
          'sendEnabled': true,
          'apiRetry': {'attempt': 2, 'maxRetries': 10, 'status': 529},
        }),
      );
      expect(
        find.descendant(
          of: find.byType(AppPageHeader),
          matching: find.textContaining('重试中'),
        ),
        findsOneWidget,
      );
      expect(find.byType(InlineNotice), findsNothing);
    });
  });

  testWidgets('a conversation AgentKib does not control reads 仅可查看', (
    tester,
  ) async {
    await openSession(
      tester,
      agent: 'cursor',
      live: LiveState.fromJson({
        ...idleLive(12).json,
        'sendEnabled': false,
      }),
    );
    expect(find.text('仅可查看'), findsOneWidget);
    expect(find.text('电脑当前无法接收消息'), findsNothing);
  });

  group('Slot A — delegation paused & computer offline', () {
    testWidgets(
      'shows 委派已暂停 + [2 条汇报] + 恢复 in Slot A without locking manual send, and resumes on tap',
      (tester) async {
        final env = await openSession(
          tester,
          orchestration: {
            'role': 'lead',
            'paused': true,
            'reason': 'auto-turn-limit',
            'reports': 2,
          },
        );

        expect(find.byKey(const ValueKey('session-status-slot-a')), findsOneWidget);
        expect(find.text('委派已暂停 · 2 条汇报'), findsOneWidget);
        final resumeBtn = find.byKey(
          const ValueKey('slot-a-delegation-resume'),
        );
        expect(resumeBtn, findsOneWidget);

        // Manual composer send stays unlocked.
        await tester.enterText(find.byType(TextField), 'Direct message');
        await tester.pump();
        expect(
          tester
              .widget<ComposerCircleButton>(
                find.byKey(const ValueKey('composer-send')),
              )
              .onPressed,
          isNotNull,
        );

        await tester.tap(resumeBtn);
        await tester.pumpAndSettle();
        expect(env.client.projectAgentOps, ['resume']);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'does not reserve a delegation capsule when this device cannot resume',
      (tester) async {
        await openSession(
          tester,
          orchestration: {
            'role': 'lead',
            'paused': true,
            'reason': 'auto-turn-limit',
            'reports': 1,
          },
          deviceOverrides: {'manage': false},
        );

        expect(find.byKey(const ValueKey('session-status-slot-a')), findsNothing);
        expect(find.byKey(const ValueKey('slot-a-delegation-resume')), findsNothing);
      },
    );

    testWidgets(
      'connection loss replaces the delegation capsule and keeps transcript and draft',
      (tester) async {
        final env = await openSession(
          tester,
          orchestration: {
            'role': 'lead',
            'paused': true,
            'reason': 'auto-turn-limit',
            'reports': 3,
          },
        );

        await tester.enterText(find.byType(TextField), 'Unsent important draft');
        await tester.pump();
        expect(find.text('委派已暂停 · 3 条汇报'), findsOneWidget);

        env.client.updates.add(
          ConversationUpdate(
            state: ConversationState(
              sessionId: 'session-test',
              live: env.client.state,
              ready: false,
            ),
            connected: false,
            event: const HostEvent(type: 'disconnected'),
          ),
        );
        await tester.pump(ConversationStatusStrip.settleDelay);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('session-status-slot-a')), findsNothing);
        expect(find.text('连接中断'), findsOneWidget);
        expect(find.text('MacBook Pro 离线'), findsNothing);
        expect(find.text('重试连接'), findsNothing);
        expect(find.text('委派已暂停 · 3 条汇报'), findsNothing);
        // Cached transcript & draft remain intact.
        expect(find.text('Ready to continue.'), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'Unsent important draft',
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Slot B — mobile U35 occupied states & #504 dual-button layout', () {
    testWidgets(
      'terminal Claude occupied shows only 接管 (no persistent 刷新, never 交回终端 / 连接终端 / 终端未连接)',
      (tester) async {
        await openSession(
          tester,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-follower',
            'executionLocation': 'terminal',
            'sendEnabled': false,
            'terminalHandover': {'remoteAvailable': true},
          }),
        );

        final slotB = find.byKey(const ValueKey('session-status-slot-b'));
        expect(slotB, findsOneWidget);
        expect(find.text('占用中'), findsOneWidget);
        // Only one action button in occupied state: 接管 (no persistent 刷新).
        expect(
          find.descendant(of: slotB, matching: find.byType(InkWell)),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('slot-b-takeover')), findsOneWidget);
        expect(find.text('接管'), findsOneWidget);
        expect(
          tester
              .widget<InkWell>(find.byKey(const ValueKey('slot-b-takeover')))
              .onTap,
          isNotNull,
        );
        expect(find.byKey(const ValueKey('slot-b-refresh')), findsNothing);
        expect(find.text('刷新'), findsNothing);
        // U35 mobile rule: desktop-only actions never appear.
        expect(find.textContaining('交回终端'), findsNothing);
        expect(find.textContaining('连接终端'), findsNothing);
        expect(find.textContaining('终端未连接'), findsNothing);
        expect(find.textContaining('回电脑'), findsNothing);
      },
    );

    testWidgets(
      'terminal Claude occupied keeps 接管 silently dimmed (U16) when terminalHandoverReady is false and still has only one action',
      (tester) async {
        await openSession(
          tester,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-follower',
            'executionLocation': 'terminal',
            'sendEnabled': false,
            'terminalHandover': {'remoteAvailable': false},
          }),
        );

        final slotB = find.byKey(const ValueKey('session-status-slot-b'));
        expect(slotB, findsOneWidget);
        expect(find.text('占用中'), findsOneWidget);
        expect(
          find.descendant(of: slotB, matching: find.byType(InkWell)),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('slot-b-refresh')), findsNothing);
        expect(
          tester
              .widget<InkWell>(find.byKey(const ValueKey('slot-b-takeover')))
              .onTap,
          isNull,
        );
      },
    );

    testWidgets(
      'occupied state automatically re-reads live state on foreground resume and on stream reconnect',
      (tester) async {
        final env = await openSession(
          tester,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-follower',
            'executionLocation': 'terminal',
            'sendEnabled': false,
            'terminalHandover': {'remoteAvailable': true},
          }),
        );
        expect(find.text('占用中'), findsOneWidget);
        final readsBeforeReconnect = env.client.liveReads;

        // 1. Stream disconnect -> reconnect re-reads live state automatically.
        env.client.state = LiveState.fromJson({
          ...idleLive(13).json,
          'executionMode': 'claude-managed',
          'sendEnabled': true,
        });
        env.client.updates.add(
          ConversationUpdate(
            state: ConversationState(
              sessionId: 'session-test',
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
        expect(env.client.liveReads, greaterThan(readsBeforeReconnect));
        expect(find.byKey(const ValueKey('session-status-slot-b')), findsNothing);

        // 2. Put session back in occupied state, then background -> foreground
        //    resume automatically re-reads live state and clears 占用中.
        env.client.state = LiveState.fromJson({
          ...idleLive(14).json,
          'executionMode': 'claude-follower',
          'executionLocation': 'terminal',
          'sendEnabled': false,
          'terminalHandover': {'remoteAvailable': false},
        });
        env.client.ready();
        await tester.pumpAndSettle();
        expect(find.text('占用中'), findsOneWidget);

        final readsBeforeForeground = env.client.liveReads;
        env.client.state = LiveState.fromJson({
          ...idleLive(15).json,
          'executionMode': 'claude-managed',
          'sendEnabled': true,
        });
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        env.client.ready();
        await tester.pumpAndSettle();
        expect(env.client.liveReads, greaterThan(readsBeforeForeground));
        expect(find.byKey(const ValueKey('session-status-slot-b')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'occupiedProcessEscape 2-button layout (结束进程 + 另开分叉继续) renders cleanly in Light/Dark at 320px and 1.5x text scale without overflow',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var ended = 0;
        var forked = 0;
        for (final brightness in Brightness.values) {
          await tester.pumpWidget(
            MaterialApp(
              locale: const Locale('zh'),
              theme: buildAppTheme(brightness),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(1.5)),
                child: child!,
              ),
              home: Scaffold(
                body: Builder(
                  builder: (context) {
                    final s = AppLocalizations.of(context);
                    return Padding(
                      padding: const EdgeInsets.all(12),
                      child: SessionStatusSlot(
                        data: SessionStatusSlotData.occupiedProcessEscape(
                          strings: s,
                          scopePill: s.queue,
                          onEndProcess: () => ended++,
                          onForkContinue: () => forked++,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('占用中'), findsOneWidget);
          expect(find.text('结束进程'), findsOneWidget);
          expect(find.text('另开分叉继续'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }

        await tester.tap(find.byKey(const ValueKey('slot-b-end-process')));
        await tester.tap(find.byKey(const ValueKey('slot-b-fork-continue')));
        expect(ended, 1);
        expect(forked, 1);
      },
    );

    test(
      'canReconcileManaged denies missing, cross-session, unavailable, or undeclared #514 capabilities while allowing declared reconcile',
      () async {
        final scheduleLive = LiveState.fromJson({
          ...idleLive(12).json,
          'executionMode': 'claude-managed',
          'sendEnabled': true,
          'schedule': {
            'paused': true,
            'revision': 2,
            'requiresReconcile': true,
          },
        });
        final session = SessionSummary.fromJson({
          ...testSession().json,
          'agent': 'claude-code',
        });

        Future<bool> checkCanReconcile({
          required LiveState live,
          SessionCapabilities? capabilities,
          bool failCapabilities = false,
        }) async {
          late _SlotTestClient client;
          final host = HostRepository(
            MemorySecrets(),
            clientFactory: (connection, _, _) {
              client = _SlotTestClient(connection)
                ..state = live
                ..capsOverride = capabilities
                ..catalogOverride = ConversationCatalog.fromJson({
                  'sessions': [session.json],
                });
              if (failCapabilities) {
                client.onCapabilities = (_) async =>
                    throw const ApiException('not_found');
              }
              return client;
            },
          );
          await host.connect('https://synthetic.example.test', name: 'Mac');
          final controller = ConversationController(
            host,
            session,
            watch: false,
          );
          final controls = ConversationControls(controller);
          addTearDown(() {
            controls.dispose();
            controller.dispose();
            host.dispose();
          });
          await controller.initialize();
          return controls.canReconcileManaged;
        }

        // 1. Capabilities belong to a different session -> false.
        expect(
          await checkCanReconcile(
            live: scheduleLive,
            capabilities: SessionCapabilities.fromJson({
              'sessionId': 'other-session',
              'executionMode': 'claude-managed',
              'status': 'idle',
              'features': {
                'reconcile': {'available': true},
              },
            }),
          ),
          isFalse,
        );

        // 2. Matching session but empty features -> false.
        expect(
          await checkCanReconcile(
            live: scheduleLive,
            capabilities: SessionCapabilities.fromJson({
              'sessionId': 'session-test',
              'executionMode': 'claude-managed',
              'status': 'idle',
              'features': const <String, Object?>{},
            }),
          ),
          isFalse,
        );

        // 3. Matching session with #514 schedule omitting reconcile -> false.
        expect(
          await checkCanReconcile(
            live: scheduleLive,
            capabilities: SessionCapabilities.fromJson({
              'sessionId': 'session-test',
              'executionMode': 'claude-managed',
              'status': 'idle',
              'features': {
                'send': {'available': true},
              },
            }),
          ),
          isFalse,
        );

        // 4. Null capabilities snapshot after read failure -> false.
        expect(
          await checkCanReconcile(live: scheduleLive, failCapabilities: true),
          isFalse,
        );

        // 5. Explicitly unavailable reconcile -> false.
        expect(
          await checkCanReconcile(
            live: scheduleLive,
            capabilities: SessionCapabilities.fromJson({
              'sessionId': 'session-test',
              'executionMode': 'claude-managed',
              'status': 'idle',
              'features': {
                'reconcile': {'available': false},
              },
            }),
          ),
          isFalse,
        );

        // 6. Explicitly available reconcile for this session -> true.
        expect(
          await checkCanReconcile(
            live: scheduleLive,
            capabilities: SessionCapabilities.fromJson({
              'sessionId': 'session-test',
              'executionMode': 'claude-managed',
              'status': 'idle',
              'features': {
                'reconcile': {'available': true},
              },
            }),
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'Slot A and Slot B action buttons keep 44x44pt targets and opaque disabled styling',
      (tester) async {
        for (final brightness in Brightness.values) {
          final colors = brightness == Brightness.light
              ? AppColors.light
              : AppColors.dark;
          var topTapped = 0;
          var bottomTapped = 0;
          await tester.pumpWidget(
            MaterialApp(
              locale: const Locale('zh'),
              theme: buildAppTheme(brightness),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Column(
                  children: [
                    SessionStatusSlot(
                      data: SessionStatusSlotData(
                        slotKey: const ValueKey('test-slot-a'),
                        placement: SessionStatusPlacement.topBar,
                        tone: SessionStatusTone.amber,
                        icon: Icons.pause_circle_outline,
                        title: '委派已暂停',
                        actions: [
                          SessionStatusAction(
                            key: const ValueKey('slot-a-enabled'),
                            label: '恢复',
                            style: SessionStatusActionStyle.primary,
                            onPressed: () => topTapped++,
                          ),
                          const SessionStatusAction(
                            key: ValueKey('slot-a-disabled'),
                            label: '恢复',
                            style: SessionStatusActionStyle.primary,
                            onPressed: null,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    SessionStatusSlot(
                      data: SessionStatusSlotData(
                        slotKey: const ValueKey('test-slot-b'),
                        placement: SessionStatusPlacement.composerDock,
                        tone: SessionStatusTone.amber,
                        icon: Icons.warning_amber_rounded,
                        title: '未发送',
                        actions: [
                          SessionStatusAction(
                            key: const ValueKey('slot-b-enabled'),
                            label: '重试',
                            style: SessionStatusActionStyle.primary,
                            onPressed: () => bottomTapped++,
                          ),
                          const SessionStatusAction(
                            key: ValueKey('slot-b-disabled'),
                            label: '重试',
                            style: SessionStatusActionStyle.primary,
                            onPressed: null,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          for (final key in [
            const ValueKey('slot-a-enabled'),
            const ValueKey('slot-a-disabled'),
            const ValueKey('slot-b-enabled'),
            const ValueKey('slot-b-disabled'),
          ]) {
            final size = tester.getSize(find.byKey(key));
            expect(size.width, greaterThanOrEqualTo(44), reason: '$key');
            expect(size.height, greaterThanOrEqualTo(44), reason: '$key');
          }

          // Verify edges of the 44x44 hit targets are genuinely tappable.
          final topRect = tester.getRect(
            find.byKey(const ValueKey('slot-a-enabled')),
          );
          await tester.tapAt(Offset(topRect.center.dx, topRect.bottom - 2));
          final bottomRect = tester.getRect(
            find.byKey(const ValueKey('slot-b-enabled')),
          );
          await tester.tapAt(Offset(bottomRect.center.dx, bottomRect.top + 2));
          expect(topTapped, 1);
          expect(bottomTapped, 1);

          // U273 keeps the button disabled without fading its whole surface.
          for (final key in [
            const ValueKey('slot-a-disabled'),
            const ValueKey('slot-b-disabled'),
          ]) {
            final action = find.byKey(key);
            expect(tester.widget<InkWell>(action).onTap, isNull);
            expect(
              find.descendant(
                of: action,
                matching: find.byType(Opacity),
              ),
              findsNothing,
            );
            final capsule = tester.widget<Container>(
              find.descendant(of: action, matching: find.byType(Container)),
            );
            expect((capsule.decoration! as BoxDecoration).color, colors.surface2);
            expect((capsule.child! as Text).style!.color, colors.textTertiary);
          }
        }
      },
    );

    test('all 4 locales provide non-empty status slot strings', () {
      for (final locale in AppLocalizations.supportedLocales) {
        final s = lookupAppLocalizations(locale);
        for (final value in [
          s.statusChecking,
          s.statusSlotEndProcess,
          s.statusSlotForkContinue,
          s.statusSlotQueuePaused,
          s.statusSlotPendingQueueCount(2),
          s.statusSlotPendingReportsCount(2),
          s.statusSlotResuming,
          s.statusSlotComputerOffline,
          s.statusSlotComputerOfflineNamed('MacBook Pro'),
          s.statusSlotReconnecting,
          s.statusSlotOccupied,
          s.statusSlotTakeOver,
          s.statusSlotNotConnected,
          s.statusSlotViewOnly,
          s.statusSlotWaitingAuth,
          s.statusSlotIncompatibleVersion,
          s.statusSlotRePair,
        ]) {
          expect(value.trim(), isNotEmpty, reason: 'Empty in $locale');
          expect(value, isNot(contains('回电脑')));
          expect(value, isNot(contains('交回终端')));
          expect(value, isNot(contains('连接终端')));
          expect(value, isNot(contains('终端未连接')));
        }
      }
    });
  });
}
