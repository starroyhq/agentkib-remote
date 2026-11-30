import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';

import '../core/strings.dart';
import '../ui/tool_activity.dart';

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

/// Diagnoses the latest turn if its final tool failed. A partial page
/// needs a report for the same turn before it can support a diagnosis.
({String? turnId, String? outcome, ToolFailure failure})? latestTurnFailure(
  List<ConversationItem> items, {
  bool hasOlder = false,
}) {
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
  final lastTool = turn.reversed.where(isToolItem).firstOrNull;
  if (lastTool == null || !_toolFailed(lastTool)) return null;

  String? outcome;
  ConversationTurnMeta? reportMeta;
  for (final item in turn.reversed) {
    final meta = item.turnMeta;
    outcome ??= meta?.outcome;
    // Managed Claude can restore its report to an item without a turn ID.
    if (reportMeta == null &&
        meta != null &&
        item.turnId == turnId &&
        TurnSummaryReport.fromJson(meta.json['summary']) != null) {
      reportMeta = meta;
    }
    if (outcome != null && reportMeta != null) break;
  }
  if (startsBeforePage && reportMeta == null) return null;
  final turnOutcome = reportMeta?.outcome ?? outcome;
  // A reported completion keeps individual failures in the process history.
  if (reportMeta != null && turnOutcome == 'completed') return null;
  return (turnId: turnId, outcome: turnOutcome, failure: ToolFailure(lastTool));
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
