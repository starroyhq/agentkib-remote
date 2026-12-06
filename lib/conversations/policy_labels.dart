import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/widgets.dart';

/// The app's four copy languages; [copyLocale] maps any [Locale] onto one.
enum CopyLocale { zhHans, zhHant, ja, en }

CopyLocale copyLocale(Locale locale) {
  if (locale.languageCode == 'ja') return CopyLocale.ja;
  if (locale.languageCode != 'zh') return CopyLocale.en;
  final hant =
      locale.scriptCode == 'Hant' ||
      const {'TW', 'HK', 'MO'}.contains(locale.countryCode);
  return hant ? CopyLocale.zhHant : CopyLocale.zhHans;
}

class PolicyLabel {
  const PolicyLabel(this.name, this.description);
  final String name;
  final String description;
}

// The host sends Codex and DeepSeek Harness policy names in English only, so
// the phone localizes by policy id and falls back to the host's text for an
// id this table does not know. Same wording as the desktop and Web clients.
const _policies = <String, Map<CopyLocale, PolicyLabel>>{
  // Codex, in the words of its own desktop app.
  'workspace-write-on-request': {
    CopyLocale.zhHans: PolicyLabel('请求批准', '编辑外部文件和使用互联网时始终询问'),
    CopyLocale.zhHant: PolicyLabel('要求核准', '一律先詢問是否要編輯外部檔案及使用網際網路'),
    CopyLocale.ja: PolicyLabel('承認を求める', '外部ファイルの編集やインターネットの利用について、常に確認を求めます'),
    CopyLocale.en: PolicyLabel(
      'Ask for approval',
      'Always ask to edit external files and use the internet',
    ),
  },
  'workspace-write-auto-review': {
    CopyLocale.zhHans: PolicyLabel('帮我批准', '仅对检测到的风险操作请求批准'),
    CopyLocale.zhHant: PolicyLabel('代我核准', '僅對偵測為可能不安全的操作要求核准'),
    CopyLocale.ja: PolicyLabel('代わりに承認', '安全でない可能性があると検出された操作についてのみ確認を求めます'),
    CopyLocale.en: PolicyLabel(
      'Approve for me',
      'Only ask for actions detected as potentially unsafe',
    ),
  },
  'full-access-on-request': {
    CopyLocale.zhHans: PolicyLabel('完全访问权限', '可不受限制地访问互联网和你电脑上的任何文件'),
    CopyLocale.zhHant: PolicyLabel('完整存取權', '可無限制存取網際網路和您電腦上的任何檔案'),
    CopyLocale.ja: PolicyLabel(
      'フルアクセス',
      'インターネットとコンピューター上のすべてのファイルに無制限でアクセスします',
    ),
    CopyLocale.en: PolicyLabel(
      'Full access',
      'Unrestricted access to the internet and any file on your computer',
    ),
  },
  // DeepSeek Harness's own names; it has no Traditional Chinese, so that
  // column is AgentKib's.
  'read-only': {
    CopyLocale.zhHans: PolicyLabel('仅可查看', '可读取工作区；修改和其他操作需要你批准。'),
    CopyLocale.zhHant: PolicyLabel('僅可檢視', '可讀取工作區；修改和其他操作需要你核准。'),
    CopyLocale.ja: PolicyLabel('読み取り専用', 'ワークスペースを読み取れます。変更やその他の操作には承認が必要です。'),
    CopyLocale.en: PolicyLabel(
      'Read Only',
      'Can read the workspace; changes and other actions require user approval.',
    ),
  },
  'workspace-write': {
    CopyLocale.zhHans: PolicyLabel('工作区内修改', '可在工作区和允许的临时目录内写入；更大范围的访问需要你批准。'),
    CopyLocale.zhHant: PolicyLabel('工作區內修改', '可在工作區和允許的暫存目錄內寫入；更大範圍的存取需要你核准。'),
    CopyLocale.ja: PolicyLabel(
      'ワークスペース書き込み',
      'ワークスペースと許可された一時ディレクトリに書き込めます。それ以外へのアクセスには承認が必要です。',
    ),
    CopyLocale.en: PolicyLabel(
      'Workspace Write',
      'Can write inside the workspace and permitted temporary directories; wider access requires user approval.',
    ),
  },
  'danger-full-access': {
    CopyLocale.zhHans: PolicyLabel('完全权限', '可访问所有文件并运行命令，不再请求批准。'),
    CopyLocale.zhHant: PolicyLabel('完整權限', '可存取所有檔案並執行指令，不再要求核准。'),
    CopyLocale.ja: PolicyLabel('フルアクセス', 'すべてのファイルにアクセスし、承認を求めずにコマンドを実行できます。'),
    CopyLocale.en: PolicyLabel(
      'Full access',
      'Can access all files and run commands without prompting for approvals.',
    ),
  },
  'auto': {
    CopyLocale.zhHans: PolicyLabel('自动审查', '无沙箱运行；每次工具调用前由同一模型先审查，被拒绝的调用由你决定。'),
    CopyLocale.zhHant: PolicyLabel('自動審查', '無沙箱執行；每次工具呼叫前由同一模型先審查，被拒絕的呼叫由你決定。'),
    CopyLocale.ja: PolicyLabel(
      '自動認可レビュー',
      'サンドボックスなしで実行します。同じモデルが各ツール呼び出しを先にレビューし、拒否された呼び出しはあなたが判断します。',
    ),
    CopyLocale.en: PolicyLabel(
      'Auto review',
      'Runs without a sandbox; the same model reviews each tool call first, and the user decides the calls it denies.',
    ),
  },
};

/// Short permission / policy names for the compact composer capsule so narrow
/// phones (390pt) do not truncate both permission and model capsules at once.
const _composerShortPermissions = <String, Map<CopyLocale, String>>{
  // Claude Code / Antigravity / Devin modes
  'default': {
    CopyLocale.zhHans: '默认',
    CopyLocale.zhHant: '預設',
    CopyLocale.ja: '標準',
    CopyLocale.en: 'Default',
  },
  'acceptEdits': {
    CopyLocale.zhHans: '自动编辑',
    CopyLocale.zhHant: '自動編輯',
    CopyLocale.ja: '自動編集',
    CopyLocale.en: 'Auto edit',
  },
  'accept-edits': {
    CopyLocale.zhHans: '自动编辑',
    CopyLocale.zhHant: '自動編輯',
    CopyLocale.ja: '自動編集',
    CopyLocale.en: 'Auto edit',
  },
  'plan': {
    CopyLocale.zhHans: '计划',
    CopyLocale.zhHant: '計畫',
    CopyLocale.ja: 'プラン',
    CopyLocale.en: 'Plan',
  },
  'dontAsk': {
    CopyLocale.zhHans: '不询问',
    CopyLocale.zhHant: '不詢問',
    CopyLocale.ja: '確認なし',
    CopyLocale.en: "Don't ask",
  },
  'bypassPermissions': {
    CopyLocale.zhHans: '跳过检查',
    CopyLocale.zhHant: '略過檢查',
    CopyLocale.ja: '確認省略',
    CopyLocale.en: 'Bypass',
  },
  // Codex & DeepSeek Harness policies
  'workspace-write-on-request': {
    CopyLocale.zhHans: '请求批准',
    CopyLocale.zhHant: '要求核准',
    CopyLocale.ja: '承認要求',
    CopyLocale.en: 'Ask',
  },
  'workspace-write-auto-review': {
    CopyLocale.zhHans: '帮我批准',
    CopyLocale.zhHant: '代我核准',
    CopyLocale.ja: '自動審査',
    CopyLocale.en: 'Auto',
  },
  'full-access-on-request': {
    CopyLocale.zhHans: '完全访问',
    CopyLocale.zhHant: '完整存取',
    CopyLocale.ja: 'フル',
    CopyLocale.en: 'Full',
  },
  'read-only': {
    CopyLocale.zhHans: '只读',
    CopyLocale.zhHant: '唯讀',
    CopyLocale.ja: '閲覧のみ',
    CopyLocale.en: 'Read only',
  },
  'workspace-write': {
    CopyLocale.zhHans: '工作区写',
    CopyLocale.zhHant: '工作區寫',
    CopyLocale.ja: '書込み可',
    CopyLocale.en: 'Write',
  },
  'danger-full-access': {
    CopyLocale.zhHans: '完全权限',
    CopyLocale.zhHant: '完整權限',
    CopyLocale.ja: 'フル権限',
    CopyLocale.en: 'Full',
  },
};

/// Localized Claude Code permission mode labels aligned with desktop
/// (`packages/session-ui/src/agents/claude-code/permissions.ts` and
/// `permission-observation.ts`). No explanatory subtitles are attached (U68).
const _claudePermissionLabels = <String, Map<CopyLocale, String>>{
  'default': {
    CopyLocale.zhHans: '手动审批',
    CopyLocale.zhHant: '手動核准',
    CopyLocale.ja: '手動承認',
    CopyLocale.en: 'Manual approval',
  },
  'acceptEdits': {
    CopyLocale.zhHans: '自动接受编辑',
    CopyLocale.zhHant: '自動接受編輯',
    CopyLocale.ja: '編集を自動承認',
    CopyLocale.en: 'Accept edits',
  },
  'plan': {
    CopyLocale.zhHans: '计划模式',
    CopyLocale.zhHant: '計畫模式',
    CopyLocale.ja: '計画モード',
    CopyLocale.en: 'Plan mode',
  },
  'auto': {
    CopyLocale.zhHans: '自动批准',
    CopyLocale.zhHant: '自動核准',
    CopyLocale.ja: '自動承認',
    CopyLocale.en: 'Auto approval',
  },
  'dontAsk': {
    CopyLocale.zhHans: '不询问',
    CopyLocale.zhHant: '不詢問',
    CopyLocale.ja: '確認しない',
    CopyLocale.en: "Don't ask",
  },
  'bypassPermissions': {
    CopyLocale.zhHans: '跳过权限检查',
    CopyLocale.zhHant: '略過權限檢查',
    CopyLocale.ja: '権限確認をスキップ',
    CopyLocale.en: 'Bypass permissions',
  },
};

/// Localized label for a Claude Code permission mode id, or null when unknown.
String? claudePermissionLabel(String id, Locale locale) =>
    _claudePermissionLabels[id]?[copyLocale(locale)];

/// Whether a Claude Code permission mode grants broad/automatic approval and
/// should use the risky accent when interactive or observed in terminal.
bool isClaudeRiskyPermissionMode(String? id) =>
    id == 'auto' || id == 'dontAsk' || id == 'bypassPermissions';

/// Compact permission label for the composer capsule, or null if [id] has no
/// dedicated short label.
String? composerPermissionShortLabel(String id, Locale locale) =>
    _composerShortPermissions[id]?[copyLocale(locale)];

/// The localized label of a policy id, or null for an id the app does not know.
PolicyLabel? policyLabel(String id, Locale locale) =>
    _policies[id]?[copyLocale(locale)];

/// [options] with names and descriptions in the app's language; an unknown id
/// keeps the host's own text.
List<NamedOption> localizedPolicies(List<NamedOption> options, Locale locale) =>
    [
      for (final option in options)
        if (policyLabel(option.id, locale) case final label?)
          NamedOption.fromJson({
            ...option.json,
            'name': label.name,
            'description': label.description,
          })
        else
          option,
    ];

bool isRiskyPermission(String agent, String? id) {
  if (id == null || id.isEmpty) return false;
  if (id == 'full-access-on-request' ||
      id == 'danger-full-access' ||
      id == 'dangerous') {
    return true;
  }
  if (agent == 'claude-code') return isClaudeRiskyPermissionMode(id);
  if (agent == 'antigravity' && id == 'auto') return true;
  return false;
}
