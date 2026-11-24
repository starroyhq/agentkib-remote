import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/widgets.dart';

import '../l10n/app_localizations.dart';

export '../l10n/app_localizations.dart';

/// App text lives in `lib/l10n/app_<locale>.arb` (English is the template);
/// `flutter gen-l10n` generates [AppLocalizations] from it.
extension LocalizedContext on BuildContext {
  AppLocalizations get strings => AppLocalizations.of(this);
}

/// Text for values that come from the computer or the client at run time.
/// A value the app does not know is shown as it is.
extension AppValueText on AppLocalizations {
  /// A DeepSeek Harness Agent preset's name: DSH's own name for a preset it
  /// ships, and the preset's own name, never translated, for one a user wrote.
  String agentPresetName(AgentPreset preset) {
    final own = preset.name;
    if (own != null) return own;
    return switch (preset.id) {
      'standard' => agentPresetStandard,
      'ptc' => agentPresetPtc,
      'minimal' => agentPresetMinimal,
      'cordis' => agentPresetCordis,
      _ => preset.id,
    };
  }

  /// Devin CLI's own name for permission mode [id], as AgentKib's composer
  /// shows it; a mode the app does not know is shown as it is.
  String devinPermissionName(String id) => switch (id) {
    'accept-edits' => devinPermissionAcceptEdits,
    'auto' => devinPermissionAuto,
    'smart' => devinPermissionSmart,
    'dangerous' => devinPermissionDangerous,
    _ => id,
  };

  /// Antigravity's own name for session mode [id]; a mode the app does not
  /// know is shown as it is.
  String antigravityPermissionName(String id) => switch (id) {
    'default' => antigravityPermissionDefault,
    'accept-edits' => antigravityPermissionAcceptEdits,
    'auto' => antigravityPermissionAuto,
    'plan' => antigravityPermissionPlan,
    _ => id,
  };

  /// What the computer means by reason [code], as the Web client explains it,
  /// or null for a code without its own explanation. Claude Code's stop codes
  /// may carry `: <detail>` after the code; the explanation covers the code.
  String? hostReasonText(String? code) {
    if (code == null) return null;
    final separator = code.indexOf(': ');
    final base = separator > 0 ? code.substring(0, separator) : code;
    if (base != code && !_claudeStopCodes.contains(base)) return null;
    return switch (base) {
      'claude-auth-failed' => reasonClaudeAuthFailed,
      'claude-background-task' => reasonClaudeBackgroundTask,
      'claude-cli-unavailable' => reasonClaudeCliUnavailable,
      'claude-delete-failed' => reasonClaudeDeleteFailed,
      'claude-desktop-check-unavailable' => reasonClaudeDesktopCheckUnavailable,
      'claude-desktop-session' => reasonClaudeDesktopSession,
      'claude-model-unsupported' => reasonClaudeModelUnsupported,
      'claude-owner-check-unavailable' => reasonClaudeOwnerCheckUnavailable,
      'claude-protocol-violation' => reasonClaudeProtocolViolation,
      'claude-unrequested-turn' => reasonClaudeUnrequestedTurn,
      'codex-cli-unavailable' => reasonCodexCliUnavailable,
      'codex-cli-version-unavailable' => reasonCodexCliVersionUnavailable,
      'codex-connection-failed' => reasonCodexConnectionFailed,
      'codex-context-outside-workspace' => reasonCodexContextOutsideWorkspace,
      'codex-owner-changed' => reasonCodexOwnerChanged,
      'codex-owner-check-unavailable' => reasonCodexOwnerCheckUnavailable,
      'codex-protocol-incompatible' => reasonCodexProtocolIncompatible,
      'codex-sandbox-mismatch' => reasonCodexSandboxMismatch,
      'codex-session-directory-missing' => reasonCodexSessionDirectoryMissing,
      'codex-session-directory-not-directory' =>
        reasonCodexSessionDirectoryNotDirectory,
      'codex-session-directory-unavailable' =>
        reasonCodexSessionDirectoryUnavailable,
      'codex-session-directory-unsafe' => reasonCodexSessionDirectoryUnsafe,
      'codex-session-directory-unverified' =>
        reasonCodexSessionDirectoryUnverified,
      'codex-workspace-mismatch' => reasonCodexWorkspaceMismatch,
      'collaboration-modes-unavailable' => reasonCollaborationModesUnavailable,
      'control-disabled' => reasonControlDisabled,
      'control-outcome-unconfirmed' => reasonControlOutcomeUnconfirmed,
      'dsh-attachments-unavailable' => reasonDshAttachmentsUnavailable,
      'dsh-handle-in-native-ui' => reasonDshHandleInNativeUi,
      'follower-operation-unverified' => reasonFollowerOperationUnverified,
      'interaction-answered-elsewhere' => reasonInteractionAnsweredElsewhere,
      'native-effort-unconfirmed' => reasonNativeEffortUnconfirmed,
      'native-model-unconfirmed' => reasonNativeModelUnconfirmed,
      'native-operation-not-integrated' => reasonNativeOperationNotIntegrated,
      'native-session-unconfirmed' => reasonNativeSessionUnconfirmed,
      'no-active-turn' => reasonNoActiveTurn,
      'recovery-required' => reasonRecoveryRequired,
      'session-already-managed' => reasonSessionAlreadyManaged,
      'session-archived' => reasonSessionArchived,
      'session-busy' => reasonSessionBusy,
      // Devin CLI's own refusals; AgentKib does not work around them.
      'devin-login-required' => reasonDevinLoginRequired,
      'devin-workspace-untrusted' => reasonDevinWorkspaceUntrusted,
      'devin-cli-unavailable' => reasonDevinCliUnavailable,
      'devin-cli-update-required' => reasonDevinCliUpdateRequired,
      'devin-run-failed' => reasonDevinRunFailed,
      'devin-session-not-found' => reasonDevinSessionNotFound,
      'devin-run-stopped' => reasonDevinRunStopped,
      'antigravity-cli-unavailable' => reasonAntigravityCliUnavailable,
      'antigravity-login-required' => reasonAntigravityLoginRequired,
      'antigravity-usage-limited' => reasonAntigravityUsageLimited,
      'antigravity-run-failed' => reasonAntigravityRunFailed,
      'session-open-elsewhere' => reasonSessionOpenElsewhere,
      'attachments-unsupported' => reasonAttachmentsUnsupported,
      'session-compacting' => reasonSessionCompacting,
      'session-directory-missing' => reasonSessionDirectoryMissing,
      'session-not-archived' => reasonSessionNotArchived,
      'session-released' => reasonSessionReleased,
      'session-requires-running-turn' => reasonSessionRequiresRunningTurn,
      'session-state-unavailable' => reasonSessionStateUnavailable,
      'settings-not-applied' => reasonSettingsNotApplied,
      'unsupported-codex-cli-version' => reasonUnsupportedCodexCliVersion,
      'unsupported-effort' => reasonUnsupportedEffort,
      'unsupported-model' => reasonUnsupportedModel,
      'open-in-original-client' => reasonOpenInOriginalClient,
      'unverified-installation' => reasonUnverifiedInstallation,
      'platform-unsupported' => reasonControlUnsupported,
      'provider-unsupported' => reasonControlUnsupported,
      'codex-cli-version-too-old' => reasonCodexCliVersionTooOld,
      _ => null,
    };
  }

  /// The message for a failed request. Error codes without their own message
  /// read as a generic failure.
  String errorText(Object error) {
    final value = error is ApiException ? error.code : error.toString();
    final code = value.contains('Exception: ')
        ? value.split('Exception: ').last
        : value;
    return switch (code) {
      'unsupported' => unsupported,
      'operation_unavailable' => operationUnavailable,
      'permission_denied' => permissionDeniedError,
      'stale_revision' => staleRevision,
      'interaction_expired' => requestExpired,
      'interaction_already_submitted' => staleRevision,
      'interaction_verification_required' ||
      'interaction_decision_unavailable' => operationUnavailable,
      'secure_storage_unavailable' => secureStorageUnavailable,
      'network_unknown' => networkUnknown,
      'response_unknown' => responseUnknown,
      'authentication_required' => authenticationRequired,
      'invalid_callback' => invalidCallback,
      'reauthentication_required' => reauthenticationRequired,
      'outcome_unconfirmed' => outcomeUnconfirmed,
      'request_in_progress' => requestInProgress,
      'invalid_name' => invalidComputerName,
      'account_login_required' ||
      'account_binding_required' => officialAccountRequired,
      'account_mismatch' || 'device_unavailable' => accountMismatch,
      'account_service_update_required' => accountServiceUpdate,
      'relay_quota_exhausted' => relayUsageExhausted,
      // The agent refused an image; the draft stays for another try.
      'model-images-unsupported' => modelImagesUnsupported,
      'attachment-invalid' || 'invalid_attachment_image' => attachmentInvalid,
      'attachment-changed' || 'attachment-unavailable' => attachmentChanged,
      // The computer's limits for attachments. Photos the phone picks are
      // scaled down to fit Claude Code's.
      'attachment_too_large' => attachmentTooLarge,
      'attachments_too_large' => attachmentsTooLarge,
      'claude_images_too_large' => claudeImagesTooLarge,
      'attachment_storage_full' => attachmentStorageFull,
      // DeepSeek Harness refused a goal change, or did not run a slash command.
      'goal-changed' => goalChanged,
      'goal-action-unavailable' => goalActionUnavailable,
      'goal-rounds-exhausted' => goalRoundsExhausted,
      'goal-token-budget-unavailable' => goalTokenBudgetUnavailable,
      'dsh-goal-unavailable' => dshGoalUnavailable,
      'dsh-permissions-unavailable' => dshPermissionsUnavailable,
      'create-permission-unconfirmed' ||
      'dsh-create-permission-selection-unsupported' ||
      'dsh-create-permission-not-applied' ||
      'invalid-policy' ||
      'unsupported_policy' ||
      'unsupported_permission_mode' => createPermissionChanged,
      'dsh-command-window-only' => dshCommandWindowOnly,
      'dsh-command-attachments' => dshCommandAttachments,
      'dsh-command-full-access' => dshCommandFullAccess,
      'dsh-command-unavailable' => dshCommandUnavailable,
      'dsh-command-failed' => dshCommandFailed,
      // A DeepSeek Harness AgentKib starts in the background could not take
      // the request, or another DeepSeek Harness has the conversation open.
      'dsh-start-failed' => dshStartFailed,
      'dsh-version-unsupported' => dshVersionUnsupported,
      'dsh-launcher-unavailable' => dshLauncherUnavailable,
      'dsh-exited' => dshExited,
      'dsh-session-in-use' => dshSessionInUse,
      _ => hostReasonText(code) ?? requestFailed,
    };
  }

  /// What a grant beyond one request covers, by its scope.
  String scopeHint(String? scope) => switch (scope) {
    'session' => scopeSessionHint,
    'persistent' => scopePersistentHint,
    _ => broadenHint,
  };

  /// The label of one of an approval's available decisions.
  String decisionLabel(String decision) => switch (decision) {
    'accept' => accept,
    'decline' => decline,
    'cancel' => cancel,
    'allow' => allow,
    'deny' => deny,
    _ => decision,
  };

  /// The label of a reasoning effort.
  String effortLabel(String effort) => switch (effort) {
    'minimal' => effortMinimal,
    'low' => effortLow,
    'medium' => effortMedium,
    'high' => effortHigh,
    'xhigh' => effortXhigh,
    _ => effort,
  };

  /// The label of a tool call's status, mirroring the web client: synonyms
  /// collapse to one of the known states, and an unknown status is shown as
  /// it is.
  String toolStatusLabel(String status) => switch (status.toLowerCase()) {
    'completed' || 'complete' || 'success' || 'succeeded' => completed,
    'failed' || 'failure' || 'error' || 'errored' => failed,
    'running' || 'in-progress' || 'inprogress' => running,
    'pending' || 'queued' => pending,
    'cancelled' || 'canceled' => cancelled,
    'declined' || 'rejected' || 'denied' => declined,
    _ => status,
  };
}

/// Claude Code's stop codes, which come as `<code>: <detail>`.
const _claudeStopCodes = {
  'claude-background-task',
  'claude-unrequested-turn',
  'claude-protocol-violation',
  'claude-auth-failed',
};
