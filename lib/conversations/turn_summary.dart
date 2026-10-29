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
    this.additions,
    this.deletions,
    this.failure,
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

  /// Added and removed lines, only when every file-changing call carries a
  /// whole patch the app can read.
  final int? additions, deletions;

  /// The turn's last tool call, when it failed.
  final ToolFailure? failure;
}

/// A failed tool call and what its reported content says about it. The
/// content is whatever the computer passed on: often nothing, sometimes
/// the tool's output. It is never read as the command itself.
class ToolFailure {
  ToolFailure(this.item) {
    final lines = const LineSplitter()
        .convert(item.content)
        .map((line) => line.trimRight())
        .where((line) => line.trim().isNotEmpty)
        .toList();
    output = lines.length <= 3 ? lines : lines.sublist(lines.length - 3);
    final codes = _exitCode.allMatches(item.content);
    exitCode = codes.isEmpty ? null : int.tryParse(codes.last.group(1)!);
  }

  final ConversationItem item;

  /// Up to the last three non-empty lines of the reported content.
  late final List<String> output;

  /// The exit code when the content states one.
  late final int? exitCode;

  ToolKind get kind => toolKind(item);

  /// Whether there is content to open as the full log.
  bool get hasLog => item.content.trim().isNotEmpty;
}

final _exitCode = RegExp(
  r'(?:exit(?:ed with)? code|exit status)[:\s]+(-?\d+)',
  caseSensitive: false,
);

const _failedStatuses = {'failed', 'error'};

/// The facts of the latest turn in [items], or null when there is no turn
/// after the person's last message yet, or when the turn may have begun
/// before the loaded page ([hasOlder]).
TurnFacts? latestTurn(List<ConversationItem> items, {bool hasOlder = false}) {
  if (items.isEmpty) return null;
  final turnId = items.last.turnId;
  final List<ConversationItem> turn;
  if (turnId != null) {
    final first = items.indexWhere((v) => v.turnId == turnId);
    // A turn starts with the person's message; without it at the top of
    // the page, earlier calls may sit on an older page.
    if (first == 0 && hasOlder && items.first.kind != 'user-message') {
      return null;
    }
    turn = [
      for (final item in items.skip(first))
        if (item.turnId == null || item.turnId == turnId) item,
    ];
  } else {
    final lastMessage = items.lastIndexWhere((v) => v.kind == 'user-message');
    if (lastMessage < 0 && hasOlder) return null;
    turn = items.sublist(lastMessage + 1);
  }
  final work = turn.where((v) => v.kind != 'user-message').toList();
  if (work.isEmpty) return null;

  Duration? duration;
  // 优先采用 host 报告的每轮用时；缺失时回退到时间戳推算。
  final meta = turnDurationOf(turn);
  if (meta != null) {
    duration = Duration(milliseconds: meta);
  } else if (turnId != null) {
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
    for (final item in turn)
      if (isToolItem(item) && toolKind(item) == ToolKind.fileChange) item,
  ];
  int? additions, deletions;
  if (changes.isNotEmpty) {
    var added = 0, removed = 0;
    var whole = true;
    for (final change in changes) {
      final files = change.truncated
          ? const <DiffFile>[]
          : parseUnifiedDiff(change.content);
      if (files.isEmpty || files.any((file) => file.binary)) {
        whole = false;
        break;
      }
      for (final file in files) {
        added += file.additions;
        removed += file.deletions;
      }
    }
    if (whole) (additions, deletions) = (added, removed);
  }

  final lastTool = turn.lastWhere(isToolItem, orElse: () => turn.first);
  final failed =
      isToolItem(lastTool) && _failedStatuses.contains(lastTool.toolStatus);
  return TurnFacts(
    items: turn,
    turnId: turnId,
    duration: duration,
    endedAt: stamps.lastOrNull,
    fileChanges: changes.length,
    additions: additions,
    deletions: deletions,
    failure: failed ? ToolFailure(lastTool) : null,
  );
}

/// [draft] with [text] added: the text alone when the draft is empty,
/// otherwise on a new line after it. Nothing already typed is replaced.
String appendToDraft(String draft, String text) {
  if (draft.trim().isEmpty) return text;
  return draft.endsWith('\n') ? '$draft$text' : '$draft\n$text';
}

/// Splits items into turns: by turn ID when present, otherwise falling back
/// to "after the last message from the person". Each turn keeps its items in
/// order; a turn's file summary is drawn after its last item.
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
