# 官方中继用量与登录

官方账号服务的全局月流量初值为 100 GB，实际值由服务端配置并通过 `GET /v1/account/relay-usage` 返回；App 不写死额度，也不提供账号级覆盖、套餐或支付。UTC 自然月重置，GB 使用十进制字节。同账号所有电脑的 control/preview 双向中继共享额度，LAN 直连不计入。电脑数量配额从界面隐藏，模型及后端原有默认三台的限制保留。

“我的”显示已确认的使用量、额度、余额和重置日期。80% 及以上显示提醒，用完时说明仅中继暂停；读取失败保留上次已确认值并显示余额未确认，不能显示伪造的零用量。旧后端返回 404/405/501 时隐藏模块，登录与密码恢复不受影响。用量缓存按账号代次隔离，退出或切换账号清空，迟到结果不能覆盖较新读取。

## 云登录与配对

官方中继要求手机登录电脑所属账号。账号登录不替代八位配对码，配对也不替代云登录。

1. 电脑 `/api/web/v1/access` 返回 `accountLogin`，包含 `required:true,bound,deviceId,challenge,proofVersion:1`；账号 ID 只可能在已绑定响应出现。
2. App 生成随机 PKCE verifier，用 mobile Bearer 调用 `POST /v1/account/devices/:id/login-proof`，正文只有 `codeChallenge,hostChallenge`。后端验证电脑归属和云登录，返回两分钟一次性 code。
3. App 向该电脑 `POST /api/web/v1/account-binding`，正文为 `code,codeVerifier,hostChallenge,redemptionId`，随后重新读取 access。电脑与后端兑换/验证绑定，App 不向电脑或预览发送云 token。
4. 已配对的旧电脑先补齐云 proof，仍有效的配对无需重新输入八位码；未配对电脑仍需配对和批准。官方域名不能通过旧的仅 sessionId 请求绕过 proof。独立旧主机的可选生命周期接口保持兼容。

明确的 `401 account_login_required` 只暂停权限，不删除配对 Cookie；普通撤权仍清除。账号或云服务暂不可验证不等同于用户主动退出，不自动销毁配对。电脑仍严格遵守原 60 秒安全租约；本轮不增加后端整体断网后的授权宽限。中继切断中的业务控制结果不明时，保留原 requestId 并只核对回执，不自动重发。

## 登录恢复

热重载、进程重启、断网和响应格式错误不代表退出。安全存储保留账号快照、有效的短期凭据，以及刷新前的原 refresh token 和随机请求 ID。新服务通过令牌响应 `refreshRecovery:true` 声明支持恢复；响应丢失后，下次恢复沿用同一个 `refreshRequestId`，取回同一次轮换结果，不创建新登录。无法验证时界面显示正在恢复，已有配对保留；业务写请求从不自动重发。

旧服务未声明恢复能力时，未知轮换被封存，提示重新登录，不能盲目重放旧 token。同账号重新登录更新本机生命周期关联，已有效配对无需重输八位码；主机仍须独立验证该账号的云 proof。切换账号、明确退出、明确撤销及主机 `access_ended` 仍清除旧配对。代理的 HTML 401 或普通 403 只使当前请求失败，不删除凭据。

先部署后端恢复协议，再更新 Electron 与 Flutter。后端回退到不支持恢复的版本可能将尚未完成的恢复请求按旧协议认作重放，因此回退不能承诺无感恢复。已被旧版本删除的凭据不能凭空找回，需要重新登录／配对一次。安全存储损坏及真实卸载后重装仍不属于热重载恢复。

## 用完额度后的 LAN 冷启动

只有经当前 HTTPS 身份和真实 approved access 验证过的 LAN 候选，才能作为可选提示保存在该主机的安全凭据记录中；不保存 approved、CSRF、权限或会话正文。新 App 进程同时尝试公网和已保存候选；候选仅改变 TCP 目标，URL、TLS 主机名和 host-only Cookie 不变。只有新 access 验证当前配对身份、有效权限及云绑定后才读取业务。

提示随配对凭据删除，Cookie 更新保留提示；无效提示仅被丢弃。地址和端口仍可达时，App 重启可在中继不可用时恢复 LAN。电脑私网地址或随机端口变更后需要重新获取可信候选，本轮不扫描网段、不增加发现服务，也不放宽 TLS。退出/撤权和设备租约失效继续阻断直连。

## 验证入口

```sh
flutter analyze --no-pub
flutter test --no-pub
AGENTKIB_BACKEND_SOURCE=/absolute/path/to/agentkib-backend AGENTKIB_DESKTOP_SOURCE=/absolute/path/to/agentkib flutter test --no-pub tool/integration_account/account_service_test.dart
cd packages/agentkib_client
dart test
```

真实账号 fixture 覆盖默认 100 GB 与全局 5 GB 配置、mobile PKCE proof、错误 verifier 不消费、同 redemption 恢复、跨上下文拒绝及退出后绑定失效。另通过真实桌面 WebAccessService/RelayManager 验证 Dart→云 proof→电脑绑定→八位码→目录→退出的完整鉴权流程，缺源码及工具链明确失败。它使用隔离回环 HTTP 拨号并保留原 HTTPS URL 的 Host/Origin/Cookie，不能代替内层 TLS、patched frps 流量切断、数据库持久化或真机网络验收；这些由统一跨项目中继验收分别覆盖。
