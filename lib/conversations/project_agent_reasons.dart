import 'dart:ui';

import 'package:agentkib_client/agentkib_client.dart';

import '../core/strings.dart';

/// Normalized locale bucket shared with desktop `project-agent-reasons.ts`.
enum ProjectAgentLocale { zhCn, zhHant, jaJp, enUs }

ProjectAgentLocale normalizeProjectAgentLocale(Locale locale) {
  if (locale.languageCode == 'zh') {
    if (locale.scriptCode == 'Hant' ||
        locale.countryCode == 'TW' ||
        locale.countryCode == 'HK' ||
        locale.countryCode == 'MO') {
      return ProjectAgentLocale.zhHant;
    }
    return ProjectAgentLocale.zhCn;
  }
  if (locale.languageCode == 'ja') return ProjectAgentLocale.jaJp;
  return ProjectAgentLocale.enUs;
}

enum ProjectAgentRetryPolicy {
  never,
  afterUserAction,
  afterRefresh,
  afterBackoff,
  reconcileOnly,
}

/// Phone-available recovery actions (obeys U35: never desktop-only navigation
/// or "go handle on computer" guidance).
enum ProjectAgentRecoveryKind {
  none,
  refresh,
  retry,
  reconcile,
  resumeDelegation,
}

class ProjectAgentFailure {
  const ProjectAgentFailure({
    this.code,
    required this.phrase,
    required this.retry,
    required this.recovery,
    required this.outcomeUnknown,
  });

  final String? code;
  final String phrase;
  final ProjectAgentRetryPolicy retry;
  final ProjectAgentRecoveryKind recovery;
  final bool outcomeUnknown;
}

final Map<String, ProjectAgentRetryPolicy> _contractRetry = () {
  final map = <String, ProjectAgentRetryPolicy>{};
  for (final entry in AgentKibRemoteContract.remoteErrorContract.values) {
    final code = entry['code'];
    final retry = entry['retry'];
    if (code is String && retry is String) {
      final parsed = _parseRetryPolicy(retry);
      if (parsed != null) map[code] = parsed;
    }
  }
  return map;
}();

ProjectAgentRetryPolicy? _parseRetryPolicy(String value) => switch (value) {
  'never' => ProjectAgentRetryPolicy.never,
  'after-user-action' => ProjectAgentRetryPolicy.afterUserAction,
  'after-refresh' => ProjectAgentRetryPolicy.afterRefresh,
  'after-backoff' => ProjectAgentRetryPolicy.afterBackoff,
  'reconcile-only' => ProjectAgentRetryPolicy.reconcileOnly,
  _ => null,
};

const _plannedRetryOverrides = <String, ProjectAgentRetryPolicy>{
  'session-is-a-worker': ProjectAgentRetryPolicy.afterUserAction,
  'dsh-runtime-offline': ProjectAgentRetryPolicy.afterUserAction,
  'codex-policy-mismatch': ProjectAgentRetryPolicy.afterUserAction,
  'codex-sandbox-mismatch': ProjectAgentRetryPolicy.afterUserAction,
  'codex-writable-roots-mismatch': ProjectAgentRetryPolicy.afterUserAction,
  'codex-workspace-mismatch': ProjectAgentRetryPolicy.afterRefresh,
  'remote-environment-not-supported': ProjectAgentRetryPolicy.afterUserAction,
  'codex-app-server-unavailable': ProjectAgentRetryPolicy.afterBackoff,
  'app-server-unavailable': ProjectAgentRetryPolicy.afterBackoff,
  'session-busy': ProjectAgentRetryPolicy.afterBackoff,
  'invalid_input': ProjectAgentRetryPolicy.afterUserAction,
  'workspace_not_authorized': ProjectAgentRetryPolicy.afterUserAction,
  'permission_denied': ProjectAgentRetryPolicy.afterUserAction,
  'invalid-lead-delegation': ProjectAgentRetryPolicy.afterUserAction,
  'invalid-lead-turn-limit': ProjectAgentRetryPolicy.afterUserAction,
  'invalid-lead-workspaces': ProjectAgentRetryPolicy.afterUserAction,
  'lead-requires-managed-claude': ProjectAgentRetryPolicy.afterUserAction,
  'lead-exists': ProjectAgentRetryPolicy.afterRefresh,
  'lead-unavailable': ProjectAgentRetryPolicy.afterRefresh,
  'worker-unavailable': ProjectAgentRetryPolicy.afterRefresh,
  'worker-not-running': ProjectAgentRetryPolicy.afterRefresh,
  'workspace-not-allowed': ProjectAgentRetryPolicy.afterUserAction,
  'workspace-unavailable': ProjectAgentRetryPolicy.afterUserAction,
  'worker-requires-codex-or-dsh-session': ProjectAgentRetryPolicy.never,
  // Client transport timeouts/backoff can be retried automatically on reads.
  'request_timeout': ProjectAgentRetryPolicy.afterBackoff,
  'connection_failed': ProjectAgentRetryPolicy.afterBackoff,
  'rate_limited': ProjectAgentRetryPolicy.afterBackoff,
  'operation_busy': ProjectAgentRetryPolicy.afterBackoff,
  'runtime_read_timeout': ProjectAgentRetryPolicy.afterBackoff,
  'runtime_unavailable': ProjectAgentRetryPolicy.afterBackoff,
};

const _phrases = <ProjectAgentLocale, Map<String, String>>{
  ProjectAgentLocale.zhCn: {
    'unknown': '操作未完成',
    'antigravity-acp-disabled': '仅可查看',
    'lead-not-controllable': '不可控制',
    'worker-not-controllable': '不可控制',
    'lead-requires-managed-claude': '不可控制',
    'lead-claude-terminal-disconnected': '未连接',
    'worker-terminal-disconnected': '未连接',
    'dsh-runtime-offline': '未连接',
    'lead-tools-unavailable': '工具不可用',
    'worker-not-assigned': '指派已变化',
    'worker-assignment-changed': '指派已变化',
    'worker-unavailable': '指派已变化',
    'lead-unavailable': '指派已变化',
    'worker-probe-failed': '状态未读到',
    'worker-agent-unsupported': '角色不可用',
    'worker-requires-codex-or-dsh-session': '角色不可用',
    'worker-limit-reached': '名额已满',
    'worker-outside-project': '不在项目内',
    'invalid-lead-request': '指派无效',
    'invalid-lead-delegation': '指派无效',
    'invalid-lead-turn-limit': '指派无效',
    'invalid-lead-workspaces': '指派无效',
    'orchestration-unavailable': '委派暂不可用',
    'session-is-a-project-agent': '已任负责人',
    'lead-exists': '已任负责人',
    'session-is-a-worker': '已指派',
    'session-workspace-unavailable': '工作区不可用',
    'workspace-not-allowed': '工作区不可用',
    'workspace-unavailable': '工作区不可用',
    'workspace_not_authorized': '无权修改',
    'permission_denied': '无权修改',
    'access_changed': '权限已变化',
    'invalid_input': '输入无效',
    'delegation-paused': '已暂停',
    'dsh-session-controller-unavailable': '控制不可用',
    'dsh-session-ambiguous': '占用中',
    'dsh-session-in-use': '占用中',
    'claude-owner-busy': '占用中',
    'codex-owner-busy': '占用中',
    'session-open-elsewhere': '占用中',
    'devin-auth-probe-failed': '登录状态未知',
    'devin-login-required': '未登录',
    'antigravity-login-required': '未登录',
    'devin-cli-unavailable': '未安装',
    'codex-cli-unavailable': '未安装',
    'antigravity-cli-unavailable': '未安装',
    'codex-cli-version-too-old': '版本过低',
    'unsupported-codex-cli-version': '版本过低',
    'devin-cli-update-required': '版本过低',
    'dsh-version-unsupported': '版本过低',
    'codex-cli-version-unavailable': '版本未核实',
    'codex-owner-check-unavailable': '状态未核实',
    'dsh-native-status-unknown': '状态未核实',
    'native-model-unconfirmed': '模型未核实',
    'native-effort-unconfirmed': '模型未核实',
    'codex-workspace-mismatch': '工作区不匹配',
    'remote-environment-not-supported': '远程环境不支持',
    'native-policy-mismatch': '权限设置不匹配',
    'codex-policy-mismatch': '权限设置不匹配',
    'codex-sandbox-mismatch': '权限设置不匹配',
    'codex-writable-roots-mismatch': '权限设置不匹配',
    'control-outcome-unconfirmed': '结果未确认',
    'worker-not-running': '未在运行',
    'session-busy': '会话忙碌',
    'codex-app-server-unavailable': '服务暂不可用',
    'app-server-unavailable': '服务暂不可用',
  },
  ProjectAgentLocale.zhHant: {
    'unknown': '操作未完成',
    'antigravity-acp-disabled': '僅可查看',
    'lead-not-controllable': '不可控制',
    'worker-not-controllable': '不可控制',
    'lead-requires-managed-claude': '不可控制',
    'lead-claude-terminal-disconnected': '未連線',
    'worker-terminal-disconnected': '未連線',
    'dsh-runtime-offline': '未連線',
    'lead-tools-unavailable': '工具不可用',
    'worker-not-assigned': '指派已變更',
    'worker-assignment-changed': '指派已變更',
    'worker-unavailable': '指派已變更',
    'lead-unavailable': '指派已變更',
    'worker-probe-failed': '狀態未讀到',
    'worker-agent-unsupported': '角色不可用',
    'worker-requires-codex-or-dsh-session': '角色不可用',
    'worker-limit-reached': '名額已滿',
    'worker-outside-project': '不在專案內',
    'invalid-lead-request': '指派無效',
    'invalid-lead-delegation': '指派無效',
    'invalid-lead-turn-limit': '指派無效',
    'invalid-lead-workspaces': '指派無效',
    'orchestration-unavailable': '委派暫不可用',
    'session-is-a-project-agent': '已任負責人',
    'lead-exists': '已任負責人',
    'session-is-a-worker': '已指派',
    'session-workspace-unavailable': '工作區不可用',
    'workspace-not-allowed': '工作區不可用',
    'workspace-unavailable': '工作區不可用',
    'workspace_not_authorized': '無權修改',
    'permission_denied': '無權修改',
    'access_changed': '權限已變更',
    'invalid_input': '輸入無效',
    'delegation-paused': '已暫停',
    'dsh-session-controller-unavailable': '控制不可用',
    'dsh-session-ambiguous': '佔用中',
    'dsh-session-in-use': '佔用中',
    'claude-owner-busy': '佔用中',
    'codex-owner-busy': '佔用中',
    'session-open-elsewhere': '佔用中',
    'devin-auth-probe-failed': '登入狀態未知',
    'devin-login-required': '未登入',
    'antigravity-login-required': '未登入',
    'devin-cli-unavailable': '未安裝',
    'codex-cli-unavailable': '未安裝',
    'antigravity-cli-unavailable': '未安裝',
    'codex-cli-version-too-old': '版本過低',
    'unsupported-codex-cli-version': '版本過低',
    'devin-cli-update-required': '版本過低',
    'dsh-version-unsupported': '版本過低',
    'codex-cli-version-unavailable': '版本未核實',
    'codex-owner-check-unavailable': '狀態未核實',
    'dsh-native-status-unknown': '狀態未核實',
    'native-model-unconfirmed': '模型未核實',
    'native-effort-unconfirmed': '模型未核實',
    'codex-workspace-mismatch': '工作區不符',
    'remote-environment-not-supported': '遠端環境不支援',
    'native-policy-mismatch': '權限設定不符',
    'codex-policy-mismatch': '權限設定不符',
    'codex-sandbox-mismatch': '權限設定不符',
    'codex-writable-roots-mismatch': '權限設定不符',
    'control-outcome-unconfirmed': '結果未確認',
    'worker-not-running': '未在執行',
    'session-busy': '對話忙碌',
    'codex-app-server-unavailable': '服務暫不可用',
    'app-server-unavailable': '服務暫不可用',
  },
  ProjectAgentLocale.enUs: {
    'unknown': 'Action did not complete',
    'antigravity-acp-disabled': 'View only',
    'lead-not-controllable': 'Not controllable',
    'worker-not-controllable': 'Not controllable',
    'lead-requires-managed-claude': 'Not controllable',
    'lead-claude-terminal-disconnected': 'Disconnected',
    'worker-terminal-disconnected': 'Disconnected',
    'dsh-runtime-offline': 'Disconnected',
    'lead-tools-unavailable': 'Tools unavailable',
    'worker-not-assigned': 'Assignment changed',
    'worker-assignment-changed': 'Assignment changed',
    'worker-unavailable': 'Assignment changed',
    'lead-unavailable': 'Assignment changed',
    'worker-probe-failed': 'Status unavailable',
    'worker-agent-unsupported': 'Role unavailable',
    'worker-requires-codex-or-dsh-session': 'Role unavailable',
    'worker-limit-reached': 'Limit reached',
    'worker-outside-project': 'Outside project',
    'invalid-lead-request': 'Invalid assignment',
    'invalid-lead-delegation': 'Invalid assignment',
    'invalid-lead-turn-limit': 'Invalid assignment',
    'invalid-lead-workspaces': 'Invalid assignment',
    'orchestration-unavailable': 'Delegation unavailable',
    'session-is-a-project-agent': 'Already Project Agent',
    'lead-exists': 'Already Project Agent',
    'session-is-a-worker': 'Already assigned',
    'session-workspace-unavailable': 'Workspace unavailable',
    'workspace-not-allowed': 'Workspace unavailable',
    'workspace-unavailable': 'Workspace unavailable',
    'workspace_not_authorized': 'Permission required',
    'permission_denied': 'Permission required',
    'access_changed': 'Access changed',
    'invalid_input': 'Invalid input',
    'delegation-paused': 'Paused',
    'dsh-session-controller-unavailable': 'Control unavailable',
    'dsh-session-ambiguous': 'In use',
    'dsh-session-in-use': 'In use',
    'claude-owner-busy': 'In use',
    'codex-owner-busy': 'In use',
    'session-open-elsewhere': 'In use',
    'devin-auth-probe-failed': 'Login status unknown',
    'devin-login-required': 'Not signed in',
    'antigravity-login-required': 'Not signed in',
    'devin-cli-unavailable': 'Not installed',
    'codex-cli-unavailable': 'Not installed',
    'antigravity-cli-unavailable': 'Not installed',
    'codex-cli-version-too-old': 'Version too old',
    'unsupported-codex-cli-version': 'Version too old',
    'devin-cli-update-required': 'Version too old',
    'dsh-version-unsupported': 'Version too old',
    'codex-cli-version-unavailable': 'Version unverified',
    'codex-owner-check-unavailable': 'Status unverified',
    'dsh-native-status-unknown': 'Status unverified',
    'native-model-unconfirmed': 'Model unverified',
    'native-effort-unconfirmed': 'Model unverified',
    'codex-workspace-mismatch': 'Workspace mismatch',
    'remote-environment-not-supported': 'Unsupported remotely',
    'native-policy-mismatch': 'Permission settings mismatch',
    'codex-policy-mismatch': 'Permission settings mismatch',
    'codex-sandbox-mismatch': 'Permission settings mismatch',
    'codex-writable-roots-mismatch': 'Permission settings mismatch',
    'control-outcome-unconfirmed': 'Outcome unconfirmed',
    'worker-not-running': 'Not running',
    'session-busy': 'Session busy',
    'codex-app-server-unavailable': 'Service unavailable',
    'app-server-unavailable': 'Service unavailable',
  },
  ProjectAgentLocale.jaJp: {
    'unknown': '操作を完了できませんでした',
    'antigravity-acp-disabled': '閲覧のみ',
    'lead-not-controllable': '制御不可',
    'worker-not-controllable': '制御不可',
    'lead-requires-managed-claude': '制御不可',
    'lead-claude-terminal-disconnected': '未接続',
    'worker-terminal-disconnected': '未接続',
    'dsh-runtime-offline': '未接続',
    'lead-tools-unavailable': 'ツール利用不可',
    'worker-not-assigned': '割り当て変更済み',
    'worker-assignment-changed': '割り当て変更済み',
    'worker-unavailable': '割り当て変更済み',
    'lead-unavailable': '割り当て変更済み',
    'worker-probe-failed': '状態取得不可',
    'worker-agent-unsupported': '役割利用不可',
    'worker-requires-codex-or-dsh-session': '役割利用不可',
    'worker-limit-reached': '上限に到達',
    'worker-outside-project': 'プロジェクト外',
    'invalid-lead-request': '無効な割り当て',
    'invalid-lead-delegation': '無効な割り当て',
    'invalid-lead-turn-limit': '無効な割り当て',
    'invalid-lead-workspaces': '無効な割り当て',
    'orchestration-unavailable': '委任利用不可',
    'session-is-a-project-agent': '責任者設定済み',
    'lead-exists': '責任者設定済み',
    'session-is-a-worker': '割り当て済み',
    'session-workspace-unavailable': 'ワークスペース不可',
    'workspace-not-allowed': 'ワークスペース不可',
    'workspace-unavailable': 'ワークスペース不可',
    'workspace_not_authorized': '変更権限なし',
    'permission_denied': '変更権限なし',
    'access_changed': '権限が変更されました',
    'invalid_input': '入力が無効',
    'delegation-paused': '一時停止中',
    'dsh-session-controller-unavailable': '制御不可',
    'dsh-session-ambiguous': '使用中',
    'dsh-session-in-use': '使用中',
    'claude-owner-busy': '使用中',
    'codex-owner-busy': '使用中',
    'session-open-elsewhere': '使用中',
    'devin-auth-probe-failed': 'ログイン状態不明',
    'devin-login-required': '未ログイン',
    'antigravity-login-required': '未ログイン',
    'devin-cli-unavailable': '未インストール',
    'codex-cli-unavailable': '未インストール',
    'antigravity-cli-unavailable': '未インストール',
    'codex-cli-version-too-old': 'バージョンが古い',
    'unsupported-codex-cli-version': 'バージョンが古い',
    'devin-cli-update-required': 'バージョンが古い',
    'dsh-version-unsupported': 'バージョンが古い',
    'codex-cli-version-unavailable': 'バージョン未確認',
    'codex-owner-check-unavailable': '状態未確認',
    'dsh-native-status-unknown': '状態未確認',
    'native-model-unconfirmed': 'モデル未確認',
    'native-effort-unconfirmed': 'モデル未確認',
    'codex-workspace-mismatch': 'ワークスペース不一致',
    'remote-environment-not-supported': 'リモート非対応',
    'native-policy-mismatch': '権限設定が不一致',
    'codex-policy-mismatch': '権限設定が不一致',
    'codex-sandbox-mismatch': '権限設定が不一致',
    'codex-writable-roots-mismatch': '権限設定が不一致',
    'control-outcome-unconfirmed': '結果未確認',
    'worker-not-running': '未実行',
    'session-busy': '処理中',
    'codex-app-server-unavailable': 'サービス利用不可',
    'app-server-unavailable': 'サービス利用不可',
  },
};

final Set<String> _registeredErrorCodes = AgentKibRemoteContract
    .remoteErrorCodes
    .values
    .toSet();

const _claudeHandoverDisconnected = {
  'claude-handover-initialize-unconfirmed',
  'claude-handover-settings-unconfirmed',
};

final List<String> _knownReasonTokens =
    ({
      ..._contractRetry.keys,
      ..._claudeHandoverDisconnected,
      ..._phrases[ProjectAgentLocale.zhCn]!.keys,
    }..remove('unknown')).toList()
      ..sort((a, b) => b.length.compareTo(a.length));

final RegExp _taggedReason = RegExp(
  r'\[reason=([a-z0-9_-]+)\]',
  caseSensitive: false,
);

String? _normalizeReasonKey(String? code) {
  if (code == null || code.isEmpty) return null;
  if (code.startsWith('native-policy-')) return 'native-policy-mismatch';
  if (_claudeHandoverDisconnected.contains(code)) {
    return 'worker-terminal-disconnected';
  }
  if (code == 'devin-workspace-untrusted' ||
      code == 'devin-workspace-trust-unverified') {
    return 'worker-not-controllable';
  }
  return code;
}

String? _knownReason(String? value) {
  if (value == null || value.isEmpty) return null;
  if (_registeredErrorCodes.contains(value) ||
      _claudeHandoverDisconnected.contains(value) ||
      _phrases[ProjectAgentLocale.zhCn]!.containsKey(value) ||
      value.startsWith('native-policy-')) {
    return value;
  }
  return null;
}

String? _extractReasonFromMessage(String message) {
  final tagged = _taggedReason.firstMatch(message)?.group(1);
  if (tagged != null) {
    final known = _knownReason(tagged);
    if (known != null) return known;
  }
  final trimmed = message.trim();
  final direct = _knownReason(trimmed);
  if (direct != null) return direct;
  for (final token in _knownReasonTokens) {
    if (message.contains(token)) return token;
  }
  return null;
}

/// Short localized phrase for a Project Agent / Worker reason code.
/// Unknown reasons always fall back to "操作未完成" / localized equivalent.
String projectAgentReasonPhrase(Locale locale, String? reason) {
  final norm = normalizeProjectAgentLocale(locale);
  final dict = _phrases[norm]!;
  final key = _normalizeReasonKey(reason);
  if (key == null) return dict['unknown']!;
  if (key == AgentKibRemoteContract.remoteErrorCodes['operationBusy']!) {
    final arbLocale = switch (norm) {
      ProjectAgentLocale.zhCn => const Locale('zh'),
      ProjectAgentLocale.zhHant => const Locale.fromSubtags(
        languageCode: 'zh',
        scriptCode: 'Hant',
      ),
      ProjectAgentLocale.jaJp => const Locale('ja'),
      ProjectAgentLocale.enUs => const Locale('en'),
    };
    return lookupAppLocalizations(arbLocale).requestBusy;
  }
  return dict[key] ?? dict['unknown']!;
}

ProjectAgentRetryPolicy projectAgentReasonRetry(
  String? reason, {
  bool outcomeUnknown = false,
}) {
  if (outcomeUnknown || reason == 'control-outcome-unconfirmed') {
    return ProjectAgentRetryPolicy.reconcileOnly;
  }
  if (reason == null || reason.isEmpty) {
    return ProjectAgentRetryPolicy.afterUserAction;
  }
  final fromContract = _contractRetry[reason];
  if (fromContract != null) return fromContract;
  return _plannedRetryOverrides[reason] ??
      ProjectAgentRetryPolicy.afterUserAction;
}

ProjectAgentRecoveryKind projectAgentRecoveryKind(
  String? reason,
  ProjectAgentRetryPolicy retry, {
  bool outcomeUnknown = false,
}) {
  if (outcomeUnknown || retry == ProjectAgentRetryPolicy.reconcileOnly) {
    return ProjectAgentRecoveryKind.reconcile;
  }
  if (retry == ProjectAgentRetryPolicy.never) {
    return ProjectAgentRecoveryKind.none;
  }
  if (reason == 'delegation-paused') {
    return ProjectAgentRecoveryKind.resumeDelegation;
  }
  if (retry == ProjectAgentRetryPolicy.afterRefresh) {
    return ProjectAgentRecoveryKind.refresh;
  }
  if (retry == ProjectAgentRetryPolicy.afterBackoff) {
    return ProjectAgentRecoveryKind.retry;
  }
  return ProjectAgentRecoveryKind.none;
}

/// Extracts a structured [ProjectAgentFailure] from an HTTP/RPC/client error.
ProjectAgentFailure extractProjectAgentFailure(Object error, Locale locale) {
  String? code;
  var outcomeUnknown = false;
  if (error is ApiException) {
    final reason = error.reason;
    if (reason != null && reason.isNotEmpty) {
      code = reason;
      outcomeUnknown = reason == 'control-outcome-unconfirmed';
    } else if (error.code == 'control-outcome-unconfirmed' ||
        error.code == 'control_outcome_unconfirmed' ||
        error.code == 'outcome_unknown') {
      code = 'control-outcome-unconfirmed';
      outcomeUnknown = true;
    } else if (error.statusCode != null &&
        error.code != 'invalid_response' &&
        error.code != 'redirect_rejected') {
      // The host answered cleanly with a structured HTTP refusal (such as
      // `project_agent_failed`, `permission_denied`, or `invalid_input`).
      code =
          error.code != 'project_agent_failed' && error.code != 'request_failed'
          ? error.code
          : null;
      outcomeUnknown = false;
    } else {
      outcomeUnknown = error.outcomeUnknown;
      code =
          error.code != 'project_agent_failed' && error.code != 'request_failed'
          ? error.code
          : null;
    }
  } else {
    code = _extractReasonFromMessage(error.toString());
  }
  if (code == 'project_agent_failed' || code == 'request_failed') {
    code = null;
  }
  final effectiveCode = outcomeUnknown ? 'control-outcome-unconfirmed' : code;
  final retry = projectAgentReasonRetry(
    effectiveCode,
    outcomeUnknown: outcomeUnknown,
  );
  final recovery = projectAgentRecoveryKind(
    effectiveCode,
    retry,
    outcomeUnknown: outcomeUnknown,
  );
  return ProjectAgentFailure(
    code: effectiveCode,
    phrase: projectAgentReasonPhrase(locale, effectiveCode),
    retry: retry,
    recovery: recovery,
    outcomeUnknown:
        outcomeUnknown || effectiveCode == 'control-outcome-unconfirmed',
  );
}
