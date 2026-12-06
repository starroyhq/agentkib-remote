import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/tool_details.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/tool_activity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

void main() {
  var seq = 0;

  Future<void> openConversation(
    WidgetTester tester, {
    required List<Map<String, Object?>> events,
    Locale locale = const Locale('zh'),
  }) async {
    seq++;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    SharedPreferences.setMockInitialValues({});
    final secrets = MemorySecrets();
    late FakeHostClient client;
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) {
        client = FakeHostClient(connection)
          ..identity = Access.fromJson({
            'status': 'approved',
            'bootId': 'boot-neon8-$seq',
            'protocolVersion': 2,
            'csrfToken': 'csrf-neon8',
            'experimentalEnabled': true,
            'device': {
              'id': 'phone-neon8',
              'name': 'iPhone',
              'send': true,
              'approve': true,
              'manage': true,
              'files': true,
              'attachments': true,
              'advancedControl': true,
            },
          })
          ..state = idleLive()
          ..page = ConversationEventPage.fromJson({
            'events': events,
            'next_cursor': null,
          });
        return client;
      },
    );
    await host.connect('https://neon8-$seq.example.test', name: 'Dev Mac');
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        key: ValueKey('neon8-scope-$seq'),
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          hostProvider.overrideWith((ref) => host),
          preferencesProvider.overrideWith(
            (ref) => Preferences()..locale = locale,
          ),
        ],
        child: MaterialApp(
          locale: locale,
          theme: buildAppTheme(Brightness.light),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ConversationScreen(
            key: ValueKey('neon8-conv-$seq'),
            session: testSession(agent: 'claude-code'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    client.ready();
    await tester.pumpAndSettle();
  }

  testWidgets(
    'hides whitespace-only assistant records between tool calls while preserving turn boundaries (desktop #409)',
    (tester) async {
      // Mirrors apps/desktop/test/fixtures/claude-tool-turns.jsonl:
      // Turn 1 has Bash -> whitespace-only agent-message -> Read -> reply;
      // Turn 2 starts on the next user message with its own Bash -> reply.
      await openConversation(
        tester,
        events: [
          {
            'id': 'u1',
            'kind': 'user-message',
            'content': '检查仓库状态',
            'timestamp': '2026-11-27T01:00:00Z',
          },
          {
            'id': 't1',
            'kind': 'tool-summary',
            'tool_name': 'Bash',
            'tool_status': 'completed',
            'content': 'git status --short',
            'timestamp': '2026-11-27T01:00:01Z',
            'tool': {
              'kind': 'execute',
              'title': 'git status --short',
              'content': [
                {'type': 'terminal', 'command': 'git status --short'},
              ],
            },
          },
          {
            'id': 'msg_fixture_blank',
            'kind': 'agent-message',
            'content': ' \n\t ',
            'timestamp': '2026-11-27T01:00:02Z',
          },
          {
            'id': 't2',
            'kind': 'tool-summary',
            'tool_name': 'Read',
            'tool_status': 'completed',
            'content': 'package.json',
            'timestamp': '2026-11-27T01:00:03Z',
            'tool': {
              'kind': 'read',
              'title': 'package.json',
              'content': [
                {'type': 'text', 'text': '{"name":"agentkib"}'},
              ],
            },
          },
          {
            'id': 'a1',
            'kind': 'agent-message',
            'content': '第一轮检查完成。',
            'timestamp': '2026-11-27T01:00:04Z',
          },
          {
            'id': 'u2',
            'kind': 'user-message',
            'content': '再跑测试',
            'timestamp': '2026-11-27T01:01:00Z',
          },
          {
            'id': 't3',
            'kind': 'tool-summary',
            'tool_name': 'Bash',
            'tool_status': 'completed',
            'content': 'pnpm test',
            'timestamp': '2026-11-27T01:01:01Z',
            'tool': {
              'kind': 'execute',
              'title': 'pnpm test',
              'content': [
                {
                  'type': 'terminal',
                  'command': 'pnpm test',
                  'output': 'all passed',
                },
              ],
            },
          },
          {
            'id': 'a2',
            'kind': 'agent-message',
            'content': '第二轮测试全部通过。',
            'timestamp': '2026-11-27T01:01:02Z',
          },
        ],
      );

      // The whitespace-only assistant record must not render a blank MessageCard,
      // and must not split Turn 1's Bash + Read into separate rows.
      expect(find.byType(ToolActivityGroup), findsOneWidget);
      expect(find.text('过程'), findsOneWidget);
      expect(find.text('执行了 1 个命令 · 调用了 1 个工具'), findsNothing);
      // Turn 2's single Bash stays in its own turn as a standalone ToolDetailRow.
      expect(find.byType(ToolDetailRow), findsOneWidget);
      expect(find.text('pnpm test'), findsOneWidget);
      // Only the 4 real messages (u1, a1, u2, a2) render as MessageCards (plus
      // Turn 2's standalone tool item). No blank card for msg_fixture_blank.
      expect(
        find.byWidgetPredicate(
          (w) => w is MessageCard && w.item.id == 'msg_fixture_blank',
        ),
        findsNothing,
      );
      expect(find.text('第一轮检查完成。'), findsOneWidget);
      expect(find.text('第二轮测试全部通过。'), findsOneWidget);

      // Expand Turn 1's folded group: both tools sit consecutively without blank rows,
      // and a command with no output renders without a trailing blank newline.
      await tester.tap(find.byType(ToolActivityGroup));
      await tester.pumpAndSettle();
      expect(find.text('git status --short'), findsOneWidget);
      expect(find.text('package.json'), findsOneWidget);

      await tester.tap(find.text('git status --short'));
      await tester.pumpAndSettle();
      final terminalText = tester.widget<SelectableText>(
        find.descendant(
          of: find.byKey(const ValueKey('tool-detail-scroll')),
          matching: find.byType(SelectableText),
        ),
      );
      expect(terminalText.data, r'$ git status --short');

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
