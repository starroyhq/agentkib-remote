import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import 'policy_labels.dart';

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _two(int value) => value.toString().padLeft(2, '0');

/// The reset time in the reader's time zone: the time alone today, with the
/// date otherwise (and the year when it is not this year). Chinese and
/// Japanese read 15:30 and 11月19日 15:30; English reads 3:30 PM and
/// Nov 19, 3:30 PM.
String usageLimitTime(Locale locale, int at, {DateTime? now}) {
  final date = DateTime.fromMillisecondsSinceEpoch(at);
  final today = now ?? DateTime.now();
  final today0 = _sameDay(date, today);
  final year = date.year != today.year;
  if (copyLocale(locale) == CopyLocale.en) {
    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
    final time = '$hour:${_two(date.minute)} ${date.hour < 12 ? 'AM' : 'PM'}';
    if (today0) return time;
    return '${_months[date.month - 1]} ${date.day}, ${year ? '${date.year}, ' : ''}$time';
  }
  final time = '${_two(date.hour)}:${_two(date.minute)}';
  if (today0) return time;
  return '${year ? '${date.year}年' : ''}${date.month}月${date.day}日 $time';
}

/// The short state beside the session title, as on the desktop: when
/// AgentKib continues by itself, a usage limit the person continues by sending
/// a message, or a request a managed Claude Code or Codex turn is retrying.
/// Null otherwise; the agent's error stays in the conversation.
String? sessionTurnStatus(
  AppLocalizations s,
  Locale locale,
  LiveState? live, {
  DateTime? now,
}) {
  if (live == null) return null;
  if (live.status != 'idle') {
    final managed = const {
      'claude-managed',
      'codex-managed',
    }.contains(live.executionMode);
    return managed && live.json['apiRetry'] is Map ? s.sessionRetrying : null;
  }
  final limit = live.usageLimit;
  if (limit == null) return null;
  final clock = now ?? DateTime.now();
  final continueAt = limit.continueAt;
  if (continueAt != null) {
    return s.usageLimitWaiting(usageLimitTime(locale, continueAt, now: clock));
  }
  final manual = limit.manual, resetsAt = limit.resetsAt;
  if (manual == null || manual == 'stale') return null;
  if (resetsAt != null &&
      resetsAt <= clock.millisecondsSinceEpoch &&
      manual != 'repeated') {
    return null;
  }
  return s.usageLimitExhausted;
}
