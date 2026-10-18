# 功能对照与验收入口

参考主机版本：`11db45587ea136d464a908b17268a3a4599d11eb`。本表记录实现入口与可复现检查，**不代表生产服务或实体设备已验收**。所有控制依赖电脑实际授予的权限、协议 v2、Agent 的能力和状态；只读旧主机不猜测控制协议。

| 模块 | 实现入口 | 对应检查 |
| --- | --- | --- |
| 注册、登录、密码恢复 | `AccountAuthenticationScreen` 原生表单（`AppTextField`、`SecondFactorFields`，服务端字段错误显示在对应字段，结果未知用 `OutcomeBanner`）；`AccountRepository` 调用原生账号 API；同页互斥验证因子；注册后的恢复码弹层 `showRecoveryCodesSheet`（不可关闭，勾选后继续） | 账号仓库、`native_auth_screen_test`（字段错误、弹层不随遮罩关闭、结果未知提示、四语言大字号）、`account_redesign_test`（320 宽 1.8 倍字四语言）、完整 App 导航测试及真实本地后端集成；系统自动填充／安全存储真机待验收 |
| 密码、TOTP、恢复码、删除账号 | `SecurityScreen`（分组与危险区）、设置验证器弹层（密钥分组、复制、六位 `CodeField`）、重新验证身份弹层、恢复码一次展示 | 账号仓库测试、`state_lifecycle_test`、`account_redesign_test`（恢复码弹层不可关闭与身份结束自行关闭、复制、重新生成需确认与验证、验证器流程只发六位数字、只发送所选验证方式）；不使用生产账号 |
| 登录会话、活动、电脑撤销 | `AccountListScreen`：登录会话（`LoginSessionRow`，本机为「当前」不可撤销，其余撤销需确认并重新验证）、最近活动（按天分组的 `ActivityRow`，令牌重放为红色）；「我的」页的账号分组和电脑分组（账号电脑行的「⋯ › 撤销」，需确认并重新验证账号）；`ComputersScreen` 仅保留旧链接 | 身份 generation 与确认弹窗隔离测试、`account_computers_test`、`account_snapshot_revocation_test`、`account_redesign_test`（按天分组、红色警示）；后端真实 PostgreSQL 旧桌面兼容 |
| 多电脑、独立配对、二维码、LAN | `HostRepository`；「我的」电脑分组（当前电脑进入详情，其他已配对电脑与账号电脑点按连接，「连接新电脑」扫码）；`ComputerDetailsScreen`（连接信息、线路、此设备名称、来自 `access.device` 的权限清单、断开连接，危险区「结束本机访问」需二次确认）；`ScannerScreen`（全屏取景框、手电筒、输入地址）；`showPairingSheet`（八位配对码两组、此设备名称、`http` 局域网未加密提示，提交后切换为等待批准与校验数字、取消配对）；批准后进入待处理并显示「已连接」提示；页面上的配对卡片可重新打开配对弹层 | `host_repository_test`、`onboarding_test`（配对流程归属、取消、后台、换电脑）、`pairing_sheet_test`、`account_computers_test`、协议契约、真实 `WebAccessService` HTTPS 配对/撤销；实体相机待验收 |
| 工作区、筛选、归档、待处理中心 | `CatalogScreen`：活跃／已归档分段、Agent 菜单、按工作区分组（数量与「文件」入口）、只显示目录能给出的状态（`pendingInteraction` 为「需要你」）；标题搜索移到标签栏搜索；主机 catalog invalidation 更新；按 Web 规则排除 `auxiliary` / `execution` | `catalog_visibility_test` 覆盖列表、分组、筛选和空状态；`catalog_selection_test` 覆盖旧链接和刷新后的读取/控制隔离；待处理回执仍可核对 |
| 待处理首页：审批、提问、待核对 | `InboxController`（最多跟随 6 个等待中的会话，无历史的 `ConversationController`）、`InboxItems`、`showApprovalSheet`、`confirmBroadGrant` | `inbox_controller_test`：精确角标、允许一次只发一次性决定、扩大授权需确认、弹层默认仅本次、未知结果转核对不重发、回答路径、切换电脑后迟到响应丢弃、文件列表、无 extendedApproval、四语言 |
| 会话来源标识 | `AgentMark` / `agentName` 复用 Web 的 9 种图标与名称，列表、来源筛选、会话页头及历史搜索统一呈现；未知来源保留名称与通用图标 | `agent_identity_test`、`catalog_visibility_test`；深浅色图标资源、可读名称及实际 Agent ID 筛选 |
| 历史分页、流式文本、Markdown/代码、工具活动、用量 | `ConversationController/Screen`、`ConversationHistory` | UTF-16、重复/乱序/缺口/墓碑/缓存epoch、历史与实时覆盖测试；300条消息模拟器流程 |
| 发送、停止、审批、问答、回执 | `ConversationController.run`、对话页状态条与输入区上方的审批／提问／核对卡片（`ApprovalPrompt`、`QuestionPrompt`、`VerifyCard`）、`InteractionScreen`、客户端持久 pending store | 未知响应不重发、并发发送、过期问答/审批、精确回执、权限撤销测试；真实服务合成send/SSE/receipt |
| 本轮小结、失败卡、快捷回复 | 对话末尾的 `TurnSummaryCard`／`FailureCard`（`latestTurn` 只用会话里电脑给出的轮次 ID、时间戳、工具名与状态、内容）；输入区上方的 `QuickReplyBar` 与 `showQuickReplyEditor`（本机偏好设置）；只填入草稿、不发送、无重试。计划进度没有数据来源，不显示 | `turn_summary_test`（缺时间戳、无补丁、多轮不串、旧页、失败判定、输出截断）、`conversation_flow10_test`（看着结束才显示小结、未报告结果为「本轮结束」、停止不显示、归档／查看变更按权限、修复只预填、各状态下快捷回复显隐、追加不覆盖、编辑后持久化与恢复默认、320 宽 1.8 倍字号） |
| 托管新建、检查、接管、释放、核对 | 新建会话弹层（Agent、电脑、工作区、第一条消息，高级设置里的模型／effort／权限）：先创建，就绪后发送一次第一条消息，草稿被改动或 30 秒内未就绪则留作草稿；对话页“更多”菜单的接管／释放、“会话控制”页（`AdvancedScreen`：执行控制权核对、检查）、独立 `reconcileManaged` | `catalog_create_test`、`conversation_redesign_test`（第一条消息只发一次、失败留草稿）；Agent路由契约；Claude fingerprint+显式确认；未知核对不重发，`reconciled:false`保留未确认状态；无真实付费模型任务 |
| 模型、effort、权限、协作模式、service tier | 会话设置弹层（“更多”菜单与输入区模型胶囊共用，`showSessionSettings`） | 只提交已编辑且writable字段；绑定读取revision；Codex与Claude分开处理 |
| 插入、队列、目标、命名、归档、分叉 | 运行中发送菜单（插入、加入队列）；“更多”菜单与 `ConversationControls`（目标、队列弹层、重命名、归档、分叉） | 高级控制测试及协议路由；队列只排序pending项目，Claude暂停/继续与Codex启动各自门控 |
| 图片/文件选择、上传、取消、移除、资源引用 | 输入区＋菜单（文件、照片、拍照、工作区资源、引用历史记录）、附件卡片、`ResourcePicker` | 流式上传/取消、版本删除、授权和主机隔离；系统选择器真机待验收 |
| 工作区文件、产物、diff | `FilesScreen`：变更｜产物｜文件，变更排第一；来源菜单（工作目录、暂存区、指定提交 SHA）；`parseUnifiedDiff` 按文件拆分并统计 +/−，汇总文件数与增删行；截断、编码损失、子模块提示，非 Git 仓库与无改动分别说明；只读说明；`DiffScreen`（新旧行号、增删底色、hunk 头、未改动行数、自动换行切换、上一个／下一个文件、复制与分享本文件补丁，二进制文件说明）；顶层文件入口与授权工作区选择 | `diff_parse_test`（路径引号/空格/重命名/二进制/CRLF）、`files_changes_test`（来源切换、提交、非仓库、行号与切换文件、复制提示、撤销后隐藏、320 宽 1.8 倍字）、controller测试，空catalog的无会话根目录、撤销和迟到隔离；目录/分页；主机引用ID不接受手机任意路径 |
| 文本、图片、HTML、音视频、下载分享 | `ArtifactPreviewScreen` | HTTPS独立transport、无控制凭据、拒绝redirect、票据/权限撤销测试；系统媒体/分享真机待验收 |
| PDF | 通过主机票据保存或分享给系统应用 | 与现有Web的打开/下载行为一致；不声称提供内嵌PDF阅读器 |
| 搜索、全文历史、覆盖状态、相邻记录、上下文引用 | 标签栏搜索按钮打开 `SearchView`：搜索框停靠底部，范围「会话｜全文」，筛选弹层（工作区、Agent、消息类型、包含归档）与可移除的筛选标签，匹配的会话与匹配的消息（片段高亮），索引覆盖说明；「引用历史记录」用同一页面的全文模式（`HistorySearchScreen`）；`HistoryRecordScreen` 结果定位（第 i / N 条、上一条／下一条、前后记录、分享、在对话中查看、已选字数与 8 KiB 上限、引用到会话）；`HistoryController` | `search_result_test`、`inbox_search_test`、`files_history_screen_test`（筛选、撤销后关闭筛选弹层、引用校验）、`history_controller_test`：哈希、UTF-16边界、8KiB片段、server resolve、撤销与迟到搜索隔离 |
| 四语言、深浅主题、大字号、减少动效/透明度、关于 | 「我的」偏好分组（外观分段、减少透明度、减少动态效果、语言）与支持分组（诊断信息、关于与开源许可 `showLicensePage`）；`Preferences`、`lib/l10n/*.arb`（gen-l10n 生成 `AppLocalizations`）、`flutter_adaptive_liquid_glass` | `l10n_test` 检查四语言键一致、语言选择、英文复数与错误码映射；四语言Widget及320宽1.8倍字、偏好持久化竞态；`account_computers_test`；模拟器主题/弹窗实际操作 |
| iOS26+原生tab及玻璃；旧iOS/Android拟玻璃 | pub.dev 包 `flutter_adaptive_liquid_glass: ^0.5.0`，锁文件固定实际版本 | 上游真实 `UITabBarController`；原生与fallback单独验收；原生选中图标回归 |
| 前后台、断线、切换、系统返回 | App/Conversation lifecycle + router | 模拟器集成、订阅取消、身份与授权切换测试；实体系统键盘组合输入仍需验收 |

下载/导出单文件上限为64MiB，超限明确报错；上传沿用主机100MiB限制。历史引用最多5条，引用与最终消息限制由主机协议校验。后台推送、商店发布、生产部署和公共组件发布不属于本轮范围。
