# 隔离真实服务集成

该测试直接加载旁边 AgentKib 仓库的 `WebAccessService` 和 `ConversationHub`，使用临时目录、随机回环端口、仅测试信任的一次性 TLS 证书及合成 runtime。不会读取用户配置、调用模型、打开真实会话或连接 relay。

前提：本地 AgentKib 源码已安装其现有 Node 依赖；系统有 Node、OpenSSL 与 Dart。无需新增 Node 依赖。

```sh
cd packages/agentkib_client
AGENTKIB_SOURCE=/absolute/path/to/agentkib dart test integration/real_service_test.dart
```

覆盖真实 HTTPS 路由、Secure cookie、CSRF、八位码配对、主机 grant、catalog/events/live、SSE 基线/ready/emoji delta、send CAS 与 receipt、主机撤销后清空。主机状态、证书及私钥在退出时删除；管道中的临时配对码不得写入日志。生产客户端不放宽 TLS 校验。

交互式开发入口见 [隔离本地内测环境](../../docs/BETA_LOCAL.md)。`start.mjs` 的可选第三个参数是编排工具生成的私有配置文件，指定测试证书、显式监听地址及端口；原测试不传此参数时仍保持随机回环端口和一次性证书。
