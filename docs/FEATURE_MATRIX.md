# 功能对照与验收入口

参考主机版本：`11db45587ea136d464a908b17268a3a4599d11eb`。本表记录实现入口与可复现检查，**不代表生产服务或实体设备已验收**。所有控制依赖电脑实际授予的权限、协议 v2、Agent 的能力和状态；只读旧主机不猜测控制协议。

| 模块 | 实现入口 | 对应检查 |
| --- | --- | --- |
| 注册、登录、密码恢复 | `AccountAuthenticationScreen` 原生表单；`AccountRepository` 调用原生账号 API；同页互斥验证因子、注册恢复码确认 | 账号仓库、原生表单、完整 App 导航测试及真实本地后端集成；系统自动填充／安全存储真机待验收 |
| 密码、TOTP、恢复码、删除账号 | `SecurityScreen`、近期认证、恢复码一次展示 | 账号仓库测试、`state_lifecycle_test`；不使用生产账号 |
| 登录会话、活动、电脑撤销 | `AccountListScreen`、`ComputersScreen` | 身份 generation 与确认弹窗隔离测试；后端真实 PostgreSQL 旧桌面兼容 |
| 多电脑、独立配对、二维码、LAN | `HostRepository`、`InboxScreen`、电脑切换弹层、`ComputersScreen`、`ScannerScreen` | `host_repository_test`、协议契约、真实 `WebAccessService` HTTPS 配对/撤销；实体相机待验收 |
| 工作区、筛选、搜索标题、归档、待处理中心 | `CatalogScreen`；主机 catalog invalidation 更新；按 Web 规则排除 `auxiliary` / `execution` | `catalog_visibility_test` 覆盖列表、搜索、分组、筛选和空状态；`catalog_selection_test` 覆盖旧链接和刷新后的读取/控制隔离；待处理回执仍可核对 |
| 待处理首页：审批、提问、待核对 | `InboxController`（最多跟随 6 个等待中的会话，无历史的 `ConversationController`）、`InboxItems`、`showApprovalSheet`、`confirmBroadGrant` | `inbox_controller_test`：精确角标、允许一次只发一次性决定、扩大授权需确认、弹层默认仅本次、未知结果转核对不重发、回答路径、切换电脑后迟到响应丢弃、文件列表、无 extendedApproval、四语言 |
| 会话来源标识 | `AgentMark` / `agentName` 复用 Web 的 9 种图标与名称，列表、来源筛选、会话页头及历史搜索统一呈现；未知来源保留名称与通用图标 | `agent_identity_test`、`catalog_visibility_test`；深浅色图标资源、可读名称及实际 Agent ID 筛选 |
| 历史分页、流式文本、Markdown/代码、工具活动、用量 | `ConversationController/Screen`、`ConversationHistory` | UTF-16、重复/乱序/缺口/墓碑/缓存epoch、历史与实时覆盖测试；300条消息模拟器流程 |
| 发送、停止、审批、问答、回执 | `ConversationController.run`、对话页状态条与输入区上方的审批／提问／核对卡片（`ApprovalPrompt`、`QuestionPrompt`、`VerifyCard`）、`InteractionScreen`、客户端持久 pending store | 未知响应不重发、并发发送、过期问答/审批、精确回执、权限撤销测试；真实服务合成send/SSE/receipt |
| 托管新建、检查、接管、释放、核对 | 新建会话表单、对话页“更多”菜单的接管／释放、“会话控制”页（`AdvancedScreen`：执行控制权核对、检查）、独立 `reconcileManaged` | Agent路由契约；Claude fingerprint+显式确认；未知核对不重发，`reconciled:false`保留未确认状态；无真实付费模型任务 |
| 模型、effort、权限、协作模式、service tier | 会话设置弹层（“更多”菜单与输入区模型胶囊共用，`showSessionSettings`） | 只提交已编辑且writable字段；绑定读取revision；Codex与Claude分开处理 |
| 插入、队列、目标、命名、归档、分叉 | 运行中发送菜单（插入、加入队列）；“更多”菜单与 `ConversationControls`（目标、队列弹层、重命名、归档、分叉） | 高级控制测试及协议路由；队列只排序pending项目，Claude暂停/继续与Codex启动各自门控 |
| 图片/文件选择、上传、取消、移除、资源引用 | 输入区＋菜单（文件、照片、拍照、工作区资源、引用历史记录）、附件卡片、`ResourcePicker` | 流式上传/取消、版本删除、授权和主机隔离；系统选择器真机待验收 |
| 工作区文件、产物、diff | `FilesScreen`；顶层文件入口与授权工作区选择 | controller测试，空catalog的无会话根目录、撤销和迟到隔离；目录/分页、worktree/staged/commit只读diff；主机引用ID不接受手机任意路径 |
| 文本、图片、HTML、音视频、下载分享 | `ArtifactPreviewScreen` | HTTPS独立transport、无控制凭据、拒绝redirect、票据/权限撤销测试；系统媒体/分享真机待验收 |
| PDF | 通过主机票据保存或分享给系统应用 | 与现有Web的打开/下载行为一致；不声称提供内嵌PDF阅读器 |
| 全文历史、覆盖状态、相邻记录、上下文引用 | `HistorySearchScreen`、`HistoryController` | 哈希、UTF-16边界、8KiB片段、server resolve、撤销与迟到搜索隔离测试 |
| 四语言、深浅主题、大字号、减少动效/透明度 | `Preferences`、`lib/l10n/*.arb`（gen-l10n 生成 `AppLocalizations`）、`flutter_adaptive_liquid_glass` | `l10n_test` 检查四语言键一致、语言选择、英文复数与错误码映射；四语言Widget及320宽1.8倍字、偏好持久化竞态；模拟器主题/弹窗实际操作 |
| iOS26+原生tab及玻璃；旧iOS/Android拟玻璃 | pub.dev 包 `flutter_adaptive_liquid_glass: ^0.5.0`，锁文件固定实际版本 | 上游真实 `UITabBarController`；原生与fallback单独验收；原生选中图标回归 |
| 前后台、断线、切换、系统返回 | App/Conversation lifecycle + router | 模拟器集成、订阅取消、身份与授权切换测试；实体系统键盘组合输入仍需验收 |

下载/导出单文件上限为64MiB，超限明确报错；上传沿用主机100MiB限制。历史引用最多5条，引用与最终消息限制由主机协议校验。后台推送、商店发布、生产部署和公共组件发布不属于本轮范围。
