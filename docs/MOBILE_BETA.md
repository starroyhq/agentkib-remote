# Mobile 0.2 内测迭代

实施分支 `codex/mobile-beta`，基于拆包提交 `e35c3934cffa7138edc200092d02346d317f66e0`。不合并 `main`，不部署后端，不发布商店。

## 代码范围

| 项目 | 实现与边界 |
| --- | --- |
| 组件 | 使用远端固定 `d5acda752f4ce291a8353e8a901c8e586004d035`；组件由独立任务维护，本轮不修改组件，不声称已接入其未发布的新 fallback |
| 连接 | SSE 默认 45 秒原始非空字节空闲超时；注释心跳和分片 UTF-8 均续期；超时取消旧流并按已应用 cursor 重连，ready 前不解锁控制 |
| 输入状态 | 区分连接、权限、执行、上传与未决请求；有草稿时仍显示状态，不把运行中统一称为只读 |
| 首次连接 | 登录找电脑、扫码、手动输入；即时校验、扫码失败手动入口、桌面准备说明；批准后的自动进入限制在同一前台流程 |
| 连续会话 | 进程内保留正文、附件引用、提交快照与阅读锚点；离页停流并取消上传；最近五个会话历史缓存，历史淘汰不丢草稿和未决请求 |
| 常用控制 | 模型／effort 复用完整设置面板；插入／入队使用完整草稿与原始 turnId/revision；未知结果先核对，not-found 不自动重发 |
| 诊断 | 最近 200 条有界内存事件，按次运行匿名编号，只导出固定类别与版本；主动系统分享，不保存正文、路径、URL、令牌、Cookie 或原始响应 |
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
| 协议包 `dart test` | 71 项通过 |
| HTTPS 服务 `node --test tool/beta/smoke.test.mjs` | 4 项通过，覆盖真实账号网页／API、合成主机、配对码刷新与停机清理 |
| TLS `flutter test tool/beta/development_transport_test.dart` | 8 项通过，覆盖证书格式兼容、hostname 校验与正式身份拒绝测试 CA |
| 真实账号服务集成 | 1 项通过，浏览器回调仍使用测试适配器 |
| 真实主机服务集成 | 1 项通过，使用合成工作区与 runtime |
| `integration_test/app_flow_test.dart` | iOS 27、旧版 iOS、Android 三个专用模拟器通过 |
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

## 外部验收

实体 iPhone 直装需要匹配应用标识的开发签名与在线设备。相机、系统认证浏览器、中文候选词、文件选择、分享、LAN 权限及安全存储分别保留真机验收；模拟器结果不替代真机。生产移动登录仍需要另行部署本地后端／账号网页适配。
