import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/conversations/approval_choices.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_controller.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/main.dart';
import 'package:agentkib_remote/ui/sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/primary_navigation.dart';
import 'support/sheet_actions.dart';

/// A catalog row; [pending] null leaves the mark out, as current computers do.
Map<String, Object?> _session(
  String id,
  String title, {
  bool? pending = true,
  String updated = '2026-10-15T08:00:00Z',
  bool archived = false,
  String availability = 'readable',
}) => {
  'id': id,
  'workspace_id': 'workspace-test',
  'agent': 'codex',
  'title': title,
  'availability': availability,
  'pendingInteraction': ?pending,
  'updated_at': updated,
  'archived': archived,
};

Map<String, Object?> _approval(String id) => {
  'requestId': id,
  'turnId': 'turn',
  'method': 'item/commandExecution/requestApproval',
  'supported': true,
  'toolName': 'exec_command',
  'cwd': '/synthetic/workspace',
  'command': 'flutter build ios',
  'availableDecisions': ['accept', 'decline'],
  'decisionOptions': [
    {
      'id': 'once',
      'label': 'Allow once',
      'scope': 'once',
      'decision': 'accept',
    },
    {
      'id': 'session',
      'label': 'Allow for session',
      'scope': 'session',
      'decision': 'acceptForSession',
    },
    {'id': 'deny', 'label': 'Deny', 'scope': 'once', 'decision': 'decline'},
  ],
};

Map<String, Object?> _question(String id) => {
  'requestId': id,
  'turnId': 'turn',
  'method': 'item/tool/requestUserInput',
  'supported': true,
  'questions': [
    {
      'id': 'style',
      'question': 'Which navigation style?',
      'options': [
        {'label': 'Native tabs'},
        {'label': 'Drawn bar'},
      ],
    },
  ],
};

class _Call {
  _Call(this.kind, this.sessionId, this.revision, this.payload);
  final String kind, sessionId;
  final int revision;
  final Object? payload;
}

/// Two waiting conversations: one with an approval, one with a question.
class _InboxClient extends FakeHostClient {
  _InboxClient(super.connection, {bool extended = true}) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'device': {
        ...approvedAccess().device!.json,
        'extendedApproval': extended,
      },
    });
  }

  final lives = <String, LiveState>{
    'approve-session': LiveState.fromJson({
      ...idleLive(3).json,
      'sessionId': 'approve-session',
      'approvals': [_approval('a1')],
    }),
    'question-session': LiveState.fromJson({
      ...idleLive(5).json,
      'sessionId': 'question-session',
      'questions': [_question('q1')],
    }),
  };
  final calls = <_Call>[];
  final pendingEntries = <PendingControl>[];
  Completer<void>? liveGate, capabilitiesGate;
  Object? approveFailure, liveFailure, catalogFailure, capabilitiesFailure;
  int capabilitiesReads = 0;
  Future<void> Function()? beforePendingRead;

  /// 模拟真实 HTTPS 线路的前后台事件；其它用例沿用 FakeHostClient 的线路。
  bool simulateRouteLifecycle = false;
  bool _foreground = true;
  ConnectionRouteState _route = ConnectionRouteState.public;
  final _routeEvents = StreamController<ConnectionRouteState>.broadcast(
    sync: true,
  );
  Completer<void>? _routeRecovery;

  @override
  ConnectionRouteState get routeState =>
      simulateRouteLifecycle ? _route : super.routeState;

  @override
  Stream<ConnectionRouteState> get routeChanges =>
      simulateRouteLifecycle ? _routeEvents.stream : super.routeChanges;

  @override
  void setForeground(bool value) {
    if (!simulateRouteLifecycle) return super.setForeground(value);
    if (_foreground == value) return;
    _foreground = value;
    if (!value) {
      _routeRecovery = Completer<void>();
      _route = ConnectionRouteState.recovering;
      _routeEvents.add(_route);
    }
  }

  void recoverRoute() {
    _route = ConnectionRouteState.public;
    _routeEvents.add(_route);
    _routeRecovery?.complete();
    _routeRecovery = null;
  }

  @override
  Future<Access> accessWhenAvailable() async {
    await _routeRecovery?.future;
    return super.accessWhenAvailable();
  }

  /// The catalog's mark for the two default rows.
  bool? mark = true;

  /// Replaces the default rows.
  List<Map<String, Object?>>? sessions;

  LiveState liveOf(String id) =>
      lives[id] ?? LiveState.fromJson({...idleLive().json, 'sessionId': id});

  int catalogReads = 0;

  @override
  Future<ConversationCatalog> catalog() async {
    ++catalogReads;
    if (catalogFailure case final failure?) throw failure;
    return ConversationCatalog.fromJson({
      'sessions':
          sessions ??
          [
            _session('approve-session', 'Rebuild iOS', pending: mark),
            _session('question-session', 'Navigation style', pending: mark),
          ],
      'workspaces': [
        {'id': 'workspace-test', 'name': 'Synthetic'},
      ],
    });
  }

  final sessionLiveReads = <String, int>{};

  /// 接下来读这个会话的实时状态要失败几次（像连接被重置）。
  final failLive = <String, int>{};

  /// 核对回执的次数。
  int reconciles = 0;

  @override
  Future<LiveState> live(String sessionId) async {
    sessionLiveReads[sessionId] = (sessionLiveReads[sessionId] ?? 0) + 1;
    await liveGate?.future;
    if (liveFailure case final failure?) throw failure;
    final failures = failLive[sessionId] ?? 0;
    if (failures > 0) {
      failLive[sessionId] = failures - 1;
      throw const ApiException('connection_closed');
    }
    return liveOf(sessionId);
  }

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async {
    ++capabilitiesReads;
    await capabilitiesGate?.future;
    if (capabilitiesFailure case final failure?) throw failure;
    return super.sessionCapabilities(sessionId, agent: agent);
  }

  @override
  Future<List<PendingControl>> pendingControls() async {
    await beforePendingRead?.call();
    return pendingEntries;
  }

  @override
  Future<List<PendingControl>> reconcilePending() async {
    reconciles++;
    return pendingEntries;
  }

  /// 目录流；测试通过它报告电脑上的变化。
  final catalogEvents = StreamController<ConversationUpdate>.broadcast();

  /// 打开过的会话流；收件箱一条都不该开。
  final sessionStreams = <String>[];

  void catalogEvent(String type) => catalogEvents.add(
    ConversationUpdate(
      state: ConversationState(sessionId: ''),
      event: HostEvent(type: type),
      connected: type != 'disconnected',
    ),
  );

  @override
  void close() {
    unawaited(catalogEvents.close());
    unawaited(_routeEvents.close());
    super.close();
  }

  @override
  Stream<ConversationUpdate> watchSession(String sessionId) {
    if (sessionId.isEmpty) return catalogEvents.stream;
    sessionStreams.add(sessionId);
    // A computer that fails live reads stays silent on the stream too.
    if (liveFailure != null) {
      return StreamController<ConversationUpdate>().stream;
    }
    late final StreamController<ConversationUpdate> stream;
    stream = StreamController<ConversationUpdate>(
      onListen: () => stream.add(
        ConversationUpdate(
          state: ConversationState(
            sessionId: sessionId,
            live: liveOf(sessionId),
            ready: true,
          ),
          event: const HostEvent(type: 'session-ready'),
        ),
      ),
    );
    return stream.stream;
  }

  @override
  Future<ControlResult> approve(
    ControlContext context, {
    required Approval approval,
    String? decision,
    Object? nativeDecision,
    bool confirmExtendedScope = false,
  }) async {
    calls.add(
      _Call('approve', context.sessionId, context.expectedRevision, {
        'decision': decision,
        'nativeDecision': nativeDecision,
        'confirmExtendedScope': confirmExtendedScope,
      }),
    );
    if (approveFailure case final failure?) {
      pendingEntries.add(
        PendingControl(
          requestId: '00000000-0000-4000-8000-000000000001',
          kind: 'approve',
          sessionId: context.sessionId,
        ),
      );
      throw failure;
    }
    return ControlResult.fromJson({'accepted': true});
  }

  @override
  Future<ControlResult> approveInteraction(
    ControlContext context, {
    required Approval approval,
    required InteractionDecision interactionDecision,
    bool confirmExtendedScope = false,
  }) async {
    calls.add(
      _Call('approve', context.sessionId, context.expectedRevision, {
        'decision': interactionDecision.id,
        'confirmExtendedScope': confirmExtendedScope,
      }),
    );
    return ControlResult.fromJson({'accepted': true});
  }

  @override
  Future<ControlResult> answer(
    ControlContext context, {
    required UserQuestionRequest question,
    required Map<String, List<String>> answers,
    Map<String, String>? answerNotes,
  }) async {
    calls.add(
      _Call('answer', context.sessionId, context.expectedRevision, {
        ...answers,
        '_answerNotes': ?answerNotes,
      }),
    );
    return ControlResult.fromJson({'accepted': true});
  }
}

Future<(HostRepository, _InboxClient)> _mount(
  WidgetTester tester, {
  bool extended = true,
  Locale locale = const Locale('en'),
  void Function(_InboxClient client)? setup,
}) async {
  late _InboxClient client;
  final secrets = MemorySecrets();
  final clock = tester.binding.clock, start = clock.now();
  final host = HostRepository(
    secrets,
    catalogElapsed: () => clock.now().difference(start),
    clientFactory: (connection, _, _) {
      client = _InboxClient(connection, extended: extended);
      setup?.call(client);
      return client;
    },
  );
  await host.connect('https://synthetic.example.test', name: 'Studio');
  // Start these inbox scenarios after the initial catalog read's pacing window.
  await tester.pump(const Duration(seconds: 5));
  final preferences = Preferences()
    ..locale = locale
    ..reduceTransparency = true
    ..reduceMotion = true;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        preferencesProvider.overrideWith((_) => preferences),
        hostProvider.overrideWith((_) => host),
      ],
      child: const AgentKibApp(),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  return (host, client);
}

Finder _badge(String value) =>
    find.descendant(of: primaryNavigation, matching: find.text(value));

InboxController _inbox(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AgentKibApp)),
).read(inboxProvider);

/// Allow a due catalog read and the inbox reread it wakes to settle.
Future<void> _afterChange(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('lists approvals and questions with an exact badge', (
    tester,
  ) async {
    await _mount(tester);
    expect(
      find.textContaining('Needs you', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('Rebuild iOS'), findsOneWidget);
    expect(find.text('flutter build ios'), findsOneWidget);
    expect(find.text('Which navigation style?'), findsOneWidget);
    expect(_badge('2'), findsOneWidget);
    expect(find.text('All caught up'), findsNothing);
    expect(_inbox(tester).statusUnconfirmed, isFalse);
    expect(find.byKey(const ValueKey('inbox-status')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'running conversations do not imply pending requests or a global empty state',
    (tester) async {
      final (_, client) = await _mount(
        tester,
        setup: (client) => client.sessions = [
          for (var index = 0; index < 4; index++)
            {
              ..._session('running-$index', 'Running $index', pending: false),
              'continuation': {
                'status': 'running',
                'executionLocation': 'agentkib',
              },
            },
        ],
      );
      final inbox = _inbox(tester);
      expect(inbox.hasItems, isFalse);
      expect(inbox.count, 0);
      expect(inbox.statusUnconfirmed, isFalse);
      expect(client.sessionLiveReads, isEmpty);
      expect(find.byKey(const ValueKey('inbox-running')), findsOneWidget);
      for (var index = 0; index < 4; index++) {
        expect(
          find.byKey(ValueKey('inbox-running:running-$index')),
          findsOneWidget,
        );
      }
      expect(find.byKey(const ValueKey('inbox-status')), findsOneWidget);
      expect(find.text('No items need your attention'), findsOneWidget);
      expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
      expect(
        find.byKey(const ValueKey('inbox-check-unconfirmed')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('allow once sends only the one-time decision, then leaves', (
    tester,
  ) async {
    final (_, client) = await _mount(tester);
    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    expect(client.calls, hasLength(1));
    final call = client.calls.single;
    expect(call.kind, 'approve');
    expect(call.sessionId, 'approve-session');
    expect(call.revision, 3);
    expect(call.payload, {
      'decision': null,
      'nativeDecision': 'accept',
      'confirmExtendedScope': false,
    });
    expect(find.text('Allowed'), findsOneWidget);
    expect(find.text('flutter build ios'), findsNothing);
    // The live state still lists the request; the badge counts it no more.
    expect(_badge('1'), findsOneWidget);
    await tester.pump(InboxController.doneDuration);
    await tester.pumpAndSettle();
    expect(find.text('Allowed'), findsNothing);
  });

  testWidgets('a broader grant is confirmed before it is sent', (tester) async {
    final (_, client) = await _mount(tester);
    await tester.tap(find.text('More options'));
    await tester.pumpAndSettle();
    expect(find.text('Full request'), findsOneWidget);
    expect(find.text('This time'), findsOneWidget);
    await tester.tap(find.text('This session'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('approval-allow')));
    await tester.pumpAndSettle();
    expect(find.text('Grant more than this request?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(client.calls, isEmpty);

    await tester.tap(find.text('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('This session'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('approval-allow')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(client.calls.single.payload, {
      'decision': null,
      'nativeDecision': 'acceptForSession',
      'confirmExtendedScope': true,
    });
  });

  testWidgets('high-risk approval uses the host choices for any scope', (
    tester,
  ) async {
    final (_, client) = await _mount(
      tester,
      extended: false,
      setup: (client) {
        client.identity = Access.fromJson({
          ...client.identity!.json,
          'pendingInteractions': {'version': 1},
        });
        final live = client.lives['approve-session']!;
        client.lives['approve-session'] = LiveState.fromJson({
          ...live.json,
          'turnId': 'turn',
          'runtimeBootId': 'runtime-test',
          'pendingInteractions': [
            {
              'version': 1,
              'kind': 'approval',
              'binding': {
                'sessionId': live.sessionId,
                'runtimeBootId': 'runtime-test',
                'turnId': 'turn',
                'requestId': 'a1',
                'revision': live.revision,
              },
              'risk': {'level': 'high', 'reason': 'git-push'},
              'decisions': [
                {
                  'id': 'one',
                  'kind': 'allow',
                  'scope': 'once',
                  'available': false,
                },
                {
                  'id': 'host-session',
                  'kind': 'allow',
                  'scope': 'session',
                  'available': true,
                  'verification': 'device-user-verification',
                },
                {
                  'id': 'choice:native-test',
                  'kind': 'native',
                  'scope': 'unknown',
                  'label': 'Use workspace policy',
                  'available': true,
                },
              ],
            },
          ],
        });
      },
    );
    expect(find.text('High risk'), findsOneWidget);
    final allowOnce = find.widgetWithText(FilledButton, 'Allow once');
    expect(tester.widget<FilledButton>(allowOnce).onPressed, isNull);
    await tester.tap(find.text('More options'));
    await tester.pumpAndSettle();
    expect(find.text('This session'), findsOneWidget);
    expect(find.text('Use workspace policy'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('approval-allow')));
    await tester.pumpAndSettle();
    expect(find.text('Grant more than this request?'), findsOneWidget);
    expect(client.calls, isEmpty);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(client.calls.single.payload, {
      'decision': 'host-session',
      'confirmExtendedScope': true,
    });
  });

  testWidgets('two taps on the same approval dispatch the decision once', (
    tester,
  ) async {
    final (_, client) = await _mount(tester);
    final allow = find.text('Allow once');
    await tester.tap(allow);
    await tester.tap(allow);
    await tester.pumpAndSettle();
    expect(client.calls, hasLength(1));
    expect(client.calls.single.kind, 'approve');
    expect(find.text('Allowed'), findsOneWidget);
    // The synthetic live endpoint still repeats the same request.
    await tester.pump(InboxController.doneDuration);
    await tester.pumpAndSettle();
    expect(allow, findsNothing);
    expect(client.calls, hasLength(1));
  });

  testWidgets('the sheet starts at this request only', (tester) async {
    final (_, client) = await _mount(tester);
    await tester.tap(find.text('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('approval-allow')));
    await tester.pumpAndSettle();
    expect(find.text('Grant more than this request?'), findsNothing);
    expect((client.calls.single.payload! as Map)['nativeDecision'], 'accept');
  });

  testWidgets('an unknown outcome turns into verification, never a resend', (
    tester,
  ) async {
    final (host, client) = await _mount(tester);
    client.approveFailure = const ApiException(
      'connection_closed',
      controlOutcome: 'unknown',
    );
    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    expect(client.calls, hasLength(1));
    expect(host.pending, hasLength(1));
    expect(find.byKey(const ValueKey('inbox-verify')), findsNothing);
    expect(find.text('Allowed'), findsNothing);
    // With a pending control the conversation cannot act; nothing is resent.
    final allow = find.text('Allow once');
    if (allow.evaluate().isNotEmpty) {
      await tester.tap(allow, warnIfMissed: false);
      await tester.pumpAndSettle();
    }
    expect(client.calls, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('answers go through the conversation control path', (
    tester,
  ) async {
    final (_, client) = await _mount(tester);
    await tester.ensureVisible(find.text('Native tabs'));
    await tester.tap(find.text('Native tabs'));
    await tester.pumpAndSettle();
    final submit = find.text('Submit');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    final call = client.calls.single;
    expect(call.kind, 'answer');
    expect(call.sessionId, 'question-session');
    expect(call.payload, {
      'style': ['Native tabs'],
    });
    expect(find.text('Answered'), findsOneWidget);
  });

  testWidgets('a late live response after changing computers is dropped', (
    tester,
  ) async {
    late _InboxClient first;
    final secrets = MemorySecrets();
    var created = 0;
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) {
        final client = _InboxClient(connection);
        if (created++ == 0) {
          first = client..liveGate = Completer<void>();
        } else {
          client.lives.clear();
          client.lives['approve-session'] = LiveState.fromJson({
            ...idleLive().json,
            'sessionId': 'approve-session',
          });
          client.lives['question-session'] = LiveState.fromJson({
            ...idleLive().json,
            'sessionId': 'question-session',
          });
        }
        return client;
      },
    );
    await host.connect('https://first.example.test');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          preferencesProvider.overrideWith(
            (_) => Preferences()
              ..locale = const Locale('en')
              ..reduceTransparency = true
              ..reduceMotion = true,
          ),
          hostProvider.overrideWith((_) => host),
        ],
        child: const AgentKibApp(),
      ),
    );
    await tester.pump();
    expect(find.text('flutter build ios'), findsNothing);
    await host.connect('https://second.example.test');
    first.liveGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('flutter build ios'), findsNothing);
    expect(find.text('Which navigation style?'), findsNothing);
    expect(find.text('All caught up'), findsNothing);
    expect(find.byKey(const ValueKey('inbox-status')), findsOneWidget);
    expect(find.byKey(const ValueKey('review-unsupported')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a failed background refresh retains cards and suspends controls until '
    'the same controllers finish a fresh read',
    (tester) async {
      final (host, client) = await _mount(tester);
      final inbox = _inbox(tester);
      final controllers = inbox.sessions;
      final approvalController = controllers.firstWhere(
        (c) => c.session.id == 'approve-session',
      );
      final questionController = controllers.firstWhere(
        (c) => c.session.id == 'question-session',
      );
      approvalController.updateDraft('Keep the synthetic draft');
      // 先开启一轮的冷却；读失败和恢复都不应绕过这五秒。
      client.catalogEvent('catalog-invalidated');
      await _afterChange(tester);
      final previousLive = approvalController.live;
      final approval = previousLive!.approvals.single;
      final question = questionController.live!.questions.single;
      final before = Map.of(client.sessionLiveReads);
      client.catalogFailure = const ApiException('connection_closed');
      await expectLater(
        host.refresh(background: true),
        throwsA(isA<ApiException>()),
      );
      await tester.pump();

      expect(host.canDisplayConnectedContent, isTrue);
      expect(host.catalogIsStale, isTrue);
      expect(inbox.sessions, orderedEquals(controllers));
      expect(approvalController.live, same(previousLive));
      expect(inbox.count, 2);
      expect(inbox.waitingSessionIds, {'approve-session', 'question-session'});
      expect(find.text('flutter build ios'), findsOneWidget);
      expect(find.text('Which navigation style?'), findsOneWidget);
      expect(controllers.every((c) => c.suspended && !c.canControl), isTrue);
      await expectLater(
        inbox.approve(
          approvalController,
          approval,
          ApprovalChoices.of(approval, extended: true).once!,
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.code, 'code', 'approval_changed')
              .having((e) => e.controlOutcome, 'outcome', 'not-dispatched'),
        ),
      );
      await expectLater(
        inbox.answer(questionController, question, {
          'style': ['Native tabs'],
        }),
        throwsA(
          isA<ApiException>()
              .having((e) => e.code, 'code', 'question_changed')
              .having((e) => e.controlOutcome, 'outcome', 'not-dispatched'),
        ),
      );
      expect(client.calls, isEmpty);

      client
        ..catalogFailure = null
        ..liveGate = Completer<void>()
        ..capabilitiesGate = Completer<void>();
      client.lives['approve-session'] = LiveState.fromJson({
        ...previousLive.json,
        'revision': 4,
      });
      await host.refresh(background: true);
      await tester.pump();
      expect(inbox.sessions, orderedEquals(controllers));
      expect(client.sessionLiveReads, before);
      await tester.pump(InboxController.rereadInterval);
      expect(approvalController.loading, isTrue);
      expect(approvalController.live, same(previousLive));
      expect(find.text('flutter build ios'), findsOneWidget);
      expect(approvalController.canControl, isFalse);

      client.liveGate!.complete();
      await tester.pump();
      expect(approvalController.live!.revision, 4);
      expect(approvalController.canControl, isFalse);
      client.capabilitiesGate!.complete();
      await tester.pumpAndSettle();
      expect(inbox.sessions, orderedEquals(controllers));
      expect(controllers.every((c) => !c.suspended && c.canControl), isTrue);
      expect(approvalController.draftText, 'Keep the synthetic draft');
      for (final controller in controllers) {
        expect(
          client.sessionLiveReads[controller.session.id],
          before[controller.session.id]! + 1,
        );
      }
      expect(client.calls, isEmpty);
      expect(client.sessionStreams, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a failed capability read during recovery must finish before controls resume',
    (tester) async {
      final (host, client) = await _mount(
        tester,
        setup: (client) =>
            client.sessions = [_session('approve-session', 'Rebuild iOS')],
      );
      final inbox = _inbox(tester);
      final controllers = inbox.sessions;
      final capabilitiesBefore = client.capabilitiesReads;
      client.catalogFailure = const ApiException('connection_closed');
      await expectLater(
        host.refresh(background: true),
        throwsA(isA<ApiException>()),
      );
      client
        ..catalogFailure = null
        ..capabilitiesFailure = const ApiException('connection_closed');
      await host.refresh(background: true);
      await tester.pumpAndSettle();
      expect(inbox.sessions, orderedEquals(controllers));
      expect(controllers.every((c) => c.live != null && !c.canControl), isTrue);
      expect(client.capabilitiesReads, capabilitiesBefore + 1);
      expect(find.text('flutter build ios'), findsOneWidget);

      client.capabilitiesFailure = null;
      await tester.pump(InboxController.rereadInterval);
      await tester.pumpAndSettle();
      expect(client.capabilitiesReads, capabilitiesBefore + 2);
      expect(controllers.every((c) => c.canControl), isTrue);
      expect(client.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  for (final change in ['boot', 'device', 'revoked', 'computer']) {
    testWidgets(
      '$change invalidation immediately clears retained requests and decisions',
      (tester) async {
        final (host, client) = await _mount(tester);
        final inbox = _inbox(tester);
        final controllers = inbox.sessions;
        final approvalController = controllers.firstWhere(
          (c) => c.session.id == 'approve-session',
        );
        final approval = approvalController.live!.approvals.single;
        await inbox.approve(
          approvalController,
          approval,
          ApprovalChoices.of(approval, extended: true).once!,
        );
        await tester.pumpAndSettle();
        final done = inbox.done.keys.single;
        client.catalogFailure = const ApiException('connection_closed');
        await expectLater(
          host.refresh(background: true),
          throwsA(isA<ApiException>()),
        );
        await tester.pump();
        expect(inbox.sessions, orderedEquals(controllers));
        expect(inbox.done, contains(done));
        expect(find.text('Allowed'), findsOneWidget);
        expect(find.text('Which navigation style?'), findsOneWidget);

        if (change == 'computer') {
          host.disconnect();
        } else {
          client.identity = Access.fromJson({
            ...client.identity!.json,
            if (change == 'boot') 'bootId': 'another-synthetic-boot',
            if (change == 'device')
              'device': {
                ...client.identity!.device!.json,
                'id': 'another-phone',
              },
            if (change == 'revoked') 'status': 'ended',
          });
          host.synchronizeAccess();
        }
        // 不必等计时器或下一轮目录读取；失效身份不能借旧内容恢复权限。
        expect(inbox.sessions, isEmpty);
        expect(inbox.done, isEmpty);
        expect(inbox.count, 0);
        expect(controllers.every((c) => !c.valid && c.live == null), isTrue);
        await approvalController.initialize(preserveLive: true);
        expect(approvalController.live, isNull);
        await tester.pumpAndSettle();
        expect(find.text('Which navigation style?'), findsNothing);
        expect(client.calls, hasLength(1));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('hiding the app stops the inbox; coming back reads it again', (
    tester,
  ) async {
    final (host, client) = await _mount(tester);
    final before = Map.of(client.sessionLiveReads);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    final inbox = ProviderScope.containerOf(
      tester.element(find.byType(AgentKibApp)),
    ).read(inboxProvider);
    expect(inbox.sessions.every((c) => !c.connected), isTrue);
    expect(inbox.statusUnconfirmed, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    for (final id in ['approve-session', 'question-session']) {
      expect(client.sessionLiveReads[id], greaterThan(before[id]!), reason: id);
    }
    expect(find.text('flutter build ios'), findsOneWidget);
    expect(find.text('Which navigation style?'), findsOneWidget);
    expect(_badge('2'), findsOneWidget);
    expect(host.pending, isEmpty);
    expect(inbox.statusUnconfirmed, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('foreground recovery keeps cards until fresh reads complete', (
    tester,
  ) async {
    final (_, client) = await _mount(tester);
    final inbox = _inbox(tester);
    final controllers = inbox.sessions;
    final previousLive = controllers.map((c) => c.live).toList();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    client
      ..liveGate = Completer<void>()
      ..capabilitiesGate = Completer<void>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    expect(inbox.sessions, orderedEquals(controllers));
    expect(inbox.statusUnconfirmed, isTrue);
    for (var i = 0; i < controllers.length; i++) {
      expect(controllers[i].live, same(previousLive[i]));
      expect(controllers[i].loading, isTrue);
      expect(controllers[i].canControl, isFalse);
    }
    expect(find.text('flutter build ios'), findsOneWidget);
    expect(find.text('Which navigation style?'), findsOneWidget);
    client.liveGate!.complete();
    await tester.pump();
    expect(controllers.every((c) => !c.canControl), isTrue);
    // 恢复中的能力读取若失败，重试也必须完整读完，不能只靠 live 放开控制。
    client.capabilitiesFailure = const ApiException('connection_closed');
    client.capabilitiesGate!.complete();
    await tester.pumpAndSettle();
    expect(controllers.every((c) => !c.canControl), isTrue);
    expect(find.text('flutter build ios'), findsOneWidget);
    expect(find.text('Which navigation style?'), findsOneWidget);
    client.capabilitiesFailure = null;
    await tester.pump(InboxController.rereadInterval * 2);
    await tester.pumpAndSettle();
    // 各会话按自己的失败时间排队，第二个可能在下一轮才重试。
    await tester.pump(InboxController.rereadInterval);
    await tester.pumpAndSettle();
    expect(inbox.sessions, orderedEquals(controllers));
    expect(controllers.every((c) => c.canControl), isTrue);
    expect(inbox.statusUnconfirmed, isFalse);
    expect(client.calls, isEmpty);
    expect(client.sessionStreams, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('route and lifecycle recovery share one conversation reload', (
    tester,
  ) async {
    final (host, client) = await _mount(
      tester,
      setup: (client) => client.simulateRouteLifecycle = true,
    );
    final inbox = _inbox(tester);
    final controllers = inbox.sessions;
    final before = Map.of(client.sessionLiveReads);
    final slowPending = Completer<void>();
    var pendingReads = 0;
    client.beforePendingRead = () async {
      // 第一遍是 Host 刷新目录后的记录读取，第二遍是 Inbox 的恢复轮次。
      // 后者若慢于 lifecycle resume，会在 resume 已完成后再次初始化同一会话。
      if (++pendingReads == 2) await slowPending.future;
    };
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(host.routeState, ConnectionRouteState.recovering);
    expect(controllers.every((c) => c.suspended), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    client.recoverRoute();
    await tester.pump();
    // 让 lifecycle resume 先完成，再释放 Inbox 的慢读取，覆盖 await 两侧的竞态。
    expect(controllers.every((c) => c.canControl), isTrue);
    slowPending.complete();
    await tester.pumpAndSettle();

    expect(inbox.sessions, orderedEquals(controllers));
    for (final controller in controllers) {
      expect(
        client.sessionLiveReads[controller.session.id],
        before[controller.session.id]! + 1,
      );
    }
    expect(pendingReads, 1);
    expect(find.text('flutter build ios'), findsOneWidget);
    expect(find.text('Which navigation style?'), findsOneWidget);
    expect(client.calls, isEmpty);
    expect(client.sessionStreams, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('follows conversations without opening their event streams', (
    tester,
  ) async {
    final (_, client) = await _mount(
      tester,
      setup: (client) => client.mark = null,
    );
    expect(find.text('flutter build ios'), findsOneWidget);
    expect(find.text('Which navigation style?'), findsOneWidget);
    final inbox = _inbox(tester);
    expect(inbox.sessions, hasLength(2));
    expect(inbox.sessions.every((c) => !c.watch && c.connected), isTrue);
    expect(client.sessionStreams, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final change in [
    'catalog-invalidated',
    'access-changed',
    'control-changed',
  ]) {
    testWidgets('$change reads the followed conversations again', (
      tester,
    ) async {
      final (_, client) = await _mount(
        tester,
        setup: (client) => client.mark = null,
      );
      final before = Map.of(client.sessionLiveReads);
      final catalogReads = client.catalogReads;
      // 电脑上那个审批已经处理掉了，另一个会话也来了一个审批。
      client.lives['approve-session'] = LiveState.fromJson({
        ...client.lives['approve-session']!.json,
        'revision': 4,
        'approvals': [],
      });
      client.lives['question-session'] = LiveState.fromJson({
        ...client.lives['question-session']!.json,
        'revision': 6,
        'approvals': [
          {..._approval('a2'), 'command': 'flutter test'},
        ],
      });
      client.catalogEvent(change);
      await _afterChange(tester);
      for (final id in ['approve-session', 'question-session']) {
        expect(client.sessionLiveReads[id], before[id]! + 1, reason: id);
      }
      expect(find.text('flutter build ios'), findsNothing);
      expect(find.text('flutter test'), findsOneWidget);
      expect(find.text('Which navigation style?'), findsOneWidget);
      expect(_badge('2'), findsOneWidget);
      expect(_inbox(tester).waitingSessionIds, {'question-session'});
      if (change == 'control-changed') {
        expect(client.catalogReads, catalogReads);
      }
      expect(client.sessionStreams, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('changes close together are read again once per interval', (
    tester,
  ) async {
    final (_, client) = await _mount(
      tester,
      setup: (client) => client.mark = null,
    );
    final before = Map.of(client.sessionLiveReads);
    int reads(String id) => client.sessionLiveReads[id]! - before[id]!;
    client.catalogEvent('catalog-invalidated');
    await _afterChange(tester);
    expect(reads('approve-session'), 1);
    // 有会话在跑时电脑会不停地报告变化。
    for (var i = 0; i < 3; i++) {
      client.catalogEvent('catalog-invalidated');
      await _afterChange(tester);
    }
    expect(reads('approve-session'), 1);
    await tester.pump(InboxController.rereadInterval);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 2);
    expect(reads('question-session'), 2);
    // 没有新的变化就不再读。
    await tester.pump(InboxController.rereadInterval * 2);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 2);
    expect(client.sessionStreams, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the catalog stream coming back reads them again', (
    tester,
  ) async {
    final (_, client) = await _mount(
      tester,
      setup: (client) => client.mark = null,
    );
    final before = Map.of(client.sessionLiveReads);
    // 连上后的第一个 ready 不算变化。
    client.catalogEvent('session-ready');
    await _afterChange(tester);
    expect(client.sessionLiveReads, before);
    client
      ..catalogEvent('disconnected')
      ..catalogEvent('connected')
      ..catalogEvent('session-ready');
    await _afterChange(tester);
    for (final id in ['approve-session', 'question-session']) {
      expect(client.sessionLiveReads[id], before[id]! + 1, reason: id);
    }
    expect(_badge('2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a decision reads only its own conversation again', (
    tester,
  ) async {
    final (_, client) = await _mount(tester);
    final before = Map.of(client.sessionLiveReads);
    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    expect(client.calls.single.kind, 'approve');
    expect(
      client.sessionLiveReads['approve-session'],
      before['approve-session']! + 1,
    );
    expect(
      client.sessionLiveReads['question-session'],
      before['question-session'],
    );
    expect(client.sessionStreams, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed re-read is tried again, backing off while it fails', (
    tester,
  ) async {
    final (_, client) = await _mount(
      tester,
      setup: (client) {
        client.mark = null;
        // 一开始只有提问，还没有审批。
        client.lives['approve-session'] = LiveState.fromJson({
          ...client.lives['approve-session']!.json,
          'approvals': [],
        });
      },
    );
    expect(_badge('1'), findsOneWidget);
    final before = Map.of(client.sessionLiveReads);
    int reads(String id) => client.sessionLiveReads[id]! - before[id]!;
    // 电脑上那个会话请求审批，报告这次变化后就安静了；收件箱前两次读都失败。
    client.lives['approve-session'] = LiveState.fromJson({
      ...client.lives['approve-session']!.json,
      'revision': 4,
      'approvals': [_approval('a1')],
    });
    client.failLive['approve-session'] = 2;
    client.catalogEvent('catalog-invalidated');
    await _afterChange(tester);
    expect(reads('approve-session'), 1);
    expect(find.text('flutter build ios'), findsNothing);
    expect(_badge('1'), findsOneWidget);

    // 隔一个间隔重试，只重读失败的那个会话；这次仍失败。
    await tester.pump(InboxController.rereadInterval);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 2);
    expect(reads('question-session'), 1);
    expect(find.text('flutter build ios'), findsNothing);

    // 连着失败就把间隔翻倍：再过一个间隔还不重试，过两个才重试。
    await tester.pump(InboxController.rereadInterval);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 2);
    await tester.pump(InboxController.rereadInterval);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 3);
    expect(find.text('flutter build ios'), findsOneWidget);
    expect(_badge('2'), findsOneWidget);
    expect(_inbox(tester).waitingSessionIds, {
      'approve-session',
      'question-session',
    });

    // 读成功后不再重试。
    await tester.pump(InboxController.rereadInterval * 8);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 3);
    expect(reads('question-session'), 1);

    // 卡片能照常审批，带的是重读到的 revision。
    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    expect(client.calls.single.kind, 'approve');
    expect(client.calls.single.revision, 4);
    expect(client.sessionStreams, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed first load is tried again after the interval', (
    tester,
  ) async {
    final (_, client) = await _mount(
      tester,
      // 首次加载时读这个会话的实时状态失败，电脑之后没有再报告变化。
      setup: (client) => client.failLive['approve-session'] = 1,
    );
    expect(find.text('Could not load this conversation'), findsOneWidget);
    expect(find.text('flutter build ios'), findsNothing);
    expect(_badge('1'), findsOneWidget);
    final before = Map.of(client.sessionLiveReads);
    int reads(String id) => client.sessionLiveReads[id]! - before[id]!;

    // 间隔到之前不重读。
    await tester.pump(
      InboxController.rereadInterval - const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 0);

    // 过了间隔只重读失败的那个会话，这次读成功。
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 1);
    expect(reads('question-session'), 0);
    expect(find.text('Could not load this conversation'), findsNothing);
    expect(find.text('flutter build ios'), findsOneWidget);
    expect(_badge('2'), findsOneWidget);

    // 读成功后不再重试。
    await tester.pump(InboxController.rereadInterval * 8);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 1);
    expect(reads('question-session'), 0);

    // 卡片能照常审批。
    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    expect(client.calls.single.kind, 'approve');
    expect(client.calls.single.revision, 3);
    expect(client.sessionStreams, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a retry that comes due within the interval waits for its end', (
    tester,
  ) async {
    final (_, client) = await _mount(
      tester,
      setup: (client) {
        client.mark = null;
        // 首次加载和随后的一轮重读都失败。
        client.failLive['approve-session'] = 2;
      },
    );
    expect(find.text('flutter build ios'), findsNothing);
    final before = Map.of(client.sessionLiveReads);
    int reads(String id) => client.sessionLiveReads[id]! - before[id]!;

    // 首次加载失败后 5 秒重试到期。在那之前电脑报告了变化，这一轮重读同样失败，
    // It opens a new five-second interval two seconds after the first load.
    await tester.pump(const Duration(seconds: 2));
    client.catalogEvent('catalog-invalidated');
    await tester.pump(Duration.zero);
    expect(reads('approve-session'), 1);
    expect(reads('question-session'), 1);

    // 重试已经到期，但这一轮的间隔还没过，先不读。
    await tester.pump(
      InboxController.rereadInterval - const Duration(milliseconds: 1),
    );
    expect(reads('approve-session'), 1);

    // 间隔一结束就重读，只读到期的那个会话。
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 2);
    expect(reads('question-session'), 1);
    expect(find.text('flutter build ios'), findsOneWidget);
    expect(_badge('2'), findsOneWidget);
    expect(client.sessionStreams, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('conversations that fail at different times retry on their own '
      'schedules', (tester) async {
    final (_, client) = await _mount(
      tester,
      setup: (client) => client.mark = null,
    );
    final before = Map.of(client.sessionLiveReads);
    int reads(String id) => client.sessionLiveReads[id]! - before[id]!;

    // 一个会话一直读失败：从报告变化算起，约 5 秒、15 秒重试仍失败，
    // 间隔拉到 20 秒，下一次在约 35 秒。
    client.failLive['approve-session'] = 1000;
    client.catalogEvent('catalog-invalidated');
    await _afterChange(tester);
    await tester.pump(InboxController.rereadInterval);
    await tester.pumpAndSettle();
    await tester.pump(InboxController.rereadInterval * 2);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 3);
    expect(reads('question-session'), 1);

    // 20 秒多一点时，另一个会话在一轮重读里失败一次。
    await tester.pump(InboxController.rereadInterval);
    client.failLive['question-session'] = 1;
    client.catalogEvent('catalog-invalidated');
    await _afterChange(tester);
    expect(reads('approve-session'), 4);
    expect(reads('question-session'), 2);

    // 它按自己的 5 秒重试并读成功，不等前一个会话 35.25 秒的那次，也不带上它。
    await tester.pump(InboxController.rereadInterval);
    await tester.pumpAndSettle();
    expect(reads('question-session'), 3);
    expect(reads('approve-session'), 4);

    // 前一个会话照旧按自己的间隔，在约 35 秒重试。
    await tester.pump(InboxController.rereadInterval);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 4);
    await tester.pump(InboxController.rereadInterval);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 5);
    expect(reads('question-session'), 3);
    expect(client.sessionStreams, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a re-read checks pending receipts once, not per conversation', (
    tester,
  ) async {
    final (_, client) = await _mount(
      tester,
      setup: (client) => client.mark = null,
    );
    // 一个不带会话 ID 的新建控制结果未知，回执一直查不到；它对每个关注的会话都算数。
    client.pendingEntries.add(
      const PendingControl(
        requestId: '00000000-0000-4000-8000-000000000002',
        kind: 'create',
        workspaceId: 'workspace-test',
      ),
    );
    final before = Map.of(client.sessionLiveReads);
    final reconciled = client.reconciles;
    client.catalogEvent('catalog-invalidated');
    await _afterChange(tester);
    expect(client.reconciles - reconciled, 1);
    for (final id in ['approve-session', 'question-session']) {
      expect(client.sessionLiveReads[id], before[id]! + 1, reason: id);
    }
    // 结果未知的控制只核对、不重发。
    expect(client.calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a file change approval lists its files and folders', (
    tester,
  ) async {
    final (host, _) = await _mount(
      tester,
      setup: (client) => client.lives['approve-session'] = LiveState.fromJson({
        ...idleLive(4).json,
        'sessionId': 'approve-session',
        'approvals': [
          {
            ..._approval('a2'),
            'method': 'item/fileChange/requestApproval',
            'command': null,
            'changes': {
              'lib/ui/sheets.dart': {'type': 'update'},
              'lib/ui/new_widget.dart': {'type': 'add'},
            },
          },
        ],
      }),
    );
    await tester.tap(find.text('More options'));
    await tester.pumpAndSettle();
    Finder withinSheet(String text) => find.descendant(
      of: find.byType(AppSheetPage),
      matching: find.text(text),
    );
    expect(withinSheet('2 files'), findsOneWidget);
    expect(withinSheet('sheets.dart'), findsOneWidget);
    expect(withinSheet('new_widget.dart'), findsOneWidget);
    expect(withinSheet('lib/ui'), findsNWidgets(2));
    expect(
      find.text('lib/ui/sheets.dart lib/ui/new_widget.dart'),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    expect(host.pending, isEmpty);
  });

  testWidgets('native decisions stay disabled without the extended grant', (
    tester,
  ) async {
    await _mount(tester, extended: false);
    final allow = find.widgetWithText(FilledButton, 'Allow once');
    expect(tester.widget<FilledButton>(allow).onPressed, isNull);
    await tester.tap(find.text('Details').first);
    await tester.pumpAndSettle();
    expect(sheetActionEnabled(tester, 'approval-allow'), isFalse);
    expect(sheetActionEnabled(tester, 'approval-deny'), isFalse);
    expect(
      find.descendant(
        of: find.byType(AppSheetPage),
        matching: find.text(
          'The computer has not allowed handling this approval from the phone',
        ),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  group('a computer that does not report waiting conversations', () {
    testWidgets('has its newest conversations checked for requests', (
      tester,
    ) async {
      await _mount(tester, setup: (client) => client.mark = null);
      expect(find.text('flutter build ios'), findsOneWidget);
      expect(find.text('Which navigation style?'), findsOneWidget);
      expect(_badge('2'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('inbox-unreported')),
        200,
        scrollable: find
            .descendant(
              of: find.byType(InboxScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.byKey(const ValueKey('inbox-unreported')), findsOneWidget);
      // The conversation list marks what the inbox read live.
      await tester.tap(primaryNavigationIcon(Icons.chat_bubble_outline));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('session:approve-session')),
          matching: find.text('Needs you'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('counts a checked conversation only for a real request', (
      tester,
    ) async {
      await _mount(
        tester,
        setup: (client) {
          client.mark = null;
          client.lives.updateAll(
            (_, live) => LiveState.fromJson({
              ...live.json,
              'approvals': [],
              'questions': [],
            }),
          );
        },
      );
      expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
      expect(find.byKey(const ValueKey('inbox-status')), findsOneWidget);
      expect(find.byKey(const ValueKey('inbox-unreported')), findsOneWidget);
      expect(
        find.text('No pending items found in the checked conversations'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('inbox-unreported')));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'This computer does not report all pending items. '
          'Up to 6 conversations can be checked at a time',
        ),
        findsOneWidget,
      );
      expect(_inbox(tester).statusUnconfirmed, isFalse);
      expect(_badge('1'), findsNothing);
      expect(_badge('2'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'a failed check is neither waiting nor a successful empty state',
      (tester) async {
        final (_, client) = await _mount(
          tester,
          setup: (client) {
            client.mark = null;
            client.liveFailure = const ApiException('timeout');
          },
        );
        expect(
          find.textContaining('Needs you', findRichText: true),
          findsNothing,
        );
        final inbox = _inbox(tester);
        expect(inbox.hasItems, isFalse);
        expect(inbox.count, 0);
        expect(inbox.loading, isFalse);
        expect(inbox.statusUnconfirmed, isTrue);
        expect(
          find.byKey(const ValueKey('inbox-check-unconfirmed')),
          findsOneWidget,
        );
        expect(
          find.text('Pending status could not be confirmed'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
        expect(find.byKey(const ValueKey('inbox-status')), findsNothing);
        expect(_badge('1'), findsNothing);

        client.liveFailure = null;
        client.lives.clear();
        await tester.tap(find.byKey(const ValueKey('inbox-refresh')));
        await tester.pumpAndSettle();
        expect(inbox.statusUnconfirmed, isFalse);
        expect(
          find.byKey(const ValueKey('inbox-check-unconfirmed')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('inbox-status')), findsOneWidget);
        expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
        expect(client.calls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'one failed check keeps an empty result unconfirmed until its retry succeeds',
      (tester) async {
        final (_, client) = await _mount(
          tester,
          setup: (client) {
            client.mark = null;
            client.lives.clear();
            client.failLive['approve-session'] = 1;
          },
        );
        final inbox = _inbox(tester);
        expect(
          inbox.sessions.where((controller) => controller.error != null),
          hasLength(1),
        );
        expect(inbox.hasItems, isFalse);
        expect(inbox.count, 0);
        expect(inbox.statusUnconfirmed, isTrue);
        expect(
          find.byKey(const ValueKey('inbox-check-unconfirmed')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
        await tester.pump(InboxController.rereadInterval);
        await tester.pumpAndSettle();
        expect(inbox.statusUnconfirmed, isFalse);
        expect(inbox.hasItems, isFalse);
        expect(inbox.count, 0);
        expect(
          find.byKey(const ValueKey('inbox-check-unconfirmed')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('inbox-status')), findsOneWidget);
        expect(find.byKey(const ValueKey('inbox-unreported')), findsOneWidget);
        expect(client.calls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a failed fallback never hides a real question or counts as another request',
      (tester) async {
        await _mount(
          tester,
          setup: (client) {
            client.mark = null;
            client.failLive['approve-session'] = 1;
          },
        );
        final inbox = _inbox(tester);
        expect(inbox.statusUnconfirmed, isTrue);
        expect(inbox.hasItems, isTrue);
        expect(inbox.count, 1);
        expect(find.text('Which navigation style?'), findsOneWidget);
        expect(_badge('1'), findsOneWidget);
        expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
        expect(find.byKey(const ValueKey('inbox-status')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'retained empty live state is unconfirmed while the catalog is stale and reloads on recovery',
      (tester) async {
        final (host, client) = await _mount(
          tester,
          setup: (client) {
            client.mark = null;
            client.lives.clear();
          },
        );
        final inbox = _inbox(tester);
        final controllers = inbox.sessions;
        expect(inbox.statusUnconfirmed, isFalse);
        client.catalogFailure = const ApiException('connection_closed');
        await expectLater(
          host.refresh(background: true),
          throwsA(isA<ApiException>()),
        );
        await tester.pumpAndSettle();
        expect(host.canDisplayConnectedContent, isTrue);
        expect(host.catalogIsStale, isTrue);
        expect(inbox.statusUnconfirmed, isTrue);
        expect(controllers.every((controller) => controller.suspended), isTrue);
        expect(inbox.hasItems, isFalse);
        expect(inbox.count, 0);
        expect(
          find.byKey(const ValueKey('inbox-check-unconfirmed')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);

        client.catalogFailure = null;
        client.liveGate = Completer<void>();
        await host.refresh(background: true);
        await tester.pump();
        expect(host.catalogIsStale, isFalse);
        expect(inbox.sessions, orderedEquals(controllers));
        expect(inbox.loading, isTrue);
        expect(inbox.statusUnconfirmed, isTrue);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(LiquidGlassActivityIndicator), findsOneWidget);
        expect(find.byKey(const ValueKey('inbox-status')), findsNothing);
        expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
        client.liveGate!.complete();
        await tester.pumpAndSettle();
        expect(inbox.loading, isFalse);
        expect(inbox.statusUnconfirmed, isFalse);
        expect(
          find.byKey(const ValueKey('inbox-check-unconfirmed')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('inbox-status')), findsOneWidget);
        expect(find.byKey(const ValueKey('inbox-unreported')), findsOneWidget);
        expect(client.calls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'metadata-only conversations with no report cannot establish an empty status',
      (tester) async {
        final (host, client) = await _mount(
          tester,
          setup: (client) {
            client.sessions = [
              _session(
                'metadata',
                'Metadata only',
                pending: null,
                availability: 'metadata-only',
              ),
            ];
          },
        );
        final inbox = _inbox(tester);
        expect(client.sessionLiveReads, isEmpty);
        expect(inbox.sessions, isEmpty);
        expect(inbox.unreported, isTrue);
        expect(inbox.statusUnconfirmed, isTrue);
        expect(inbox.loading, isFalse);
        expect(inbox.hasItems, isFalse);
        expect(inbox.count, 0);
        expect(
          find.byKey(const ValueKey('inbox-check-unconfirmed')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('inbox-unreported')), findsOneWidget);
        expect(find.byKey(const ValueKey('inbox-status')), findsNothing);
        expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
        expect(
          find.textContaining('Needs you', findRichText: true),
          findsNothing,
        );

        // An explicit report is authoritative without attempting an unreadable
        // conversation, and retires the previous unknown-coverage flag.
        client.sessions = [
          _session(
            'metadata',
            'Metadata only',
            pending: false,
            availability: 'metadata-only',
          ),
        ];
        await host.refresh();
        await tester.pumpAndSettle();
        expect(inbox.statusUnconfirmed, isFalse);
        expect(inbox.unreported, isFalse);
        expect(client.sessionLiveReads, isEmpty);
        expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
        expect(find.byKey(const ValueKey('review-unsupported')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    for (final withRequest in [false, true]) {
      testWidgets(
        'unreadable unknown metadata remains unconfirmed beside ${withRequest ? 'a real approval' : 'a successful readable check'}',
        (tester) async {
          final (_, client) = await _mount(
            tester,
            setup: (client) {
              client.sessions = [
                if (withRequest) _session('approve-session', 'Rebuild iOS'),
                _session('readable', 'Readable conversation', pending: null),
                _session(
                  'metadata',
                  'Metadata only',
                  pending: null,
                  availability: 'metadata-only',
                ),
              ];
            },
          );
          final inbox = _inbox(tester);
          expect(client.sessionLiveReads.keys.toSet(), {
            'readable',
            if (withRequest) 'approve-session',
          });
          expect(inbox.unreported, isTrue);
          expect(inbox.statusUnconfirmed, isTrue);
          expect(inbox.loading, isFalse);
          expect(inbox.hasItems, withRequest);
          expect(inbox.count, withRequest ? 1 : 0);
          expect(
            find.byKey(const ValueKey('inbox-check-unconfirmed')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('inbox-unreported')),
            findsOneWidget,
          );
          expect(find.byKey(const ValueKey('inbox-status')), findsNothing);
          expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
          expect(
            find.text('flutter build ios'),
            withRequest ? findsOneWidget : findsNothing,
          );
          expect(_badge('1'), withRequest ? findsOneWidget : findsNothing);
          expect(client.calls, isEmpty);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('only the newest readable conversations are checked', (
      tester,
    ) async {
      final (_, client) = await _mount(
        tester,
        setup: (client) => client.sessions = [
          for (var day = 10; day < 18; day++)
            _session(
              'day-$day',
              'Day $day',
              pending: null,
              updated: '2026-10-${day}T08:00:00Z',
            ),
          _session(
            'archived',
            'Archived',
            pending: null,
            updated: '2026-10-19T08:00:00Z',
            archived: true,
          ),
          _session(
            'metadata-only',
            'Metadata only',
            pending: null,
            updated: '2026-10-19T08:00:00Z',
            availability: 'metadata-only',
          ),
        ],
      );
      expect(client.sessionLiveReads.keys.toSet(), {
        for (var day = 12; day < 18; day++) 'day-$day',
      });
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a computer that reports nothing waiting is not checked', (
    tester,
  ) async {
    final (_, client) = await _mount(
      tester,
      setup: (client) => client.mark = false,
    );
    expect(client.sessionLiveReads, isEmpty);
    expect(find.text('All caught up'), findsNothing);
    expect(find.byKey(const ValueKey('inbox-status')), findsOneWidget);
    expect(find.byKey(const ValueKey('review-unsupported')), findsNothing);
    expect(find.text('No items need your attention'), findsOneWidget);
    expect(find.byKey(const ValueKey('inbox-unreported')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('only a plain refusal takes the app\'s label', () {
    ApprovalChoices choices(Object decision) => ApprovalChoices.of(
      Approval.fromJson({
        ..._approval('a3'),
        'decisionOptions': [
          {'id': 'no', 'label': 'No', 'scope': 'once', 'decision': decision},
        ],
      }),
      extended: true,
    );
    expect(
      choices({'decline': <String, Object?>{}}).deny.single.plainDeny,
      isTrue,
    );
    expect(choices('decline').deny.single.plainDeny, isTrue);
    expect(choices('cancel').deny.single.plainDeny, isFalse);
  });

  for (final (locale, needsYou, deny) in [
    (const Locale('en'), 'Needs you', 'Deny'),
    (
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      '需要你处理',
      '拒绝',
    ),
    (
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      '需要你處理',
      '拒絕',
    ),
    (const Locale('ja'), '対応が必要', '拒否'),
  ]) {
    testWidgets('inbox reads in $locale', (tester) async {
      await _mount(tester, locale: locale);
      expect(find.textContaining(needsYou, findRichText: true), findsOneWidget);
      // The computer labels its options in English; a plain refusal reads
      // in the app's language.
      expect(find.text(deny), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final failed in [false, true]) {
      testWidgets(
        'inbox ${failed ? 'unconfirmed' : 'limited'} status fits 320 wide at 1.8x in $locale',
        (tester) async {
          tester.view.physicalSize = const Size(320, 640);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = 1.8;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await _mount(
            tester,
            locale: locale,
            setup: (client) {
              client.mark = null;
              client.lives.clear();
              if (failed) client.liveFailure = const ApiException('timeout');
            },
          );
          final summary = find.byKey(
            ValueKey(failed ? 'inbox-check-unconfirmed' : 'inbox-status'),
          );
          expect(summary, findsOneWidget);
          // The coverage action now sits beside the selected computer.
          expect(
            find.byKey(const ValueKey('inbox-unreported')),
            findsOneWidget,
          );
          await tester.ensureVisible(summary);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('inbox-all-clear')), findsNothing);
          expect(
            find.byKey(const ValueKey('inbox-refresh')),
            failed ? findsOneWidget : findsNothing,
          );
          expect(_inbox(tester).statusUnconfirmed, failed);
          expect(_inbox(tester).count, 0);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
