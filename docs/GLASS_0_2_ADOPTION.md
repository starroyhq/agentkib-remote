# App 0.3.0 接入 Liquid Glass 0.2.0

日期：2026-10-11。本文件记录本轮接入及验收状态；旧文档、旧 APK、旧 IPA 和组件示例的结果不作为本轮 App 交付证据。

## 构建身份

| 项目 | 本轮值 |
| --- | --- |
| App | `agentkib_remote`，`0.3.0+4`，显示名 `AgentKib` |
| 组件依赖 | pub.dev `flutter_adaptive_liquid_glass: ^0.2.0` |
| 锁定组件版本 | `0.2.0` |
| 组件归档 SHA-256 | `040832aa31d42382d0c43044d23ae22e0bb2b79ee9e854691b2026a9ba422783` |
| 工具链基线 | Flutter `3.41.9` / Dart `3.11.5` |
| 正式／开发身份 | `ai.agentkib.remote` / `ai.agentkib.remote.dev` |
| 最终 App SHA、产物校验值 | 待最终提交与正式入口构建完成后记录 |

交付验证使用提交的 `pubspec.lock`，不使用 sibling path、`pubspec_overrides.yaml` 或组件 Git checkout。`componentSha` / `AGENTKIB_GLASS_SHA` 继续表示锁文件中的 pub.dev 归档 SHA-256。

## 实际页面接入

| 页面或公共入口 | 改动 |
| --- | --- |
| 公共确认操作 `lib/ui/common.dart` | 使用 `showLiquidGlassAlert`；取消、返回、点遮罩均保持未确认语义，危险操作继续标记 destructive |
| 公共输入操作 `lib/ui/common.dart` | 使用 `showLiquidGlassSheet`，保留 Flutter 表单、校验和文本编辑链路 |
| 会话列表新建入口 | Codex／Claude 选择改为玻璃 action sheet；后续复杂新建表单保留原业务流程 |
| 聊天附件入口 | 文件／图片选择改为玻璃 action sheet；只调用现有系统选择器与上传流程 |
| 聊天输入区 | 插入／入队改为玻璃菜单，支持点击和长按，与发送／停止按钮组成同一连续胶囊 |
| 历史搜索 | 工作区、Agent、消息类型筛选改为玻璃菜单，支持点击和长按，显示当前选值 |

沿用中性配色和系统／浅色／深色主题，不在业务页面新增日期、颜色设置等演示功能。相邻按钮继续共用胶囊；输入框仍由 Flutter 管理焦点、选择和输入法。

弹层使用根 Navigator，并由既有 `LiquidGlassNavigatorObserver` 协调原生控件遮挡与恢复。组件专项测试入口用于覆盖日期、颜色、嵌套弹层等完整组件交互，不是生产功能入口。

## 状态与权限边界

- 新建会话保留主机代际、批准状态、实验功能、manage 权限和未决请求校验；弹层返回后再次检查，不跨电脑创建。
- 附件选择前和选择层返回后检查当前会话及上传能力；离页、撤权或身份变化后不恢复旧流程。
- 输入区菜单的 enabled 状态仍来自主机能力、运行状态、草稿和附件校验；发送、停止、插入、入队的执行门禁没有放宽。
- 打开输入区菜单时捕获主机代际、revision 和 turnId。选中时检查快照仍匹配，并重新检查实时权限；旧选择不会自动套用到新轮次，也不会产生未知结果或清除草稿。
- 历史筛选回调检查页面仍挂载且主机身份有效；撤权移除菜单锚点后关闭菜单，不保留旧主机筛选交互。
- 不新增服务端协议，不自动重放控制请求，不改变账号与主机凭据隔离。

历史筛选的无障碍标签已修复为完整的“类别：当前值”，选值变化后同步更新。回归同时检查 Flutter 语义树及传入原生按钮的标签。组件 `0.2.0` 的 fallback 语义树会合并显式标签与子文字，可能包含重复文本；当前检查证明当前值可获得，不等同于 VoiceOver／TalkBack 实际朗读验收。

## 已执行验证

以下是本轮已经执行的检查；待完成项目不计入通过数量。

| 检查 | 当前结果与范围 |
| --- | --- |
| App `flutter analyze` | 无问题 |
| App 全量单元／Widget 测试 | 最近一轮 `272` 项通过；最终工作区如继续修改，交付前需再记录最终运行结果 |
| 页面接入针对性测试 | `beta_conversation_screen_test.dart`、`files_history_screen_test.dart`、`conversation_screen_test.dart` 共 `32` 项通过 |
| 无障碍修复后回归 | `files_history_screen_test.dart` `8` 项通过；相关 `dart analyze` 和 `git diff --check` 通过 |
| Android API 35 模拟器 | `integration_test/app_flow_test.dart` `1` 项通过；300 条历史、100 次流更新、5 次离页重入和额外 60 次更新，活跃订阅峰值为 1 |
| iOS 26 原生全组件交互 | 新增专项宿主、XCUITest 和 CI 正在验证，结果待回填 |
| iOS 27 原生交互／实际页面 | 待完成本轮验证 |
| iOS 18 fallback／实际页面 | 待完成本轮验证 |
| Android／iOS 正式入口构建 | 待本轮构建完成、核对身份并记录产物校验值 |
| iPhone／Android 真机 | 未执行；输入法、触感、声音、读屏、帧率与内存需另行验收 |

页面回归覆盖了连续菜单、长按、取消与重开、打开菜单期间换轮／撤权、保留草稿、完整附件与历史引用派发，以及历史筛选撤权关闭。现有中文／emoji 注入测试继续通过，但测试注入不代替系统输入法候选词操作。

Android `app_flow` 使用合成账号、主机和会话，并采用减少透明度以稳定 Flutter 自动化输入。这项结果验证状态与订阅，不作为原生 UIKit 玻璃合成或真机性能证据。订阅峰值也不代表已经完成内存泄漏诊断。

## 可复现命令

以下命令在 App 仓库根目录执行。使用独立测试模拟器，不复用其他任务正在操作的设备。

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter test --no-pub test/beta_conversation_screen_test.dart test/files_history_screen_test.dart test/conversation_screen_test.dart
```

设备集成测试使用已提交的干净 checkout 生成构建身份；开发地址只来自现有合成测试配置：

```sh
dart run tool/build_metadata.dart --environment dev --output build/glass-0.2/defines.json --extra-defines tool/beta/compile-only-defines.json
flutter test --no-pub integration_test/app_flow_test.dart --flavor dev --dart-define-from-file=build/glass-0.2/defines.json -d "$APP_TEST_DEVICE_ID"
```

`APP_TEST_DEVICE_ID` 由操作者填写为本次专用 Android 或 iOS 模拟器 ID。此处提供复现方法，不意味着所有平台已经执行通过。

原生组件和真实页面 XCUITest 使用 `tool/glass_acceptance_app.dart`；组件模式为 `GLASS_ACCEPTANCE_PAGES=false`，实际页面模式为 `true`。以组件模式为例：

```sh
flutter build ios --simulator --debug --config-only --no-pub --flavor dev --dart-define=AGENTKIB_DEV=true --dart-define=GLASS_ACCEPTANCE_PAGES=false -t tool/glass_acceptance_app.dart
cd ios
pod install --deployment
xcodebuild -workspace Runner.xcworkspace -scheme GlassAcceptance -configuration Debug-dev -sdk iphonesimulator -destination "platform=iOS Simulator,id=$APP_TEST_DEVICE_ID" -derivedDataPath ../build/glass-native -resultBundlePath ../build/glass-native-components.xcresult -only-testing:RunnerUITests/GlassInteractionUITests -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 -collect-test-diagnostics never FLUTTER_TARGET=tool/glass_acceptance_app.dart ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO test
```

实际页面模式重新执行配置步骤，使用 `GLASS_ACCEPTANCE_PAGES=true`，测试类改为 `RunnerUITests/RemotePageUITests`，并使用不同的 result bundle 路径。`.github/workflows/glass-native.yml` 为两种模式分别创建专用 iOS 26 模拟器，检查实际运行时主版本，并保留 `.xcresult`；新增 CI 配置本身不代表 CI 已运行成功。

## 测试宿主与正式包隔离

`tool/glass_acceptance_app.dart` 不被 `lib/main.dart` 引用。它同时要求 Debug、`dev` flavor 和 `AGENTKIB_DEV=true`，不满足条件即拒绝启动。全部数据保存在内存，不创建生产账号、不读取真实工作区、不调用付费模型任务。

正式包始终指定 `-t lib/main.dart`，使用 `prod` 构建身份；不得将专项宿主或 `GLASS_ACCEPTANCE_PAGES` 当作生产入口。最终构建完成后记录真实 App SHA、组件归档 SHA、平台、构建模式及校验值，再更新本文件的待完成项。

真机性能、系统中文输入法、触感与声音、VoiceOver／TalkBack 完整流程仍需真实 iPhone 和 Android。模拟器截图、Widget 语义断言及自动化订阅检查不能替代这些项目。
