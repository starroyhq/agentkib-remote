# 原生账号流程

> 当前 remote 包名、客户端标识及新旧兼容规则见 [远程客户端身份](REMOTE_IDENTITY.md)；官方中继用量与云登录证明见 [官方中继用量与登录](RELAY_USAGE.md)。
登录、注册、恢复密码使用 Flutter 页面。登录第一步只输入账号密码；密码通过后，已启用双重验证的账号才进入仅填写动态验证码的第二步。恢复码只用于忘记密码时重设密码，不作为登录或敏感操作重新认证的替代因子。账号请求只发送到配置的 API origin，不打开账号网页，不伪造网页 Origin 或使用网页 Cookie。文件预览仍保留自己的 WebView。

## 接口与兼容

| 接口 | 合同 |
| --- | --- |
| `GET /v1/auth/native/config?clientId=…` | `{nativePasswordAuth:true, signup:{enabled:true, requiresCode:false}}`；旧服务返回 `requiresCode:true` 时只提示服务需要更新 |
| `POST /v1/auth/native/login`（第一步） | `clientId, username, password`；无需 2FA 时返回现有令牌；需 2FA 时返回 `{requiresTotp:true, challengeToken, expiresIn:300}`，不创建登录 |
| `POST /v1/auth/native/login`（第二步） | `clientId, challengeToken, totp`；验证码通过后返回 `accessToken, refreshToken, expiresIn, account`，不再次发送密码 |
| `POST /v1/auth/native/signup` | `clientId, username, password`；201，令牌／账号加 `recoveryCodes` |
| `POST /v1/auth/native/reset` | `clientId, username, password, recoveryCode`；`{ok:true}`，完成后重新登录 |

令牌刷新仍走 `/v1/auth/token`，存储键继续按 API origin 与 client ID 隔离。原生入口拒绝 Origin、Cookie 和 Authorization；固定 client ID 不构成秘密，也不能由客户端选择会话权限。当前正式身份为 `agentkib-remote-ios`／`agentkib-remote-android`；开发身份加 `-dev`，仅测试后端显式启用时接受。

后端保留网页与旧移动／桌面 PKCE 登录以及既有账号密码加 TOTP 的单请求兼容；恢复码登录和恢复码重新认证已禁止。旧服务未提供 challenge 时仍可完成无 2FA 登录，不猜测账号是否启用 2FA。该版本 App 已删除账号认证浏览器依赖、Android 回调 Activity 和 iOS 回调 URL scheme。

## 失败和敏感数据

密码在提交后即清空，第二步只持有内存中的短期 challenge，不保留密码。challenge 最多有效五分钟，退出、返回第一步、切换账号、过期或未知结果时清理；迟到响应不能恢复旧 challenge 或登录其他身份。验证码和密码恢复页的恢复码只存当前页面内存，退出或完成流程清理，不写诊断、日志或偏好设置。访问令牌留内存，刷新令牌进入系统安全存储，刷新结果不明时不重放旧令牌。

登录、注册和重置不会自动重试。离页使未完成认证失效，迟到响应不能登录已退出的页面或覆盖其他账号。注册结果不明时账号可能已创建：使用刚设置的密码登录，再到安全设置显式重新生成恢复码，旧码会失效。重置结果不明时先尝试新密码登录，不重复提交一次性恢复码。

注册成功先存好刷新令牌，再显示一次性恢复码并要求确认保存。若安全存储失败或进程被回收，重新登录后生成新的恢复码。恢复码重置撤销全部旧会话并移除遗失的 TOTP，之后必须用新密码重新登录。验证码错误可由用户重新输入并主动提交；challenge 过期或连续失败达到服务端限制时返回第一步。结果不明不会重复发送 challenge 或验证码。

## 本地验证

```sh
flutter analyze
flutter test
node --test tool/beta/smoke.test.mjs
flutter test integration_test/native_auth_flow_test.dart --flavor dev \
  --dart-define-from-file=tool/beta/compile-only-defines.json -d <dedicated-device>
```

如同时持有私有账号后端源码（`agentkib-backend`），还可运行端到端真实账号集成测试：

```sh
AGENTKIB_BACKEND_SOURCE=/absolute/path/to/agentkib-backend \
  flutter test tool/integration_account/account_service_test.dart
```

模拟器测试使用合成 HTTP 响应和内存凭据，在真实 App 路由及原生／fallback 组件上运行，覆盖表单输入、主题切换和恢复码确认。系统密码自动填充、中文输入组合、Keychain／Keystore 锁定及进程回收仍需在真机上验证。

## 账号绑定与恢复契约

- 账号 token 与电脑 Cookie／CSRF 始终分离，不互相转发。登录期间使用的电脑归入当前登录；确定退出、授权被拒或切换登录后，结束旧配对并保留电脑条目供重新配对。
- 官方中继使用两分钟一次性 PKCE + 主机挑战 proof，手机与电脑必须为同一账号，并继续保留八位码及电脑批准；`401 account_login_required` 暂停权限但不删除配对 Cookie。
- 刷新令牌与登录恢复以 [登录恢复](RELAY_USAGE.md#登录恢复) 为当前契约：缓存优先，未知刷新不删除身份，业务写请求从不自动重发。
