# 原生账号流程（0.2.1+3）

> 本文原始验收对应更名前的版本；当前 remote 包名、客户端标识及新旧兼容规则见 [远程客户端身份](REMOTE_IDENTITY.md)。
登录、注册、恢复密码使用 Flutter 页面。登录第一步只输入账号密码；密码通过后，已启用双重验证的账号才进入仅填写动态验证码的第二步。恢复码只用于忘记密码时重设密码，不作为登录或敏感操作重新认证的替代因子。账号请求只发送到配置的 API origin，不打开账号网页，不伪造网页 Origin 或使用网页 Cookie。文件预览仍保留自己的 WebView。

## 接口与兼容

| 接口 | 合同 |
| --- | --- |
| `GET /v1/auth/native/config?clientId=…` | `{nativePasswordAuth:true, signup:{enabled:true, requiresCode:false}}`；旧服务返回 `requiresCode:true` 时只提示服务需要更新 |
| `POST /v1/auth/native/login`（第一步） | `clientId, username, password`；无需 2FA 时返回现有令牌；需 2FA 时返回 `{requiresTotp:true, challengeToken, expiresIn:300}`，不创建登录 |
| `POST /v1/auth/native/login`（第二步） | `clientId, challengeToken, totp`；验证码通过后返回 `accessToken, refreshToken, expiresIn, account`，不再次发送密码 |
| `POST /v1/auth/native/signup` | `clientId, username, password`；201，令牌／账号加 `recoveryCodes` |
| `POST /v1/auth/native/reset` | `clientId, username, password, recoveryCode`；`{ok:true}`，完成后重新登录 |

令牌刷新仍走 `/v1/auth/token`，存储键继续按 API origin 与 client ID 隔离，旧 mobile 刷新令牌无需迁移。原生入口拒绝 Origin、Cookie 和 Authorization；固定 client ID 不构成秘密，也不能由客户端选择会话权限。正式身份为 `agentkib-mobile-ios`／`agentkib-mobile-android`；开发身份加 `-dev`，仅测试后端显式启用时接受。

后端保留网页与旧移动／桌面 PKCE 登录以及既有账号密码加 TOTP 的单请求兼容；恢复码登录和恢复码重新认证已禁止。旧服务未提供 challenge 时仍可完成无 2FA 登录，不猜测账号是否启用 2FA。该版本 App 已删除账号认证浏览器依赖、Android 回调 Activity 和 iOS 回调 URL scheme。

## 失败和敏感数据

密码在提交后即清空，第二步只持有内存中的短期 challenge，不保留密码。challenge 最多有效五分钟，退出、返回第一步、切换账号、过期或未知结果时清理；迟到响应不能恢复旧 challenge 或登录其他身份。验证码和密码恢复页的恢复码只存当前页面内存，退出或完成流程清理，不写诊断、日志或偏好设置。访问令牌留内存，刷新令牌进入系统安全存储，刷新结果不明时不重放旧令牌。

登录、注册和重置不会自动重试。离页使未完成认证失效，迟到响应不能登录已退出的页面或覆盖其他账号。注册结果不明时账号可能已创建：使用刚设置的密码登录，再到安全设置显式重新生成恢复码，旧码会失效。重置结果不明时先尝试新密码登录，不重复提交一次性恢复码。

注册成功先存好刷新令牌，再显示一次性恢复码并要求确认保存。若安全存储失败或进程被回收，重新登录后生成新的恢复码。恢复码重置撤销全部旧会话并移除遗失的 TOTP，之后必须用新密码重新登录。验证码错误可由用户重新输入并主动提交；challenge 过期或连续失败达到服务端限制时返回第一步。结果不明不会重复发送 challenge 或验证码。

## 本地验收

```sh
flutter analyze
flutter test
AGENTKIB_BACKEND_SOURCE=../agentkib-backend \
  flutter test tool/integration_account/account_service_test.dart
node --test tool/beta/smoke.test.mjs
flutter test integration_test/native_auth_flow_test.dart --flavor dev \
  --dart-define-from-file=tool/beta/compile-only-defines.json -d <dedicated-device>
```

账号集成使用真实后端路由、密码哈希、事务和临时内存数据库，测试原生注册→退出→登录→刷新→安全设置→恢复码重置→登录→退出。默认不传注册策略配置即开放注册，新账号固定三台电脑配额；旧注册字段不能改变权限或配额。合成账号凭据通过私有临时文件传递，停机删除。HTTPS smoke 同时验证原生密码登录与旧 Cookie／PKCE 兼容，保持严格 CA 与 hostname 校验。

完整 App 导航回归验证：从“我的”登录仍返回“我的”，注册恢复码不被账号身份变化导航抢先关闭；只有原身份失效／替换时才安全返回电脑页，迟到的旧导航不能覆盖新身份。独立审查发现的安全存储异常、HTTP 429 提示及入口导航问题均已补回归。

模拟器测试使用合成 HTTP 响应和内存凭据，在真实 App 路由及原生／fallback 组件上运行，覆盖表单输入、主题切换和恢复码确认。UIKit 按钮使用公开 action 驱动，不把它记作物理触摸命中验证；系统密码自动填充、中文输入组合、Keychain／Keystore 锁定及进程回收还需实体设备验收。

本次模拟器结果：iOS 27 原生玻璃、iOS 18.6 fallback、Android API 35 fallback 的 `native_auth_flow_test` 均通过。全程使用 Mobile 专用设备，没有操作组件或其他项目的模拟器。后端账号单测 30 项通过，PostgreSQL／旧桌面兼容检查 75 项中 73 通过、2 项可选环境检查跳过；真实账号集成 1 项和 HTTPS smoke 4 项通过。

最终 App `flutter analyze` 无问题，`flutter test` 260 项通过。经用户同意，纳入独立组件任务完成的 pub.dev `0.1.1` 迁移：锁文件归档 SHA-256 为 `cf743696fb3bc5ceb4731b4cf47c633b82ee874421d5d4035d2d57f88fa8f37b`，构建元数据使用该身份。与模拟器验收时原 Git 版本相比，`lib/` 与 iOS 实现相同，仅 podspec 发布配置变化；双端 Release 从最终锁文件重新构建。

## 生产启用

发布顺序为先部署后端移动会话适配及四个原生入口，再安装新版 App。此次后端修改仅保留本地，没有提交或部署。接口缺失时 App 显示账号服务需要更新，不跳转网页，也不将配置错误当成密码错误。

正式构建使用 `prod` 与 `AGENTKIB_DEV=false`，默认 API 为 `https://api.agentkib.com`，不包含测试 CA。不需要账号网页的 `#/native` 入口即可完成新版登录。账号注册固定开放，不需要邀请码；恢复码和电脑八位配对码保持各自用途。

最终产物的 App 源码 SHA、组件版本及包归档 SHA-256、校验值、构建与设备验收记录随本地交付目录保存。当前组件使用 pub.dev `0.1.1`，构建元数据的 `AGENTKIB_GLASS_SHA` 记录其归档 SHA-256；旧产物身份以各自 manifest 为准。编译和签名成功不代表真实设备已安装或生产登录已验证。

## 2026-11-02 整合补充

账号 token 与电脑 Cookie／CSRF 仍分离，不互相转发。P8 增加配对生命周期归属：登录期间使用的电脑归入当前登录；确定退出、授权被拒或切换登录后，结束旧配对，保留电脑条目供重新配对。刷新结果不明不会立即删除配对，但重新登录属于新的登录。

主机 `account-binding` 仅在其支持时使用，404 保持旧主机兼容；尚未绑定的 200 响应允许后续刷新重试。电脑端主线尚不含该路由，本次不把主机端自动续期和账号撤销视为已端到端验证。详见 [整合记录](INTEGRATION_2026_11_02.md)。

## 2026-11-03 官方中继登录与月用量

官方中继改用后端签发的两分钟 PKCE + 主机挑战 proof，手机与电脑必须为同一账号，随后仍需独立配对。仅 sessionId 的旧接口只保留给独立旧主机；官方域名或声明 `accountLogin` 的主机不能降级使用它。上述 11 月 2 日的兼容记录不代表官方中继允许跳过 proof。已有配对可补登录证明，明确的 `account_login_required` 不删除配对，云令牌始终不发给电脑。月用量来自单独账号接口，初值 100 GB，可由服务端全局调整，界面隐藏电脑配额但后台仍保留原逻辑。接口、LAN 冷启动边界和验证入口见 [官方中继用量与登录](RELAY_USAGE.md)。

## 2026-11-04 两步登录本地回归

账号服务真实回归入口：

```sh
AGENTKIB_BACKEND_SOURCE=/path/to/account-login-backend \
  flutter test tool/integration_account/account_service_test.dart \
  --plain-name 'native signup, two-step login, rotation and recovery reset against real backend'
```

该用例使用临时真实 HTTP 后端，完成注册、令牌轮换、启用 TOTP、两步登录（含错误验证码）、恢复码重设密码及新密码登录。用例不访问生产账号。文件中其他月流量和真实主机用例还需要带相应功能的后端源码及电脑端源码，不能用只包含账号认证能力的分支替代，也不能将按名称选择运行记作完整联调通过。

发布顺序为后端两步认证能力 → 账号网页与 Flutter。未提供 challenge 的旧服务仍支持无 2FA 登录；已启用 2FA 的账号需先升级服务端，客户端不通过猜测或重发密码绕过第二步。

## 2026-11-06 登录恢复修正

以 [登录恢复](RELAY_USAGE.md#登录恢复) 为当前契约：缓存优先，未知刷新不删除身份；新服务使用稳定请求 ID 恢复最近一轮 token 轮换，旧服务未知轮换封存。同账号重登保留有效配对，明确退出、撤销和切换账号仍结束旧授权。上面的历史验收记录不代表普通 401 或临时故障仍会清除登录。
