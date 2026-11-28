import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../conversations/tool_details.dart';
import '../core/strings.dart';
import 'app_theme.dart';
import 'tokens.dart';

/// What a tool call did, for the folded summary.
enum ToolKind { command, fileChange, other }

/// Commands run in a shell and edits to files, by the tool's name; reading
/// and searching tools count as other tools.
ToolKind toolKind(ConversationItem item) {
  final name = (item.toolName ?? item.kind).toLowerCase();
  const files = ['apply_patch', 'patch', 'edit', 'write', 'filechange'];
  const commands = ['exec', 'shell', 'bash', 'command'];
  if (files.any(name.contains)) return ToolKind.fileChange;
  if (commands.any(name.contains)) return ToolKind.command;
  return ToolKind.other;
}

/// Whether [item] is a tool call rather than a message or question record.
bool isToolItem(ConversationItem item) =>
    item.questionnaire == null &&
    (item.toolName != null || item.kind.contains('tool'));

/// Whether [item] is an explicit intermediate process note (`message_phase ==
/// 'commentary'`) that can fold alongside tools in the same turn.
bool isCommentaryItem(ConversationItem item) =>
    item.kind == 'agent-message' &&
    item.messagePhase == 'commentary' &&
    item.questionnaire == null;

/// Whether [item] is an explicit final reply (`message_phase == 'final_answer'`).
bool isFinalAnswerItem(ConversationItem item) =>
    item.kind == 'agent-message' &&
    item.messagePhase == 'final_answer' &&
    item.questionnaire == null;

/// Whether [item] belongs in a folded turn process disclosure.
bool isProcessItem(ConversationItem item) =>
    isToolItem(item) || isCommentaryItem(item);

bool _isStandaloneTurnItem(ConversationItem item) =>
    item.kind == 'user-message' ||
    item.isCompactionBoundary ||
    item.questionnaire != null ||
    item.workerReports != null;

/// One rendered row within a turn: either a standalone message/tool card or a
/// collapsible process group combining tools and tagged `commentary` notes.
class TranscriptTurnRow {
  const TranscriptTurnRow.event(this.items) : isProcess = false;
  const TranscriptTurnRow.process(this.items) : isProcess = true;

  final List<ConversationItem> items;
  final bool isProcess;

  /// Stable anchor item (prefers the first tool so prepending older commentary
  /// or earlier rows does not reset expansion state).
  ConversationItem get anchor =>
      items.firstWhere(isToolItem, orElse: () => items.first);
}

/// Groups items inside one turn into ordered display rows:
/// - Standalone items (`user-message`, questionnaire, compaction boundary,
///   worker reports) stay inline in place.
/// - When an assistant run carries an explicit `final_answer`, all tagged
///   process items (tools and `commentary`) in that run fold into one process
///   group placed before the final reply (even if late tools were recorded
///   after it).
/// - Otherwise (in-progress turns or legacy untagged transcripts), contiguous
///   runs of tools and tagged `commentary` fold together while keeping single
///   standalone tools and untagged assistant messages in place.
List<TranscriptTurnRow> groupTurnRows(List<ConversationItem> turn) {
  final rows = <TranscriptTurnRow>[];
  var index = 0;
  while (index < turn.length) {
    final first = turn[index];
    if (_isStandaloneTurnItem(first)) {
      rows.add(TranscriptTurnRow.event([first]));
      index++;
      continue;
    }
    final start = index;
    while (index < turn.length && !_isStandaloneTurnItem(turn[index])) {
      index++;
    }
    final run = turn.sublist(start, index);
    final finalAnswers = [
      for (final item in run)
        if (isFinalAnswerItem(item)) item,
    ];
    final canFoldBeforeFinal =
        finalAnswers.isNotEmpty &&
        run.every((item) => isFinalAnswerItem(item) || isProcessItem(item));
    if (canFoldBeforeFinal) {
      final process = [
        for (final item in run)
          if (!isFinalAnswerItem(item)) item,
      ];
      if (process.isNotEmpty) {
        final singleToolOnly =
            process.length == 1 && isToolItem(process.single);
        rows.add(
          singleToolOnly
              ? TranscriptTurnRow.event(process)
              : TranscriptTurnRow.process(process),
        );
      }
      for (final reply in finalAnswers) {
        rows.add(TranscriptTurnRow.event([reply]));
      }
      continue;
    }
    var process = <ConversationItem>[];
    void flushProcess() {
      if (process.isEmpty) return;
      final group = process;
      process = <ConversationItem>[];
      if (group.length == 1) {
        rows.add(TranscriptTurnRow.event(group));
      } else {
        rows.add(TranscriptTurnRow.process(group));
      }
    }

    for (final item in run) {
      if (isProcessItem(item)) {
        process.add(item);
      } else {
        flushProcess();
        rows.add(TranscriptTurnRow.event([item]));
      }
    }
    flushProcess();
  }
  return rows;
}

/// The line a tool call is known by: the file it changes when the content
/// names one, otherwise its first line, otherwise the tool's name.
String toolLine(ConversationItem item) {
  final content = item.content;
  if (toolKind(item) == ToolKind.fileChange) {
    final path =
        RegExp(
          r'^\*\*\* (?:Update|Add|Delete) File: (.+)$',
          multiLine: true,
        ).firstMatch(content)?.group(1) ??
        RegExp(r'"file_path"\s*:\s*"([^"]+)"').firstMatch(content)?.group(1);
    if (path != null && path.trim().isNotEmpty) return path.trim();
  }
  final first = String.fromCharCodes(
    content.runes.take(240),
  ).trim().split('\n').first.trim();
  if (first.isEmpty) return item.toolName ?? item.kind;
  return item.toolName == null || toolKind(item) == ToolKind.command
      ? first
      : '${item.toolName} · $first';
}

/// "1.2s", or minutes and seconds past a minute.
String toolDuration(AppLocalizations s, int milliseconds) {
  if (milliseconds < 60000) {
    return '${(milliseconds / 1000).toStringAsFixed(1)}s';
  }
  final seconds = milliseconds ~/ 1000;
  return s.durationMinutes(seconds ~/ 60, seconds % 60);
}

/// A run of consecutive tool calls folded into one row, such as "Ran 3
/// commands · Changed 2 files". Expanded, every call is a row with its
/// command or file, status and duration; a row opens its details.
class ToolActivityGroup extends StatelessWidget {
  const ToolActivityGroup({
    super.key,
    required this.items,
    required this.expanded,
    required this.onExpandedChanged,
    required this.onOpen,
  });
  final List<ConversationItem> items;
  final bool expanded;
  final ValueChanged<bool> onExpandedChanged;
  final ValueChanged<ConversationItem> onOpen;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final toolItems = [
      for (final item in items)
        if (isToolItem(item)) item,
    ];
    final commands = toolItems
        .where((v) => toolKind(v) == ToolKind.command)
        .length;
    final files = toolItems
        .where((v) => toolKind(v) == ToolKind.fileChange)
        .length;
    final others = toolItems.length - commands - files;
    final worked = turnDurationOf(items);
    final parts = [
      if (commands > 0) s.toolCommands(commands),
      if (files > 0) s.toolFiles(files),
      if (others > 0) s.toolOthers(others),
      if (worked != null) s.worked(formatToolDuration(s, worked)),
    ];
    final summary = parts.isEmpty ? s.turnProcess : parts.join(' · ');
    final running = toolItems.any((v) => _running(v.toolStatus));
    final failed = toolItems.where((v) => isFailed(v.toolStatus)).length;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: colors.separator),
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                button: true,
                expanded: expanded,
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  onTap: () => onExpandedChanged(!expanded),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
                        children: [
                          running
                              ? LiquidGlassActivityIndicator(
                                  size: AppIconSize.small,
                                  color: colors.textSecondary,
                                )
                              : Icon(
                                  Icons.terminal,
                                  size: AppIconSize.small,
                                  color: failed > 0
                                      ? colors.failed.text
                                      : colors.textSecondary,
                                ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text.rich(
                              TextSpan(
                                style: AppText.rowSubtitle.copyWith(
                                  fontSize: 15,
                                  color: colors.textSecondary,
                                ),
                                children: [
                                  TextSpan(text: summary),
                                  if (failed > 0) ...[
                                    const TextSpan(text: ' · '),
                                    TextSpan(
                                      text: s.toolFailedCount(failed),
                                      style: TextStyle(
                                        color: colors.failed.text,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                          Icon(
                            expanded
                                ? Icons.keyboard_arrow_down
                                : Icons.chevron_right,
                            size: AppIconSize.small,
                            color: colors.textTertiary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (expanded) ...[
                Divider(height: 1, color: colors.separator),
                for (final item in items)
                  if (isToolItem(item))
                    ToolActivityRow(item: item, onOpen: () => onOpen(item))
                  else if (item.content.trim().isNotEmpty)
                    _CommentaryProcessRow(item: item),
                const SizedBox(height: 4),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

bool _running(String? status) =>
    {'running', 'in_progress', 'inProgress', 'pending'}.contains(status);

/// One tool call inside a folded tool group: delegates to [ToolDetailRow] so
/// both structured and plain-text tool items expand inline in place.
class ToolActivityRow extends StatelessWidget {
  const ToolActivityRow({super.key, required this.item, this.onOpen});
  final ConversationItem item;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6),
    child: ToolDetailRow(item: item),
  );
}

class _CommentaryProcessRow extends StatelessWidget {
  const _CommentaryProcessRow({required this.item});
  final ConversationItem item;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
      child: SelectableText(
        item.content.trim(),
        style: AppText.rowSubtitle.copyWith(
          fontSize: 14,
          height: 1.45,
          color: colors.textSecondary,
        ),
      ),
    );
  }
}
