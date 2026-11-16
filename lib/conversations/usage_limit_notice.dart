import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/form_fields.dart';
import 'policy_labels.dart';

/// The text of a usage-limit notice, the label of the button that turns the
/// automatic continue off (null when nothing is armed) and the label of the
/// one that arms it again (null unless a future reset can still be waited for).
typedef UsageLimitNoticeText = ({String text, String? cancel, String? arm});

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

/// The notice for [limit], or null while AgentKib's continue is on its way
/// (neither armed nor stopped for a reason). Mirrors the desktop client.
UsageLimitNoticeText? usageLimitNotice(
  AppLocalizations s,
  Locale locale,
  UsageLimit limit, {
  DateTime? now,
}) {
  final clock = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final manual = limit.manual;
  if (limit.continueAt == null && manual == null) return null;
  final resetsAt = limit.resetsAt;
  final passed = resetsAt != null && resetsAt <= clock;
  if (manual == 'stale' || (passed && manual != null && manual != 'repeated')) {
    return (text: s.usageLimitReset, cancel: null, arm: null);
  }
  final scope = limit.scope;
  final head =
      switch (limit.kind) {
        'five-hour' => s.usageLimitFiveHour,
        'weekly' => s.usageLimitWeekly,
        'model' when scope != null && scope.isNotEmpty => s.usageLimitModel(
          scope,
        ),
        'credits' => s.usageLimitCredits,
        'quota' => s.usageLimitQuota,
        _ => s.usageLimitDefault,
      } +
      (resetsAt != null && !passed
          ? s.usageLimitResets(
              usageLimitTime(
                locale,
                resetsAt,
                now: DateTime.fromMillisecondsSinceEpoch(clock),
              ),
            )
          : '');
  if (limit.continueAt != null) {
    return (
      text: head + s.usageLimitContinues,
      cancel: s.usageLimitCancel,
      arm: null,
    );
  }
  // A balance does not reset by itself: the agent's own words are the whole
  // notice.
  if (limit.kind == 'quota') {
    return (
      text: '$head${copyLocale(locale) == CopyLocale.en ? '.' : '。'}',
      cancel: null,
      arm: null,
    );
  }
  const armable = {
    'off',
    'cancelled',
    'reset-too-far',
    'repeated',
    'restarted',
  };
  return (
    text:
        head +
        switch (manual) {
          'repeated' => s.usageLimitRepeated,
          'reset-unknown' => s.usageLimitLater,
          _ => s.usageLimitAfterReset,
        },
    cancel: null,
    arm: resetsAt != null && !passed && armable.contains(manual)
        ? s.usageLimitArm
        : null,
  );
}

/// A one-line notice above the composer when the session's agent met a usage
/// limit, with the button that stops the automatic continue.
class UsageLimitNotice extends StatelessWidget {
  const UsageLimitNotice({
    super.key,
    required this.limit,
    required this.onCancel,
    this.onArm,
    this.now,
  });
  final UsageLimit limit;

  /// Null when this device may not send the cancel.
  final VoidCallback? onCancel;

  /// Null when this device may not send the continue.
  final VoidCallback? onArm;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final notice = usageLimitNotice(
      context.strings,
      Localizations.localeOf(context),
      limit,
      now: now,
    );
    if (notice == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: InlineNotice(
        key: const ValueKey('usage-limit-notice'),
        text: notice.text,
        icon: Icons.hourglass_empty,
        tone: NoticeTone.warning,
        actionKey: ValueKey(
          notice.arm != null ? 'usage-limit-arm' : 'usage-limit-cancel',
        ),
        actionLabel: notice.arm != null
            ? (onArm != null ? notice.arm : null)
            : (notice.cancel != null && onCancel != null
                  ? notice.cancel
                  : null),
        onAction: notice.arm != null ? onArm : onCancel,
      ),
    );
  }
}
