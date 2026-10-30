# 方案 2：目录里的会话运行状态

> 状态：方案，未实施。画面 2.1 的「进行中」「最近完成」、4.1 列表的状态标签，同时为方案 6 提供数据。需要：P。实施前需单独授权。

## 目标

目录里的每个会话行都带上运行状态。App 不必逐个拉取 live，就能知道哪些会话在等你、在运行、刚完成或失败了。

## 现状

- **主机从不发出 `pendingInteraction`**：目录行类型 `ConversationSessionSummary` 声明了这个字段（agentkib `packages/web-client/src/index.ts:35–65`），但主机没有任何地方写入它，全仓库只有类型声明和读取方。
  - App 的待处理页只跟随这个字段为真的会话（`lib/inbox/inbox_controller.dart:108–116`）。
  - 会话列表和搜索结果的「等待审批」标签也只看这个字段（`lib/conversations/catalog_screen.dart:402`、`lib/search/search_screen.dart:365`）。
  - 因此连接真实电脑时，待处理页很可能看不到审批和提问。合成 fixture 和测试数据里有这个字段，所以阶段 3 的验收没有发现。
- 托管会话行的 `updated_at` 等于创建时间（`packages/backend/src/web-read.ts:2985`、`claude-managed-read.ts:2415`），按更新时间排序的列表在真实电脑上并不准。
- live 状态里有 `status`、`activity`、`lastOutcome`，但结果字段不完整：
  - `lastOutcome` 只有 Claude 会发，取值为 "succeeded" 或 "cancelled"；类型里只声明了 "cancelled"（web-client `index.ts:211`）。
  - Codex 本轮结束后直接回到 idle，没有记下完成、失败还是中断（`managed-codex-state.ts:179–194`）。
- 目录变化的通知方式：`SessionStreamHub` 每 2 秒比对一次目录 JSON，有变化就发 `catalog-invalidated`（`session-stream.ts:84、294、312`；`service.ts:4941`），App 收到后重新读整个目录。
- 托管会话的快照每个事件都会保存，给目录加状态的成本很低。跟随模式和未托管的会话要保持实时连接才能知道状态。

## 方案

### 主机协议

目录行增加以下可选字段，只对能确定状态的会话输出，其余省略：

```json
{
  "id": "s1",
  "updated_at": "2026-10-15T06:31:00Z",
  "pendingInteraction": true,
  "run": {
    "status": "running",
    "turnId": "turn-9",
    "startedAt": "2026-10-15T06:29:48Z",
    "activity": { "kind": "command", "text": "flutter test" },
    "contextPercent": 42
  },
  "lastTurn": {
    "turnId": "turn-8",
    "outcome": "failed",
    "endedAt": "2026-10-15T05:30:00Z",
    "changedFiles": 4
  }
}
```

- `pendingInteraction`：有未处理的审批或提问时为 true，没有时为 false。凡是能读到 live 的会话都要输出。
- `run.status`：与 live 的 `status` 使用同一组取值（running、starting、waiting-approval、waiting-input、idle、outcome-unknown 等）。
- `run.activity`：当前步骤。
  - 命令：只给可执行文件和子命令，最多 80 字符。
  - 编辑：给文件名。
  - 压缩上下文：给 `compacting`。
- `run.contextPercent`：来自 live 的 `usage`。
- `lastTurn.outcome`：取值 `succeeded`、`failed`、`cancelled` 或 `interrupted`。
- `lastTurn.changedFiles`：本轮文件改动工具调用涉及的文件数，拿不到时省略。
- `updated_at`：改为最后一条事件或最后一次状态变化的时间。
- live 的 `lastOutcome` 扩展为同样的取值；Codex 在 `turn/completed` 时按 `turn.status`（completed、failed、interrupted）记录结果。
- 主机在 `/info.capabilities.catalogStatus: 1` 里声明支持。

### 轻量刷新

如果只加字段，每次状态变化都会触发重读整份目录；目录大时，经中继的流量会明显增加。为此增加：

- `GET /api/web/v1/catalog/status`：只返回状态部分，即 `{revision, sessions:[{id, updated_at, pendingInteraction, run, lastTurn}]}`，支持 `If-None-Match`。
- SSE 新事件 `catalog-status`：`{revision, changed:[…格式同上…], removed:[ids]}`。
- `catalog-invalidated` 仍保留：标题、归档等目录结构有变化时照常发送。
- 权限与现在读取目录相同（`read`），并按设备能看到的工作区过滤。

### 后端、生产依赖、iOS 原生

无。

### App

- 待处理页：电脑声明了 `catalogStatus` 时用新字段；没有声明时保留现在的逻辑。2026-10-19 起，现在的逻辑在目录缺少 `pendingInteraction` 时检查最新 6 个可读会话的实时状态（见 UI_DIRECTION「待处理首页」），主机补上标记后自动回到只跟随被标记的会话。
- 首页「进行中」：列出 `run.status` 为 running 或 starting 的会话，按 `startedAt` 从新到旧排列；每行显示当前步骤、已用时间（本地计时）和上下文用量。
- 首页「最近完成」：列出 `lastTurn.endedAt` 在 24 小时内的会话（时间窗见「需要决定」）。
  - 成功：显示「已完成」和文件数。
  - 失败：显示红色的「失败」。
  - 不显示设计稿里「测试未通过」这类解释，电脑不提供这类信息。
- 会话列表和搜索结果的状态标签改用 `run` 与 `pendingInteraction`。
- `outcome-unknown` 显示为「待核对」，与现有的待核对卡片一致。

## 与现有约束的关系

| 约束 | 做法 |
| --- | --- |
| 能力门控来自电脑 | 状态只用电脑给的字段。电脑没有声明时，首页不显示「进行中」「最近完成」，也不通过逐个读取 live 来推断 |
| 结果未知不自动重放 | 只新增读取接口；`outcome-unknown` 只提示用户核对 |
| 账号与电脑身份分离 | 只涉及电脑协议 |
| 高风险必须在 App 内验证 | 不涉及 |

## 失败与降级

- 状态接口读取失败：沿用上一次的结果，在区块标题旁显示「状态可能不是最新」；下拉刷新时重新读取。
- 跟随模式和未托管的会话没有 `run`：只出现在会话列表里，不进入「进行中」。
- 本机与电脑的时钟有偏差：已用时间按 `startedAt` 和本机时钟计算。偏差超过 1 分钟时，用 SSE 收到的时间校正，校正只影响显示。

## 合成 fixture 与验证

- 主机：
  - 各执行模式输出这些字段的测试。
  - Codex 的三种结束状态。
  - `updated_at` 的取值。
  - `catalog/status` 的 ETag 和 SSE `catalog-status` 事件。
  - 按设备可见工作区过滤。
- `remote.json` 增加以下样例：
  - 目录行：
    - 运行中，带 activity 和上下文用量。
    - 等待审批。
    - 等待输入。
    - 刚成功。
    - 刚失败。
    - 已取消。
    - `outcome-unknown`。
    - 跟随模式、没有 `run`。
    - 没有 `pendingInteraction` 的旧格式。
  - 一条 `catalog-status` 事件。
- App：
  - 首页三个区块是否出现，以及排序。
  - 列表标签。
  - 旧电脑上的回退逻辑。
  - 状态事件的合并。
  - 截图对照 2.1。

## 工作量

| 部分 | 人日 |
| --- | --- |
| 主机：新字段与 Codex 结束状态 | 1.5 |
| 主机：状态接口与事件 | 1 |
| 主机：测试 | 0.5 |
| App | 2–2.5 |
| fixture | 0.5 |
| **合计** | **5.5–6** |

## 需要决定

1. 「最近完成」的时间窗：24 小时（推荐），还是只显示上次打开 App 之后完成的会话。
2. 是否把 `pendingInteraction` 和 `updated_at` 的修复从本方案中拆出来，先单独做。推荐先单独做：改动小，并且能补上真实电脑上待处理页的缺口。
