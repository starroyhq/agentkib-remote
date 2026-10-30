import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/quick_replies.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';
import 'support/sheet_actions.dart';

Map<String, Object?> _event(
  String id,
  String kind, {
  String turn = 'turn-a',
  String? at,
  String content = '',
  String? tool,
  String? status,
}) => {
  'id': id,
  'kind': kind,
  'turn_id': turn,
  'timestamp': ?at,
  'content': content,
  'tool_name': ?tool,
  'tool_status': ?status,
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
  _Client(super.connection, {Map<String, Object?> device = const {}}) {
    identity = Access.fromJson({
      ...approvedAccess().json,
      'device': {...approvedAccess().device!.json, 'organize': true, ...device},
    });
  }

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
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
  }) async {
    host = HostRepository(
      MemorySecrets(),
      clientFactory: (connection, _, _) {
        client = _Client(connection, device: device)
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
    // Waiting for the person again: the quick replies come back.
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
    expect(find.byKey(const ValueKey('turn-archive')), findsNothing);
    expect(find.byKey(const ValueKey('turn-changes')), findsNothing);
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
    await tester.pump();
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

  testWidgets('quick replies show only while the conversation waits for the '
      'person', (tester) async {
    await open(tester, events: _turn, live: _live());
    expect(replies, findsOneWidget);
    await report(tester, _live(status: 'running'));
    expect(replies, findsNothing);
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
    expect(replies, findsNothing);
    await report(tester, _live());
    expect(replies, findsOneWidget);
  });

  testWidgets('a read-only device gets no quick replies', (tester) async {
    await open(tester, events: _turn, live: _live(), device: {'send': false});
    expect(replies, findsNothing);
  });

  testWidgets('an operation to verify hides the quick replies', (tester) async {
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
    expect(replies, findsNothing);
  });

  testWidgets('a quick reply fills the draft without sending', (tester) async {
    await open(tester, events: _turn, live: _live());
    await tester.tap(find.text('Run the tests first'));
    await tester.pump();
    expect(composerField(tester).controller!.text, 'Run the tests first');
    await tester.tap(find.text('Continue'));
    await tester.pump();
    expect(
      composerField(tester).controller!.text,
      'Run the tests first\nContinue',
    );
    expect(client.sends, 0);
  });

  testWidgets('the editor adds, removes and restores, and keeps the list', (
    tester,
  ) async {
    await open(tester, events: _turn, live: _live());
    await tester.tap(find.byKey(const ValueKey('quick-replies-edit')));
    await tester.pumpAndSettle();
    expect(find.text('Quick replies'), findsWidgets);
    await tester.tap(find.byTooltip('Remove Continue'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add quick reply'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('quick-reply-field')),
      'Commit the change',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tapSheetAction(tester, 'quick-replies-done');
    await tester.pumpAndSettle();
    expect(find.text('Continue'), findsNothing);
    expect(find.text('Commit the change'), findsOneWidget);
    final saved = await SharedPreferences.getInstance();
    expect(saved.getString(QuickReplies.storageKey), contains('Commit'));

    // A new store reads the same list back.
    final store = QuickReplies();
    await store.initialize();
    expect(store.customized, isTrue);
    expect(store.items(lookupAppLocalizations(const Locale('en'))), [
      'Run the tests first',
      'Explain this change',
      'Summarize progress so far',
      'Commit the change',
    ]);

    await tester.tap(find.byKey(const ValueKey('quick-replies-edit')));
    await tester.pumpAndSettle();
    await tapSheetAction(tester, 'quick-replies-restore');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    await tapSheetAction(tester, 'quick-replies-done');
    await tester.pumpAndSettle();
    expect(find.text('Continue'), findsOneWidget);
    expect(find.text('Commit the change'), findsNothing);
    expect(saved.getString(QuickReplies.storageKey), isNull);
  });

  testWidgets('the failure card and quick replies fit 320 points at 1.8x '
      'text', (tester) async {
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
