# 移动账号后端适配交付说明

> 本文原始验收对应更名前的版本；当前 remote 包名、客户端标识及新旧兼容规则见 [远程客户端身份](REMOTE_IDENTITY.md)。
这些改动保留在相邻 `agentkib-backend` 本地工作区，**未提交、未推送、未部署**。Flutter 仓库的提交不包含后端源码。`0.2.1+3` 已改为 Flutter 原生账号流程，只需部署后端适配，不再依赖账号网页授权入口。生产部署另行处理。

## 0.2.1 原生账号增量

新增 `GET /v1/auth/native/config` 和 `POST /v1/auth/native/login|signup|reset`。准确契约、客户端行为与部署顺序见 [原生账号改造](NATIVE_AUTH.md)。当前注册固定开放，新账号默认三台电脑配额；不再保留注册邀请码。原生注册／恢复码登录直接在同一事务签发 mobile 会话，不创建网页会话；拒绝网页 Origin、Cookie 及混入的 Authorization。

复用下述 mobile 身份、刷新和权限适配，不新增数据库迁移。现有反代 `/v1/auth/*` 路径覆盖新接口。后端账号测试 30 项通过；临时 PostgreSQL 与真实桌面服务检查 75 项中 73 通过、2 个可选网关／frp 检查跳过。证据见后端 `docs/acceptance/2026-10-10-native-password-accounts-local.md`。部署后仍需验证实体手机的原生表单、密码自动填充、安全存储与敏感操作重新认证。

## 保留的旧移动 PKCE 与共享身份适配

- `POST /v1/auth/native/authorize`：浏览器 Cookie + Origin + 近期认证签发2分钟有效的单次code，绑定clientId、完整回调、state和S256 PKCE。
- `/#/native`：四语言授权入口；账号网页负责登录、开放注册和密码恢复。
- `POST /v1/auth/token`：沿用camelCase JSON。手机兑换/刷新要求注册的clientId；不把本服务假定为OIDC discovery或标准OAuth表单endpoint。
- 正式clientId：`agentkib-mobile-ios`、`agentkib-mobile-android`，唯一回调 `com.agentkib.mobile://auth/callback`。
- 开发clientId各加`-dev`，回调 `com.agentkib.mobile.dev://auth/callback`。只有独立环境同时开启 `RELAY_ACCOUNT_MOBILE_DEVELOPMENT=1` 与网页构建 `AGENTKIB_ACCOUNT_MOBILE_DEVELOPMENT=1` 才可使用，默认关闭。
- 新增`mobile`登录会话与clientId。手机可管理账号和撤销电脑，但不能登记、认领电脑、获取设备证书或把账号登录当远控配对。
- 此处旧移动身份适配使用既有JSONB record，不变更SQL schema版本、配额或支付。旧桌面回环PKCE与无clientId的桌面刷新保持兼容。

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

部署前核对生产 API 反代路径允许四个原生入口，默认关闭开发身份。保留旧客户端时才需同时核对账号页 CSP 与 PKCE 回调。回滚旧后端会使新版原生登录不可用；不应将移动会话降级为 desktop 绕过权限。本轮没有执行生产发布。
