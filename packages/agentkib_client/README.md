# agentkib_client

AgentKib Remote 的纯 Dart HTTP + SSE 客户端，供 iOS / Android 使用，不依赖 Flutter。协议依据与合成数据见 `fixtures/manifest.json`；禁止把真实主机、凭证或会话数据放入 fixture。

```dart
final client = AgentKibClient(
  connection: HostConnection.https(Uri.parse('https://your-host.example')),
  credentialStore: platformSecureCredentials,
  pendingStore: platformSecurePendingControls,
);
final access = await client.connect();
final catalog = await client.catalog();
final history = ConversationHistory();
final sessionId = catalog.sessions.first.id;
history.mergePage(await client.events(sessionId));
final subscription = client.watchSession(sessionId).listen((update) {
  final reread = history.applyStream(update);
  // Render history.items; controls require update.connected && update.state.ready.
  // On reread, capture history.generation before requesting the new first page.
});
// Cancel the subscription while backgrounded; recreate on foreground.
await subscription.cancel();
client.close();
```

一个实例只属于一个主机，并拥有注入的 `http.Client`；`close()` 会关闭请求、SSE 和 transport。默认凭证及 pending store 仅在内存中，应用必须注入操作系统安全存储实现。`CredentialStore` 和 `PendingControlStore` 不应记录其内容。

同一持久存储交给替代实例之前，先关闭旧实例并 `await oldClient.closeAndWait()`，再创建新实例。已开始的系统安全存储写无法取消，这个屏障会排空其凭证与 pending 写；已关闭客户端的迟到 logout 不会清除新配对。

HTTPS 直接读取 `/access`，使用独立、严格限制主机与路径的 cookie jar、同源 `Origin`、CSRF 和协议头。LAN 只接受带显式端口的 RFC1918 IPv4 HTTP 地址，先校验 `/info`，使用托管页面 Origin 与 bearer，不发送 cookie。LAN 附件上传不可用。HTTP 重定向不跟随；预览票据返回独立 HTTPS URL，客户端不向它传递控制凭证或自动请求它。

公网 HTTPS 连接可显式设置 `enableDirectConnections: true`，根据已批准 `/access` 返回的 `directConnection` 自动探测局域网 HTTPS。逻辑 origin、凭证和 `storageKey` 始终不变，TCP 连接候选私有 IPv4，TLS 仍验证逻辑域名。每条物理线路有独立连接池；主动切换让旧有限请求排空，SSE 从最后已应用 cursor 重连，匹配 ready 前控制继续受阻。旧主机没有此可选字段时保持公网。

已批准的候选可作为可选 `HostCredentials.directHint` 随凭据保存，不保存授权/权限/CSRF。冷启动同时读取公网和保存的私网候选，必须以原 TLS 身份、host-only Cookie 和新 access 重新确认同一配对。无有效 Cookie 时不探测缓存候选，过期/无效候选不能授权。新进程、跨 boot 或权限变化仍以新响应为准；凭据删除同步删除提示。无 discovery 服务，主机地址/端口变化仍需重新获取候选。

官方账号主机的 `Access.accountLogin` 包含目标设备、随机主机挑战、proofVersion 与 bound 状态。`bindAccountProof(code,codeVerifier,hostChallenge,redemptionId)` 仅发送一次性证明，不发送云 token；证明由调用方经账号服务原生 Bearer 获取。证明不是远控配对授权；`approved` 还要求账号绑定有效。旧 `bindAccountSession` 仅供独立旧主机的可选生命周期同步，对官方域名或声明 accountLogin 的主机直接拒绝且不派发请求。`401 account_login_required` 暂停权限但保留配对凭据，以便补齐登录；普通 401 仍撤销访问。业务 POST 仍不重放。

App 将系统网络事件传给 `networkChanged()`（内置 250ms 防抖），将前后台状态传给 `setForeground(bool)`。前台每 30 秒重新读取授权，候选最多并发 2 个、3 秒超时、失败冷却 30 秒；网络变化先验证当前线路，健康线路不会重启 SSE 或中断在途 POST。`routeChanges` 也在权限快照更新时通知，即使线路值未变化，调用方应读取 `accessState` 同步权限。`routeState` 为 `public`、`lan` 或 `recovering`，具体会话控制还需等待其 SSE ready。

前台恢复先调用 `setForeground(true)`，再用 `accessWhenAvailable()` 等待首先验证成功的线路；LAN 已通过授权验证时不会等待失效公网请求超时。此方法不返回未经重新验证的缓存授权，后台和关闭会终止等待。调用方需要保留可见会话的恢复意图，在离线后收到线路恢复通知时重试安全读取；离页必须取消该意图，不可自动重放控制。

`createPreviewHttpClient()` 返回单独拥有连接池的匿名客户端，只有当前认证过的 preview origin 继承 LAN 选路；其他 HTTPS 仍走公网以兼容旧票据。它拒绝控制 origin、控制认证头及重定向，关闭它不会关闭控制连接。HTML/WebView 不会自动继承 Dart 路由，App 必须通过隔离内容桥使用该客户端。`artifactTicket(expectedRevision: ...)` 可绑定文件版本，返回的 `sourceRevision` 是入口文件版本，`revision` 是整包版本，`manifest` 限定包内资源。

匿名预览限制同样适用于未开启直连及旧 HTTP LAN 主机；预览始终要求 HTTPS，不继承控制 Cookie 或 Bearer。主客户端关闭时会释放它创建的所有预览客户端。

`Access.protocolVersion != 2` 的旧主机可以读取 catalog、events 和 receipt，不能提交控制或订阅 SSE；界面应跳过不一定存在的 `/live`，保留历史阅读能力。功能按钮由 `Access.device` 和 `SessionCapabilities` 决定，服务端仍是权限与可用性的最终裁决者。

所有控制在发送前持久化 UUID、操作、会话/工作区身份，绝不保存提示词、审批输入或答案。超时、连接断开等不确定写入返回 `ApiException(controlOutcome: 'unknown')`，保留 pending 且不自动重发。`reconcilePending()` 仅在精确 requestId、operation、目标匹配的明确回执或合法 legacy-prepared 回执到达后解锁；accepted 仅表示请求被接收。创建命令允许回执引入新会话 ID。不同主机、设备的 pending 隔离。

支持 R25 的主机在 `Access.pendingInteractions` 声明版本。使用 `LiveState.interactionFor` 将说明、操作参数、风险和决定与当前审批或提问绑定，缺失时可读取旧字段。可选决定以主机下发的 `available` 为准，风险供阅读。使用主机下发的 `label` 展示原生决定，`scope: unknown` 表示主机没有分类该决定的范围。选定的决定通过 `approveInteraction` 或 `answerInteraction` 发送，沿用原路由和回执。主机重新核验绑定、权限和修订版本，会话或持久审批需要用户明确确认。请求过期后应重新读取，结果未知时使用回执核对。

支持 R26 的主机在 `Access.taskSummaryVersion` 声明版本 1。使用 `taskSummary()` 读取设备授权范围内的六组任务及覆盖原因。现有全局 `watchSession('')` 订阅自动请求汇总，通过 `HostEvent.taskSummary` 收到连接快照及后续完整更新。若大快照只发送 `HostEvent.taskSummaryVersion`，调用 `taskSummary()` 补读；专用 HTTP 响应上限为 32 MiB。版本只可比较相等性。接收新流快照时作废在途旧读取，在切换主机或授权变化时丢弃旧快照。旧主机或缺失、格式无效的可选汇总返回 null，可继续读取普通目录。

宿主限制每台设备的事件流条数（v0.23.0 起每台设备 2 条、全机 16 条），App 应只保留目录流和正在看的会话流。普通断流按 `reconnectDelay`（默认 2 秒）重连。宿主以 HTTP 429 拒绝时，订阅发出 `disconnected`：流名额已满记 `reason: stream_limit`，响应体为 `rate_limited`（这台设备每分钟的请求额度用完）记 `reason: stream_rate_limited`，两种退避相同。有 `Retry-After`（秒数或 HTTP 日期）就照它等，不短于 `reconnectDelay`，离谱的值截到 `streamRetryAfterMaxDelay`（5 分钟）；没有就从 `streamLimitDelay`（2 秒）起翻倍、封顶 `streamLimitMaxDelay`（30 秒），再加至多四分之一的抖动，单次最长 37.5 秒。拿到 200 后清零。
流 reducer 的 `seq` 只用于投递顺序，控制 CAS 使用 `LiveState.revision`。UTF-16 offset 与 Web 一致；重放重叠必须匹配，缺口/冲突/epoch 更换须新快照，重连只发送已应用的 cursor，匹配 `session-ready` 才启用控制。访问撤销立即清空投影并结束订阅；控制回执变更、catalog invalidation 仍以 `HostEvent` 提供给应用处理。

`ConversationHistory` 移植原 Web 的有序分页合并、native coverage、ephemeral 替换、截断前缀保留、删除墓碑和 history cache epoch。页面请求先捕获 `generation`，再通过 `mergePage(..., generation: captured)` 防止过期页复活内容；`older: true` 用于较早分页。应用应在同一分页方向串行读取，取消已失效主机/会话的请求。

覆盖的 API 包括配对/撤销、catalog/history/live、send/stop/approve/answer、托管会话 create/adopt/release/reconcile、Codex/Claude settings/queue/goals/resources、高级会话操作、附件流式上传/取消/删除、文件/产物/预览票据/git diff、全文检索/定位/引用。`historyConfigure`/`historyClear`/`historyRebuild` 保留服务端 owner-only 边界，配对设备不应显示为已获授权的操作。

验证：

```sh
dart pub get
dart analyze
dart test
```

可选移动接口的合成合同保存在 `fixtures/mobile_p8.json`，来源桌面 P8 提交见 manifest。`mobile_p8_contract_test` 使用真实 HTTP 客户端验证账号绑定 POST／CSRF／404／401，以及文件解析 GET 的 Unicode 查询、空结果与权限拒绝。它不代表当前桌面 main 已支持这些接口。
# Reading receipts

`SessionSummary.readState`, `readState(sessionId)` and `acknowledgeReadState(...)` expose the host's native/fallback reading projection. A reading ACK is independent of business pending controls. Compare opaque versions for equality only. After a conflict or unknown response, read back with GET and never automatically repeat POST. See `docs/READ_STATE.md` in the application repository for visibility and isolated native acceptance requirements.
