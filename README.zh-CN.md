<p align="center">
  <img src="assets/app/app_icon.png" width="96" alt="AgentKib 图标" />
</p>

<h1 align="center">AgentKib Remote</h1>

<p align="center"><strong><a href="https://github.com/starroyhq/agentkib">AgentKib</a> 的开源 iOS / Android 远程客户端。</strong></p>

<p align="center">
  <a href="https://github.com/starroyhq/agentkib"><strong>AgentKib 桌面端</strong></a> ·
  <a href="https://agentkib.com">官网</a> ·
  <a href="docs/README.md">文档目录</a> ·
  <a href="README.md">English</a>
</p>

AgentKib Remote 用于将手机连接到你自己的 [AgentKib](https://github.com/starroyhq/agentkib) 电脑端，在 iOS 或 Android 上随时查看编程会话、处理审批与提问、浏览文件与差异，并控制受支持的 Agent。

<p align="center">
  <img src="docs/assets/remote-home.zh-CN.png" width="250" alt="AgentKib Remote 首页，显示待审批命令与待回答提问卡片" />
  &nbsp;&nbsp;
  <img src="docs/assets/remote-session.zh-CN.png" width="250" alt="AgentKib Remote 会话详情与内联审批操作" />
  &nbsp;&nbsp;
  <img src="docs/assets/remote-diff.zh-CN.png" width="250" alt="AgentKib Remote Git 差异查看器" />
</p>

## 主要功能

- **随时跟进电脑上的任务。** 集中查看各已配对电脑的待审批、待回答提问、运行中轮次与最近完成结果，阅读状态与桌面端及配对 Web 保持同步。
- **处理审批、提问与待发队列。** 查看审批说明与风险上下文、回复提问、继续发送消息、管理待发队列，并在主机授权范围内停止或恢复轮次。
- **查看文件、产物与 Git 差异。** 浏览会话引用的产物、已授权的项目文件与 Git Diff（支持展开上下文未改动行），以及隔离沙箱中的静态预览。
- **iOS 原生提醒与实时活动。** 支持端到端加密推送提醒、锁屏直接处理支持的审批，以及锁屏和灵动岛实时活动。
- **直连或中继按需选择。** 在可信局域网内无需账号即可配对（支持自动局域网 HTTPS 直连或显式局域网 HTTP）；跨网时使用同一 AgentKib 账号走官方中继并保留八位配对码与电脑批准。
- **贴合移动端体验。** 支持简体中文、繁体中文、英文、日文与浅深跟随系统，提供减少透明度与减少动效选项；iOS 26+ 使用原生液态玻璃导航，旧版 iOS 与 Android 自动回落。

## 环境要求

- **主机端：** 运行中的 [AgentKib](https://github.com/starroyhq/agentkib) 桌面端（已开启远程访问）。
- **系统支持：** iOS 16+、Android API 26+。
- **源码构建工具链：** 固定 Flutter **3.41.9** / Dart **3.11.5**（无需修改全局 Flutter SDK）。

## 从源码构建

玻璃组件通过 pub.dev 引用 `flutter_adaptive_liquid_glass`（`^0.10.0`，实际版本与归档 SHA-256 由 `pubspec.lock` 固定）。常规构建不依赖相邻仓库或私有访问凭据。

```sh
flutter pub get --enforce-lockfile
(cd packages/agentkib_client && dart pub get --enforce-lockfile)
flutter analyze
flutter test
dart run tool/build_metadata.dart --environment dev \
  --extra-defines tool/beta/compile-only-defines.json \
  --output build/metadata/dev.json
flutter run --flavor dev --dart-define-from-file=build/metadata/dev.json \
  -t lib/main.dart -d <device-id>
```

- **应用标识：** 开发版 `dev` 为 `ai.agentkib.remote.dev`，正式版 `prod` 为 `ai.agentkib.remote`，本地存储与 Keychain 命名空间隔离；手机桌面与 App 内统一显示 **AgentKib**。详见[远程客户端身份](docs/REMOTE_IDENTITY.md)。
- **无账号服务编译配置：** `tool/beta/compile-only-defines.json` 使用显式 HTTPS 回环地址，适合源码编译、界面检查及配合开源 AgentKib 桌面端做局域网/独立配对，不启动账号服务。
- **构建元数据校验：** `tool/build_metadata.dart` 要求工作区干净且不存在 `pubspec_overrides.yaml`；请勿混用 `dev` 与 `prod` 的 flavor 和认证环境。
- **平台说明：** Xcode 签名、flavor、模拟器与 Android 模拟器完整命令见 [ios/README.md](ios/README.md) 与 [android/README.md](android/README.md)。

## 代码结构

- `lib/account/`：原生登录、注册、双重验证与恢复码、串行令牌刷新及会话管理。
- `lib/hosts/`：独立电脑凭据、配对、目录快照、切换与权限撤销。
- `lib/conversations/`：分页会话、实时 SSE 更新、可靠控制、审批、提问、队列与项目 Agent 视图。
- `lib/files/`、`lib/history/`：主机签发的产物引用、文件/差异预览与历史搜索。
- `lib/l10n/`：四语言 ARB 文案（`app_en.arb` 为模板；生成的 `AppLocalizations` 在 `pub get`、`run`、`build`、`test` 时自动生成，不入库）。
- `packages/agentkib_client/`：纯 Dart HTTP/SSE 客户端、协议 v2 流归约器、历史合并与请求回执。详见 [packages/agentkib_client/README.md](packages/agentkib_client/README.md)。

## 验证与测试

```sh
flutter analyze
flutter test
(cd packages/agentkib_client && dart analyze && dart test)
flutter build apk --debug --flavor dev \
  --dart-define-from-file=build/metadata/dev.json -t lib/main.dart
```

如果本机检出了开源桌面端 [`agentkib`](https://github.com/starroyhq/agentkib)，可以运行基于合成数据的真实主机协议联调（不触发模型，不需要真实凭据）：

```sh
(cd packages/agentkib_client && AGENTKIB_SOURCE=/absolute/path/to/agentkib dart test integration/real_service_test.dart)
```

> 说明：官方云中继与账号后端位于独立私有仓库，常规开发、单测与贡献不需要该仓库。维护者联调完整本地账号环境的步骤见[隔离本地联调环境](docs/BETA_LOCAL.md)。

## 控制安全与隐私边界

- **结果不明不自动重放：** 发送与控制请求携带 `requestId`、`bootId` 和预期 `revision`。请求送达后响应丢失会记为待核对状态，先向主机查询回执，绝不自动重复提交。
- **能力与权限全由主机裁决：** 仅在已配对电脑声明对应权限和协议能力时提供控制入口；旧版主机保留已支持的历史阅读，不猜测未知控制协议。
- **凭据严格隔离：** 账号令牌与各电脑配对凭据分别存放在系统安全存储中，账号令牌绝不转发给已配对电脑或预览源。断开或退出 App 不会停止电脑上正在运行的任务。
- **仓内不含敏感数据：** 本仓库不包含生产密钥、签名证书或真实会话记录。

## 文档与帮助

- [文档目录](docs/README.md)
- [AgentKib 桌面端](https://github.com/starroyhq/agentkib) · [桌面端手机访问指南](https://github.com/starroyhq/agentkib/blob/main/docs/remote/phone-access.md)
- [参与贡献](CONTRIBUTING.md) · [反馈问题](https://github.com/starroyhq/agentkib-remote/issues) · [私下报告安全问题](SECURITY.md)

AgentKib Remote 使用 [Apache License 2.0](LICENSE) 开源。第三方 Agent 图标声明见 [assets/agents/NOTICE.txt](assets/agents/NOTICE.txt)。
