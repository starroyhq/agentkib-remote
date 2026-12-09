import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/widgets.dart';

import '../l10n/app_localizations.dart';

export '../l10n/app_localizations.dart';

const _hostErrors = AgentKibRemoteContract.remoteErrorCodes;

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
      final code when code == _hostErrors['claudeCliUnavailable'] =>
        reasonClaudeCliUnavailable,
      'claude-delete-failed' => reasonClaudeDeleteFailed,
      'claude-desktop-check-unavailable' => reasonClaudeDesktopCheckUnavailable,
      'claude-desktop-session' => reasonClaudeDesktopSession,
      'claude-model-unsupported' => reasonClaudeModelUnsupported,
      final code when code == _hostErrors['claudeOwnerCheckUnavailable'] =>
        reasonClaudeOwnerCheckUnavailable,
      'claude-protocol-violation' => reasonClaudeProtocolViolation,
      'claude-unrequested-turn' => reasonClaudeUnrequestedTurn,
      final code when code == _hostErrors['codexCliUnavailable'] =>
        reasonCodexCliUnavailable,
      final code when code == _hostErrors['codexCliVersionUnavailable'] =>
        reasonCodexCliVersionUnavailable,
      'codex-connection-failed' => reasonCodexConnectionFailed,
      'codex-context-outside-workspace' => reasonCodexContextOutsideWorkspace,
      'codex-owner-changed' => reasonCodexOwnerChanged,
      final code when code == _hostErrors['codexOwnerCheckUnavailable'] =>
        reasonCodexOwnerCheckUnavailable,
      'codex-protocol-incompatible' => reasonCodexProtocolIncompatible,
      final code when code == _hostErrors['codexSandboxMismatch'] =>
        reasonCodexSandboxMismatch,
      'codex-session-directory-missing' => reasonCodexSessionDirectoryMissing,
      'codex-session-directory-not-directory' =>
        reasonCodexSessionDirectoryNotDirectory,
      'codex-session-directory-unavailable' =>
        reasonCodexSessionDirectoryUnavailable,
      'codex-session-directory-unsafe' => reasonCodexSessionDirectoryUnsafe,
      'codex-session-directory-unverified' =>
        reasonCodexSessionDirectoryUnverified,
      final code when code == _hostErrors['codexWorkspaceMismatch'] =>
        reasonCodexWorkspaceMismatch,
      'collaboration-modes-unavailable' => reasonCollaborationModesUnavailable,
      'control-disabled' => reasonControlDisabled,
      final code when code == _hostErrors['controlOutcomeUnconfirmed'] =>
        reasonControlOutcomeUnconfirmed,
      final code when code == _hostErrors['dshAttachmentsUnavailable'] =>
        reasonDshAttachmentsUnavailable,
      'dsh-handle-in-native-ui' => reasonDshHandleInNativeUi,
      final code when code == _hostErrors['followerOperationUnverified'] =>
        reasonFollowerOperationUnverified,
      'interaction-answered-elsewhere' => reasonInteractionAnsweredElsewhere,
      final code when code == _hostErrors['nativeEffortUnconfirmed'] =>
        reasonNativeEffortUnconfirmed,
      final code when code == _hostErrors['nativeModelUnconfirmed'] =>
        reasonNativeModelUnconfirmed,
      'native-operation-not-integrated' => reasonNativeOperationNotIntegrated,
      'native-session-unconfirmed' => reasonNativeSessionUnconfirmed,
      'no-active-turn' => reasonNoActiveTurn,
      'recovery-required' => reasonRecoveryRequired,
      'session-already-managed' => reasonSessionAlreadyManaged,
      'session-archived' => reasonSessionArchived,
      final code when code == _hostErrors['operationBusy'] => requestBusy,
      final code when code == _hostErrors['sessionBusy'] => reasonSessionBusy,
      // Devin CLI's own refusals; AgentKib does not work around them.
      final code when code == _hostErrors['devinLoginRequired'] =>
        reasonDevinLoginRequired,
      final code when code == _hostErrors['devinWorkspaceUntrusted'] =>
        reasonDevinWorkspaceUntrusted,
      final code when code == _hostErrors['devinCliUnavailable'] =>
        reasonDevinCliUnavailable,
      final code when code == _hostErrors['devinCliUpdateRequired'] =>
        reasonDevinCliUpdateRequired,
      final code when code == _hostErrors['devinRunFailed'] =>
        reasonDevinRunFailed,
      final code when code == _hostErrors['devinSessionNotFound'] =>
        reasonDevinSessionNotFound,
      final code when code == _hostErrors['devinRunStopped'] =>
        reasonDevinRunStopped,
      final code when code == _hostErrors['antigravityCliUnavailable'] =>
        reasonAntigravityCliUnavailable,
      final code when code == _hostErrors['antigravityLoginRequired'] =>
        reasonAntigravityLoginRequired,
      final code when code == _hostErrors['antigravityUsageLimited'] =>
        reasonAntigravityUsageLimited,
      final code when code == _hostErrors['antigravityRunFailed'] =>
        reasonAntigravityRunFailed,
      final code when code == _hostErrors['sessionOpenElsewhere'] =>
        reasonSessionOpenElsewhere,
      final code when code == _hostErrors['attachmentsUnsupported'] =>
        reasonAttachmentsUnsupported,
      final code when code == _hostErrors['sessionCompacting'] =>
        reasonSessionCompacting,
      'session-directory-missing' => reasonSessionDirectoryMissing,
      'session-not-archived' => reasonSessionNotArchived,
      final code when code == _hostErrors['sessionReleased'] =>
        reasonSessionReleased,
      'session-requires-running-turn' => reasonSessionRequiresRunningTurn,
      'session-state-unavailable' => reasonSessionStateUnavailable,
      'settings-not-applied' => reasonSettingsNotApplied,
      final code when code == _hostErrors['unsupportedCodexCliVersion'] =>
        reasonUnsupportedCodexCliVersion,
      final code when code == _hostErrors['unsupportedEffortDetail'] =>
        reasonUnsupportedEffort,
      final code when code == _hostErrors['unsupportedModelDetail'] =>
        reasonUnsupportedModel,
      'open-in-original-client' => reasonOpenInOriginalClient,
      final code when code == _hostErrors['unverifiedInstallation'] =>
        reasonUnverifiedInstallation,
      final code when code == _hostErrors['platformUnsupported'] =>
        reasonControlUnsupported,
      'provider-unsupported' => reasonControlUnsupported,
      final code when code == _hostErrors['codexCliVersionTooOld'] =>
        reasonCodexCliVersionTooOld,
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
      final code when code == _hostErrors['operationUnavailable'] =>
        operationUnavailable,
      final code when code == _hostErrors['permissionDenied'] =>
        permissionDeniedError,
      'stale_revision' => staleRevision,
      final code when code == _hostErrors['interactionExpired'] =>
        error is ApiException &&
                error.reason == _hostErrors['interactionHandledElsewhere']
            ? questionHandledElsewhere
            : requestExpired,
      'interaction_already_submitted' => staleRevision,
      final code
          when code == 'interaction_verification_required' ||
              code == _hostErrors['interactionDecisionUnavailable'] =>
        operationUnavailable,
      'secure_storage_unavailable' => secureStorageUnavailable,
      'network_unknown' => networkUnknown,
      'response_unknown' => responseUnknown,
      'authentication_required' => authenticationRequired,
      'invalid_callback' => invalidCallback,
      'reauthentication_required' => reauthenticationRequired,
      'outcome_unconfirmed' => outcomeUnconfirmed,
      'request_in_progress' => requestInProgress,
      'invalid_name' => invalidComputerName,
      final code
          when code == _hostErrors['accountLoginRequired'] ||
              code == 'account_binding_required' =>
        officialAccountRequired,
      'account_mismatch' || 'device_unavailable' => accountMismatch,
      'account_service_update_required' => accountServiceUpdate,
      'relay_quota_exhausted' => relayUsageExhausted,
      // The agent refused an image; the draft stays for another try.
      final code when code == _hostErrors['modelImagesUnsupported'] =>
        modelImagesUnsupported,
      final code
          when code == _hostErrors['attachmentInvalid'] ||
              code == _hostErrors['invalidAttachmentImage'] =>
        attachmentInvalid,
      final code
          when code == _hostErrors['attachmentChangedDetail'] ||
              code == _hostErrors['attachmentUnavailable'] =>
        attachmentChanged,
      // The computer's limits for attachments. Photos the phone picks are
      // scaled down to fit Claude Code's.
      final code when code == _hostErrors['attachmentTooLarge'] =>
        attachmentTooLarge,
      final code when code == _hostErrors['attachmentsTooLarge'] =>
        attachmentsTooLarge,
      final code when code == _hostErrors['claudeImagesTooLarge'] =>
        claudeImagesTooLarge,
      final code when code == _hostErrors['attachmentStorageFull'] =>
        attachmentStorageFull,
      // DeepSeek Harness refused a goal change, or did not run a slash command.
      final code when code == _hostErrors['goalChanged'] => goalChanged,
      final code when code == _hostErrors['goalActionUnavailable'] =>
        goalActionUnavailable,
      final code when code == _hostErrors['goalRoundsExhausted'] =>
        goalRoundsExhausted,
      final code when code == _hostErrors['goalTokenBudgetUnavailable'] =>
        goalTokenBudgetUnavailable,
      'dsh-goal-unavailable' => dshGoalUnavailable,
      'dsh-permissions-unavailable' => dshPermissionsUnavailable,
      final code
          when code == _hostErrors['createPermissionUnconfirmed'] ||
              code == _hostErrors['dshCreatePermissionSelectionUnsupported'] ||
              code == _hostErrors['dshCreatePermissionNotApplied'] ||
              code == _hostErrors['invalidPolicy'] ||
              code == _hostErrors['unsupportedPolicy'] ||
              code == _hostErrors['unsupportedPermissionMode'] =>
        createPermissionChanged,
      final code when code == _hostErrors['dshCommandWindowOnly'] =>
        dshCommandWindowOnly,
      final code when code == _hostErrors['dshCommandAttachments'] =>
        dshCommandAttachments,
      final code when code == _hostErrors['dshCommandFullAccess'] =>
        dshCommandFullAccess,
      final code when code == _hostErrors['dshCommandUnavailable'] =>
        dshCommandUnavailable,
      final code when code == _hostErrors['dshCommandFailed'] =>
        dshCommandFailed,
      // A DeepSeek Harness AgentKib starts in the background could not take
      // the request, or another DeepSeek Harness has the conversation open.
      final code when code == _hostErrors['dshStartFailed'] => dshStartFailed,
      final code when code == _hostErrors['dshVersionUnsupported'] =>
        dshVersionUnsupported,
      final code when code == _hostErrors['dshLauncherUnavailable'] =>
        dshLauncherUnavailable,
      final code when code == _hostErrors['dshExited'] => dshExited,
      final code when code == _hostErrors['dshSessionInUse'] => dshSessionInUse,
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
    'none' => effortNone,
    'off' => effortOff,
    'minimal' => effortMinimal,
    'low' => effortLow,
    'medium' => effortMedium,
    'high' => effortHigh,
    'xhigh' => effortXhigh,
    'max' => effortMax,
    'ultra' => 'Ultra',
    _ => effort,
  };

  /// Localized label of a Codex / Worker speed tier (`default`/`standard` →
  /// Standard, `priority`/`fast` → Fast, `ultrafast` → Ultrafast), shared by
  /// both Codex session settings and the Project Agent page.
  String speedLabel(String? id, {String? fallback}) {
    if (id == null || id.isEmpty || id == 'default' || id == 'standard') {
      return speedStandard;
    }
    if (id == 'priority' || id == 'fast') return speedFast;
    if (id == 'ultrafast') return speedUltrafast;
    if (fallback != null && fallback.isNotEmpty) return fallback;
    return id;
  }

  /// A Worker's model, reasoning effort, and speed tier formatted like the
  /// desktop Project Agent panel (`Model · Effort · Speed`), omitting absent
  /// parts. Returns null when nothing is reported.
  String? workerModelSummary(WorkerModelSettings? settings) {
    if (settings == null) return null;
    final model = settings.model;
    final modelLabel = switch (model?.label) {
      final label? when label.isNotEmpty => label,
      _ => model?.id,
    };
    final effort = switch (settings.reasoningEffort) {
      final value? when value.isNotEmpty => effortLabel(value),
      _ => null,
    };
    final speedText = settings.speed == null
        ? null
        : speedLabel(settings.speed!.id, fallback: settings.speed!.label);
    final parts = [
      if (modelLabel != null && modelLabel.isNotEmpty) modelLabel,
      ?effort,
      ?speedText,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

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
