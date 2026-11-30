import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/interaction_screen.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/approval_card.dart';
import 'package:agentkib_remote/ui/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';

Approval _approval(Map<String, Object?> extra) => Approval.fromJson({
  'requestId': 'a',
  'turnId': 'turn',
  'method': 'item/commandExecution/requestApproval',
  'supported': true,
  ...extra,
});

void main() {
  group('approvalSummary', () {
    test('prefers the command, then tool input, then changed files', () {
      expect(
        approvalSummary(_approval({'command': 'rm -rf build'})),
        'rm -rf build',
      );
      expect(
        approvalSummary(
          _approval({
            'command': ['git', 'push', '--force'],
          }),
        ),
        'git push --force',
      );
      expect(
        approvalSummary(
          _approval({
            'input': {'file_path': '/tmp/a.txt'},
          }),
        ),
        '/tmp/a.txt',
      );
      expect(
        approvalSummary(
          _approval({
            'changes': {'lib/a.dart': {}, 'lib/b.dart': {}},
          }),
        ),
        'lib/a.dart\nlib/b.dart',
      );
      expect(
        approvalSummary(
          _approval({
            'changes': [
              {'path': 'lib/c.dart'},
            ],
          }),
        ),
        'lib/c.dart',
      );
    });

    test('returns nothing when the request carries no readable target', () {
      expect(approvalSummary(_approval({})), isNull);
      expect(approvalSummary(_approval({'command': '   '})), isNull);
      expect(
        approvalSummary(
          _approval({
            'input': {'other': 1},
          }),
        ),
        isNull,
      );
    });
  });

  group('approval card', () {
    late HostRepository host;
    late FakeHostClient client;
    setUp(() async {
      host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) =>
            client = FakeHostClient(connection),
      );
      await host.connect('https://synthetic.example.test');
      client.identity = Access.fromJson({
        ...client.identity!.json,
        'device': {...client.identity!.device!.json, 'extendedApproval': true},
      });
      host.synchronizeAccess();
      client.state = LiveState.fromJson({
        ...idleLive().json,
        'approvals': [
          {
            'requestId': 'a',
            'turnId': 'turn',
            'method': 'item/commandExecution/requestApproval',
            'supported': true,
            'toolName': 'exec_command',
            'cwd': '/Users/dev/AgentKib',
            'command': 'rm -rf build && flutter build ios',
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
              {
                'id': 'deny',
                'label': 'Deny',
                'scope': 'once',
                'decision': 'decline',
              },
            ],
          },
        ],
      });
    });
    tearDown(() => host.dispose());

    Future<ConversationController> open(WidgetTester tester) async {
      final controller = ConversationController(host, testSession());
      await controller.initialize();
      client.ready();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: InteractionScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        controller.dispose();
      });
      return controller;
    }

    testWidgets('shows the command first without exposing its routing method', (
      tester,
    ) async {
      await open(tester);
      final box = find.byType(CodeBox);
      expect(box, findsOneWidget);
      expect(
        find.descendant(
          of: box,
          matching: find.text('rm -rf build && flutter build ios'),
        ),
        findsOneWidget,
      );
      // The decisive line sits above the raw request and the decisions.
      expect(
        tester.getTopLeft(box).dy,
        lessThan(tester.getTopLeft(find.text('Allow once')).dy),
      );
      final complete = tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((value) => value.data ?? '')
          .join();
      expect(complete, contains('requestId'));
      expect(complete, contains('availableDecisions'));
      expect(
        complete,
        isNot(contains('item/commandExecution/requestApproval')),
      );
      expect(
        tester
            .widget<SelectableText>(
              find.descendant(of: box, matching: find.byType(SelectableText)),
            )
            .style
            ?.fontFamily,
        appMono.fontFamily,
      );
    });

    testWidgets(
      'ranks decisions: deny beside allow-once, broader scope apart',
      (tester) async {
        await open(tester);
        expect(find.widgetWithText(FilledButton, 'Allow once'), findsOneWidget);
        expect(find.widgetWithText(OutlinedButton, 'Deny'), findsOneWidget);
        expect(
          find.widgetWithText(OutlinedButton, 'Allow for session'),
          findsOneWidget,
        );
        final deny = tester.getTopLeft(find.text('Deny'));
        final once = tester.getTopLeft(find.text('Allow once'));
        final session = tester.getTopLeft(find.text('Allow for session'));
        expect(deny.dy, once.dy);
        expect(deny.dx, lessThan(once.dx));
        expect(session.dy, greaterThan(once.dy));
      },
    );

    testWidgets('a broader grant still asks before anything is sent', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.text('Allow for session'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('This grants permission for this session'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('This grants permission for this session'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
