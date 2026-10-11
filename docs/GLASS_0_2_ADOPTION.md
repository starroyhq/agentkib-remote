# App 0.3.0 接入 Liquid Glass 0.2.0

日期：2026-10-11。本文件记录本轮接入及验收状态；旧文档、旧 APK、旧 IPA 和组件示例的结果不作为本轮 App 交付证据。

当前已完成页面接入、自动测试、双端正式入口构建，以及 iOS 26 原生组件／实际页面回归。iOS 27 已通过实际页面、controls 和日期样式；组件 0.2.1 修复仍待公开发布后接入复验，因此本轮尚未收尾。

## 构建身份

| 项目 | 本轮值 |
| --- | --- |
| App | `agentkib_remote`，`0.3.0+4`，显示名 `AgentKib` |
| 组件依赖 | pub.dev `flutter_adaptive_liquid_glass: ^0.2.0` |
| 锁定组件版本 | `0.2.0` |
| 组件归档 SHA-256 | `040832aa31d42382d0c43044d23ae22e0bb2b79ee9e854691b2026a9ba422783` |
| 工具链基线 | Flutter `3.41.9` / Dart `3.11.5` |
| 正式／开发身份 | `ai.agentkib.remote` / `ai.agentkib.remote.dev` |
| 当前基线安装包 App SHA | `02de2aec1d3377d8c9e445aa211aa1e9577b7d84` |
| Android 产物身份 | 上述提交的正式入口 Release APK，详见下文；后续修改需重新记录产物身份 |

交付验证使用提交的 `pubspec.lock`，不使用 sibling path、`pubspec_overrides.yaml` 或组件 Git checkout。`componentSha` / `AGENTKIB_GLASS_SHA` 继续表示锁文件中的 pub.dev 归档 SHA-256。

## 实际页面接入

| 页面或公共入口 | 改动 |
| --- | --- |
| 公共确认操作 `lib/ui/common.dart` | 使用 `showLiquidGlassAlert`；取消、返回、点遮罩均保持未确认语义，危险操作继续标记 destructive |
| 公共输入操作 `lib/ui/common.dart` | 使用 `showLiquidGlassSheet`，保留 Flutter 表单、校验和文本编辑链路；初始 large detent，使用 `LayoutBuilder` 将操作区限制在可用高度的一半以内，表单与操作区分别滚动，避免键盘或收缩弹层遮挡确认按钮 |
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

组件的 label 缺陷由独立组件任务处理；本轮仍锁定公开 `0.2.0`，尚未发布或接入 `0.2.1`。

## 已执行验证

以下是本轮已经执行的检查；待完成项目不计入通过数量。

| 检查 | 当前结果与范围 |
| --- | --- |
| App `flutter analyze` | 无问题 |
| App 全量单元／Widget 测试 | `272` 项通过；继续修改后需记录最终复验结果 |
| 协议包测试 | `packages/agentkib_client` 的 `71` 项测试通过 |
| 页面接入针对性测试 | `beta_conversation_screen_test.dart`、`files_history_screen_test.dart`、`conversation_screen_test.dart` 共 `32` 项通过 |
| 无障碍修复后回归 | `files_history_screen_test.dart` `8` 项通过；相关 `dart analyze` 和 `git diff --check` 通过 |
| 公共输入弹层修复 | 四语言、键盘、拖小／展开与组合输入保留回归 `5/5` 通过；独立审查通过 |
| Android API 35 模拟器 | `integration_test/app_flow_test.dart` `1` 项通过；300 条历史、100 次流更新、5 次离页重入和额外 60 次更新，活跃订阅峰值为 1 |
| Android 实际页面 | `integration_test/glass_app_flow_test.dart` 正常渲染模式下 `1` 项通过（16 秒）：新建／附件弹层取消、系统键盘避让、返回、浅深主题切换与重入草稿保留，控制派发为 0。正常 fallback 材质另有系统截图验证 |
| iOS 18.6 fallback | `integration_test/app_flow_test.dart` `1` 项通过，使用合成状态和减少透明度；不作为原生控件命中证据 |
| iOS 18.6 正常材质实际页面 | 跨平台适配后的 `glass_app_flow_test.dart` `1` 项通过（15 秒），保留全部材质、键盘、返回、主题与草稿断言，控制派发为 0。实际 runtime `18.6 (22G86)`、编译 SDK `27.0` 分别记录；合成数据、未转换截图 surface |
| iOS 26 原生交互 | `53456f1` 的 [CI 38109213119](https://github.com/starroyhq/agentkib-flutter/actions/runs/38109213119) 组件 `6` 项、实际页面 `1` 项全部通过，无失败或跳过；含 compact／inline 日期。真实 iOS `26.5 (23F77)`，iPhone 17 Pro arm64，SDK `iphonesimulator26.5` |
| iOS 27 原生交互 | `glass-components-2.xcresult` 公共 helpers、浅深色嵌套弹层与 tab 恢复、连续菜单与长按通过；`glass-date-probe.xcresult` controls 完整用例、`glass-pages-4.xcresult` 实际页面、`glass-date-styles-1.xcresult` compact／inline 日期用例分别通过。颜色剩余项目见下文 |
| 独立 checkout CI | 新增 Android 回归后的 `1c0247c` [CI 38112863767](https://github.com/starroyhq/agentkib-flutter/actions/runs/38112863767) quality、Android dev／prod、iOS 模拟器构建全部通过；先前 `53456f1` 的 CI 同样通过 |
| Android 正式入口构建 | `prod` Release APK 已构建，v2／v3 签名核验通过，并在专用 API 35 模拟器安装、冷启动 |
| iOS 正式入口构建 | `Debug-prod` arm64 模拟器包通过；Xcode 生成模拟器临时签名、Mach-O Keychain entitlement，iOS 18.6／27 安装和冷启动通过，未出现未签名产物的 Keychain 启动错误 |
| iPhone Release 编译 | 干净 `1c0247c` checkout、公开组件 `0.2.0` 的设备端 `Release-prod` 编译通过（Xcode 58.2 秒）；`ai.agentkib.remote`、`0.3.0+4`、arm64 AOT、App 最低 iOS 16 及二进制构建身份已核对。未签名、未生成 IPA、未安装 |
| iPhone／Android 真机 | 未执行；输入法、触感、声音、读屏、帧率与内存需另行验收 |

页面回归覆盖了连续菜单、长按、取消与重开、打开菜单期间换轮／撤权、保留草稿、完整附件与历史引用派发，以及历史筛选撤权关闭。现有中文／emoji 注入测试继续通过，但测试注入不代替系统输入法候选词操作。

从 `367b1ba` 到 `53456f1` 的独立只读集成复查未发现新的行为缺陷；范围包括输入弹层生命周期、旧轮次菜单选择、未知结果、附件选择和历史过滤的离页／撤权／主机隔离。组件未发布候选的临时副本诊断与公开包验收分别记录，不将候选结果或旧构建计入最终交付。

隔离候选诊断已用固定组件提交 `259404bcaef81db748a5fdbe5536895622a58d44` 在 iOS 27 完成 `6` 项组件交互和 `1` 项实际页面回归。副本位于临时目录，未改变主 App 的公开依赖；证据归档在 ignored `build/glass-candidate-021`。独立审查后加强的颜色单例另行复验通过：无障碍描述必须在选色后变化，并在取消、主题与标签恢复后保持新值，不依赖固定的颜色名称或系统语言。这些候选结果不替代公开 `0.2.1` 发布后的正式复验。

组件候选 `6730b45` 的 [iOS 26.5 发布前检查](https://github.com/starroyhq/flutter-adaptive-liquid-glass/actions/runs/38113680500) 仍出现 catalog 色盘未呈现：日志记录了原生按钮完整的 `touchDown`、`touchUpInside` 和 `primaryActionTriggered`，因此该次失败不能归因为点击未投递。问题继续由组件任务处理；App 不通过重复点击、放宽断言或依赖未发布源码绕过此项。

Android 与 iOS 18.6 的 `app_flow` 使用合成账号、主机和会话，并采用减少透明度以稳定 Flutter 自动化输入。这些结果验证状态与订阅，不作为原生 UIKit 玻璃合成、原生控件命中或真机性能证据。订阅峰值也不代表已经完成内存泄漏诊断。

Android 的新增 `glass_app_flow` 使用正常 fallback，未开启减少透明度或减少动效。普通运行模式的系统截图证明浅深色新建弹层、附件弹层和系统键盘避让正常。Flutter 的 `convertFlutterSurfaceToImage` 会改变截图合成，导致底部标签看似透过弹层，且截图不包含系统键盘；因此该模式仅作辅助证据，不据此判断模糊效果，默认回归不转换 surface。所有设备数据仍为合成数据，没有登录生产账号。

同一页面测试已适配 Android／旧 iOS，仍断言实际使用 fallback；iOS 26+ 原生控件继续使用 XCTest。iOS 18.6 正常材质证据位于 `build/glass-0.2-delivery/ios18-normal-page-flow/`，源码基线为干净 `1c0247c` 加最小平台／报告命名适配，依赖与锁文件未变。该项验证实际交互和键盘避让，没有额外宣称独立截图视觉验收或真机读屏通过。

iOS 27 原生专项已实际编辑并保留日期选择器的三种 wheel 模式值；公开 0.2.0 在切换 tab 后点击颜色控件仍未打开面板，已交给组件任务修复。Switch、stepper、slider、搜索输入／清空／恢复与主题切换已完整通过。日期 compact／inline 正式用例验证了系统弹出、单次选值回调、精确日期及切换主题／标签后的选中态。先前用于定位的 skipped 结构探针未提交、不计通过；正式用例没有跳过项。

真实页面用例使用合成主机运行正式页面和路由：电脑→会话列表→聊天输入→附件菜单取消→返回→浅深色切换→重进会话，保留草稿并恢复原生标签栏。原生与 Flutter 混合页面的部分控件会报告 `isHittable=false`；测试只在控件存在、启用且实际 frame 位于可见区域内时发送一次中心坐标系统触摸，再断言实际状态变化，不调用组件回调、不重复派发点击。

## 本轮 Android 安装包

构建入口为 `lib/main.dart`，环境为 `prod`，版本 `0.3.0+4`，applicationId 为 `ai.agentkib.remote`。使用本机 Debug 证书签署 Release 构建，供内测直装，不是商店发布签名。

| 文件 | SHA-256 |
| --- | --- |
| `build/glass-0.2-delivery/AgentKib-0.3.0-prod-release.apk` | `8f5a3fbe78bafee36f4c024dab5a58c1ab9c7c1f1d1552b8564d106363349845` |

同目录 `BUILD_INFO.json` 与 `SHA256SUMS.txt` 记录 App／组件身份、工具链、签名方式及校验值。APK 已在专用 Android API 35 模拟器安装并冷启动；这不代表真机登录、生产会话或完整设备功能已经验收。

## 本轮 iOS 模拟器包

`build/glass-0.2-delivery/AgentKib-0.3.0-prod-ios-simulator.zip` 为正式入口的 `Debug-prod` arm64 模拟器包，不能安装到实体 iPhone。SHA-256：`1938c57253db7e4af3e895862f66e957b3cfc120acd3de38827f72f00fde2aa9`。源码和组件身份与上表一致，已验证二进制中的身份、模拟器权限段及签名。

运行产物使用 `CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-`，由 Xcode 生成模拟器 Keychain entitlement；`CODE_SIGNING_ALLOWED=NO` 仅适合编译检查或使用内存存储的测试宿主，不能作为正式入口可正常访问 Keychain 的证明。安装步骤见同目录 `INSTALL.md`。

此修正已于 `cdd4418` 接入 App CI，并用 [CI 38110484350](https://github.com/starroyhq/agentkib-flutter/actions/runs/38110484350) 实际下载的 `Debug-dev` 包独立验证：深度严格验签通过，Mach-O 含 Keychain 权限及 DER 段；在专用 iOS 18.6 模拟器安装、冷启动后显示正常电脑页，无 Keychain 启动错误。来源、签名日志、二进制检查和截图位于交付目录的 `ci-signed-simulator-*`。

设备端无签名 Release 编译记录位于 `build/glass-0.2-delivery/ios-device-release-baseline/`，用于验证正式入口的 AOT 构建，不能直接安装到 iPhone。旧签名 IPA 使用 `com.agentkib.mobile`，不能作为当前 `ai.agentkib.remote` 的签名或安装证明。

## 可复现命令

以下命令在 App 仓库根目录执行。使用独立测试模拟器，不复用其他任务正在操作的设备。

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter test --no-pub test/beta_conversation_screen_test.dart test/files_history_screen_test.dart test/conversation_screen_test.dart
```

协议检查在 `packages/agentkib_client` 目录执行 `dart test`。

设备集成测试使用已提交的干净 checkout 生成构建身份；开发地址只来自现有合成测试配置：

```sh
dart run tool/build_metadata.dart --environment dev --output build/glass-0.2/defines.json --extra-defines tool/beta/compile-only-defines.json
flutter test --no-pub integration_test/app_flow_test.dart --flavor dev --dart-define-from-file=build/glass-0.2/defines.json -d "$APP_TEST_DEVICE_ID"
```

Android／旧 iOS 实际页面回归使用现有隔离预览主机，无需账号服务或电脑；先执行 `flutter pub get --enforce-lockfile` 更新集成测试插件注册，再运行：

```sh
flutter test integration_test/glass_app_flow_test.dart --flavor dev --dart-define-from-file=tool/beta/compile-only-defines.json -d "$APP_TEST_DEVICE_ID"
```

可选截图收集使用 `flutter drive --driver=integration_test/glass_app_flow_driver.dart --target=integration_test/glass_app_flow_test.dart`，并保留相同 flavor、defines 和设备参数，另加 `--dart-define=GLASS_APP_FLOW_SCREENSHOTS=true`。这会转换 Flutter 渲染 surface；模糊与系统键盘视觉检查使用普通运行模式的系统截图，不使用这组辅助图片替代。

`APP_TEST_DEVICE_ID` 由操作者填写为本次专用 Android 或 iOS 模拟器 ID。此处提供复现方法，不意味着所有平台已经执行通过。

原生组件和真实页面 XCUITest 使用 `tool/glass_acceptance_app.dart`；组件模式为 `GLASS_ACCEPTANCE_PAGES=false`，实际页面模式为 `true`。以组件模式为例：

```sh
flutter build ios --simulator --debug --config-only --no-pub --flavor dev --dart-define=AGENTKIB_DEV=true --dart-define=GLASS_ACCEPTANCE_PAGES=false -t tool/glass_acceptance_app.dart
cd ios
pod install --deployment
xcodebuild -workspace Runner.xcworkspace -scheme GlassAcceptance -configuration Debug-dev -sdk iphonesimulator -destination "platform=iOS Simulator,id=$APP_TEST_DEVICE_ID" -derivedDataPath ../build/glass-native -resultBundlePath ../build/glass-native-components.xcresult -only-testing:RunnerUITests/GlassInteractionUITests -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 -collect-test-diagnostics never FLUTTER_TARGET=tool/glass_acceptance_app.dart ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO test
```

实际页面模式重新执行配置步骤，使用 `GLASS_ACCEPTANCE_PAGES=true`，测试类改为 `RunnerUITests/RemotePageUITests`，并使用不同的 result bundle 路径。`.github/workflows/glass-native.yml` 为两种模式分别创建专用 iOS 26 模拟器，检查实际运行时主版本，并保留 `.xcresult`。上表公开 `0.2.0` 基线已全部通过；后续组件版本需重新记录实际运行结果，不能仅凭配置存在宣称通过。

## 测试宿主与正式包隔离

`tool/glass_acceptance_app.dart` 不被 `lib/main.dart` 引用。它同时要求 Debug、`dev` flavor 和 `AGENTKIB_DEV=true`，不满足条件即拒绝启动。全部数据保存在内存，不创建生产账号、不读取真实工作区、不调用付费模型任务。

正式包始终指定 `-t lib/main.dart`，使用 `prod` 构建身份；不得将专项宿主或 `GLASS_ACCEPTANCE_PAGES` 当作生产入口。最终构建完成后记录真实 App SHA、组件归档 SHA、平台、构建模式及校验值，再更新本文件的待完成项。

真机性能、系统中文输入法、触感与声音、VoiceOver／TalkBack 完整流程仍需真实 iPhone 和 Android。模拟器截图、Widget 语义断言及自动化订阅检查不能替代这些项目。
