# AgentKib 远程客户端身份

手机桌面和 App 内继续显示 **AgentKib**；工程中的客户端角色使用 **Remote**。

| 项目 | 正式版 | 开发版 |
| --- | --- | --- |
| Dart 包名 | `agentkib_remote` | 同正式版 |
| iOS Bundle ID / Android applicationId | `ai.agentkib.remote` | `ai.agentkib.remote.dev` |
| iOS 账号 clientId | `agentkib-remote-ios` | `agentkib-remote-ios-dev` |
| Android 账号 clientId | `agentkib-remote-android` | `agentkib-remote-android-dev` |

电脑端仍为 `AgentKib` / `ai.agentkib`。本轮不更名 GitHub 仓库或现有分支，不修改玻璃组件。

## 安装与账号兼容

旧版 `com.agentkib.mobile` 与本版是两个独立应用，可以并存。本版需要重新登录、重新配对，不跨包复制账号令牌或电脑凭据。iPhone 真机签名需要覆盖新 Bundle ID 的描述文件；旧签名包不代表新身份已验收。

后端先增加新 `agentkib-remote-*` 白名单，保留旧 `agentkib-mobile-*` 与旧 PKCE 回调。刷新令牌继续绑定签发时的 clientId，不能换一个 ID 刷新旧令牌。`kind: mobile`、`mobile_login` 和开发开关保留为历史协议字段，权限及数据库结构不变。

App 只发起新的 remote 身份登录；账号会话列表识别新旧 ID。开发 clientId 在生产仍被拒绝。原生账号表单不注册或打开浏览器回调，新旧 PKCE 回调映射只供后端兼容协议使用。

`NATIVE_AUTH.md`、`MOBILE_BETA.md` 与旧交付记录中的包名、SHA、产物及验收结果属于更名前版本，不追溯替换；本次验证单独记录。

## 2026-10-10 验证

源码提交 `2b8fb00a2e061ffe6670b5f7d63e7fb1668a0c29`，版本仍为 `0.2.1+3`。Flutter 3.41.9 / Dart 3.11.5；玻璃组件 0.1.1，锁文件归档 SHA-256 为 `cf743696fb3bc5ceb4731b4cf47c633b82ee874421d5d4035d2d57f88fa8f37b`。正式验收未使用本地依赖覆盖。

- `flutter analyze` 通过；`flutter test` 262 项通过。
- `AGENTKIB_BACKEND_SOURCE=../agentkib-backend flutter test tool/integration_account/account_service_test.dart` 通过，使用隔离合成账号验证 remote 注册、登录、刷新、安全设置、恢复和退出。
- `flutter build apk --debug --flavor prod|dev --dart-define-from-file=build/metadata/remote-prod|dev.json` 两种构建通过；metadata 使用各自环境单独生成。`aapt dump badging` 确认正式 ID、开发 ID、`AgentKib` 标签及 `ai.agentkib.remote.MainActivity` 启动入口。
- iOS 各环境先执行 `flutter build ios --simulator --debug --config-only`，随后 `xcodebuild` 使用 `prod` / `dev` scheme、`Debug-prod` / `Debug-dev`、`iphonesimulator`、`ARCHS=arm64`、`CODE_SIGNING_ALLOWED=NO`；两种构建通过。构建出的 Info.plist 确认相应 Bundle ID 与 `AgentKib` 显示名。
- 独立审查未发现迁移遗漏；新旧 clientId 不跨用刷新令牌，App 的账号及平台存储保持隔离。

本地 Android 产物位于 `build/delivery-remote-identity/`，相邻 `prod-metadata.json` / `dev-metadata.json` 记录构建身份：

| 文件 | SHA-256 |
| --- | --- |
| `AgentKib-0.2.1-remote-prod-debug.apk` | `2bce598dca54527528e7a5d43bc696dcf3a46c07f44c15e68c7c764b73c58e04` |
| `AgentKib-0.2.1-remote-dev-debug.apk` | `4f275bd1f22060c407c6dc7d85d6d66bc82b9ab3330ce499685645ece96b12f5` |

iOS 模拟器产物在 `build/remote-ios/Build/Products/Debug-{prod,dev}-iphonesimulator/Runner.app`。这些是本次命名迁移的 Debug 编译验收产物，不是签名 Release IPA；新 Bundle ID 的真机签名、安装与登录未在本轮验证。

后端 `464bd9b20a89a82bccf81bb3f72abc6ecf598958` 已通过 Git 部署到生产 broker。公网 HTTPS 健康 200；新旧四个正式 clientId 的配置查询均 200，四个开发身份均 400 `invalid_client`，新身份带浏览器 Origin 均 403 `origin_denied`。未创建或修改生产测试账号。此次仅更新 broker，账号网页的新会话标签和 PKCE 页面适配仍需另行部署；不影响本版原生账号流程。
