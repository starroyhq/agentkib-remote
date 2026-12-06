import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/tokens.dart';

// 结构化与纯文本工具详情的内联渲染，镜像 TS packages/session-ui/src/tool-details.tsx。
// 工具的预览文本已由 host 截断并脱敏，这里一律按纯文本渲染，不做任何富文本解析。

final _nativeMcpPattern = RegExp(r'^mcp__(.+?)__(.+)$');

/// 工具用时的可读写法：`2h 7m`、`2 分 7 秒`、`2時間7分`。不足一秒按一秒计，
/// 有小时则略去秒，单位取自本地化。
String formatToolDuration(AppLocalizations s, int milliseconds) {
  final rounded = (milliseconds / 1000).round();
  final total = rounded < 1 ? 1 : rounded;
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  final parts = <String>[
    if (hours > 0) s.toolDurationHours(hours),
    if (minutes > 0) s.toolDurationMinutes(minutes),
    if (seconds > 0 && hours == 0) s.toolDurationSeconds(seconds),
  ];
  return parts.join(s.toolDurationSeparator);
}

/// 从结构化 `tool` 或原生 `mcp__server__tool` 名称中提取 MCP 信息。
({String server, String tool})? _mcpOf(ConversationItem item) {
  final mcp = item.tool?.mcp;
  if (mcp != null) return (server: mcp.server, tool: mcp.tool);
  final match = item.toolName == null
      ? null
      : _nativeMcpPattern.firstMatch(item.toolName!);
  if (match == null) return null;
  return (server: match.group(1)!, tool: match.group(2)!);
}

/// 统一把结构化或非结构化工具项映射为 `ConversationToolDetail`，让两者共享同一套
/// 内联展开与滚动上限逻辑。
ConversationToolDetail _effectiveTool(ConversationItem item) {
  final existing = item.tool;
  final mcp = _mcpOf(item);
  if (existing != null) {
    if (existing.mcp != null || mcp == null) return existing;
    return ConversationToolDetail.fromJson({
      ...existing.json,
      'mcp': {'server': mcp.server, 'tool': mcp.tool},
    });
  }
  return ConversationToolDetail.fromJson({
    'kind': 'other',
    if (mcp != null) 'mcp': {'server': mcp.server, 'tool': mcp.tool},
    'content': [
      if (item.content.trim().isNotEmpty)
        {
          'type': 'text',
          'text': item.content,
          'truncated': item.truncated,
        },
    ],
  });
}

/// 工具行前缀标签：mcp→MCP、agent→子代理、单条新建 diff 的 edit→新建，否则按
/// 种类取标签，未知种类回退到「工具」。
String toolDetailLabel(AppLocalizations s, ConversationToolDetail tool) {
  if (tool.mcp != null) return s.toolKindMcp;
  if (tool.agent != null) return s.toolKindAgent;
  final changes = _diffs(tool);
  if (tool.kind == 'edit' &&
      changes.length == 1 &&
      changes.single.change == 'add') {
    return s.toolKindAdd;
  }
  return switch (tool.kind) {
    'read' => s.toolKindRead,
    'edit' => s.toolKindEdit,
    'delete' => s.toolKindDelete,
    'move' => s.toolKindMove,
    'search' => s.toolKindSearch,
    'execute' => s.toolKindExecute,
    'think' => s.toolKindThink,
    'fetch' => s.toolKindFetch,
    'switch_mode' => s.toolKindSwitchMode,
    _ => s.toolKindOther,
  };
}

/// 返回多行文本中第一条非空行并裁剪首尾空白。
String? _firstNonEmptyLine(String? raw) {
  if (raw == null) return null;
  for (final line in raw.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  return null;
}

bool _isBareShellToolName(String text) {
  final lower = text.trim().toLowerCase();
  return lower == 'bash' || lower == 'shell' || lower == 'exec_command';
}

/// 工具行标题：mcp→工具名、agent→动作·名称、execute→真实命令首行、tool.title、多文件 diff→文件数、否则工具名。
String toolDetailTitle(
  AppLocalizations s,
  ConversationItem item,
  ConversationToolDetail tool,
) {
  final mcp = tool.mcp;
  if (mcp != null) return mcp.tool;
  final agent = tool.agent;
  if (agent != null) {
    final name = agent.name;
    return [
      _agentActionLabel(s, agent.action),
      if (name != null && name.isNotEmpty) name,
    ].join(' · ');
  }
  if (tool.kind == 'execute') {
    final titleLine = _firstNonEmptyLine(tool.title);
    final commandLine = _firstNonEmptyLine(_terminal(tool)?.command);
    if (titleLine != null &&
        (!_isBareShellToolName(titleLine) || commandLine == null)) {
      return titleLine;
    }
    if (commandLine != null) return commandLine;
  }
  final title = _firstNonEmptyLine(tool.title);
  if (title != null) return title;
  final changes = _diffs(tool);
  if (changes.length > 1) return s.toolFiles(changes.length);
  final name = item.toolName;
  return name != null && name.isNotEmpty ? name : s.toolKindOther;
}

String toolActivityTitle(AppLocalizations s, ConversationItem item) {
  final tool = _effectiveTool(item);
  if (item.tool == null && tool.mcp == null) {
    return _firstNonEmptyLine(item.content) ?? toolDetailTitle(s, item, tool);
  }
  return toolDetailTitle(s, item, tool);
}

String _agentActionLabel(AppLocalizations s, String action) => switch (action) {
  'spawn' => s.agentActionSpawn,
  'message' => s.agentActionMessage,
  'wait' => s.agentActionWait,
  'interrupt' => s.agentActionInterrupt,
  'complete' => s.agentActionComplete,
  _ => s.agentActionOther,
};

List<ConversationToolDiffContent> _diffs(ConversationToolDetail tool) => [
  for (final entry in tool.content)
    if (entry is ConversationToolDiffContent) entry,
];

ConversationToolTerminalContent? _terminal(ConversationToolDetail tool) {
  for (final entry in tool.content) {
    if (entry is ConversationToolTerminalContent) return entry;
  }
  return null;
}

({int added, int removed}) _counts(ConversationToolDetail tool) {
  var added = 0, removed = 0;
  for (final entry in _diffs(tool)) {
    added += entry.added;
    removed += entry.removed;
  }
  return (added: added, removed: removed);
}

/// 是否有可展开的正文：有文本/命令/输出/预览即可展开。
bool _hasBody(ConversationToolDetail tool) => tool.content.any((entry) {
  if (entry is ConversationToolTextContent) {
    return entry.text.trim().isNotEmpty;
  }
  if (entry is ConversationToolTerminalContent) {
    return (entry.output?.trim().isNotEmpty ?? false) ||
        (entry.command?.trim().isNotEmpty ?? false);
  }
  if (entry is ConversationToolDiffContent) {
    return entry.preview != null && entry.preview!.trim().isNotEmpty;
  }
  return false;
});

/// 退出码非零时取值，否则 null（行摘要已显示过的退出码不再在正文重复）。
int? _nonZeroExitCode(ConversationToolDetail tool) {
  final code = _terminal(tool)?.exitCode;
  return code != null && code != 0 ? code : null;
}

/// 统一 diff 文本按行着色：`@@` 弱化、`+` 绿、`-` 红、上下文常规。
class DiffPreview extends StatelessWidget {
  const DiffPreview({super.key, required this.text, this.scroll = true});

  final String text;

  /// 为 true 时自身限制高度并垂直滚动（用于轮次文件汇总）；在内联工具正文里为
  /// false，把垂直滚动统一交给外层 200pt 限高容器，保留横向滚动。
  final bool scroll;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final lines = text.split('\n');
    final horizontal = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      // 与最长行等宽，滚动时着色底仍铺满整行。
      child: IntrinsicWidth(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [for (final line in lines) _line(colors, line)],
          ),
        ),
      ),
    );
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface2,
        border: Border.all(color: colors.separator),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: scroll ? SingleChildScrollView(child: horizontal) : horizontal,
    );
    return scroll
        ? ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 200),
            child: box,
          )
        : box;
  }

  Widget _line(AppColors colors, String line) {
    final (Color? background, Color foreground) = line.startsWith('@@')
        ? (null, colors.textTertiary)
        : line.startsWith('+')
        ? (colors.completed.soft, colors.completed.text)
        : line.startsWith('-')
        ? (colors.failed.soft, colors.failed.text)
        : (null, colors.textPrimary);
    return Container(
      color: background,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
      child: Text(
        line.isEmpty ? ' ' : line,
        maxLines: 1,
        softWrap: false,
        style: appMono.copyWith(fontSize: 11, height: 1.45, color: foreground),
      ),
    );
  }
}

/// 增删行数：`+a -r`，供摘要行与文件汇总复用。
class _Counts extends StatelessWidget {
  const _Counts({required this.added, required this.removed});

  final int added, removed;

  @override
  Widget build(BuildContext context) {
    if (added == 0 && removed == 0) return const SizedBox.shrink();
    final s = context.strings, colors = AppColors.of(context);
    return Semantics(
      label: [s.addedLines(added), s.removedLines(removed)].join(' '),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '+$added',
            style: appMono.copyWith(fontSize: 12, color: colors.completed.text),
          ),
          const SizedBox(width: 4),
          Text(
            '-$removed',
            style: appMono.copyWith(fontSize: 12, color: colors.failed.text),
          ),
        ],
      ),
    );
  }
}

Widget _note(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.only(bottom: 4),
  child: Text(
    text,
    style: AppText.meta.copyWith(color: AppColors.of(context).textSecondary),
  ),
);

Widget _pre(BuildContext context, String text) {
  final colors = AppColors.of(context);
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: colors.surface2,
      border: Border.all(color: colors.separator),
      borderRadius: BorderRadius.circular(AppRadius.sm),
    ),
    child: SelectableText(
      text,
      style: appMono.copyWith(
        fontSize: 11,
        height: 1.45,
        color: colors.textPrimary,
      ),
    ),
  );
}

/// 工具详情的正文，供行内联展开与失败日志页共用。内联展开时限高约 10 行（200pt）
/// 并在框内滚动，与桌面 `max-h-[12.5rem]` 对齐。
class ToolDetailBody extends StatelessWidget {
  const ToolDetailBody({
    super.key,
    required this.tool,
    this.showExitCode = true,
    this.scrollable = true,
    this.maxHeight = inlineMaxHeight,
  });

  /// 对齐桌面 `12.5rem`（约 10 行等宽正文）。
  static const double inlineMaxHeight = 200;

  final ConversationToolDetail tool;
  final bool showExitCode;
  final bool scrollable;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final blocks = <Widget>[];
    for (final entry in tool.content) {
      if (entry is ConversationToolTerminalContent) {
        final command = entry.command;
        final output = entry.output;
        final hasCommand = command != null && command.isNotEmpty;
        final hasOutput = output != null && output.isNotEmpty;
        if (!hasCommand && !hasOutput) continue;
        final code = entry.exitCode;
        blocks.add(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (entry.truncated) _note(context, s.previewTruncated),
              _pre(
                context,
                hasCommand && hasOutput
                    ? '\$ $command\n$output'
                    : hasCommand
                    ? '\$ $command'
                    : output!,
              ),
              if (showExitCode && code != null && code != 0)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: _note(context, s.exitCode(code)),
                ),
            ],
          ),
        );
      } else if (entry is ConversationToolDiffContent) {
        final movePath = entry.movePath;
        final preview = entry.preview;
        blocks.add(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      movePath != null && movePath.isNotEmpty
                          ? '${entry.path} → $movePath'
                          : entry.path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: appMono.copyWith(
                        fontSize: 11,
                        color: AppColors.of(context).textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _Counts(added: entry.added, removed: entry.removed),
                ],
              ),
              if (entry.truncated)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: _note(context, s.previewTruncated),
                ),
              if (preview != null && preview.isNotEmpty) ...[
                const SizedBox(height: 4),
                DiffPreview(text: preview, scroll: !scrollable),
              ],
            ],
          ),
        );
      } else if (entry is ConversationToolTextContent &&
          entry.text.trim().isNotEmpty) {
        blocks.add(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (entry.label != null)
                _note(
                  context,
                  entry.label == 'input' ? s.toolInput : s.toolOutput,
                ),
              if (entry.truncated) _note(context, s.previewTruncated),
              _pre(context, entry.text),
            ],
          ),
        );
      }
    }
    if (blocks.isEmpty) return const SizedBox.shrink();
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tool.truncated) _note(context, s.detailTrimmed),
        for (var i = 0; i < blocks.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          blocks[i],
        ],
      ],
    );
    if (!scrollable) return content;
    return ConstrainedBox(
      key: const ValueKey('tool-detail-scroll'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(child: content),
    );
  }
}

/// 工具行（支持结构化与旧纯文本项）：标签或图标 + 标题 + 增删计数 + 状态 + 退出码 + 时长，
/// 有正文时带右箭头，点击内联展开、右箭头变下箭头，展开区限高约 10 行框内滚动。
/// 失败行默认展开，像失败的进程一样把问题摊开。
class ToolDetailRow extends StatefulWidget {
  const ToolDetailRow({super.key, required this.item});

  final ConversationItem item;

  @override
  State<ToolDetailRow> createState() => _ToolDetailRowState();
}

class _ToolDetailRowState extends State<ToolDetailRow> {
  late bool _open = _failed && _expandable;

  ConversationToolDetail get _tool => _effectiveTool(widget.item);
  bool get _failed => isFailed(widget.item.toolStatus);
  bool get _expandable => _hasBody(_tool);

  bool get _clippedWithoutPreview =>
      !_expandable &&
      (_tool.truncated ||
          widget.item.truncated ||
          _tool.content.any((entry) => entry.truncated));

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final item = widget.item;
    final tool = _tool;
    final changed = _counts(tool);
    final exitCode = _nonZeroExitCode(tool);
    final status = (item.toolStatus ?? '').toLowerCase();
    final showStatus =
        status.isNotEmpty && (item.tool == null || status != 'completed');
    final duration = item.durationMs != null && item.durationMs! >= 1000
        ? formatToolDuration(s, item.durationMs!)
        : null;
    final isExecute = tool.kind == 'execute';
    final showLabel = !isExecute && (item.tool != null || tool.mcp != null);
    final monospace =
        isExecute ||
        (tool.mcp == null &&
            tool.agent == null &&
            (tool.title?.isNotEmpty ?? false));
    final summary = Row(
      children: [
        if (isExecute)
          Icon(
            Icons.terminal,
            size: AppIconSize.tiny,
            color: _failed ? colors.failed.text : colors.textSecondary,
            semanticLabel: s.toolKindExecute,
          )
        else if (showLabel)
          Text(
            toolDetailLabel(s, tool),
            style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
          )
        else
          Icon(
            Icons.build_outlined,
            size: AppIconSize.tiny,
            color: colors.textTertiary,
          ),
        SizedBox(width: isExecute ? 6 : 8),
        Expanded(
          child: Text(
            toolDetailTitle(s, item, tool),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: monospace
                ? appMono.copyWith(
                    fontSize: isExecute ? 12 : 11,
                    color: _failed ? colors.failed.text : colors.textPrimary,
                  )
                : AppText.rowSubtitle.copyWith(color: colors.textPrimary),
          ),
        ),
        if (changed.added != 0 || changed.removed != 0) ...[
          const SizedBox(width: 8),
          _Counts(added: changed.added, removed: changed.removed),
        ],
        if (showStatus) ...[
          const SizedBox(width: 8),
          Text(
            s.toolStatusLabel(item.toolStatus!),
            style: AppText.meta.copyWith(
              color: _failed ? colors.failed.text : colors.textSecondary,
            ),
          ),
        ],
        if (exitCode != null) ...[
          const SizedBox(width: 8),
          Text(
            s.exitCode(exitCode),
            style: AppText.meta.copyWith(color: colors.failed.text),
          ),
        ],
        if (duration != null) ...[
          const SizedBox(width: 8),
          Text(
            duration,
            style: appMono.copyWith(fontSize: 12, color: colors.textSecondary),
          ),
        ],
        if (_expandable) ...[
          const SizedBox(width: 4),
          Icon(
            _open ? Icons.keyboard_arrow_down : Icons.chevron_right,
            size: AppIconSize.tiny,
            color: colors.textTertiary,
          ),
        ] else if (_clippedWithoutPreview) ...[
          const SizedBox(width: 8),
          Text(
            s.detailTrimmed,
            style: AppText.meta.copyWith(color: colors.textSecondary),
          ),
        ],
      ],
    );
    const rowPadding = EdgeInsets.symmetric(horizontal: 8, vertical: 8);
    final header = _expandable
        ? Semantics(
            button: true,
            expanded: _open,
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              onTap: () => setState(() => _open = !_open),
              child: Padding(padding: rowPadding, child: summary),
            ),
          )
        : Padding(padding: rowPadding, child: summary);
    final server = tool.mcp?.server;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (server != null && server.isNotEmpty)
          Tooltip(message: server, child: header)
        else
          header,
        if (_expandable && _open)
          Container(
            margin: const EdgeInsets.only(left: 8, top: 4, bottom: 4),
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: colors.separator)),
            ),
            child: ToolDetailBody(tool: tool, showExitCode: exitCode == null),
          ),
      ],
    );
  }
}

/// 一轮内编辑过的文件汇总，渲染在该轮末尾：标题是文件数与总增删，逐个文件列出，
/// 有预览者可展开着色 diff。
class TurnFileChanges extends StatefulWidget {
  const TurnFileChanges({super.key, required this.items});

  final List<ConversationItem> items;

  @override
  State<TurnFileChanges> createState() => _TurnFileChangesState();
}

class _TurnFileChangesState extends State<TurnFileChanges> {
  final _open = <String, bool>{};

  @override
  Widget build(BuildContext context) {
    final files = turnFileChanges(widget.items);
    if (files.isEmpty) return const SizedBox.shrink();
    final s = context.strings, colors = AppColors.of(context);
    var added = 0, removed = 0;
    for (final file in files) {
      added += file.added;
      removed += file.removed;
    }
    return Container(
      key: const ValueKey('turn-file-changes'),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.separator),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    s.toolFiles(files.length),
                    style: AppText.rowTitle.copyWith(color: colors.textPrimary),
                  ),
                ),
                const SizedBox(width: 8),
                _Counts(added: added, removed: removed),
              ],
            ),
          ),
          for (final file in files) ...[
            Divider(height: 1, color: colors.separator),
            _fileRow(context, file),
          ],
        ],
      ),
    );
  }

  Widget _fileRow(BuildContext context, TurnFileChange file) {
    final s = context.strings, colors = AppColors.of(context);
    final expandable = file.previews.isNotEmpty;
    final open = _open[file.path] ?? false;
    final content = Row(
      children: [
        Expanded(
          child: Text(
            file.path,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: appMono.copyWith(fontSize: 11, color: colors.textPrimary),
          ),
        ),
        const SizedBox(width: 8),
        _Counts(added: file.added, removed: file.removed),
        if (expandable) ...[
          const SizedBox(width: 4),
          Icon(
            open ? Icons.keyboard_arrow_down : Icons.chevron_right,
            size: AppIconSize.tiny,
            color: colors.textTertiary,
          ),
        ],
      ],
    );
    const padding = EdgeInsets.symmetric(horizontal: 14, vertical: 10);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (expandable)
          Semantics(
            button: true,
            expanded: open,
            child: InkWell(
              onTap: () => setState(() => _open[file.path] = !open),
              child: Padding(padding: padding, child: content),
            ),
          )
        else
          Padding(padding: padding, child: content),
        if (expandable && open)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (file.truncated) _note(context, s.previewTruncated),
                DiffPreview(text: file.previews.join('\n')),
              ],
            ),
          ),
      ],
    );
  }
}

/// Copy the same projected content the user can inspect in the tool details.
String structuredToolCopy(ConversationToolDetail? tool) => [
  for (final content in tool?.content ?? const <ConversationToolContent>[])
    switch (content) {
      ConversationToolTextContent(:final text) => text,
      ConversationToolTerminalContent(:final command, :final output) => [
        ?command,
        ?output,
      ].join('\n'),
      ConversationToolDiffContent(:final path, :final preview) => [
        path,
        ?preview,
      ].join('\n'),
      _ => '',
    },
].where((text) => text.trim().isNotEmpty).join('\n\n');
