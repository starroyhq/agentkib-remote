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

  /// Who runs a conversation, by the host's execution mode. A mode the app
  /// does not know stays as the host names it; inspection shows the raw value.
  String executionModeName(String mode) => switch (mode) {
    'codex-follower' || 'claude-follower' => executionModeFollower,
    'codex-managed' ||
    'claude-managed' ||
    'acp-managed' ||
    // AgentKib runs each Devin turn with `devin -p`.
    'devin-print' => executionModeManaged,
    'managed-resume' => executionModeResume,
    _ => mode,
  };

  /// A host feature by its capability key, in the app's words where it has
  /// them; other keys stay as the host names them.
  String featureName(String key) => switch (key) {
    'fork' => fork,
    'rename' => rename,
    'archive' => archive,
    'unarchive' => unarchive,
    'settings' || 'settings-state' => sessionSettings,
    'steer' => steer,
    'goal' ||
    'goal-set' ||
    'goal-pause' ||
    'goal-resume' ||
    'goal-clear' => goals,
    'queue-list' ||
    'queue-add' ||
    'queue-update' ||
    'queue-delete' ||
    'queue-reorder' ||
    'queue-start' ||
    'queue-pause' ||
    'queue-resume' => queue,
    'adopt' => adopt,
    'release' => release,
    'inspect' => inspect,
    'resume' => resume,
    _ => key,
  };
}
