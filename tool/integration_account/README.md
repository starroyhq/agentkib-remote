# 真实账号服务联调

```sh
AGENTKIB_BACKEND_SOURCE=/absolute/path/to/agentkib-backend flutter test tool/integration_account/account_service_test.dart
```

要求后端现有依赖已安装，包含原生账号和电脑名称接口。测试启动只监听随机回环端口的真实 HTTP 路由、Accounts 服务及密码哈希器；数据使用内存存储，不读取生产配置、不连数据库、不修改后端源码。临时密钥、Cookie 和令牌不输出到日志。

验证 Dart AccountRepository 的原生注册/登录、账号/设备/会话查询、进程恢复后的刷新轮换、重新认证、TOTP 设置、恢复码重置、活动记录与退出。不传任何注册策略配置即可注册，获得默认三台配额；旧 `signupCode`、配额和会话类型字段不能增加权限或配额。

合成电脑通过真实账号注册、桌面 PKCE 及设备注册服务生成，验证手机读取桌面名称、PATCH 改名、服务端自动编号、重复改名稳定、两个登录会话共享名称以及跨账号拒绝。`start.mjs <backend-source>` 使用默认开放注册，fixture 的账号凭据仅写入私有临时文件并在退出时删除。这里不连接真实电脑，不代表真机或生产部署已验收；数据库持久化和真实桌面客户端兼容另由后端 PostgreSQL 集成回归覆盖。

需要真实账号网页和系统浏览器手动联调时，使用 [隔离本地内测环境](../../docs/BETA_LOCAL.md)。它在临时目录执行原账号网页构建，并分别提供受测试 CA 签发的 HTTPS 网页与 API，不改写后端文件。
