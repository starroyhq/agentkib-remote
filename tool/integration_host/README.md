# 隔离真实服务集成

该测试直接加载旁边 AgentKib 仓库的 `WebAccessService` 和 `ConversationHub`，使用临时目录、随机回环端口、仅测试信任的一次性 TLS 证书及合成 runtime。不会读取用户配置、调用模型、打开真实会话或连接 relay。

前提：本地 AgentKib 源码已安装锁文件对应的依赖，系统有宿主支持的 Node、OpenSSL 与 Dart。启动器用所选宿主树的桌面 Vite 加载 TypeScript，编译缓存放在隔离目录，当前分支、历史提交或临时合并树可以用同一个入口。

```sh
cd packages/agentkib_client
AGENTKIB_SOURCE=/absolute/path/to/agentkib dart test integration/real_service_test.dart
```

覆盖真实 HTTPS 路由、Secure cookie、CSRF、八位码配对、主机 grant、catalog/events/live、SSE 基线/ready/emoji delta、send CAS 与 receipt、主机撤销后清空。主机状态、证书及私钥在退出时删除；管道中的临时配对码不得写入日志。生产客户端不放宽 TLS 校验。

用支持长消息的主机源码再加 `AGENTKIB_TEST_LONG_MESSAGE=1` 和 `--name 'real isolated WebAccessService'`，核对 20 万个合成中文字原样通过真实 TLS 主机抵达测试运行器。夹具只报告是否完全一致。

`integration/stream_budget_test.dart` 用同样方式验证事件流名额：
- 目录流加一条会话流持续连接不断，切换会话先关旧流不被拒，宿主登记的流始终为 2。
- 同一台设备再要第三条流：宿主回 429 时（v0.23.0），被拒的流按 2、4、8 秒退避（宿主给 `Retry-After` 时照它等），而不是每 2 秒重试；宿主用新流替换这台设备最早的流时（宿主修复 PR #169），被替换的目录流收到 `unavailable` 后按普通断流 2 秒重连、不被拒绝，会话流不断，宿主仍登记 2 条。这一支不再开常驻的第三条流。
- 网络中断后旧连接在宿主那头半开、仍占着名额（测试里用一层本机 TCP 转发冻结已有连接来模拟）：客户端空闲超时后重连，被 429 拒绝时按 2、4、8 秒退避；宿主释放旧连接后，到下一次退避结束就重新连上。宿主若用新流替换旧流，则要求第一次重连就成功、不被拒绝，可作为宿主修复的回归检查。

```sh
AGENTKIB_SOURCE=/absolute/path/to/agentkib dart test integration/stream_budget_test.dart
```

交互式开发入口见 [隔离本地内测环境](../../docs/BETA_LOCAL.md)。`start.mjs` 的可选第三个参数是编排工具生成的私有配置文件，指定测试证书、显式监听地址及端口；原测试不传此参数时仍保持随机回环端口和一次性证书。

真实服务测试还包含自动直连用例，其子进程显式设置 `AGENTKIB_TEST_DIRECT=1`。该模式要求本机有已分配的私有 IPv4，为此地址创建 control／preview 两个随机 HTTPS 端口；逻辑 origin 和证书校验保持不变。仅 discovery metadata 使用测试适配，实际 HTTP、SSE、权限、ticket 和回执由真实 WebAccessService 提供；真实 RelayManager 的 listener／租约／换证行为另由桌面 Vitest 覆盖。

从 Flutter 仓库根目录运行 MIME 集成测试，覆盖两条线路上的匿名预览及 HTML、JavaScript、CSS 响应：

```sh
AGENTKIB_SOURCE=/absolute/path/to/agentkib flutter test test/artifact_preview_real_service_test.dart
```

测试通过私有 stdin 的 `route` 指令控制线路可达性，以及单次 send 响应丢失，`stats` 只返回请求计数和宿主此刻登记的事件流条数（`streams`）。覆盖公网→LAN→公网、缓存 LAN 在公网不可用时恢复、HTML sourceRevision／manifest、匿名预览经过 LAN、请求只派发一次及撤销。测试工作区与临时证书目录隔离，不暴露密钥文件。该测试不代表实际手机蜂窝切换验收。
