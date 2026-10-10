import 'package:flutter/widgets.dart';
import 'conversation_controller.dart';

class ComposerStrings {
  ComposerStrings(this.locale);
  final Locale locale;
  static ComposerStrings of(BuildContext context) =>
      ComposerStrings(Localizations.localeOf(context));
  String operator [](String key) {
    final language = locale.languageCode == 'zh'
        ? (locale.scriptCode == 'Hant' ? 'zh-Hant' : 'zh')
        : locale.languageCode;
    return (_values[language] ?? _values['en']!)[key] ??
        _values['en']![key] ??
        key;
  }

  String status(ComposerAvailability status) => this[status.name];
  static const _values = {
    'en': {
      'ended': 'This connection has ended.',
      'verifying': 'Verify the previous result before sending again.',
      'loading': 'Loading conversation…',
      'reconnecting': 'Restoring connection… You can keep editing your draft.',
      'readOnlyProtocol':
          'Read only — this computer does not support remote controls.',
      'readOnlyHost':
          'Read only — remote controls are disabled on this computer.',
      'readOnlyPermission':
          'Read only — this device has no sending permission.',
      'submitting': 'Submitting operation…',
      'resolving': 'Preparing references…',
      'uploading': 'Uploading attachment…',
      'invalidAttachments':
          'Remove unavailable attachments or select them again.',
      'compacting': 'Organizing context…',
      'awaitingApproval': 'Waiting for approval.',
      'awaitingAnswer': 'Waiting for your answer.',
      'running': 'Agent is working. You can prepare your next message.',
      'unavailable': 'The computer cannot accept a message right now.',
      'ready': '',
      'model': 'Model settings',
      'unknownModel': 'Model not reported',
      'pendingModel': 'Pending application',
      'steer': 'Insert into current turn',
      'queue-add': 'Add to queue',
      'draftActions': 'Message actions',
    },
    'zh': {
      'ended': '连接已结束。',
      'verifying': '请先核对上次操作结果，再继续发送。',
      'loading': '正在加载会话…',
      'reconnecting': '正在恢复连接…可继续编辑草稿。',
      'readOnlyProtocol': '只读：这台电脑不支持远程控制。',
      'readOnlyHost': '只读：电脑尚未开启远程控制。',
      'readOnlyPermission': '只读：此设备没有发送权限。',
      'submitting': '正在提交操作…',
      'resolving': '正在准备引用…',
      'uploading': '正在上传附件…',
      'invalidAttachments': '请移除已失效的附件，或重新选择文件。',
      'compacting': '正在整理上下文…',
      'awaitingApproval': '等待审批。',
      'awaitingAnswer': '等待你的回答。',
      'running': 'Agent 正在执行，可先编辑下一条消息。',
      'unavailable': '电脑当前无法接收消息。',
      'ready': '',
      'model': '模型设置',
      'unknownModel': '电脑尚未报告模型',
      'pendingModel': '待应用',
      'steer': '插入当前轮次',
      'queue-add': '加入队列',
      'draftActions': '消息操作',
    },
    'zh-Hant': {
      'ended': '連線已結束。',
      'verifying': '請先核對上次操作結果，再繼續傳送。',
      'loading': '正在載入會話…',
      'reconnecting': '正在恢復連線…可繼續編輯草稿。',
      'readOnlyProtocol': '唯讀：這台電腦不支援遠端控制。',
      'readOnlyHost': '唯讀：電腦尚未開啟遠端控制。',
      'readOnlyPermission': '唯讀：此裝置沒有傳送權限。',
      'submitting': '正在提交操作…',
      'resolving': '正在準備引用…',
      'uploading': '正在上傳附件…',
      'invalidAttachments': '請移除已失效的附件，或重新選擇檔案。',
      'compacting': '正在整理上下文…',
      'awaitingApproval': '等待審批。',
      'awaitingAnswer': '等待你的回答。',
      'running': 'Agent 正在執行，可先編輯下一則訊息。',
      'unavailable': '電腦目前無法接收訊息。',
      'ready': '',
      'model': '模型設定',
      'unknownModel': '電腦尚未回報模型',
      'pendingModel': '待套用',
      'steer': '插入目前輪次',
      'queue-add': '加入佇列',
      'draftActions': '訊息操作',
    },
    'ja': {
      'ended': '接続が終了しました。',
      'verifying': '再送信する前に前回の結果を確認してください。',
      'loading': '会話を読み込み中…',
      'reconnecting': '再接続中…下書きの編集は続けられます。',
      'readOnlyProtocol': '閲覧のみ：このコンピューターは遠隔操作に対応していません。',
      'readOnlyHost': '閲覧のみ：コンピューターの遠隔操作が無効です。',
      'readOnlyPermission': '閲覧のみ：この端末には送信権限がありません。',
      'submitting': '操作を送信中…',
      'resolving': '参照を準備中…',
      'uploading': '添付ファイルをアップロード中…',
      'invalidAttachments': '無効な添付ファイルを削除するか、再度選択してください。',
      'compacting': 'コンテキストを整理中…',
      'awaitingApproval': '承認を待っています。',
      'awaitingAnswer': '回答を待っています。',
      'running': 'Agent が実行中です。次のメッセージを準備できます。',
      'unavailable': '現在メッセージを受信できません。',
      'ready': '',
      'model': 'モデル設定',
      'unknownModel': 'モデル情報は未取得',
      'pendingModel': '適用待ち',
      'steer': '現在のターンに挿入',
      'queue-add': 'キューに追加',
      'draftActions': 'メッセージ操作',
    },
  };
}
