import 'package:flutter/material.dart';
import '../core/strings.dart';

class AdvancedStrings {
  const AdvancedStrings(this.locale);
  final Locale locale;
  static AdvancedStrings of(BuildContext context) =>
      AdvancedStrings(Localizations.localeOf(context));
  String call(String key) {
    final index = locale.languageCode == 'ja'
        ? 3
        : locale.languageCode == 'zh'
        ? (locale.scriptCode == 'Hant' ||
                  ['TW', 'HK', 'MO'].contains(locale.countryCode)
              ? 2
              : 1)
        : 0;
    return _words[key]?[index] ?? AppStrings(locale)(key);
  }

  static const _words = <String, List<String>>{
    'ownership': ['Execution ownership', '执行控制权', '執行控制權', '実行の制御権'],
    'managed': [
      'AgentKib controls execution',
      '由 AgentKib 执行',
      '由 AgentKib 執行',
      'AgentKib が実行を管理',
    ],
    'external': [
      'The original client controls execution',
      '由原客户端执行',
      '由原用戶端執行',
      '元のクライアントが実行を管理',
    ],
    'handoffConfirm': [
      'I have ended the current turn, handled approvals and background commands, and closed the original execution client.',
      '我已结束当前轮次、处理审批和后台命令，并关闭原执行客户端。',
      '我已結束目前輪次、處理審批和背景命令，並關閉原執行用戶端。',
      '現在のターンと承認、バックグラウンドコマンドを処理し、元の実行クライアントを閉じました。',
    ],
    'releaseHint': [
      'Release this conversation to the original client. Review the execution state before continuing there.',
      '将会话释放给原客户端，请确认执行状态后再继续。',
      '將會話釋放給原用戶端，請確認執行狀態後再繼續。',
      '元のクライアントに制御を戻します。実行状態を確認してから続行してください。',
    ],
    'inspect': ['Inspect state', '检查状态', '檢查狀態', '状態を確認'],
    'reconcileManaged': [
      'Verify execution state',
      '核对执行状态',
      '核對執行狀態',
      '実行状態を照合',
    ],
    'managedConfirmed': [
      'Execution state verified.',
      '执行状态已核对。',
      '執行狀態已核對。',
      '実行状態を確認しました。',
    ],
    'managedUnconfirmed': [
      'The host cannot confirm the previous execution yet. Do not resend it.',
      '主机仍无法确认此前的执行状态，请勿重复发送。',
      '主機仍無法確認先前的執行狀態，請勿重複傳送。',
      'ホストは前回の実行をまだ確認できません。再送信しないでください。',
    ],
    'diagnostics': ['Host capabilities', '主机能力', '主機能力', 'ホストの機能'],
    'unavailableFeatures': [
      'Unavailable operations',
      '当前不可用操作',
      '目前不可用操作',
      '利用できない操作',
    ],
    'staleDraft': [
      'The conversation changed. Reload this form before submitting.',
      '会话已变化，请重新加载此表单后提交。',
      '會話已變更，請重新載入此表單後提交。',
      '会話が変更されました。フォームを再読み込みしてから送信してください。',
    ],
    'reloadDraft': ['Reload form', '重新加载表单', '重新載入表單', 'フォームを再読み込み'],
    'settingsWhileRunning': [
      'Settings can be changed when the conversation is idle.',
      '会话空闲时才能修改设置。',
      '會話閒置時才能變更設定。',
      '会話が待機中のときに設定を変更できます。',
    ],
    'settingsPending': [
      'The host has accepted the settings; application is pending.',
      '主机已接收设置，等待应用。',
      '主機已接收設定，等待套用。',
      '設定を受け付けました。適用待ちです。',
    ],
    'settingsUnknown': [
      'The applied settings are not confirmed. Refresh to verify.',
      '设置应用状态待核对，请刷新确认。',
      '設定套用狀態待核對，請重新整理確認。',
      '設定の適用状態を確認できません。更新してください。',
    ],
    'restoreDefaults': [
      'Restore host defaults',
      '恢复主机默认设置',
      '還原主機預設設定',
      'ホストの既定値に戻す',
    ],
    'mode': ['Collaboration mode', '协作模式', '協作模式', '共同作業モード'],
    'policy': ['Execution policy', '执行策略', '執行原則', '実行ポリシー'],
    'serviceTier': ['Service tier', '服务等级', '服務等級', 'サービス階層'],
    'queuePaused': [
      'The queue is paused. Resume it to continue.',
      '队列已暂停，恢复后才会继续。',
      '佇列已暫停，恢復後才會繼續。',
      'キューは一時停止中です。再開すると続行します。',
    ],
    'queueRecovery': [
      'The queue will not continue automatically. Verify it, then resume.',
      '队列不会自动继续，请核对后恢复。',
      '佇列不會自動繼續，請核對後恢復。',
      'キューは自動再開しません。確認してから再開してください。',
    ],
    'queueAttachments': [
      'Contains attachments; text editing is unavailable.',
      '包含附件，无法编辑文本。',
      '包含附件，無法編輯文字。',
      '添付ファイルがあるため、テキストを編集できません。',
    ],
    'moveUp': ['Move up', '上移', '上移', '上へ移動'],
    'addQueue': ['Add to queue', '加入队列', '加入佇列', 'キューに追加'],
    'objective': ['Objective', '目标内容', '目標內容', '目標内容'],
    'tokenBudget': [
      'Token budget (optional)',
      'Token 预算（可选）',
      'Token 預算（選填）',
      'トークン予算（任意）',
    ],
    'positiveInteger': [
      'Enter a positive whole number.',
      '请输入正整数。',
      '請輸入正整數。',
      '正の整数を入力してください。',
    ],
    'tokensUsed': ['Tokens used', '已用 Token', '已用 Token', '使用済みトークン'],
    'clearGoalHint': [
      'Clear this goal? This does not delete the conversation.',
      '清除此目标？会话不会被删除。',
      '清除此目標？會話不會被刪除。',
      'この目標を消去しますか？会話は削除されません。',
    ],
    'archiveHint': [
      'Archive this conversation?',
      '归档此会话？',
      '封存此會話？',
      'この会話をアーカイブしますか？',
    ],
    'deleteQueueHint': [
      'Remove this pending item from the queue?',
      '移除此条待发送内容？',
      '移除此筆待傳送內容？',
      'この待機項目をキューから削除しますか？',
    ],
    'active': ['Active', '进行中', '進行中', '実行中'],
    'pending': ['Pending', '待处理', '待處理', '待機中'],
    'paused': ['Paused', '已暂停', '已暫停', '一時停止'],
    'blocked': ['Blocked', '受阻', '受阻', 'ブロック中'],
    'completed': ['Completed', '已完成', '已完成', '完了'],
    'running': ['Running', '运行中', '執行中', '実行中'],
    'idle': ['Idle', '空闲', '閒置', '待機中'],
    'released': ['Released', '已释放', '已釋放', '解除済み'],
    'budgetLimited': ['Budget reached', '预算已用尽', '預算已用盡', '予算に到達'],
    'usageLimited': ['Usage limit reached', '用量受限', '用量受限', '使用上限に到達'],
    'budget-exhausted': ['Budget reached', '预算已用尽', '預算已用盡', '予算に到達'],
  };
}
