import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/tokens.dart';

/// `/` 命令菜单的本地化外壳：把 agentkib_client 的纯逻辑（菜单过滤、匹配、
/// 判定）接到读者语言的文案与 LiquidGlass 界面上。纯逻辑都在协议包里，这里只负责
/// 文案与展示（对应只读参考 session-ui/slash-commands.tsx + codex-prompts.ts 的 React 部分）。

// AgentKib 自己代办的命令的参数提示；无参数时它们改为打开对应控制，所以参数可选。
const Map<String, String> _handledHints = {
  'model': '[model]',
  'effort': '[low|medium|high|xhigh|max]',
  'rename': '[name]',
  'goal': '[objective]',
};

String? _handledDescription(AppLocalizations s, String name) => switch (name) {
  'model' => s.slashModel,
  'effort' => s.slashEffort,
  'rename' => s.slashRename,
  'goal' => s.slashGoal,
  _ => null,
};

// 每条 Codex 菜单命令在 AgentKib 里的描述与参数提示；描述取自本地化，提示为字面量。
const Map<String, String> _codexHints = {
  'review': '[branch]',
  'plan': '[message]',
  'model': '[model]',
  'rename': '[name]',
  'goal': '[objective]',
};

String? _codexDescription(AppLocalizations s, String name) => switch (name) {
  'compact' => s.slashCodexCompact,
  'review' => s.slashCodexReview,
  'plan' => s.slashCodexPlan,
  'model' => s.slashModel,
  'permissions' => s.slashCodexPermissions,
  'status' => s.slashCodexStatus,
  'rename' => s.slashRename,
  'goal' => s.slashGoal,
  'fork' => s.slashCodexFork,
  'stop' => s.slashCodexStop,
  'archive' => s.slashCodexArchive,
  'diff' => s.slashCodexDiff,
  'init' => s.slashCodexInit,
  _ => null,
};

/// 当前会话 `/` 菜单的选项。Claude Code 从 CLI 上报的目录出发
/// （[claudeMenuCommands] 已按远程设备过滤），只覆盖 model/effort/rename/goal 的描述与
/// 参数提示；Codex 则把固定的 [codexMenuCommands] 全部用 AgentKib 的说法描述。
/// DeepSeek Harness 的命令由 DSH 自己执行，保留 DSH 的描述（[dshMenuCommands] 按
/// [fullAccess] 过滤）。
List<SlashCommandOption> slashCommandOptions(
  AppLocalizations s, {
  required String agent,
  required List<ClaudeCommandEntry>? commands,
  bool fullAccess = false,
}) {
  if (agent == 'deepseek-harness') {
    return [
      for (final command in dshMenuCommands(
        commands ?? const [],
        fullAccess: fullAccess,
      ))
        SlashCommandOption(
          name: command.name,
          description: command.description,
          argumentHint: command.argumentHint,
        ),
    ];
  }
  if (agent == 'codex') {
    final options = <SlashCommandOption>[];
    for (final name in codexMenuCommands) {
      final description = _codexDescription(s, name);
      if (description == null) continue;
      options.add(
        SlashCommandOption(
          name: name,
          description: description,
          argumentHint: _codexHints[name],
        ),
      );
    }
    return options;
  }
  if (agent != 'claude-code' || commands == null) {
    return const <SlashCommandOption>[];
  }
  final options = <SlashCommandOption>[];
  for (final command in claudeMenuCommands(commands, false)) {
    final name = command.name.toLowerCase();
    final handled = _handledHints.containsKey(name);
    options.add(
      SlashCommandOption(
        name: command.name,
        aliases: command.aliases,
        description: handled
            ? _handledDescription(s, name)
            : command.description,
        argumentHint: handled ? _handledHints[name] : command.argumentHint,
      ),
    );
  }
  return options;
}

/// `/review` 与 `/init` 发出的消息，按读者语言措辞；文案是 AgentKib 自己的，
/// 作为普通一轮发送（对应 session-ui/codex-prompts.ts）。
String codexCommandPrompt(AppLocalizations s, CodexCommandPrompt request) =>
    switch (request) {
      CodexReviewPrompt(:final base) =>
        base == null ? s.reviewUncommitted : s.reviewBase(base),
      CodexInitPrompt() => s.init,
    };

/// 被拒命令的拒绝码对应的说明；未知码原样返回。
String commandRefusalText(AppLocalizations s, String reason) =>
    switch (reason) {
      'claude-command-clear' => s.cmdClaudeClear,
      'claude-command-background' => s.cmdClaudeBackground,
      'claude-command-goal' => s.cmdClaudeGoal,
      'claude-command-rename' => s.cmdClaudeRename,
      'claude-command-settings' => s.cmdClaudeSettings,
      'claude-command-owner-only' => s.cmdClaudeOwnerOnly,
      'claude-effort-unsupported' => s.cmdClaudeEffortUnsupported,
      'codex-command-agentkib' => s.cmdCodexAgentkib,
      'codex-command-arguments' => s.cmdCodexArguments,
      'codex-command-new' => s.cmdCodexNew,
      'codex-command-review' => s.cmdCodexReview,
      'codex-command-terminal' => s.cmdCodexTerminal,
      _ => reason,
    };

/// 某个被拒命令对应动作的能力特性键；会话能力用它判断该动作此刻是否可用，
/// 键名与 AgentKibClient.sessionAction 的动作名一致（对应 TS 的 features[action]）。
String? commandFeatureKey(Object? action) => switch (action) {
  AgentKibSettingsCommand() || CodexSettingsAction() => 'settings',
  AgentKibRenameCommand() || CodexRenameAction() => 'rename',
  AgentKibGoalSetCommand() || CodexGoalSetAction() => 'goal-set',
  CodexCompactAction() => 'compact',
  CodexForkAction() => 'fork',
  CodexTerminalsCleanAction() => 'terminals-clean',
  CodexSendAction() => 'send',
  _ => null,
};

/// 输入框正上方浮出的 `/` 命令菜单。调用方只在草稿形如 `/` 加名字时渲染它；
/// 这里把 [matchSlashCommands] 的结果铺成可点的行（等宽 `/name`、灰色参数提示、
/// 描述行，风格同 popover_menu 的行）；目录未知且无匹配时显示空态提示。
class SlashCommandMenu extends StatelessWidget {
  const SlashCommandMenu({
    super.key,
    required this.options,
    required this.draft,
    required this.catalogKnown,
    required this.onChoose,
    this.label,
    this.planOption,
    this.onPlan,
  });

  final List<SlashCommandOption> options;

  /// 当前草稿，形如 `/` 加名字。
  final String draft;

  /// 会话是否已上报命令目录；未上报时用空态提示说明为何为空。
  final bool catalogKnown;

  /// 选中某项后，收到带该命令并补一个空格的草稿。
  final ValueChanged<String> onChoose;

  /// 列表的可访问名称，默认是 Claude Code 的命令。
  final String? label;

  /// Plan mode's entry where the agent's own list has none, as Codex's
  /// composer offers it; it also answers `/plan` typed after a space.
  final SlashCommandOption? planOption;

  /// Turns plan mode on in place of inserting `/plan`; null where the
  /// conversation cannot switch it.
  final VoidCallback? onPlan;

  @override
  Widget build(BuildContext context) {
    final full = slashCommandQuery(draft);
    final plan = onPlan == null ? null : planOption;
    final planQuery = plan != null && full == null
        ? slashPlanQuery(draft)
        : null;
    final query = full ?? planQuery;
    if (query == null) return const SizedBox.shrink();
    final matches = matchSlashCommands(
      full == null
          ? [?plan]
          : plan != null && !options.any((option) => option.name == 'plan')
          ? [plan, ...options]
          : options,
      query,
    );
    // 目录已知却无匹配时什么都不显示；目录未知时用空态提示填补。
    if (matches.isEmpty && catalogKnown) return const SizedBox.shrink();
    final s = context.strings, colors = AppColors.of(context);
    return LiquidGlassSurface(
      radius: AppRadius.xl,
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Semantics(
        container: true,
        label: label,
        child: matches.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Text(
                  s.slashMenuEmpty,
                  key: const ValueKey('slash-command-empty'),
                  style: AppText.meta.copyWith(color: colors.textTertiary),
                ),
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: Material(
                  type: MaterialType.transparency,
                  child: ListView(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    children: [
                      for (final option in matches)
                        _SlashCommandRow(
                          option,
                          option.name == 'plan' && onPlan != null
                              ? (_) => onPlan!()
                              : onChoose,
                        ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}

class _SlashCommandRow extends StatelessWidget {
  const _SlashCommandRow(this.option, this.onChoose);
  final SlashCommandOption option;
  final ValueChanged<String> onChoose;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    void choose() => onChoose('/${option.name} ');
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: '/${option.name}',
      hint: option.description,
      onTap: choose,
      child: InkWell(
        key: ValueKey('slash-${option.name}'),
        onTap: choose,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Flexible(
                      child: Text(
                        '/${option.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: appMono.copyWith(
                          fontSize: 14,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                    if (option.argumentHint != null) ...[
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          option.argumentHint!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: appMono.copyWith(
                            fontSize: 12,
                            color: colors.textTertiary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (option.description != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    option.description!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.rowSubtitle.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
