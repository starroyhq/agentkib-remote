# Mobile 0.2 内测迭代

本文保留 `0.2.0+2` 的历史验收。当前 `0.2.1+3` 的原生账号、固定组件与生产安装包请以 [原生账号改造](NATIVE_AUTH.md) 和 [交付说明](DELIVERY.md) 为准；下文浏览器认证验证不适用于新版登录。

实施分支 `codex/mobile-beta`，基于拆包提交 `e35c3934cffa7138edc200092d02346d317f66e0`。不合并 `main`，不部署后端，不发布商店。

本轮构建源码提交为 `eed52f3e327b71bd33dc508671285340f853b546`，已推送。后续仅更新文档的提交不改变该构建身份；产物归属和校验值以 `build/delivery-beta/BUILD_INFO.json` 为准。

## 代码范围

| 项目 | 实现与边界 |
| --- | --- |
| 组件 | 使用远端固定 `d5acda752f4ce291a8353e8a901c8e586004d035`；组件由独立任务维护，本轮不修改组件，不声称已接入其未发布的新 fallback |
| 连接 | SSE 默认 45 秒原始非空字节空闲超时；注释心跳和分片 UTF-8 均续期；超时取消旧流并按已应用 cursor 重连，ready 前不解锁控制 |
| 输入状态 | 区分连接、权限、执行、上传与未决请求；有草稿时仍显示状态，不把运行中统一称为只读 |
| 首次连接 | 登录找电脑、扫码、手动输入；即时校验、扫码失败手动入口、桌面准备说明；批准后的自动进入限制在同一前台流程 |
| 连续会话 | 进程内保留正文、附件引用、提交快照与阅读锚点；离页停流并取消上传；最近五个会话历史缓存，历史淘汰不丢草稿和未决请求 |
| 常用控制 | 模型／effort 复用完整设置面板；插入／入队使用完整草稿与原始 turnId/revision；未知结果先核对，not-found 不自动重发 |
| 诊断 | 本机保留最近 200 条脱敏事件，重启后可查看。每次启动或清空后重新生成匿名编号。手动清空、退出登录或撤销配对时删除记录，只在主动导出时分享。不保存正文、路径、URL、令牌、Cookie 或原始响应 |
| 本地联调 | 临时 HTTPS CA、真实账号网页／后端与合成主机；系统正常校验证书，生产身份拒绝测试 CA；服务退出清理临时数据 |

正文不落盘，系统杀进程后不恢复草稿。账号失效、主机身份改变或授权撤销时清除私有会话状态。安全存储中的未决请求继续核对，不能凭 not-found 判断未执行。

## 可复现构建

验收时必须使用干净 Git 工作区、完整组件 SHA 和锁文件，无 `pubspec_overrides.yaml`。工具拒绝脏工作区，避免产物错误标记为 HEAD。版本为 `0.2.0+2`；诊断信息包含 App SHA、组件 SHA、构建身份和系统版本。

```sh
flutter pub get --enforce-lockfile
dart run tool/build_metadata.dart --environment dev \
  --output build/metadata/dev.json \
  --extra-defines tool/beta/compile-only-defines.json
flutter build apk --debug --flavor dev \
  --dart-define-from-file=build/metadata/dev.json -t lib/main.dart
flutter build ios --simulator --debug --config-only --flavor dev \
  --dart-define-from-file=build/metadata/dev.json -t lib/main.dart
(cd ios && pod install)
(cd ios && xcodebuild -workspace Runner.xcworkspace -scheme dev \
  -configuration Debug-dev -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath ../build/ios-beta ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO build)
```

`compile-only-defines.json` 显式使用 HTTPS 回环地址，不访问生产账号服务。该构建可独立配对真实电脑，账号登录需要重新构建并使用 [隔离环境](BETA_LOCAL.md) 生成的 `build-defines.json` 替换 `--extra-defines`。CI 的开发产物用于编译与界面检查，不代表本地认证环境正在运行。正式身份的 CI 编译不包含测试 CA。

## 验证记录

本轮已确认以下测试结果。最终 App SHA、组件 SHA、产物文件与校验值以交付时生成的动态 manifest 为准；这里的测试通过记录不代表最终安装包已经构建或真机已经验收。

| 检查 | 已确认结果 |
| --- | --- |
| App `flutter test` | 213 项通过，包含系统认证浏览器取消后重试与真实错误保留 |
| 账号针对性回归 | 25 项通过，确认取消登录不再被误报为认证故障；修复后的人工取消操作仍待复测 |
| 协议包 `dart test` | 71 项通过 |
| HTTPS 服务 `node --test tool/beta/smoke.test.mjs` | 4 项通过，覆盖真实账号网页／API、合成主机、配对码刷新与停机清理 |
| TLS `flutter test tool/beta/development_transport_test.dart` | 8 项通过，覆盖证书格式兼容、hostname 校验与正式身份拒绝测试 CA |
| 真实账号服务集成 | 1 项通过，浏览器回调仍使用测试适配器 |
| 真实主机服务集成 | 1 项通过，使用合成工作区与 runtime |
| `integration_test/app_flow_test.dart` | iOS 27、iOS 18、Android 三个专用模拟器通过 |
| `integration_test/development_tls_test.dart` | iOS 27 与 iOS 18 实测通过；正确证书可连接，错误 hostname 被拒绝，独立客户端关闭互不影响 |

自动化覆盖静默流／心跳／emoji、延迟旧流、未知发送／插入／入队不重放、跨页面草稿与锚点、附件失效、五会话缓存、权限隔离、四语言空状态、诊断隐私和 HTTPS 登录轮换。TLS 测试直接使用 App 的客户端工厂，保留系统信任根；iOS 先导入 PEM，只有格式导入失败才用新上下文尝试 DER，不放宽网络请求的证书或 hostname 校验。

```sh
flutter analyze
flutter test
(cd packages/agentkib_client && dart test)
node --test tool/beta/smoke.test.mjs
flutter test tool/beta/development_transport_test.dart
AGENTKIB_BACKEND_SOURCE=../agentkib-backend \
  flutter test tool/integration_account/account_service_test.dart
(cd packages/agentkib_client && AGENTKIB_SOURCE=../../../agentkib \
  dart test integration/real_service_test.dart)
flutter test integration_test/app_flow_test.dart -d <dedicated-device> \
  --flavor dev --dart-define-from-file=build/metadata/dev.json
```

平台 TLS 验收要求 [隔离环境](BETA_LOCAL.md) 正在运行，先用其 `build-defines.json` 作为 `--extra-defines` 生成独立的 metadata，再执行：

```sh
flutter test integration_test/development_tls_test.dart -d <dedicated-ios-simulator> \
  --flavor dev --dart-define-from-file=<local-beta-metadata.json>
```

默认回环测试用 `127.0.0.1` 作为正确地址、`localhost` 作为错误 hostname。其他设备需在测试命令追加 `--dart-define=AGENTKIB_TLS_WRONG_HOST_ORIGIN=...`，指定可连接同一服务、但未包含在证书 SAN 中的 HTTPS 地址；该测试专用参数不写入构建 metadata。无法连接的地址不能证明 hostname 验证有效。

集成使用合成 300 条历史、持续增量和五次页面进出，记录订阅释放及逐轮 RSS。debug 模拟器数据仅用于重现，不能当作真机性能结论或稳定内存证明。

手工操作已确认 iOS 27 上正式入口 `lib/main.dart` 可正常启动，真实 `ASWebAuthenticationSession` 可以加载隔离环境的本地 HTTPS 账号页面。这尚未覆盖完整的授权、回调和令牌兑换链路。测试期间与另一任务操作同一 App 的 UI 状态发生冲突，因此停止进一步 UI 操作，避免干扰对方状态。

本轮 [CI 38034721477](https://github.com/starroyhq/agentkib-flutter/actions/runs/38034721477) 已全部通过：quality、iOS 模拟器、Android dev 和 Android prod。具体构建身份和产物仍以该运行记录及交付 manifest 为准。

## 本地产物

产物目录为 `build/delivery-beta/`，不提交 Git。当前文件和用途：

| 路径 | 用途与验证边界 |
| --- | --- |
| `build/delivery-beta/AgentKib-0.2.0-dev-debug.apk` | Android 开发身份调试包，使用正式 App 入口 |
| `build/delivery-beta/AgentKib-0.2.0-dev-ios-simulator.zip` | iOS arm64 模拟器 App，不能安装到实体 iPhone |
| `build/delivery-beta/AgentKib-0.2.0-dev-signed.ipa` | iPhone 开发签名 Release-dev AOT IPA，已完成签名、嵌入 profile 和解包复验；是本轮主 iPhone 安装包，尚未安装到实体设备 |
| `build/delivery-beta/BUILD_INFO.json` | 动态构建身份、产物与校验记录，以最终汇总为准 |
| `build/delivery-beta/INSTALL.md` | 本次产物的安装方法与环境限制 |
| `build/delivery-beta/SIMULATOR_METRICS.json` | 模拟器测量记录，不作为真机性能结论 |

IPA 使用本机已有开发签名材料构建，未上传 TestFlight 或商店。已核对 `com.agentkib.mobile.dev`、`0.2.0+2`、预期签名证书和 profile，并通过 `codesign --verify --deep --strict`。实际二进制为 arm64 AOT，包含 VM／isolate snapshot instructions，不含调试 kernel blob；二进制内的 App／组件 SHA 与本轮构建身份一致，打包后解包复验通过。Release-dev 解决了 Debug 模式依赖 Flutter tooling／Xcode 启动的构建限制，实体设备上的安装和桌面启动仍待验证。

开发证书到期时间为 `2027-05-15T14:53:04Z`，profile 到期时间为 `2027-06-16T04:00:38Z`；现有签名材料按较早的证书到期时间更新。此前 Debug IPA 已另存为 `AgentKib-0.2.0-dev-debug-signed.ipa`，仅用于调试，不能替代主 Release-dev 安装包。

## 外部验收

实体 iPhone 目前离线，尚未执行直装或真机验证。实际 OS 后台／恢复、系统杀进程、相机、中文 IME、文件选择、分享、LAN 权限、安全存储和完整系统认证回调仍未完成验收；自动化中合成的生命周期变化不能替代真实 OS 行为。修复取消登录误报后，人工取消和重试也仍待复测。

App 仍固定组件提交 `d5acda752f4ce291a8353e8a901c8e586004d035`，未接入另一任务正在迭代的新 fallback。生产移动登录需要另行部署本地后端／账号网页适配；本地服务、模拟器通过或 IPA 静态签名有效均不代表生产已启用。
