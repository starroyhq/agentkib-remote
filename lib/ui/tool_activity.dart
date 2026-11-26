import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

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
    final commands = items.where((v) => toolKind(v) == ToolKind.command).length;
    final files = items.where((v) => toolKind(v) == ToolKind.fileChange).length;
    final others = items.length - commands - files;
    final worked = turnDurationOf(items);
    final summary = [
      if (commands > 0) s.toolCommands(commands),
      if (files > 0) s.toolFiles(files),
      if (others > 0) s.toolOthers(others),
      if (worked != null) s.worked(formatToolDuration(s, worked)),
    ].join(' · ');
    final running = items.any((v) => _running(v.toolStatus));
    final failed = items.where((v) => isFailed(v.toolStatus)).length;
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
                              ? const SizedBox.square(
                                  dimension: AppIconSize.small,
                                  child: Padding(
                                    padding: EdgeInsets.all(2),
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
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
                  ToolActivityRow(item: item, onOpen: () => onOpen(item)),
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
