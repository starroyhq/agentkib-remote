# 方案 5：推送与锁屏操作

> 状态：方案，未实施。画面 8.1、8.2。需要：B + N + D + P。依赖方案 1（风险等级）；锁屏上的「允许」依赖方案 4。实施前需单独授权。

## 目标

App 不在前台时，电脑把审批、提问、本轮完成和本轮失败推送到手机。低风险审批可以在锁屏解锁后直接「允许一次」或「拒绝」；高风险审批只有「打开并验证」和「拒绝」。

## 现状

- 后端、主机和 App 都没有推送：
  - 后端没有 APNs 代码，没有设备令牌存储，也没有客户端设备表。账号设计文档写明「通知只在网页和桌面内展示」（backend `docs/ACCOUNT-DESIGN.md:11`）。
  - 主机的网页文档写明「关闭页面后没有系统推送」（agentkib `docs/REMOTE-CODEX-WEB.md:92`）。
- 中继只转发 TLS：HAProxy 按 SNI 透传（`deploy/relay/haproxy.cfg:26`），看不到请求正文（backend `docs/REMOTE-RELAY.md:27`）。后端「不保存会话、命令或文件正文」（backend `README.md:5`），也没有向电脑发消息的通道。
- 后端账号只是管理面：手机的账号会话（`account_sessions`，kind 为 `mobile`，`services/relay/src/accounts.mjs:251–257`）不能领取电脑证书，也不能控制电脑（`docs/ACCOUNT-DESIGN.md:34、48–51`）。
- 后端每次写入都克隆整份状态、全量比对后在单个事务里提交（`services/relay/src/broker.mjs:50–61`），不适合高频写入。
- iOS 工程只有 Runner 和测试 target；entitlements 里只有钥匙串组（`ios/Runner/Runner.entitlements`）；部署目标 iOS 16.0。

## 架构

```text
手机 ──(账号令牌)──────────────▶ 后端：登记 APNs 令牌，为每台电脑领取一张「投递凭证」
手机 ──(配对凭据，加密连接)────▶ 电脑：交付投递凭证、对称密钥和通知偏好
电脑 ──(投递凭证)──────────────▶ 后端 ──▶ APNs ──▶ 手机的通知服务扩展：解密、选择操作、显示
手机（锁屏操作）──(配对凭据)───▶ 电脑：批准或拒绝
```

- 后端只认投递凭证，不知道是哪台电脑在用（只能看到来源 IP）。
- 电脑拿不到账号令牌，也拿不到 APNs 令牌。
- 后端和 Apple 只能看到密文、时间、大小和优先级。
- 控制操作一律由手机直达电脑，不经过后端。

### 后端（只在本地实现和验证）

**迁移 003**，新增两张表：

- `push_registrations`：id、`account_session_id`（外键）、APNs 令牌（加密存储，复用现有的 data key）、topic（`ai.agentkib.remote` 或 `.dev`）、环境（sandbox 或 production）、创建与更新时间。
- `push_grants`：id、registration_id、凭证哈希、标签（手机给的不透明字符串）、创建时间、撤销时间。

**账号接口**：使用手机的账号令牌，kind 必须为 mobile。

| 接口 | 作用 |
| --- | --- |
| `PUT /v1/account/push` | 登记或更新当前会话的 APNs 令牌，返回 registrationId |
| `POST /v1/account/push/grants` | 领取一张投递凭证，明文只返回一次 |
| `DELETE /v1/account/push/grants/:id` | 撤销一张凭证 |
| `DELETE /v1/account/push` | 注销当前会话的全部推送 |

账号会话失效时，在同一事务里删除对应的登记。失效包括：被撤销、退出、修改密码、用恢复码登录、账号被停用或删除。

**投递接口**：不用账号，也不用设备证书，只认投递凭证。

`POST /v1/push/send`，请求头 `Authorization: Bearer <凭证>`，正文：

```json
{ "kind": "alert", "priority": "time-sensitive", "collapseId": "b64…", "ciphertext": "b64…", "keyId": "pk-3" }
```

后端据此组装 APNs 请求：`apns-push-type: alert`、`apns-collapse-id`、`mutable-content: 1`，占位标题「AgentKib」、正文「有新的请求」，再附上密文字段。密文不落盘，也不写进日志。

**APNs 客户端**：
- 用 Node 22 自带的 `node:http2` 和 `node:crypto` 实现，不新增依赖。提供方 JWT 用 ES256 签发，每 50 分钟轮换。
- APNs 返回 410 或 400 BadDeviceToken 时，删除对应登记。
- 返回 429 或 5xx 时指数退避，最多重试 3 次。重试用同一个 collapseId，重复送达会在手机上合并成一条。

**限流**（在内存中计数）：

| 范围 | 上限 |
| --- | --- |
| 每张凭证 | 60 条／小时，突发 10 条 |
| 每个登记 | 300 条／小时 |
| 单条密文 | 3 KB |

**其他改动**：
- 审计事件：新增 push_registered、push_grant_created、push_grant_revoked、push_unregistered，不记录 APNs 令牌和密文。App 的账号安全记录补上对应文案。
- Caddy 的公共 API 白名单增加 `/v1/push/*`（`deploy/relay/Caddyfile:19`）。
- 新密钥 `apns_key`（.p8 文件），与 key ID、team ID 一起放进 `RELAY_SECRETS_DIR`，不进 Git。

### 主机协议

**能力声明**：`/info.capabilities.push: 1`。

**登记接口**：`PUT /api/web/v1/push/registration`，使用设备凭据，需要 `read` 权限。

```json
{
  "pushHostId": "ph-2",
  "grant": "…投递凭证…",
  "key": { "id": "pk-3", "algorithm": "A256GCM", "secret": "b64…" },
  "environment": "sandbox",
  "preferences": { "…": "见方案 7" }
}
```

- 返回电脑实际生效的设置。`DELETE` 删除登记。
- 登记只能通过加密连接（中继或局域网 HTTPS）进行；局域网明文 HTTP 的连接不交付密钥。
- 设备被撤销（结束本机访问或凭据过期）时，电脑删除登记和密钥。

**何时推送**：出现审批或提问时，以及本轮完成或失败时（依赖方案 2 的结束状态）。电脑按偏好（方案 7）决定是否发送。同一个审批只推送一次，处理之后不再推送。

**加密载荷**（解密后）：

```json
{
  "v": 1,
  "pushHostId": "ph-2",
  "kind": "approval",
  "sentAt": "2026-10-15T06:32:00Z",
  "session": { "id": "s1", "title": "重构导航与输入", "agent": "codex" },
  "approval": {
    "requestId": 12,
    "turnId": "turn-1",
    "digest": "sha256:…",
    "title": "执行命令",
    "summary": "删除工作区内的 build 目录，然后重新打包 iOS Release",
    "risk": "high",
    "reasons": ["delete-files"],
    "preview": "rm -rf build && flutter build ios --release",
    "cwd": "~/dev/agentkib-flutter"
  },
  "actions": ["open", "deny"]
}
```

`actions` 是电脑按该设备的权限和请求风险算出的操作上限：

| 情况 | 可用操作 |
| --- | --- |
| 低风险，设备有 `approve` | `open`、`deny`、`allowOnce` |
| 高风险 | `open`、`deny` |
| 设备没有 `approve` | `open` |

**决定请求**：增加 `channel`（见方案 3）和 `expectedDigest`（见方案 1）。

### iOS 原生

**主 App 能力**：Push Notifications（`aps-environment`）、Time Sensitive Notifications、App Group（`group.ai.agentkib.remote`）。钥匙串共享组已经有了，扩展加入同一个组。对称密钥的可访问性为「首次解锁后」，设备锁定时也能解密。

**通知服务扩展**：新 target `ai.agentkib.remote.NotificationService`，用 Swift 编写，负责：
- 从共享钥匙串取出对称密钥并解密。
- 按载荷和本机设置选择类别。本机设置指方案 8 的「锁屏处理低风险请求」和方案 4 的「全部需要验证」，由 App 镜像到 App Group。
- 把小组件快照写进 App Group（方案 6）。
- 超过 10 分钟的载荷按过期处理。
- 解密失败时保留占位通知，类别为「仅打开」。

**通知类别**：

| 类别 | 操作 |
| --- | --- |
| `APPROVAL_LOW` | 拒绝（需先解锁）、允许一次（需先解锁） |
| `APPROVAL_HIGH` | 拒绝（需先解锁）、打开并验证（打开 App） |
| `QUESTION`、`TURN`、`GENERIC` | 打开 |

- 通知按电脑和会话分组（`threadIdentifier`）。
- 锁屏上是否显示内容跟随系统的「显示预览」设置；每个类别都设置隐藏预览时的占位文字。

**签名**：主 App 和扩展都要在新 App ID 上开启相应能力，并重新生成描述文件；开发版和正式版两套 Bundle ID 各做一遍。

### 生产依赖

- 推荐不新增 Dart 推送插件。APNs 令牌、通知授权、类别注册和操作回调都用 Runner 里的 Swift（`UNUserNotificationCenter`）实现，经 MethodChannel 交给 Dart，大约 300 行。
- 替代方案：`flutter_local_notifications`（第三方，功能远超所需），或 `firebase_messaging`（会引入 Firebase，不推荐）。
- 后端不新增依赖。

### 锁屏操作的执行

- **推荐 v1**：两个操作都要求先解锁。点击后 App 被打开（`foreground`），立即读取该电脑最新的 live，确认审批还在、`digest` 一致，再按现有控制路径发送一次。界面显示「已允许 · 电脑已接收」，或转为待核对。
- **v2**：实现设计 8.2 那样「不打开 App 直接完成」。由 Swift 在后台唤起一个无界面的 Flutter 引擎，执行同一条控制路径，结果用本地通知告知。
- 无论哪种方式：
  - 通知里的 `actions` 只是上限，发送前都要重新读取 live。
  - 审批已处理、已变化或电脑不可达时都不发送，改为打开对应的会话。
  - 通知已经过时（同一审批被再次推送，或已在别处处理）时，电脑以 `approval_changed` 拒绝，结果为 `not-dispatched`。

### App

- 用户第一次打开任一提醒开关时才请求系统授权，不在启动时请求。
- 登记流程：
  1. 确认账号已登录。
  2. 调用 `PUT /v1/account/push`。
  3. 为每台已配对、支持推送的电脑领取一张凭证，`PUT` 到该电脑；电脑离线时，等它上线后再补登记。
- 点开通知：切换到对应的电脑（与当前电脑不同时，提示「已切换到 Mac mini」），再打开会话或 9.2。
- App 在前台时：当前页面已经显示的内容不再弹通知；回到前台时，移除已处理审批的通知。

## 与现有约束的关系

| 约束 | 做法 |
| --- | --- |
| 能力门控来自电脑 | 是否推送、推送哪些、锁屏上能做什么，都由电脑按设备权限和风险决定；本机设置只能进一步收窄 |
| 结果未知不自动重放 | 推送投递可以重试（collapseId 会合并重复）。锁屏操作只发送一次；结果未知时进入待核对并发本地通知提示，不在后台重试 |
| 账号与电脑身份分离 | 账号只用来向后端登记 APNs 令牌；电脑只拿到投递凭证；控制只用配对凭据直达电脑；后端无法控制电脑 |
| 高风险必须在 App 内验证 | 高风险通知没有「允许」操作；电脑拒绝从锁屏渠道来的高风险批准，方案 4 的 B 层使这一点无法绕过 |

## 失败与降级

| 情况 | 表现 |
| --- | --- |
| 未登录账号 | 「通知」页说明需要登录才能接收推送；App 内的待处理不受影响 |
| 系统通知权限被关闭 | 11.1 顶部显示提示条，「去设置」打开系统设置 |
| 电脑离线，或没有声明 `push` | 该电脑的开关置灰并说明原因 |
| 只通过局域网明文 HTTP 连接 | 该电脑的开关置灰，说明「需要加密连接才能开启推送」 |
| 解密失败或密钥丢失 | 显示占位通知「AgentKib · 有新的请求」，只能打开 |
| 后端或 APNs 不可用 | 电脑记下投递失败，下次有事件时再试；App 内的待处理不受影响 |
| 账号退出或会话被撤销 | 后端删除登记；电脑收到 410 后停用这台设备的推送 |
| 锁屏操作时电脑不可达 | 不发送，打开 App 显示电脑离线 |

## 合成 fixture 与验证

- 后端：
  - 登记与凭证的单测，包括各撤销路径的级联删除。
  - 投递限流。
  - 本机回环上起一个假的 APNs（HTTP/2），验证请求头、JWT、410 清理和重试。
  - 运行 `pnpm test` 与 `pnpm test:db`。不使用真实的 APNs 令牌和密钥。
- 主机：登记接口、触发条件、偏好过滤、加密载荷、`actions` 计算、设备撤销后的清理，并同步 Web 客户端类型。
- `remote.json`：`push` 能力、登记响应，以及四种解密后的载荷（高风险、低风险、提问、本轮失败）。
- iOS：
  - 扩展的解密和类别选择用 XCTest。
  - 模拟器上用 `xcrun simctl push` 验证展示效果、类别和操作回调。
  - 真机上用开发描述文件、sandbox 环境和本地后端做一次端到端验证。这需要你提供 APNs 密钥，密钥只放在本机。

## 工作量

| 部分 | 人日 |
| --- | --- |
| 后端 | 5 |
| 主机 | 4 |
| iOS 原生 | 4 |
| App | 4 |
| 联调与真机 | 2 |
| **合计** | **约 19** |

不含开发者后台的配置。v2 的后台执行另加 3 人日。

## 需要决定

1. 推送内容端到端加密（推荐）；还是只发不含内容的通用提醒（不需要扩展，但也没有锁屏操作）；或者用明文。
2. 推送是否要求登录 AgentKib 账号。推荐要求；这样不登录、只用局域网的用户就收不到推送。替代做法是用 App Attest 匿名登记。
3. 锁屏操作在 v1 是打开 App 执行（推荐），还是直接做后台执行。
4. 锁屏上的「拒绝」是否也要求先解锁（推荐要求）。
5. 审批和提问使用 time-sensitive 级别（推荐，可以越过专注模式）；本轮完成和失败使用普通级别。
6. 开发者后台：为两套 Bundle ID 开启推送、Time Sensitive 和 App Group，新建扩展的 App ID 与描述文件，创建 APNs 密钥。这些需要你操作或授权。
7. 部署：迁移 003 会让旧的后端镜像无法启动，回滚需要恢复数据库。按现有规则只在本地验证，何时部署另行决定。
