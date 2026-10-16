# 方案 3：自动允许规则与审批记录

> 状态：方案，未实施。画面 9.4、9.5，入口在 6.2 电脑详情和 11.2。需要：P。实施前需单独授权。

## 目标

- 9.4：按工作区列出电脑上的自动允许规则和本会话的临时授权，显示上次使用时间和次数，可以撤销，撤销后立即生效。
- 9.5：查看一台电脑上的所有审批决定：谁决定的、在哪里决定的、怎样决定的（面容 ID、锁屏、规则自动、电脑上），可按决定类型筛选。
- 规则和记录都保存在电脑上，所有配对设备看到的是同一份。

## 现状

- 「本会话」「始终」目前只是把 Agent 原生的决定转交出去（`managed-codex-state.ts:940–975`）：
  - Codex 的 `acceptForSession` 保存在会话内存里。
  - `acceptWithExecpolicyAmendment` 和 `applyNetworkPolicyAmendment` 写进 Codex 自己的规则文件。
  - 主机既不读也不写这些规则。
- Claude 只发 allow 或 deny（`claude-managed-runner.ts:343–369`），没有「始终允许」。设置文件里的 `permissions` 只以脱敏摘要显示（`packages/backend/src/claude-settings.ts`）。
- 主机没有可用的审批记录：
  - 执行台账 `managed_commands` 只记请求 ID、会话、指纹、阶段、结果和设备（`managed-ledger.ts:54–70`），没有时间和决定值，也没有保留期限。
  - 控制回执 `GET requests/:uuid` 只返回发起设备自己的请求。
  - 现有的 `audit_events` 表（`packages/backend/src/sql.ts:41`）只用于变更集，审批不写入。
- 设计里的「上次使用 · 共 18 次」和「规则自动允许」记录，都要求电脑自己执行规则、知道每一次匹配。Agent 的原生规则在 Agent 内部直接放行，电脑看不到，这两点都做不到。

## 方案

### 规则由主机保存和执行

主机在自己的数据目录里保存 AgentKib 规则。托管会话收到审批时，主机先匹配规则；匹配上就以「仅本次」的原生决定回复 Agent，并写一条审批记录。

```json
{
  "id": "rule-7",
  "scope": "workspace",
  "workspace": { "id": "w1", "name": "agentkib-flutter" },
  "agent": "codex",
  "matcher": { "kind": "command-prefix", "argv": ["flutter", "test"] },
  "display": "flutter test",
  "createdAt": "2026-10-14T09:00:00Z",
  "createdBy": { "deviceId": "device-fixture", "name": "测试手机" },
  "lastUsedAt": "2026-10-15T06:20:00Z",
  "useCount": 18
}
```

- `scope`：
  - `workspace`：始终允许，限一个工作区。
  - `session`：本会话允许，会话结束、归档或电脑重启后失效。
  - 不提供跨工作区的全局规则。
- `matcher` 有三种：
  - `command-prefix`：按 argv 前缀精确匹配；复合命令、管道、重定向、子 shell 一律不匹配。
  - `tool`：Claude 的工具名，如 `Read`，只匹配工作区内的路径。
  - `file-change`：工作区内的修改，不含删除。
- 规则只匹配主机判定为低风险或中风险的请求，高风险从不匹配（方案 1）。规则只对托管会话生效。

**创建规则**：审批增加 `ruleSuggestions` 字段，由主机给出可选的规则：

```json
"ruleSuggestions": [
  { "id": "s-session", "scope": "session", "display": "flutter test" },
  { "id": "s-workspace", "scope": "workspace", "display": "flutter test" }
]
```

1. 用户在 2.2 弹层选「本会话」或「始终」，App 发出的批准请求带上 `ruleSuggestionId`；这一步需要 `extendedApproval`。
2. 主机校验这条建议属于当前审批。
3. 主机先以「仅本次」放行，再保存规则。

Agent 原生的「本会话」「始终」选项不再下发给远程设备，电脑本机界面不变。这样不会出现 App 看不到、也撤销不了的规则（见「需要决定」1）。

### 接口

| 接口 | 说明 | 权限 |
| --- | --- | --- |
| `GET /api/web/v1/approval-rules` | 返回 `{revision, rules:[…]}`，按设备能看到的工作区过滤 | `approve` |
| `POST /api/web/v1/approval-rules/revoke` | 正文 `{ruleId, expectedRevision}`；按控制请求格式发送（请求 ID、协议头、CSRF），可查回执 | `approve` |
| `GET /api/web/v1/approval-log?cursor&limit&decision&deviceId` | 按时间倒序分页 | `approve` |
| SSE `approval-rules-changed` | 事件内容 `{revision}` | `read` |

- 主机在 `/info.capabilities` 里声明 `approvalRules: 1`、`approvalLog: 1`。
- `/access.device` 不新增标志，沿用 `approve` 和 `extendedApproval`：撤销会收窄权限，只要求 `approve`；创建要求 `extendedApproval`。

### 审批记录

每个决定落定时，主机写一条记录，存在主机数据目录下的 SQLite 里：

```json
{
  "id": "log-31",
  "at": "2026-10-15T06:32:00Z",
  "session": { "id": "s1", "title": "重构导航与输入", "agent": "codex" },
  "workspace": { "id": "w1", "name": "agentkib-flutter" },
  "summary": "rm -rf build && flutter build ios --release",
  "risk": "high",
  "decision": "allowed-once",
  "actor": { "kind": "device", "deviceId": "device-fixture", "name": "测试手机" },
  "channel": "app-sheet",
  "verification": { "kind": "device-key", "verified": true },
  "ruleId": null,
  "outcome": "dispatched"
}
```

- `decision`：allowed-once、allowed-session、allowed-workspace、denied、auto-allowed（规则放行）、expired（本轮结束时仍未决定）、cancelled。
- `actor.kind`：
  - device：远程设备。
  - rule：规则。
  - desktop：电脑本机界面。
  - agent：Agent 原生规则放行、且电脑恰好观察到的情况，通常没有。
- `channel`：app-card、app-sheet、notification、desktop、rule。远程设备在决定请求里上报 `channel`，属于设备自报；只有 `verification`（方案 4 的电脑核验）由电脑确认。
- `summary`：命令或文件列表，最多 500 字符；常见的密钥格式（`token=`、`Authorization:`、私钥头、云厂商密钥前缀）打码。
- 保留 90 天或 5,000 条，以先到者为准（见「需要决定」2）。

### 后端、生产依赖、iOS 原生

无。

### App

- 9.4：
  - 规则按工作区分组，每行显示命令、范围、上次使用时间、次数和「撤销」。
  - 「本会话临时授权」单独一组。
  - 底部是说明文字。
  - 撤销后立即重新读取列表。
- 9.5：
  - 按日期分组的时间线，每条显示图标、风险标签、命令、渠道与验证方式、会话与 Agent。
  - 电脑选择器（每台电脑分别查询）和决定类型筛选。
- 入口：6.2 电脑详情的「自动允许规则」，以及 11.2 每台电脑下的两行（方案 8）。电脑离线或没有声明能力时，入口置灰并说明原因。
- 2.2 弹层的「本会话」「始终」改用 `ruleSuggestions`；电脑没有声明 `approvalRules` 时保持现状（使用原生选项）。

## 与现有约束的关系

| 约束 | 做法 |
| --- | --- |
| 能力门控来自电脑 | 规则建议、可撤销的范围和记录都由电脑给出，入口按电脑的能力声明显示 |
| 结果未知不自动重放 | 撤销走控制路径。结果未知时只重新读取规则列表：规则还在就保持原样，由用户决定是否再点，不自动重发 |
| 账号与电脑身份分离 | 规则和记录只存在电脑上，不经过后端 |
| 高风险必须在 App 内验证 | 高风险从不匹配规则，也不能用来创建规则；记录里标明验证方式 |

## 失败与降级

- 电脑离线：入口置灰，显示「电脑离线，上线后可查看」。
- 撤销返回 `rule_not_found`：视为已经撤销，刷新列表。
- 读取记录失败：保留已加载的部分，底部显示「重试」。
- 规则文件损坏：主机停用全部规则，不放行任何请求，并在电脑上提示；App 显示「规则不可用」。

## 合成 fixture 与验证

- 主机测试：
  - 匹配器：前缀匹配、拒绝复合命令、引号、路径。
  - 高风险不匹配任何规则。
  - 会话规则在会话结束后失效。
  - 规则自动放行时写入记录。
  - 规则正在匹配时被撤销的并发情况。
  - 记录的保留期限与打码。
- `remote.json` 增加：
  - 两个工作区的规则，外加一条会话规则。
  - 带 `ruleSuggestions` 的审批。
  - 一页记录，覆盖五种决定和四种渠道，含一条已核验的面容 ID 记录。
  - 撤销的回执。
- App 测试：
  - 9.4、9.5 的渲染与筛选。
  - 撤销结果未知时重新读取列表。
  - 离线电脑的入口。
  - 截图对照 9.4、9.5。

## 工作量

| 部分 | 人日 |
| --- | --- |
| 主机：规则存储与匹配 | 2 |
| 主机：两类 Agent 的自动放行 | 2 |
| 主机：审批记录 | 1.5 |
| 主机：接口与控制 | 1 |
| 主机：测试 | 1–1.5 |
| App | 3–3.5 |
| fixture | 0.5 |
| **合计** | **10.5–12** |

## 需要决定

1. 是否改为由主机自己保存和执行规则（推荐），同时不再向远程设备下发 Agent 原生的「本会话」「始终」。替代做法是直接读写 Codex 和 Claude 的原生规则文件，有三个问题：文件格式随 Agent 版本变化；撤销不一定立即生效；没有使用次数，也没有自动放行的记录。
2. 记录保留：90 天或 5,000 条（推荐），命令截断到 500 字符并打码。
3. Claude 设置文件里已有的 `permissions.allow` 是否在 9.4 里只读列出。推荐列出，并标明「由 Claude 设置管理，请在电脑上修改」。
