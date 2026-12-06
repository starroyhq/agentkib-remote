import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/chat_composer.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/tool_details.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/tool_activity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

class _LeadClient extends FakeHostClient {
  _LeadClient(super.connection);

  final commandActions = <(String, Map<String, Object?>)>[];
  Map<String, Object?> receiptJson = const {'found': false};

  void disconnect() => updates.add(
    ConversationUpdate(
      state: ConversationState(sessionId: 'session-test', live: state),
      event: const HostEvent(type: 'disconnected'),
      connected: false,
    ),
  );

  @override
  Future<ControlReceipt> receipt(String requestId) async =>
      ControlReceipt.fromJson(receiptJson);

  @override
  Future<ControlResult> sessionAction(
    String operation,
    ControlContext context, {
    String agent = 'codex',
    Map<String, Object?> parameters = const {},
  }) async {
    commandActions.add((operation, parameters));
    return ControlResult.fromJson({
      'accepted': true,
      'requestId': 'action-${commandActions.length}',
    });
  }
}

void main() {
  late HostRepository host;
  late _LeadClient client;
  late MemorySecrets secrets;

  var openSeq = 0;

  Future<void> open(
    WidgetTester tester, {
    String agent = 'claude-code',
    LiveState? live,
    List<Map<String, Object?>> events = const [],
    Map<String, Object?> deviceOverrides = const {},
    Size size = const Size(390, 844),
    Future<ControlResult> Function()? onSend,
    Map<String, Object?> receiptJson = const {'found': false},
  }) async {
    final seq = ++openSeq;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    SharedPreferences.setMockInitialValues({});
    secrets = MemorySecrets();
    host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) {
        client = _LeadClient(connection)
          ..identity = Access.fromJson({
            'status': 'approved',
            'bootId': 'boot-p0-$seq',
            'protocolVersion': 2,
            'csrfToken': 'csrf-p0',
            'experimentalEnabled': true,
            'device': {
              'id': 'phone-p0',
              'name': 'iPhone',
              'send': true,
              'approve': true,
              'manage': true,
              'files': true,
              'attachments': true,
              'advancedControl': true,
              ...deviceOverrides,
            },
          })
          ..state = live ?? idleLive()
          ..page = ConversationEventPage.fromJson({
            'events': events,
            'next_cursor': null,
          })
          ..onSend = onSend
          ..receiptJson = receiptJson;
        return client;
      },
    );
    await host.connect('https://p0-$seq.example.test', name: 'Lead Mac');
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        key: ValueKey('p0-scope-$seq'),
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          hostProvider.overrideWith((ref) => host),
          preferencesProvider.overrideWith((ref) => Preferences()),
        ],
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light),
          darkTheme: buildAppTheme(Brightness.dark),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ConversationScreen(
            key: ValueKey('p0-conv-$seq'),
            session: testSession(agent: agent),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  group('Item 1: Terminal-occupied handover in approval & question cards', () {
    testWidgets(
      'terminal approval card shows takeover button, confirms turn termination, and dispatches handover-terminal',
      (tester) async {
        await open(
          tester,
          live: LiveState.fromJson({
            'sessionId': 'session-test',
            'revision': 4,
            'status': 'waiting',
            'executionMode': 'claude-follower',
            'sendEnabled': false,
            'stopEnabled': false,
            'terminalHandover': {'remoteAvailable': true},
            'approvals': [
              {
                'requestId': 'appr-1',
                'turnId': 'turn-1',
                'supported': false,
                'method': 'item/commandExecution/requestApproval',
                'toolName': 'Bash',
                'command': 'git push origin main',
              },
            ],
          }),
        );

        expect(find.text('In terminal'), findsOneWidget);
        expect(find.textContaining('on your computer'), findsNothing);
        final button = find.byKey(const ValueKey('card-terminal-handover'));
        expect(button, findsOneWidget);
        expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);

        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('ends the Claude Code session and its current turn'),
          findsOneWidget,
        );
        expect(find.textContaining('on your computer'), findsNothing);

        final liveReadsBefore = client.liveReads;
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await Future<void>.delayed(Duration.zero);
        });
        await tester.pumpAndSettle();

        expect(client.commandActions, hasLength(1));
        expect(client.commandActions.single.$1, 'handover-terminal');
        expect(client.commandActions.single.$2, {'handoffConfirmed': true});
        expect(client.liveReads, greaterThan(liveReadsBefore));
      },
    );

    testWidgets(
      'observed terminal question card supports direct takeover and omits button on history questions',
      (tester) async {
        await open(
          tester,
          live: LiveState.fromJson({
            'sessionId': 'session-test',
            'revision': 5,
            'status': 'waiting',
            'executionMode': 'claude-follower',
            'sendEnabled': false,
            'stopEnabled': false,
            'terminalHandover': {'remoteAvailable': true},
            'questions': [
              {
                'requestId': 'q-live',
                'turnId': 'turn-2',
                'supported': false,
                'method': 'claude/ask_user_question',
                'questions': [
                  {
                    'id': 'q1',
                    'question': 'Ship now?',
                    'options': [
                      {'label': 'Yes'},
                      {'label': 'Wait'},
                    ],
                  },
                ],
              },
            ],
          }),
          events: [
            {
              'id': 'q-old',
              'kind': 'user-message',
              'questionnaire': {
                'status': 'answered',
                'questions': [
                  {
                    'id': 'old1',
                    'question': 'Earlier choice?',
                    'options': [
                      {'label': 'A'},
                    ],
                    'answer': {
                      'selected': ['A'],
                    },
                  },
                ],
              },
            },
          ],
        );

        // Only the live observed terminal question card has the takeover button,
        // never the historical answered questionnaire.
        final buttons = find.byKey(const ValueKey('card-terminal-handover'));
        expect(buttons, findsOneWidget);
        expect(find.text('In terminal'), findsOneWidget);

        await tester.tap(buttons);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();
        expect(client.commandActions.single.$1, 'handover-terminal');
        expect(client.commandActions.single.$2, {'handoffConfirmed': true});
      },
    );

    testWidgets(
      'U16 disables takeover button with one objective reason when permission or eligibility is missing',
      (tester) async {
        await open(
          tester,
          deviceOverrides: {'advancedControl': false},
          live: LiveState.fromJson({
            'sessionId': 'session-test',
            'revision': 6,
            'status': 'waiting',
            'executionMode': 'claude-follower',
            'sendEnabled': false,
            'stopEnabled': false,
            'terminalHandover': {'remoteAvailable': true},
            'questions': [
              {
                'requestId': 'q-no-perm',
                'turnId': 'turn-3',
                'supported': false,
                'method': 'claude/ask_user_question',
                'questions': [
                  {
                    'id': 'q1',
                    'question': 'Continue?',
                    'options': [
                      {'label': 'Yes'},
                    ],
                  },
                ],
              },
            ],
          }),
        );

        final button = find.byKey(const ValueKey('card-terminal-handover'));
        expect(button, findsOneWidget);
        expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
        expect(
          find.byKey(const ValueKey('card-terminal-handover-reason')),
          findsNothing,
        );
        expect(find.textContaining('computer'), findsNothing);

        // Now grant permission but mark session not eligible for remote takeover.
        await open(
          tester,
          live: LiveState.fromJson({
            'sessionId': 'session-test',
            'revision': 7,
            'status': 'waiting',
            'executionMode': 'claude-follower',
            'sendEnabled': false,
            'stopEnabled': false,
            'terminalHandover': {'remoteAvailable': false},
            'approvals': [
              {
                'requestId': 'appr-no-elig',
                'turnId': 'turn-4',
                'supported': false,
                'method': 'item/commandExecution/requestApproval',
                'toolName': 'Bash',
                'command': 'rm -rf tmp',
              },
            ],
          }),
        );

        final disabledBtn = find.byKey(
          const ValueKey('card-terminal-handover'),
        );
        expect(disabledBtn, findsOneWidget);
        expect(tester.widget<OutlinedButton>(disabledBtn).onPressed, isNull);
        expect(
          find.byKey(const ValueKey('card-terminal-handover-reason')),
          findsNothing,
        );
      },
    );
  });

  group('Item 2: Bash tool rows show actual command first line', () {
    testWidgets(
      'collapsed Bash rows show first non-empty command line and preserve failed markers',
      (tester) async {
        await open(
          tester,
          events: [
            {
              'id': 'b1',
              'kind': 'tool-summary',
              'turn_id': 't1',
              'tool_name': 'Bash',
              'tool_status': 'completed',
              'tool': {
                'kind': 'execute',
                'title': 'git status -sb',
                'content': [
                  {
                    'type': 'terminal',
                    'command': 'git status -sb',
                    'output': 'M lib/a.dart',
                    'exit_code': 0,
                  },
                ],
              },
            },
            {
              'id': 'b2',
              'kind': 'tool-summary',
              'turn_id': 't1',
              'tool_name': 'Bash',
              'tool_status': 'completed',
              'tool': {
                'kind': 'execute',
                'title': 'Bash',
                'content': [
                  {
                    'type': 'terminal',
                    'command': '\n  flutter analyze --no-pub\necho done',
                    'output': 'No issues found!',
                    'exit_code': 0,
                  },
                ],
              },
            },
            {
              'id': 'b3',
              'kind': 'tool-summary',
              'turn_id': 't1',
              'tool_name': 'Bash',
              'tool_status': 'failed',
              'tool': {
                'kind': 'execute',
                'title': 'flutter test test/a_test.dart',
                'content': [
                  {
                    'type': 'terminal',
                    'command': 'flutter test test/a_test.dart',
                    'output': '1 test failed',
                    'exit_code': 1,
                  },
                ],
              },
            },
          ],
        );

        final group = find.byType(ToolActivityGroup);
        expect(group, findsOneWidget);
        expect(find.text('Process'), findsOneWidget);
        expect(find.textContaining('1 failed'), findsNothing);

        await tester.tap(
          find.descendant(of: group, matching: find.byType(InkWell)).first,
        );
        await tester.pumpAndSettle();

        expect(find.byType(ToolDetailRow), findsNWidgets(3));
        expect(find.text('git status -sb'), findsOneWidget);
        expect(find.text('flutter analyze --no-pub'), findsOneWidget);
        expect(find.text('flutter test test/a_test.dart'), findsOneWidget);
        expect(find.text('Bash'), findsNothing);
        expect(find.text('Failed'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ToolDetailRow),
            matching: find.text('Exit code 1'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('Item 3: Wide Markdown tables scroll horizontally on phone', () {
    testWidgets(
      '5-column Markdown table scrolls horizontally with unwrapped headers on 390px phone',
      (tester) async {
        await open(
          tester,
          size: const Size(390, 844),
          events: [
            {
              'id': 'md-table',
              'kind': 'agent-message',
              'content': '''
| Worker | Branch Name | Status | Test Result | Notes |
| --- | --- | --- | --- | --- |
| Worker-A | `feat/worker-report-ui` | Running | 42/42 passed | Waiting on backend schema merge before integration testing |
| Worker-B | `fix/markdown-table` | Review | 18/18 passed | Horizontal scroll and header fill verified on mobile |
''',
            },
          ],
        );

        final table = find.byType(Table);
        expect(table, findsOneWidget);
        final horizontalScroll = find.ancestor(
          of: table,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is SingleChildScrollView &&
                widget.scrollDirection == Axis.horizontal,
          ),
        );
        expect(horizontalScroll, findsOneWidget);
        // Table is wider than the 390px phone viewport instead of crushed into it.
        expect(tester.getSize(table).width, greaterThan(390));

        // Headers remain single-line (no multi-line vertical wrap).
        for (final header in [
          'Worker',
          'Branch Name',
          'Status',
          'Test Result',
          'Notes',
        ]) {
          final headerFinder = find.text(header);
          expect(headerFinder, findsOneWidget);
          expect(tester.getSize(headerFinder).height, lessThan(32));
        }
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Item 4: Sending >300ms spinner and unconfirmed send state', () {
    testWidgets(
      'pending message spins after 300ms and never shows a received toast',
      (tester) async {
        final sendFlight = Completer<ControlResult>();
        await open(tester, onSend: () => sendFlight.future);

        await tester.enterText(find.byType(TextField), 'Check slow send');
        await tester.pump();
        final sendFinder = find.byKey(const ValueKey('composer-send'));
        await tester.tap(sendFinder);
        await tester.pump();

        // Immediately disabled to block double-send, but NOT spinning yet.
        var button = tester.widget<ComposerCircleButton>(sendFinder);
        expect(button.onPressed, isNull);
        expect(button.loading, isFalse);

        // Still silent at 250ms (< 300ms).
        await tester.pump(const Duration(milliseconds: 250));
        button = tester.widget<ComposerCircleButton>(sendFinder);
        expect(button.loading, isFalse);

        // Past 300ms the message carries the spinner and the button stays quiet.
        await tester.pump(const Duration(milliseconds: 60));
        button = tester.widget<ComposerCircleButton>(sendFinder);
        expect(button.loading, isFalse);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('message-send-spinner')),
            matching: find.byType(LiquidGlassActivityIndicator),
          ),
          findsOneWidget,
        );

        sendFlight.complete(
          ControlResult.fromJson({'accepted': true, 'requestId': 'req-1'}),
        );
        await tester.pumpAndSettle();

        button = tester.widget<ComposerCircleButton>(sendFinder);
        expect(button.loading, isFalse);
        expect(find.byType(SnackBar), findsNothing);
      },
    );

    testWidgets(
      'unconfirmed send keeps its message and an editable composer after reconnect',
      (tester) async {
        await open(
          tester,
          receiptJson: const {'found': false},
          onSend: () async => throw const ApiException(
            'network_unknown',
            controlOutcome: 'unknown',
            requestId: 'req-missing',
          ),
        );

        await tester.enterText(find.byType(TextField), 'Keep this draft');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('composer-send')));
        await tester.pumpAndSettle();

        expect(client.sends, 1);
        expect(find.byKey(const ValueKey('conversation-verify')), findsNothing);
        expect(find.text('Outcome unconfirmed'), findsNothing);
        expect(find.text('Checking'), findsOneWidget);
        expect(
          find.textContaining('will not be sent again automatically'),
          findsNothing,
        );
        // The editor remains usable while the original payload is protected.
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.enabled, isTrue);
        expect(field.controller!.text, isEmpty);
        expect(find.text('Keep this draft'), findsOneWidget);
        // The original draft cannot be resent while its receipt is unsettled.
        expect(
          find.byKey(const ValueKey('uncertain-send-unlock')),
          findsNothing,
        );
        final send = find.byKey(const ValueKey('composer-send'));
        expect(tester.widget<ComposerCircleButton>(send).onPressed, isNull);
        await tester.tap(send, warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(client.sends, 1);

        // Reconnect automatic check never replays the original send and keeps
        // draft and send usable.
        client.disconnect();
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        expect(client.sends, 1);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
        expect(tester.widget<ComposerCircleButton>(send).onPressed, isNull);
        client.onSend = null;
        await tester.enterText(find.byType(TextField), 'Send a new draft');
        await tester.pump();
        expect(tester.widget<ComposerCircleButton>(send).onPressed, isNotNull);
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(client.sends, 2);
      },
    );

    testWidgets(
      'fast send under 300ms never triggers spinner',
      (tester) async {
        final fastSend = Completer<ControlResult>();
        await open(tester, onSend: () => fastSend.future);

        await tester.enterText(find.byType(TextField), 'Quick ping');
        await tester.pump();
        final sendFinder = find.byKey(const ValueKey('composer-send'));
        await tester.tap(sendFinder);
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          tester.widget<ComposerCircleButton>(sendFinder).loading,
          isFalse,
        );

        fastSend.complete(
          ControlResult.fromJson({'accepted': true, 'requestId': 'req-fast'}),
        );
        await tester.pumpAndSettle();
        // Advance past 300ms after completion to ensure timer was cancelled.
        await tester.pump(ChatComposer.busyIndicatorDelay);
        expect(
          tester.widget<ComposerCircleButton>(sendFinder).loading,
          isFalse,
        );
      },
    );
  });
}
