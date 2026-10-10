import 'package:flutter/material.dart';
import '../core/strings.dart';

class OnboardingStrings {
  const OnboardingStrings(this.locale);
  final Locale locale;
  static OnboardingStrings of(BuildContext context) =>
      OnboardingStrings(Localizations.localeOf(context));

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
    'start': [
      'Connect your first computer',
      '连接你的第一台电脑',
      '連線你的第一台電腦',
      '最初のコンピュータに接続',
    ],
    'prepare': [
      'Open AgentKib on your computer and enable remote access. Keep the computer awake and AgentKib running. Then scan its QR code or enter its address and pairing code.',
      '在电脑上打开 AgentKib，开启远程访问，保持电脑唤醒并运行 AgentKib。然后扫描二维码，或输入地址和配对码。',
      '在電腦上開啟 AgentKib，啟用遠端存取，保持電腦喚醒並執行 AgentKib。接著掃描 QR Code，或輸入位址與配對碼。',
      'コンピュータで AgentKib のリモートアクセスを有効にし、スリープさせずに起動したままにしてください。QRコードをスキャンするか、アドレスとペアリングコードを入力します。',
    ],
    'findComputers': [
      'Sign in to find computers',
      '登录查找电脑',
      '登入尋找電腦',
      'ログインしてコンピュータを探す',
    ],
    'manual': ['Enter address manually', '手动输入地址', '手動輸入位址', 'アドレスを手動入力'],
    'independent': [
      'You can scan or enter an address without signing in.',
      '无需登录也可扫码或手动连接。',
      '無需登入也可掃碼或手動連線。',
      'ログインせずにスキャンや手動接続もできます。',
    ],
    'noAccountDevices': [
      'No computers linked to this account',
      '此账号尚未绑定电脑',
      '此帳號尚未綁定電腦',
      'このアカウントに登録されたコンピュータはありません',
    ],
    'linkComputer': [
      'Sign in with this account in AgentKib on your computer, then enable remote access. You can also pair directly using a QR code or address.',
      '在电脑端 AgentKib 登录此账号并开启远程访问；也可以直接使用二维码或地址配对。',
      '在電腦端 AgentKib 登入此帳號並啟用遠端存取；也可直接使用 QR Code 或位址配對。',
      'コンピュータの AgentKib で同じアカウントにログインし、リモートアクセスを有効にしてください。QRコードやアドレスで直接ペアリングもできます。',
    ],
    'offlineHint': [
      'The computer may be asleep, AgentKib may be closed, or remote access may be paused. Check it on the computer and refresh.',
      '电脑可能处于睡眠、AgentKib 已退出或远程访问已暂停。请在电脑上检查后刷新。',
      '電腦可能正在睡眠、AgentKib 已結束或遠端存取已暫停。請在電腦上檢查後重新整理。',
      'スリープ、AgentKib の終了、リモートアクセスの一時停止が考えられます。コンピュータで確認してから更新してください。',
    ],
    'revokedHint': [
      'Remote access was revoked. Enable it again on the computer before connecting.',
      '此电脑的远程访问已撤销，请先在电脑端重新开启。',
      '此電腦的遠端存取已撤銷，請先在電腦端重新啟用。',
      'リモートアクセスが取り消されています。コンピュータで再度有効にしてください。',
    ],
    'addressHint': [
      'Use the HTTPS address shown on the computer, or its local HTTP address with a port on the same Wi-Fi.',
      '输入电脑显示的 HTTPS 地址；同一 Wi-Fi 下也可使用带端口的局域网 HTTP 地址。',
      '輸入電腦顯示的 HTTPS 位址；同一 Wi-Fi 下也可使用含連接埠的區域網路 HTTP 位址。',
      'コンピュータに表示された HTTPS アドレスを入力してください。同じ Wi-Fi ではポート付きのローカル HTTP アドレスも使えます。',
    ],
    'invalidAddress': [
      'Enter a valid computer address without credentials, query parameters, or extra paths.',
      '请输入有效的电脑地址，不含凭据、查询参数或额外路径。',
      '請輸入有效的電腦位址，不含憑證、查詢參數或額外路徑。',
      '認証情報・クエリ・追加パスを含まない有効なアドレスを入力してください。',
    ],
    'codeHint': [
      'Enter the eight-digit pairing code shown on the computer.',
      '请输入电脑上显示的八位数字配对码。',
      '請輸入電腦上顯示的八位數字配對碼。',
      'コンピュータに表示された8桁のペアリングコードを入力してください。',
    ],
    'nameRequired': [
      'Enter a name so you can identify this phone on the computer.',
      '请填写名称，便于在电脑上识别此手机。',
      '請填寫名稱，方便在電腦上辨識此手機。',
      'コンピュータでこのスマートフォンを識別できる名前を入力してください。',
    ],
    'pendingHint': [
      'Approve this phone in AgentKib on the computer. This page checks automatically; you can cancel below.',
      '请在电脑端 AgentKib 确认此手机的授权。本页会自动检查，也可在下方取消。',
      '請在電腦端 AgentKib 確認此手機的授權。本頁會自動檢查，也可在下方取消。',
      'コンピュータの AgentKib でこの端末を承認してください。この画面で自動確認します。下からキャンセルできます。',
    ],
    'scanHint': [
      'Scan the QR code shown in AgentKib remote access on your computer.',
      '扫描电脑端 AgentKib 远程访问中显示的二维码。',
      '掃描電腦端 AgentKib 遠端存取顯示的 QR Code。',
      'コンピュータの AgentKib のリモートアクセス画面にあるQRコードをスキャンしてください。',
    ],
    'invalidQr': [
      'This is not an AgentKib computer address. Scan its remote-access QR code or enter the address manually.',
      '这不是 AgentKib 电脑地址，请扫描远程访问二维码或手动输入地址。',
      '這不是 AgentKib 電腦位址，請掃描遠端存取 QR Code 或手動輸入位址。',
      'AgentKib のアドレスではありません。リモートアクセスのQRコードをスキャンするか、手動入力してください。',
    ],
    'cameraUnavailable': [
      'Camera unavailable. Allow camera access in system settings, or enter the computer address manually.',
      '相机不可用。可在系统设置中允许相机访问，或手动输入电脑地址。',
      '相機無法使用。可在系統設定中允許相機存取，或手動輸入電腦位址。',
      'カメラを利用できません。システム設定でカメラを許可するか、アドレスを手動入力してください。',
    ],
    'noSessions': [
      'No conversations on this computer yet. Create one here if allowed, or open a workspace conversation in AgentKib on the computer and refresh.',
      '此电脑暂时没有会话。获得权限后可在这里新建，或先在电脑端 AgentKib 打开工作区会话，再刷新。',
      '此電腦暫時沒有會話。取得權限後可在此新增，或先在電腦端 AgentKib 開啟工作區會話，再重新整理。',
      'このコンピュータにはまだ会話がありません。権限があればここで作成できます。またはコンピュータの AgentKib でワークスペースの会話を開いて更新してください。',
    ],
    'noSearchResults': [
      'No matching conversations. Try another title or clear the search.',
      '没有匹配的会话，请换一个标题关键词或清除搜索。',
      '沒有符合的會話，請換一個標題關鍵字或清除搜尋。',
      '一致する会話がありません。別のタイトルで検索するか、検索をクリアしてください。',
    ],
    'noFilterResults': [
      'No conversations match these filters. Show all conversations to include archived ones.',
      '当前条件下没有会话，可显示全部会话，包括已归档的会话。',
      '目前條件下沒有會話，可顯示全部會話，包含已封存的會話。',
      'この条件に一致する会話がありません。アーカイブを含むすべての会話を表示できます。',
    ],
    'clearSearch': ['Clear search', '清除搜索', '清除搜尋', '検索をクリア'],
    'showAll': ['Show all conversations', '显示全部会话', '顯示全部會話', 'すべての会話を表示'],
    'historyStart': [
      'Search message text, code, or tool output from indexed conversations.',
      '输入消息、代码或工具输出中的关键词，搜索已索引的历史记录。',
      '輸入訊息、程式碼或工具輸出中的關鍵字，搜尋已索引的歷史紀錄。',
      'メッセージ、コード、ツール出力のキーワードで索引済みの履歴を検索できます。',
    ],
    'noHistoryResults': [
      'No matching history. Try different words, clear filters, or check the index coverage above.',
      '没有匹配的历史记录。请换一个关键词、清除筛选，或查看上方索引覆盖情况。',
      '沒有符合的歷史紀錄。請換一個關鍵字、清除篩選，或查看上方索引涵蓋情況。',
      '一致する履歴がありません。別のキーワードを使うか、絞り込みを解除し、上の索引状況を確認してください。',
    ],
    'clearFilters': [
      'Clear filters and search again',
      '清除筛选并重新搜索',
      '清除篩選並重新搜尋',
      '絞り込みを解除して再検索',
    ],
  };
}
