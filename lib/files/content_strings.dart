import 'package:flutter/material.dart';

String contentString(BuildContext context, String key) {
  final locale = Localizations.localeOf(context);
  final index = locale.languageCode == 'ja'
      ? 3
      : locale.languageCode == 'zh'
      ? (locale.scriptCode == 'Hant' ||
                ['TW', 'HK', 'MO'].contains(locale.countryCode)
            ? 2
            : 1)
      : 0;
  return (_words[key] ?? [key, key, key, key])[index];
}

const _words = <String, List<String>>{
  'artifacts': ['Conversation artifacts', '会话产物', '會話產物', '会話の成果物'],
  'directory': ['Workspace files', '工作区文件', '工作區檔案', 'ワークスペースのファイル'],
  'changes': ['Changes', '代码差异', '程式碼差異', '変更内容'],
  'worktree': ['Working tree', '工作目录', '工作目錄', '作業ツリー'],
  'staged': ['Staged', '暂存区', '暫存區', 'ステージ済み'],
  'commit': ['Commit', '指定提交', '指定提交', 'コミット'],
  'commitId': ['Full commit SHA', '完整提交 SHA', '完整提交 SHA', '完全なコミット SHA'],
  'diffNote': [
    'Read-only changes reported by this computer',
    '只读查看电脑报告的差异',
    '唯讀檢視電腦回報的差異',
    'コンピュータから取得した変更の読み取り専用表示です',
  ],
  'diffLimited': [
    'Binary, submodule, truncated or lossy content may be omitted',
    '二进制、子模块、截断或编码损失内容可能未完整显示',
    '二進位、子模組、截斷或編碼損失內容可能未完整顯示',
    'バイナリ・サブモジュール・省略された内容は完全には表示できません',
  ],
  'parent': ['Parent folder', '上级目录', '上層目錄', '親フォルダー'],
  'more': ['Load more', '加载更多', '載入更多', 'さらに読み込む'],
  'previewExpired': [
    'Preview expired. Refresh to reopen',
    '预览已过期，请刷新重新打开',
    '預覽已過期，請重新整理後開啟',
    'プレビューの期限が切れました。更新してください',
  ],
  'fileChanged': [
    'File changed. Return and reload the list',
    '文件已变化，请返回刷新列表',
    '檔案已變更，請返回重新整理清單',
    'ファイルが変更されました。一覧を更新してください',
  ],
  'previewLimited': [
    'Preview unavailable. Save or share this file to open it',
    '无法内嵌预览，可保存或分享文件后打开',
    '無法內嵌預覽，可儲存或分享檔案後開啟',
    '保存または共有してファイルを開いてください',
  ],
  'previewHostUpdate': [
    'Update AgentKib on this computer to preview this document',
    '请更新电脑端 AgentKib 后预览此文档',
    '請更新電腦端 AgentKib 後預覽此文件',
    'この文書を表示するにはコンピュータの AgentKib を更新してください',
  ],
  'saveFile': ['Save file', '保存文件', '儲存檔案', 'ファイルを保存'],
  'shareFile': ['Share file', '分享文件', '分享檔案', 'ファイルを共有'],
  'largeFile': [
    'This file exceeds the 64 MiB mobile download limit',
    '文件超过移动端 64 MiB 下载上限',
    '檔案超過行動端 64 MiB 下載上限',
    'モバイルのダウンロード上限 64 MiB を超えています',
  ],
  'coverage': ['Search coverage', '搜索覆盖', '搜尋涵蓋範圍', '検索対象'],
  'ready': ['Ready', '已就绪', '已就緒', '準備完了'],
  'building': ['Indexing', '构建中', '建立中', '索引作成中'],
  'partial': ['Partial', '部分覆盖', '部分涵蓋', '一部のみ'],
  'stale': ['Outdated', '已过期', '已過期', '古い内容'],
  'unavailable': ['Unavailable', '不可用', '無法使用', '利用不可'],
  'indexOff': [
    'History search is disabled on this computer',
    '此电脑已关闭历史搜索',
    '此電腦已關閉歷史搜尋',
    'このコンピュータの履歴検索は無効です',
  ],
  'indexBudget': [
    'The search index has reached its storage limit',
    '搜索索引已达到空间上限',
    '搜尋索引已達到空間上限',
    '検索インデックスが容量上限に達しました',
  ],
  'limited': [
    'Results are limited. Narrow your search',
    '结果已限制，请缩小搜索范围',
    '結果已受限，請縮小搜尋範圍',
    '結果が制限されています。条件を絞り込んでください',
  ],
  'user': ['User', '用户消息', '使用者訊息', 'ユーザー'],
  'assistant': ['Assistant', '助手消息', '助理訊息', 'アシスタント'],
  'tool-input': ['Tool input', '工具输入', '工具輸入', 'ツール入力'],
  'tool-output': ['Tool output', '工具输出', '工具輸出', 'ツール出力'],
  'includeArchived': ['Include archived', '包含归档会话', '包含封存會話', 'アーカイブを含める'],
  'before': ['Previous record', '上一条记录', '上一筆記錄', '前の記録'],
  'after': ['Next record', '下一条记录', '下一筆記錄', '次の記録'],
  'selectText': [
    'Select the source text to reference (up to 8 KiB)',
    '选择要引用的原文（最多 8 KiB）',
    '選取要引用的原文（最多 8 KiB）',
    '参照する原文を選択してください（最大 8 KiB）',
  ],
  'selectAll': ['Select all', '全选', '全選', 'すべて選択'],
  'invalidReference': [
    'Select a non-empty range of at most 8 KiB. The source must still match',
    '请选择不超过 8 KiB 的非空原文，来源必须仍然匹配',
    '請選取不超過 8 KiB 的非空原文，來源必須仍然相符',
    '8 KiB 以下の空でない範囲を選択してください。原文の一致も必要です',
  ],
  'backResults': ['Back to results', '返回搜索结果', '返回搜尋結果', '検索結果に戻る'],
};
