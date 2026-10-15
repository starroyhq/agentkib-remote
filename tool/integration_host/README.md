# 隔离真实服务集成

该测试直接加载旁边 AgentKib 仓库的 `WebAccessService` 和 `ConversationHub`，使用临时目录、随机回环端口、仅测试信任的一次性 TLS 证书及合成 runtime。不会读取用户配置、调用模型、打开真实会话或连接 relay。

前提：本地 AgentKib 源码已安装其现有 Node 依赖；系统有 Node、OpenSSL 与 Dart。无需新增 Node 依赖。

```sh
cd packages/agentkib_client
AGENTKIB_SOURCE=/absolute/path/to/agentkib dart test integration/real_service_test.dart
```

覆盖真实 HTTPS 路由、Secure cookie、CSRF、八位码配对、主机 grant、catalog/events/live、SSE 基线/ready/emoji delta、send CAS 与 receipt、主机撤销后清空。主机状态、证书及私钥在退出时删除；管道中的临时配对码不得写入日志。生产客户端不放宽 TLS 校验。

交互式开发入口见 [隔离本地内测环境](../../docs/BETA_LOCAL.md)。`start.mjs` 的可选第三个参数是编排工具生成的私有配置文件，指定测试证书、显式监听地址及端口；原测试不传此参数时仍保持随机回环端口和一次性证书。

真实服务测试还包含自动直连用例，其子进程显式设置 `AGENTKIB_TEST_DIRECT=1`。该模式要求本机有已分配的私有 IPv4，为此地址创建 control／preview 两个随机 HTTPS 端口；逻辑 origin 和证书校验保持不变。仅 discovery metadata 使用测试适配，实际 HTTP、SSE、权限、ticket 和回执由真实 WebAccessService 提供；真实 RelayManager 的 listener／租约／换证行为另由桌面 Vitest 覆盖。

测试通过私有 stdin 的 `route` 指令控制线路可达性，以及单次 send 响应丢失，`stats` 只返回请求计数。覆盖公网→LAN→公网、缓存 LAN 在公网不可用时恢复、HTML sourceRevision／manifest、匿名预览经过 LAN、请求只派发一次及撤销。测试工作区与临时证书目录隔离，不暴露密钥文件。该测试不代表实际手机蜂窝切换验收。
