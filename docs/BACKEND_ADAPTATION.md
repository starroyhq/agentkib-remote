# 移动账号后端适配交付说明

这些改动保留在相邻 `agentkib-backend` 本地工作区，**未提交、未推送、未部署**。Flutter 仓库的提交不包含后端源码。正式移动账号登录需要后端和账号网页配套发布，另行处理生产部署。

## 增量协议

- `POST /v1/auth/native/authorize`：浏览器 Cookie + Origin + 近期认证签发2分钟有效的单次code，绑定clientId、完整回调、state和S256 PKCE。
- `/#/native`：四语言授权入口；账号网页负责登录、现有注册策略和密码恢复。
- `POST /v1/auth/token`：沿用camelCase JSON。手机兑换/刷新要求注册的clientId；不把本服务假定为OIDC discovery或标准OAuth表单endpoint。
- 正式clientId：`agentkib-mobile-ios`、`agentkib-mobile-android`，唯一回调 `com.agentkib.mobile://auth/callback`。
- 开发clientId各加`-dev`，回调 `com.agentkib.mobile.dev://auth/callback`。只有独立环境同时开启 `RELAY_ACCOUNT_MOBILE_DEVELOPMENT=1` 与网页构建 `AGENTKIB_ACCOUNT_MOBILE_DEVELOPMENT=1` 才可使用，默认关闭。
- 新增`mobile`登录会话与clientId。手机可管理账号和撤销电脑，但不能登记、认领电脑、获取设备证书或把账号登录当远控配对。
- 使用既有JSONB record，不变更SQL schema版本、配额、支付或邀请码政策。旧桌面回环PKCE与无clientId的桌面刷新保持兼容。

## 本地改动范围

`services/relay/src/{accounts,account-http,server}.mjs`、`services/account-web/src/` 与构建配置、对应账号/网页/PostgreSQL测试，以及账号API/运维文档和Compose开发开关。完整证据在后端 `docs/acceptance/2026-10-10-mobile-accounts-local.md`。

已运行：后端基础测试49通过，条件性跳过13；临时PostgreSQL与真实DesktopAccountService集成60通过，真实frp/Compose条件性跳过2；账号网页12通过、生产默认构建成功。补充账号单测19通过。后续独立审查重跑账号+网页核心31通过。

## 部署前复现

```sh
pnpm test
AGENTKIB_DESKTOP_SOURCE=/absolute/path/agentkib/apps/desktop/electron/main/account/service.ts pnpm test:db
pnpm test:account-web
pnpm build:account-web
```

部署前核对生产API反代路径允许新授权endpoint、账号页CSP与回调、默认关闭开发身份。回滚旧后端会使mobile登录/刷新不可用；不应将移动会话降级为desktop绕过权限。发布后需真机验证系统浏览器取消、冷/热回调、后台回收、Keychain/Keystore轮换以及敏感操作重新认证。本轮没有执行该发布。
