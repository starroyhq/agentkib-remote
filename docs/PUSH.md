# 通知与实时活动（iOS）

电脑上的会话等待你处理、或看到在运行的一轮完成或失败时，手机收到提醒；会话工作时，锁屏和灵动岛显示实时活动。只有 iOS，Android 暂不支持。

## 怎么送到

1. 手机登录账号后，把 APNs 令牌登记在这次登录下（`POST /v1/account/push`）：提醒令牌，以及 iOS 17.2+ 的实时活动 push-to-start 令牌。登记时附带 `reportKey`（32 字节随机数，存在钥匙串，中继只存哈希）。每次登记整条替换中继里的记录，所以启动后启动令牌没定下来之前不登记：实时活动令牌流的第一个值到了，或者等满 5 秒（这时用系统同步读到的值，没有就只登记提醒令牌），再一次登记完整的令牌。之后令牌变化时重新登记；距中继上一次确认超过 6 小时，回前台或重连电脑时也会重新登记同一组令牌。
2. 手机连上一台提供通知的电脑时（`GET access` 带 `push`，需要经官方中继配对并绑定同一账号），用 `POST push/subscribe` 把自己的 X25519 公钥和选择交给电脑，`ref` 是电脑的中继设备 ID。每次启动对每台电脑订阅一次；电脑对同样的选择不做改动。没连过的电脑不会通知这台手机。
3. 电脑决定何时通知，提醒内容用手机公钥加密后经中继交给 APNs；实时活动的内容按 Apple 规定是明文，只有数量、时间和至多一个会话标题；远程开始实时活动时，中继还在 `attributes` 里以明文带上电脑的中继设备 ID 和已登记的电脑名称，经 APNs 送到手机。格式见桌面仓库 `docs/remote/phone-access.md` 的“手机通知”。
4. 通知服务扩展（`ios/NotificationService`）用钥匙串里的私钥打开提醒，显示会话标题、电脑名称和状态。终端 Claude 的只读提问与审批可显示主机提供的摘要，缺少有效摘要时显示相应状态。只读通知的操作为点按后打开该会话。打不开提醒时显示 App 自带的通用文字（`AGENTKIB_PUSH_TITLE`／`AGENTKIB_PUSH_BODY`）。正在看的那个会话的提醒不弹横幅。
5. 电脑远程开始实时活动后，iOS 在后台唤醒 App 交出这个活动的更新令牌。这时 Flutter 可能没有运行、账号令牌也不能用（刷新令牌会轮换），所以由原生代码（`PushBridge.swift` 的 `ActivityReporter`）凭 `reportKey` 调用 `POST /v1/push/activity`；活动被移除或结束时调用 `/v1/push/activity/remove`。实时活动小组件在 `ios/LiveActivity`。

退出登录或换账号时清除原生报告设置并立即结束所有实时活动；中继的令牌随登录一起删除。

## 设置

“我的 › 偏好设置”里有“通知”和“实时活动”两个开关，默认打开：

- iOS 第一次询问通知权限的时机：连上一台提供通知的电脑时，或在这里打开“通知”时。系统里关掉后，打开开关会跳到本 App 的系统设置页。
- “实时活动”需要 iOS 17.2；系统设置里关掉后同样跳转。
- 中继还没开通推送时，“通知”下方显示“通知服务暂不可用”。被拒绝的登记 5 分钟后再试；还不支持推送的中继（404）一天后或下次启动再试，所以 App 可以先于中继发布。

## 上线前（Apple Developer）

团队、证书和密钥由开发者账号和本机签名配置管理。真机和 TestFlight 构建需要与以下权限匹配的描述文件。App Group 及其他 App Store 审核和验收事项见 [iOS 1.0 上架清单](APP_STORE_1_0.md)。

1. 给 `ai.agentkib.remote` 和 `ai.agentkib.remote.dev` 的 App ID 打开 Push Notifications。分发时用自动签名登记两个扩展的 App ID：`<App ID>.NotificationService`、`<App ID>.LiveActivity`。
2. 钥匙串共享组：App 和通知服务扩展都声明 `$(AppIdentifierPrefix)<App ID>.push`（`Runner.entitlements`、`NotificationService.entitlements`），自动签名会写进描述文件。
3. 在中继核对已有的 APNs 认证密钥（.p8）、签名团队和生产主题（见后端仓库 `docs/ACCOUNT-OPERATIONS.md` 的推送通知一节）。App 按描述文件里的 `aps-environment` 报告用沙盒还是生产网关；App Store 和 TestFlight 版本没有描述文件，按生产处理。
4. `Runner.entitlements` 写的是 `aps-environment = development`，导出 App Store 版本时由分发描述文件改为生产。

## 已验证与待验收

- `test/push_controller_test.dart`：登记与重新登记、令牌未到时不注销、冷启动等启动令牌定下来再登记、在途登记后接着登记新令牌、6 小时没确认重新登记、订阅与取消、权限只问一次、拒绝后 5 分钟再试、旧中继一天后再试、换账号与退出、点按通知、旧中继没有可注销的令牌。
- `packages/agentkib_client/test/push_subscription_test.dart`：`access.push` 解析（新版本和格式不对都当作没有），订阅请求。
- `ios/RunnerTests/PushEnvelopeTests.swift`：打开电脑测试里的同一个密文样本；换电脑 ID、换密钥、篡改都打不开。
- `ios/RunnerTests/RunnerTests.swift`：启动令牌以流为准、流不来时同步值兜底、迟到的旧流事件不覆盖新值、等待结束一定通知 Flutter。
- 模拟器构建（dev，未签名）通过，两个扩展嵌入 `Runner.app/PlugIns`，版本号与 App 一致。

真实 APNs、真机后台唤醒报告令牌、锁屏和灵动岛的实际显示，要等密钥和证书就绪后在真机上验收。
