/// 托管会话里的斜杠命令：解析、判定与 `/` 菜单过滤的纯逻辑。
///
/// 本文件从只读 TypeScript 参考移植而来，分三部分：
///   - Claude Code（对应 runtime-protocol/claude-commands.ts）：CLI 把以 `/name`
///     开头的消息当作命令。AgentKib 大多照发，但有两条限制——它无法代办的命令对所有
///     设备拒绝；远程设备只能运行这里列出的内建命令。
///   - Codex（对应 runtime-protocol/codex-commands.ts）：app-server 没有斜杠命令，
///     所以 AgentKib 决定每条 `/name` 消息改做什么：跑自己的动作、打开控制面板、
///     作为普通消息发送（`/review`、`/init`），或说明为何不发。
///   - 共享辅助（对应 session-ui/slash-commands.tsx 的非 React 部分）：`/` 菜单的
///     查询解析、匹配排序，以及被拒命令对应的 AgentKib 动作/面板判定。
///
/// 这里保持与本地化无关（不含任何文案）；文案与菜单选项构建在上层 app 完成。
library;

// ==========================================================================
// Claude Code
// ==========================================================================

/// CLI 在 initialize 时上报的命令目录（`commands`）中的一条。
///
/// 故意做成「宽容」的原始数据包装：直接读取 [raw]，字段类型不符或为 null 时返回
/// null/空，绝不抛异常。这样即便目录里混入了畸形条目，判定逻辑仍能照常运行并套用
/// 更严格的拒绝规则（对应 TS 的「ignores malformed catalog entries」用例）。
class ClaudeCommandEntry {
  const ClaudeCommandEntry(this.raw);

  /// 目录里这条命令的原始 JSON 值（可能是对象、null 或类型错误的值）。
  final Object? raw;

  Object? _field(String key) {
    final value = raw;
    return value is Map ? value[key] : null;
  }

  /// 目录上报的原始名称（保留大小写），仅用于菜单展示；缺失或非字符串时为 null。
  String? get _reportedName {
    final value = _field('name');
    return value is String ? value : null;
  }

  /// 归一化为小写的命令名，用于匹配与去重；缺失或类型错误时为 null。
  String? get name => _reportedName?.toLowerCase();

  /// 命令描述；非字符串时为 null。
  String? get description {
    final value = _field('description');
    return value is String ? value : null;
  }

  /// 参数提示；非字符串时为 null。
  String? get argumentHint {
    final value = _field('argumentHint');
    return value is String ? value : null;
  }

  /// CLI 在自己的命令上设置的标记；技能、自定义与插件命令不带它。
  bool get builtin => _field('builtin') == true;

  /// 别名列表，过滤掉非字符串元素；缺失或非数组时为空。
  List<String> get aliases {
    final value = _field('aliases');
    if (value is! List) return const [];
    return [
      for (final alias in value)
        if (alias is String) alias,
    ];
  }
}

/// 一条被识别出的 Claude 斜杠命令。
class ClaudeSlashCommand {
  const ClaudeSlashCommand({required this.name, required this.args});

  /// 输入的名字，小写、去掉斜杠；可能是别名。
  final String name;

  /// 名字之后的全部内容，已去首尾空白。
  final String args;
}

/// AgentKib 没有转发消息的原因；客户端据此向用户解释。
const List<String> claudeCommandRefusals = [
  'claude-command-clear',
  'claude-command-background',
  'claude-command-goal',
  'claude-command-rename',
  'claude-command-settings',
  'claude-command-owner-only',
];

/// [value] 是否为已知的 Claude 命令拒绝码。
bool isClaudeCommandRefusal(Object? value) =>
    claudeCommandRefusals.contains(value);

/// 一条命令判定结果。[name]/[args] 来自输入，[command] 是解析别名后真正运行的命令。
class ClaudeCommandDecision {
  const ClaudeCommandDecision({
    required this.name,
    required this.args,
    required this.command,
    required this.refusal,
  });

  /// 输入的名字，小写、去掉斜杠；可能是别名。
  final String name;

  /// 名字之后的全部内容，已去首尾空白。
  final String args;

  /// 名字实际运行的命令，别名已解析。
  final String command;

  /// 拒绝码；可发送时为 null。
  final String? refusal;
}

/// `/` 菜单提供的一条命令。
class ClaudeMenuCommand {
  const ClaudeMenuCommand({
    required this.name,
    required this.aliases,
    this.description,
    this.argumentHint,
  });

  final String name;
  final String? description;

  /// 仅允许无参数运行的命令会略去它。
  final String? argumentHint;
  final List<String> aliases;
}

// CLI 只有在名字后紧跟空白或行尾时才把 `/name` 当作命令，所以像 `/private/tmp`
// 这样的路径会原样作为文本交给模型。
final RegExp _claudeCommandPattern = RegExp(
  r'^/([A-Za-z0-9_][A-Za-z0-9_:.-]{0,127})(?=\s|$)([\s\S]*)$',
);

/// Claude Code 2.1.311（已核验版本）的内建命令。目录会给它们打上 `builtin`；
/// 这份清单覆盖尚无 worker 上报目录的那段时间。
const Set<String> _claudeBuiltin = {
  'agents',
  'auto-mode-setup',
  'autocompact',
  'batch',
  'claude-api',
  'clear',
  'code-review',
  'color',
  'compact',
  'config',
  'context',
  'dataviz',
  'debug',
  'deep-research',
  'doctor',
  'effort',
  'fast',
  'fewer-permission-prompts',
  'focus',
  'goal',
  'heapdump',
  'init',
  'insights',
  'list-agents',
  'loop',
  'mcp',
  'model',
  'output-style',
  'plugin-authoring',
  'recap',
  'reload-plugins',
  'reload-skills',
  'rename',
  'run',
  'run-skill-generator',
  'security-review',
  'simplify',
  'team-onboarding',
  'update-config',
  'usage',
  'verify',
  'workflow-authoring',
  'workflow-launch-exec',
  '__remote-workflow',
};

/// 2.1.311 的别名；目录里的 `aliases` 会补充更新版 CLI 上报的别名。
const Map<String, String> _claudeAliases = {
  'checkup': 'doctor',
  'cost': 'usage',
  'name': 'rename',
  'new': 'clear',
  'peers': 'list-agents',
  'proactive': 'loop',
  'reset': 'clear',
  'review': 'code-review',
  'settings': 'config',
  'stats': 'usage',
};

/// 远程设备可以运行的内建命令：它们报告会话状态，或展开为一段提示，
/// 其中的工具调用仍走正常审批。
const Set<String> _claudeRemote = {
  'agents',
  'claude-api',
  'code-review',
  'color',
  'compact',
  'context',
  'dataviz',
  'deep-research',
  'fast',
  'focus',
  'init',
  'recap',
  'reload-skills',
  'run',
  'security-review',
  'simplify',
  'usage',
  'verify',
};

/// 无参数时只报告、带参数时会改动本机设置的命令。
const Set<String> _claudeRemoteWithoutArguments = {
  'autocompact',
  'effort',
  'mcp',
  'model',
  'output-style',
};

/// 只服务 CLI 自己 server 启动的会话的命令。
const Set<String> _claudeInternal = {'workflow-launch-exec'};

/// 在托管会话里什么都不做的命令（2.1.311 下）：`/fast` 回复 Agent SDK 不支持快速模式，
/// `/focus` 回复此处尚不可用，`/color` 给终端提示栏上色而 AgentKib 不显示它。
/// 菜单里略去它们；若输入了仍会照发，由 Claude Code 的回复解释。
const Set<String> _claudeNoEffect = {'fast', 'focus', 'color'};

/// 读出一条 Claude 斜杠命令，若该文本不是命令则返回 null。
ClaudeSlashCommand? parseClaudeSlashCommand(String text) {
  final match = _claudeCommandPattern.firstMatch(text.trimLeft());
  if (match == null) return null;
  return ClaudeSlashCommand(
    name: match.group(1)!.toLowerCase(),
    args: match.group(2)!.trim(),
  );
}

// 一个输入的名字可能运行的每一个命令：先是别名目标，再是名字本身。当技能与某个别名
// 同名时，CLI 究竟选哪个无法核验，所以两者都检查。
List<String> _claudeCandidates(
  String name,
  List<ClaudeCommandEntry> commands,
) {
  final names = <String>{};
  final alias = _claudeAliases[name];
  if (alias != null) names.add(alias);
  for (final entry in commands) {
    final target = entry.name;
    if (target != null &&
        entry.aliases.any((alias) => alias.toLowerCase() == name)) {
      names.add(target);
    }
  }
  names.add(name);
  return names.toList();
}

String? _claudeRefusal(
  String name,
  String args,
  bool owner,
  List<ClaudeCommandEntry> commands,
) {
  if (name == 'clear') return 'claude-command-clear';
  if (name == 'loop' || name == 'batch') return 'claude-command-background';
  if (name == 'goal') return 'claude-command-goal';
  if (name == 'rename') return 'claude-command-rename';
  if ((name == 'model' || name == 'effort') && args.isNotEmpty) {
    return 'claude-command-settings';
  }
  if (owner || _claudeRemote.contains(name)) return null;
  if (_claudeRemoteWithoutArguments.contains(name)) {
    return args.isNotEmpty ? 'claude-command-owner-only' : null;
  }
  final builtin =
      _claudeBuiltin.contains(name) ||
      commands.any((entry) => entry.builtin && entry.name == name);
  return builtin ? 'claude-command-owner-only' : null;
}

/// AgentKib 会拿这条消息怎么办；该消息不是命令时返回 null。
ClaudeCommandDecision? claudeCommandDecision(
  String text, {
  required bool owner,
  List<ClaudeCommandEntry>? commands,
}) {
  final parsed = parseClaudeSlashCommand(text);
  if (parsed == null) return null;
  final catalog = commands ?? const <ClaudeCommandEntry>[];
  final names = _claudeCandidates(parsed.name, catalog);
  for (final name in names) {
    final found = _claudeRefusal(name, parsed.args, owner, catalog);
    if (found != null) {
      return ClaudeCommandDecision(
        name: parsed.name,
        args: parsed.args,
        command: name,
        refusal: found,
      );
    }
  }
  return ClaudeCommandDecision(
    name: parsed.name,
    args: parsed.args,
    command: names.first,
    refusal: null,
  );
}

/// AgentKib 为何不把这段文本发给 Claude Code；会发送时返回 null。
String? claudeCommandRefusal(
  String text, {
  required bool owner,
  List<ClaudeCommandEntry>? commands,
}) =>
    claudeCommandDecision(text, owner: owner, commands: commands)?.refusal;

/// 一条消息里的首个拒绝：输入可以是字符串，或内容块数组（逐个检查其中的文本块）。
/// CLI 究竟从哪个块读取命令无法核验。
String? claudeInputCommandRefusal(
  Object? input, {
  required bool owner,
  List<ClaudeCommandEntry>? commands,
}) {
  final texts = <String>[];
  if (input is String) {
    texts.add(input);
  } else if (input is List) {
    for (final block in input) {
      if (block is Map &&
          block['type'] == 'text' &&
          block['text'] is String) {
        texts.add(block['text'] as String);
      }
    }
  }
  for (final text in texts) {
    final found = claudeCommandRefusal(text, owner: owner, commands: commands);
    if (found != null) return found;
  }
  return null;
}

/// `/` 菜单按目录顺序提供的命令。后台命令、`/clear`（AgentKib 改为新开会话）、内部命令
/// 以及在此无效的命令（`/fast`、`/focus`、`/color`）对所有人略去；远程设备还会失去它不能
/// 运行的内建命令，以及只能无参数运行的命令的参数提示。`/goal`、`/rename`、`/model`、
/// `/effort` 保留：客户端会运行或打开 AgentKib 自己的控制。
List<ClaudeMenuCommand> claudeMenuCommands(
  List<ClaudeCommandEntry> commands,
  bool owner,
) {
  final seen = <String>{};
  final menu = <ClaudeMenuCommand>[];
  for (final entry in commands) {
    final name = entry.name;
    if (name == null ||
        seen.contains(name) ||
        name.startsWith('_') ||
        _claudeInternal.contains(name) ||
        _claudeNoEffect.contains(name)) {
      continue;
    }
    seen.add(name);
    // 恰好在「裸输入该命令不会因这些原因被拒」时提供它。
    final bare = claudeCommandDecision('/$name', owner: owner, commands: commands);
    if (bare == null ||
        bare.refusal == 'claude-command-background' ||
        bare.refusal == 'claude-command-clear' ||
        bare.refusal == 'claude-command-owner-only') {
      continue;
    }
    final argumentsAllowed = owner ||
        !_claudeRemoteWithoutArguments.contains(name) ||
        name == 'model' ||
        name == 'effort';
    final description = entry.description;
    final argumentHint = entry.argumentHint;
    menu.add(
      ClaudeMenuCommand(
        name: entry._reportedName ?? name,
        description:
            (description != null && description.isNotEmpty) ? description : null,
        argumentHint:
            (argumentsAllowed && argumentHint != null && argumentHint.isNotEmpty)
                ? argumentHint
                : null,
        aliases: entry.aliases,
      ),
    );
  }
  return menu;
}

// ==========================================================================
// Codex
// ==========================================================================

/// 一条命令不被发送的原因；客户端据此向用户解释。
const List<String> codexCommandRefusals = [
  // AgentKib 自己的动作或控制替代了它，但此刻不可用。
  'codex-command-agentkib',
  // AgentKib 为它准备的动作不接受参数。
  'codex-command-arguments',
  'codex-command-new',
  // `/review` 只接受一个分支、标签或提交，或什么都不带。
  'codex-command-review',
  // 它只在 Codex 的终端 UI 里有效。
  'codex-command-terminal',
];

/// [value] 是否为已知的 Codex 命令拒绝码。
bool isCodexCommandRefusal(Object? value) =>
    codexCommandRefusals.contains(value);

/// 一条命令打开的 AgentKib 控制面板。
enum CodexCommandPanel { settings, goal, actions, files }

/// AgentKib 为某条命令写的消息；上层按读者语言措辞。
sealed class CodexCommandPrompt {
  const CodexCommandPrompt();
}

/// `/review`：[base] 是用来对比的基准，为 null 时审查未提交的改动。
final class CodexReviewPrompt extends CodexCommandPrompt {
  const CodexReviewPrompt({this.base});
  final String? base;
}

/// `/init`：为当前目录写一份 AGENTS.md。
final class CodexInitPrompt extends CodexCommandPrompt {
  const CodexInitPrompt();
}

/// 一条命令要运行的会话动作及其字段。
sealed class CodexCommandAction {
  const CodexCommandAction();
}

/// 以 AgentKib 写好的普通消息发送，替代该命令。
final class CodexSendAction extends CodexCommandAction {
  const CodexSendAction(this.prompt);
  final CodexCommandPrompt prompt;
}

final class CodexCompactAction extends CodexCommandAction {
  const CodexCompactAction();
}

final class CodexForkAction extends CodexCommandAction {
  const CodexForkAction();
}

final class CodexTerminalsCleanAction extends CodexCommandAction {
  const CodexTerminalsCleanAction();
}

final class CodexRenameAction extends CodexCommandAction {
  const CodexRenameAction(this.name);
  final String name;
}

final class CodexGoalSetAction extends CodexCommandAction {
  const CodexGoalSetAction(this.objective);
  final String objective;
}

/// 切换下一轮设置。[mode] 为 'plan' 或 null；[model] 为模型 id 或 null；两者恰有其一。
/// [draft] 是设置保存后留在输入框里的内容（仅 `/plan <prompt>` 用到）。
final class CodexSettingsAction extends CodexCommandAction {
  const CodexSettingsAction({this.mode, this.model, this.draft});
  final String? mode;
  final String? model;
  final String? draft;
}

/// AgentKib 在 Codex 会话里对一条消息的处理结果。
class CodexCommandDecision {
  const CodexCommandDecision({
    required this.command,
    required this.args,
    required this.refusal,
    this.action,
    this.panel,
  });

  /// 命令本身，别名已解析，小写、去掉斜杠。
  final String command;

  /// 名字之后的全部内容，已去首尾空白。
  final String args;

  /// 当上层既不运行 [action] 也不打开 [panel] 时展示的原因。
  final String refusal;
  final CodexCommandAction? action;
  final CodexCommandPanel? panel;
}

// 与 Claude Code 一致：只有名字后紧跟空白或行尾时 `/name` 才是命令，所以像
// `/private/tmp` 这样的路径会原样作为文本。
final RegExp _codexCommandPattern = RegExp(
  r'^/([A-Za-z0-9_][A-Za-z0-9_:.-]{0,127})(?=\s|$)([\s\S]*)$',
);

// 一个版本号，如 `main`、`origin/main`、`v1.2` 或 `HEAD~3`。消息会让 Codex 运行
// `git merge-base HEAD <base>`，所以不含任何会被 shell 特殊解释的字符，也不以 `-` 开头。
final RegExp _codexReviewBase = RegExp(
  r'^(?![-./])[\p{L}\p{N}._/@{}~^+-]{1,200}$',
  unicode: true,
);

/// Codex 0.163.0 的 `SlashCommand`，按其终端 UI 接受的名字列出。
const Set<String> _codexTerminalCommands = {
  'model',
  'daybreak',
  'ide',
  'permissions',
  'keymap',
  'vim',
  'setup-default-sandbox',
  'experimental',
  'approve',
  'memories',
  'skills',
  'import',
  'hooks',
  'review',
  'rename',
  'new',
  'archive',
  'delete',
  'resume',
  'fork',
  'worktree',
  'app',
  'init',
  'compact',
  'config',
  'recap',
  'plan',
  'voice',
  'goal',
  'agents',
  'side',
  'btw',
  'copy',
  'export',
  'raw',
  'tui',
  'diff',
  'mention',
  'status',
  'daemon',
  'warnings',
  'cd',
  'pwd',
  'usage',
  'debug-config',
  'title',
  'statusline',
  'theme',
  'pets',
  'mcp',
  'apps',
  'plugins',
  'logout',
  'quit',
  'exit',
  'feedback',
  'rollout',
  'ps',
  'stop',
  'clear',
  'test-approval',
  'subagents',
  'debug-m-drop',
  'debug-m-update',
};

const Map<String, String> _codexAliases = {
  'cwd': 'pwd',
  'pet': 'pets',
  'clean': 'stop',
};

/// AgentKib 会拿 Codex 会话里的这条消息怎么办；作为文本发送时返回 null。
CodexCommandDecision? codexCommandDecision(String text) {
  final match = _codexCommandPattern.firstMatch(text.trimLeft());
  if (match == null) return null;
  final typed = match.group(1)!.toLowerCase();
  final command = _codexAliases[typed] ?? typed;
  if (!_codexTerminalCommands.contains(command)) return null;
  final args = match.group(2)!.trim();

  // 无参数命令的结果：带了参数就拒绝，否则采用给定的动作/面板。
  CodexCommandDecision bare({
    CodexCommandAction? action,
    CodexCommandPanel? panel,
  }) =>
      args.isNotEmpty
          ? CodexCommandDecision(
              command: command,
              args: args,
              refusal: 'codex-command-arguments',
            )
          : CodexCommandDecision(
              command: command,
              args: args,
              refusal: 'codex-command-agentkib',
              action: action,
              panel: panel,
            );

  switch (command) {
    case 'compact':
      return bare(action: const CodexCompactAction());
    case 'fork':
      return bare(action: const CodexForkAction());
    case 'stop':
      // 像终端里那样，结束仍在后台运行的命令。
      return bare(action: const CodexTerminalsCleanAction());
    case 'permissions':
    case 'status':
      return bare(panel: CodexCommandPanel.settings);
    case 'archive':
      return bare(panel: CodexCommandPanel.actions);
    case 'diff':
      return bare(panel: CodexCommandPanel.files);
    case 'plan':
      // 类似终端的 `/plan <prompt>`：先切换，提示再留在输入框里等待。
      return CodexCommandDecision(
        command: command,
        args: args,
        refusal: 'codex-command-agentkib',
        action: CodexSettingsAction(
          mode: 'plan',
          draft: args.isNotEmpty ? args : null,
        ),
      );
    case 'model':
      return args.isNotEmpty
          ? CodexCommandDecision(
              command: command,
              args: args,
              refusal: 'codex-command-agentkib',
              action: CodexSettingsAction(model: args),
            )
          : CodexCommandDecision(
              command: command,
              args: args,
              refusal: 'codex-command-agentkib',
              panel: CodexCommandPanel.settings,
            );
    case 'rename':
      return args.isNotEmpty
          ? CodexCommandDecision(
              command: command,
              args: args,
              refusal: 'codex-command-agentkib',
              action: CodexRenameAction(args),
            )
          : CodexCommandDecision(
              command: command,
              args: args,
              refusal: 'codex-command-agentkib',
              panel: CodexCommandPanel.actions,
            );
    case 'goal':
      return args.isNotEmpty
          ? CodexCommandDecision(
              command: command,
              args: args,
              refusal: 'codex-command-agentkib',
              action: CodexGoalSetAction(args),
            )
          : CodexCommandDecision(
              command: command,
              args: args,
              refusal: 'codex-command-agentkib',
              panel: CodexCommandPanel.goal,
            );
    case 'new':
    case 'clear':
      return CodexCommandDecision(
        command: command,
        args: args,
        refusal: 'codex-command-new',
      );
    case 'review':
      if (args.isNotEmpty && !_codexReviewBase.hasMatch(args)) {
        return CodexCommandDecision(
          command: command,
          args: args,
          refusal: 'codex-command-review',
        );
      }
      return CodexCommandDecision(
        command: command,
        args: args,
        refusal: 'codex-command-agentkib',
        action: CodexSendAction(
          CodexReviewPrompt(base: args.isNotEmpty ? args : null),
        ),
      );
    case 'init':
      return bare(action: const CodexSendAction(CodexInitPrompt()));
    default:
      return CodexCommandDecision(
        command: command,
        args: args,
        refusal: 'codex-command-terminal',
      );
  }
}

/// Codex `/` 菜单提供的命令：那些 AgentKib 会运行或为其打开控制的命令。
const List<String> codexMenuCommands = [
  'compact',
  'review',
  'plan',
  'model',
  'permissions',
  'status',
  'rename',
  'goal',
  'fork',
  'stop',
  'archive',
  'diff',
  'init',
];

// ==========================================================================
// DeepSeek Harness（对应 runtime-protocol/dsh-commands.ts）
// ==========================================================================
//
// DSH 自己用命令注册表执行 `/name`，从不交给模型：它的窗口把以已注册命令开头的一行当作
// 命令执行，其他内容作为消息发送。AgentKib 对运行中的 DSH 上报的命令也这样做（运行中同样
// 如此），所以客户端照常发送，命令和 DSH 的回答出现在会话历史里。`/export` 在 DSH 自己的
// 窗口里下载文件，不从 AgentKib 运行；`/goal`、`/permission` 以及其他 DSH 插件的命令需要
// 完全访问的设备。

/// 只作用于本会话的命令；能发送的设备都可以运行。
const Set<String> _dshSessionCommands = {'compact', 'plan', 'feedback'};
const Set<String> _dshWindowOnly = {'export'};

// DSH 自己的语法（`parseCommand`）只认小写的命令名。
final RegExp _dshCommandName = RegExp(r'^[a-z][a-z0-9_-]*$');

/// `/` 菜单提供的 DSH 命令：这台设备在此可以运行的那些，保留 DSH 的描述与参数提示。
List<ClaudeMenuCommand> dshMenuCommands(
  List<ClaudeCommandEntry> commands, {
  required bool fullAccess,
}) {
  final menu = <ClaudeMenuCommand>[];
  for (final entry in commands) {
    final name = entry._reportedName;
    if (name == null ||
        !_dshCommandName.hasMatch(name) ||
        _dshWindowOnly.contains(name) ||
        (!fullAccess && !_dshSessionCommands.contains(name))) {
      continue;
    }
    final description = entry.description;
    final argumentHint = entry.argumentHint;
    menu.add(
      ClaudeMenuCommand(
        name: name,
        description: (description != null && description.isNotEmpty)
            ? description
            : null,
        argumentHint: (argumentHint != null && argumentHint.isNotEmpty)
            ? argumentHint
            : null,
        aliases: const [],
      ),
    );
  }
  return menu;
}

// ==========================================================================
// 共享辅助（`/` 菜单的查询、匹配，以及被拒命令对应的 AgentKib 动作/面板）
// ==========================================================================

/// `/` 菜单里的一个选项。
class SlashCommandOption {
  const SlashCommandOption({
    required this.name,
    this.aliases = const [],
    this.description,
    this.argumentHint,
  });

  final String name;
  final List<String> aliases;
  final String? description;
  final String? argumentHint;
}

/// AgentKib 为某条被拒命令运行的动作。
sealed class AgentKibCommand {
  const AgentKibCommand();
}

/// 更改下一轮设置：[model] 与 [effort] 恰有其一。
final class AgentKibSettingsCommand extends AgentKibCommand {
  const AgentKibSettingsCommand({this.model, this.effort});
  final String? model;
  final String? effort;
}

final class AgentKibRenameCommand extends AgentKibCommand {
  const AgentKibRenameCommand(this.name);
  final String name;
}

final class AgentKibGoalSetCommand extends AgentKibCommand {
  const AgentKibGoalSetCommand(this.objective);
  final String objective;
}

/// AgentKib 自己的控制所在之处：`/model`、`/effort` 对应下一轮设置，`/goal` 对应持续目标，
/// `/rename` 对应会话动作，Codex 会话里的 `/diff` 对应文件与差异。
enum AgentKibPanel { settings, goal, actions, files }

const List<String> _agentKibEfforts = ['low', 'medium', 'high', 'xhigh', 'max'];

/// AgentKib 为 `/model <name>`、`/effort <level>`、`/rename <name>` 与 `/goal <objective>`
/// 准备的动作。无参数时它们改为打开 AgentKib 的控制（见 [agentKibPanel]）；其它情况只解释拒绝原因。
AgentKibCommand? agentKibCommand({
  required String command,
  required String args,
  required String? refusal,
}) {
  if (args.isEmpty) return null;
  if (refusal == 'claude-command-settings' && command == 'model') {
    return AgentKibSettingsCommand(model: args);
  }
  if (refusal == 'claude-command-settings' && command == 'effort') {
    final level = args.toLowerCase();
    return _agentKibEfforts.contains(level)
        ? AgentKibSettingsCommand(effort: level)
        : null;
  }
  if (refusal == 'claude-command-rename') return AgentKibRenameCommand(args);
  if (refusal == 'claude-command-goal') return AgentKibGoalSetCommand(args);
  return null;
}

/// 对 `/effort` 带了下一轮设置无法接受的强度（`auto`、`ultracode`、拼写错误等）的解释，
/// 否则为 null。上层展示它而非原始拒绝——那读起来像 AgentKib 完全没保留强度。
String? unsupportedEffortReason({
  required String command,
  required String args,
  required String? refusal,
}) {
  // `/effort` 只在带参数时被拒，所以这里强度不会为空。
  return (refusal == 'claude-command-settings' &&
          command == 'effort' &&
          !_agentKibEfforts.contains(args.toLowerCase()))
      ? 'claude-effort-unsupported'
      : null;
}

/// 一条无参数命令打开的控制；不打开任何控制时为 null。
AgentKibPanel? agentKibPanel({
  required String command,
  required String args,
}) {
  if (args.isNotEmpty) return null;
  if (command == 'model' || command == 'effort') return AgentKibPanel.settings;
  if (command == 'goal') return AgentKibPanel.goal;
  if (command == 'rename') return AgentKibPanel.actions;
  return null;
}

// 草稿只是 `/` 加一个名字时，到目前为止输入的名字，否则为 null。
final RegExp _slashQueryPattern = RegExp(r'^/([A-Za-z0-9_:.-]*)$');

final RegExp _planQueryPattern = RegExp(r'\s/([A-Za-z]+)$');
final RegExp _typedCommandPattern = RegExp(r'\s*/[A-Za-z]*$');

/// The start of `/plan` typed after a space, as Codex's composer takes it
/// anywhere in a draft, or null. At the start of a draft the whole menu
/// answers (see [slashCommandQuery]).
String? slashPlanQuery(String draft) {
  final typed = _planQueryPattern.firstMatch(draft)?.group(1)?.toLowerCase();
  return typed != null && 'plan'.startsWith(typed) ? typed : null;
}

/// The draft without the `/plan` being typed at its end, once plan mode is
/// on for it.
String withoutPlanCommand(String draft) =>
    draft.replaceFirst(_typedCommandPattern, '');

/// 草稿正好是 `/` 加一个名字时，返回已输入的名字（小写），否则为 null。
String? slashCommandQuery(String draft) {
  final match = _slashQueryPattern.firstMatch(draft);
  if (match == null) return null;
  return match.group(1)!.toLowerCase();
}

/// 先是以查询开头的名字，再是以查询开头的别名，最后是包含查询的名字。
List<SlashCommandOption> matchSlashCommands(
  List<SlashCommandOption> options,
  String query,
) {
  if (query.isEmpty) return List.of(options);
  bool starts(String value) => value.toLowerCase().startsWith(query);
  final byName = options.where((option) => starts(option.name)).toList();
  final byAlias = options
      .where((option) => !starts(option.name) && option.aliases.any(starts))
      .toList();
  final inside = options
      .where(
        (option) =>
            !starts(option.name) &&
            !option.aliases.any(starts) &&
            option.name.toLowerCase().contains(query),
      )
      .toList();
  return [...byName, ...byAlias, ...inside];
}
