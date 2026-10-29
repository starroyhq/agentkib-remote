import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/conversations/approval_choices.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_controller.dart';
import 'package:agentkib_remote/inbox/inbox_screen.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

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
  Completer<void>? liveGate;
  Object? approveFailure, liveFailure;

  /// The catalog's mark for the two default rows.
  bool? mark = true;

  /// Replaces the default rows.
  List<Map<String, Object?>>? sessions;

  LiveState liveOf(String id) =>
      lives[id] ?? LiveState.fromJson({...idleLive().json, 'sessionId': id});

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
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

  final sessionLiveReads = <String, int>{};

  @override
  Future<LiveState> live(String sessionId) async {
    sessionLiveReads[sessionId] = (sessionLiveReads[sessionId] ?? 0) + 1;
    await liveGate?.future;
    if (liveFailure case final failure?) throw failure;
    return liveOf(sessionId);
  }

  @override
  Future<List<PendingControl>> pendingControls() async => pendingEntries;

  @override
  Future<List<PendingControl>> reconcilePending() async => pendingEntries;

  /// The catalog stream; tests report the computer's changes through it.
  final catalogEvents = StreamController<ConversationUpdate>.broadcast();

  /// Conversation streams requested; the inbox should request none.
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
  Future<ControlResult> answer(
    ControlContext context, {
    required UserQuestionRequest question,
    required Map<String, List<String>> answers,
  }) async {
    calls.add(
      _Call('answer', context.sessionId, context.expectedRevision, answers),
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
  final host = HostRepository(
    secrets,
    clientFactory: (connection, _, _) {
      client = _InboxClient(connection, extended: extended);
      setup?.call(client);
      return client;
    },
  );
  await host.connect('https://synthetic.example.test', name: 'Studio');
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

Finder _badge(String value) => find.descendant(
  of: find.byType(LiquidGlassTabBar),
  matching: find.text(value),
);

InboxController _inbox(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(AgentKibApp)),
).read(inboxProvider);

/// The repository waits 250ms for more changes before reading again.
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
    expect(tester.takeException(), isNull);
  });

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
    expect(find.text('Allowed · Received by the computer'), findsOneWidget);
    expect(find.text('flutter build ios'), findsNothing);
    // The live state still lists the request; the badge counts it no more.
    expect(_badge('1'), findsOneWidget);
    await tester.pump(InboxController.doneDuration);
    await tester.pumpAndSettle();
    expect(find.text('Allowed · Received by the computer'), findsNothing);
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
    expect(find.byKey(const ValueKey('inbox-verify')), findsOneWidget);
    expect(find.text('Allowed · Received by the computer'), findsNothing);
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
    expect(find.text('Answered · Received by the computer'), findsOneWidget);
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
    expect(find.text('All caught up'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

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

  for (final change in ['catalog-invalidated', 'control-changed']) {
    testWidgets('$change reads the followed conversations again', (
      tester,
    ) async {
      final (_, client) = await _mount(
        tester,
        setup: (client) => client.mark = null,
      );
      final before = Map.of(client.sessionLiveReads);
      // On the computer the approval was handled, and the other
      // conversation now asks for one as well.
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
    // While a conversation runs the computer keeps reporting changes.
    for (var i = 0; i < 3; i++) {
      client.catalogEvent('catalog-invalidated');
      await _afterChange(tester);
    }
    expect(reads('approve-session'), 1);
    await tester.pump(InboxController.rereadInterval);
    await tester.pumpAndSettle();
    expect(reads('approve-session'), 2);
    expect(reads('question-session'), 2);
    // Without further changes nothing more is read.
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
    // The first ready after connecting is not a change.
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
    expect(find.text('2 files'), findsOneWidget);
    expect(find.text('sheets.dart'), findsOneWidget);
    expect(find.text('new_widget.dart'), findsOneWidget);
    expect(find.text('lib/ui'), findsNWidgets(2));
    expect(
      find.text('lib/ui/sheets.dart lib/ui/new_widget.dart'),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    expect(host.pending, isEmpty);
  });

  testWidgets('without extended approval only plain decisions are offered', (
    tester,
  ) async {
    await _mount(tester, extended: false);
    // Native options need the computer's grant; the card offers nothing to
    // send and the sheet says why.
    expect(find.text('Allow once'), findsNothing);
    await tester.tap(find.text('More options'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'The computer has not allowed handling this approval from the phone',
      ),
      findsOneWidget,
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
      await tester.tap(
        find.descendant(
          of: find.byType(LiquidGlassTabBar),
          matching: find.text('Conversations'),
        ),
      );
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
      expect(find.text('All caught up'), findsOneWidget);
      expect(
        find.text(
          "This computer doesn't report which conversations need you, "
          'so only the 6 most recent are checked',
        ),
        findsOneWidget,
      );
      expect(_badge('1'), findsNothing);
      expect(_badge('2'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a failed check is not shown as waiting', (tester) async {
      await _mount(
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
      expect(find.text('All caught up'), findsOneWidget);
      expect(_badge('1'), findsNothing);
      expect(tester.takeException(), isNull);
    });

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
    expect(find.text('All caught up'), findsOneWidget);
    expect(
      find.text('Approvals and questions from this computer will appear here'),
      findsOneWidget,
    );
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
  }
}
