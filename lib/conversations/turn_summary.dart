import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';

import '../core/strings.dart';
import '../files/diff.dart';
import '../ui/tool_activity.dart';

/// What the conversation's latest turn did, worked out from the
/// conversation itself. A value the computer did not report stays null
/// instead of being estimated.
///
/// The turn is the run of items that share the last item's turn ID. Items
/// without turn IDs, as in Claude Code histories, fall back to everything
/// after the last message from the person.
class TurnFacts {
  const TurnFacts({
    required this.items,
    required this.fileChanges,
    this.turnId,
    this.duration,
    this.endedAt,
    this.distinctFiles,
    this.additions,
    this.deletions,
    this.failure,
    this.outcome,
    this.report,
  });

  /// The turn's messages and tool calls, oldest first.
  final List<ConversationItem> items;
  final String? turnId;

  /// From the first to the last timestamp of the items carrying the turn's
  /// ID. Null without a turn ID, with fewer than two timestamps, or when all
  /// timestamps are the same: a history read again can stamp every item
  /// with the time of the read.
  final Duration? duration;

  /// The turn's last reported timestamp.
  final DateTime? endedAt;

  /// File-changing tool calls in the turn. A call can change several files
  /// and a file can change more than once, so this counts calls, as the
  /// folded tool row does.
  final int fileChanges;

  /// Number of distinct changed paths when each edit identifies its files.
  final int? distinctFiles;

  /// An explicit outcome and optional R30 summary from this turn's metadata.
  final String? outcome;
  final TurnSummaryReport? report;

  /// Added and removed lines, when each observed edit reports line counts.
  final int? additions, deletions;

  /// The turn's last tool call, when it failed.
  final ToolFailure? failure;
}

/// A failed tool call and what its reported content says about it. The
/// content is whatever the computer passed on: often nothing, sometimes
/// the tool's output. It is never read as the command itself.
class ToolFailure {
  ToolFailure(this.item) {
    final terminal = _terminal(item);
    command = terminal?.command;
    kind = terminal != null ? ToolKind.command : toolKind(item);
    final text = terminal == null ? item.content : terminal.output ?? '';
    final lines = const LineSplitter()
        .convert(text)
        .map((line) => line.trimRight())
        .where((line) => line.trim().isNotEmpty)
        .toList();
    output = lines.length <= 3 ? lines : lines.sublist(lines.length - 3);
    final codes = _exitCode.allMatches(text);
    exitCode = terminal?.hasExitCode == true
        ? terminal!.exitCode
        : codes.isEmpty
        ? null
        : int.tryParse(codes.last.group(1)!);
  }

  final ConversationItem item;
  late final String? command;

  /// Up to the last three non-empty lines of the reported content.
  late final List<String> output;

  /// The explicit terminal exit code, or one in the legacy output.
  late final int? exitCode;

  late final ToolKind kind;

  bool get hasLog => output.isNotEmpty;
}

ConversationToolTerminalContent? _terminal(ConversationItem item) =>
    item.tool?.content.whereType<ConversationToolTerminalContent>().lastOrNull;

final _exitCode = RegExp(
  r'(?:exit(?:ed with)? code|exit status)[:\s]+(-?\d+)',
  caseSensitive: false,
);

bool _toolFailed(ConversationItem item) {
  if (isFailed(item.toolStatus)) return true;
  if (item.toolStatus != null && item.toolStatus != 'unknown') return false;
  final code = _terminal(item)?.exitCode;
  return code != null && code != 0;
}

/// The facts of the latest turn in [items]. When it may have begun before
/// the loaded page ([hasOlder]), only an explicit turn report can summarize it.
TurnFacts? latestTurn(List<ConversationItem> items, {bool hasOlder = false}) {
  if (items.isEmpty) return null;
  final turnId = items.last.turnId;
  final List<ConversationItem> turn;
  final bool startsBeforePage;
  if (turnId != null) {
    final first = items.indexWhere((v) => v.turnId == turnId);
    // A turn starts with the person's message; without it at the top of
    // the page, earlier calls may sit on an older page.
    startsBeforePage =
        first == 0 && hasOlder && items.first.kind != 'user-message';
    turn = [
      for (final item in items.skip(first))
        if (item.turnId == null || item.turnId == turnId) item,
    ];
  } else {
    final lastMessage = items.lastIndexWhere((v) => v.kind == 'user-message');
    startsBeforePage = lastMessage < 0 && hasOlder;
    turn = items.sublist(lastMessage + 1);
  }
  if (!turn.any(
    (item) => item.kind != 'user-message' && !item.isCompactionBoundary,
  )) {
    return null;
  }

  String? outcome;
  TurnSummaryReport? report;
  ConversationTurnMeta? reportMeta;
  for (final item in turn.reversed) {
    final meta = item.turnMeta;
    outcome ??= meta?.outcome;
    // Managed Claude history restores metadata onto its original item by ID
    // without a turn ID. Use it in the latest user-bounded turn in that case.
    if (report == null && item.turnId == turnId) {
      report = TurnSummaryReport.fromJson(meta?.json['summary']);
      if (report != null) reportMeta = meta;
    }
    if (outcome != null && report != null) break;
  }
  // R30's own report covers the whole turn even if part of its transcript is
  // not loaded yet. Do not derive any legacy totals from that partial page.
  if (startsBeforePage && report == null) return null;

  Duration? duration;
  // A page can contain a tool-only completion without its user message.
  // Earlier metadata in that ID-less page cannot supply the report's duration.
  final durationMs = switch (reportMeta?.durationMs) {
    final value? when value >= 0 => value,
    _ when reportMeta != null && turnId == null => null,
    _ => turnDurationOf(turn),
  };
  if (durationMs != null) {
    duration = Duration(milliseconds: durationMs);
  } else if (!startsBeforePage && turnId != null) {
    final times = [
      for (final item in items)
        if (item.turnId == turnId && item.timestamp != null) item.timestamp!,
    ]..sort();
    if (times.length >= 2 && times.last.isAfter(times.first)) {
      duration = times.last.difference(times.first);
    }
  }
  final stamps = [
    for (final item in turn)
      if (item.timestamp != null) item.timestamp!,
  ]..sort();

  final changes = [
    if (!startsBeforePage)
      for (final item in turn)
        if (isToolItem(item) &&
            !isFailed(item.toolStatus) &&
            !const {
              'declined',
              'cancelled',
              'running',
            }.contains(item.toolStatus) &&
            (toolKind(item) == ToolKind.fileChange ||
                item.tool?.content.any(
                      (entry) => entry is ConversationToolDiffContent,
                    ) ==
                    true))
          item,
  ];
  final paths = <String>{};
  var added = 0, removed = 0;
  var completePaths = true, completeCounts = true;
  for (final change in changes) {
    final structured = change.tool?.content
        .whereType<ConversationToolDiffContent>()
        .toList();
    if (structured != null && structured.isNotEmpty) {
      for (final file in structured) {
        final path = file.movePath ?? file.path;
        if (path.isEmpty) completePaths = false;
        paths.add(path);
        if (!file.json.containsKey('added') ||
            !file.json.containsKey('removed') ||
            file.added < 0 ||
            file.removed < 0 ||
            (file.added == 0 && file.removed == 0 && file.preview == null)) {
          completeCounts = false;
        } else {
          added += file.added;
          removed += file.removed;
        }
      }
      continue;
    }
    final files = change.truncated
        ? const <DiffFile>[]
        : parseUnifiedDiff(change.content);
    if (files.isEmpty || files.any((file) => file.path.isEmpty)) {
      completePaths = false;
      completeCounts = false;
    }
    for (final file in files) {
      paths.add(file.path);
      if (file.binary) completeCounts = false;
      added += file.additions;
      removed += file.deletions;
    }
  }

  final lastTool = turn.lastWhere(isToolItem, orElse: () => turn.first);
  final failed = isToolItem(lastTool) && _toolFailed(lastTool);
  return TurnFacts(
    items: turn,
    turnId: turnId,
    duration: duration,
    endedAt: stamps.lastOrNull,
    fileChanges: changes.length,
    distinctFiles: completePaths && !startsBeforePage ? paths.length : null,
    additions: changes.isNotEmpty && completeCounts ? added : null,
    deletions: changes.isNotEmpty && completeCounts ? removed : null,
    failure: failed ? ToolFailure(lastTool) : null,
    outcome: reportMeta?.outcome ?? outcome,
    report: report,
  );
}

/// [draft] with [text] added: the text alone when the draft is empty,
/// otherwise on a new line after it. Nothing already typed is replaced.
String appendToDraft(String draft, String text) {
  if (draft.trim().isEmpty) return text;
  return draft.endsWith('\n') ? '$draft$text' : '$draft\n$text';
}

/// 将条目拆分成轮次：优先按 turn ID 拆分，否则回退到「以对方的最后一条消息为界」。
/// 每一轮都按原顺序保留其条目；该轮的文件汇总绘制在其最后一个条目之后。
List<List<ConversationItem>> conversationTurns(List<ConversationItem> items) {
  final turns = <List<ConversationItem>>[];
  for (final item in items) {
    if (turns.isEmpty) {
      turns.add([item]);
      continue;
    }
    final current = turns.last;
    final currentId = current.first.turnId;
    final id = item.turnId;
    final boundary =
        item.kind == 'user-message' ||
        item.isCompactionBoundary ||
        current.first.isCompactionBoundary ||
        (id != null && currentId != null && id != currentId);
    if (boundary) {
      turns.add([item]);
    } else {
      current.add(item);
    }
  }
  return turns;
}

/// A turn's length in whole units: "45 s", "12 min", "1 h 5 min".
String turnDuration(AppLocalizations s, Duration duration) {
  if (duration.inSeconds < 60) {
    return s.durationSecondsShort(
      duration.inSeconds < 1 ? 1 : duration.inSeconds,
    );
  }
  if (duration.inMinutes < 60) {
    return s.durationMinutesShort(duration.inMinutes);
  }
  return s.durationHoursShort(duration.inHours, duration.inMinutes % 60);
}
