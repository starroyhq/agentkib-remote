import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/slash_command_menu.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  // ------------------------------------------------------------------
  // The localized option builder.
  // ------------------------------------------------------------------
  group('slashCommandOptions', () {
    List<ClaudeCommandEntry> catalog(List<Object?> entries) =>
        entries.map(ClaudeCommandEntry.new).toList();

    test(
      'Claude options drop commands a remote device cannot run and localize the handled ones',
      () {
        final commands = catalog([
          {'name': 'context', 'builtin': true, 'description': 'Show context'},
          {'name': 'model', 'builtin': true},
          {'name': 'clear', 'builtin': true},
          {'name': 'loop', 'builtin': true},
          {'name': 'fast', 'builtin': true},
        ]);
        final options = slashCommandOptions(
          en,
          agent: 'claude-code',
          commands: commands,
        );
        final names = options.map((option) => option.name).toList();
        // The filter is runtime-protocol's own, applied with owner = false.
        expect(names, claudeMenuCommands(commands, false).map((c) => c.name));
        expect(names, containsAll(<String>['context', 'model']));
        for (final hidden in ['clear', 'loop', 'fast']) {
          expect(names, isNot(contains(hidden)), reason: hidden);
        }
        final model = options.firstWhere((option) => option.name == 'model');
        expect(model.description, en.slashModel);
        expect(model.argumentHint, '[model]');
        // A command AgentKib does not handle keeps the catalog's own text.
        final context = options.firstWhere(
          (option) => option.name == 'context',
        );
        expect(context.description, 'Show context');
        expect(context.argumentHint, isNull);
      },
    );

    test('Claude options are empty until the session reports a catalog', () {
      expect(
        slashCommandOptions(en, agent: 'claude-code', commands: null),
        isEmpty,
      );
    });

    test(
      'DeepSeek Harness options keep its own text, as this device may run them',
      () {
        final commands = catalog([
          {'name': 'compact', 'description': 'Compact older history'},
          {'name': 'export', 'description': 'Download this Session log'},
          {
            'name': 'goal',
            'description': 'Set or view the goal',
            'argumentHint': '[objective]',
          },
          {'name': 'permission', 'argumentHint': '<preset>'},
          {'name': 'plan', 'description': 'Enter or leave plan mode'},
        ]);
        List<SlashCommandOption> options({required bool fullAccess}) =>
            slashCommandOptions(
              en,
              agent: 'deepseek-harness',
              commands: commands,
              fullAccess: fullAccess,
            );
        // `/export` works only in DSH's window; `/goal` and `/permission`
        // need a device with full access.
        expect(options(fullAccess: false).map((option) => option.name), [
          'compact',
          'plan',
        ]);
        expect(options(fullAccess: true).map((option) => option.name), [
          'compact',
          'goal',
          'permission',
          'plan',
        ]);
        // DSH runs the command, so its own description stays.
        final goal = options(fullAccess: true)[1];
        expect(goal.description, 'Set or view the goal');
        expect(goal.argumentHint, '[objective]');
        expect(
          slashCommandOptions(en, agent: 'deepseek-harness', commands: null),
          isEmpty,
        );
      },
    );

    test('Codex options are the fixed localized menu list', () {
      final options = slashCommandOptions(en, agent: 'codex', commands: null);
      expect(options.map((option) => option.name), codexMenuCommands);
      final review = options.firstWhere((option) => option.name == 'review');
      expect(review.description, en.slashCodexReview);
      expect(review.argumentHint, '[branch]');
      final compact = options.firstWhere((option) => option.name == 'compact');
      expect(compact.description, en.slashCodexCompact);
      expect(compact.argumentHint, isNull);
    });
  });

  // ------------------------------------------------------------------
  // The menu widget: open condition, empty state and row selection.
  // ------------------------------------------------------------------
  group('SlashCommandMenu widget', () {
    Future<void> pumpMenu(
      WidgetTester tester, {
      required List<SlashCommandOption> options,
      required String draft,
      required bool catalogKnown,
      ValueChanged<String>? onChoose,
    }) => tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: SlashCommandMenu(
            options: options,
            draft: draft,
            catalogKnown: catalogKnown,
            onChoose: onChoose ?? (_) {},
          ),
        ),
      ),
    );

    testWidgets('shows the empty-state hint when the catalog is unknown', (
      tester,
    ) async {
      await pumpMenu(
        tester,
        options: const [],
        draft: '/',
        catalogKnown: false,
      );
      await tester.pump();
      expect(find.text(en.slashMenuEmpty), findsOneWidget);
    });

    testWidgets('renders nothing once the draft is no longer a bare query', (
      tester,
    ) async {
      final options = slashCommandOptions(en, agent: 'codex', commands: null);
      await pumpMenu(
        tester,
        options: options,
        draft: '/review main',
        catalogKnown: true,
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('slash-review')), findsNothing);
      expect(find.text('/review'), findsNothing);
    });

    testWidgets('tapping a row inserts the command with a trailing space', (
      tester,
    ) async {
      final options = slashCommandOptions(en, agent: 'codex', commands: null);
      String? chosen;
      await pumpMenu(
        tester,
        options: options,
        draft: '/rev',
        catalogKnown: true,
        onChoose: (text) => chosen = text,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('slash-review')));
      expect(chosen, '/review ');
    });
  });

  // ------------------------------------------------------------------
  // The menu and the send-time dispatch inside the conversation screen.
  // ------------------------------------------------------------------
  group('conversation screen dispatch', () {
    late HostRepository host;
    late MenuClient client;
    var providerOwnsHost = false;

    setUp(() async {
      providerOwnsHost = false;
      host = HostRepository(
        MemorySecrets(),
        clientFactory: (connection, _, _) => client = MenuClient(connection),
      );
      await host.connect('https://synthetic.example.test');
    });
    tearDown(() {
      if (!providerOwnsHost) host.dispose();
    });

    SessionSummary claudeSession() => SessionSummary.fromJson({
      ...testSession().json,
      'agent': 'claude-code',
    });

    Future<void> chat(
      WidgetTester tester, {
      required SessionSummary session,
    }) async {
      providerOwnsHost = true;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [hostProvider.overrideWith((ref) => host)],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: ConversationScreen(session: session),
          ),
        ),
      );
      await tester.pumpAndSettle();
      client.ready();
      await tester.pumpAndSettle();
    }

    testWidgets('the menu opens for a bare query and closes once completed', (
      tester,
    ) async {
      client.features = {'send'};
      await chat(tester, session: testSession());
      expect(find.byKey(const ValueKey('slash-command-menu')), findsNothing);
      await tester.enterText(find.byType(TextField), '/re');
      await tester.pump();
      expect(find.byKey(const ValueKey('slash-command-menu')), findsOneWidget);
      expect(find.byKey(const ValueKey('slash-review')), findsOneWidget);
      await tester.enterText(find.byType(TextField), '/review main');
      await tester.pump();
      expect(find.byKey(const ValueKey('slash-command-menu')), findsNothing);
    });

    testWidgets('choosing a row fills the composer with the command', (
      tester,
    ) async {
      client.features = {'send'};
      await chat(tester, session: testSession());
      await tester.enterText(find.byType(TextField), '/re');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('slash-review')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '/review ',
      );
    });

    testWidgets('a plain Claude command is sent as a normal message', (
      tester,
    ) async {
      client.commands = [
        {'name': 'context', 'builtin': true},
      ];
      client.features = {'send'};
      await chat(tester, session: claudeSession());
      await tester.enterText(find.byType(TextField), '/context');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();
      expect(client.sends, 1);
      expect(client.sentText, '/context');
      expect(client.actions, isEmpty);
    });

    testWidgets('Claude /model opus runs the settings action, not a message', (
      tester,
    ) async {
      client.identity = settingsAccess();
      host.synchronizeAccess();
      client.commands = [
        {'name': 'model', 'builtin': true},
        {'name': 'context', 'builtin': true},
      ];
      client.features = {'settings', 'send'};
      await chat(tester, session: claudeSession());
      await tester.enterText(find.byType(TextField), '/model opus');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();
      expect(client.sends, 0);
      expect(client.sentText, isNull);
      expect(client.actions, hasLength(1));
      expect(client.actions.single.$1, 'settings');
      expect(client.actions.single.$2, {'model': 'opus'});
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    });

    testWidgets('a refused Claude command shows the notice and sends nothing', (
      tester,
    ) async {
      client.commands = [
        {'name': 'clear', 'builtin': true},
      ];
      client.features = {'send'};
      await chat(tester, session: claudeSession());
      await tester.enterText(find.byType(TextField), '/clear');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();
      expect(client.sends, 0);
      expect(client.actions, isEmpty);
      expect(
        find.byKey(const ValueKey('composer-command-notice')),
        findsOneWidget,
      );
      expect(find.text(en.cmdClaudeClear), findsOneWidget);
      // The refused draft is kept so it can be edited.
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '/clear',
      );
    });

    testWidgets('Codex /review sends the AgentKib-written prompt', (
      tester,
    ) async {
      client.features = {'send'};
      await chat(tester, session: testSession());
      await tester.enterText(find.byType(TextField), '/review');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();
      expect(client.sends, 1);
      expect(client.sentText, en.reviewUncommitted);
      expect(client.actions, isEmpty);
    });

    testWidgets(
      'a running turn sends the /command text instead of dispatching it',
      (tester) async {
        // 运行态下 canSend 为假，与 TS Web composer 对齐：slash 分派不可达，
        // 发送改走 steer/queue-add，按字面文本处理。点发送按偏好直接发出，
        // 长按发送打开草稿菜单。
        client.identity = settingsAccess();
        host.synchronizeAccess();
        client.features = {'steer', 'queue-add', 'send'};
        client.state = LiveState.fromJson({
          'sessionId': 'session-test',
          'revision': 2,
          'status': 'running',
          'sendEnabled': false,
          'stopEnabled': true,
          'turnId': 'turn-test',
        });
        // 运行态有持续动画，pumpAndSettle 不会收敛，改用定量 pump。
        providerOwnsHost = true;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [hostProvider.overrideWith((ref) => host)],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: ConversationScreen(session: testSession()),
            ),
          ),
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        client.ready();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.enterText(find.byType(TextField), '/compact');
        await tester.pump();
        await tester.longPress(find.byKey(const ValueKey('composer-send')));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        // slash 分派被跳过：未打开面板、未派发 commandAction、未直接发送。
        expect(client.actions, isEmpty);
        expect(client.sends, 0);
        // 转而弹出 steer/queue-add 草稿菜单。
        expect(find.text(en.steer), findsOneWidget);
        expect(find.text(en.queueAdd), findsOneWidget);
      },
    );
  });
}

/// An approved device that may also change next-turn settings, so the
/// `/model <name>` command reaches the settings action.
Access settingsAccess() => Access.fromJson({
  ...approvedAccess().json,
  'device': {
    ...approvedAccess().device!.json,
    'settings': true,
    'advancedControl': true,
  },
});

/// Reports configurable capabilities (a Claude catalog and the available
/// features) and records the session actions and messages it is asked to send.
class MenuClient extends FakeHostClient {
  MenuClient(super.connection);

  /// The Claude command catalog the session reports; empty for Codex.
  List<Object?> commands = const [];

  /// The capability features that are available for the session.
  Set<String> features = {'send'};

  /// Session actions dispatched, as `(action, parameters)`.
  final actions = <(String, JsonMap)>[];

  /// The text of the last message sent, if any.
  String? sentText;

  @override
  Future<SessionCapabilities> sessionCapabilities(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionCapabilities.fromJson({
    'sessionId': sessionId,
    'features': {
      for (final feature in features) feature: {'available': true},
    },
    'commands': commands,
  });

  @override
  Future<SessionQueue> sessionQueue(
    String sessionId, {
    String agent = 'codex',
  }) async => SessionQueue.fromJson({'sessionId': sessionId, 'data': []});

  @override
  Future<ControlResult> sessionAction(
    String action,
    ControlContext context, {
    String agent = 'codex',
    JsonMap parameters = const {},
  }) async {
    actions.add((action, parameters));
    return ControlResult.fromJson({'accepted': true});
  }

  @override
  Future<ControlResult> send(
    ControlContext context, {
    String text = '',
    List<String> attachmentIds = const [],
    List<String> resourceIds = const [],
    List<HistoryReference> historyReferences = const [],
  }) async {
    sends++;
    sentText = text;
    return ControlResult.fromJson({'accepted': true, 'requestId': 'send-test'});
  }
}
