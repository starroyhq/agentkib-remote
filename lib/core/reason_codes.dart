import 'dart:async';
import 'dart:ui';

import 'package:agentkib_client/agentkib_client.dart';

import 'strings.dart';

/// Domain context used to pick the most accurate short status phrase and
/// phone-available recovery action (aligned with desktop NEON-32 and the
/// D-group reason-code checklist).
enum ReasonScope { general, history, catalog, search }

/// Retry class declared in `remote-contract.json` (`errors.*.retry`).
enum ReasonRetryClass {
  never,
  afterRefresh,
  afterBackoff,
  afterUserAction,
  reconcileOnly,
  unclassified,
}

/// Phone-available recovery action (strictly obeys U35: never desktop-only
/// navigation or "return to computer" guidance).
enum ReasonActionKind { none, refresh, retry, searchAgain, reconcile, reconnect }

/// Resolved UI representation for a failure or source warning: one short status
/// phrase (U68) and one phone-available action.
class ResolvedReason {
  const ResolvedReason({
    this.code,
    required this.phrase,
    required this.retry,
    required this.action,
    required this.outcomeUnknown,
    this.recognized = true,
  });

  final String? code;
  final String phrase;
  final ReasonRetryClass retry;
  final ReasonActionKind action;
  final bool outcomeUnknown;

  /// True when the reason matched an explicit D-group / catalog / search /
  /// contract entry rather than falling back to the generic phrase.
  final bool recognized;
}

enum _ReasonLocale { zhCn, zhHant, jaJp, enUs }

_ReasonLocale _normalizeLocale(Locale locale) {
  if (locale.languageCode == 'zh') {
    if (locale.scriptCode == 'Hant' ||
        locale.countryCode == 'TW' ||
        locale.countryCode == 'HK' ||
        locale.countryCode == 'MO') {
      return _ReasonLocale.zhHant;
    }
    return _ReasonLocale.zhCn;
  }
  if (locale.languageCode == 'ja') return _ReasonLocale.jaJp;
  return _ReasonLocale.enUs;
}

Locale _localizedLocale(_ReasonLocale locale) => switch (locale) {
  _ReasonLocale.zhCn => const Locale('zh'),
  _ReasonLocale.zhHant => const Locale.fromSubtags(
    languageCode: 'zh',
    scriptCode: 'Hant',
  ),
  _ReasonLocale.jaJp => const Locale('ja'),
  _ReasonLocale.enUs => const Locale('en'),
};

final Map<String, ReasonRetryClass> _contractRetry = () {
  final map = <String, ReasonRetryClass>{};
  for (final entry in AgentKibRemoteContract.remoteErrorContract.values) {
    final code = entry['code'];
    final retry = entry['retry'];
    if (code is String && retry is String) {
      final parsed = switch (retry) {
        'never' => ReasonRetryClass.never,
        'after-refresh' => ReasonRetryClass.afterRefresh,
        'after-backoff' => ReasonRetryClass.afterBackoff,
        'after-user-action' => ReasonRetryClass.afterUserAction,
        'reconcile-only' => ReasonRetryClass.reconcileOnly,
        'unclassified' => ReasonRetryClass.unclassified,
        _ => null,
      };
      if (parsed != null) map[code] = parsed;
    }
  }
  return map;
}();

const _dGroupRetry = <String, ReasonRetryClass>{
  // after-refresh
  'stale_cursor': ReasonRetryClass.afterRefresh,
  'TRANSCRIPT_CURSOR_STALE': ReasonRetryClass.afterRefresh,
  'devin-source-changed': ReasonRetryClass.afterRefresh,
  'history-read-missing': ReasonRetryClass.afterRefresh,
  'catalog_stale': ReasonRetryClass.afterRefresh,
  'stale_boot': ReasonRetryClass.afterRefresh,
  'access_changed': ReasonRetryClass.afterRefresh,
  'history-source-unavailable': ReasonRetryClass.afterRefresh,
  // after-backoff
  'history-read-failed': ReasonRetryClass.afterBackoff,
  'runtime_read_timeout': ReasonRetryClass.afterBackoff,
  'catalog_read_timeout': ReasonRetryClass.afterBackoff,
  'TRANSCRIPT_UNREADABLE': ReasonRetryClass.afterBackoff,
  'dsh-history-unavailable': ReasonRetryClass.afterBackoff,
  'dsh-history-timeout': ReasonRetryClass.afterBackoff,
  'devin-source-busy': ReasonRetryClass.afterBackoff,
  'devin-source-unavailable': ReasonRetryClass.afterBackoff,
  'source-unavailable': ReasonRetryClass.afterBackoff,
  'source-partial': ReasonRetryClass.afterBackoff,
  'operation_busy': ReasonRetryClass.afterBackoff,
  'rate_limited': ReasonRetryClass.afterBackoff,
  'history-search-cache-unavailable': ReasonRetryClass.afterBackoff,
  'request_timeout': ReasonRetryClass.afterBackoff,
  'connection_failed': ReasonRetryClass.afterBackoff,
  // after-user-action
  'devin-source-corrupt': ReasonRetryClass.afterUserAction,
  'devin-source-denied': ReasonRetryClass.afterUserAction,
  'devin-source-record': ReasonRetryClass.afterUserAction,
  'devin-source-unsafe': ReasonRetryClass.afterUserAction,
  'devin-source-unsupported': ReasonRetryClass.afterUserAction,
  'history-search-disabled': ReasonRetryClass.afterUserAction,
  'history-reference-range-invalid': ReasonRetryClass.afterUserAction,
  'history-references-too-large': ReasonRetryClass.afterUserAction,
  'invalid_history_reference': ReasonRetryClass.afterUserAction,
  'history-search-input-invalid': ReasonRetryClass.afterUserAction,
  'invalid_query': ReasonRetryClass.afterUserAction,
  'access_ended': ReasonRetryClass.afterUserAction,
  'account_login_required': ReasonRetryClass.afterUserAction,
  'permission_denied': ReasonRetryClass.afterUserAction,
  // never
  'TRANSCRIPT_CURSOR_INVALID': ReasonRetryClass.never,
  'TRANSCRIPT_SCAN_STATE_LIMIT': ReasonRetryClass.never,
  'devin-source-limit': ReasonRetryClass.never,
  'antigravity-acp-disabled': ReasonRetryClass.never,
  'response_too_large': ReasonRetryClass.never,
  // reconcile-only
  'control-outcome-unconfirmed': ReasonRetryClass.reconcileOnly,
  'control_outcome_unconfirmed': ReasonRetryClass.reconcileOnly,
  'outcome_unknown': ReasonRetryClass.reconcileOnly,
  // search re-run
  'history-source-stale': ReasonRetryClass.afterRefresh,
  'history-search-cursor-stale': ReasonRetryClass.afterRefresh,
  'history-source-changed': ReasonRetryClass.afterRefresh,
  'history-source-owner-changed': ReasonRetryClass.afterRefresh,
  'history-owner-changed': ReasonRetryClass.afterRefresh,
  'history-search-cursor-invalid': ReasonRetryClass.afterRefresh,
};

const _searchAgainCodes = <String>{
  'history-source-stale',
  'history-search-cursor-stale',
  'history-source-changed',
  'history-source-owner-changed',
  'history-owner-changed',
  'history-search-cursor-invalid',
};

const _phrases = <_ReasonLocale, Map<String, String>>{
  _ReasonLocale.zhCn: {
    '_unknown': '操作未完成',
    '_catalog_unknown': '暂时读不到会话目录',
    '_cached_history': '正在显示上次读到的历史',
    '_outcome_unknown': '结果未确认',
    // after-refresh
    'stale_cursor': '历史已更新',
    'TRANSCRIPT_CURSOR_STALE': '历史已更新',
    'devin-source-changed': 'Devin 会话来源已变更',
    'history-read-missing': '会话记录暂时不可用',
    // after-backoff
    'history-read-failed': '暂时读不到历史',
    'runtime_read_timeout': '历史读取超时',
    'catalog_read_timeout': '会话目录读取超时',
    'TRANSCRIPT_UNREADABLE': '暂时读不到会话记录',
    'dsh-history-unavailable': 'DeepSeek Harness 历史暂不可用',
    'dsh-history-timeout': 'DeepSeek Harness 历史读取超时',
    'devin-source-busy': 'Devin 会话来源正忙',
    'devin-source-unavailable': '暂时读不到 Devin 的会话',
    'source-unavailable': '暂时读不到会话来源',
    'source-partial': '已读到部分会话',
    // after-user-action
    'devin-source-corrupt': 'Devin 会话库已损坏',
    'devin-source-denied': 'Devin 会话库读取权限不足',
    'devin-source-record': 'Devin 会话记录无法解析',
    'devin-source-unsafe': 'Devin 会话库位置不可用',
    'devin-source-unsupported': 'Devin 会话库格式不受支持',
    // never & known coverage
    'TRANSCRIPT_CURSOR_INVALID': '历史页位置无效',
    'TRANSCRIPT_SCAN_STATE_LIMIT': '历史读取超出上限',
    'devin-source-limit': 'Devin 会话库超出读取上限',
    'antigravity-acp-disabled': 'Antigravity 仅提供本地历史',
    // D07 search / locate / references
    'history-source-stale': '搜索结果已过期',
    'history-search-cursor-stale': '搜索结果已过期',
    'history-source-changed': '历史来源已变更',
    'history-source-owner-changed': '历史来源已变更',
    'history-owner-changed': '历史来源已变更',
    'history-search-cache-unavailable': '搜索索引暂不可用',
    'history-source-unavailable': '当前历史来源不可用',
    'history-search-disabled': '历史搜索已停用',
    'history-search-cursor-invalid': '搜索页位置无效',
    'history-reference-range-invalid': '引用范围无效或过大',
    'history-references-too-large': '引用范围无效或过大',
    'invalid_history_reference': '引用范围无效或过大',
    'history-search-input-invalid': '搜索条件无效',
    'invalid_query': '搜索条件无效',
    // D09 catalog
    'rate_limited': '会话目录正忙',
    'catalog_stale': '会话目录已更新',
    'stale_boot': '会话目录已更新',
    'access_changed': '会话目录已更新',
    'access_ended': '会话访问已变更',
    'account_login_required': '会话访问已变更',
    'permission_denied': '会话访问已变更',
    'response_too_large': '会话目录超出读取上限',
  },
  _ReasonLocale.zhHant: {
    '_unknown': '操作未完成',
    '_catalog_unknown': '暫時讀不到對話目錄',
    '_cached_history': '正在顯示上次讀到的歷史',
    '_outcome_unknown': '結果未確認',
    'stale_cursor': '歷史已更新',
    'TRANSCRIPT_CURSOR_STALE': '歷史已更新',
    'devin-source-changed': 'Devin 對話來源已變更',
    'history-read-missing': '對話記錄暫時無法使用',
    'history-read-failed': '暫時讀不到歷史',
    'runtime_read_timeout': '歷史讀取逾時',
    'catalog_read_timeout': '對話目錄讀取逾時',
    'TRANSCRIPT_UNREADABLE': '暫時讀不到對話記錄',
    'dsh-history-unavailable': 'DeepSeek Harness 歷史暫時無法使用',
    'dsh-history-timeout': 'DeepSeek Harness 歷史讀取逾時',
    'devin-source-busy': 'Devin 對話來源忙碌中',
    'devin-source-unavailable': '暫時讀不到 Devin 的對話',
    'source-unavailable': '暫時讀不到對話來源',
    'source-partial': '已讀到部分對話',
    'devin-source-corrupt': 'Devin 對話資料庫已損毀',
    'devin-source-denied': 'Devin 對話資料庫讀取權限不足',
    'devin-source-record': 'Devin 對話記錄無法解析',
    'devin-source-unsafe': 'Devin 對話資料庫位置無法使用',
    'devin-source-unsupported': 'Devin 對話資料庫格式不支援',
    'TRANSCRIPT_CURSOR_INVALID': '歷史頁位置無效',
    'TRANSCRIPT_SCAN_STATE_LIMIT': '歷史讀取超出上限',
    'devin-source-limit': 'Devin 對話資料庫超出讀取上限',
    'antigravity-acp-disabled': 'Antigravity 僅提供本地歷史',
    'history-source-stale': '搜尋結果已過期',
    'history-search-cursor-stale': '搜尋結果已過期',
    'history-source-changed': '歷史來源已變更',
    'history-source-owner-changed': '歷史來源已變更',
    'history-owner-changed': '歷史來源已變更',
    'history-search-cache-unavailable': '搜尋索引暫時無法使用',
    'history-source-unavailable': '目前歷史來源無法使用',
    'history-search-disabled': '歷史搜尋已停用',
    'history-search-cursor-invalid': '搜尋頁位置無效',
    'history-reference-range-invalid': '引用範圍無效或過大',
    'history-references-too-large': '引用範圍無效或過大',
    'invalid_history_reference': '引用範圍無效或過大',
    'history-search-input-invalid': '搜尋條件無效',
    'invalid_query': '搜尋條件無效',
    'rate_limited': '對話目錄忙碌中',
    'catalog_stale': '對話目錄已更新',
    'stale_boot': '對話目錄已更新',
    'access_changed': '對話目錄已更新',
    'access_ended': '對話存取權限已變更',
    'account_login_required': '對話存取權限已變更',
    'permission_denied': '對話存取權限已變更',
    'response_too_large': '對話目錄超出讀取上限',
  },
  _ReasonLocale.enUs: {
    '_unknown': 'Action did not complete',
    '_catalog_unknown': 'Conversation list unavailable',
    '_cached_history': 'Showing previously loaded history',
    '_outcome_unknown': 'Outcome unconfirmed',
    'stale_cursor': 'History changed',
    'TRANSCRIPT_CURSOR_STALE': 'History changed',
    'devin-source-changed': 'Devin conversation source changed',
    'history-read-missing': 'Conversation record temporarily unavailable',
    'history-read-failed': 'History temporarily unavailable',
    'runtime_read_timeout': 'History read timed out',
    'catalog_read_timeout': 'Conversation list timed out',
    'TRANSCRIPT_UNREADABLE': 'Conversation record temporarily unreadable',
    'dsh-history-unavailable': 'DeepSeek Harness history temporarily unavailable',
    'dsh-history-timeout': 'DeepSeek Harness history read timed out',
    'devin-source-busy': 'Devin conversation source busy',
    'devin-source-unavailable': 'Devin conversations temporarily unavailable',
    'source-unavailable': 'Conversation source temporarily unavailable',
    'source-partial': 'Some conversations could not be read',
    'devin-source-corrupt': 'Devin conversation database is damaged',
    'devin-source-denied': 'Cannot access the Devin conversation database',
    'devin-source-record': 'Cannot parse Devin conversation records',
    'devin-source-unsafe': 'Devin conversation database location unavailable',
    'devin-source-unsupported': 'Devin conversation database format unsupported',
    'TRANSCRIPT_CURSOR_INVALID': 'Invalid history page position',
    'TRANSCRIPT_SCAN_STATE_LIMIT': 'History read exceeds the limit',
    'devin-source-limit': 'Devin conversation database exceeds the read limit',
    'antigravity-acp-disabled': 'Antigravity local history only',
    'history-source-stale': 'Search results expired',
    'history-search-cursor-stale': 'Search results expired',
    'history-source-changed': 'History source changed',
    'history-source-owner-changed': 'History source changed',
    'history-owner-changed': 'History source changed',
    'history-search-cache-unavailable': 'Search index temporarily unavailable',
    'history-source-unavailable': 'History source unavailable',
    'history-search-disabled': 'History search disabled',
    'history-search-cursor-invalid': 'Invalid search page position',
    'history-reference-range-invalid': 'Reference selection is invalid or too large',
    'history-references-too-large': 'Reference selection is invalid or too large',
    'invalid_history_reference': 'Reference selection is invalid or too large',
    'history-search-input-invalid': 'Invalid search criteria',
    'invalid_query': 'Invalid search criteria',
    'rate_limited': 'Conversation list busy',
    'catalog_stale': 'Conversation list changed',
    'stale_boot': 'Conversation list changed',
    'access_changed': 'Conversation list changed',
    'access_ended': 'Conversation access changed',
    'account_login_required': 'Conversation access changed',
    'permission_denied': 'Conversation access changed',
    'response_too_large': 'Conversation list exceeds the read limit',
  },
  _ReasonLocale.jaJp: {
    '_unknown': '操作を完了できませんでした',
    '_catalog_unknown': 'セッション一覧を読み込めません',
    '_cached_history': '前回読み込んだ履歴を表示しています',
    '_outcome_unknown': '結果未確認',
    'stale_cursor': '履歴が更新されました',
    'TRANSCRIPT_CURSOR_STALE': '履歴が更新されました',
    'devin-source-changed': 'Devin セッションソースが変更されました',
    'history-read-missing': '会話記録が一時的に利用できません',
    'history-read-failed': '履歴を読み込めません',
    'runtime_read_timeout': '履歴の読み込みがタイムアウトしました',
    'catalog_read_timeout': 'セッション一覧の読み込みがタイムアウトしました',
    'TRANSCRIPT_UNREADABLE': '会話記録を一時的に読み込めません',
    'dsh-history-unavailable': 'DeepSeek Harness の履歴は一時的に利用できません',
    'dsh-history-timeout': 'DeepSeek Harness の履歴読み込みがタイムアウトしました',
    'devin-source-busy': 'Devin セッションソースがビジー状態です',
    'devin-source-unavailable': 'Devin のセッションを読み込めません',
    'source-unavailable': 'セッションソースを読み込めません',
    'source-partial': '一部のセッションを読み込めませんでした',
    'devin-source-corrupt': 'Devin セッションデータベースが破損しています',
    'devin-source-denied': 'Devin セッションデータベースへのアクセス権限がありません',
    'devin-source-record': 'Devin 会話記録を解析できません',
    'devin-source-unsafe': 'Devin セッションデータベースの場所が利用できません',
    'devin-source-unsupported': 'Devin セッションデータベース形式は非対応です',
    'TRANSCRIPT_CURSOR_INVALID': '履歴ページの位置が無効です',
    'TRANSCRIPT_SCAN_STATE_LIMIT': '履歴の読み込み上限を超えました',
    'devin-source-limit': 'Devin セッションデータベースの読み込み上限を超えました',
    'antigravity-acp-disabled': 'Antigravity はローカル履歴のみ',
    'history-source-stale': '検索結果の期限が切れました',
    'history-search-cursor-stale': '検索結果の期限が切れました',
    'history-source-changed': '履歴ソースが変更されました',
    'history-source-owner-changed': '履歴ソースが変更されました',
    'history-owner-changed': '履歴ソースが変更されました',
    'history-search-cache-unavailable': '検索インデックスが一時的に利用できません',
    'history-source-unavailable': '現在の履歴ソースは利用できません',
    'history-search-disabled': '履歴検索は無効です',
    'history-search-cursor-invalid': '検索ページの位置が無効です',
    'history-reference-range-invalid': '引用範囲が無効または大きすぎます',
    'history-references-too-large': '引用範囲が無効または大きすぎます',
    'invalid_history_reference': '引用範囲が無効または大きすぎます',
    'history-search-input-invalid': '検索条件が無効です',
    'invalid_query': '検索条件が無効です',
    'rate_limited': 'セッション一覧がビジー状態です',
    'catalog_stale': 'セッション一覧が更新されました',
    'stale_boot': 'セッション一覧が更新されました',
    'access_changed': 'セッション一覧が更新されました',
    'access_ended': 'セッションへのアクセス権が変更されました',
    'account_login_required': 'セッションへのアクセス権が変更されました',
    'permission_denied': 'セッションへのアクセス権が変更されました',
    'response_too_large': 'セッション一覧の読み込み上限を超えました',
  },
};

/// Whether [error] represents a stale history pagination cursor (D04: mobile
/// rebuilds from the newest page at most once only for stale cursor errors).
bool isStaleHistoryCursorError(Object error) {
  if (error is! ApiException) return false;
  const stale = {
    'stale_cursor',
    'TRANSCRIPT_CURSOR_STALE',
    'invalid_cursor',
  };
  return stale.contains(error.code) || stale.contains(error.reason);
}

/// Whether a history warning indicates cached DSH history is being shown while
/// the source is offline or timed out (D08).
bool isCachedHistoryWarning(String code) =>
    code == 'dsh-history-unavailable' || code == 'dsh-history-timeout';

/// Short status phrase for DSH cached history (D08).
String cachedHistoryWarningPhrase(Locale locale) =>
    _phrases[_normalizeLocale(locale)]!['_cached_history']!;

/// Localized button label for a resolved phone-available recovery action.
String? reasonActionLabel(ReasonActionKind action, AppLocalizations s) =>
    switch (action) {
      ReasonActionKind.none => null,
      ReasonActionKind.refresh => s.retry,
      ReasonActionKind.retry => s.retry,
      ReasonActionKind.searchAgain => s.searchAgain,
      ReasonActionKind.reconcile => null,
      ReasonActionKind.reconnect => s.retryConnection,
    };

/// Resolves [error] into a concise localized status phrase and phone-available
/// recovery action. Follows `reason-codes-decision-2026-11-27.md`:
/// - Result phase (`outcomeUnknown`) always wins (`reconcileOnly`).
/// - Unknown codes map to a unified short fallback without leaking raw text.
/// - Never offers desktop-only actions or "return to computer" prose (U35/U68).
ResolvedReason resolveReasonCode(
  Object error,
  Locale locale, {
  ReasonScope scope = ReasonScope.general,
}) {
  final norm = _normalizeLocale(locale);
  final dict = _phrases[norm]!;

  String? code;
  var outcomeUnknown = false;

  if (error is ApiException) {
    // Result phase takes precedence for write mutations whose outcome is unknown.
    if (error.outcomeUnknown) {
      outcomeUnknown = true;
      code = error.reason?.isNotEmpty == true ? error.reason : error.code;
    } else if (scope == ReasonScope.catalog &&
        error.statusCode == 504 &&
        error.code == 'outcome_unknown') {
      // D09: legacy host read-only catalog 504 `outcome_unknown` is a timeout.
      code = 'catalog_read_timeout';
    } else if (error.reason != null && error.reason!.isNotEmpty) {
      // D03/D08: HTTP 504 `outcome_unknown` with `reason=runtime_read_timeout`
      // or structured refusals with a specific `reason`.
      code = error.reason;
    } else {
      code = error.code;
    }
  } else if (error is TimeoutException) {
    code = scope == ReasonScope.catalog
        ? 'catalog_read_timeout'
        : 'runtime_read_timeout';
  } else if (error is String && error.isNotEmpty) {
    code = error;
  }

  if (outcomeUnknown) {
    return ResolvedReason(
      code: code,
      phrase: dict['_outcome_unknown']!,
      retry: ReasonRetryClass.reconcileOnly,
      action: ReasonActionKind.none,
      outcomeUnknown: true,
    );
  }

  if (code == 'request_cancelled') {
    return ResolvedReason(
      code: code,
      phrase: dict['_unknown']!,
      retry: ReasonRetryClass.never,
      action: ReasonActionKind.none,
      outcomeUnknown: false,
      recognized: false,
    );
  }

  final retry =
      (code != null ? (_dGroupRetry[code] ?? _contractRetry[code]) : null) ??
      ReasonRetryClass.unclassified;

  // Catalog-specific fallback for unrecognized failures (D09).
  final operationBusy =
      AgentKibRemoteContract.remoteErrorCodes['operationBusy']!;
  final explicitPhrase = code == null
      ? null
      : code == operationBusy
      ? lookupAppLocalizations(_localizedLocale(norm)).requestBusy
      : dict[code];
  if (explicitPhrase == null) {
    if (scope == ReasonScope.catalog) {
      return ResolvedReason(
        code: code,
        phrase: dict['_catalog_unknown']!,
        retry: retry == ReasonRetryClass.unclassified
            ? ReasonRetryClass.afterBackoff
            : retry,
        action: retry == ReasonRetryClass.never
            ? ReasonActionKind.none
            : ReasonActionKind.retry,
        outcomeUnknown: false,
        recognized: false,
      );
    }
    return ResolvedReason(
      code: code,
      phrase: dict['_unknown']!,
      retry: retry,
      action: switch (retry) {
        ReasonRetryClass.afterRefresh => ReasonActionKind.refresh,
        ReasonRetryClass.afterBackoff => ReasonActionKind.retry,
        ReasonRetryClass.reconcileOnly ||
        ReasonRetryClass.never ||
        ReasonRetryClass.afterUserAction ||
        ReasonRetryClass.unclassified => ReasonActionKind.none,
      },
      outcomeUnknown: false,
      recognized: false,
    );
  }

  final action = _actionFor(code!, retry, scope);
  return ResolvedReason(
    code: code,
    phrase: explicitPhrase,
    retry: retry,
    action: action,
    outcomeUnknown: retry == ReasonRetryClass.reconcileOnly,
  );
}

ReasonActionKind _actionFor(
  String code,
  ReasonRetryClass retry,
  ReasonScope scope,
) {
  if (retry == ReasonRetryClass.reconcileOnly) {
    return ReasonActionKind.none;
  }
  if (retry == ReasonRetryClass.never) {
    return ReasonActionKind.none;
  }
  if (_searchAgainCodes.contains(code)) {
    return ReasonActionKind.searchAgain;
  }
  if (scope == ReasonScope.catalog &&
      const {
        'access_ended',
        'account_login_required',
        'permission_denied',
      }.contains(code)) {
    return ReasonActionKind.reconnect;
  }
  return switch (retry) {
    ReasonRetryClass.afterRefresh => ReasonActionKind.refresh,
    ReasonRetryClass.afterBackoff => ReasonActionKind.retry,
    ReasonRetryClass.afterUserAction => ReasonActionKind.none,
    ReasonRetryClass.unclassified => ReasonActionKind.none,
    ReasonRetryClass.never => ReasonActionKind.none,
    ReasonRetryClass.reconcileOnly => ReasonActionKind.none,
  };
}
