import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show SemanticsActionEvent, Tristate;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/queue_dock.dart';
import 'package:agentkib_remote/conversations/session_status_slot.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _P31Client extends FakeHostClient {
  _P31Client(
    super.connection, {
    required this.agent,
    required this.executionMode,
    required this.stopPausesQueue,
    this.queueOffersResume = true,
    this.queueOffersPause = true,
    this.queueResumeAvailable = true,
    this.steerAvailable,
    this.queueAddAvailable = true,
    this.queueActions,
    this.omitProviderQueue = false,
    this.queuePaused = false,
    this.queueReason,
    this.queueItems = const [],
  }) {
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
        'attachments': true,
      },
    });
    state = LiveState.fromJson({
      ...idleLive(12).json,
      'executionMode': executionMode,
      'sendEnabled': true,
    });
  }

  final String agent;
  final String executionMode;
  bool stopPausesQueue;
  bool queueOffersResume;
  bool queueOffersPause;
  bool queueResumeAvailable;
  bool? steerAvailable;
  bool? queueAddAvailable;
  List<String>? queueActions;
  final bool omitProviderQueue;
  bool queuePaused;
  String? queueReason;
  List<Map<String, Object?>> queueItems;
  bool stopPausesQueueOnStop = true;
  bool resumeShouldFail = false;
  Future<ControlResult> Function(ControlContext context)? onStopOverride;
  Future<ControlResult> Function(String action, ControlContext context)?
  onSessionAction;
  Future<SessionCapabilities> Function()? onCapabilitiesOverride;
  Future<SessionQueue> Function()? onQueueOverride;
  final List<(String action, int expectedRevision, String agent)> dispatched =
      [];
  int stopCalls = 0;

  @override
  Future<ConversationReadState> readState(String sessionId) async =>
      ConversationReadState.fromJson({
        'sessionId': sessionId,
        'status': 'read',
        'version': 'v1',
        'canAcknowledge': true,
      });

  @override
  Future<SessionSettings> sessionSettings(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionSettings.fromJson({
    'sessionId': sessionId,
    'revision': state.revision,
    'available': true,
    'current': {'modelId': 'claude-opus', 'effort': 'high'},
    'options': {
      'models': [
        {'id': 'claude-opus', 'name': 'Claude Opus'},
      ],
      'policies': <Object?>[],
      'permissionModes': <Object?>[],
    },
  });

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async {
    if (onCapabilitiesOverride != null) return onCapabilitiesOverride!();
    final actions =
        queueActions ??
        [
          'list',
          if (queueAddAvailable == true) 'add',
          if (queueOffersPause) 'pause',
          if (queueOffersResume) 'resume',
          'delete',
          'update',
          'steer',
        ];
    return SessionCapabilities.fromJson({
      'sessionId': sessionId,
      'executionMode': state.executionMode ?? executionMode,
      'status': state.status,
      if (!omitProviderQueue)
        'provider': {
          'queue': {'actions': actions},
        },
      if (state.schedule != null) 'schedule': state.schedule!.json,
      'features': {
        'send': {'available': state.sendEnabled},
        'stop': {'available': state.stopEnabled},
        if (stopPausesQueue) 'stop-pauses-queue': {'available': true},
        'queue-list': {'available': true},
        if (queueOffersPause) 'queue-pause': {'available': !queuePaused},
        if (queueOffersResume)
          'queue-resume': {'available': queuePaused && queueResumeAvailable},
        'queue-delete': {'available': true},
        'queue-update': {'available': true},
        'queue-steer': {'available': true},
        if (steerAvailable != null) 'steer': {'available': steerAvailable},
        if (queueAddAvailable != null)
          'queue-add': {'available': queueAddAvailable},
        'attachments': {
          'available': true,
          'attachmentKinds': {'image': true, 'files': true},
        },
        if (state.status == 'outcome-unknown')
          'writer-cleanup-restart': {'available': true},
      },
    });
  }

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async {
    if (onQueueOverride != null) return onQueueOverride!();
    return SessionQueue.fromJson({
      'sessionId': sessionId,
      'paused': queuePaused,
      'requiresResume': queuePaused,
      if (queueReason != null) 'reason': queueReason,
      'data': queueItems,
    });
  }

  @override
  Future<ControlResult> stop(ControlContext context) async {
    stopCalls++;
    if (onStopOverride != null) return onStopOverride!(context);
    if (stopPausesQueueOnStop && queueItems.isNotEmpty) {
      queuePaused = true;
      queueReason = 'cancelled';
      state = LiveState.fromJson({
        ...idleLive(state.revision + 1).json,
        'executionMode': executionMode,
        'sendEnabled': true,
        'stopEnabled': false,
        'turnId': null,
        if (executionMode == 'claude-managed')
          'schedule': {
            'paused': true,
            'reason': 'cancelled',
            'revision': (state.schedule?.revision ?? 0) + 1,
          },
      });
    } else {
      state = LiveState.fromJson({
        ...idleLive(state.revision + 1).json,
        'executionMode': executionMode,
        'sendEnabled': true,
        'stopEnabled': false,
        'turnId': null,
      });
    }
    invalidateQueue(context.sessionId);
    return ControlResult.fromJson({
      'accepted': true,
      'requestId': 'stop-$stopCalls',
      'live': state.json,
    });
  }

  void emitState([String sessionId = 'session-test']) {
    final event = SessionStreamEvent.fromJson({
      'protocolVersion': 2,
      'subscriptionId': 'subscription',
      'sessionId': sessionId,
      'runtimeBootId': 'boot-test',
      'epoch': 'epoch',
      'seq': state.revision,
      'cursor': '${state.revision}',
      'type': 'state',
      'payload': state.json,
    });
    updates.add(
      ConversationUpdate(
        state: ConversationState(
          sessionId: sessionId,
          live: state,
          ready: true,
          seq: event.seq,
          cursor: event.cursor,
        ),
        event: HostEvent(type: 'session-event', data: event.json),
        connected: true,
      ),
    );
  }

  void invalidateQueue([
    String sessionId = 'session-test',
    List<String> domains = const ['queue'],
  ]) {
    final event = SessionStreamEvent.fromJson({
      'protocolVersion': 2,
      'subscriptionId': 'subscription',
      'sessionId': sessionId,
      'runtimeBootId': 'boot-test',
      'epoch': 'epoch',
      'seq': state.revision,
      'cursor': '${state.revision}',
      'type': 'invalidate',
      'payload': {'domains': domains},
    });
    updates.add(
      ConversationUpdate(
        state: ConversationState(
          sessionId: sessionId,
          live: state,
          ready: true,
          seq: event.seq,
          cursor: event.cursor,
        ),
        event: HostEvent(type: 'session-event', data: event.json),
        connected: true,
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
    dispatched.add((action, context.expectedRevision, agent));
    if (onSessionAction != null) return onSessionAction!(action, context);
    if (action == 'queue-resume') {
      if (resumeShouldFail) {
        throw const ApiException(
          'operation_unavailable',
          controlOutcome: 'not-dispatched',
        );
      }
      queuePaused = false;
      queueReason = null;
      state = state.merge({
        'status': 'running',
        'stopEnabled': true,
        'turnId': 'turn-resumed',
        'schedule': null,
        'revision': state.revision + 1,
      });
    } else if (action == 'queue-pause') {
      queuePaused = true;
      queueReason = 'user-paused';
      state = state.merge({
        'schedule': {
          'paused': true,
          'reason': 'user-paused',
          'revision': (state.schedule?.revision ?? 0) + 1,
        },
        'revision': state.revision + 1,
      });
    }
    return ControlResult.fromJson({
      'accepted': true,
      'requestId': 'req-${dispatched.length}',
      'live': state.json,
    });
  }
}

void main() {
  Future<({HostRepository host, _P31Client client})> openSession(
    WidgetTester tester, {
    String sessionId = 'session-test',
    String agent = 'claude-code',
    String executionMode = 'claude-managed',
    bool stopPausesQueue = true,
    bool queueOffersResume = true,
    bool queueOffersPause = true,
    bool queueResumeAvailable = true,
    bool? steerAvailable,
    bool? queueAddAvailable = true,
    List<String>? queueActions,
    bool omitProviderQueue = false,
    String? sendWhileRunning,
    Preferences? preferences,
    LiveState? live,
    bool queuePaused = false,
    String? queueReason,
    List<Map<String, Object?>> queueItems = const [
      {'id': 'q1', 'text': 'First queued item', 'status': 'pending'},
      {'id': 'q2', 'text': 'Second queued item', 'status': 'pending'},
    ],
    Map<String, Object?>? deviceOverrides,
    Brightness brightness = Brightness.light,
    bool highContrast = false,
    bool disableAnimations = false,
    Locale locale = const Locale('zh'),
    TargetPlatform? platform,
    Future<ControlResult> Function(ControlContext context)? onStopOverride,
    Future<ControlResult> Function(String action, ControlContext context)?
    onSessionAction,
    Future<SessionQueue> Function()? onQueueOverride,
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final session = SessionSummary.fromJson({
      ...testSession().json,
      'id': sessionId,
      'agent': agent,
    });
    late _P31Client client;
    final host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        client = _P31Client(
          connection,
          agent: agent,
          executionMode: executionMode,
          stopPausesQueue: stopPausesQueue,
          queueOffersResume: queueOffersResume,
          queueOffersPause: queueOffersPause,
          queueResumeAvailable: queueResumeAvailable,
          steerAvailable: steerAvailable,
          queueAddAvailable: queueAddAvailable,
          queueActions: queueActions,
          omitProviderQueue: omitProviderQueue,
          queuePaused: queuePaused,
          queueReason: queueReason,
          queueItems: queueItems,
        );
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
        if (live != null) client.state = live;
        client.onStopOverride = onStopOverride;
        client.onSessionAction = onSessionAction;
        client.onQueueOverride = onQueueOverride;
        return client;
      },
    );
    await host.connect('https://synthetic.example.test', name: 'Mac Studio');
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          hostProvider.overrideWith((_) => host),
          if (preferences != null)
            preferencesProvider.overrideWith((_) => preferences)
          else if (sendWhileRunning != null)
            preferencesProvider.overrideWith(
              (_) => Preferences()..sendWhileRunning = sendWhileRunning,
            ),
        ],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: (highContrast
                  ? buildHighContrastAppTheme(brightness)
                  : buildAppTheme(brightness))
              .copyWith(platform: platform),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              highContrast: highContrast,
              disableAnimations: disableAnimations,
            ),
            child: child!,
          ),
          home: ConversationScreen(session: session),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    client.ready();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    return (host: host, client: client);
  }

  Material resumeButtonMaterial(WidgetTester tester) => tester.widget<Material>(
    find.descendant(
      of: find.byKey(const ValueKey('composer-resume')),
      matching: find.byType(Material),
    ),
  );

  Icon resumeButtonIcon(WidgetTester tester) => tester.widget<Icon>(
    find.descendant(
      of: find.byKey(const ValueKey('composer-resume')),
      matching: find.byIcon(Icons.play_arrow),
    ),
  );

  group('P31 live queue transitions', () {
    final stop = find.byKey(const ValueKey('composer-stop'));
    final resume = find.byKey(const ValueKey('composer-resume'));

    Future<_P31Client> openCodex(
      WidgetTester tester, {
      bool running = false,
      bool reducedMotion = false,
    }) async {
      final env = await openSession(
        tester,
        agent: 'codex',
        executionMode: 'codex-managed',
        disableAnimations: reducedMotion,
        queuePaused: !running,
        queueReason: running ? null : 'cancelled',
        live: idleLive(12).merge({
          'executionMode': 'codex-managed',
          'status': running ? 'running' : 'idle',
          'sendEnabled': !running,
          'stopEnabled': running,
          'turnId': running ? 'turn-1' : null,
        }),
      );
      return env.client;
    }

    Future<Completer<SessionQueue>> holdRefresh(
      WidgetTester tester,
      _P31Client client, {
      required bool newRevision,
    }) async {
      final gate = Completer<SessionQueue>();
      var started = false;
      client.onQueueOverride = () {
        started = true;
        return gate.future;
      };
      if (newRevision) {
        client.state = client.state.merge({
          'revision': client.state.revision + 1,
        });
        client.ready();
      } else {
        client.invalidateQueue();
      }
      await tester.idle();
      expect(started, isTrue);
      return gate;
    }

    for (final (newRevision, reduced, slow) in const [
      (false, false, false),
      (true, false, false),
      (false, true, false),
      (true, false, true),
    ]) {
      testWidgets('refresh preserves the original 800ms deadline '
          '(new revision $newRevision, reduced motion $reduced, slow $slow)', (
        tester,
      ) async {
        final client = await openCodex(
          tester,
          running: true,
          reducedMotion: reduced,
        );
        await tester.tap(stop);
        await tester.pump();
        await tester.pump();
        expect(tester.widget<ComposerCircleButton>(resume).onPressed, isNull);
        final position = tester.getCenter(resume);
        final paused = await client.sessionQueue('session-test');
        await tester.pump(const Duration(milliseconds: 100));
        final gate = await holdRefresh(
          tester,
          client,
          newRevision: newRevision,
        );
        await tester.pump();
        await tester.pump(Duration(milliseconds: slow ? 750 : 35));
        expect(resume, findsNothing);
        client.onQueueOverride = null;
        gate.complete(paused);
        await tester.pump();
        await tester.pump();
        if (!slow) {
          await tester.pump(const Duration(milliseconds: 65));
          await tester.tapAt(position);
          await tester.pump();
          expect(client.dispatched, isEmpty, reason: '200ms');
          await tester.pump(const Duration(milliseconds: 599));
          expect(tester.widget<ComposerCircleButton>(resume).onPressed, isNull);
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(
          tester.widget<ComposerCircleButton>(resume).onPressed,
          isNotNull,
        );
        await tester.tap(resume);
        await tester.pump();
        expect(client.dispatched, [
          ('queue-resume', newRevision ? 14 : 13, 'codex'),
        ]);
      });
    }

    for (final newRevision in [false, true]) {
      testWidgets(
        'release rechecks the queue before repaint (new revision $newRevision)',
        (tester) async {
          final client = await openCodex(tester);
          final paused = await client.sessionQueue('session-test');
          final gesture = await tester.startGesture(tester.getCenter(resume));
          final gate = await holdRefresh(
            tester,
            client,
            newRevision: newRevision,
          );
          // The old enabled button still owns the pointer until the next frame.
          await gesture.up();
          await tester.idle();
          expect(client.dispatched, isEmpty);
          client.onQueueOverride = null;
          gate.complete(paused);
          await tester.pump();
          await tester.pump();
          await tester.tap(resume);
          await tester.pump();
          expect(client.dispatched, [
            ('queue-resume', newRevision ? 13 : 12, 'codex'),
          ]);
        },
      );
    }

    for (final running in [true, false]) {
      testWidgets(
        'release uses live turn state after a completed refresh (running $running)',
        (tester) async {
          final client = await openCodex(tester);
          final paused = await client.sessionQueue('session-test');
          final gesture = await tester.startGesture(tester.getCenter(resume));
          if (running) {
            client.state = client.state.merge({
              'status': 'running',
              'turnId': 'next',
            });
          }
          final gate = await holdRefresh(tester, client, newRevision: true);
          client.onQueueOverride = null;
          gate.complete(paused);
          await tester.idle();
          await gesture.up();
          await tester.idle();
          expect(
            client.dispatched,
            running ? isEmpty : [('queue-resume', 13, 'codex')],
          );
        },
      );
    }

    for (final useReady in [true, false]) {
      final driver = useReady ? 'session-ready' : 'state + invalidate(queue)';
      void pushUpdate(_P31Client client) {
        if (useReady) {
          client.ready();
        } else {
          client.emitState();
          client.invalidateQueue();
        }
      }

      for (final paintBatch2 in [false, true]) {
        testWidgets(
          'completed pause retires an already held pointer before repaint '
          '($driver, paint batch 2: $paintBatch2)',
          (tester) async {
            final client = await openCodex(tester);
            final finger = await tester.startGesture(tester.getCenter(resume));
            await tester.pump(const Duration(milliseconds: 120));

            // Revision 13 confirms the original pause ended without painting
            // an intermediate empty frame.
            client.queueItems = [];
            client.queuePaused = false;
            client.queueReason = null;
            client.state = client.state.merge({'revision': 13});
            pushUpdate(client);
            await tester.idle();

            // Revision 14 starts a brand-new pause batch with the same reason.
            client.queueItems = [
              {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
            ];
            client.queuePaused = true;
            client.queueReason = 'cancelled';
            client.state = client.state.merge({'revision': 14});
            pushUpdate(client);
            await tester.idle();

            if (paintBatch2) {
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(find.text('New item'), findsOneWidget);
              expect(find.text('First queued item'), findsNothing);
            } else {
              expect(find.text('First queued item'), findsOneWidget);
              expect(find.text('New item'), findsNothing);
            }

            await finger.up();
            await tester.idle();
            expect(client.dispatched, isEmpty);

            // A fresh tap after releasing the retired pointer resumes batch 2.
            await tester.pump();
            await tester.tap(resume);
            await tester.pump();
            expect(client.dispatched, [('queue-resume', 14, 'codex')]);
          },
        );
      }

      for (final paintRefresh in [false, true]) {
        testWidgets(
          'same pause refreshed to a newer revision keeps an active pointer '
          '($driver, painted: $paintRefresh)',
          (tester) async {
            final client = await openCodex(tester);
            final finger = await tester.startGesture(tester.getCenter(resume));
            await tester.pump(const Duration(milliseconds: 120));

            client.state = client.state.merge({'revision': 14});
            pushUpdate(client);
            await tester.idle();
            if (paintRefresh) {
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
            }

            await finger.up();
            await tester.idle();
            expect(client.dispatched, [('queue-resume', 14, 'codex')]);
          },
        );
      }

      for (final downAfterBatch2 in [false, true]) {
        for (final paintBeforeUp in [false, true]) {
          testWidgets(
            'pointer down on stale frame after prior pause ended does not '
            'resume later batch ($driver, down after batch 2: $downAfterBatch2, '
            'paint before up: $paintBeforeUp)',
            (tester) async {
              final client = await openCodex(tester);
              final pos = tester.getCenter(resume);

              // Revision 13 confirms batch 1 ended; no frame painted yet.
              client.queueItems = [];
              client.queuePaused = false;
              client.queueReason = null;
              client.state = client.state.merge({'revision': 13});
              pushUpdate(client);
              await tester.idle();

              TestGesture? finger;
              if (!downAfterBatch2) {
                expect(find.text('First queued item'), findsOneWidget);
                expect(find.text('New item'), findsNothing);
                finger = await tester.startGesture(pos);
              }

              // Revision 14 starts a brand-new pause batch with same reason.
              client.queueItems = [
                {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
              ];
              client.queuePaused = true;
              client.queueReason = 'cancelled';
              client.state = client.state.merge({'revision': 14});
              pushUpdate(client);
              await tester.idle();

              if (downAfterBatch2) {
                expect(find.text('First queued item'), findsOneWidget);
                expect(find.text('New item'), findsNothing);
                finger = await tester.startGesture(pos);
              }

              if (paintBeforeUp) {
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 120));
                expect(find.text('New item'), findsOneWidget);
                expect(find.text('First queued item'), findsNothing);
              } else {
                expect(find.text('First queued item'), findsOneWidget);
                expect(find.text('New item'), findsNothing);
              }

              await finger!.up();
              await tester.idle();
              expect(client.dispatched, isEmpty);

              // Once batch 2 is painted, a fresh tap resumes it normally.
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(find.text('New item'), findsOneWidget);
              await tester.tap(resume);
              await tester.pump();
              expect(client.dispatched, [('queue-resume', 14, 'codex')]);
            },
          );
        }
      }

      for (final mode in ['enter', 'space', 'semantics']) {
        testWidgets(
          '$mode activation on stale frame does not resume later batch '
          '($driver)',
          (tester) async {
            final client = await openCodex(tester);
            final button = tester.widget<ComposerCircleButton>(resume);
            button.focusNode!.requestFocus();
            await tester.pump();

            // Revision 13 ends batch 1; revision 14 starts batch 2 without
            // painting a frame in between.
            client.queueItems = [];
            client.queuePaused = false;
            client.queueReason = null;
            client.state = client.state.merge({'revision': 13});
            pushUpdate(client);
            await tester.idle();

            client.queueItems = [
              {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
            ];
            client.queuePaused = true;
            client.queueReason = 'cancelled';
            client.state = client.state.merge({'revision': 14});
            pushUpdate(client);
            await tester.idle();

            expect(find.text('First queued item'), findsOneWidget);
            expect(find.text('New item'), findsNothing);

            Future<void> activate() async {
              if (mode == 'enter') {
                await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
                await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
              } else if (mode == 'space') {
                await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
                await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
              } else {
                final semanticsHandle = tester.ensureSemantics();
                try {
                  final node = tester.getSemantics(resume);
                  tester.semantics.tap(find.semantics.byLabel(node.label));
                } finally {
                  semanticsHandle.dispose();
                }
              }
            }

            await activate();
            await tester.idle();
            expect(client.dispatched, isEmpty);

            // After painting batch 2, the same activation resumes revision 14.
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(find.text('New item'), findsOneWidget);
            tester
                .widget<ComposerCircleButton>(resume)
                .focusNode!
                .requestFocus();
            await tester.pump();
            await activate();
            await tester.idle();
            expect(client.dispatched, [('queue-resume', 14, 'codex')]);
          },
        );
      }
    }

    testWidgets(
      'a confirmed end during cooling leaves the next system pause ready immediately',
      (tester) async {
        final client = await openCodex(tester, running: true);
        await tester.tap(stop);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.widget<ComposerCircleButton>(resume).onPressed, isNull);
        client.queuePaused = false;
        client.queueReason = null;
        client.state = client.state.merge({'revision': 14});
        client.ready();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(resume, findsNothing);
        client.queuePaused = true;
        client.queueReason = 'usage-limit';
        client.state = client.state.merge({'revision': 15});
        client.ready();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          tester.widget<ComposerCircleButton>(resume).onPressed,
          isNotNull,
        );
      },
    );

    for (final key in [LogicalKeyboardKey.space, LogicalKeyboardKey.enter]) {
      for (final (redirect, repeat, held) in const [
        (false, false, false),
        (true, false, false),
        (false, true, false),
        (true, true, false),
        (false, true, true),
      ]) {
        testWidgets(
          'first fresh ${key.debugName} resumes after focus loss '
          '(text field $redirect, repeat $repeat, held $held)',
          (tester) async {
            final client = await openCodex(tester, running: true);
            tester.widget<ComposerCircleButton>(stop).focusNode!.requestFocus();
            await tester.pump();
            await tester.sendKeyDownEvent(key);
            if (repeat) await tester.sendKeyRepeatEvent(key);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(client.stopCalls, 1);
            if (redirect) {
              await tester.tap(find.byType(TextField));
              await tester.pump();
            }
            if (!held) await tester.sendKeyUpEvent(key);
            await tester.pump(const Duration(milliseconds: 800));
            tester
                .widget<ComposerCircleButton>(resume)
                .focusNode!
                .requestFocus();
            await tester.pump();
            if (held) {
              await tester.sendKeyRepeatEvent(key);
              await tester.sendKeyUpEvent(key);
            }
            expect(client.dispatched, isEmpty);
            await tester.sendKeyEvent(key);
            await tester.pump();
            expect(client.dispatched, [('queue-resume', 13, 'codex')]);
          },
        );
      }
    }

    testWidgets(
      'synthesized activation key events on focused resume do not dispatch, while a real press does',
      (tester) async {
        final client = await openCodex(tester);
        final focus = tester.widget<ComposerCircleButton>(resume).focusNode!;
        focus.requestFocus();
        await tester.pump();
        for (final (physical, logical) in const [
          (PhysicalKeyboardKey.enter, LogicalKeyboardKey.enter),
          (PhysicalKeyboardKey.space, LogicalKeyboardKey.space),
        ]) {
          final result = focus.onKeyEvent!(
            focus,
            KeyDownEvent(
              physicalKey: physical,
              logicalKey: logical,
              timeStamp: Duration.zero,
              synthesized: true,
            ),
          );
          expect(result, KeyEventResult.handled);
        }
        await tester.pump();
        expect(client.dispatched, isEmpty);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(client.dispatched, [('queue-resume', 12, 'codex')]);
      },
    );

    for (final lateFailure in [true, false]) {
      testWidgets(
        'a confirmed empty queue retires the old resume failure (late $lateFailure)',
        (tester) async {
          final client = await openCodex(tester);
          final gate = Completer<ControlResult>();
          client.onSessionAction = (_, _) => gate.future;
          void rejectResume() => gate.completeError(
            const ApiException(
              'operation_unavailable',
              controlOutcome: 'not-dispatched',
            ),
          );
          await tester.tap(resume);
          await tester.pump();
          final failure = find.text('恢复失败');
          if (!lateFailure) {
            rejectResume();
            await tester.pumpAndSettle();
            expect(failure, findsOneWidget);
            client.invalidateQueue();
            await tester.pumpAndSettle();
            expect(failure, findsOneWidget);
          }
          client.queuePaused = false;
          client.queueReason = null;
          client.queueItems = [];
          client.state = client.state.merge({'revision': 13});
          client.ready();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(find.text('First queued item'), findsNothing);
          if (!lateFailure) expect(resume, findsNothing);
          expect(failure, findsNothing);
          client.queuePaused = true;
          client.queueReason = 'cancelled';
          client.queueItems = [
            {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
          ];
          client.state = client.state.merge({'revision': 14});
          client.ready();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          if (lateFailure) rejectResume();
          await tester.pumpAndSettle();
          expect(find.text('New item'), findsOneWidget);
          expect(find.text('当前无法执行此操作'), findsNothing);
          expect(resume, findsOneWidget);
          expect(failure, findsNothing);
          expect(client.dispatched, [('queue-resume', 12, 'codex')]);
        },
      );
    }

    testWidgets(
      'retained rows expose the localized read failure to assistive technology',
      (tester) async {
        final client = await openCodex(tester);
        client.onQueueOverride = () async =>
            throw const ApiException('stale_revision');
        client.invalidateQueue();
        await tester.pumpAndSettle();
        final retry = find.byKey(const ValueKey('queue-dock-retry'));
        expect(find.text('First queued item'), findsOneWidget);
        expect(resume, findsNothing);
        expect(find.text('会话已更新'), findsNothing);
        expect(tester.widget<IconButton>(retry).tooltip, '重试');
        expect(tester.getSemantics(retry).label, contains('会话已更新'));
        client.onQueueOverride = null;
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel(RegExp('会话已更新')), findsNothing);
        expect(resume, findsOneWidget);
      },
    );
  });

  group('QueueDock B1 cleanup & amber paused visual grammar', () {
    testWidgets(
      'hides whole-queue pause and resume buttons when stop-pauses-queue is advertised, keeps per-item actions, and shows amber paused styling',
      (tester) async {
        await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: true,
          queueReason: 'cancelled',
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': true,
            'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
          }),
        );

        expect(find.byKey(const ValueKey('queue-dock')), findsOneWidget);
        expect(find.byKey(const ValueKey('queue-dock-pause')), findsNothing);
        expect(find.byKey(const ValueKey('queue-dock-resume')), findsNothing);
        expect(find.byKey(const ValueKey('queue-dock-steer-q1')), findsOneWidget);
        expect(find.byKey(const ValueKey('queue-dock-edit-q1')), findsOneWidget);
        expect(find.byKey(const ValueKey('queue-dock-delete-q1')), findsOneWidget);

        // Amber left bar (3pt) and amber index badges.
        final bar = find.byKey(const ValueKey('queue-dock-paused-bar'));
        expect(bar, findsOneWidget);
        expect(tester.getSize(bar).width, 3);
        final barBox = tester.widget<DecoratedBox>(bar);
        expect(
          (barBox.decoration as BoxDecoration).color,
          const Color(0xFFD97706),
        );

        final indexBadge = tester.widget<Container>(
          find.byKey(const ValueKey('queue-dock-index-0')),
        );
        expect(
          (indexBadge.decoration as BoxDecoration).color,
          const Color(0xFFFEF3C7),
        );
      },
    );

    testWidgets(
      'dark and high-contrast paused queue uses spec amber left bar and badge tokens',
      (tester) async {
        await openSession(
          tester,
          brightness: Brightness.dark,
          highContrast: true,
          stopPausesQueue: true,
          queuePaused: true,
          queueReason: 'cancelled',
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': true,
            'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
          }),
        );

        final bar = find.byKey(const ValueKey('queue-dock-paused-bar'));
        expect(bar, findsOneWidget);
        expect(tester.getSize(bar).width, 4);
        final barBox = tester.widget<DecoratedBox>(bar);
        expect(
          (barBox.decoration as BoxDecoration).color,
          const Color(0xFFFBBF24),
        );

        final dock = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('queue-dock')),
        );
        final border = (dock.decoration as BoxDecoration).border as Border;
        expect(border.top.width, 1.5);
        expect(border.top.color, const Color(0xFFFBBF24));

        // High-contrast dark ▶ ready button: #FCD34D bg / #0B0B0C fg / 1.5pt #F59E0B border.
        expect(resumeButtonMaterial(tester).color, const Color(0xFFFCD34D));
        expect(resumeButtonIcon(tester).color, const Color(0xFF0B0B0C));
        final shape = resumeButtonMaterial(tester).shape as CircleBorder;
        expect(shape.side.color, const Color(0xFFF59E0B));
        expect(shape.side.width, 1.5);
      },
    );

    testWidgets(
      'falls back to legacy queue-dock-pause and queue-dock-resume when host omits stop-pauses-queue',
      (tester) async {
        await openSession(
          tester,
          agent: 'devin',
          executionMode: 'devin-print',
          stopPausesQueue: false,
          queuePaused: false,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'status': 'running',
            'executionMode': 'devin-print',
            'stopEnabled': true,
            'turnId': 'turn-1',
          }),
        );

        expect(find.byKey(const ValueKey('queue-dock-pause')), findsOneWidget);
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);
      },
    );
  });

  group('Composer primary 38pt 4-state circle button & tokens', () {
    testWidgets(
      'shows 38pt solid amber ▶ on idle paused queue (light & dark), switches to ↑ while typing and returns in 0ms when cleared',
      (tester) async {
        for (final (brightness, expectedBg, expectedFg) in [
          (Brightness.light, const Color(0xFFB45309), const Color(0xFFFFFFFF)),
          (Brightness.dark, const Color(0xFFF59E0B), const Color(0xFF141008)),
        ]) {
          final env = await openSession(
            tester,
            brightness: brightness,
            stopPausesQueue: true,
            queuePaused: true,
            queueReason: 'cancelled',
            live: LiveState.fromJson({
              ...idleLive(12).json,
              'executionMode': 'claude-managed',
              'sendEnabled': true,
              'schedule': {
                'paused': true,
                'reason': 'cancelled',
                'revision': 3,
              },
            }),
          );

          final resume = find.byKey(const ValueKey('composer-resume'));
          expect(resume, findsOneWidget);
          expect(find.byKey(const ValueKey('composer-send')), findsNothing);
          expect(find.byKey(const ValueKey('composer-stop')), findsNothing);
          expect(
            find.byKey(const ValueKey('composer-resume-guard-ring')),
            findsNothing,
          );
          expect(
            tester.getSize(
              find.descendant(of: resume, matching: find.byType(Material)),
            ),
            const Size(38, 38),
          );
          expect(resumeButtonMaterial(tester).color, expectedBg);
          expect(resumeButtonIcon(tester).color, expectedFg);
          expect(
            tester.widget<ComposerCircleButton>(resume).onPressed,
            isNotNull,
          );

          // Typing switches immediately to ↑ without popping a Slot B resume button.
          await tester.enterText(find.byType(TextField), 'Quick message');
          await tester.pump();
          expect(find.byKey(const ValueKey('composer-send')), findsOneWidget);
          expect(resume, findsNothing);
          expect(
            find.byKey(const ValueKey('session-status-slot-b')),
            findsNothing,
          );

          // Clearing draft returns to ready ▶ in 0ms (no cooling ring).
          await tester.enterText(find.byType(TextField), '');
          await tester.pump();
          expect(resume, findsOneWidget);
          expect(
            find.byKey(const ValueKey('composer-resume-guard-ring')),
            findsNothing,
          );
          expect(
            tester.widget<ComposerCircleButton>(resume).onPressed,
            isNotNull,
          );

          // Tapping ▶ dispatches queue-resume with live.revision (12).
          await tester.tap(resume);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(env.client.dispatched.single, ('queue-resume', 12, 'claude-code'));
        }
      },
    );

    for (final modern in [true, false]) {
      testWidgets(
        'missing provider queue registration with stop-pauses-queue=$modern',
        (tester) async {
          final env = await openSession(
            tester,
            stopPausesQueue: modern,
            omitProviderQueue: true,
            queuePaused: true,
            queueReason: 'cancelled',
          );
          expect(find.byKey(const ValueKey('queue-dock')), findsOneWidget);
          expect(find.byKey(const ValueKey('composer-resume')), findsNothing);
          final dockResume = find.byKey(const ValueKey('queue-dock-resume'));
          if (modern) {
            expect(dockResume, findsNothing);
          } else {
            expect(dockResume, findsOneWidget);
            await tester.tap(dockResume);
            await tester.pump();
            expect(env.client.dispatched, [
              ('queue-resume', 12, 'claude-code'),
            ]);
          }
        },
      );
    }

    Future<void> stopAndResume(
      WidgetTester tester,
      String agent,
      String executionMode, {
      List<String>? actions,
    }) async {
      final env = await openSession(
        tester,
        agent: agent,
        executionMode: executionMode,
        queueOffersPause: actions == null,
        queueActions: actions,
        stopPausesQueue: true,
        queuePaused: false,
        live: LiveState.fromJson({
          ...idleLive(12).json,
          'status': 'running',
          'executionMode': executionMode,
          'sendEnabled': false,
          'stopEnabled': true,
          'turnId': 'turn-$agent-1',
        }),
      );

      expect(find.byKey(const ValueKey('queue-dock')), findsOneWidget);
      expect(find.byKey(const ValueKey('queue-dock-pause')), findsNothing);
      final stop = find.byKey(const ValueKey('composer-stop'));
      expect(stop, findsOneWidget);

      await tester.tap(stop);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(env.client.stopCalls, 1);
      expect(find.byKey(const ValueKey('queue-dock-resume')), findsNothing);
      final resume = find.byKey(const ValueKey('composer-resume'));
      expect(resume, findsOneWidget);
      expect(
        find.byKey(const ValueKey('composer-resume-guard-ring')),
        findsOneWidget,
      );
      expect(tester.widget<ComposerCircleButton>(resume).onPressed, isNull);

      // Rapid double-tap at 200ms and 500ms must be blocked.
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(resume, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(resume, warnIfMissed: false);
      await tester.pump();
      expect(env.client.dispatched, isEmpty);

      // Once 800ms elapses, ▶ unlocks and dispatches queue-resume.
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        find.byKey(const ValueKey('composer-resume-guard-ring')),
        findsNothing,
      );
      expect(tester.widget<ComposerCircleButton>(resume).onPressed, isNotNull);

      await tester.tap(resume);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(env.client.dispatched, [('queue-resume', 13, agent)]);
    }

    testWidgets(
      'codex-managed host queue supports stop -> 800ms guard -> ▶ -> queue-resume',
      (tester) => stopAndResume(tester, 'codex', 'codex-managed'),
    );

    for (final (agent, mode) in const [
      ('codex', 'codex-managed'),
      ('deepseek-harness', 'dsh-follower'),
    ]) {
      testWidgets('shared providerQueueActions for $agent allow one resume', (
        tester,
      ) async {
        final fixture = File(
          'packages/agentkib_client/fixtures/queue-pause-on-person-stop.json',
        );
        final samples = jsonObject(jsonDecode(fixture.readAsStringSync()));
        final actions = jsonObject(samples['providerQueueActions'])[agent];
        expect(actions, contains('resume'));
        expect(actions, isNot(contains('pause')));
        await stopAndResume(
          tester,
          agent,
          mode,
          actions: (actions as List).cast<String>(),
        );
      });
    }

    testWidgets(
      'empty draft Enter in text field never triggers ▶ queue-resume',
      (tester) async {
        final env = await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: true,
          queueReason: 'cancelled',
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': true,
            'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
          }),
        );

        await tester.tap(find.byType(TextField));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.testTextInput.receiveAction(TextInputAction.send);
        await tester.pumpAndSettle();

        expect(env.client.dispatched, isEmpty);
        expect(find.byKey(const ValueKey('composer-resume')), findsOneWidget);
      },
    );

    testWidgets(
      'non-empty attachment with empty text keeps ↑ instead of ▶',
      (tester) async {
        final text = TextEditingController();
        addTearDown(text.dispose);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: ChatComposer(
                sessionKey: 's1',
                text: text,
                hint: 'Message',
                enabled: true,
                attachments: const [
                  ComposerAttachment(
                    label: 'notes.md',
                    icon: Icons.description_outlined,
                  ),
                ],
                onChanged: (_) {},
                showResume: true,
                onResume: () {},
                onSend: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('composer-send')), findsOneWidget);
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);
      },
    );
  });

  group('■ -> ▶ two-layer accidental-tap protection', () {
    testWidgets(
      'guard measures full 800ms from when ▶ actually appears even after slow 1.2s stop response, and blocks hold-through pointer release',
      (tester) async {
        final stopGate = Completer<void>();
        late _P31Client clientRef;
        final env = await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: false,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'status': 'running',
            'executionMode': 'claude-managed',
            'sendEnabled': false,
            'stopEnabled': true,
            'turnId': 'turn-slow-stop',
          }),
          onStopOverride: (ctx) async {
            await stopGate.future;
            clientRef.queuePaused = true;
            clientRef.queueReason = 'cancelled';
            clientRef.state = LiveState.fromJson({
              ...idleLive(13).json,
              'executionMode': 'claude-managed',
              'sendEnabled': true,
              'stopEnabled': false,
              'turnId': null,
              'schedule': {
                'paused': true,
                'reason': 'cancelled',
                'revision': 4,
              },
            });
            return ControlResult.fromJson({
              'accepted': true,
              'requestId': 'stop-slow',
              'live': clientRef.state.json,
            });
          },
        );
        clientRef = env.client;

        // Tap ■ at t=0.
        await tester.tap(find.byKey(const ValueKey('composer-stop')));
        await tester.pump();

        // Wait 1200ms while stop is still in flight.
        await tester.pump(const Duration(milliseconds: 1200));
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);

        // Now stop finishes and ▶ appears for the first time.
        stopGate.complete();
        await tester.pump();
        await tester.pump();

        final resume = find.byKey(const ValueKey('composer-resume'));
        expect(resume, findsOneWidget);
        // Full 800ms cooling must start NOW (soft amber + ring).
        expect(resumeButtonMaterial(tester).color, const Color(0xFFFEF3C7));
        expect(resumeButtonIcon(tester).color, const Color(0xFFB45309));
        expect(
          find.byKey(const ValueKey('composer-resume-guard-ring')),
          findsOneWidget,
        );

        // Layer 2: press down at 400ms (during cooling), hold past 800ms, lift at 900ms.
        await tester.pump(const Duration(milliseconds: 400));
        final held = await tester.startGesture(tester.getCenter(resume));
        await tester.pump(const Duration(milliseconds: 500));
        // Cooling ended while finger was still down.
        expect(resumeButtonMaterial(tester).color, const Color(0xFFB45309));
        await held.up();
        await tester.pumpAndSettle();
        expect(env.client.dispatched, isEmpty);

        // A fresh tap after cooling succeeds.
        await tester.tap(resume);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(env.client.dispatched.single.$1, 'queue-resume');
      },
    );

    testWidgets(
      'reduced motion omits outer ring animation while still enforcing full 800ms lock',
      (tester) async {
        final env = await openSession(
          tester,
          disableAnimations: true,
          stopPausesQueue: true,
          queuePaused: false,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'status': 'running',
            'executionMode': 'claude-managed',
            'sendEnabled': false,
            'stopEnabled': true,
            'turnId': 'turn-rm',
          }),
        );

        await tester.tap(find.byKey(const ValueKey('composer-stop')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final resume = find.byKey(const ValueKey('composer-resume'));
        expect(resume, findsOneWidget);
        expect(
          find.byKey(const ValueKey('composer-resume-guard-ring')),
          findsNothing,
        );
        expect(resumeButtonMaterial(tester).color, const Color(0xFFFEF3C7));
        expect(tester.widget<ComposerCircleButton>(resume).onPressed, isNull);

        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.widget<ComposerCircleButton>(resume).onPressed, isNull);

        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.widget<ComposerCircleButton>(resume).onPressed, isNotNull);
        expect(resumeButtonMaterial(tester).color, const Color(0xFFB45309));

        await tester.tap(resume);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(env.client.dispatched.single.$1, 'queue-resume');
      },
    );

    testWidgets(
      'keyboard repeat on ■ is ignored and switching session clears active cooling immediately',
      (tester) async {
        var stopCount = 0;
        var resumeCount = 0;
        final text = TextEditingController();
        addTearDown(text.dispose);

        Widget buildComposer({
          required String sessionKey,
          required bool showStop,
          required bool showResume,
        }) => MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: ChatComposer(
              sessionKey: sessionKey,
              text: text,
              hint: 'Message',
              enabled: true,
              attachments: const [],
              onChanged: (_) {},
              showStop: showStop,
              onStop: () => stopCount++,
              showResume: showResume,
              onResume: () => resumeCount++,
            ),
          ),
        );

        await tester.pumpWidget(
          buildComposer(sessionKey: 's1', showStop: true, showResume: false),
        );
        await tester.pump();

        // Focus stop button and send Space + KeyRepeatEvent.
        final stopButton = tester.widget<ComposerCircleButton>(
          find.byKey(const ValueKey('composer-stop')),
        );
        stopButton.focusNode!.requestFocus();
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(stopCount, 1);

        // Transition to ▶ -> starts 800ms cooling while Space is still held.
        await tester.pumpWidget(
          buildComposer(sessionKey: 's1', showStop: false, showResume: true),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('composer-resume-guard-ring')),
          findsOneWidget,
        );
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(resumeCount, 0);

        // Switching to session s2 immediately clears cooling (0ms ready).
        await tester.pumpWidget(
          buildComposer(sessionKey: 's2', showStop: false, showResume: true),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('composer-resume-guard-ring')),
          findsNothing,
        );
        await tester.tap(find.byKey(const ValueKey('composer-resume')));
        await tester.pump();
        expect(resumeCount, 1);
      },
    );
  });

  group('Slot B deduplication & native / quota-continuation boundaries', () {
    testWidgets(
      'special pause reasons show reason-only Slot B without duplicate Resume button, even while typing',
      (tester) async {
        for (final (reason, expectedLabel) in [
          ('devin-login-required', '未登录'),
          ('usage-limit', '用量受限'),
        ]) {
          await openSession(
            tester,
            stopPausesQueue: true,
            queuePaused: true,
            queueReason: reason,
            live: LiveState.fromJson({
              ...idleLive(12).json,
              'executionMode': 'claude-managed',
              'sendEnabled': true,
              'schedule': {'paused': true, 'reason': reason, 'revision': 3},
            }),
          );

          expect(
            find.byKey(const ValueKey('session-status-slot-b')),
            findsOneWidget,
          );
          expect(find.text(expectedLabel), findsOneWidget);
          expect(
            find.byKey(const ValueKey('slot-b-queue-resume')),
            findsNothing,
          );
          expect(find.byKey(const ValueKey('composer-resume')), findsOneWidget);

          // Typing switches composer to ↑; Slot B must NOT pop out a Resume button.
          await tester.enterText(find.byType(TextField), 'Manual follow-up');
          await tester.pump();
          expect(find.byKey(const ValueKey('composer-send')), findsOneWidget);
          expect(
            find.byKey(const ValueKey('slot-b-queue-resume')),
            findsNothing,
          );
          expect(find.text(expectedLabel), findsOneWidget);
        }
      },
    );

    testWidgets(
      'when composer is replaced by readOnly or writerRestart, Slot B keeps the sole Resume button',
      (tester) async {
        // 1) Read-only permission (send: false, advancedControl: true) replaces composer.
        final readOnlyEnv = await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: true,
          queueReason: 'cancelled',
          deviceOverrides: {'send': false, 'advancedControl': true},
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': false,
            'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
          }),
        );

        expect(find.byType(ChatComposer), findsNothing);
        expect(find.byKey(const ValueKey('composer-read-only')), findsOneWidget);
        expect(find.byKey(const ValueKey('queue-dock-resume')), findsNothing);
        final slotResume = find.byKey(const ValueKey('slot-b-queue-resume'));
        expect(slotResume, findsOneWidget);

        await tester.tap(slotResume);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(readOnlyEnv.client.dispatched.single.$1, 'queue-resume');

        // 2) Writer restart lock replaces composer.
        await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: true,
          queueReason: 'cancelled',
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'status': 'outcome-unknown',
            'sendEnabled': false,
            'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
          }),
        );

        expect(find.byType(ChatComposer), findsNothing);
        expect(
          find.byKey(const ValueKey('composer-writer-lock')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('slot-b-queue-resume')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'native queues without queue-resume and armed usage-limit continueAt never show ▶',
      (tester) async {
        // 1) Codex native follower
        await openSession(
          tester,
          agent: 'codex',
          executionMode: 'codex-follower',
          stopPausesQueue: false,
          queueOffersResume: false,
          queueOffersPause: false,
          queuePaused: true,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'codex-follower',
            'sendEnabled': true,
          }),
        );
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);
        final codexSend = find.byKey(const ValueKey('composer-send'));
        expect(codexSend, findsOneWidget);
        expect(tester.widget<ComposerCircleButton>(codexSend).onPressed, isNull);

        // 2) DSH native follower without queue-resume
        await openSession(
          tester,
          agent: 'deepseek-harness',
          executionMode: 'dsh-follower',
          stopPausesQueue: false,
          queueOffersResume: false,
          queueOffersPause: false,
          queuePaused: true,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'dsh-follower',
            'sendEnabled': true,
          }),
        );
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);

        // 3) Claude terminal bridge without queue-resume
        await openSession(
          tester,
          agent: 'claude-code',
          executionMode: 'claude-follower',
          stopPausesQueue: false,
          queueOffersResume: false,
          queueOffersPause: false,
          queuePaused: true,
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-follower',
            'executionLocation': 'terminal',
            'sendEnabled': true,
          }),
        );
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);

        // 4) Armed usage-limit auto continuation (continueAt != null) on B1 host
        final continueAt = DateTime.now()
            .add(const Duration(hours: 2))
            .millisecondsSinceEpoch;
        await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: true,
          queueReason: 'usage-limit',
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
            'schedule': {'paused': true, 'reason': 'usage-limit', 'revision': 3},
          }),
        );
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);
        expect(find.byKey(const ValueKey('slot-b-queue-resume')), findsNothing);
        expect(
          find.byKey(const ValueKey('queue-dock-paused-bar')),
          findsOneWidget,
        );
        // Empty draft stays disabled ↑.
        final disabledSend = find.byKey(const ValueKey('composer-send'));
        expect(disabledSend, findsOneWidget);
        expect(
          tester.widget<ComposerCircleButton>(disabledSend).onPressed,
          isNull,
        );

        // 5) unconfirmedHostQueue (stop-pauses-queue: true, queue-resume: false)
        await openSession(
          tester,
          agent: 'codex',
          executionMode: 'codex-managed',
          stopPausesQueue: true,
          queueResumeAvailable: false,
          queuePaused: true,
          queueReason: 'control-outcome-unconfirmed',
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'codex-managed',
            'sendEnabled': true,
          }),
        );
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);
        expect(find.byKey(const ValueKey('queue-dock-resume')), findsNothing);
        expect(
          find.byKey(const ValueKey('queue-dock-paused-bar')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<ComposerCircleButton>(
                find.byKey(const ValueKey('composer-send')),
              )
              .onPressed,
          isNull,
        );
      },
    );

    testWidgets(
      'resume failure shows four-language reason-only Slot B without duplicate button when composer is visible',
      (tester) async {
        for (final (locale, expectedFailed, expectedResumeLabel) in const [
          (Locale('zh'), '恢复失败', '恢复队列'),
          (
            Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
            '恢復失敗',
            '恢復佇列',
          ),
          (Locale('ja'), '再開失敗', 'キューを再開'),
          (Locale('en'), 'Resume failed', 'Resume queue'),
        ]) {
          final env = await openSession(
            tester,
            locale: locale,
            stopPausesQueue: true,
            queuePaused: true,
            queueReason: 'cancelled',
            live: LiveState.fromJson({
              ...idleLive(12).json,
              'executionMode': 'claude-managed',
              'sendEnabled': true,
              'schedule': {
                'paused': true,
                'reason': 'cancelled',
                'revision': 3,
              },
            }),
          );
          env.client.resumeShouldFail = true;

          final resume = find.byKey(const ValueKey('composer-resume'));
          expect(
            tester.widget<ComposerCircleButton>(resume).semanticLabel,
            expectedResumeLabel,
          );
          await tester.tap(resume);
          await tester.pumpAndSettle();

          expect(find.text(expectedFailed), findsOneWidget);
          expect(
            find.byKey(const ValueKey('slot-b-queue-resume')),
            findsNothing,
          );
        }
      },
    );

    testWidgets(
      'in-flight queue-resume stays quiet under 300ms, shows in-place spinner after 300ms, and blocks re-entry',
      (tester) async {
        final gate = Completer<ControlResult>();
        final env = await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: true,
          queueReason: 'cancelled',
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': true,
            'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
          }),
          onSessionAction: (action, ctx) => gate.future,
        );

        final resume = find.byKey(const ValueKey('composer-resume'));
        await tester.tap(resume);
        await tester.pump();
        expect(env.client.dispatched, hasLength(1));
        expect(tester.widget<ComposerCircleButton>(resume).onPressed, isNull);
        expect(tester.widget<ComposerCircleButton>(resume).loading, isFalse);

        // Second tap while in-flight is ignored.
        await tester.tap(resume, warnIfMissed: false);
        await tester.pump(const Duration(milliseconds: 250));
        expect(env.client.dispatched, hasLength(1));
        expect(tester.widget<ComposerCircleButton>(resume).loading, isFalse);

        // At >= 300ms, shows in-place spinner on the same amber button.
        await tester.pump(const Duration(milliseconds: 60));
        expect(tester.widget<ComposerCircleButton>(resume).loading, isTrue);

        gate.complete(
          ControlResult.fromJson({
            'accepted': true,
            'requestId': 'req-1',
            'live': idleLive(13).merge({'executionMode': 'claude-managed'}).json,
          }),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
      },
    );

    testWidgets(
      'stopping an empty queue clears armed guard so a later system pause opens ▶ in 0ms',
      (tester) async {
        final env = await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: false,
          queueItems: const [],
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'status': 'running',
            'executionMode': 'claude-managed',
            'sendEnabled': false,
            'stopEnabled': true,
            'turnId': 'turn-empty-queue',
          }),
        );

        await tester.tap(find.byKey(const ValueKey('composer-stop')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);

        // Later a system pause happens with queued items (not from clicking ■).
        env.client.queueItems = const [
          {'id': 'q1', 'text': 'Queued later', 'status': 'pending'},
        ];
        env.client.queuePaused = true;
        env.client.queueReason = 'usage-limit';
        env.client.state = LiveState.fromJson({
          ...idleLive(14).json,
          'executionMode': 'claude-managed',
          'sendEnabled': true,
          'schedule': {'paused': true, 'reason': 'usage-limit', 'revision': 5},
        });
        final event = SessionStreamEvent.fromJson({
          'protocolVersion': 2,
          'subscriptionId': 'subscription',
          'sessionId': 'session-test',
          'runtimeBootId': 'boot-test',
          'epoch': 'epoch',
          'seq': 14,
          'cursor': '14',
          'type': 'invalidate',
          'payload': {
            'domains': ['queue'],
          },
        });
        env.client.updates.add(
          ConversationUpdate(
            state: ConversationState(
              sessionId: 'session-test',
              live: env.client.state,
              ready: true,
              seq: 14,
              cursor: '14',
            ),
            event: HostEvent(type: 'session-event', data: event.json),
            connected: true,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final resume = find.byKey(const ValueKey('composer-resume'));
        expect(resume, findsOneWidget);
        // 0ms ready (no cooling guard!).
        expect(
          find.byKey(const ValueKey('composer-resume-guard-ring')),
          findsNothing,
        );
        expect(tester.widget<ComposerCircleButton>(resume).onPressed, isNotNull);
      },
    );

    testWidgets(
      'resume button exposes SemanticsAction.tap only when ready, dispatches on 48pt outer ring tap, and keeps 38pt visual diameter',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          // 1) Post-stop 800ms cooling: SemanticsAction.tap MUST be false while
          //    cooling, then become true after 800ms and invoke queue-resume.
          final coolingEnv = await openSession(
            tester,
            stopPausesQueue: true,
            queuePaused: false,
            live: LiveState.fromJson({
              ...idleLive(12).json,
              'status': 'running',
              'executionMode': 'claude-managed',
              'sendEnabled': false,
              'stopEnabled': true,
              'turnId': 'turn-sem-guard',
            }),
          );

          await tester.tap(find.byKey(const ValueKey('composer-stop')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          final resumeFinder = find.byKey(const ValueKey('composer-resume'));
          expect(resumeFinder, findsOneWidget);
          final coolingNode = tester.getSemantics(resumeFinder);
          expect(coolingNode.label, '恢复队列');
          expect(
            coolingNode.getSemanticsData().hasAction(SemanticsAction.tap),
            isFalse,
          );

          // Advance past 800ms cooling -> SemanticsAction.tap becomes true and
          // activates the guarded resume callback.
          await tester.pump(const Duration(milliseconds: 800));
          await tester.pump();
          final readyNode = tester.getSemantics(resumeFinder);
          expect(
            readyNode.getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
          );

          tester.semantics.tap(find.semantics.byLabel('恢复队列'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(coolingEnv.client.dispatched.single.$1, 'queue-resume');

          // 2) Full 48×48pt outer hit area dispatches queue-resume even outside
          //    the 38pt visual circle, while the visual circle stays 38×38pt.
          final outerEnv = await openSession(
            tester,
            stopPausesQueue: true,
            queuePaused: true,
            queueReason: 'cancelled',
            live: LiveState.fromJson({
              ...idleLive(12).json,
              'executionMode': 'claude-managed',
              'sendEnabled': true,
              'schedule': {
                'paused': true,
                'reason': 'cancelled',
                'revision': 3,
              },
            }),
          );
          final outerResume = find.byKey(const ValueKey('composer-resume'));
          final outerRect = tester.getRect(outerResume);
          expect(outerRect.size, const Size(48, 48));

          final visualCircle = find.descendant(
            of: outerResume,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Material &&
                  widget.shape is CircleBorder &&
                  widget.type != MaterialType.transparency,
            ),
          );
          expect(visualCircle, findsOneWidget);
          expect(tester.getSize(visualCircle), const Size(38, 38));

          // Tap 21pt right of center (inside 48pt box, outside 19pt visual radius).
          await tester.tapAt(outerRect.center + const Offset(21, 0));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(outerEnv.client.dispatched.single.$1, 'queue-resume');

          // 3) Disabled resume button exposes no SemanticsAction.tap.
          final text = TextEditingController();
          addTearDown(text.dispose);
          await tester.pumpWidget(
            MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              home: Scaffold(
                body: ChatComposer(
                  text: text,
                  hint: 'Message',
                  enabled: true,
                  attachments: const [],
                  onChanged: (_) {},
                  showResume: true,
                  onResume: null,
                ),
              ),
            ),
          );
          await tester.pump();
          final disabledNode = tester.getSemantics(
            find.byKey(const ValueKey('composer-resume')),
          );
          expect(
            disabledNode.getSemanticsData().hasAction(SemanticsAction.tap),
            isFalse,
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'ordinary paused session hides ▶ when pending queue is unverified (read error or no snapshot), preserves read retry and scheduled-input-unconfirmed exception',
      (tester) async {
        // 1) Queue read throws while schedule says paused + queue-resume
        //    available -> hasPendingQueue is null -> MUST NOT show ▶, while
        //    keeping inline retry; retrying with pending items shows ▶.
        var failQueueRead = true;
        await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: true,
          queueReason: 'user-paused',
          queueItems: const [
            {'id': 'q1', 'text': 'Confirmed queued item', 'status': 'pending'},
          ],
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': true,
            'schedule': {
              'paused': true,
              'reason': 'user-paused',
              'revision': 3,
            },
          }),
          onQueueOverride: () async {
            if (failQueueRead) {
              throw const ApiException('operation_busy', statusCode: 409);
            }
            return SessionQueue.fromJson({
              'sessionId': 'session-test',
              'paused': true,
              'requiresResume': true,
              'reason': 'user-paused',
              'data': const [
                {
                  'id': 'q1',
                  'text': 'Confirmed queued item',
                  'status': 'pending',
                },
              ],
            });
          },
        );

        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);
        expect(find.byKey(const ValueKey('queue-dock-retry')), findsOneWidget);

        // Retrying queue read succeeds with a confirmed pending item -> ▶ appears.
        failQueueRead = false;
        await tester.tap(find.byKey(const ValueKey('queue-dock-retry')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('composer-resume')), findsOneWidget);

        // 2) No snapshot yet (in-flight read) -> MUST NOT show ▶ prematurely.
        final holdQueue = Completer<SessionQueue>();
        await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: true,
          queueReason: 'user-paused',
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': true,
            'schedule': {
              'paused': true,
              'reason': 'user-paused',
              'revision': 3,
            },
          }),
          onQueueOverride: () => holdQueue.future,
        );
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);
        holdQueue.complete(
          SessionQueue.fromJson({
            'sessionId': 'session-test',
            'paused': true,
            'requiresResume': true,
            'reason': 'user-paused',
            'data': const <Object?>[],
          }),
        );
        await tester.pumpAndSettle();
        // Confirmed empty queue also keeps ▶ hidden.
        expect(find.byKey(const ValueKey('composer-resume')), findsNothing);

        // 3) Explicit exception: scheduled-input-unconfirmed STILL shows ▶ even
        //    when queue read fails (hasPendingQueue == null) or queue is empty.
        await openSession(
          tester,
          stopPausesQueue: true,
          queuePaused: true,
          queueReason: 'scheduled-input-unconfirmed',
          live: LiveState.fromJson({
            ...idleLive(12).json,
            'executionMode': 'claude-managed',
            'sendEnabled': true,
            'schedule': {
              'paused': true,
              'reason': 'scheduled-input-unconfirmed',
              'revision': 3,
            },
          }),
          onQueueOverride: () async =>
              throw const ApiException('operation_busy', statusCode: 409),
        );
        expect(find.byKey(const ValueKey('composer-resume')), findsOneWidget);
      },
    );

    testWidgets(
      'real ConversationScreen running ↑ aligns tooltip, semantics, and tap action across all four locales',
      (tester) async {
        final runningLive = LiveState.fromJson({
          ...idleLive(12).json,
          'executionMode': 'claude-managed',
          'status': 'running',
          'turnId': 'turn-running',
          'sendEnabled': false,
          'stopEnabled': true,
        });

        for (final (
              locale,
              expectedQueue,
              expectedSteer,
              expectedSend,
            ) in const [
              (Locale('zh'), '加入队列', '追加到当前轮次', '发送'),
              (
                Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
                '加入佇列',
                '追加到目前輪次',
                '傳送',
              ),
              (Locale('ja'), 'キューに追加', '現在のターンに追加', '送信'),
              (Locale('en'), 'Queue', 'Steer', 'Send'),
            ]) {
          // 1) Running with preference = steer -> tooltip, semantics, and tap all steer.
          final steerEnv = await openSession(
            tester,
            locale: locale,
            steerAvailable: true,
            queueAddAvailable: true,
            sendWhileRunning: 'steer',
            live: runningLive,
          );
          await tester.enterText(find.byType(TextField), 'Steer draft');
          await tester.pump();
          final steerSend = find.byKey(const ValueKey('composer-send'));
          final steerTooltip = tester.widget<Tooltip>(
            find.ancestor(of: steerSend, matching: find.byType(Tooltip)),
          );
          final steerButton = tester.widget<ComposerCircleButton>(steerSend);
          expect(steerTooltip.message, expectedSteer, reason: '$locale steer');
          expect(
            steerTooltip.triggerMode,
            TooltipTriggerMode.manual,
            reason: '$locale steer keeps long-press menu',
          );
          expect(
            steerButton.semanticLabel,
            expectedSteer,
            reason: '$locale steer semantics',
          );
          final steerSemantics = tester.ensureSemantics();
          try {
            expect(
              tester.getSemantics(steerSend).label,
              expectedSteer,
              reason: '$locale steer SemanticsNode label',
            );
          } finally {
            steerSemantics.dispose();
          }
          await tester.tap(steerSend);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(
            steerEnv.client.dispatched.map((e) => e.$1).toList(),
            ['steer'],
            reason: '$locale steer tap dispatches steer',
          );

          // 2) Running with preference = queue -> tooltip, semantics, and tap all queue-add.
          final queueEnv = await openSession(
            tester,
            locale: locale,
            steerAvailable: true,
            queueAddAvailable: true,
            sendWhileRunning: 'queue',
            live: runningLive,
          );
          await tester.enterText(find.byType(TextField), 'Queue draft');
          await tester.pump();
          final queueSend = find.byKey(const ValueKey('composer-send'));
          final queueTooltip = tester.widget<Tooltip>(
            find.ancestor(of: queueSend, matching: find.byType(Tooltip)),
          );
          final queueButton = tester.widget<ComposerCircleButton>(queueSend);
          expect(queueTooltip.message, expectedQueue, reason: '$locale queue');
          expect(
            queueTooltip.triggerMode,
            TooltipTriggerMode.manual,
            reason: '$locale queue keeps long-press menu',
          );
          expect(
            queueButton.semanticLabel,
            expectedQueue,
            reason: '$locale queue semantics',
          );
          final queueSemantics = tester.ensureSemantics();
          try {
            expect(
              tester.getSemantics(queueSend).label,
              expectedQueue,
              reason: '$locale queue SemanticsNode label',
            );
          } finally {
            queueSemantics.dispose();
          }
          await tester.tap(queueSend);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(
            queueEnv.client.dispatched.map((e) => e.$1).toList(),
            ['queue-add'],
            reason: '$locale queue tap dispatches queue-add',
          );

          // 3) Idle with draft -> tooltip and semantics fall back to localized s.send.
          await openSession(
            tester,
            locale: locale,
            steerAvailable: true,
            queueAddAvailable: true,
            sendWhileRunning: 'steer',
          );
          await tester.enterText(find.byType(TextField), 'Idle draft');
          await tester.pump();
          final idleSend = find.byKey(const ValueKey('composer-send'));
          final idleTooltip = tester.widget<Tooltip>(
            find.ancestor(of: idleSend, matching: find.byType(Tooltip)),
          );
          expect(idleTooltip.message, expectedSend, reason: '$locale idle');
          expect(
            tester.widget<ComposerCircleButton>(idleSend).semanticLabel,
            expectedSend,
            reason: '$locale idle semantics',
          );
        }
      },
    );

    testWidgets(
      'real ConversationScreen menu fallback matches tooltip, semantics, and tap action when preferred running action is unavailable',
      (tester) async {
        final runningLive = LiveState.fromJson({
          ...idleLive(12).json,
          'executionMode': 'claude-managed',
          'status': 'running',
          'turnId': 'turn-running',
          'sendEnabled': false,
          'stopEnabled': true,
        });

        // 1) Device prefers steer, host only offers queue-add (steer absent):
        //    tapping opens the draft actions menu instead of directly queuing,
        //    so tooltip and semantics must advertise draftActions, not Queue.
        for (final (locale, expectedDraftActions) in const [
          (Locale('zh'), '消息操作'),
          (Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '訊息操作'),
          (Locale('ja'), 'メッセージ操作'),
          (Locale('en'), 'Message actions'),
        ]) {
          final s = lookupAppLocalizations(locale);
          final env = await openSession(
            tester,
            locale: locale,
            steerAvailable: null,
            queueAddAvailable: true,
            sendWhileRunning: 'steer',
            live: runningLive,
          );
          await tester.enterText(find.byType(TextField), 'Needs fallback menu');
          await tester.pump();

          final send = find.byKey(const ValueKey('composer-send'));
          final tooltip = tester.widget<Tooltip>(
            find.ancestor(of: send, matching: find.byType(Tooltip)),
          );
          final button = tester.widget<ComposerCircleButton>(send);
          expect(
            tooltip.message,
            expectedDraftActions,
            reason: '$locale prefer steer + queue-only tooltip',
          );
          expect(
            button.semanticLabel,
            expectedDraftActions,
            reason: '$locale prefer steer + queue-only semantics',
          );
          final semantics = tester.ensureSemantics();
          try {
            expect(
              tester.getSemantics(send).label,
              expectedDraftActions,
              reason: '$locale prefer steer + queue-only SemanticsNode label',
            );
          } finally {
            semantics.dispose();
          }

          await tester.tap(send);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          expect(
            env.client.dispatched,
            isEmpty,
            reason: '$locale tap opens menu before queuing',
          );
          expect(find.text(s.queueAdd), findsOneWidget);

          await tester.tap(find.text(s.queueAdd));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(
            env.client.dispatched.map((e) => e.$1).toList(),
            ['queue-add'],
            reason: '$locale choosing queue in menu dispatches queue-add',
          );
        }

        // 2) Device prefers queue, host only offers steer (queue-add absent):
        //    tapping also opens the draft actions menu, so tooltip and semantics
        //    must advertise draftActions, not Send.
        final en = lookupAppLocalizations(const Locale('en'));
        final reverseEnv = await openSession(
          tester,
          locale: const Locale('en'),
          steerAvailable: true,
          queueAddAvailable: null,
          sendWhileRunning: 'queue',
          live: runningLive,
        );
        await tester.enterText(find.byType(TextField), 'Steer-only fallback');
        await tester.pump();

        final reverseSend = find.byKey(const ValueKey('composer-send'));
        final reverseTooltip = tester.widget<Tooltip>(
          find.ancestor(of: reverseSend, matching: find.byType(Tooltip)),
        );
        expect(reverseTooltip.message, en.draftActions);
        expect(
          tester.widget<ComposerCircleButton>(reverseSend).semanticLabel,
          en.draftActions,
        );

        await tester.tap(reverseSend);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(reverseEnv.client.dispatched, isEmpty);
        expect(find.text(en.steer), findsOneWidget);

        await tester.tap(find.text(en.steer));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(reverseEnv.client.dispatched.map((e) => e.$1).toList(), [
          'steer',
        ]);

        // 3) Declared-unavailable steer (`steer: {available: false}`) with
        //    queue-add available behaves identically to absent steer when
        //    device prefers steer, and flipping preference live to queue
        //    updates tooltip/semantics/action immediately without remounting.
        SharedPreferences.setMockInitialValues({});
        final livePrefs = Preferences()..sendWhileRunning = 'steer';
        final toggleEnv = await openSession(
          tester,
          locale: const Locale('zh'),
          steerAvailable: false,
          queueAddAvailable: true,
          preferences: livePrefs,
          live: runningLive,
        );
        await tester.enterText(find.byType(TextField), 'Toggle pref live');
        await tester.pump();
        final toggleSend = find.byKey(const ValueKey('composer-send'));
        expect(
          tester
              .widget<Tooltip>(
                find.ancestor(of: toggleSend, matching: find.byType(Tooltip)),
              )
              .message,
          '消息操作',
        );
        expect(
          tester.widget<ComposerCircleButton>(toggleSend).semanticLabel,
          '消息操作',
        );

        await livePrefs.update(sendWhileRunning: 'queue');
        await tester.pump();
        expect(
          tester
              .widget<Tooltip>(
                find.ancestor(of: toggleSend, matching: find.byType(Tooltip)),
              )
              .message,
          '加入队列',
        );
        expect(
          tester.widget<ComposerCircleButton>(toggleSend).semanticLabel,
          '加入队列',
        );
        await tester.tap(toggleSend);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(toggleEnv.client.dispatched.map((e) => e.$1).toList(), [
          'queue-add',
        ]);
      },
    );
  });

  group('Slot B fallback queue-resume generation guard & semantics', () {
    final slotResume = find.byKey(const ValueKey('slot-b-queue-resume'));

    Future<_P31Client> openReplacedSlotSession(
      WidgetTester tester, {
      required String scenario,
      Future<ControlResult> Function(String action, ControlContext context)?
      onSessionAction,
    }) async {
      final isCodex = scenario == 'codex-readonly';
      final isWriterLock = scenario == 'claude-writer-lock';
      final env = await openSession(
        tester,
        agent: isCodex ? 'codex' : 'claude-code',
        executionMode: isCodex ? 'codex-managed' : 'claude-managed',
        stopPausesQueue: true,
        queuePaused: true,
        queueReason: 'cancelled',
        deviceOverrides: isWriterLock
            ? null
            : const {'send': false, 'advancedControl': true},
        onSessionAction: onSessionAction,
        live: LiveState.fromJson({
          ...idleLive(12).json,
          'executionMode': isCodex ? 'codex-managed' : 'claude-managed',
          if (isWriterLock) 'status': 'outcome-unknown',
          'sendEnabled': false,
          if (!isCodex)
            'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
        }),
      );
      expect(find.byType(ChatComposer), findsNothing);
      expect(find.byKey(const ValueKey('queue-dock-resume')), findsNothing);
      expect(slotResume, findsOneWidget);
      return env.client;
    }

    void setBatch1Ended(_P31Client client, {required bool withSchedule}) {
      client.queueItems = [];
      client.queuePaused = false;
      client.queueReason = null;
      client.state = client.state.merge({
        'revision': 13,
        if (withSchedule)
          'schedule': {'paused': false, 'reason': null, 'revision': 4},
      });
    }

    void setBatch2Paused(_P31Client client, {required bool withSchedule}) {
      client.queueItems = [
        {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
      ];
      client.queuePaused = true;
      client.queueReason = 'cancelled';
      client.state = client.state.merge({
        'revision': 14,
        if (withSchedule)
          'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 5},
      });
    }

    for (final scenario in [
      'claude-readonly',
      'claude-writer-lock',
      'codex-readonly',
    ]) {
      final isCodex = scenario == 'codex-readonly';
      final withSchedule = !isCodex;
      final expectedAgent = isCodex ? 'codex' : 'claude-code';

      for (final useReady in [true, false]) {
        final driver = useReady ? 'session-ready' : 'state + invalidate(queue)';
        void pushUpdate(_P31Client client) {
          if (useReady) {
            client.ready();
          } else {
            client.emitState();
            client.invalidateQueue();
          }
        }

        for (final timing in ['held-at-12', 'down-after-13', 'down-after-14']) {
          for (final paintBeforeUp in [false, true]) {
            testWidgets(
              'Slot B blocks stale pointer across pause batches '
              '($scenario, $driver, $timing, paintBeforeUp: $paintBeforeUp)',
              (tester) async {
                final client = await openReplacedSlotSession(
                  tester,
                  scenario: scenario,
                );
                final pos = tester.getCenter(slotResume);
                TestGesture? finger;

                if (timing == 'held-at-12') {
                  finger = await tester.startGesture(pos);
                  await tester.pump(const Duration(milliseconds: 80));
                }

                // Revision 13 confirms batch 1 ended without painting a frame.
                setBatch1Ended(client, withSchedule: withSchedule);
                pushUpdate(client);
                await tester.idle();

                if (timing == 'down-after-13') {
                  final controls = tester
                      .widget<QueueDock>(find.byType(QueueDock))
                      .controls;
                  expect(controls.queuePauseEnded, isTrue);
                  expect(controls.isQueueResumable, isFalse);
                  expect(find.text('First queued item'), findsOneWidget);
                  expect(find.text('New item'), findsNothing);
                  finger = await tester.startGesture(pos);
                }

                // Revision 14 starts a brand-new pause batch with same reason.
                setBatch2Paused(client, withSchedule: withSchedule);
                pushUpdate(client);
                await tester.idle();

                if (timing == 'down-after-14') {
                  expect(find.text('First queued item'), findsOneWidget);
                  expect(find.text('New item'), findsNothing);
                  finger = await tester.startGesture(pos);
                }

                if (paintBeforeUp) {
                  await tester.pump(const Duration(milliseconds: 16));
                  await tester.pump(const Duration(milliseconds: 120));
                  expect(find.text('New item'), findsOneWidget);
                  expect(find.text('First queued item'), findsNothing);
                } else {
                  expect(find.text('First queued item'), findsOneWidget);
                  expect(find.text('New item'), findsNothing);
                }

                await finger!.up();
                await tester.idle();
                expect(client.dispatched, isEmpty);

                // Once batch 2 is painted, a fresh tap resumes revision 14 once.
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 50));
                expect(find.text('New item'), findsOneWidget);
                await tester.tap(slotResume);
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 50));
                expect(client.dispatched, [('queue-resume', 14, expectedAgent)]);
              },
            );
          }
        }

        for (final mode in ['enter', 'numpadEnter', 'space', 'semantics']) {
          testWidgets(
            'Slot B blocks stale $mode activation before repaint and allows '
            'fresh activation after repaint ($scenario, $driver)',
            (tester) async {
              final client = await openReplacedSlotSession(
                tester,
                scenario: scenario,
              );
              final focusNode = tester.widget<InkWell>(slotResume).focusNode;
              expect(focusNode, isNotNull);
              focusNode!.requestFocus();
              await tester.pump();

              setBatch1Ended(client, withSchedule: withSchedule);
              pushUpdate(client);
              await tester.idle();

              setBatch2Paused(client, withSchedule: withSchedule);
              pushUpdate(client);
              await tester.idle();

              expect(find.text('First queued item'), findsOneWidget);
              expect(find.text('New item'), findsNothing);

              Future<void> activate() async {
                if (mode == 'enter') {
                  await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
                  await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
                } else if (mode == 'numpadEnter') {
                  await tester.sendKeyDownEvent(LogicalKeyboardKey.numpadEnter);
                  await tester.sendKeyUpEvent(LogicalKeyboardKey.numpadEnter);
                } else if (mode == 'space') {
                  await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
                  await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
                } else {
                  final handle = tester.ensureSemantics();
                  try {
                    final node = tester.getSemantics(slotResume);
                    tester.semantics.tap(find.semantics.byLabel(node.label));
                  } finally {
                    handle.dispose();
                  }
                }
              }

              await activate();
              await tester.idle();
              expect(client.dispatched, isEmpty);

              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(find.text('New item'), findsOneWidget);
              tester.widget<InkWell>(slotResume).focusNode!.requestFocus();
              await tester.pump();

              await activate();
              await tester.idle();
              await tester.pump(const Duration(milliseconds: 50));
              expect(client.dispatched, [('queue-resume', 14, expectedAgent)]);
            },
          );
        }

        testWidgets(
          'Slot B allows same-batch revision bump on held pointer and fresh '
          'tap ($scenario, $driver)',
          (tester) async {
            final client = await openReplacedSlotSession(
              tester,
              scenario: scenario,
            );
            final finger = await tester.startGesture(
              tester.getCenter(slotResume),
            );
            await tester.pump(const Duration(milliseconds: 80));

            client.state = client.state.merge({'revision': 14});
            pushUpdate(client);
            await tester.idle();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));

            await finger.up();
            await tester.idle();
            await tester.pump(const Duration(milliseconds: 50));
            expect(client.dispatched, [('queue-resume', 14, expectedAgent)]);
          },
        );
      }
    }

    for (final scenario in ['claude-readonly', 'claude-writer-lock']) {
      testWidgets(
        'Slot B resume exposes an independent button SemanticsNode with tap '
        'when enabled and removes tap while busy ($scenario)',
        (tester) async {
          final gate = Completer<ControlResult>();
          final client = await openReplacedSlotSession(
            tester,
            scenario: scenario,
            onSessionAction: (action, _) {
              if (action == 'queue-resume') return gate.future;
              throw StateError('unexpected action $action');
            },
          );
          final semantics = tester.ensureSemantics();
          try {
            final node = tester.getSemantics(slotResume);
            final data = node.getSemanticsData();
            expect(node.label, '恢复');
            expect(data.flagsCollection.isButton, isTrue);
            expect(data.flagsCollection.isEnabled, Tristate.isTrue);
            expect(data.flagsCollection.isLiveRegion, isFalse);
            expect(data.hasAction(SemanticsAction.tap), isTrue);

            tester.semantics.tap(find.semantics.byLabel(node.label));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(client.dispatched, [('queue-resume', 12, 'claude-code')]);

            // While resuming is in-flight, the button is disabled and exposes
            // no SemanticsAction.tap.
            final busyNode = tester.getSemantics(slotResume);
            final busyData = busyNode.getSemanticsData();
            expect(busyData.flagsCollection.isButton, isTrue);
            expect(busyData.flagsCollection.isEnabled, Tristate.isFalse);
            expect(busyData.hasAction(SemanticsAction.tap), isFalse);
            expect(tester.widget<InkWell>(slotResume).onTap, isNull);
            await tester.tap(slotResume);
            await tester.pump();
            expect(client.dispatched.length, 1);

            // Clean up pending future before test teardown.
            gate.complete(
              ControlResult.fromJson({
                'accepted': true,
                'requestId': 'req-busy',
                'live': client.state.merge({
                  'status': 'running',
                  'stopEnabled': true,
                  'turnId': 'turn-resumed',
                  'schedule': null,
                  'revision': 13,
                }).json,
              }),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
          } finally {
            semantics.dispose();
          }
        },
      );
    }

    testWidgets(
      'standalone ChatComposer suppresses stale-generation keyboard and '
      'semantics resume activations before calling onResume',
      (tester) async {
        final text = TextEditingController();
        addTearDown(text.dispose);
        var liveGeneration = 0;
        var calls = 0;

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: ChatComposer(
                text: text,
                hint: 'Message',
                enabled: true,
                attachments: const [],
                onChanged: (_) {},
                showResume: true,
                displayedResumeGeneration: 0,
                resumeGeneration: () => liveGeneration,
                onResume: () => calls++,
              ),
            ),
          ),
        );
        await tester.pump();

        final resume = find.byKey(const ValueKey('composer-resume'));
        tester.widget<ComposerCircleButton>(resume).focusNode!.requestFocus();
        await tester.pump();

        // Live generation advances without rebuilding ChatComposer.
        liveGeneration = 1;
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        final semantics = tester.ensureSemantics();
        try {
          final node = tester.getSemantics(resume);
          tester.semantics.tap(find.semantics.byLabel(node.label));
        } finally {
          semantics.dispose();
        }
        await tester.pump();
        expect(calls, 0);

        // Matching generation activates normally.
        liveGeneration = 0;
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(calls, 1);
      },
    );

    testWidgets(
      'ConversationControls.resumeSchedule rejects a stale '
      'expectedPauseGeneration captured from an earlier pause batch',
      (tester) async {
        final client = await openReplacedSlotSession(
          tester,
          scenario: 'claude-readonly',
        );
        final dock = find.byType(QueueDock);
        final controls = tester.widget<QueueDock>(dock).controls;
        final batch1Generation = controls.queuePauseGeneration;

        setBatch1Ended(client, withSchedule: true);
        client.ready();
        await tester.idle();
        setBatch2Paused(client, withSchedule: true);
        client.ready();
        await tester.idle();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(controls.queuePauseGeneration, isNot(batch1Generation));

        final staleResult = await controls.resumeSchedule(
          tester.element(dock),
          expectedPauseGeneration: batch1Generation,
        );
        expect(staleResult, isNull);
        expect(client.dispatched, isEmpty);

        final currentResult = await controls.resumeSchedule(
          tester.element(dock),
          expectedPauseGeneration: controls.queuePauseGeneration,
        );
        expect(currentResult?.accepted, isTrue);
        expect(client.dispatched, [('queue-resume', 14, 'claude-code')]);
      },
    );

    testWidgets(
      'Slot B ignores synthesized activation keys and clears retired pointers '
      'after cancel',
      (tester) async {
        final client = await openReplacedSlotSession(
          tester,
          scenario: 'claude-readonly',
        );
        final focus = tester.widget<InkWell>(slotResume).focusNode!;
        focus.requestFocus();
        await tester.pump();

        for (final (physical, logical) in const [
          (PhysicalKeyboardKey.enter, LogicalKeyboardKey.enter),
          (PhysicalKeyboardKey.space, LogicalKeyboardKey.space),
        ]) {
          final result = focus.onKeyEvent!(
            focus,
            KeyDownEvent(
              physicalKey: physical,
              logicalKey: logical,
              timeStamp: Duration.zero,
              synthesized: true,
            ),
          );
          expect(result, KeyEventResult.handled);
        }
        await tester.pump();
        expect(client.dispatched, isEmpty);

        // Hold pointer on batch 1, retire into batch 2, cancel pointer ->
        // next fresh tap on painted batch 2 resumes normally.
        final pos = tester.getCenter(slotResume);
        final finger = await tester.startGesture(pos);
        setBatch1Ended(client, withSchedule: true);
        client.ready();
        await tester.idle();
        setBatch2Paused(client, withSchedule: true);
        client.ready();
        await tester.idle();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await finger.cancel();
        await tester.idle();
        expect(client.dispatched, isEmpty);

        await tester.tap(slotResume);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(client.dispatched, [('queue-resume', 14, 'claude-code')]);
      },
    );

    testWidgets(
      'Slot B stale SessionStatusAction.onPressed closure captured from batch '
      '1 is rejected after batch 2 arrives',
      (tester) async {
        for (final scenario in [
          'claude-readonly',
          'claude-writer-lock',
          'codex-readonly',
        ]) {
          final isCodex = scenario == 'codex-readonly';
          final withSchedule = !isCodex;
          final expectedAgent = isCodex ? 'codex' : 'claude-code';
          for (final useReady in [true, false]) {
            final client = await openReplacedSlotSession(
              tester,
              scenario: scenario,
            );
            final slotWidget = tester.widget<SessionStatusSlot>(
              find.byType(SessionStatusSlot),
            );
            final oldAction = slotWidget.data.actions.singleWhere(
              (a) => a.key == const ValueKey('slot-b-queue-resume'),
            );
            final staleClosure = oldAction.onPressed!;

            setBatch1Ended(client, withSchedule: withSchedule);
            if (useReady) {
              client.ready();
            } else {
              client.emitState();
              client.invalidateQueue();
            }
            await tester.idle();

            setBatch2Paused(client, withSchedule: withSchedule);
            if (useReady) {
              client.ready();
            } else {
              client.emitState();
              client.invalidateQueue();
            }
            await tester.idle();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));

            staleClosure();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(
              client.dispatched,
              isEmpty,
              reason: '$scenario/$useReady: stale batch-1 closure must not dispatch',
            );

            await tester.tap(slotResume);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(
              client.dispatched,
              [('queue-resume', 14, expectedAgent)],
              reason: '$scenario/$useReady: fresh tap resumes batch 2 once',
            );
          }
        }
      },
    );
  });

  group('Legacy QueueDock resume guard & composer forward Tab traversal', () {
    final dockResume = find.byKey(const ValueKey('queue-dock-resume'));
    final composerResume = find.byKey(const ValueKey('composer-resume'));

    Future<_P31Client> openLegacyDockSession(
      WidgetTester tester, {
      required TargetPlatform platform,
      required bool withSchedule,
      bool omitProviderQueue = false,
    }) async {
      final env = await openSession(
        tester,
        platform: platform,
        agent: 'claude-code',
        executionMode: 'claude-managed',
        stopPausesQueue: false,
        omitProviderQueue: omitProviderQueue,
        queuePaused: true,
        queueReason: 'cancelled',
        live: LiveState.fromJson({
          ...idleLive(12).json,
          'executionMode': 'claude-managed',
          'sendEnabled': true,
          if (withSchedule)
            'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
        }),
      );
      expect(find.byKey(const ValueKey('composer-resume')), findsNothing);
      expect(dockResume, findsOneWidget);
      if (!withSchedule) {
        expect(
          tester.widget<QueueDock>(find.byType(QueueDock)).scheduleResumeAction,
          isNull,
        );
      }
      return env.client;
    }

    void pushLegacyBatch1Ended(
      _P31Client client, {
      required bool withSchedule,
      required bool useReady,
    }) {
      client.queueItems = [];
      client.queuePaused = false;
      client.queueReason = null;
      client.state = client.state.merge({
        'status': 'idle',
        'stopEnabled': false,
        'turnId': null,
        'revision': 13,
        if (withSchedule)
          'schedule': {'paused': false, 'reason': null, 'revision': 4},
      });
      if (useReady) {
        client.ready();
      } else {
        client.emitState();
        client.invalidateQueue();
      }
    }

    void pushLegacyBatch2Paused(
      _P31Client client, {
      required bool withSchedule,
      required bool useReady,
    }) {
      client.queueItems = [
        {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
      ];
      client.queuePaused = true;
      client.queueReason = 'cancelled';
      client.state = client.state.merge({
        'status': 'idle',
        'stopEnabled': false,
        'turnId': null,
        'revision': 14,
        if (withSchedule)
          'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 5},
      });
      if (useReady) {
        client.ready();
      } else {
        client.emitState();
        client.invalidateQueue();
      }
    }

    bool focusIsInside(WidgetTester tester, Finder target) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx == null || target.evaluate().isEmpty) return false;
      final targetEl = tester.element(target);
      var inside = identical(ctx, targetEl);
      if (!inside) {
        ctx.visitAncestorElements((ancestor) {
          if (identical(ancestor, targetEl)) {
            inside = true;
            return false;
          }
          return true;
        });
      }
      return inside;
    }

    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      for (final omitProvider in [false, true]) {
        for (final useReady in [true, false]) {
          final driver =
              useReady ? 'session-ready' : 'state + invalidate(queue)';
          for (final timing in ['held-at-12', 'down-after-14']) {
            testWidgets(
              'legacy QueueDock without schedule blocks stale pointer across '
              'batches ($platform, omitProvider: $omitProvider, $driver, $timing)',
              (tester) async {
                final client = await openLegacyDockSession(
                  tester,
                  platform: platform,
                  withSchedule: false,
                  omitProviderQueue: omitProvider,
                );
                final controls = tester
                    .widget<QueueDock>(find.byType(QueueDock))
                    .controls;
                final initialGen = controls.queuePauseGeneration;
                final pos = tester.getCenter(dockResume);
                TestGesture? finger;

                if (timing == 'held-at-12') {
                  finger = await tester.startGesture(pos);
                  await tester.pump(const Duration(milliseconds: 50));
                }

                pushLegacyBatch1Ended(
                  client,
                  withSchedule: false,
                  useReady: useReady,
                );
                await tester.idle();
                expect(controls.queuePauseEnded, isTrue);
                expect(controls.queuePauseGeneration, greaterThan(initialGen));

                pushLegacyBatch2Paused(
                  client,
                  withSchedule: false,
                  useReady: useReady,
                );
                await tester.idle();

                if (timing == 'down-after-14') {
                  expect(find.text('First queued item'), findsOneWidget);
                  expect(find.text('New item'), findsNothing);
                  finger = await tester.startGesture(pos);
                }

                await tester.pump(const Duration(milliseconds: 16));
                await tester.pump(const Duration(milliseconds: 65));
                expect(find.text('New item'), findsOneWidget);
                expect(find.text('First queued item'), findsNothing);

                await finger!.up();
                await tester.idle();
                await tester.pump(const Duration(milliseconds: 50));
                expect(client.dispatched, isEmpty);

                // Fresh tap on painted batch 2 resumes revision 14 once.
                await tester.tap(dockResume);
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 50));
                expect(client.dispatched, [('queue-resume', 14, 'claude-code')]);
              },
            );
          }
        }
      }

      for (final withSchedule in [true, false]) {
        for (final key in const [
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.numpadEnter,
          LogicalKeyboardKey.space,
        ]) {
          testWidgets(
            'legacy QueueDock blocks KeyRepeatEvent across batches '
            '($platform, withSchedule: $withSchedule, ${key.debugName})',
            (tester) async {
              final client = await openLegacyDockSession(
                tester,
                platform: platform,
                withSchedule: withSchedule,
              );

              // Reach queue-dock-resume via natural forward Tab.
              var focusedDock = false;
              for (var i = 0; i < 12; i++) {
                await tester.sendKeyEvent(LogicalKeyboardKey.tab);
                await tester.pump();
                if (focusIsInside(tester, dockResume)) {
                  focusedDock = true;
                  break;
                }
              }
              expect(
                focusedDock,
                isTrue,
                reason: '$platform/schedule=$withSchedule: Tab reaches dock resume',
              );

              // Initial key down dispatches batch 1 (revision 12).
              await tester.sendKeyDownEvent(key);
              await tester.idle();
              expect(client.dispatched, [('queue-resume', 12, 'claude-code')]);

              // Keep key held across batch 1 end (13) -> batch 2 pause (14).
              pushLegacyBatch1Ended(
                client,
                withSchedule: withSchedule,
                useReady: false,
              );
              await tester.idle();
              pushLegacyBatch2Paused(
                client,
                withSchedule: withSchedule,
                useReady: false,
              );
              await tester.idle();

              await tester.pump(const Duration(milliseconds: 16));
              await tester.pump(const Duration(milliseconds: 35));
              await tester.pump(const Duration(milliseconds: 520));
              expect(find.text('New item'), findsOneWidget);
              expect(
                focusIsInside(tester, dockResume),
                isTrue,
                reason: '$platform/schedule=$withSchedule: dock resume stays focused',
              );

              // Auto-repeat and key-up of the held key must NOT dispatch 14.
              await tester.sendKeyRepeatEvent(key);
              await tester.pump();
              await tester.sendKeyUpEvent(key);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(client.dispatched, [('queue-resume', 12, 'claude-code')]);

              // A fresh key press after releasing dispatches batch 2 once.
              await tester.sendKeyEvent(key);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(client.dispatched, [
                ('queue-resume', 12, 'claude-code'),
                ('queue-resume', 14, 'claude-code'),
              ]);
            },
          );
        }
      }

      testWidgets(
        'legacy QueueDock allows same-batch revision bump, blocks stale '
        'semantics tap, and ignores synthesized keys ($platform)',
        (tester) async {
          final client = await openLegacyDockSession(
            tester,
            platform: platform,
            withSchedule: false,
          );
          final focus = tester.widget<IconButton>(dockResume).focusNode!;
          focus.requestFocus();
          await tester.pump();

          final synResult = focus.onKeyEvent!(
            focus,
            const KeyDownEvent(
              physicalKey: PhysicalKeyboardKey.enter,
              logicalKey: LogicalKeyboardKey.enter,
              timeStamp: Duration.zero,
              synthesized: true,
            ),
          );
          expect(synResult, KeyEventResult.handled);
          await tester.pump();
          expect(client.dispatched, isEmpty);

          // Same-batch revision bump on held pointer dispatches 14 once.
          final finger = await tester.startGesture(tester.getCenter(dockResume));
          await tester.pump(const Duration(milliseconds: 40));
          client.state = client.state.merge({'revision': 14});
          client.ready();
          await tester.idle();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          await finger.up();
          await tester.idle();
          await tester.pump(const Duration(milliseconds: 50));
          expect(client.dispatched, [('queue-resume', 14, 'claude-code')]);

          // Stale SemanticsAction.tap on unrepainted batch 1 after batch 2
          // arrives dispatches nothing; after repaint it dispatches once.
          final staleClient = await openLegacyDockSession(
            tester,
            platform: platform,
            withSchedule: false,
          );
          pushLegacyBatch1Ended(
            staleClient,
            withSchedule: false,
            useReady: true,
          );
          await tester.idle();
          pushLegacyBatch2Paused(
            staleClient,
            withSchedule: false,
            useReady: true,
          );
          await tester.idle();
          final semantics = tester.ensureSemantics();
          try {
            final staleNode = tester.getSemantics(dockResume);
            tester.semantics.tap(find.semantics.byLabel(staleNode.label));
            await tester.idle();
            expect(staleClient.dispatched, isEmpty);

            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            final freshNode = tester.getSemantics(dockResume);
            tester.semantics.tap(find.semantics.byLabel(freshNode.label));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(staleClient.dispatched, [('queue-resume', 14, 'claude-code')]);
          } finally {
            semantics.dispose();
          }
        },
      );

      testWidgets(
        'forward Tab traverses empty writable composer without looping and '
        'reaches ▶; Shift+Tab reaches ▶ in one step ($platform)',
        (tester) async {
          final env = await openSession(
            tester,
            platform: platform,
            agent: 'claude-code',
            executionMode: 'claude-managed',
            stopPausesQueue: true,
            queuePaused: true,
            queueReason: 'cancelled',
            live: LiveState.fromJson({
              ...idleLive(12).json,
              'executionMode': 'claude-managed',
              'sendEnabled': true,
              'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
            }),
          );
          expect(composerResume, findsOneWidget);

          var reachedResume = false;
          var enteredField = false;
          for (var i = 0; i < 20; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            await tester.pump(const Duration(milliseconds: 400));
            if (focusIsInside(tester, find.byType(TextField))) {
              enteredField = true;
              // Empty-draft Enter inside TextField must never trigger resume.
              await tester.sendKeyEvent(LogicalKeyboardKey.enter);
              await tester.pump();
              expect(env.client.dispatched, isEmpty);
            }
            if (focusIsInside(tester, composerResume)) {
              reachedResume = true;
              break;
            }
          }
          expect(enteredField, isTrue, reason: '$platform: Tab visits TextField');
          expect(
            reachedResume,
            isTrue,
            reason: '$platform: forward Tab must reach composer-resume',
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(env.client.dispatched, [('queue-resume', 12, 'claude-code')]);

          // Reverse Shift+Tab from initial page focus reaches ▶ in one step.
          final revEnv = await openSession(
            tester,
            platform: platform,
            agent: 'claude-code',
            executionMode: 'claude-managed',
            stopPausesQueue: true,
            queuePaused: true,
            queueReason: 'cancelled',
            live: LiveState.fromJson({
              ...idleLive(12).json,
              'executionMode': 'claude-managed',
              'sendEnabled': true,
              'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
            }),
          );
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(
            focusIsInside(tester, composerResume),
            isTrue,
            reason: '$platform: Shift+Tab reaches composer-resume in 1 step',
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(revEnv.client.dispatched, [
            ('queue-resume', 12, 'claude-code'),
          ]);
        },
      );
    }

    Future<({_P31Client client, Finder target, bool withSchedule})>
    openEntryPoint(
      WidgetTester tester, {
      required String entry,
      required TargetPlatform platform,
    }) async {
      final isSlotReadOnly = entry == 'slot-b-readonly';
      final isSlotWriterLock = entry == 'slot-b-writer-lock';
      final isDockSchedule = entry == 'dock-with-schedule';
      final isDockNoSchedule = entry == 'dock-no-schedule';
      final stopPausesQueue = !(isDockSchedule || isDockNoSchedule);
      final withSchedule = !isDockNoSchedule;
      final env = await openSession(
        tester,
        platform: platform,
        agent: 'claude-code',
        executionMode: 'claude-managed',
        stopPausesQueue: stopPausesQueue,
        queuePaused: true,
        queueReason: 'cancelled',
        deviceOverrides: isSlotReadOnly
            ? const {'send': false, 'advancedControl': true}
            : null,
        live: LiveState.fromJson({
          ...idleLive(12).json,
          'executionMode': 'claude-managed',
          if (isSlotWriterLock) 'status': 'outcome-unknown',
          'sendEnabled': !(isSlotReadOnly || isSlotWriterLock),
          if (withSchedule)
            'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 3},
        }),
      );
      final target = switch (entry) {
        'composer-resume' => composerResume,
        'slot-b-readonly' ||
        'slot-b-writer-lock' => find.byKey(const ValueKey('slot-b-queue-resume')),
        _ => dockResume,
      };
      expect(target, findsOneWidget, reason: '$entry/$platform');
      return (client: env.client, target: target, withSchedule: withSchedule);
    }

    const allFiveEntries = [
      'composer-resume',
      'slot-b-readonly',
      'slot-b-writer-lock',
      'dock-with-schedule',
      'dock-no-schedule',
    ];

    testWidgets(
      'independent SemanticsAction.tap on freshly painted batch 2 succeeds '
      'across all five entries while a batch-1 pointer is held down, and '
      'delayed batch-1 SemanticsActionEvent is ignored',
      (tester) async {
        for (final entry in allFiveEntries) {
          final opened = await openEntryPoint(
            tester,
            entry: entry,
            platform: TargetPlatform.iOS,
          );
          final semantics = tester.ensureSemantics();
          try {
            final node12 = tester.getSemantics(opened.target);
            final staleEvent = SemanticsActionEvent(
              type: SemanticsAction.tap,
              viewId: tester.view.viewId,
              nodeId: node12.id,
            );
            final finger = await tester.startGesture(
              tester.getCenter(opened.target),
            );
            await tester.pump(const Duration(milliseconds: 40));

            opened.client.queueItems = [];
            opened.client.queuePaused = false;
            opened.client.queueReason = null;
            opened.client.state = opened.client.state.merge({
              'revision': 13,
              if (opened.withSchedule)
                'schedule': {'paused': false, 'reason': null, 'revision': 4},
            });
            opened.client.emitState();
            opened.client.invalidateQueue();
            await tester.idle();

            opened.client.queueItems = [
              {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
            ];
            opened.client.queuePaused = true;
            opened.client.queueReason = 'cancelled';
            opened.client.state = opened.client.state.merge({
              'revision': 14,
              if (opened.withSchedule)
                'schedule': {
                  'paused': true,
                  'reason': 'cancelled',
                  'revision': 5,
                },
            });
            opened.client.emitState();
            opened.client.invalidateQueue();
            await tester.idle();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));

            // Delayed batch-1 semantics event must be discarded.
            tester.binding.platformDispatcher.onSemanticsActionEvent!(
              staleEvent,
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(
              opened.client.dispatched,
              isEmpty,
              reason: '$entry: stale batch-1 SemanticsActionEvent must not dispatch',
            );

            // Fresh batch-2 semantics event succeeds even while old finger is down.
            final node14 = tester.getSemantics(opened.target);
            expect(
              node14.id,
              isNot(node12.id),
              reason: '$entry: SemanticsNode.id must rotate across pause batches',
            );
            tester.binding.platformDispatcher.onSemanticsActionEvent!(
              SemanticsActionEvent(
                type: SemanticsAction.tap,
                viewId: tester.view.viewId,
                nodeId: node14.id,
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(
              opened.client.dispatched,
              [('queue-resume', 14, 'claude-code')],
              reason: '$entry: fresh batch-2 SemanticsActionEvent dispatches once',
            );

            await finger.up();
            await tester.pump();
            expect(opened.client.dispatched.length, 1, reason: entry);
          } finally {
            semantics.dispose();
          }
        }
      },
    );

    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      for (final entry in allFiveEntries) {
        testWidgets(
          'delayed platform SemanticsActionEvent from batch 1 is dropped after '
          'batch 2 paints, while same-batch revision bump keeps node ID '
          '($platform, $entry)',
          (tester) async {
            debugDefaultTargetPlatformOverride = platform;
            try {
              final opened = await openEntryPoint(
                tester,
                entry: entry,
                platform: platform,
              );
            final semantics = tester.ensureSemantics();
            try {
              final node12 = tester.getSemantics(opened.target);
              final staleEvent = SemanticsActionEvent(
                type: SemanticsAction.tap,
                viewId: tester.view.viewId,
                nodeId: node12.id,
              );

              // Same-batch revision bump (12 -> 14 without pause ending) keeps
              // the SemanticsNode ID stable and dispatches latest revision.
              opened.client.state = opened.client.state.merge({'revision': 14});
              opened.client.emitState();
              opened.client.invalidateQueue();
              await tester.idle();
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              final sameBatchNode = tester.getSemantics(opened.target);
              expect(
                sameBatchNode.id,
                node12.id,
                reason: '$platform/$entry: same-batch bump keeps node ID stable',
              );

              // Now confirm batch 1 ended (15) -> batch 2 paused (16) without
              // painting intermediate empty frame.
              opened.client.queueItems = [];
              opened.client.queuePaused = false;
              opened.client.queueReason = null;
              opened.client.state = opened.client.state.merge({
                'revision': 15,
                if (opened.withSchedule)
                  'schedule': {'paused': false, 'reason': null, 'revision': 4},
              });
              opened.client.emitState();
              opened.client.invalidateQueue();
              await tester.idle();

              opened.client.queueItems = [
                {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
              ];
              opened.client.queuePaused = true;
              opened.client.queueReason = 'cancelled';
              opened.client.state = opened.client.state.merge({
                'revision': 16,
                if (opened.withSchedule)
                  'schedule': {
                    'paused': true,
                    'reason': 'cancelled',
                    'revision': 5,
                  },
              });
              opened.client.emitState();
              opened.client.invalidateQueue();
              await tester.idle();
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(find.text('New item'), findsOneWidget);

              final node16 = tester.getSemantics(opened.target);
              expect(node16.id, isNot(node12.id));
              expect(
                node16.getSemanticsData().hasAction(SemanticsAction.tap),
                isTrue,
              );

              // Delivering the stale batch-1 platform event must dispatch nothing.
              tester.binding.platformDispatcher.onSemanticsActionEvent!(
                staleEvent,
              );
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(opened.client.dispatched, isEmpty);

              // Fresh event for batch 2's new node ID dispatches 16 once.
              tester.binding.platformDispatcher.onSemanticsActionEvent!(
                SemanticsActionEvent(
                  type: SemanticsAction.tap,
                  viewId: tester.view.viewId,
                  nodeId: node16.id,
                ),
              );
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(opened.client.dispatched, [
                ('queue-resume', 16, 'claude-code'),
              ]);
            } finally {
              semantics.dispose();
            }
            } finally {
              debugDefaultTargetPlatformOverride = null;
            }
          },
        );
      }
    }

    for (final entry in allFiveEntries) {
      for (final key in const [
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.gameButtonA,
      ]) {
        testWidgets(
          'Android ${key.debugName} KeyRepeatEvent across batches never '
          'dispatches new batch while fresh press succeeds ($entry)',
          (tester) async {
            debugDefaultTargetPlatformOverride = TargetPlatform.android;
            try {
              final opened = await openEntryPoint(
                tester,
                entry: entry,
                platform: TargetPlatform.android,
              );

            // Navigate to the resume entry via natural keyboard traversal.
            var focused = false;
            if (entry == 'composer-resume') {
              await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
              await tester.sendKeyEvent(LogicalKeyboardKey.tab);
              await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
              await tester.pump();
              focused = focusIsInside(tester, opened.target);
            } else {
              for (var i = 0; i < 15; i++) {
                await tester.sendKeyEvent(LogicalKeyboardKey.tab);
                await tester.pump();
                if (focusIsInside(tester, opened.target)) {
                  focused = true;
                  break;
                }
              }
            }
            expect(focused, isTrue, reason: '$entry/${key.debugName}: focus');

            // 1) Initial down dispatches batch 1 (revision 12).
            await tester.sendKeyDownEvent(key);
            await tester.idle();
            expect(opened.client.dispatched, [
              ('queue-resume', 12, 'claude-code'),
            ]);

            // Keep key held across batch 1 end (13) -> batch 2 pause (14).
            final isWriterLock = entry == 'slot-b-writer-lock';
            opened.client.queueItems = [];
            opened.client.queuePaused = false;
            opened.client.queueReason = null;
            opened.client.state = opened.client.state.merge({
              'status': isWriterLock ? 'outcome-unknown' : 'idle',
              'stopEnabled': false,
              'turnId': null,
              'revision': 13,
              if (opened.withSchedule)
                'schedule': {'paused': false, 'reason': null, 'revision': 4},
            });
            opened.client.emitState();
            opened.client.invalidateQueue();
            await tester.idle();

            opened.client.queueItems = [
              {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
            ];
            opened.client.queuePaused = true;
            opened.client.queueReason = 'cancelled';
            opened.client.state = opened.client.state.merge({
              'status': isWriterLock ? 'outcome-unknown' : 'idle',
              'stopEnabled': false,
              'turnId': null,
              'revision': 14,
              if (opened.withSchedule)
                'schedule': {
                  'paused': true,
                  'reason': 'cancelled',
                  'revision': 5,
                },
            });
            opened.client.emitState();
            opened.client.invalidateQueue();
            await tester.idle();

            await tester.pump(const Duration(milliseconds: 16));
            await tester.pump(const Duration(milliseconds: 35));
            await tester.pump(const Duration(milliseconds: 520));
            expect(find.text('New item'), findsOneWidget);
            expect(
              focusIsInside(tester, opened.target),
              isTrue,
              reason: '$entry/${key.debugName}: button retains focus across swap',
            );

            // Repeat and key-up of held key must NOT dispatch batch 2 (14).
            await tester.sendKeyRepeatEvent(key);
            await tester.pump();
            await tester.sendKeyUpEvent(key);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(opened.client.dispatched, [
              ('queue-resume', 12, 'claude-code'),
            ]);

            // Fresh press after release dispatches batch 2 (14) once.
            await tester.sendKeyEvent(key);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 50));
            expect(opened.client.dispatched, [
              ('queue-resume', 12, 'claude-code'),
              ('queue-resume', 14, 'claude-code'),
            ]);
            } finally {
              debugDefaultTargetPlatformOverride = null;
            }
          },
        );
      }
    }

    testWidgets(
      'Android Select/GameButtonA respect stale-frame repeat, 800ms cooling, '
      'and empty TextField; iOS does not bind them as activation keys',
      (tester) async {
        // 1) Android: stale-frame first down + paint + repeat -> 0 dispatches;
        //    800ms cooling after stop -> repeat blocked, fresh press after 800ms succeeds.
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
        for (final key in const [
          LogicalKeyboardKey.select,
          LogicalKeyboardKey.gameButtonA,
        ]) {
          final env = await openSession(
            tester,
            platform: TargetPlatform.android,
            agent: 'claude-code',
            executionMode: 'claude-managed',
            stopPausesQueue: true,
            queuePaused: false,
            live: LiveState.fromJson({
              ...idleLive(12).json,
              'status': 'running',
              'executionMode': 'claude-managed',
              'sendEnabled': false,
              'stopEnabled': true,
              'turnId': 'turn-android-key',
            }),
          );
          final stopFinder = find.byKey(const ValueKey('composer-stop'));
          tester.widget<ComposerCircleButton>(stopFinder).focusNode!
              .requestFocus();
          await tester.pump();

          await tester.sendKeyDownEvent(key);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(env.client.stopCalls, 1);
          expect(composerResume, findsOneWidget);

          // Repeat during 800ms cooling and after 800ms while still held -> 0 dispatches.
          await tester.sendKeyRepeatEvent(key);
          await tester.pump(const Duration(milliseconds: 800));
          await tester.sendKeyRepeatEvent(key);
          await tester.sendKeyUpEvent(key);
          await tester.pump();
          expect(env.client.dispatched, isEmpty);

          // Empty TextField focused: key must not trigger resume.
          await tester.tap(find.byType(TextField));
          await tester.pump();
          await tester.sendKeyEvent(key);
          await tester.pump();
          expect(env.client.dispatched, isEmpty);

          // Fresh press on focused ▶ after 800ms dispatches once.
          tester.widget<ComposerCircleButton>(composerResume).focusNode!
              .requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(key);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(env.client.dispatched, [('queue-resume', 13, 'claude-code')]);
          // Stale-frame first press after rev 14 arrived unrepainted, followed by
          // repaint and repeat -> still 0 dispatches; fresh press dispatches once.
          final staleOpened = await openEntryPoint(
            tester,
            entry: 'composer-resume',
            platform: TargetPlatform.android,
          );
          tester.widget<ComposerCircleButton>(composerResume).focusNode!
              .requestFocus();
          await tester.pump();
          staleOpened.client.queueItems = [];
          staleOpened.client.queuePaused = false;
          staleOpened.client.queueReason = null;
          staleOpened.client.state = staleOpened.client.state.merge({
            'revision': 13,
            'schedule': {'paused': false, 'reason': null, 'revision': 4},
          });
          staleOpened.client.emitState();
          staleOpened.client.invalidateQueue();
          await tester.idle();
          staleOpened.client.queueItems = [
            {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
          ];
          staleOpened.client.queuePaused = true;
          staleOpened.client.queueReason = 'cancelled';
          staleOpened.client.state = staleOpened.client.state.merge({
            'revision': 14,
            'schedule': {'paused': true, 'reason': 'cancelled', 'revision': 5},
          });
          staleOpened.client.emitState();
          staleOpened.client.invalidateQueue();
          await tester.idle();

          await tester.sendKeyDownEvent(key);
          await tester.idle();
          expect(staleOpened.client.dispatched, isEmpty);
          await tester.pump(const Duration(milliseconds: 16));
          await tester.pump(const Duration(milliseconds: 35));
          await tester.pump(const Duration(milliseconds: 520));
          await tester.sendKeyRepeatEvent(key);
          await tester.sendKeyUpEvent(key);
          await tester.pump();
          expect(staleOpened.client.dispatched, isEmpty);

          await tester.sendKeyEvent(key);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(staleOpened.client.dispatched, [
            ('queue-resume', 14, 'claude-code'),
          ]);
        }

        // 2) iOS: Select and GameButtonA are NOT default activation keys.
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final iosOpened = await openEntryPoint(
          tester,
          entry: 'composer-resume',
          platform: TargetPlatform.iOS,
        );
        final iosFocus = tester
            .widget<ComposerCircleButton>(composerResume)
            .focusNode!;
        iosFocus.requestFocus();
        await tester.pump();
        for (final (physical, logical) in const [
          (PhysicalKeyboardKey.select, LogicalKeyboardKey.select),
          (PhysicalKeyboardKey.gameButtonA, LogicalKeyboardKey.gameButtonA),
        ]) {
          final result = iosFocus.onKeyEvent!(
            iosFocus,
            KeyDownEvent(
              physicalKey: physical,
              logicalKey: logical,
              timeStamp: Duration.zero,
            ),
          );
          expect(result, KeyEventResult.ignored);
        }
        await tester.pump();
        expect(iosOpened.client.dispatched, isEmpty);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(iosOpened.client.dispatched, [
          ('queue-resume', 12, 'claude-code'),
        ]);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'Android Select and GameButtonA with Shift/Ctrl/Alt modifiers never '
      'dispatch across all five entries, even if modifier releases before repeat',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          for (final entry in allFiveEntries) {
            for (final key in const [
              LogicalKeyboardKey.select,
              LogicalKeyboardKey.gameButtonA,
            ]) {
              final opened = await openEntryPoint(
                tester,
                entry: entry,
                platform: TargetPlatform.android,
              );
              if (entry == 'composer-resume') {
                // Keep Shift held right after Shift+Tab, press key, verify 0 dispatch.
                await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
                await tester.sendKeyEvent(LogicalKeyboardKey.tab);
                await tester.pump();
                expect(focusIsInside(tester, opened.target), isTrue);
                await tester.sendKeyDownEvent(key);
                await tester.pump();
                // Release Shift while key stays held, then receive auto-repeat.
                await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
                await tester.sendKeyRepeatEvent(key);
                await tester.sendKeyUpEvent(key);
                await tester.pump();
                expect(
                  opened.client.dispatched,
                  isEmpty,
                  reason: '$entry/${key.debugName}: Shift combo + repeat must not dispatch',
                );
              } else {
                var focused = false;
                for (var i = 0; i < 15; i++) {
                  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
                  await tester.pump();
                  if (focusIsInside(tester, opened.target)) {
                    focused = true;
                    break;
                  }
                }
                expect(focused, isTrue, reason: '$entry/${key.debugName}');
              }

              for (final modifier in const [
                LogicalKeyboardKey.shiftLeft,
                LogicalKeyboardKey.controlLeft,
                LogicalKeyboardKey.altLeft,
              ]) {
                await tester.sendKeyDownEvent(modifier);
                await tester.sendKeyDownEvent(key);
                await tester.pump();
                await tester.sendKeyUpEvent(modifier);
                await tester.sendKeyRepeatEvent(key);
                await tester.sendKeyUpEvent(key);
                await tester.pump();
                expect(
                  opened.client.dispatched,
                  isEmpty,
                  reason:
                      '$entry/${key.debugName}/${modifier.debugName}: modified press must not dispatch',
                );
              }

              // Clean press without modifiers dispatches batch 1 (12) once.
              await tester.sendKeyEvent(key);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 50));
              expect(
                opened.client.dispatched,
                [('queue-resume', 12, 'claude-code')],
                reason: '$entry/${key.debugName}: clean press dispatches once',
              );
            }
          }
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      for (final bumpedRev in [12, 14]) {
        for (final input in [
          'held-release',
          'fresh-tap',
          'enter',
          'semantics',
        ]) {
          testWidgets(
            'legacy QueueDock without schedule accepts same-batch equivalent '
            'reread before repaint ($platform, rev: $bumpedRev, $input)',
            (tester) async {
              debugDefaultTargetPlatformOverride = platform;
              try {
                final client = await openLegacyDockSession(
                  tester,
                  platform: platform,
                  withSchedule: false,
                );
                final controls = tester
                    .widget<QueueDock>(find.byType(QueueDock))
                    .controls;
                final beforeQueue = controls.queue;
                final beforeGen = controls.queuePauseGeneration;

                final semantics = tester.ensureSemantics();
                try {
                  final nodeBefore = tester.getSemantics(dockResume);
                  TestGesture? held;
                  if (input == 'held-release') {
                    held = await tester.startGesture(
                      tester.getCenter(dockResume),
                    );
                    await tester.pump(const Duration(milliseconds: 30));
                  } else if (input == 'enter') {
                    var focused = false;
                    for (var i = 0; i < 12; i++) {
                      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
                      await tester.pump();
                      if (focusIsInside(tester, dockResume)) {
                        focused = true;
                        break;
                      }
                    }
                    expect(focused, isTrue);
                  }

                  // Trigger equivalent same-batch reread without painting a frame.
                  if (bumpedRev != 12) {
                    client.state = client.state.merge({'revision': bumpedRev});
                    client.emitState();
                  }
                  client.invalidateQueue();
                  await tester.idle();

                  expect(controls.queueFresh, isTrue);
                  expect(identical(controls.queue, beforeQueue), isFalse);
                  expect(controls.queuePauseGeneration, beforeGen);
                  expect(tester.getSemantics(dockResume).id, nodeBefore.id);

                  if (input == 'held-release') {
                    await held!.up();
                  } else if (input == 'fresh-tap') {
                    await tester.tap(dockResume);
                  } else if (input == 'enter') {
                    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
                  } else {
                    tester.binding.platformDispatcher.onSemanticsActionEvent!(
                      SemanticsActionEvent(
                        type: SemanticsAction.tap,
                        viewId: tester.view.viewId,
                        nodeId: nodeBefore.id,
                      ),
                    );
                  }
                  await tester.idle();
                  await tester.pump();
                  await tester.pump(const Duration(milliseconds: 50));

                  expect(controls.staleAction, isFalse);
                  expect(client.dispatched, [
                    ('queue-resume', bumpedRev, 'claude-code'),
                  ]);
                } finally {
                  semantics.dispose();
                }
              } finally {
                debugDefaultTargetPlatformOverride = null;
              }
            },
          );
        }
      }
    }

    testWidgets(
      'legacy QueueDock without schedule still rejects unrepainted reread when '
      'pending items change, and post-rotation same-batch unrepainted semantics '
      'tap succeeds across all five entries',
      (tester) async {
        // 1) Content change in unrepainted reread must still be rejected as stale.
        final client = await openLegacyDockSession(
          tester,
          platform: TargetPlatform.iOS,
          withSchedule: false,
        );
        final controls = tester
            .widget<QueueDock>(find.byType(QueueDock))
            .controls;
        final beforeGen = controls.queuePauseGeneration;
        client.queueItems = const [
          {'id': 'q1', 'text': 'Edited queued item', 'status': 'pending'},
          {'id': 'q2', 'text': 'Second queued item', 'status': 'pending'},
        ];
        client.invalidateQueue();
        await tester.idle();
        expect(controls.queueFresh, isTrue);
        expect(controls.queuePauseGeneration, greaterThan(beforeGen));

        await tester.tap(dockResume);
        await tester.idle();
        expect(client.dispatched, isEmpty);

        // 2) After batch rotation (12 -> 13 empty -> 14 painted), same-batch
        //    bump to 15 (reread complete, unrepainted) keeps node14 ID and
        //    dispatches 15 across all five entries on both platforms.
        for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
          debugDefaultTargetPlatformOverride = platform;
          try {
            for (final entry in allFiveEntries) {
              final opened = await openEntryPoint(
                tester,
                entry: entry,
                platform: platform,
              );
              final semantics = tester.ensureSemantics();
              try {
                final node12 = tester.getSemantics(opened.target);
                opened.client.queueItems = [];
                opened.client.queuePaused = false;
                opened.client.queueReason = null;
                opened.client.state = opened.client.state.merge({
                  'revision': 13,
                  if (opened.withSchedule)
                    'schedule': {'paused': false, 'reason': null, 'revision': 4},
                });
                opened.client.emitState();
                opened.client.invalidateQueue();
                await tester.idle();

                opened.client.queueItems = [
                  {'id': 'q-new', 'text': 'New item', 'status': 'pending'},
                ];
                opened.client.queuePaused = true;
                opened.client.queueReason = 'cancelled';
                opened.client.state = opened.client.state.merge({
                  'revision': 14,
                  if (opened.withSchedule)
                    'schedule': {
                      'paused': true,
                      'reason': 'cancelled',
                      'revision': 5,
                    },
                });
                opened.client.emitState();
                opened.client.invalidateQueue();
                await tester.idle();
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 50));

                final node14 = tester.getSemantics(opened.target);
                expect(node14.id, isNot(node12.id), reason: '$platform/$entry');

                // Same-batch bump 14 -> 15 without repainting.
                opened.client.state = opened.client.state.merge({'revision': 15});
                opened.client.emitState();
                opened.client.invalidateQueue();
                await tester.idle();

                expect(
                  tester.getSemantics(opened.target).id,
                  node14.id,
                  reason: '$platform/$entry: node14 ID stays stable at rev 15',
                );
                tester.binding.platformDispatcher.onSemanticsActionEvent!(
                  SemanticsActionEvent(
                    type: SemanticsAction.tap,
                    viewId: tester.view.viewId,
                    nodeId: node14.id,
                  ),
                );
                await tester.idle();
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 50));
                expect(
                  opened.client.dispatched,
                  [('queue-resume', 15, 'claude-code')],
                  reason: '$platform/$entry: dispatches rev 15 on first tap',
                );
              } finally {
                semantics.dispose();
              }
            }
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        }
      },
    );

    testWidgets(
      'legacy QueueDock without schedule rejects held pointer and delayed '
      'semantics tap across repaint when pending content substantively changes',
      (tester) async {
        const changes = [
          'swap-order',
          'edit-head-text',
          'swap-head-id',
          'add-head-attachment',
          'edit-tail-text',
          'change-pagination',
        ];
        for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
          debugDefaultTargetPlatformOverride = platform;
          try {
            for (final change in changes) {
              for (final input in ['held-touch', 'delayed-semantics']) {
                for (final repaintAfter in [false, true]) {
                  final label =
                      '$platform/$change/$input/${repaintAfter ? 'after-repaint' : 'before-repaint'}';
                  final client = await openLegacyDockSession(
                    tester,
                    platform: platform,
                    withSchedule: false,
                  );
                  final controls = tester
                      .widget<QueueDock>(find.byType(QueueDock))
                      .controls;
                  final semantics = tester.ensureSemantics();
                  try {
                    // Verify keyboard focus stays intact when semantics rotates.
                    if (repaintAfter && input == 'delayed-semantics') {
                      var focused = false;
                      for (var i = 0; i < 12; i++) {
                        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
                        await tester.pump();
                        if (focusIsInside(tester, dockResume)) {
                          focused = true;
                          break;
                        }
                      }
                      expect(focused, isTrue, reason: label);
                    }
                    final node12 = tester.getSemantics(dockResume);
                    TestGesture? held;
                    if (input == 'held-touch') {
                      held = await tester.startGesture(
                        tester.getCenter(dockResume),
                      );
                      await tester.pump(const Duration(milliseconds: 30));
                    } else {
                      await tester.pump(const Duration(milliseconds: 30));
                    }

                    // Apply substantive pending change at rev 14.
                    client.state = client.state.merge({'revision': 14});
                    switch (change) {
                      case 'swap-order':
                        client.queueItems = const [
                          {
                            'id': 'q2',
                            'text': 'Second queued item',
                            'status': 'pending',
                          },
                          {
                            'id': 'q1',
                            'text': 'First queued item',
                            'status': 'pending',
                          },
                        ];
                      case 'edit-head-text':
                        client.queueItems = const [
                          {
                            'id': 'q1',
                            'text': 'Edited first queued item',
                            'status': 'pending',
                          },
                          {
                            'id': 'q2',
                            'text': 'Second queued item',
                            'status': 'pending',
                          },
                        ];
                      case 'swap-head-id':
                        client.queueItems = const [
                          {
                            'id': 'q1-replaced',
                            'text': 'First queued item',
                            'status': 'pending',
                          },
                          {
                            'id': 'q2',
                            'text': 'Second queued item',
                            'status': 'pending',
                          },
                        ];
                      case 'add-head-attachment':
                        client.queueItems = const [
                          {
                            'id': 'q1',
                            'text': 'First queued item',
                            'status': 'pending',
                            'hasAttachments': true,
                            'attachmentIds': ['att-1'],
                          },
                          {
                            'id': 'q2',
                            'text': 'Second queued item',
                            'status': 'pending',
                          },
                        ];
                      case 'edit-tail-text':
                        client.queueItems = const [
                          {
                            'id': 'q1',
                            'text': 'First queued item',
                            'status': 'pending',
                          },
                          {
                            'id': 'q2',
                            'text': 'Edited second queued item',
                            'status': 'pending',
                          },
                        ];
                      case 'change-pagination':
                        client.onQueueOverride = () async =>
                            SessionQueue.fromJson({
                              'sessionId': testSession().id,
                              'paused': true,
                              'requiresResume': true,
                              'reason': 'cancelled',
                              'complete': false,
                              'nextCursor': 'cursor-2',
                              'data': const [
                                {
                                  'id': 'q1',
                                  'text': 'First queued item',
                                  'status': 'pending',
                                },
                                {
                                  'id': 'q2',
                                  'text': 'Second queued item',
                                  'status': 'pending',
                                },
                              ],
                            });
                    }
                    client.emitState();
                    client.invalidateQueue();
                    await tester.idle();
                    expect(controls.queueRevision, 14, reason: label);
                    expect(controls.queueFresh, isTrue, reason: label);

                    if (repaintAfter) {
                      await tester.pump(const Duration(milliseconds: 16));
                      await tester.pump(const Duration(milliseconds: 40));
                      expect(
                        tester.getSemantics(dockResume).id,
                        isNot(node12.id),
                        reason: '$label: semantics node ID must rotate after repaint',
                      );
                      if (input == 'delayed-semantics') {
                        expect(
                          focusIsInside(tester, dockResume),
                          isTrue,
                          reason: '$label: keyboard focus must survive semantics rotation',
                        );
                      }
                    }

                    if (input == 'held-touch') {
                      await held!.up();
                    } else {
                      tester.binding.platformDispatcher.onSemanticsActionEvent!(
                        SemanticsActionEvent(
                          type: SemanticsAction.tap,
                          viewId: tester.view.viewId,
                          nodeId: node12.id,
                        ),
                      );
                    }
                    await tester.idle();
                    await tester.pump(const Duration(milliseconds: 16));
                    await tester.pump(const Duration(milliseconds: 40));

                    expect(
                      client.dispatched,
                      isEmpty,
                      reason: '$label: stale action must not resume changed queue',
                    );

                    // Fresh action on repainted rev 14 dispatches once.
                    final node14 = tester.getSemantics(dockResume);
                    expect(node14.id, isNot(node12.id), reason: label);
                    if (input == 'held-touch') {
                      await tester.tap(dockResume);
                    } else {
                      tester.binding.platformDispatcher.onSemanticsActionEvent!(
                        SemanticsActionEvent(
                          type: SemanticsAction.tap,
                          viewId: tester.view.viewId,
                          nodeId: node14.id,
                        ),
                      );
                    }
                    await tester.idle();
                    await tester.pump(const Duration(milliseconds: 50));
                    expect(
                      client.dispatched,
                      [('queue-resume', 14, 'claude-code')],
                      reason: '$label: fresh action on rev 14 dispatches once',
                    );
                  } finally {
                    semantics.dispose();
                  }
                }
              }
            }
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        }
      },
    );

    testWidgets(
      'legacy QueueDock single-frame (16ms) window blocks stale press before or '
      'after reread via state+invalidate or session-ready, while equivalent '
      'noise rereads stay seamless',
      (tester) async {
        for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
          debugDefaultTargetPlatformOverride = platform;
          try {
            // 1) Shortest single-frame (16ms) window across drivers and timings.
            for (final useReady in [false, true]) {
              for (final change in ['edit-head-text', 'swap-order']) {
                for (final timing in ['down-before-reread', 'down-on-stale-12']) {
                  final label = '$platform/$useReady/$change/$timing';
                  final client = await openLegacyDockSession(
                    tester,
                    platform: platform,
                    withSchedule: false,
                  );
                  final pos = tester.getCenter(dockResume);
                  TestGesture? finger;
                  if (timing == 'down-before-reread') {
                    finger = await tester.startGesture(pos);
                  }

                  client.state = client.state.merge({'revision': 14});
                  client.queueItems = change == 'swap-order'
                      ? const [
                          {
                            'id': 'q2',
                            'text': 'Second queued item',
                            'status': 'pending',
                          },
                          {
                            'id': 'q1',
                            'text': 'First queued item',
                            'status': 'pending',
                          },
                        ]
                      : const [
                          {
                            'id': 'q1',
                            'text': 'Edited first queued item',
                            'status': 'pending',
                          },
                          {
                            'id': 'q2',
                            'text': 'Second queued item',
                            'status': 'pending',
                          },
                        ];
                  if (useReady) {
                    client.ready();
                  } else {
                    client.emitState();
                    client.invalidateQueue();
                  }
                  await tester.idle();

                  if (timing == 'down-on-stale-12') {
                    finger = await tester.startGesture(pos);
                  }

                  // Advance a single 16ms frame so rev 14 paints before pointer up.
                  await tester.pump(const Duration(milliseconds: 16));
                  await finger!.up();
                  await tester.idle();
                  await tester.pump(const Duration(milliseconds: 40));

                  expect(
                    client.dispatched,
                    isEmpty,
                    reason: '$label: single-frame repaint must not dispatch stale pointer',
                  );

                  await tester.tap(dockResume);
                  await tester.idle();
                  await tester.pump(const Duration(milliseconds: 40));
                  expect(
                    client.dispatched,
                    [('queue-resume', 14, 'claude-code')],
                    reason: '$label: fresh tap on rev 14 dispatches once',
                  );
                }
              }
            }

            // 2) Legal non-substantive noise rereads keep focus, semantics ID,
            //    and allow held-pointer release both before and after repaint.
            for (final repaintAfter in [false, true]) {
              final label = '$platform/noise/${repaintAfter ? 'after' : 'before'}';
              final client = await openLegacyDockSession(
                tester,
                platform: platform,
                withSchedule: false,
              );
              // Seed initial queue containing dispatched + unknown + 2 pending items.
              client.onQueueOverride = () async => SessionQueue.fromJson({
                'sessionId': testSession().id,
                'paused': true,
                'requiresResume': true,
                'reason': 'cancelled',
                'data': const [
                  {
                    'id': 'q1',
                    'text': 'First queued item',
                    'status': 'pending',
                    'actions': {'delete': {'available': true}},
                  },
                  {'id': 'd1', 'text': 'Done item', 'status': 'dispatched'},
                  {
                    'id': 'q2',
                    'text': 'Second queued item',
                    'status': 'pending',
                  },
                  {'id': 'u1', 'text': 'Unknown item', 'status': 'unknown'},
                ],
              });
              client.invalidateQueue();
              await tester.idle();
              await tester.pumpAndSettle();

              final controls = tester
                  .widget<QueueDock>(find.byType(QueueDock))
                  .controls;
              final genBefore = controls.queuePauseGeneration;
              final semantics = tester.ensureSemantics();
              try {
                final node12 = tester.getSemantics(dockResume);
                final finger = await tester.startGesture(
                  tester.getCenter(dockResume),
                );
                await tester.pump(const Duration(milliseconds: 30));

                // Move dispatched to front, unknown to end, reorder JSON keys,
                // and flip delete capability while keeping pending order [q1, q2].
                client.state = client.state.merge({'revision': 14});
                client.onQueueOverride = () async => SessionQueue.fromJson({
                  'reason': 'cancelled',
                  'requiresResume': true,
                  'paused': true,
                  'sessionId': testSession().id,
                  'data': const [
                    {'status': 'dispatched', 'text': 'Done item', 'id': 'd1'},
                    {
                      'status': 'pending',
                      'actions': {'delete': {'available': false}},
                      'text': 'First queued item',
                      'id': 'q1',
                    },
                    {
                      'text': 'Second queued item',
                      'id': 'q2',
                      'status': 'pending',
                    },
                    {'status': 'unknown', 'id': 'u1', 'text': 'Unknown item'},
                  ],
                });
                client.emitState();
                client.invalidateQueue();
                await tester.idle();
                expect(
                  controls.queuePauseGeneration,
                  genBefore,
                  reason: '$label: equivalent noise reread must keep generation',
                );

                if (repaintAfter) {
                  await tester.pump(const Duration(milliseconds: 16));
                  await tester.pump(const Duration(milliseconds: 40));
                }
                expect(
                  tester.getSemantics(dockResume).id,
                  node12.id,
                  reason: '$label: equivalent noise reread must keep semantics ID',
                );

                await finger.up();
                await tester.idle();
                await tester.pump(const Duration(milliseconds: 40));
                expect(
                  client.dispatched,
                  [('queue-resume', 14, 'claude-code')],
                  reason: '$label: equivalent noise reread must dispatch rev 14',
                );
              } finally {
                semantics.dispose();
              }
            }
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        }
      },
    );

    testWidgets(
      'QueueDock switching between unscheduled and scheduled projections '
      'never collides generations across batch end or direct head change',
      (tester) async {
        for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
          debugDefaultTargetPlatformOverride = platform;
          try {
            // 1) Unscheduled edit (rev 13) -> clear (rev 14, optionally running)
            //    with no intermediate frame -> scheduled new batch (rev 15).
            for (final driver in ['ready', 'state-clear', 'state-running']) {
              for (final input in ['held-touch', 'delayed-semantics']) {
                final label = '$platform/$driver/$input';
                final client = await openLegacyDockSession(
                  tester,
                  platform: platform,
                  withSchedule: false,
                );
                final controls = tester
                    .widget<QueueDock>(find.byType(QueueDock))
                    .controls;
                // Rev 13: still schedule: null, edit q1 text, paint 13.
                client.state = client.state.merge({
                  'revision': 13,
                  'schedule': null,
                });
                client.queueItems = const [
                  {
                    'id': 'q1',
                    'text': 'Edited first at 13',
                    'status': 'pending',
                  },
                  {
                    'id': 'q2',
                    'text': 'Second queued item',
                    'status': 'pending',
                  },
                ];
                if (driver == 'ready') {
                  client.ready();
                } else {
                  client.emitState();
                  client.invalidateQueue();
                }
                await tester.idle();
                await tester.pumpAndSettle();
                expect(find.text('Edited first at 13'), findsOneWidget);

                final semantics = tester.ensureSemantics();
                try {
                  final node13 = tester.getSemantics(dockResume);
                  TestGesture? held;
                  if (input == 'held-touch') {
                    held = await tester.startGesture(
                      tester.getCenter(dockResume),
                    );
                  }
                  await tester.pump(const Duration(milliseconds: 30));

                  // Rev 14: explicit clear & pause end (no intermediate frame).
                  client.queueItems = const [];
                  client.queuePaused = false;
                  client.queueReason = null;
                  client.state = client.state.merge({
                    'revision': 14,
                    'status': driver == 'state-running' ? 'running' : 'idle',
                    'turnId': driver == 'state-running' ? 'turn-14' : null,
                    'schedule': null,
                  });
                  if (driver == 'ready') {
                    client.ready();
                  } else {
                    client.emitState();
                    client.invalidateQueue();
                  }
                  await tester.idle();
                  expect(controls.queuePauseEnded, isTrue, reason: label);

                  // Rev 15: new batch with paused schedule; paint one 16ms frame.
                  client.queueItems = const [
                    {
                      'id': 'q-new-1',
                      'text': 'Brand new head 15',
                      'status': 'pending',
                    },
                    {
                      'id': 'q-new-2',
                      'text': 'Brand new tail 15',
                      'status': 'pending',
                    },
                  ];
                  client.queuePaused = true;
                  client.queueReason = 'cancelled';
                  client.state = client.state.merge({
                    'revision': 15,
                    'status': 'idle',
                    'turnId': null,
                    'schedule': {
                      'paused': true,
                      'reason': 'cancelled',
                      'revision': 3,
                    },
                  });
                  if (driver == 'ready') {
                    client.ready();
                  } else {
                    client.emitState();
                    client.invalidateQueue();
                  }
                  await tester.idle();
                  await tester.pump(const Duration(milliseconds: 16));
                  expect(find.text('Brand new head 15'), findsOneWidget);
                  expect(controls.queueFresh, isTrue, reason: label);

                  final node15 = tester.getSemantics(dockResume);
                  expect(
                    node15.id,
                    isNot(node13.id),
                    reason: '$label: node ID must rotate across schedule switch',
                  );

                  if (input == 'held-touch') {
                    await held!.up();
                  } else {
                    tester.binding.platformDispatcher.onSemanticsActionEvent!(
                      SemanticsActionEvent(
                        type: SemanticsAction.tap,
                        viewId: tester.view.viewId,
                        nodeId: node13.id,
                      ),
                    );
                  }
                  await tester.idle();
                  await tester.pump(const Duration(milliseconds: 40));
                  expect(
                    client.dispatched,
                    isEmpty,
                    reason:
                        '$label: old unscheduled action must not resume scheduled rev 15',
                  );

                  // Fresh action on painted rev 15 dispatches once.
                  if (input == 'held-touch') {
                    await tester.tap(dockResume);
                  } else {
                    tester.binding.platformDispatcher.onSemanticsActionEvent!(
                      SemanticsActionEvent(
                        type: SemanticsAction.tap,
                        viewId: tester.view.viewId,
                        nodeId: node15.id,
                      ),
                    );
                  }
                  await tester.idle();
                  await tester.pump(const Duration(milliseconds: 40));
                  expect(
                    client.dispatched,
                    [('queue-resume', 15, 'claude-code')],
                    reason: '$label: fresh action on rev 15 dispatches once',
                  );
                } finally {
                  semantics.dispose();
                }
              }
            }

            // 2) Direct unscheduled -> scheduled switch with swapped head (no clear).
            for (final repaintAfter in [false, true]) {
              final label = '$platform/direct-to-sched/$repaintAfter';
              final client = await openLegacyDockSession(
                tester,
                platform: platform,
                withSchedule: false,
              );
              final semantics = tester.ensureSemantics();
              try {
                final node12 = tester.getSemantics(dockResume);
                final held = await tester.startGesture(
                  tester.getCenter(dockResume),
                );
                await tester.pump(const Duration(milliseconds: 30));

                client.queueItems = const [
                  {
                    'id': 'q2',
                    'text': 'Second queued item',
                    'status': 'pending',
                  },
                  {
                    'id': 'q1',
                    'text': 'First queued item',
                    'status': 'pending',
                  },
                ];
                client.state = client.state.merge({
                  'revision': 14,
                  'schedule': {
                    'paused': true,
                    'reason': 'cancelled',
                    'revision': 3,
                  },
                });
                client.emitState();
                client.invalidateQueue();
                await tester.idle();
                if (repaintAfter) {
                  await tester.pump(const Duration(milliseconds: 16));
                  expect(
                    tester.getSemantics(dockResume).id,
                    isNot(node12.id),
                    reason: label,
                  );
                }
                await held.up();
                await tester.idle();
                await tester.pump(const Duration(milliseconds: 40));
                expect(client.dispatched, isEmpty, reason: label);

                await tester.tap(dockResume);
                await tester.idle();
                await tester.pump(const Duration(milliseconds: 40));
                expect(
                  client.dispatched,
                  [('queue-resume', 14, 'claude-code')],
                  reason: label,
                );
              } finally {
                semantics.dispose();
              }
            }
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        }
      },
    );

    testWidgets(
      'scheduled QueueDock losing schedule rejects stale action before and '
      'after repaint when pending head changes or reread is in flight, while '
      'equivalent schedule-cleared rereads stay seamless',
      (tester) async {
        for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
          debugDefaultTargetPlatformOverride = platform;
          try {
            // 1) Scheduled rev 12 [q1, q2] -> schedule: null rev 14 [q2, q1].
            for (final input in ['held-touch', 'delayed-semantics']) {
              for (final repaintAfter in [false, true]) {
                final label =
                    '$platform/sched-to-unsched/$input/${repaintAfter ? 'after' : 'before'}';
                final client = await openLegacyDockSession(
                  tester,
                  platform: platform,
                  withSchedule: true,
                );
                final controls = tester
                    .widget<QueueDock>(find.byType(QueueDock))
                    .controls;
                expect(controls.schedule, isNotNull, reason: label);

                final semantics = tester.ensureSemantics();
                try {
                  final node12 = tester.getSemantics(dockResume);
                  TestGesture? held;
                  if (input == 'held-touch') {
                    held = await tester.startGesture(
                      tester.getCenter(dockResume),
                    );
                  }
                  await tester.pump(const Duration(milliseconds: 30));

                  client.queueItems = const [
                    {
                      'id': 'q2',
                      'text': 'Second queued item',
                      'status': 'pending',
                    },
                    {
                      'id': 'q1',
                      'text': 'First queued item',
                      'status': 'pending',
                    },
                  ];
                  client.state = client.state.merge({
                    'revision': 14,
                    'schedule': null,
                  });
                  client.emitState();
                  client.invalidateQueue();
                  await tester.idle();
                  expect(controls.schedule, isNull, reason: label);
                  expect(controls.queueFresh, isTrue, reason: label);
                  expect(controls.queueRevision, 14, reason: label);
                  expect(controls.queue!.items.first.id, 'q2', reason: label);

                  if (repaintAfter) {
                    await tester.pump(const Duration(milliseconds: 16));
                    expect(
                      tester.getSemantics(dockResume).id,
                      isNot(node12.id),
                      reason: '$label: semantics ID must rotate after repaint',
                    );
                  }

                  if (input == 'held-touch') {
                    await held!.up();
                  } else {
                    tester.binding.platformDispatcher.onSemanticsActionEvent!(
                      SemanticsActionEvent(
                        type: SemanticsAction.tap,
                        viewId: tester.view.viewId,
                        nodeId: node12.id,
                      ),
                    );
                  }
                  await tester.idle();
                  await tester.pump(const Duration(milliseconds: 16));
                  await tester.pump(const Duration(milliseconds: 40));
                  expect(
                    client.dispatched,
                    isEmpty,
                    reason:
                        '$label: stale scheduled action must not resume changed unscheduled queue',
                  );

                  final node14 = tester.getSemantics(dockResume);
                  expect(node14.id, isNot(node12.id), reason: label);
                  if (input == 'held-touch') {
                    await tester.tap(dockResume);
                  } else {
                    tester.binding.platformDispatcher.onSemanticsActionEvent!(
                      SemanticsActionEvent(
                        type: SemanticsAction.tap,
                        viewId: tester.view.viewId,
                        nodeId: node14.id,
                      ),
                    );
                  }
                  await tester.idle();
                  await tester.pump(const Duration(milliseconds: 40));
                  expect(
                    client.dispatched,
                    [('queue-resume', 14, 'claude-code')],
                    reason: '$label: fresh action on rev 14 dispatches once',
                  );
                } finally {
                  semantics.dispose();
                }
              }
            }

            // 2) schedule cleared to null while queue reread is still in flight
            //    (!queueFresh): old schedule closure must not dispatch before read finishes.
            {
              final label = '$platform/sched-to-unsched-inflight';
              final client = await openLegacyDockSession(
                tester,
                platform: platform,
                withSchedule: true,
              );
              final controls = tester
                  .widget<QueueDock>(find.byType(QueueDock))
                  .controls;
              final pendingRead = Completer<SessionQueue>();
              final held = await tester.startGesture(
                tester.getCenter(dockResume),
              );
              await tester.pump(const Duration(milliseconds: 30));

              client.onQueueOverride = () => pendingRead.future;
              client.state = client.state.merge({
                'revision': 14,
                'schedule': null,
              });
              client.emitState();
              client.invalidateQueue();
              await tester.idle();
              expect(controls.schedule, isNull, reason: label);
              expect(controls.queueFresh, isFalse, reason: label);

              await held.up();
              await tester.idle();
              expect(
                client.dispatched,
                isEmpty,
                reason: '$label: must not dispatch while unscheduled reread is in flight',
              );

              pendingRead.complete(
                SessionQueue.fromJson({
                  'sessionId': testSession().id,
                  'paused': true,
                  'requiresResume': true,
                  'reason': 'cancelled',
                  'data': const [
                    {
                      'id': 'q2',
                      'text': 'Second queued item',
                      'status': 'pending',
                    },
                    {
                      'id': 'q1',
                      'text': 'First queued item',
                      'status': 'pending',
                    },
                  ],
                }),
              );
              await tester.idle();
              await tester.pumpAndSettle();
              expect(client.dispatched, isEmpty, reason: label);
            }

            // 3) Control: schedule cleared to null with EQUIVALENT [q1, q2]
            //    keeps semantics ID and dispatches rev 14 both before and after repaint.
            for (final repaintAfter in [false, true]) {
              final label =
                  '$platform/sched-to-unsched-equiv/${repaintAfter ? 'after' : 'before'}';
              final client = await openLegacyDockSession(
                tester,
                platform: platform,
                withSchedule: true,
              );
              final semantics = tester.ensureSemantics();
              try {
                final node12 = tester.getSemantics(dockResume);
                final held = await tester.startGesture(
                  tester.getCenter(dockResume),
                );
                await tester.pump(const Duration(milliseconds: 30));

                client.state = client.state.merge({
                  'revision': 14,
                  'schedule': null,
                });
                client.emitState();
                client.invalidateQueue();
                await tester.idle();

                if (repaintAfter) {
                  await tester.pump(const Duration(milliseconds: 16));
                  await tester.pump(const Duration(milliseconds: 40));
                }
                expect(
                  tester.getSemantics(dockResume).id,
                  node12.id,
                  reason: '$label: equivalent schedule-cleared reread keeps node ID',
                );

                await held.up();
                await tester.idle();
                await tester.pump(const Duration(milliseconds: 40));
                expect(
                  client.dispatched,
                  [('queue-resume', 14, 'claude-code')],
                  reason: '$label: equivalent schedule-cleared reread dispatches rev 14',
                );
              } finally {
                semantics.dispose();
              }
            }
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        }
      },
    );

    testWidgets(
      'live schedule paused=false immediately retires generation and blocks '
      'stale actions even while capability and queue rereads remain in flight',
      (tester) async {
        for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
          debugDefaultTargetPlatformOverride = platform;
          try {
            for (final useReady in [false, true]) {
              for (final input in ['held-touch', 'delayed-semantics']) {
                final label =
                    '$platform/${useReady ? 'ready' : 'state+inv'}/$input';
                final client = await openLegacyDockSession(
                  tester,
                  platform: platform,
                  withSchedule: true,
                );
                final controls = tester
                    .widget<QueueDock>(find.byType(QueueDock))
                    .controls;
                final initialGen = controls.queuePauseGeneration;

                final semantics = tester.ensureSemantics();
                try {
                  final node12 = tester.getSemantics(dockResume);
                  TestGesture? held;
                  if (input == 'held-touch') {
                    held = await tester.startGesture(
                      tester.getCenter(dockResume),
                    );
                  }
                  await tester.pump(const Duration(milliseconds: 30));

                  // Hold both capability and queue rereads in flight while live
                  // explicitly unpauses schedule (paused: false, revision: 4).
                  final capCompleter = Completer<SessionCapabilities>();
                  final queueCompleter = Completer<SessionQueue>();
                  var capRequested = false;
                  var queueRequested = false;
                  client.onCapabilitiesOverride = () {
                    capRequested = true;
                    return capCompleter.future;
                  };
                  client.onQueueOverride = () {
                    queueRequested = true;
                    return queueCompleter.future;
                  };
                  client.queueItems = const [];
                  client.queuePaused = false;
                  client.queueReason = null;
                  client.state = client.state.merge({
                    'revision': 14,
                    'schedule': {
                      'paused': false,
                      'reason': null,
                      'revision': 4,
                    },
                  });
                  if (useReady) {
                    client.ready();
                  } else {
                    client.emitState();
                    client.invalidateQueue(testSession().id, const [
                      'capabilities',
                      'queue',
                    ]);
                  }
                  await tester.idle();

                  if (!useReady) {
                    expect(capRequested, isTrue, reason: label);
                  }
                  expect(queueRequested, isTrue, reason: label);
                  expect(controls.queueFresh, isFalse, reason: label);
                  expect(controls.isQueuePaused, isFalse, reason: label);
                  expect(controls.canResumeSchedule, isFalse, reason: label);
                  expect(
                    controls.queuePauseGeneration,
                    greaterThan(initialGen),
                    reason:
                        '$label: explicit schedule.paused=false must advance generation immediately',
                  );

                  // Release held pointer or deliver old semantics tap BEFORE repaint.
                  if (input == 'held-touch') {
                    await held!.up();
                  } else {
                    tester.binding.platformDispatcher.onSemanticsActionEvent!(
                      SemanticsActionEvent(
                        type: SemanticsAction.tap,
                        viewId: tester.view.viewId,
                        nodeId: node12.id,
                      ),
                    );
                  }
                  await tester.idle();
                  expect(
                    client.dispatched,
                    isEmpty,
                    reason:
                        '$label: stale action must never dispatch once live schedule is unpaused',
                  );

                  // Cleanly settle pending completers before teardown.
                  client.onCapabilitiesOverride = null;
                  client.onQueueOverride = null;
                  if (!capCompleter.isCompleted) {
                    capCompleter.complete(
                      await client.sessionCapabilities(
                        testSession().id,
                        agent: 'claude-code',
                      ),
                    );
                  }
                  if (!queueCompleter.isCompleted) {
                    queueCompleter.complete(
                      await client.sessionQueue(
                        testSession().id,
                        agent: 'claude-code',
                      ),
                    );
                  }
                  await tester.idle();
                  await tester.pumpAndSettle();
                  expect(client.dispatched, isEmpty, reason: label);
                } finally {
                  semantics.dispose();
                }
              }
            }
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        }
      },
    );

    testWidgets(
      'same paused schedule revision returning after temporary null accepts '
      'equivalent first activation before repaint while rejecting new revision, '
      'changed head, in-flight read, or lost eligibility',
      (tester) async {
        for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
          debugDefaultTargetPlatformOverride = platform;
          try {
            // 1) Rev 12 (sched rev 3) -> rev 13 (schedule: null, painted 16ms)
            //    -> rev 14 (same sched rev 3, equivalent [q1, q2]): before
            //    repaint, all inputs succeed once with staleAction == false.
            for (final useReady in [false, true]) {
              for (final input in [
                'held-touch',
                'fresh-tap',
                'delayed-semantics',
                'enter',
                'space',
              ]) {
                final label =
                    '$platform/${useReady ? 'ready' : 'state+inv'}/$input';
                final client = await openLegacyDockSession(
                  tester,
                  platform: platform,
                  withSchedule: true,
                );
                final controls = tester
                    .widget<QueueDock>(find.byType(QueueDock))
                    .controls;
                final initialGen = controls.queuePauseGeneration;

                final semantics = tester.ensureSemantics();
                try {
                  final node12 = tester.getSemantics(dockResume);

                  // Rev 13: clear schedule to null, complete equivalent reread,
                  // paint one 16ms frame so QueueDock switches to legacy closure.
                  client.state = client.state.merge({
                    'revision': 13,
                    'schedule': null,
                  });
                  if (useReady) {
                    client.ready();
                  } else {
                    client.emitState();
                    client.invalidateQueue();
                  }
                  await tester.idle();
                  await tester.pump(const Duration(milliseconds: 16));
                  expect(
                    tester
                        .widget<QueueDock>(find.byType(QueueDock))
                        .scheduleResumeAction,
                    isNull,
                    reason: label,
                  );
                  expect(
                    tester.getSemantics(dockResume).id,
                    node12.id,
                    reason: label,
                  );

                  TestGesture? held;
                  if (input == 'held-touch') {
                    held = await tester.startGesture(
                      tester.getCenter(dockResume),
                    );
                    await tester.pump(const Duration(milliseconds: 30));
                  } else if (input == 'enter' || input == 'space') {
                    var focused = false;
                    for (var i = 0; i < 12; i++) {
                      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
                      await tester.pump();
                      if (focusIsInside(tester, dockResume)) {
                        focused = true;
                        break;
                      }
                    }
                    expect(focused, isTrue, reason: label);
                  }

                  // Rev 14: exact same paused schedule revision 3 returns with
                  // equivalent [q1, q2]; drain microtasks only (no repaint).
                  client.state = client.state.merge({
                    'revision': 14,
                    'schedule': {
                      'paused': true,
                      'reason': 'cancelled',
                      'revision': 3,
                    },
                  });
                  if (useReady) {
                    client.ready();
                  } else {
                    client.emitState();
                    client.invalidateQueue();
                  }
                  await tester.idle();

                  expect(controls.queueRevision, 14, reason: label);
                  expect(controls.queueFresh, isTrue, reason: label);
                  expect(controls.canResumeSchedule, isTrue, reason: label);
                  expect(
                    controls.queuePauseGeneration,
                    initialGen,
                    reason: label,
                  );
                  expect(
                    tester.getSemantics(dockResume).id,
                    node12.id,
                    reason: label,
                  );

                  switch (input) {
                    case 'held-touch':
                      await held!.up();
                    case 'fresh-tap':
                      await tester.tap(dockResume);
                    case 'delayed-semantics':
                      tester.binding.platformDispatcher.onSemanticsActionEvent!(
                        SemanticsActionEvent(
                          type: SemanticsAction.tap,
                          viewId: tester.view.viewId,
                          nodeId: node12.id,
                        ),
                      );
                    case 'enter':
                      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
                    case 'space':
                      await tester.sendKeyEvent(LogicalKeyboardKey.space);
                  }
                  await tester.idle();
                  await tester.pump(const Duration(milliseconds: 40));

                  expect(controls.staleAction, isFalse, reason: label);
                  expect(
                    client.dispatched,
                    [('queue-resume', 14, 'claude-code')],
                    reason:
                        '$label: equivalent same-revision schedule return must succeed on first activation',
                  );
                } finally {
                  semantics.dispose();
                }
              }
            }

            // 2) Negative controls after rev 13 (schedule: null, painted):
            //    new schedule rev 4, swapped head, in-flight reread, or lost
            //    eligibility must still reject before repaint.
            for (final controlCase in [
              'new-sched-rev',
              'swapped-head',
              'inflight-read',
              'requires-reconcile',
              'lost-capability',
            ]) {
              final label = '$platform/return-control/$controlCase';
              final client = await openLegacyDockSession(
                tester,
                platform: platform,
                withSchedule: true,
              );
              client.state = client.state.merge({
                'revision': 13,
                'schedule': null,
              });
              client.emitState();
              client.invalidateQueue();
              await tester.idle();
              await tester.pump(const Duration(milliseconds: 16));

              final pendingRead = Completer<SessionQueue>();
              switch (controlCase) {
                case 'new-sched-rev':
                  client.state = client.state.merge({
                    'revision': 14,
                    'schedule': {
                      'paused': true,
                      'reason': 'cancelled',
                      'revision': 4,
                    },
                  });
                case 'swapped-head':
                  client.queueItems = const [
                    {
                      'id': 'q2',
                      'text': 'Second queued item',
                      'status': 'pending',
                    },
                    {
                      'id': 'q1',
                      'text': 'First queued item',
                      'status': 'pending',
                    },
                  ];
                  client.state = client.state.merge({
                    'revision': 14,
                    'schedule': {
                      'paused': true,
                      'reason': 'cancelled',
                      'revision': 3,
                    },
                  });
                case 'inflight-read':
                  client.onQueueOverride = () => pendingRead.future;
                  client.state = client.state.merge({
                    'revision': 14,
                    'schedule': {
                      'paused': true,
                      'reason': 'cancelled',
                      'revision': 3,
                    },
                  });
                case 'requires-reconcile':
                  client.state = client.state.merge({
                    'revision': 14,
                    'schedule': {
                      'paused': true,
                      'reason': 'cancelled',
                      'revision': 3,
                      'requiresReconcile': true,
                    },
                  });
                case 'lost-capability':
                  client.queueResumeAvailable = false;
                  client.state = client.state.merge({
                    'revision': 14,
                    'schedule': {
                      'paused': true,
                      'reason': 'cancelled',
                      'revision': 3,
                    },
                  });
              }
              if (controlCase == 'lost-capability') {
                client.emitState();
                client.invalidateQueue(testSession().id, const [
                  'capabilities',
                  'queue',
                ]);
              } else {
                client.emitState();
                client.invalidateQueue();
              }
              await tester.idle();

              await tester.tap(dockResume);
              await tester.idle();
              expect(
                client.dispatched,
                isEmpty,
                reason: '$label: must reject before repaint',
              );

              if (controlCase == 'inflight-read') {
                client.onQueueOverride = null;
                pendingRead.complete(
                  await client.sessionQueue(
                    testSession().id,
                    agent: 'claude-code',
                  ),
                );
                await tester.idle();
              }
              await tester.pumpAndSettle();
            }
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        }
      },
    );
  });
}
