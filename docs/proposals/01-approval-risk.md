# 方案 1：审批的一句话说明与风险等级

> 状态：方案，未实施。画面 9.1、9.2（以及 2.1、2.2、3.1、7.1、7.2 里的高风险卡片）。需要：P。实施前需单独授权。

## 目标

每条审批都带上 Agent 给出的一句话说明，以及电脑判定的风险等级。App 只显示电脑给出的结果：低、中风险用灰色标签，高风险用红色标签加一行原因。高风险请求只能在 App 内经面容 ID 验证（方案 4）后以「仅本次」允许。

## 现状

- 审批的线上类型没有风险或说明字段（agentkib `packages/web-client/src/index.ts:155–185`）。现有可用的原始信号：
  - Claude：`context` 原样带出 CLI 的 `description`、`title`、`display_name`、`decision_reason_type` 等字段（`packages/backend/src/claude-managed-runner.ts:36–54`）；Bash 工具输入里的 `input.description` 是 Agent 自己写的命令说明。
  - Codex：`requestContext.reason`，只下发给有 `extendedApproval` 的设备（`managed-codex-state.ts:816–825`，`apps/desktop/electron/main/web/service.ts:3557–3558`）。`commandActions` 在白名单里，但没有输出（`managed-codex-state.ts:716`）。`additionalPermissions`、`networkApprovalContext`、`grantRoot` 能直接说明请求要越出沙箱或联网。
- App 的 `ApprovalCard` 已预留 `explanation`、`risk` 两个可选参数，默认不显示（`lib/ui/approval_card.dart:138–145`）。发出决定前，客户端会把整条审批 JSON 和最新 live 比对，有变化就不发送（`packages/agentkib_client/lib/src/client.dart:1429–1437`）。

## 方案

### 主机协议

`Approval` 增加两个可选字段 `assessment` 和 `digest`：

```json
{
  "requestId": 12,
  "turnId": "turn-1",
  "method": "item/commandExecution/requestApproval",
  "command": "rm -rf build && flutter build ios --release",
  "cwd": "/Users/synthetic/dev/agentkib-flutter",
  "assessment": {
    "version": 1,
    "level": "high",
    "reasons": ["delete-files"],
    "summary": {
      "text": "删除工作区内的 build 目录，然后重新打包 iOS Release",
      "source": "agent"
    },
    "allowedScopes": ["once"]
  },
  "digest": "sha256:3f0c…"
}
```

- `level`：取值 `low`、`medium` 或 `high`。App 遇到不认识的值时按 `high` 处理。
- `reasons`：原因代码，四种语言的文案由 App 提供。不认识的代码不显示原因，只显示等级。

  | 代码 | 文案 |
  | --- | --- |
  | `delete-files` | 会删除文件 |
  | `network` | 会联网 |
  | `install-dependencies` | 会安装依赖 |
  | `outside-workspace` | 会访问工作区外的路径 |
  | `git-push` | 会推送到远程仓库 |
  | `privilege` | 需要管理员权限 |
  | `sandbox-escalation` | 要求扩大沙箱权限 |
  | `modify-files` | 修改文件 |
  | `read-only` | 只读取文件 |
  | `test` | 只运行测试，不修改文件 |
  | `unrecognized` | 未识别的命令 |
- `summary`：一句话说明。`source` 为 `agent` 时取自 Agent 自己的说明：Claude 用 `input.description` 或权限请求的 `description`，Codex 用 `reason`。主机只做截断（单行、最多 120 字符，去掉控制字符和双向文本控制符），不改写；没有说明时省略。
- `allowedScopes`：电脑允许的授权范围。高风险固定为 `["once"]`，主机同时从 `decisionOptions` 里去掉更大范围的选项。
- `digest`：对按设备投影后的审批 JSON（不含 `digest` 本身）做规范化后的 SHA-256。锁屏操作（方案 5）和面容 ID 签名（方案 4）用它确认「看到的就是要批的那一条」。

主机在 `/info.capabilities.approvalAssessment: 1` 里声明支持。Codex 托管、Codex 跟随、Claude 托管、ACP 四个审批来源都要输出 `assessment`；某条请求无法判定时按下文的默认规则给出等级，不能省略。

### 主机的判定规则

规则写在主机代码里，按 Agent 和请求类型判定，多段时取最高等级。Agent 的说明只用于显示，不参与判定：说明出自模型，可能被仓库内容诱导写错。

**命令**：按 shell 语法拆开 `&&`、`||`、`;`、管道、子 shell、`bash -c`、`xargs`、`env` 和重定向，逐段判定。

- 高风险：
  - 删除：`rm`、`rmdir`、`unlink`、`find -delete`、`git clean`、`git reset --hard`、`dd`、`truncate`，以及 `mv` 到工作区外。
  - 联网：`curl`、`wget`、`ssh`、`scp`、`rsync`、`nc`。
  - 安装依赖：包管理器的安装类子命令，如 `npm|pnpm|yarn install|add`、`pip install`、`brew install`、`flutter pub get|add`。
  - `git push`。
  - 提权：`sudo`、`su`、`doas`。
  - 路径参数或重定向目标解析到工作区外。
  - Codex 请求带 `additionalPermissions`、`networkApprovalContext`，或 `grantRoot` 在工作区外。
- 低风险：命令在只读、测试、静态检查的白名单里，例如 `ls`、`cat`、`rg`、`grep`、`git status|diff|log|show`、`flutter test|analyze`、`dart test|analyze`、`npm|pnpm|yarn test`、`pytest`、`go test|vet`、`cargo test|check|clippy`；同时所有路径都在工作区内，且没有写入重定向。Codex 的 `commandActions` 全为 read、listFiles 或 search 时也算低风险。
- 中风险：其余已识别、会写入工作区的命令；未识别的可执行文件也归为中风险（见「需要决定」1）。

**文件改动**（Codex `fileChange`，Claude `Edit`、`Write`、`MultiEdit`、`NotebookEdit`）：修改工作区内的文件为中风险（`modify-files`）；包含删除，或任一路径在工作区外，为高风险。

**Claude 的其他工具**：`Read`、`Glob`、`Grep`、`LS` 在工作区内为低风险；`WebFetch`、`WebSearch` 为高风险（`network`）；MCP 工具为中风险（见「需要决定」1）。

**ACP**（`session/request_permission`）：按 `toolCall.kind` 映射。read、search、think 为低风险；edit、move 为中风险；delete、fetch 为高风险；execute 带命令时走命令规则，否则为中风险。

### 主机的强制约束

- 高风险请求有三条约束：
  - 只接受 once 范围的决定，其他范围返回 `scope_not_allowed`（`not-dispatched`）。
  - 不会被自动允许规则匹配（方案 3）。
  - 不能经锁屏操作批准（方案 5），这一点最终由方案 4 的电脑核验保证。
- 决定请求可以带 `expectedDigest`，与当前审批不符时返回 `approval_changed`（`not-dispatched`）。

### 后端、生产依赖、iOS 原生

无。

### App

- 新组件 `RiskTag`：低、中风险为灰色（盾牌或文件图标），高风险为红色；文字取自原因代码，带语义标签。
- `ApprovalCard` 的三处改动，对应 9.1 的三个标注：
  - 副标题改为「说明 · 时间」（①）；没有说明时保持现状。
  - 工作目录行左侧加风险标签（②）。
  - 高风险的主按钮改为「验证并允许」（③），打开 9.2，依赖方案 4。
- 9.2 高风险弹层，从上到下：
  - 红色横幅「高风险：原因」。
  - 命令。
  - 说明与工作目录。
  - 可展开的完整请求。
  - 授权范围，只能选「仅本次」，附锁定说明。
  - 底部「拒绝」和「使用面容 ID 允许」。
- 2.2 审批详情弹层：按 `allowedScopes` 过滤可选范围；没有 `assessment` 时行为不变。
- 9.3 文件改动审批的内联差异不依赖本方案。Codex 托管会话的审批里已经带了 `changes[].diff`（`managed-codex-state.ts:1075–1089`），Claude `Edit` 的输入里有改前和改后的内容。这些差异只有片段、没有文件头，阶段 5 的 `parseUnifiedDiff` 需要增加一个按片段解析的入口。

## 与现有约束的关系

| 约束 | 做法 |
| --- | --- |
| 能力门控来自电脑 | 等级、原因、可选范围都由电脑给出，App 不在本地推断风险。旧电脑没有 `assessment` 时不显示标签，审批卡保持「允许一次」 |
| 结果未知不自动重放 | 决定仍走现有控制路径。`expectedDigest` 只会让过期的决定在电脑上明确失败（`not-dispatched`），不引入任何重试 |
| 账号与电脑身份分离 | 只涉及电脑协议 |
| 高风险必须在 App 内验证 | 高风险只能「仅本次」，主机拒绝更大范围；App 的主按钮改为验证流程（方案 4） |

## 失败与降级

- 电脑没有声明 `approvalAssessment`：界面与现在一致。
- 电脑声明了支持，但某条审批缺少 `assessment`：当作协议错误，卡片显示「电脑没有给出风险等级」，并按高风险处理（必须打开弹层并验证）。
- 说明为空或过长：不显示或截断。命令始终完整显示（`approvalSummary` 不变）。
- 主机返回 `scope_not_allowed` 或 `approval_changed`：按 `not-dispatched` 提示，卡片刷新为最新的审批。

## 合成 fixture 与验证

- 主机：
  - 判定规则的表驱动单测：上面每类命令各有正反例，另覆盖复合命令、引号与转义、工作区内外的路径和符号链接。
  - 每个审批来源都输出 `assessment` 的测试。
  - `scope_not_allowed` 与 `expectedDigest` 的控制测试。
  - 同步更新 Web 客户端的类型和测试。
- 本仓库：
  - `remote.json` 增加五条样例：
    - 高风险命令 `rm -rf build && flutter build ios --release`（`delete-files`）。
    - 低风险的测试命令。
    - 中风险的文件改动，带 `changes[].diff`。
    - 缺少 `assessment` 的审批。
    - 未知 `level` 的审批。
  - `manifest.json` 的 `sourceCommit` 改为对应的主机提交。
- App：
  - `RiskTag` 在浅色、深色下的显示和语义标签。
  - 三种等级下卡片的按钮与可选范围。
  - 未知等级按高风险处理。
  - `allowedScopes` 过滤。
  - 截图对照 9.1、9.2。

## 工作量

| 部分 | 人日 |
| --- | --- |
| 主机：判定规则与测试 | 2 |
| 主机：接入各审批来源、控制约束 | 1 |
| App | 2–2.5 |
| fixture | 0.5 |
| **合计** | **5.5–6** |

建议与方案 4 放在同一里程碑上线，避免出现「有高风险标签，却没有验证流程」的中间状态。

## 需要决定

1. 三类请求的风险等级：
   - 未识别的命令：中风险（推荐：必须打开 App 处理，但不要求面容 ID），还是高风险。
   - MCP 工具：同样在中、高之间选（推荐中风险）。
   - `WebFetch`、`WebSearch`：是否按「联网」算高风险（推荐是，与 brief 一致）。
2. 一句话说明只用 Agent 给出的（推荐），还是允许主机按命令生成模板说明（如「读取 3 个文件」）。
