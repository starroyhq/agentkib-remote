# AgentKib 远程客户端身份

手机桌面和 App 内继续显示 **AgentKib**；工程中的客户端角色使用 **Remote**。

| 项目 | 正式版 | 开发版 |
| --- | --- | --- |
| Dart 包名 | `agentkib_remote` | 同正式版 |
| iOS Bundle ID / Android applicationId | `ai.agentkib.remote` | `ai.agentkib.remote.dev` |
| iOS 账号 clientId | `agentkib-remote-ios` | `agentkib-remote-ios-dev` |
| Android 账号 clientId | `agentkib-remote-android` | `agentkib-remote-android-dev` |

电脑端继续使用 `AgentKib` / `ai.agentkib`。

## 安装与账号兼容

旧版 `com.agentkib.mobile` 与当前 `ai.agentkib.remote` 是两个独立应用，可以并存。当前版本需要重新登录与配对，不跨包复制账号令牌或电脑凭据；iOS 真机签名需使用覆盖新 Bundle ID 的描述文件。

官方账号服务使用 `agentkib-remote-*` 白名单（并兼容旧 `agentkib-mobile-*` 刷新令牌）；刷新令牌绑定签发时的 `clientId`，不能跨 ID 刷新。App 只发起 `agentkib-remote-*` 原生登录，不使用浏览器回调；开发版 `clientId` 在正式服务上被拒绝。
