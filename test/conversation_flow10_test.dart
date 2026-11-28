import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/conversation_status.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/quick_reply.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

Map<String, Object?> _event(
  String id,
  String kind, {
  String turn = 'turn-a',
  String? at,
  String content = '',
  String? tool,
  String? status,
  Map<String, Object?>? detail,
  Map<String, Object?>? turnMeta,
}) => {
  'id': id,
  'kind': kind,
  'turn_id': turn,
  'timestamp': ?at,
  'content': content,
  'tool_name': ?tool,
  'tool_status': ?status,
  'tool': ?detail,
  'turn_meta': ?turnMeta,
};

const _patch = '''
diff --git a/lib/a.dart b/lib/a.dart
index 1111111..2222222 100644
--- a/lib/a.dart
+++ b/lib/a.dart
@@ -1,2 +1,3 @@
 one
-two
+three
+four
''';

/// A finished turn of twelve minutes that changed one file.
final _turn = [
  _event('u', 'user-message', at: '2026-10-15T06:00:00Z', content: 'Add tests'),
  _event(
    't1',
    'tool-summary',
    at: '2026-10-15T06:03:00Z',
    tool: 'exec_command',
    status: 'completed',
  ),
  _event(
    't2',
    'tool-summary',
    at: '2026-10-15T06:08:00Z',
    tool: 'apply_patch',
    status: 'completed',
    content: _patch,
  ),
  _event('m', 'agent-message', at: '2026-10-15T06:12:00Z', content: 'Done'),
];

LiveState _live({
  String status = 'idle',
  String? outcome,
  Map<String, Object?> extra = const {},
}) => LiveState.fromJson({
  ...idleLive(status == 'idle' ? 4 : 3).json,
  'status': status,
  'turnId': 'turn-a',
  'sendEnabled': status == 'idle',
  'lastOutcome': ?outcome,
  ...extra,
});

class _Client extends FakeHostClient {
  _Client(
    super.connection, {
    Map<String, Object?> device = const {},
    this.planDeclared = false,
  }) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'device': {...approvedAccess().device!.json, 'organize': true, ...device},
    });
  }

  final bool planDeclared;

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    if (planDeclared) 'planProgress': {'live': true},
    'features': {
      'archive': {'available': true},
    },
  });

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({'sessionId': sessionId, 'data': []});
}

void main() {
  late HostRepository host;
  late _Client client;

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> open(
    WidgetTester tester, {
    List<Map<String, Object?>> events = const [],
    LiveState? live,
    Map<String, Object?> device = const {},
    Size? size,
    double textScale = 1,
    bool planDeclared = false,
  }) async {
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        client = _Client(connection, device: device, planDeclared: planDeclared)
          ..page = ConversationEventPage.fromJson({'events': events});
        if (live != null) client.state = live;
        return client;
      },
    );
    await host.connect('https://synthetic.example.test');
    if (size != null) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [hostProvider.overrideWith((ref) => host)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: ConversationScreen(session: testSession()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  /// Moves the conversation to [live], as the computer reports it.
  Future<void> report(WidgetTester tester, LiveState live) async {
    client.state = live;
    client.ready();
    await tester.pumpAndSettle();
  }

  TextField composerField(WidgetTester tester) => tester.widget<TextField>(
    find.descendant(
      of: find.byType(ChatComposer),
      matching: find.byType(TextField),
    ),
  );

  // The conversation list comes before the composer's own scrollable.
  final conversation = find
      .byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      )
      .first;
  final summary = find.byKey(const ValueKey('turn-summary'));
  final failure = find.byKey(const ValueKey('turn-failure'));
  final replies = find.byKey(const ValueKey('quick-replies'));

  void expectNoQuickReplyEntry() {
    expect(replies, findsNothing);
    expect(find.byKey(const ValueKey('quick-replies-edit')), findsNothing);
    expect(find.byKey(const ValueKey('quick-reply-field')), findsNothing);
  }

  testWidgets('a turn seen finishing shows what it did', (tester) async {
    await open(
      tester,
      events: _turn,
      live: _live(status: 'running'),
    );
    expect(summary, findsNothing);
    expect(replies, findsNothing);
    await report(tester, _live(outcome: 'succeeded'));
    await tester.scrollUntilVisible(summary, 200, scrollable: conversation);
    expect(find.text('Turn complete · took 12 min'), findsOneWidget);
    expect(find.text('Changed 1 file'), findsWidgets);
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('−1'), findsOneWidget);
    expect(find.byKey(const ValueKey('turn-archive')), findsOneWidget);
    expect(find.byKey(const ValueKey('turn-changes')), findsOneWidget);
    expect(replies, findsOneWidget);
    // The next run takes the card away.
    await report(tester, _live(status: 'running'));
    expect(summary, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an idle conversation opened later shows no summary', (
    tester,
  ) async {
    await open(
      tester,
      events: _turn,
      live: _live(outcome: 'succeeded'),
    );
    expect(summary, findsNothing);
    expect(replies, findsOneWidget);
  });

  testWidgets('without a reported outcome the turn only ended', (tester) async {
    await open(
      tester,
      events: _turn,
      live: _live(status: 'running'),
    );
    await report(tester, _live());
    await tester.scrollUntilVisible(summary, 200, scrollable: conversation);
    expect(find.text('Turn ended · took 12 min'), findsOneWidget);
    expect(find.textContaining('Turn complete'), findsNothing);
  });

  testWidgets('a stopped turn shows no summary', (tester) async {
    await open(
      tester,
      events: _turn,
      live: _live(status: 'running'),
    );
    await report(tester, _live(outcome: 'cancelled'));
    expect(summary, findsNothing);
  });

  testWidgets('archive and changes follow what the computer allows', (
    tester,
  ) async {
    await open(
      tester,
      events: _turn,
      live: _live(status: 'running'),
      device: {'organize': false, 'files': false},
    );
    await report(tester, _live(outcome: 'succeeded'));
    await tester.scrollUntilVisible(summary, 200, scrollable: conversation);
    for (final id in ['turn-archive', 'turn-changes']) {
      final button = tester.widget<LiquidGlassButton>(find.byKey(ValueKey(id)));
      expect(button.onPressed, isNull);
    }
  });

  testWidgets('a failed last command offers a fix that only fills the draft', (
    tester,
  ) async {
    await open(
      tester,
      events: [
        ..._turn.take(1),
        _event(
          'f',
          'tool-summary',
          tool: 'shell',
          status: 'failed',
          content:
              'Building com.example.app for device…\n'
              'Error: No signing certificate found\n'
              'Encountered error while building for device.\n'
              'Exit code: 1',
        ),
        _event('m', 'agent-message', content: 'The build failed'),
      ],
      live: _live(),
    );
    await tester.scrollUntilVisible(failure, 200, scrollable: conversation);
    expect(find.text('Command failed'), findsOneWidget);
    expect(find.text('Exit code 1 · shell'), findsOneWidget);
    expect(find.text('Last 3 lines of output'), findsOneWidget);
    expect(find.text('Exit code: 1'), findsOneWidget);
    expect(find.text('Building com.example.app for device…'), findsNothing);
    expect(find.byKey(const ValueKey('turn-failure-log')), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(ChatComposer),
        matching: find.byType(TextField),
      ),
      'Keep the old runner',
    );
    await tester.pumpAndSettle();
    // Expanding the editor reduces the viewport; bring the fix back into it.
    await tester.ensureVisible(find.byKey(const ValueKey('turn-failure-fix')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('turn-failure-fix')));
    await tester.pumpAndSettle();
    expect(
      composerField(tester).controller!.text,
      'Keep the old runner\n'
      'The command above failed. Please find out why and fix it',
    );
    expect(client.sends, 0);
    // No retry of the failed step is offered.
    expect(find.textContaining('Retry'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failure without output shows no log and no lines', (
    tester,
  ) async {
    await open(
      tester,
      events: [
        ..._turn.take(1),
        _event('f', 'tool-summary', tool: 'Bash', status: 'failed'),
      ],
      live: _live(),
    );
    await tester.scrollUntilVisible(failure, 200, scrollable: conversation);
    expect(find.text('Command failed'), findsOneWidget);
    expect(
      find.descendant(of: failure, matching: find.text('Bash')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('turn-failure-log')), findsNothing);
    expect(find.textContaining('of output'), findsNothing);
    expect(find.byKey(const ValueKey('turn-failure-fix')), findsOneWidget);
  });

  testWidgets(
    'shortcuts fill only while idle and manual drafts remain editable',
    (tester) async {
      await open(tester, events: _turn, live: _live());
      expect(replies, findsOneWidget);
      final field = find.descendant(
        of: find.byType(ChatComposer),
        matching: find.byType(TextField),
      );
      final editor = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      final focus = tester.widget<EditableText>(editor).focusNode;
      await tester.enterText(field, 'Draft while idle');
      await tester.pumpAndSettle();
      expect(composerField(tester).controller!.text, 'Draft while idle');
      await tester.tap(find.byKey(const ValueKey(('quick-reply', 1))));
      await tester.pumpAndSettle();
      expect(
        composerField(tester).controller!.text,
        'Draft while idle\nRun the tests first',
      );
      expect(client.sends, 0);
      await report(tester, _live(status: 'running'));
      expectNoQuickReplyEntry();
      expect(tester.widget<EditableText>(editor).focusNode, same(focus));
      expect(
        composerField(tester).controller!.text,
        'Draft while idle\nRun the tests first',
      );
      await tester.enterText(field, 'Draft while running');
      await tester.pumpAndSettle();
      await report(
        tester,
        _live(
          extra: {
            'approvals': [
              {
                'requestId': 'a1',
                'turnId': 'turn-a',
                'method': 'item/commandExecution/requestApproval',
                'supported': true,
                'command': 'flutter build ios',
                'availableDecisions': ['accept', 'decline'],
              },
            ],
          },
        ),
      );
      expectNoQuickReplyEntry();
      expect(composerField(tester).controller!.text, 'Draft while running');
      await tester.enterText(field, 'Draft while approval is pending');
      await tester.pumpAndSettle();
      await report(tester, _live());
      expect(replies, findsOneWidget);
      expect(tester.widget<EditableText>(editor).focusNode, same(focus));
      expect(
        composerField(tester).controller!.text,
        'Draft while approval is pending',
      );
      expect(client.sends, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a read-only device has disabled shortcut controls', (
    tester,
  ) async {
    await open(tester, events: _turn, live: _live(), device: {'send': false});
    expect(replies, findsOneWidget);
    expect(
      tester.widget<QuickReplyBar>(find.byType(QuickReplyBar)).onSelected,
      isNull,
    );
    expect(
      tester.widget<QuickReplyBar>(find.byType(QuickReplyBar)).onEdit,
      isNull,
    );
    expect(
      tester.widget<ChatComposer>(find.byType(ChatComposer)).enabled,
      isFalse,
    );
    expect(composerField(tester).enabled, isFalse);
    expect(client.sends, 0);
  });

  testWidgets('an operation to verify has no shortcut entry and is never '
      'automatically resent', (tester) async {
    await open(tester, events: _turn, live: _live());
    client.onSend = () async {
      client.pending = [
        const PendingControl(
          requestId: '00000000-0000-4000-8000-000000000001',
          kind: 'send',
          sessionId: 'session-test',
        ),
      ];
      throw const ApiException('network', controlOutcome: 'unknown');
    };
    await tester.enterText(
      find.descendant(
        of: find.byType(ChatComposer),
        matching: find.byType(TextField),
      ),
      'Go on',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pumpAndSettle();
    expectNoQuickReplyEntry();
    expect(client.sends, 1);
  });

  testWidgets('shortcuts open the editor and load existing custom replies', (
    tester,
  ) async {
    const storageKey = 'quickReplies';
    const saved = '["Keep local workflow","Run pre-existing tests"]';
    SharedPreferences.setMockInitialValues({storageKey: saved});
    final preferences = await SharedPreferences.getInstance();
    await open(tester, events: _turn, live: _live());
    expect(replies, findsOneWidget);
    expect(find.text('Keep local workflow'), findsOneWidget);
    final edit = find.byKey(const ValueKey('quick-replies-edit'));
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-reply-add')), findsOneWidget);
    expect(find.text('Run pre-existing tests'), findsWidgets);
    expect(client.sends, 0);
    await preferences.reload();
    expect(preferences.getString(storageKey), saved);
  });

  testWidgets('the plan entry is hidden when the host reports no live steps', (
    tester,
  ) async {
    await open(
      tester,
      events: _turn,
      live: _live(status: 'running'),
    );
    final plan = find.byKey(const ValueKey('turn-plan-progress'));
    final status = find.byKey(const ValueKey('conversation-status'));
    await tester.scrollUntilVisible(status, 200, scrollable: conversation);
    expect(plan, findsNothing);
    for (final statusName in [
      'awaiting-approval',
      'waiting-approval',
      'waiting-input',
      'idle',
    ]) {
      await report(tester, _live(status: statusName));
      expect(plan, findsNothing, reason: statusName);
    }
    client.updates.add(
      ConversationUpdate(
        state: ConversationState(sessionId: 'session-test', live: client.state),
        event: const HostEvent(type: 'disconnected'),
        connected: false,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(
      find.byKey(const ValueKey('conversation-connection-dot')),
      findsOneWidget,
    );
    expect(plan, findsNothing);
  });

  testWidgets('the checklist displays inline, updates live, and never crosses turns', (
    tester,
  ) async {
    const snapshot = {
      'turnId': 'turn-a',
      'steps': [
        {'id': '1', 'text': 'Update navigation', 'status': 'completed'},
        {'id': '2', 'text': 'Build iOS', 'status': 'in_progress'},
        {'id': '3', 'text': 'Verify build', 'status': 'pending'},
      ],
      'currentStepId': '2',
    };
    await open(
      tester,
      planDeclared: true,
      events: _turn,
      live: _live(status: 'running', extra: {'planProgress': snapshot}),
    );
    final plan = find.byKey(const ValueKey('turn-plan-progress'));
    await tester.scrollUntilVisible(plan, 200, scrollable: conversation);
    expect(tester.widget(plan), isNot(isA<LiquidGlassButton>()));
    expect(
      find.descendant(of: plan, matching: find.byType(LiquidGlassButton)),
      findsNothing,
    );
    final label = find.descendant(of: plan, matching: find.text('Plan 1/3'));
    final working = find.text('Working…');
    expect(label, findsOneWidget);
    expect(working, findsOneWidget);
    expect(
      tester.getRect(plan).left,
      greaterThan(tester.getRect(working).right),
    );
    expect(
      (tester.getRect(find.byType(ConversationStatusStrip)).right -
              tester.getRect(plan).right)
          .abs(),
      lessThanOrEqualTo(2),
    );
    expect(
      (tester.getCenter(plan).dy - tester.getCenter(working).dy).abs(),
      lessThanOrEqualTo(4),
    );
    await tester.tap(plan);
    await tester.pumpAndSettle();
    expect(find.text('Build iOS'), findsOneWidget);
    expect(find.text('Completed 1/3'), findsOneWidget);
    await report(
      tester,
      _live(
        status: 'running',
        extra: {
          'planProgress': {
            'turnId': 'turn-a',
            'steps': [
              {'id': '1', 'text': 'Update navigation', 'status': 'completed'},
              {'id': '2', 'text': 'Build iOS', 'status': 'completed'},
              {'id': '3', 'text': 'Verify build', 'status': 'in_progress'},
            ],
            'currentStepId': '3',
          },
        },
      ),
    );
    expect(find.text('Completed 2/3'), findsOneWidget);
    await report(
      tester,
      _live(
        status: 'running',
        extra: {'turnId': 'turn-b', 'planProgress': snapshot},
      ),
    );
    expect(find.text('Build iOS'), findsNothing);
    Navigator.pop(tester.element(find.byKey(const ValueKey('turn-plan-close'))));
    await tester.pumpAndSettle();
    expect(plan, findsNothing);
  });

  testWidgets('inline plan progress fits 320 points at 1.8x text', (
    tester,
  ) async {
    await open(
      tester,
      planDeclared: true,
      events: _turn,
      live: _live(
        status: 'running',
        extra: {
          'planProgress': {
            'turnId': 'turn-a',
            'steps': [
              {'id': '1', 'text': 'Step 1', 'status': 'completed'},
              {'id': '2', 'text': 'Step 2', 'status': 'completed'},
              {'id': '3', 'text': 'Step 3', 'status': 'in_progress'},
              {'id': '4', 'text': 'Step 4', 'status': 'pending'},
              {'id': '5', 'text': 'Step 5', 'status': 'pending'},
            ],
            'currentStepId': '3',
          },
        },
      ),
      size: const Size(320, 640),
      textScale: 1.8,
    );
    final plan = find.byKey(const ValueKey('turn-plan-progress'));
    await tester.scrollUntilVisible(plan, 200, scrollable: conversation);
    expect(find.text('Working…'), findsOneWidget);
    expect(find.text('Plan 2/5'), findsOneWidget);
    expect(tester.getRect(plan).right, lessThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the reported summary includes the last failed check', (
    tester,
  ) async {
    await open(
      tester,
      events: [
        ..._turn.take(3),
        _event(
          'check-failed',
          'tool-summary',
          tool: 'exec_command',
          status: 'failed',
          content: 'swift test --filter Example\nExit code: 1',
        ),
        _event(
          'm',
          'agent-message',
          content: 'Done',
          turnMeta: {
            'duration_ms': 420000,
            'outcome': 'completed',
            'summary': {
              'files': [
                {'path': 'lib/new.dart', 'added': 12, 'removed': 3},
              ],
              'checks': [
                {'name': 'swift test', 'status': 'failed', 'exit_code': 1},
                {'name': 'git diff --check', 'status': 'unknown'},
              ],
            },
          },
        ),
      ],
      live: _live(extra: {'turnId': null, 'completedTurnId': 'turn-a'}),
    );
    await tester.scrollUntilVisible(summary, 200, scrollable: conversation);
    expect(find.text('Turn complete · took 7 min'), findsOneWidget);
    expect(find.text('+12'), findsOneWidget);
    expect(find.text('−3'), findsOneWidget);
    expect(find.text('swift test'), findsOneWidget);
    expect(failure, findsNothing);
    expect(find.text('Result unknown'), findsOneWidget);
    final files = find.byKey(const ValueKey('turn-summary-files'));
    await tester.ensureVisible(files);
    await tester.tap(files);
    await tester.pumpAndSettle();
    expect(find.text('lib/new.dart'), findsOneWidget);
  });

  testWidgets('failure uses the terminal command and the explicit exit code', (
    tester,
  ) async {
    await open(
      tester,
      events: [
        ..._turn.take(1),
        _event(
          'f',
          'tool-summary',
          tool: 'Bash',
          status: 'failed',
          detail: {
            'kind': 'execute',
            'content': [
              {
                'type': 'terminal',
                'command': 'flutter build ios',
                'output': 'Build failed. An earlier subprocess had exit code 1',
                'exit_code': 17,
              },
            ],
          },
        ),
      ],
      live: _live(outcome: 'succeeded'),
    );
    await tester.scrollUntilVisible(failure, 200, scrollable: conversation);
    expect(find.text(r'$ flutter build ios'), findsOneWidget);
    expect(
      find.descendant(of: failure, matching: find.text('Exit code 17')),
      findsOneWidget,
    );
    final log = find.byKey(const ValueKey('turn-failure-log'));
    await tester.ensureVisible(log);
    await tester.tap(log);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('details-tool')), findsOneWidget);
    Navigator.pop(tester.element(find.byKey(const ValueKey('details-tool'))));
    await tester.pumpAndSettle();
    final fix = find.byKey(const ValueKey('turn-failure-fix'));
    await tester.ensureVisible(fix);
    await tester.tap(fix);
    await tester.pumpAndSettle();
    expect(
      composerField(tester).controller!.text,
      'The command flutter build ios failed. Please find out why and fix it',
    );
    expect(client.sends, 0);
  });

  testWidgets('the failure card and shortcuts fit 320 points at 1.8x text', (
    tester,
  ) async {
    await open(
      tester,
      events: [
        ..._turn.take(1),
        _event(
          'f',
          'tool-summary',
          tool: 'exec_command',
          status: 'failed',
          content: 'error: a long line of output that keeps going and going',
        ),
      ],
      live: _live(),
      size: const Size(320, 640),
      textScale: 1.8,
    );
    await tester.scrollUntilVisible(failure, 200, scrollable: conversation);
    expect(replies, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the summary card fits 320 points at 1.8x text', (tester) async {
    await open(
      tester,
      events: _turn,
      live: _live(status: 'running'),
      size: const Size(320, 640),
      textScale: 1.8,
    );
    await report(tester, _live(outcome: 'succeeded'));
    await tester.scrollUntilVisible(summary, 200, scrollable: conversation);
    expect(tester.takeException(), isNull);
  });
}
