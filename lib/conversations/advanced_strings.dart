import '../core/strings.dart';

extension AdvancedText on AppLocalizations {
  /// The label of a goal, queue item or host status.
  String advancedStatus(String status) => switch (status) {
    'active' => advancedActive,
    'pending' => advancedPending,
    'paused' => paused,
    'blocked' => blocked,
    'completed' => completed,
    'running' => running,
    'idle' => idle,
    'released' => released,
    'budgetLimited' => budgetLimited,
    'usageLimited' => usageLimited,
    'budget-exhausted' => budgetExhausted,
    'failed' => failed,
    'unknown' => unknown,
    _ => status,
  };
}
