// Store screenshots from a synthetic host. Never used by lib/main.dart.
//
// tool/store_shots/run.mjs runs this once per language and device. At each
// screen the app writes `request-<NN>-<name>` into its Documents/store-shots
// directory and waits; the runner takes a full simulator screenshot (status
// bar included, fixed by `simctl status_bar`) and answers with `ack-<NN>`.
//
// The screens and the data follow the store screenshot plan: one small
// project (`pocket-ledger`, `trail-notes`) on the computer `desk-studio`,
// sessions S1–S6, the same in every language except the words.
import 'dart:async';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/account/account_repository.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/project_agent_screen.dart';
import 'package:agentkib_remote/core/config.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

import '../test/support/fakes.dart';

const _language = String.fromEnvironment(
  'STORE_SHOTS_LOCALE',
  defaultValue: 'en',
);

/// `iphone` (P1–P6) or `ipad` (T1–T5).
const _set = String.fromEnvironment('STORE_SHOTS_SET', defaultValue: 'iphone');

/// P1–P6 on iPhone; T1–T5 on iPad, where the catalog stays docked beside
/// each screen, so there is no separate catalog shot.
const screens = {
  'iphone': [
    'home',
    'sessions',
    'conversation',
    'approval',
    'files',
    'project-agent',
  ],
  'ipad': ['home', 'conversation', 'approval', 'files', 'project-agent'],
};

Locale _locale(String language) => switch (language) {
  'zh-Hans' => const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
  'zh-Hant' => const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
  'ja' => const Locale('ja'),
  _ => const Locale('en'),
};

/// The words of the synthetic project in one language. Paths, commands and
/// names stay in English.
class _Copy {
  const _Copy({
    required this.titles,
    required this.exportAsk,
    required this.exportReply,
    required this.question,
    required this.options,
    required this.summaryAsk,
    required this.summaryReply,
    required this.roles,
  });

  /// S1–S6.
  final List<String> titles;
  final String exportAsk, exportReply, question, summaryAsk, summaryReply;
  final List<String> options, roles;
}

const _copies = {
  'zh-Hans': _Copy(
    titles: [
      '修复 CSV 账单导出时区偏移',
      '补齐对账页面筛选交互',
      'v1.2 发布前检查与收尾',
      '核对月度汇总接口精度',
      '整理账单列表空状态样式',
      '给游记目录加上按年份分组',
    ],
    exportAsk: '导出 11 月账单 CSV 时，跨午夜记录少了一天，帮我定位并补测试。',
    exportReply:
        '已在 `src/export/csv_formatter.py` 中统一按本地时区格式化日期，并在 `tests/test_csv_export.py` 补充了跨日用例。接下来运行单元测试核对结果。',
    question: '默认按哪个日期筛选对账记录？',
    options: ['按交易日期（推荐）', '按入账日期'],
    summaryAsk: '月度汇总的金额偶尔差一分钱，帮我查一下精度问题。',
    summaryReply: '已将月度汇总的累加改为 `Decimal`，12 项精度测试全部通过。接下来可以顺手核对导出层的舍入方式。',
    roles: ['接口与测试', '界面与样式'],
  ),
  'zh-Hant': _Copy(
    titles: [
      '修正 CSV 帳單匯出的時區偏移',
      '補齊對帳頁面的篩選互動',
      'v1.2 發佈前檢查與收尾',
      '核對月度彙總 API 精度',
      '整理帳單列表空狀態樣式',
      '為遊記目錄加上按年份分組',
    ],
    exportAsk: '匯出 11 月帳單 CSV 時，跨午夜的紀錄少了一天，幫我找出原因並補上測試。',
    exportReply:
        '已在 `src/export/csv_formatter.py` 統一按本地時區格式化日期，並在 `tests/test_csv_export.py` 補上跨日的測試案例。接下來執行單元測試核對結果。',
    question: '預設按哪個日期篩選對帳紀錄？',
    options: ['按交易日期（推薦）', '按入帳日期'],
    summaryAsk: '月度彙總的金額偶爾差一分錢，幫我查一下精度問題。',
    summaryReply: '已將月度彙總的累加改為 `Decimal`，12 項精度測試全部通過。接下來可以順手核對匯出層的捨入方式。',
    roles: ['API 與測試', '介面與樣式'],
  ),
  'ja': _Copy(
    titles: [
      'CSV 請求書エクスポートのタイムゾーンずれを修正',
      '照合画面のフィルター操作を追加',
      'v1.2 リリース前の確認と仕上げ',
      '月次集計 API の精度を確認',
      '請求一覧の空状態スタイルを調整',
      '旅行記の目次を年ごとにグループ化',
    ],
    exportAsk: '11 月分の請求書 CSV を書き出すと、0 時をまたぐ記録が 1 日ずれます。原因を調べてテストを追加してください。',
    exportReply:
        '`src/export/csv_formatter.py` で日付をローカルタイムゾーンで整形するようにし、`tests/test_csv_export.py` に日付をまたぐケースを追加しました。続いて単体テストを実行して結果を確認します。',
    question: '照合記録は既定でどの日付で絞り込みますか？',
    options: ['取引日（推奨）', '計上日'],
    summaryAsk: '月次集計の合計がときどき端数でずれます。精度の問題を調べてください。',
    summaryReply:
        '月次集計の加算を `Decimal` に変更し、精度テスト 12 件がすべて通りました。次はエクスポート層の丸め方も確認できます。',
    roles: ['API とテスト', 'UI とスタイル'],
  ),
  'en': _Copy(
    titles: [
      'Fix timezone offset in CSV bill export',
      'Add filter controls to reconciliation view',
      'v1.2 pre-release checks and wrap-up',
      'Verify monthly summary rounding',
      'Polish empty state for ledger list',
      'Group travel index by year',
    ],
    exportAsk:
        'Midnight transactions are off by one day in the CSV export. Please fix and add a test.',
    exportReply:
        'Updated date formatting in `src/export/csv_formatter.py` to use the local timezone and added a midnight case in `tests/test_csv_export.py`. Ready to run the test suite.',
    question: 'Which date should reconciliation filter by default?',
    options: ['By transaction date (Recommended)', 'By posting date'],
    summaryAsk:
        'The monthly summary is sometimes off by a cent. Please check the rounding.',
    summaryReply:
        'Switched the monthly summary totals to `Decimal`; all 12 rounding tests pass. Next, the export layer’s rounding could use a check.',
    roles: ['API & Tests', 'UI & Polish'],
  ),
};

const _ledger = 'workspace-ledger', _notes = 'workspace-notes';
const _exportTest = 'pytest tests/test_csv_export.py -q';

/// Fixed local times today, before the 9:41 of the status bar, so every run
/// shows the same "Today 09:40".
String _at(int hour, int minute) {
  final now = DateTime.now();
  return DateTime(
    now.year,
    now.month,
    now.day,
    hour,
    minute,
  ).toUtc().toIso8601String();
}

const _patch =
    '''diff --git a/src/export/csv_formatter.py b/src/export/csv_formatter.py
index 3f2a9c1..8d41b07 100644
--- a/src/export/csv_formatter.py
+++ b/src/export/csv_formatter.py
@@ -1,9 +1,10 @@
 import csv
-from datetime import datetime
+from datetime import datetime, timezone
+from zoneinfo import ZoneInfo
 
 from ledger.models import Entry
 
-DEFAULT_TZ = None
+DEFAULT_TZ = ZoneInfo("UTC")
 
 
@@ -24,7 +24,9 @@ def format_entry_date(ts: datetime, tz: ZoneInfo) -> str:
-    return ts.date().isoformat()
+    local_dt = ts.astimezone(tz)
+    return local_dt.date().isoformat()
 
 
@@ -40,6 +41,14 @@ def write_rows(entries: list[Entry], out, tz: ZoneInfo) -> None:
-    writer = csv.writer(out)
-    for entry in entries:
+    writer = csv.writer(out, lineterminator="\\n")
+    for entry in sorted(entries, key=lambda e: e.timestamp):
+        writer.writerow(
+            [
+                format_entry_date(entry.timestamp, tz),
+                entry.description,
+                f"{entry.amount:.2f}",
+            ]
+        )
diff --git a/tests/test_csv_export.py b/tests/test_csv_export.py
index 51c0e2d..a7b93f4 100644
--- a/tests/test_csv_export.py
+++ b/tests/test_csv_export.py
@@ -30,3 +30,24 @@ def test_exports_header():
     assert lines[0] == "date,description,amount"
+
+
+def test_midnight_entry_keeps_local_date():
+    tz = ZoneInfo("Asia/Shanghai")
+    entry = Entry(
+        timestamp=datetime(2026, 11, 30, 16, 30, tzinfo=ZoneInfo("UTC")),
+        description="Coffee",
+        amount=Decimal("4.50"),
+    )
+    out = io.StringIO()
+    write_rows([entry], out, tz)
+    assert out.getvalue().startswith("2026-12-01,")
+
+
+def test_entries_are_sorted_by_time():
+    tz = ZoneInfo("UTC")
+    late = Entry(datetime(2026, 11, 2, tzinfo=tz), "Late", Decimal("2"))
+    early = Entry(datetime(2026, 11, 1, tzinfo=tz), "Early", Decimal("1"))
+    out = io.StringIO()
+    write_rows([late, early], out, tz)
+    rows = out.getvalue().splitlines()
+    assert [row.split(",")[1] for row in rows] == ["Early", "Late"]
''';

class _ShotsClient extends FakeHostClient {
  _ShotsClient(super.connection, this.copy) {
    identity = Access.fromJson({
      ...identity!.json,
      'taskSummaryVersion': 1,
      'device': {
        ...identity!.device!.json,
        'id': 'phone-shots',
        'name': 'phone-shots',
      },
    });
  }
  final _Copy copy;

  JsonMap _session(
    int index, {
    required String agent,
    required String time,
    String workspace = _ledger,
    String? continuation,
    bool waiting = false,
    JsonMap? orchestration,
  }) => {
    'id': 's${index + 1}',
    'workspace_id': workspace,
    'agent': agent,
    'title': copy.titles[index],
    'availability': 'readable',
    'updated_at': time,
    if (waiting) 'pendingInteraction': true,
    if (continuation != null)
      'continuation': {'status': continuation, 'executionLocation': 'agentkib'},
    'orchestration': ?orchestration,
  };

  @override
  Future<ConversationCatalog> catalog() async => ConversationCatalog.fromJson({
    'workspaces': [
      {
        'id': _ledger,
        'name': 'pocket-ledger',
        'path': '/Users/demo/Projects/pocket-ledger',
      },
      {
        'id': _notes,
        'name': 'trail-notes',
        'path': '/Users/demo/Projects/trail-notes',
      },
    ],
    'sessions': [
      _session(
        0,
        agent: 'codex',
        time: _at(9, 40),
        continuation: 'awaiting-approval',
        waiting: true,
      ),
      _session(
        1,
        agent: 'claude-code',
        time: _at(9, 38),
        continuation: 'waiting-input',
        waiting: true,
      ),
      _session(
        2,
        agent: 'claude-code',
        time: _at(9, 35),
        continuation: 'running',
        orchestration: {'role': 'lead', 'workers': 2},
      ),
      _session(
        3,
        agent: 'codex',
        time: _at(9, 39),
        continuation: 'running',
        orchestration: {'role': 'worker', 'leadId': 's3'},
      ),
      _session(
        4,
        agent: 'codex',
        time: _at(9, 12),
        orchestration: {'role': 'worker', 'leadId': 's3'},
      ),
      _session(5, agent: 'claude-code', time: _at(8, 12), workspace: _notes),
    ],
  });

  JsonMap _task(int index, String agent) => {
    'sessionId': 's${index + 1}',
    'agent': agent,
    'workspaceId': _ledger,
    'time': _at(9, 40 - index),
    'summary': copy.titles[index],
  };

  @override
  Future<TaskSummary?> taskSummary({CancellationToken? cancellation}) async {
    final tasks = {
      TaskKind.pendingApproval: [_task(0, 'codex')],
      TaskKind.pendingAnswer: [_task(1, 'claude-code')],
      TaskKind.running: [_task(2, 'claude-code'), _task(3, 'codex')],
    };
    return TaskSummary.tryFromJson({
      'version': 'store-shots',
      'groups': {
        for (final kind in TaskKind.values)
          kind.name: {
            'count': tasks[kind]?.length ?? 0,
            'entries': tasks[kind] ?? const <JsonMap>[],
          },
      },
      'coverage': {'complete': true, 'sources': <Object?>[]},
    });
  }

  LiveState _live(String sessionId) => LiveState.fromJson({
    ...idleLive().json,
    'sessionId': sessionId,
    ...switch (sessionId) {
      's1' => {
        'status': 'awaiting-approval',
        'turnId': 'turn-export',
        'approvals': [
          {
            'requestId': 'approval-export',
            'turnId': 'turn-export',
            'method': 'item/commandExecution/requestApproval',
            'supported': true,
            'command': _exportTest,
            'availableDecisions': ['accept', 'decline'],
          },
        ],
      },
      's2' => {
        'status': 'waiting-input',
        'turnId': 'turn-filter',
        'questions': [
          {
            'requestId': 'question-filter',
            'turnId': 'turn-filter',
            'method': 'claude/AskUserQuestion',
            'supported': true,
            'questions': [
              {
                'id': 'filter-date',
                'question': copy.question,
                'options': [
                  for (final label in copy.options) {'label': label},
                ],
              },
            ],
          },
        ],
      },
      's3' || 's4' => {'status': 'running', 'turnId': 'turn-$sessionId'},
      _ => const <String, Object?>{},
    },
  });

  @override
  Future<LiveState> live(String sessionId) async => _live(sessionId);

  @override
  Future<ConversationEventPage> events(
    String sessionId, {
    String? cursor,
  }) async => ConversationEventPage.fromJson({
    'events': switch (sessionId) {
      's1' => [
        {'id': 'export-ask', 'kind': 'user-message', 'content': copy.exportAsk},
        {
          'id': 'export-reply',
          'kind': 'agent-message',
          'content': copy.exportReply,
        },
      ],
      's4' => [
        {
          'id': 'summary-ask',
          'kind': 'user-message',
          'content': copy.summaryAsk,
        },
        {
          'id': 'summary-read',
          'kind': 'tool-call',
          'tool_name': 'Read',
          'tool_status': 'completed',
          'content': 'src/summary/monthly.py',
        },
        {
          'id': 'summary-test',
          'kind': 'tool-call',
          'tool_name': 'exec_command',
          'tool_status': 'completed',
          'content': 'pytest tests/test_summary.py -q\n12 passed in 0.42s',
        },
        {
          'id': 'summary-reply',
          'kind': 'agent-message',
          'content': copy.summaryReply,
        },
      ],
      _ => <Object?>[],
    },
    'next_cursor': null,
  });

  @override
  Stream<ConversationUpdate> watchSession(String sessionId) async* {
    if (sessionId.isNotEmpty) {
      yield ConversationUpdate(
        state: ConversationState(
          sessionId: sessionId,
          live: _live(sessionId),
          ready: true,
        ),
        event: const HostEvent(type: 'session-ready'),
      );
    }
    yield* updates.stream;
  }

  @override
  Future<ProjectAgentStatus> projectAgent(String sessionId) async =>
      ProjectAgentStatus.fromJson({
        'capable': true,
        'lead': {
          'sessionId': sessionId,
          'paused': false,
          'reason': null,
          'scope': {
            'workspaceIds': [_ledger],
            'policies': ['workspace-write-on-request'],
            'maxLanes': 4,
            'maxAutoTurns': 25,
            'approvals': ['command'],
            'answers': false,
            'stallMinutes': 10,
          },
          'pendingReports': 0,
          'workers': [
            for (final (index, name, status, minute) in [
              (3, 'worker-api', 'running', 39),
              (4, 'worker-ui', 'idle', 12),
            ])
              {
                'name': name,
                'sessionId': 's${index + 1}',
                'status': status,
                'title': copy.titles[index],
                'lastReportAt': _at(9, minute),
                'role': {
                  'label': copy.roles[index - 3],
                  'description': '',
                  'updatedBy': 'user',
                  'updatedAt': _at(8, 0),
                },
              },
          ],
        },
      });

  @override
  Future<List<WorkspaceSummary>> fileWorkspaces() async => [
    WorkspaceSummary.fromJson({
      'id': _ledger,
      'name': 'pocket-ledger',
      'path': '/Users/demo/Projects/pocket-ledger',
    }),
  ];

  @override
  Future<GitDiff?> diff(
    String workspaceId, {
    String kind = 'worktree',
    String? oid,
    String? path,
    bool includeContext = false,
  }) async => GitDiff.fromJson({
    'patch': path == null
        ? _patch
        : _patch
              .split(RegExp(r'(?=^diff --git )', multiLine: true))
              .firstWhere((file) => file.contains(' b/$path\n')),
    'truncated': false,
  });
}

/// Lets reads and transitions finish. A screen that still animates after
/// ten seconds is captured anyway, and said so; `run.mjs --check` then shows
/// whether its pixels repeat.
Future<void> _settle(WidgetTester tester) async {
  try {
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 10),
    );
  } on FlutterError {
    debugPrint('store shots: the screen still animates');
  }
}

Future<void> _capture(WidgetTester tester, int index, String name) async {
  await _settle(tester);
  // Native glass finishes its own transitions after Flutter settles.
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 1500)),
  );
  await tester.pump();
  final number = (index + 1).toString().padLeft(2, '0');
  await tester.runAsync(() async {
    final directory = Directory(
      '${(await getApplicationDocumentsDirectory()).path}/store-shots',
    );
    await directory.create(recursive: true);
    final ack = File('${directory.path}/ack-$number');
    if (await ack.exists()) await ack.delete();
    await File('${directory.path}/request-$number-$name').writeAsString(name);
    final deadline = DateTime.now().add(const Duration(minutes: 5));
    while (!await ack.exists()) {
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('No screenshot taken for $number-$name');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  });
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('store screenshots ($_set, $_language)', (tester) async {
    final copy = _copies[_language] ?? _copies['en']!;
    final secrets = MemorySecrets();
    final host = HostRepository(
      secrets,
      clientFactory: (connection, _, _) => _ShotsClient(connection, copy),
    );
    await host.connect('https://shots.example.test', name: 'desk-studio');
    final account = AccountRepository(
      config: AppConfig.environment(),
      store: secrets,
      client: MockClient(
        (_) async => http.Response('{"error":"native_auth_unavailable"}', 503),
      ),
    );
    // Still status rings, so every run captures the same pixels.
    final preferences = Preferences()
      ..theme = ThemeMode.light
      ..reduceMotion = true
      ..locale = _locale(_language);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          accountProvider.overrideWith((ref) => account),
          hostProvider.overrideWith((ref) => host),
          preferencesProvider.overrideWith((ref) => preferences),
        ],
        child: const AgentKibApp(),
      ),
    );
    await _settle(tester);
    GoRouter router() =>
        GoRouter.of(tester.element(find.byType(Navigator).first));

    for (final (index, name) in screens[_set]!.indexed) {
      switch (name) {
        case 'home':
          router().go('/inbox');
        case 'sessions':
          router().go('/sessions');
        case 'conversation':
          router().go('/conversation/s4');
        case 'approval':
          router().go('/conversation/s1');
        case 'files':
          // The change list, then the first file's diff.
          router().go('/workspace/$_ledger/files');
          await _settle(tester);
          await tester.tap(find.byKey(const ValueKey('diff-file:0')));
        case 'project-agent':
          // As the conversation menu opens it, so an iPad keeps the catalog.
          router().go('/conversation/s3');
          await _settle(tester);
          final controller = ConversationController(
            host,
            host.catalog!.sessions.firstWhere((row) => row.id == 's3'),
          );
          await controller.initialize();
          unawaited(
            Navigator.of(tester.element(find.byType(ConversationScreen))).push(
              MaterialPageRoute<void>(
                builder: (_) => ProjectAgentScreen(controller: controller),
              ),
            ),
          );
      }
      await _capture(tester, index, name);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
