import 'package:flutter/widgets.dart';

import 'strings.dart';

class DiagnosticStrings {
  const DiagnosticStrings(this.locale);
  final Locale locale;
  static DiagnosticStrings of(BuildContext context) =>
      DiagnosticStrings(Localizations.localeOf(context));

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
    'diagnostics': ['Diagnostics', '诊断信息', '診斷資訊', '診断情報'],
    'diagnosticHint': [
      'The latest 200 events stay in memory. Sharing starts only when you choose Export. Messages, file contents, addresses and credentials are excluded. Account changes clear the log.',
      '最近 200 条事件仅保存在内存，点击导出后才会分享。不包含消息、文件内容、地址和凭据。账号变化时清空记录。',
      '最近 200 筆事件僅保存在記憶體，點選匯出後才會分享。不含訊息、檔案內容、位址和憑證。帳號變更時清空記錄。',
      '直近200件をメモリに保存し、「エクスポート」を選んだときだけ共有します。メッセージ、ファイル内容、アドレス、認証情報は含みません。アカウント変更時に消去します。',
    ],
    'exportDiagnostics': ['Export diagnostics', '导出诊断', '匯出診斷', '診断をエクスポート'],
    'previewDiagnostics': ['Preview JSON', '预览 JSON', '預覽 JSON', 'JSONを確認'],
    'clearDiagnostics': ['Clear events', '清空记录', '清空記錄', '記録を消去'],
    'buildInformation': ['Build information', '构建信息', '建置資訊', 'ビルド情報'],
    'recentEvents': ['Recent events', '最近事件', '最近事件', '最近のイベント'],
    'noDiagnostics': [
      'No events recorded in this account scope.',
      '当前账号范围内暂无记录。',
      '目前帳號範圍內尚無記錄。',
      '現在のアカウントの記録はありません。',
    ],
    'appVersion': ['App version', 'App 版本', 'App 版本', 'アプリのバージョン'],
    'systemVersion': ['System', '系统', '系統', 'システム'],
    'appSha': ['App commit', 'App 提交', 'App 提交', 'アプリのコミット'],
    'componentSha': [
      'Glass package SHA-256',
      '玻璃组件包 SHA-256',
      '玻璃元件套件 SHA-256',
      'GlassパッケージのSHA-256',
    ],
    'buildEnvironment': ['Build environment', '构建环境', '建置環境', 'ビルド環境'],
    'buildMode': ['Build mode', '构建模式', '建置模式', 'ビルドモード'],
    'development': ['Development', '开发', '開發', '開発'],
    'production': ['Production', '正式', '正式', '本番'],
    'debug': ['Debug', '调试', '除錯', 'デバッグ'],
    'profile': ['Profile', '性能分析', '效能分析', 'プロファイル'],
    'release': ['Release', '发行', '發行', 'リリース'],
    'diagnosticConnection': ['Connection', '连接', '連線', '接続'],
    'diagnosticReceipt': ['Operation receipt', '操作回执', '操作回執', '操作の受領記録'],
    'diagnosticError': ['Error category', '错误类别', '錯誤類別', 'エラー分類'],
    'diagnosticLifecycle': ['App lifecycle', 'App 生命周期', 'App 生命週期', 'アプリの状態'],
    'diagnosticExportDone': [
      'Share action completed.',
      '分享操作已完成。',
      '分享操作已完成。',
      '共有操作が完了しました。',
    ],
    'diagnosticExportOpened': [
      'System sharing opened; completion cannot be confirmed.',
      '已打开系统分享，无法确认是否完成。',
      '已開啟系統分享，無法確認是否完成。',
      '共有画面を開きました。完了は確認できません。',
    ],
    'diagnosticExportFailed': [
      'Unable to open sharing. Try again.',
      '无法打开分享，请重试。',
      '無法開啟分享，請重試。',
      '共有画面を開けませんでした。再試行してください。',
    ],
  };
}
