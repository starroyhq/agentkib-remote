import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

void main() {
  // 目录与期望菜单都从 fixtures/slash_commands.json 加载（形状源自 TS Web 客户端），
  // 并经由 SessionCapabilities.commands 构建，顺带验证该 getter 对线上形状的解析。
  final fixture = jsonObject(
    jsonDecode(File('fixtures/slash_commands.json').readAsStringSync()),
  );
  final capabilities = SessionCapabilities.fromJson({
    'commands': fixture['commands'],
  });
  final catalog = capabilities.commands;
  final ownerMenu = (fixture['ownerMenu']! as List).cast<String>();
  final remoteMenu = (fixture['remoteMenu']! as List).cast<String>();

  List<ClaudeCommandEntry> entries(List<Object?> raw) =>
      SessionCapabilities.fromJson({'commands': raw}).commands;

  group('SessionCapabilities.commands', () {
    test('reads the catalog and defaults to empty', () {
      expect(catalog.length, (fixture['commands']! as List).length);
      expect(catalog.first.name, 'probe-skill');
      expect(SessionCapabilities.fromJson({}).commands, isEmpty);
      // 非数组（畸形）时也不抛异常。
      expect(SessionCapabilities.fromJson({'commands': 'nope'}).commands, isEmpty);
    });
  });

  group('reading a slash command', () {
    final reads = <String, List<String>>{
      '/compact': ['compact', ''],
      '  /Config   permissionMode=auto  ': ['config', 'permissionMode=auto'],
      '/config\npermissionMode=auto': ['config', 'permissionMode=auto'],
      '/plugin:cmd do it': ['plugin:cmd', 'do it'],
      '/__remote-workflow': ['__remote-workflow', ''],
    };
    for (final entry in reads.entries) {
      final text = entry.key;
      final expected = entry.value;
      test('reads ${jsonEncode(text)}', () {
        final parsed = parseClaudeSlashCommand(text);
        expect(parsed, isNotNull);
        expect(parsed!.name, expected[0]);
        expect(parsed.args, expected[1]);
      });
    }
    for (final text in [
      '/private/tmp is a path',
      'hello /config',
      '/',
      '/ config',
      '',
      '/-x',
      '//config',
    ]) {
      test('leaves ${jsonEncode(text)} as text', () {
        expect(parseClaudeSlashCommand(text), isNull);
        expect(claudeCommandRefusal(text, owner: false, commands: catalog), isNull);
      });
    }
  });

  group('commands AgentKib refuses for every device', () {
    final cases = <String, String>{
      '/clear': 'claude-command-clear',
      '/clear fresh start': 'claude-command-clear',
      '/reset': 'claude-command-clear',
      '/NEW': 'claude-command-clear',
      '/loop 5m say hi': 'claude-command-background',
      '/proactive': 'claude-command-background',
      '/batch migrate everything': 'claude-command-background',
      '/goal': 'claude-command-goal',
      '/goal tests pass': 'claude-command-goal',
      '/rename': 'claude-command-rename',
      '/rename Probe title': 'claude-command-rename',
      '/name Probe title': 'claude-command-rename',
      '/model opus': 'claude-command-settings',
      '/effort high': 'claude-command-settings',
    };
    for (final entry in cases.entries) {
      final text = entry.key;
      final refusal = entry.value;
      test('$text -> $refusal', () {
        expect(claudeCommandRefusal(text, owner: true, commands: catalog), refusal);
        expect(claudeCommandRefusal(text, owner: false, commands: catalog), refusal);
        // 在尚无 worker 上报目录时也成立。
        expect(claudeCommandRefusal(text, owner: false), refusal);
      });
    }
  });

  test('the person at this computer sends everything', () {
    for (final text in [
      '/config permissionMode=auto',
      '/settings autoScroll=false',
      '/heapdump',
      '/doctor',
      '/model',
      '/effort',
      '/output-style Concise',
      '/autocompact 200000',
      '/mcp disable all',
      '/list-agents',
      '/compact',
      '/probe-skill tell me something',
      '/definitely-not-a-command',
    ]) {
      expect(
        claudeCommandRefusal(text, owner: true, commands: catalog),
        isNull,
        reason: text,
      );
    }
  });

  group('commands from a remote device', () {
    test('sends what it may run', () {
      for (final text in [
        '/compact',
        '/compact keep the test names',
        '/context',
        '/usage',
        '/cost',
        '/stats',
        '/init',
        '/review',
        '/code-review high 42',
        '/security-review',
        '/simplify src',
        '/verify',
        '/recap',
        '/deep-research topic',
        '/dataviz',
        '/claude-api',
        '/run',
        '/color orange',
        '/focus',
        '/fast',
        '/agents',
        '/reload-skills',
        '/model',
        '/effort',
        '/output-style',
        '/autocompact',
        '/mcp',
      ]) {
        expect(
          claudeCommandRefusal(text, owner: false, commands: catalog),
          isNull,
          reason: text,
        );
      }
    });

    test('refuses owner-only commands', () {
      for (final text in [
        '/config permissionMode=auto',
        '/settings',
        '/CONFIG autoScroll=false',
        '/output-style Concise',
        '/autocompact 200000',
        '/mcp disable all',
        '/heapdump',
        '/doctor',
        '/checkup',
        '/insights',
        '/list-agents',
        '/peers',
        '/fewer-permission-prompts',
        '/update-config',
        '/auto-mode-setup',
        '/reload-plugins',
        '/__remote-workflow',
      ]) {
        expect(
          claudeCommandRefusal(text, owner: false, commands: catalog),
          'claude-command-owner-only',
          reason: text,
        );
        // 内建清单覆盖尚无 worker 上报目录的那段时间。
        expect(
          claudeCommandRefusal(text, owner: false),
          'claude-command-owner-only',
          reason: text,
        );
      }
    });

    test('sends skills, custom and plugin commands, and unknown names', () {
      for (final text in [
        '/probe-skill tell me something',
        '/hello world',
        '/plugin:deploy staging',
        '/definitely-not-a-command',
      ]) {
        expect(
          claudeCommandRefusal(text, owner: false, commands: catalog),
          isNull,
          reason: text,
        );
      }
    });

    test('refuses a built-in that only the reported catalog knows', () {
      final commands = [
        ...catalog,
        const ClaudeCommandEntry({'name': 'new-thing', 'builtin': true}),
      ];
      expect(
        claudeCommandRefusal('/new-thing', owner: false, commands: commands),
        'claude-command-owner-only',
      );
      expect(
        claudeCommandRefusal('/new-thing', owner: false, commands: catalog),
        isNull,
      );
      expect(
        claudeCommandRefusal('/new-thing', owner: true, commands: commands),
        isNull,
      );
    });

    test('resolves aliases the reported catalog adds', () {
      final commands = [
        const ClaudeCommandEntry({
          'name': 'config',
          'builtin': true,
          'aliases': ['prefs'],
        }),
        const ClaudeCommandEntry({
          'name': 'clear',
          'builtin': true,
          'aliases': ['wipe'],
        }),
      ];
      expect(
        claudeCommandRefusal('/prefs x=1', owner: false, commands: commands),
        'claude-command-owner-only',
      );
      expect(
        claudeCommandRefusal('/prefs x=1', owner: true, commands: commands),
        isNull,
      );
      expect(
        claudeCommandRefusal('/wipe', owner: true, commands: commands),
        'claude-command-clear',
      );
    });

    test('keeps a project command from unlocking a built-in name or alias', () {
      // CLI 究竟运行哪个无法核验，所以套用更严格的规则。
      expect(
        claudeCommandRefusal(
          '/config',
          owner: false,
          commands: const [ClaudeCommandEntry({'name': 'config'})],
        ),
        'claude-command-owner-only',
      );
      expect(
        claudeCommandRefusal(
          '/settings',
          owner: false,
          commands: const [ClaudeCommandEntry({'name': 'settings'})],
        ),
        'claude-command-owner-only',
      );
      expect(
        claudeCommandRefusal(
          '/review',
          owner: false,
          commands: const [ClaudeCommandEntry({'name': 'review'})],
        ),
        isNull,
      );
    });

    test('ignores malformed catalog entries', () {
      final commands = entries(<Object?>[
        null,
        {'name': 7},
        {'name': 'x', 'aliases': 'config'},
        {'name': 'y', 'aliases': <Object?>[null, 3]},
      ]);
      expect(
        claudeCommandRefusal('/config', owner: false, commands: commands),
        'claude-command-owner-only',
      );
      expect(
        claudeCommandRefusal('/x', owner: false, commands: commands),
        isNull,
      );
      expect(
        claudeMenuCommands(commands, true).map((entry) => entry.name).toList(),
        ['x', 'y'],
      );
    });
  });

  group('a message with several blocks', () {
    final image = {
      'type': 'image',
      'source': {
        'type': 'base64',
        'media_type': 'image/png',
        'data': 'iVBORw0KGgo=',
      },
    };
    test('checks every text block', () {
      expect(
        claudeInputCommandRefusal(
          [image, {'type': 'text', 'text': '/config x=1'}],
          owner: false,
          commands: catalog,
        ),
        'claude-command-owner-only',
      );
      expect(
        claudeInputCommandRefusal(
          [
            {'type': 'text', 'text': 'hello'},
            {'type': 'text', 'text': '/clear'},
          ],
          owner: true,
          commands: catalog,
        ),
        'claude-command-clear',
      );
      expect(
        claudeInputCommandRefusal(
          [image, {'type': 'text', 'text': '/compact'}],
          owner: false,
          commands: catalog,
        ),
        isNull,
      );
    });
    test('passes plain text and anything without text', () {
      expect(
        claudeInputCommandRefusal('hello', owner: false, commands: catalog),
        isNull,
      );
      expect(
        claudeInputCommandRefusal('/heapdump', owner: false, commands: catalog),
        'claude-command-owner-only',
      );
      expect(
        claudeInputCommandRefusal(
          [image, {'type': 'text', 'text': 4}, null],
          owner: false,
          commands: catalog,
        ),
        isNull,
      );
      expect(
        claudeInputCommandRefusal(null, owner: false, commands: catalog),
        isNull,
      );
      expect(
        claudeInputCommandRefusal(
          {'text': '/config'},
          owner: false,
          commands: catalog,
        ),
        isNull,
      );
    });
  });

  group('what a command resolves to', () {
    test('names the command an alias runs', () {
      final name = claudeCommandDecision(
        '/name Probe title',
        owner: true,
        commands: catalog,
      )!;
      expect(name.name, 'name');
      expect(name.args, 'Probe title');
      expect(name.command, 'rename');
      expect(name.refusal, 'claude-command-rename');

      final model = claudeCommandDecision(
        '/model opus',
        owner: false,
        commands: catalog,
      )!;
      expect(model.command, 'model');
      expect(model.args, 'opus');
      expect(model.refusal, 'claude-command-settings');

      final cost = claudeCommandDecision(
        '/cost',
        owner: false,
        commands: catalog,
      )!;
      expect(cost.command, 'usage');
      expect(cost.refusal, isNull);

      final probe = claudeCommandDecision(
        '/probe-skill go',
        owner: false,
        commands: catalog,
      )!;
      expect(probe.command, 'probe-skill');
      expect(probe.refusal, isNull);

      expect(
        claudeCommandDecision('plain text', owner: true, commands: catalog),
        isNull,
      );
    });

    test('lists exactly the refusal codes', () {
      expect(claudeCommandRefusals, [
        'claude-command-clear',
        'claude-command-background',
        'claude-command-goal',
        'claude-command-rename',
        'claude-command-settings',
        'claude-command-owner-only',
      ]);
      expect(isClaudeCommandRefusal('claude-command-clear'), isTrue);
      expect(isClaudeCommandRefusal('claude-command'), isFalse);
      expect(isClaudeCommandRefusal(null), isFalse);
    });
  });

  group('the / menu', () {
    test('offers the owner everything but background, /clear and internal', () {
      expect(
        claudeMenuCommands(catalog, true).map((entry) => entry.name).toList(),
        ownerMenu,
      );
    });

    test('offers a remote device only what it may run', () {
      final menu = claudeMenuCommands(catalog, false);
      expect(menu.map((entry) => entry.name).toList(), remoteMenu);
      final byName = {for (final entry in menu) entry.name: entry};
      // 只允许无参数：无参数提示。/model 与 /effort 保留，AgentKib 代为映射。
      expect(byName['output-style']!.argumentHint, isNull);
      expect(byName['output-style']!.description, isNull);
      expect(byName['output-style']!.aliases, isEmpty);
      expect(byName['autocompact']!.argumentHint, isNull);
      expect(byName['mcp']!.argumentHint, isNull);
      expect(byName['model']!.argumentHint, '<model>');
      expect(byName['effort']!.argumentHint, '<low|medium|high|xhigh|max>');
      expect(byName['hello']!.description, 'Greets someone (project)');
      expect(byName['hello']!.argumentHint, '<name>');
      expect(byName['hello']!.aliases, isEmpty);
      expect(byName['usage']!.aliases, ['cost', 'stats']);
    });

    test('leaves out /fast, /focus and /color but still sends them', () {
      for (final owner in [true, false]) {
        final names = claudeMenuCommands(catalog, owner).map((e) => e.name);
        expect(
          names.where((n) => ['fast', 'focus', 'color'].contains(n)),
          isEmpty,
        );
        for (final text in ['/fast', '/focus on', '/color pink']) {
          expect(
            claudeCommandRefusal(text, owner: owner, commands: catalog),
            isNull,
          );
        }
      }
    });

    test('lists a name once, keeping the first entry', () {
      final menu = claudeMenuCommands(const [
        ClaudeCommandEntry({'name': 'Hello', 'description': 'first'}),
        ClaudeCommandEntry({'name': 'hello', 'description': 'second'}),
      ], true);
      expect(menu.length, 1);
      expect(menu.single.name, 'Hello');
      expect(menu.single.description, 'first');
      expect(menu.single.aliases, isEmpty);
    });
  });

  group('slash commands in a managed Codex session', () {
    test('leaves text that is not one of Codex\'s commands alone', () {
      for (final text in [
        'hello',
        '/private/tmp needs cleaning',
        '/unknown-command',
        '/effort high',
        '/prompts:review',
        'please /compact this',
        '',
      ]) {
        expect(codexCommandDecision(text), isNull, reason: text);
      }
    });

    test('stands in for commands with AgentKib\'s own control', () {
      final compact = codexCommandDecision('/compact')!;
      expect(compact.refusal, 'codex-command-agentkib');
      expect(compact.args, '');
      expect(compact.panel, isNull);
      expect(compact.action, isA<CodexCompactAction>());

      expect(codexCommandDecision('/fork')!.action, isA<CodexForkAction>());
      expect(
        codexCommandDecision('/stop')!.action,
        isA<CodexTerminalsCleanAction>(),
      );

      final clean = codexCommandDecision('/clean')!;
      expect(clean.command, 'stop');
      expect(clean.action, isA<CodexTerminalsCleanAction>());

      final plan = codexCommandDecision('/plan')!;
      final planAction = plan.action! as CodexSettingsAction;
      expect(planAction.mode, 'plan');
      expect(planAction.model, isNull);
      expect(planAction.draft, isNull);

      final planDraft =
          (codexCommandDecision('/plan  sketch the migration ')!.action!
              as CodexSettingsAction);
      expect(planDraft.mode, 'plan');
      expect(planDraft.draft, 'sketch the migration');

      final model =
          codexCommandDecision('/model gpt-6.1-sol')!.action!
              as CodexSettingsAction;
      expect(model.model, 'gpt-6.1-sol');
      expect(model.mode, isNull);

      final modelBare = codexCommandDecision('/model')!;
      expect(modelBare.action, isNull);
      expect(modelBare.panel, CodexCommandPanel.settings);

      expect(codexCommandDecision('/permissions')!.panel, CodexCommandPanel.settings);
      expect(codexCommandDecision('/status')!.panel, CodexCommandPanel.settings);

      final rename =
          codexCommandDecision('/rename Release prep')!.action!
              as CodexRenameAction;
      expect(rename.name, 'Release prep');
      expect(codexCommandDecision('/rename')!.panel, CodexCommandPanel.actions);
      expect(codexCommandDecision('/archive')!.panel, CodexCommandPanel.actions);

      final goal =
          codexCommandDecision('/goal Ship the release\nwith notes')!.action!
              as CodexGoalSetAction;
      expect(goal.objective, 'Ship the release\nwith notes');
      expect(codexCommandDecision('/goal')!.panel, CodexCommandPanel.goal);

      expect(codexCommandDecision('/diff')!.panel, CodexCommandPanel.files);

      CodexReviewPrompt review(String text) =>
          (codexCommandDecision(text)!.action! as CodexSendAction).prompt
              as CodexReviewPrompt;
      expect(review('/review').base, isNull);
      expect(review('/review main').base, 'main');
      expect(review('/REVIEW  origin/release-1.2 ').base, 'origin/release-1.2');
      expect(review('/review HEAD~3').base, 'HEAD~3');
      expect(review('/review 发布').base, '发布');

      expect(
        (codexCommandDecision('/init')!.action! as CodexSendAction).prompt,
        isA<CodexInitPrompt>(),
      );
    });

    test('does not drop the argument', () {
      for (final text in [
        '/compact now',
        '/fork here',
        '/archive it',
        '/status please',
        '/diff src',
        '/init here',
      ]) {
        final decision = codexCommandDecision(text)!;
        final parts = text.substring(1).split(' ');
        expect(decision.command, parts.first, reason: text);
        expect(decision.args, parts.sublist(1).join(' '), reason: text);
        expect(decision.refusal, 'codex-command-arguments', reason: text);
        expect(decision.action, isNull, reason: text);
        expect(decision.panel, isNull, reason: text);
      }
    });

    test('explains instead of sending', () {
      final cases = <String, String>{
        '/new': 'codex-command-new',
        '/clear': 'codex-command-new',
        '/review focus on auth': 'codex-command-review',
        '/review main;id': 'codex-command-review',
        r'/review $(id)': 'codex-command-review',
        '/review `id`': 'codex-command-review',
        '/review --output=x': 'codex-command-review',
        '/review ./main': 'codex-command-review',
        '/review main\nmore': 'codex-command-review',
        '/review ${'x' * 201}': 'codex-command-review',
        '/quit': 'codex-command-terminal',
        '/vim': 'codex-command-terminal',
        '/mcp': 'codex-command-terminal',
        '/CWD': 'codex-command-terminal',
        '  /resume': 'codex-command-terminal',
      };
      for (final entry in cases.entries) {
        final text = entry.key;
        final decision = codexCommandDecision(text)!;
        expect(decision.refusal, entry.value, reason: text);
        expect(decision.action, isNull, reason: text);
        expect(decision.panel, isNull, reason: text);
      }
    });

    test('resolves aliases and names its refusals', () {
      expect(codexCommandDecision('/pet')!.command, 'pets');
      expect(codexCommandDecision('/clean')!.command, 'stop');
      expect(codexCommandRefusals.every(isCodexCommandRefusal), isTrue);
      expect(isCodexCommandRefusal('claude-command-clear'), isFalse);
      // 每个菜单条目都会运行或打开某物。
      for (final name in codexMenuCommands) {
        final decision = codexCommandDecision('/$name')!;
        expect(
          decision.action != null || decision.panel != null,
          isTrue,
          reason: name,
        );
      }
    });
  });

  group("the slash menu's matching", () {
    test('reads the query', () {
      expect(slashCommandQuery('/'), '');
      expect(slashCommandQuery('/Comp'), 'comp');
      expect(slashCommandQuery('/plugin:cmd'), 'plugin:cmd');
    });
    test('opens no menu', () {
      for (final draft in [
        '',
        'compact',
        ' /compact',
        '/compact ',
        '/private/tmp',
        '/a b',
        '/x\n',
      ]) {
        expect(slashCommandQuery(draft), isNull, reason: jsonEncode(draft));
      }
    });
    test('orders names, then aliases, then names containing the query', () {
      final options = const [
        SlashCommandOption(name: 'recap'),
        SlashCommandOption(name: 'code-review', aliases: ['review']),
        SlashCommandOption(name: 'compact'),
        SlashCommandOption(name: 'usage', aliases: ['cost', 'stats']),
        SlashCommandOption(name: 'Context'),
      ];
      expect(
        matchSlashCommands(options, 'co').map((o) => o.name).toList(),
        ['code-review', 'compact', 'Context', 'usage'],
      );
      expect(
        matchSlashCommands(options, 'rev').map((o) => o.name).toList(),
        ['code-review'],
      );
      expect(
        matchSlashCommands(options, 'ca').map((o) => o.name).toList(),
        ['recap'],
      );
      expect(
        matchSlashCommands(options, '').map((o) => o.name).toList(),
        options.map((o) => o.name).toList(),
      );
      expect(matchSlashCommands(options, 'zzz'), isEmpty);
    });
  });

  group("AgentKib's own action for a refused command", () {
    test('maps the handled commands', () {
      final model = agentKibCommand(
        command: 'model',
        args: 'opus',
        refusal: 'claude-command-settings',
      )! as AgentKibSettingsCommand;
      expect(model.model, 'opus');
      expect(model.effort, isNull);

      final effort = agentKibCommand(
        command: 'effort',
        args: 'XHigh',
        refusal: 'claude-command-settings',
      )! as AgentKibSettingsCommand;
      expect(effort.effort, 'xhigh');
      expect(effort.model, isNull);

      final rename = agentKibCommand(
        command: 'rename',
        args: 'Probe title',
        refusal: 'claude-command-rename',
      )! as AgentKibRenameCommand;
      expect(rename.name, 'Probe title');

      final goal = agentKibCommand(
        command: 'goal',
        args: 'tests pass',
        refusal: 'claude-command-goal',
      )! as AgentKibGoalSetCommand;
      expect(goal.objective, 'tests pass');
    });

    test('only explains the rest', () {
      expect(
        agentKibCommand(
          command: 'effort',
          args: 'ultracode on',
          refusal: 'claude-command-settings',
        ),
        isNull,
      );
      expect(
        agentKibCommand(
          command: 'rename',
          args: '',
          refusal: 'claude-command-rename',
        ),
        isNull,
      );
      expect(
        agentKibCommand(command: 'goal', args: '', refusal: 'claude-command-goal'),
        isNull,
      );
      expect(
        agentKibCommand(
          command: 'clear',
          args: 'fresh',
          refusal: 'claude-command-clear',
        ),
        isNull,
      );
      expect(
        agentKibCommand(
          command: 'loop',
          args: '5m hi',
          refusal: 'claude-command-background',
        ),
        isNull,
      );
      expect(
        agentKibCommand(
          command: 'config',
          args: 'x=1',
          refusal: 'claude-command-owner-only',
        ),
        isNull,
      );
      expect(
        agentKibCommand(command: 'compact', args: 'now', refusal: null),
        isNull,
      );
    });

    test('explains unsupported effort levels', () {
      for (final args in ['auto', 'Ultracode on', 'turbo']) {
        expect(
          unsupportedEffortReason(
            command: 'effort',
            args: args,
            refusal: 'claude-command-settings',
          ),
          'claude-effort-unsupported',
          reason: args,
        );
      }
    });

    test('keeps the refusal otherwise', () {
      expect(
        unsupportedEffortReason(
          command: 'effort',
          args: 'HIGH',
          refusal: 'claude-command-settings',
        ),
        isNull,
      );
      expect(
        unsupportedEffortReason(command: 'effort', args: '', refusal: null),
        isNull,
      );
      expect(
        unsupportedEffortReason(
          command: 'model',
          args: 'auto',
          refusal: 'claude-command-settings',
        ),
        isNull,
      );
      expect(
        unsupportedEffortReason(
          command: 'effort',
          args: 'auto',
          refusal: 'claude-command-owner-only',
        ),
        isNull,
      );
    });
  });

  group('the AgentKib control a bare command opens', () {
    test('opens the right panel', () {
      expect(agentKibPanel(command: 'model', args: ''), AgentKibPanel.settings);
      expect(agentKibPanel(command: 'effort', args: ''), AgentKibPanel.settings);
      expect(agentKibPanel(command: 'goal', args: ''), AgentKibPanel.goal);
      expect(agentKibPanel(command: 'rename', args: ''), AgentKibPanel.actions);
    });
    test('opens nothing otherwise', () {
      expect(agentKibPanel(command: 'model', args: 'opus'), isNull);
      expect(agentKibPanel(command: 'rename', args: 'Probe title'), isNull);
      expect(agentKibPanel(command: 'goal', args: 'tests pass'), isNull);
      expect(agentKibPanel(command: 'clear', args: ''), isNull);
      expect(agentKibPanel(command: 'compact', args: ''), isNull);
      expect(agentKibPanel(command: 'config', args: ''), isNull);
    });
  });

  test('/plan typed after a space is offered anywhere in a draft', () {
    expect(slashPlanQuery('Fix the bug /pl'), 'pl');
    expect(slashPlanQuery('Fix the bug /PLAN'), 'plan');
    expect(slashPlanQuery('Fix the bug /'), isNull);
    expect(slashPlanQuery('Fix the bug /plans'), isNull);
    expect(slashPlanQuery('Fix the bug /model'), isNull);
    expect(slashPlanQuery('/pl'), isNull);
    expect(slashPlanQuery('path/pl'), isNull);
    expect(withoutPlanCommand('Fix the bug /pl'), 'Fix the bug');
    expect(withoutPlanCommand('Fix the bug  \n/plan'), 'Fix the bug');
    expect(withoutPlanCommand('/plan'), '');
  });
}
