# AgentKib Remote Documentation / 文档目录

> Most deep-dive documents are currently maintained in Simplified Chinese. For a high-level English overview, start with [README.md](../README.md), [ios/README.md](../ios/README.md), and [android/README.md](../android/README.md).

## 架构与协议

- [纯 Dart 协议客户端 `agentkib_client`](../packages/agentkib_client/README.md)：HTTP/SSE 传输、协议 v2 归约器、历史合并、直连选路与请求回执契约。
- [功能对照与验收入口](FEATURE_MATRIX.md)：各功能模块实现位置与对应测试入口。
- [最近电脑与离线目录](CATALOG_SNAPSHOTS.md)：启动恢复、离线快照、扫描进度与在线核对边界。
- [跨端阅读状态](READ_STATE.md)：未读结果同步与回执确认边界。
- [只读子代理](READ_ONLY_SUBAGENTS.md)：主会话子代理的只读查看规则。

## 连接、账号与推送

- [远程客户端身份](REMOTE_IDENTITY.md)：应用标识（`ai.agentkib.remote` / `.dev`）、客户端 ID 与命名空间隔离。
- [局域网自动直连](LAN_DIRECT.md)：同网 HTTPS 候选探测、TLS 校验与中继无缝切换。
- [原生账号流程](NATIVE_AUTH.md)：Flutter 原生登录、注册、双重验证、恢复码与凭据隔离。
- [官方中继用量与登录](RELAY_USAGE.md)：月流量展示、PKCE 云登录证明、令牌轮换恢复与断中继 LAN 冷启动。
- [通知与实时活动（iOS）](PUSH.md)：端到端加密提醒、Notification Service Extension 与 iOS Live Activities。

### 手机诊断

每次预览和分享时，手机都会给电脑重新编号。同一份诊断可将应用重启前后、同一安装与登录期内已核实的同一次配对归在一起。关联从首个可归组事件起最多保留 24 小时，使用本机安全存储，独立对应表上限 16 KiB。首次启动后尚未核实配对时，只保留原进程内的分组。

诊断的留存仍为最近 200 条事件，以及 24 小时内最多 128 KiB 的发送失败事件。清空诊断、重新登录、结束授权或重新配对时，相关关联作废。每份输出使用新的电脑编号，事件时间等既有信息仍可用于人工对照。诊断由用户主动分享。

## 界面与平台构建

- [界面基准](UI_DIRECTION.md)：三页签导航结构、交互规范与视觉层级约定。
- [iOS 平台说明](../ios/README.md)（EN）：scheme/flavor、Entitlements、本地签名、模拟器与真机调试命令。
- [Android 平台说明](../android/README.md)（EN）：flavor、网络安全配置、构建与模拟器命令。
- [iOS 1.0 上架与签名清单](APP_STORE_1_0.md)：App Group、扩展配置与审核准备项。

## 本地联调

- [桌面主机协议联调](../tool/integration_host/README.md)：使用开源 [`agentkib`](https://github.com/starroyhq/agentkib) 启动合成主机进行协议集成测试。
- [隔离本地联调环境](BETA_LOCAL.md)：完整账号 + 桌面端本地 HTTPS 联调工具（需维护者本机具备私有账号后端源码）。
