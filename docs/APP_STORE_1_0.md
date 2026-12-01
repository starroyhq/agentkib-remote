# iOS 1.0.0 上架与内部验收

## 开发者账号与签名

先在 App Store Connect 核对 `ai.agentkib.remote` 的 App 记录、已有构建号和可用的内部测试用户。签名使用该 App 记录所在团队，`ios/Flutter/Signing.local.xcconfig` 留在本机。

| 环境 | App Group | 成员 |
| --- | --- | --- |
| 开发 | `group.ai.agentkib.remote.dev.widgets` | `ai.agentkib.remote.dev`、`ai.agentkib.remote.dev.LiveActivity` |
| 正式 | `group.ai.agentkib.remote.widgets` | `ai.agentkib.remote`、`ai.agentkib.remote.LiveActivity` |

Runner 的 App ID 启用 Push Notifications。每种环境的 Runner、`.NotificationService` 和 `.LiveActivity` 都使用显式 App ID 和对应的描述文件。通知扩展沿用和 Runner 共享的 `.push` 钥匙串组。实时活动和桌面小组件扩展仅加入对应环境的 App Group。若 Xcode 自动签名不能登记组或更新描述文件，由团队的 Account Holder 或 Admin 完成 [App Group 登记与关联](https://developer.apple.com/help/account/identifiers/register-an-app-group/)。

签名预检已通过 Xcode 自动签名。开发构建验证了开发 App Group 和沙盒 APNs，正式 IPA 验证了三个显式分发描述文件、正式 App Group 和生产 APNs。

从干净提交按 [iOS 构建说明](../ios/README.md) 生成 `prod` 构建元数据，用 `prod` scheme 和 `Release-prod` 归档。选择一个未使用且高于已上传构建的构建号，使 `pubspec.yaml`（含构建元数据）、Runner 与两个扩展的显示版本和构建号一致。归档后先核对符号，再以 App Store Connect 分发方式**导出到本地**。对解包后的 IPA 检查以下项目。

- `codesign --verify --deep --strict` 通过。Runner 和两个扩展的签名团队一致，三个包的标识、版本与构建号正确，签名没有开发调试权限。
- Runner 签名的 `aps-environment` 为 `production`。Runner 与 `.LiveActivity` 都有正式 App Group，Runner 与 `.NotificationService` 有相同的 `.push` 钥匙串组。
- 查归档里 Flutter 与各个插件的 `PrivacyInfo.xcprivacy`，用 Xcode 的归档隐私报告核对 SDK 实际声明。按实际调用填写必需理由 API 和数据收集分类。隐私报告也作为 App Store 隐私标签的核对材料。
- 核对生产中继的 APNs 主题、团队和生产环境支持。真实送达用内部测试验证。

## 审核演示和备注

准备一台持续在线的专用演示电脑，安装发版桌面候选版，配置正式账号中继和合成会话。给审核单独的账号，只关联这台电脑。演示工作区隔离个人文件、生产凭据和其他主机，只用低权限的无害审批示例。审核期间保持中继和演示服务在线。

配对码是一次性的，5 分钟后过期。在演示电脑「设置 → 远程连接 → 连接手机」选「完整控制」并点「重新生成」，即可签发新码。审核员自助取码需要另行部署审核专用、需认证的页面，在演示主机本地调用现有流程并限制频率。若由值班人员提供新码，应先向 Apple 确认审核安排。正式审核前，用一部未配对的设备在外网演练。锁定电脑或让它闲置两分钟，再触发锁屏审批。选择运行至少一分钟的任务验证实时活动。附一段拍摄实体设备配对和操作的短视频，供审核员对照。

> AgentKib is a native companion to the AgentKib desktop app. It presents structured conversations and approvals from your paired computer. Sign in with the review account provided in App Review Information. Open Computers, select Review Mac, and tap Connect. Open the private pairing page using the access details below and enter its current eight-digit code. Open the Review Project conversation and send the sample message shown on the pairing page. Start the sample approval, lock the phone, then respond to the notification. For Live Activity updates, run the longer sample for at least one minute on iOS 17.2 or later. Add AgentKib from the widget gallery and tap it to open the inbox. The review Mac is hosted for you. You do not need your own computer. To test account deletion, register a separate test account and open Account → profile → Security → Delete account.

## 隐私材料、出口合规和截图

- **政策与删除**：在 `https://agentkib.com/privacy` 发布无需登录的正式政策，检查 App 内「账号 → 设置 → 隐私政策」和 App Store Connect 的隐私政策 URL 都能打开。政策需写明数据种类、用途、处理方、保留与删除期限、账号删除路径和联系信息。账号删除已有原生入口，生产注册已启用。删除撤销登录、配对与凭据，用户名有 30 天防冒用保留。用独立测试账号端到端验收，保留审核用账号。
- **营养标签**：核对与账号关联的用户名和用户 ID、设备 ID、APNs 与实时活动令牌、使用量及账号安全记录，按实际数据用途填 App Functionality 等类别。诊断导出由用户发起。主机和设备可处理对话与文件，官方中继转发流量，告警内容由主机加密，实时活动字段可含电脑标识或名称、数量、时间和等待类别，部分旧版主机还会发送会话标题；远程开始实时活动时，电脑的设备 ID 和名称以明文经 APNs 送到手机。手机在钥匙串里按电脑缓存会话目录（标题、时间等白名单字段，不含正文，见 [目录快照](CATALOG_SNAPSHOTS.md)），这份缓存不离开设备。核对手机只把选定内容发给用户授权的电脑，以及电脑所选第三方 Agent 可能处理这些内容的路径，并据此核对 Apple 5.1.2(i) 的披露和同意要求。发布负责人需结合后端日志、备份、留存设置和最终归档的第三方 SDK 校对标签。按 [Apple App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/) 的“收集”定义填写。
- **出口合规**：问卷涵盖 Flutter/Dart 的 TLS、依赖里的密码学，以及通知扩展通过 Apple CryptoKit 使用的 X25519、HKDF-SHA256 和 AES-256-GCM。由团队在 App Store Connect 确认实际分类和上架地区（含法国），按要求提供文件或批准的合规代码。问卷结论确定后再设置相应 Info.plist 值。 [Apple 出口合规](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/)
- **截图**：使用真实发版 UI 与隔离演示数据。按提交当天的规格核对 iPhone 必填档与 13 英寸 iPad。当前 Apple 规格列出中尺寸灵动岛 iPhone 的 1206×2622 或 1179×2556，以及 iPad 的 2064×2752 或 2048×2732（均为竖屏）。另准备一套大尺寸灵动岛 iPhone 的 1290×2796 图，以覆盖大屏栏位及其回退要求。优先展示会话和等待处理的审批，核对每种设备裁切和排版。 [Apple 截图规格](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/)

## TestFlight 与真机门槛

1. 用户确认归档版本和授权上传后，在 Xcode Organizer 选择 `Distribute App → App Store Connect`，或用 Transporter 上传已验证的 IPA。若计划用同一构建提交审核，使用普通分发构建，只把它分配给内部测试组。
2. 在 App Store Connect 检查处理状态及出口合规，选择构建并添加有访问权限的内部测试用户。用户在真机打开 TestFlight 安装。 [Apple 内部测试](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/)
3. 配对正式中继上的候选桌面，验证冷启动、后台和锁屏送达，批准和拒绝各产生一次正确回执。覆盖临时断网、过期和撤销配对。验证实时活动启动、更新、结束及取消配对清理，最后添加桌面和锁屏小组件，确认点按打开收件箱。现有小组件是快捷入口。

[Apple 审核材料](https://developer.apple.com/help/app-review/before-submitting-for-review/complete-review/) · [Apple 应用内账号删除](https://developer.apple.com/support/offering-account-deletion-in-your-app/)
