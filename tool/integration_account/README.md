# 真实账号服务联调

```sh
AGENTKIB_BACKEND_SOURCE=/absolute/path/to/agentkib-backend flutter test tool/integration_account/account_service_test.dart
```

要求后端现有依赖已安装且包含本轮移动适配。测试启动只监听随机回环端口的真实 HTTP 路由、Accounts 服务及密码哈希器；数据使用内存存储，不读取生产配置、不连数据库、不修改后端源码。临时密钥、Cookie 和令牌不输出到日志。

验证 Dart AccountRepository 的 PKCE 登录、账号/设备/会话查询、进程恢复后的刷新轮换、重新认证、TOTP 设置、活动记录与退出。系统浏览器回调由测试适配器模拟；不代表真机系统认证浏览器或生产部署已验收。数据库真实持久化另由后端 PostgreSQL 回归覆盖。

需要真实账号网页和系统浏览器手动联调时，使用 [隔离本地内测环境](../../docs/BETA_LOCAL.md)。它在临时目录执行原账号网页构建，并分别提供受测试 CA 签发的 HTTPS 网页与 API，不改写后端文件。
