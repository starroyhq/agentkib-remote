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
