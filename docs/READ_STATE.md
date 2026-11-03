# 未读结果与阅读确认

待处理页分别展示需要操作的审批/问题、待查看结果和进行中的会话。每个会话只占一个待查看条目；运行中的未读会话用圆点表示，不再重复放入待查看列表。完成、失败、取消和其它明确结束结果均保留，手动未读显示为未读会话；不根据运行状态消失推断完成。

`SessionSummary.readState` 和 `/api/web/v1/read-state` 提供 host 的统一投影。支持时 Codex 原生已读为权威，Claude 和明确不支持原生阅读状态的版本由 AgentKib host 记录。原生暂时不可用时显示未知或过期状态，不切换来源、不自动清除未读。旧 host 提示升级。手机只缓存安全的过期目录投影，不保存正文、权限或 readerScope；持久阅读游标由 host/原生维护。

普通进入会话保留原阅读位置。从待查看进入会定位结果；也可以点击“查看结果”。阅读确认要求当前页面未被遮挡、App 在前台、电脑和账号身份未改变、对应结果真正可见。确认前执行 `GET state → 最新事件页 → GET state`，两个状态版本一致且页面展示新读到的结果后，才提交该版本的阅读回执。没有正文的结束结果以及手动未读的无结束结果会话，使用明确可见的结果/未读标记；打开失败、旧滚动位置、缓存正文均不算已读。

POST 正文仅为 `{sessionId, expectedVersion, seenResultId}`。版本是只能比较相等的不透明值，客户端不能传 readerScope。阅读回执不进入业务操作的 pending store，也不需要发送、审批或高级控制权限。冲突及网络结果未知后仅 GET 核对；普通输入、设置变更、目录刷新和重新渲染都不会重发。新的明确进入或主动查看可在重新获取并展示新鲜快照后再次确认。新结果有独立身份，旧确认不能清除它。

验证：`flutter analyze --no-pub`、`flutter test --no-pub`、协议包 `dart test`。真实 TLS + WebAccessService + TypeScript runtime + 隔离原生 Codex 验收在协议包运行：

```sh
AGENTKIB_SOURCE=/path/to/agentkib dart test integration/real_service_test.dart
```

可用 `AGENTKIB_TEST_CODEX` 指定原生 CLI。该验收只创建临时 Codex home，使用本机离线 Responses fixture，真实验证两个 Dart 客户端与另一原生进程共享已读、手动未读及 CAS 冲突。缺少源码、依赖或原生工具会失败，不跳过；不读取用户的真实会话或账户。
