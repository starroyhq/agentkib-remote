# AgentKib

AgentKib 的 Flutter iOS / Android 远程客户端，连接你自己的 AgentKib 电脑，查看与控制 Agent 会话。官方中继要求电脑和手机登录同一账号，并保留八位码及电脑批准；独立局域网连接不增加账号依赖。账号凭据与电脑配对凭据分开存储，登录确定退出后结束配对并保留电脑记录。月流量及安全登录契约见[官方中继用量与登录](docs/RELAY_USAGE.md)。

手机桌面与 App 内显示名称统一为 **AgentKib**；远程客户端的 Dart 包名为 `agentkib_remote`，正式应用标识为 `ai.agentkib.remote`，开发版为 `ai.agentkib.remote.dev`。电脑端继续使用现有名称 AgentKib 和标识 `ai.agentkib`。完整映射与安装影响见 [远程客户端身份](docs/REMOTE_IDENTITY.md)。

从旧 `com.agentkib.mobile` 内测版安装此版本，系统会将其视为独立 App；旧版可保留，新版需要重新登录与配对，不自动迁移旧版的安全存储。历史交付记录中的旧包名、产物及校验值仅代表当时构建。本版本使用 `agentkib-remote-ios` / `agentkib-remote-android` 账号客户端标识（开发版加 `-dev`）；后端同时保留旧 `agentkib-mobile-*` 标识，旧版仍可正常登录和刷新。新标识需部署对应后端白名单，App 原生登录不使用浏览器回调。

[源代码](https://github.com/starroyhq/agentkib-remote) · [Apache License 2.0](LICENSE) · [第三方图标声明](assets/agents/NOTICE.txt)

## 开发

固定 Flutter **3.41.9** / Dart **3.11.5**；iOS 16+、Android API 26+。不要求修改全局 Flutter SDK。

玻璃组件通过 pub.dev 引用 `flutter_adaptive_liquid_glass: ^0.7.0`，实际版本与归档 SHA-256 由提交的 `pubspec.lock` 固定，公开组件统一使用 `LiquidGlass` 前缀。正常构建不需要组件 Git 仓库、相邻目录或跨仓库访问凭据。构建身份中的 `AGENTKIB_GLASS_SHA` / 诊断导出的 `componentSha` 记录包归档 SHA-256。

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

- `dev` 应用标识 `ai.agentkib.remote.dev`；`prod` 为 `ai.agentkib.remote`。本地存储与 Keychain 命名空间隔离。
- 正式配置使用 `https://api.agentkib.com` / `https://account.agentkib.com`。原生登录直接调用 API，不打开账号网页；生产服务需支持本版本的 `agentkib-remote-*` 客户端白名单。
- 独立配对依赖电脑端现有公网 HTTPS 或 LAN HTTP 服务。LAN 限于可信局域网内的 RFC1918 IPv4 与显式端口，不支持公网明文连接，功能受主机限制。
- 新版桌面远程访问支持自动 LAN HTTPS 直连，沿用公网授权并在换网时恢复中继；它与上述旧 HTTP LAN 模式独立，见 [局域网自动直连](docs/LAN_DIRECT.md)。
- API/账号网页可通过 `--dart-define=AGENTKIB_API_ORIGIN=...` 和 `--dart-define=AGENTKIB_ACCOUNT_ORIGIN=...` 配置。开发模式额外允许 loopback 和 Android 模拟器 `10.0.2.2` 的 HTTP 账号服务。主机地址由用户选择，账号 token 不会发送给它。
- 简中、繁中、英文、日文；主题默认跟随系统。设置中支持减少透明度、减少动效。

上述构建身份生成要求工作区干净，且没有 `pubspec_overrides.yaml`。`compile-only-defines.json` 使用显式 HTTPS 回环地址，适合编译、界面检查和独立电脑配对，不提供正在运行的账号服务。验证登录时，按 [本地联调](docs/BETA_LOCAL.md) 启动隔离环境，将 `--extra-defines` 改为该环境的 `build-defines.json`，重新生成 metadata 并构建；不要省略测试地址而让开发身份连接生产账号服务。

首次检出需安装 App 和协议包各自的开发依赖。组件自己的分析、测试与示例构建由独立仓库负责。

需要联调本地组件时，可创建已忽略的 `pubspec_overrides.yaml`：

```yaml
dependency_overrides:
  flutter_adaptive_liquid_glass:
    path: ../flutter-adaptive-liquid-glass
```

正式验收必须移除本地覆盖并重新安装锁文件依赖；不要提交覆盖产生的锁文件变化。

完整平台命令与限制见 [iOS](ios/README.md)、[Android](android/README.md)。`dev` flavor 使用 `--environment dev` 生成的 metadata，`prod` 使用 `--environment prod` 生成的 metadata；不要混用 flavor 和认证环境。正式身份不接受本地测试 CA。

原生账号接口、兼容性和验收记录见 [原生账号改造](docs/NATIVE_AUTH.md)。

## 代码结构

- `lib/account/`：原生登录／注册／密码恢复、串行刷新令牌、安全设置和会话管理。
- 账号电脑名称在「我的」与电脑详情中修改，所有电脑标题优先显示当前账号的云名称；同名序号由服务端分配。名称不覆盖本机已保存的电脑标签，不改变配对权限。退出账号后恢复本地标签；旧后端没有名称字段时保留原显示并隐藏编辑入口。返回前台、下拉刷新「我的」或打开电脑切换器时重新读取目录。
- `lib/hosts/`：独立电脑凭据、配对、目录、切换与权限撤销。
- `lib/conversations/`：分页聊天、可靠控制、审批、问答和高级操作。
- `lib/files/`、`lib/history/`：主机签发的文件引用与预览、历史搜索和上下文引用。
- `lib/l10n/`：四语言界面文案（`app_en.arb` 为模板），由 `flutter gen-l10n` 生成 `AppLocalizations`；生成的 Dart 文件不入库，`flutter pub get`、`run`、`build`、`test` 会自动重新生成。
- `packages/agentkib_client/`：纯 Dart HTTP/SSE 客户端、协议 v2 归约器、历史合并和请求回执。
- `flutter_adaptive_liquid_glass`：独立仓库的原生/fallback 玻璃组件、iOS 桥接、测试与双端示例；业务代码不依赖上游类型。

当前可见会话先订阅 SSE，再并行加载历史与实时基线、核对待确认操作。正文可在基线读取期间持续更新；迟到的 HTTP 结果不能覆盖已接收的流状态，历史缓存代次变化会拒绝旧分页。控制和新上传仍等待初始化核对完成及流 ready。界面按实际渲染帧合并文本刷新，不逐字延迟显示；后台暂停订阅，回前台重新核对并补齐内容。

子代理胶囊仅显示“子代理”，不附加图标、展开箭头、数量或同步状态；默认视觉高度 32，保留 44 的点击高度，大字号自然增高。胶囊单独居中，同排有其他胶囊时作为整体居中，窄屏可换行。返回底部按钮独立悬浮居中；与桌面一致，离底部达到 96 个逻辑像素即显示，不依赖新消息，到达底部附近后隐藏。

会话导航栏下直接进入正文，不固定放置状态横条。明确运行中的“正在工作”、上下文整理、待审批和重连信息以轻量文字显示在正文末尾，跟随消息滚动；仅被原生客户端占用不推断为正在工作。错误重试和查看未读结果入口也放在正文末尾。

正文延伸到页底，“子代理”和输入栏置于透明悬浮层，外围没有整条实体底色；胶囊本身沿用玻璃组件。底栏按实际高度为列表留出可滚动空间，最新结果可完整滚到其上方，被控件遮住的结果不确认已读。输入栏空白且未聚焦时收为单行，居中缩至可用宽度的 88%，底部留白比展开态减少最多 12 个逻辑像素，避开 Home 指示条；开始编辑、恢复草稿或添加附件时恢复全宽并展开，显示多行文字区和模型设置。失焦后仍保留有内容的展开草稿，清空内容并结束编辑后收回；展开切换保留光标、选区和输入法组合文字。

正文接受拖动后，手指继续向下滑动 48 个逻辑像素会收起键盘，草稿保留；轻触、短距离移动、向上滑动、程序滚动及输入栏内部滚动不触发。短正文和列表边缘同样支持此手势。

界面布局参照用户提供的 iOS ChatGPT 示例，采用中性底色、简洁分组列表与悬浮输入区；具体约定见 [界面基准](docs/UI_DIRECTION.md)。iOS 26+ 三页签使用真正 UIKit 标签栏。

本机构建产物、运行条件和交付边界见 [交付说明](docs/DELIVERY.md)。

当前源码为 `1.0.0+3`，使用公开组件 `0.7.0`，版本与包归档 SHA-256 由 `pubspec.lock` 固定。已包含云端电脑名／开放注册、P8、月中继用量与同账号登录，以及跨端待查看阅读同步。此前整合的差异、验证与平台限制见 [整合记录](docs/INTEGRATION_2026_11_02.md)；历史上传与设备安装记录仅代表当时的源码。

旧版组件的兼容记录保留在 [0.4.0 接入](docs/GLASS_0_4_0_ADOPTION.md)、[0.3.0 接入](docs/GLASS_0_3_0_ADOPTION.md) 和 [本地交付](docs/DELIVERY.md)。
此前 `0.3.0+9` 补齐与 Web 一致的 Agent 来源图标及名称，覆盖目录、筛选、会话页头和历史搜索，开发签名 iPhone Release 已原地安装并启动。此前 `0.3.0+8` 的子代理过滤及访问隔离修复继续保留；各版本产物见 [本地交付](docs/DELIVERY.md)。此前 `0.3.0+7` 的文案规范见 [界面基准](docs/UI_DIRECTION.md)，`0.3.0+6` 的路由修复见 [标签切换修复](docs/TAB_NAVIGATION_FIX.md)。旧组件 `0.2.1` 的完整回归见 [组件补丁接入](docs/GLASS_0_2_1_ADOPTION.md)。此前 `0.2.0` 的页面迁移见 [历史玻璃升级记录](docs/GLASS_0_2_ADOPTION.md)。原 `0.2.1+3` 的原生账号见 [原生账号改造](docs/NATIVE_AUTH.md)；原 `0.2.0` 的草稿恢复、连接诊断及可复现构建见 [历史内测记录](docs/MOBILE_BETA.md)。隔离账号与 HTTPS 服务见 [本地联调](docs/BETA_LOCAL.md)。验收包使用 `tool/build_metadata.dart` 写入提交身份，dev 必须显式指定测试账号地址。

## 验证

```sh
flutter analyze
flutter test --coverage
(cd packages/agentkib_client && dart test)
flutter build apk --debug --flavor dev \
  --dart-define-from-file=build/metadata/dev.json -t lib/main.dart
```

跨仓库真实服务联调（不触发模型，要求相邻仓库依赖已安装）：

```sh
AGENTKIB_BACKEND_SOURCE=/absolute/path/to/agentkib-backend AGENTKIB_DESKTOP_SOURCE=/absolute/path/to/agentkib flutter test tool/integration_account/account_service_test.dart
(cd packages/agentkib_client && AGENTKIB_SOURCE=/absolute/path/to/agentkib dart test integration/real_service_test.dart)
```

测试使用合成数据，不需要生产凭据，不派发真实模型任务。系统自动填充、安全存储、相机、分享和原生玻璃还需要模拟器/真机检查，参见 [原生账号改造](docs/NATIVE_AUTH.md) 与历史 [实施与交付记录](docs/IMPLEMENTATION.md)。CI 构建的是调试 APK 与模拟器 App，不是商店发行包。

## 控制与兼容

发送与控制带 `requestId`、`bootId` 和预期 `revision`。请求送达后响应丢失会保存为待核对操作；先查回执，不自动重复执行。HTTP 接收成功与 Agent 完成工作是不同状态。断开 App 不会停止电脑上已运行的任务。

只在主机公开相应能力和权限时提供操作。旧主机保留已支持的历史阅读；未知版本、审批格式或能力不能推断执行。Codex 与 Claude 的设置、队列、目标和接管规则分别由主机决定。

远程账号适配位于相邻 `agentkib-backend` 仓库；生产部署及回滚以该仓库的部署记录为准。本仓库不包含生产密钥、签名证书或真实会话数据。
