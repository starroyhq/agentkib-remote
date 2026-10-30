# AgentKib 0.3.0：Liquid Glass 接入与验收

> 历史基线：本页保留公开组件 0.2.0 及当时尚未发布的候选验收状态。2026-10-12 起的公开 0.2.1 接入、严格回归和新构建请看 [补丁接入记录](GLASS_0_2_1_ADOPTION.md)。下文“当前”均指该基线记录时点。

更新：2026-10-11。**当前交付基线是公开组件 `0.2.0`；`0.2.1` 尚未公开、尚未接入主 App，本轮尚未收尾。** 候选诊断、旧产物和组件示例不能代替最终公开版本验收。

## 当前完成与未完成

已完成：

- App 菜单、确认弹窗、输入弹层和长按接入；中性配色、浅深主题、连续胶囊与既有权限门禁保留。
- 公开 `0.2.0` 的 App／协议自动检查、Android 和 iOS 18.6 正常 fallback 实际页面回归、iOS 26 原生组件／实际页面回归。
- 正式入口 Android Release APK、iOS 模拟器包构建及模拟器冷启动；iPhone 无签名 Release AOT 编译。源码身份与验收范围见下表。

尚未完成：

- **组件补丁：**`0.2.1` 未公开；公开 `0.2.0` 在 iOS 27 特定标签切换后颜色面板打开仍有问题。候选通过不能计作修复交付，需公开发布、固定锁文件、复验并重建最终产物。
- **最新云端验收：**私有仓库 Actions 因付款失败或消费额度限制未启动全部作业。`f303ac0` / [38114473350](https://github.com/starroyhq/agentkib-flutter/actions/runs/38114473350) 的 quality、iOS 通过，Android 未启动；`d4c7704` / [38115497876](https://github.com/starroyhq/agentkib-flutter/actions/runs/38115497876) 及最新构建源码 `e16105a` / [38122054567](https://github.com/starroyhq/agentkib-flutter/actions/runs/38122054567) 未启动作业。check-run annotation 指向账单／额度，未分配 runner，**不是已执行测试失败**。未修改账单，也未将私有 App 源码上传到公开组件仓库。
- **真机：**iPhone／Android 实体设备均未验收，没有对应 `ai.agentkib.remote` 的本轮已安装签名 IPA。中文候选词、触感、声音、VoiceOver／TalkBack、帧率与稳定内存仍待实机验证。

最后完整通过的常规云端检查为 **`1c0247c` / [38112863767](https://github.com/starroyhq/agentkib-flutter/actions/runs/38112863767)**；最后完整通过的公开基线 iOS 26 原生检查为 **`53456f1` / [38109213119](https://github.com/starroyhq/agentkib-flutter/actions/runs/38109213119)**。它们不代表后续未启动作业已通过。

## 版本与构建身份

| 项目 | 当前公开基线 |
| --- | --- |
| App | `agentkib_remote`，`0.3.0+4`，显示名 `AgentKib` |
| 组件声明／锁定版本 | pub.dev `flutter_adaptive_liquid_glass: ^0.2.0`／`0.2.0` |
| 组件归档 SHA-256 | `040832aa31d42382d0c43044d23ae22e0bb2b79ee9e854691b2026a9ba422783` |
| 工具链 | Flutter `3.41.9` / Dart `3.11.5`；SDK 与实际系统运行时分别记录 |
| 正式／开发身份 | `ai.agentkib.remote` / `ai.agentkib.remote.dev` |
| 下列三份最新本地产物的 App SHA | `e16105adcbbafb00d22b7057eccd3e8c692c7ad1` |
| 最近完整常规 CI 基线 | `1c0247c0433dfc2fdc74414a829147de8a2bc143` |
| iOS 26 原生 CI 基线 | `53456f17a8dbb3d03dd4858645a6a8c247442251` |

正式验收按提交的 `pubspec.lock` 安装，不使用 sibling path、`pubspec_overrides.yaml` 或组件 Git checkout。`componentSha` / `AGENTKIB_GLASS_SHA` 表示锁文件中的 pub.dev 归档 SHA-256；源码或组件变化后重新记录产物身份。

## 实际接入与行为边界

| 页面或公共入口 | 接入内容 |
| --- | --- |
| `lib/ui/common.dart` 确认操作 | `showLiquidGlassAlert`；取消、返回、遮罩保持未确认语义，危险操作保留 destructive |
| `lib/ui/common.dart` 输入操作 | `showLiquidGlassSheet`；保留 Flutter 表单／输入法，初始 large detent，`LayoutBuilder` 将操作区限制在可用高度一半以内，表单与操作区独立滚动 |
| 会话列表新建 | Codex／Claude 选择使用 action sheet；后续复杂新建表单沿用原流程 |
| 聊天附件 | 文件／图片选择使用 action sheet，复用系统选择器与上传流程 |
| 聊天输入区 | 插入／入队使用点击／长按菜单，与发送／停止组成连续胶囊 |
| 历史搜索 | 工作区、Agent、类型筛选使用点击／长按菜单，显示当前值 |

弹层使用根 Navigator，由既有 `LiquidGlassNavigatorObserver` 协调原生控件遮挡与恢复。业务页面不新增日期、颜色等演示设置；输入框继续由 Flutter 管理焦点、选择和输入法。

- 新建操作在弹层返回后重验主机代际、批准状态、实验功能、manage 权限及未决请求，不跨电脑创建。
- 附件在选择前、返回后重验会话身份与上传能力；离页、撤权、身份变化后不恢复旧流程。
- 输入菜单保留能力、运行状态、草稿与附件门禁；打开时捕获主机代际、revision、turnId，选中时重验快照与权限，不将旧选择套用新轮次、不自动重放未知控制、不误清草稿。
- 历史筛选检查 mounted 与主机身份，撤权移除锚点后关闭菜单；账号／主机凭据隔离及服务端协议不变。

历史筛选无障碍标签已包含“类别：当前值”并随选择更新，回归检查 Flutter 语义及原生按钮标签。公开 `0.2.0` fallback 仍可能合并出重复文本；当前值可获得不等于 VoiceOver／TalkBack 实际朗读已通过。

## 公开 0.2.0 基线验收

只列已执行结果；不同源码与运行环境不合并计数。

| 检查 | 已完成结果与范围 |
| --- | --- |
| App／协议自动检查 | `flutter analyze` 无问题；App 单元／Widget `272` 通过，协议包 `71` 通过 |
| 页面与弹层回归 | 三个页面测试文件合计 `32` 通过；无障碍修复后历史测试 `8` 通过；公共输入弹层四语言、键盘、拖小／展开、组合输入保留 `5/5`，独立审查通过 |
| Android API 35 状态／恢复 | `app_flow_test.dart` `1` 通过：300 条历史、100 次更新、5 次重入及额外 60 次更新，订阅峰值 1。使用减少透明度，不代表正常材质或内存泄漏验收 |
| Android API 35 实际页面 | `glass_app_flow_test.dart` `1` 通过，16 秒；正常 fallback、未减少透明度／动效、未转换 surface。覆盖新建／附件取消、键盘避让、返回、浅深切换、重入草稿，派发 0；另有正常系统截图 |
| iOS 18.6 状态／恢复 | `app_flow_test.dart` `1` 通过，合成状态、减少透明度；不计作原生控件命中 |
| iOS 18.6 正常实际页面 | 跨平台 `glass_app_flow_test.dart` `1` 通过，15 秒；同一组材质／键盘／页面断言，派发 0，未转换 surface。runtime `18.6 (22G86)`，SDK `27.0`；干净 `1c0247c` 加最小平台／报告命名适配 |
| iOS 26 原生组件与页面 | `53456f1` / CI `38109213119`：组件 `6`、实际页面 `1` 全通过，无失败／跳过，含 compact／inline 日期；iPhone 17 Pro arm64，runtime `26.5 (23F77)`，SDK `iphonesimulator26.5` |
| iOS 27 原生检查 | helpers、嵌套弹层／tab 恢复、连续菜单／长按、controls、三种 wheel 日期、compact／inline 日期及实际页面分别通过；颜色剩余问题未计为通过，证据见附录 |
| 独立 checkout CI | `1c0247c` / CI `38112863767`：quality、Android dev／prod、iOS 模拟器构建全部通过 |
| Android 正式入口 | `prod` Release APK v2／v3 验签通过，专用 API 35 安装、冷启动通过 |
| iOS 正式入口 | 最新 `e16105a` 的 `Debug-prod` arm64 模拟器包，Xcode 临时签名与 Mach-O Keychain 权限核验通过；iOS 18.6／26.5 安装、冷启动，无 Keychain 启动错误。旧 `02de2ae` 基线另有 iOS 27 冷启动记录 |
| iPhone Release 编译 | 干净 `e16105a`、公开 `0.2.0`、`Release-prod` 编译通过（62.7 秒），arm64 AOT、身份、最低 iOS 16 已核对；未签名、无 IPA、未安装 |
| 真实 iPhone／Android | 未执行 |

页面回归还覆盖旧轮次选择、菜单打开时撤权、附件／历史引用保留、取消与重开。`367b1ba` 至 `53456f1` 的独立只读复查未发现新增行为缺陷。中文／emoji 注入不替代系统候选词；模拟器结果和订阅峰值不替代实机性能结论。

原生实际页面使用合成主机与真实路由。混合页面控件报告 `isHittable=false` 时，仅在存在、启用、frame 可见时发送一次系统中心触摸，再断言实际状态变化；不调用回调、不重复派发。专项组件模式与实际页面模式分别验收。

Android 可选 `convertFlutterSurfaceToImage` 截图会改变合成，曾出现 tab 文字透出且不含系统键盘，仅供辅助；正常材质视觉使用普通 preview 的系统截图。默认回归不转换 surface，iOS 18.6 本项没有额外独立截图视觉或读屏验收。

## 可用基线产物与校验值

最新文件位于 ignored `build/remote-0.3.0-public-baseline/`，入口 `lib/main.dart`，`prod`、生产地址、`0.3.0+4`，从干净 `e16105a…` checkout 构建，组件为公开 `0.2.0`，没有本地依赖覆盖。三份二进制均核对嵌入的 App／组件身份。**它们不是待发布 `0.2.1` 的最终产物。**

| 文件 | 构建／签名与用途 | SHA-256 |
| --- | --- | --- |
| `AgentKib-0.3.0-e16105a-public-0.2.0-prod-release.apk` | `ai.agentkib.remote`，Release；本机 Debug 证书内测直装，非商店签名 | `8594a47065ac637ecef6f9ae9a18a1fe291d6cbab96ac415c36565285eb8319d` |
| `AgentKib-0.3.0-e16105a-public-0.2.0-prod-ios-simulator.zip` | `ai.agentkib.remote`，`Debug-prod` arm64 模拟器包；不能安装到实体 iPhone | `539f86487b9f3e0aeae61e9fdb55010d045e95ba085cdd8224f54ad21a11da57` |
| `AgentKib-0.3.0-e16105a-public-0.2.0-prod-ios-device-unsigned.zip` | `Release-prod` arm64 AOT、无签名 `Runner.app`；编译产物，不能直接安装 | `2d6cde506144055d374354c25ff6057bf2d87b66b0c7ab80d2b86ae765370b53` |

同目录 `BUILD_INFO.json`、`SHA256SUMS.txt`、`INSTALL.md` 保存完整身份、核验及安装说明。Android API 35、iOS 18.6／26.5 的冷启动日志和系统截图也保存在此目录；启动核验没有登录或修改生产账号。后续文档提交不改变这些产物的源码 SHA。

旧 `02de2ae` 安装包和此前验收证据仍保留在 `build/glass-0.2-delivery/`，不覆盖、不作为最新下载入口；其中 `ios-device-release-baseline/` 是旧 `1c0247c` 编译记录。旧 `com.agentkib.mobile` IPA 不证明当前身份的签名或安装。

正式入口模拟器包用 `CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-` 让 Xcode 写入应用／Keychain entitlement；关闭签名仅适合编译或内存测试宿主。CI 修正 `cdd4418` / [38110484350](https://github.com/starroyhq/agentkib-flutter/actions/runs/38110484350) 实际下载的 `Debug-dev` 包也已独立验签，核对 Mach-O 权限／DER 段，并在 iOS 18.6 冷启动通过，证据为 `ci-signed-simulator-*`。

## 可复现命令

在干净 App checkout 使用本轮工具链；设备 ID 必须指定空闲的专用测试设备。命令存在不等于该平台已通过。

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter test --no-pub test/beta_conversation_screen_test.dart test/files_history_screen_test.dart test/conversation_screen_test.dart
```

协议检查在 `packages/agentkib_client` 执行 `dart test`。正常 fallback 页面使用内存合成主机，无需账号服务或电脑：

```sh
flutter test --no-pub integration_test/glass_app_flow_test.dart --flavor dev --dart-define-from-file=tool/beta/compile-only-defines.json -d "$APP_TEST_DEVICE_ID"
```

该测试支持 Android／旧 iOS，仍严格断言实际 fallback。先执行 `pub get`，避免先前 Release 注册遗漏集成测试插件。状态／订阅专项将目标改为 `integration_test/app_flow_test.dart`。如需记录提交身份，先生成下列定义并替换测试命令的 defines 文件：

```sh
dart run tool/build_metadata.dart --environment dev --output build/glass-0.2/defines.json --extra-defines tool/beta/compile-only-defines.json
```

可选辅助截图输出 `glass-app-flow-report.json`，不能替代普通运行时的材质／系统键盘视觉检查：

```sh
GLASS_APP_FLOW_OUTPUT=build/glass-page-captures flutter drive --no-pub --driver=integration_test/glass_app_flow_driver.dart --target=integration_test/glass_app_flow_test.dart --flavor dev --dart-define-from-file=tool/beta/compile-only-defines.json --dart-define=GLASS_APP_FLOW_SCREENSHOTS=true -d "$APP_TEST_DEVICE_ID"
```

iOS 原生 XCTest 组件模式为 `GLASS_ACCEPTANCE_PAGES=false`：

```sh
flutter build ios --simulator --debug --config-only --no-pub --flavor dev --dart-define=AGENTKIB_DEV=true --dart-define=GLASS_ACCEPTANCE_PAGES=false -t tool/glass_acceptance_app.dart
cd ios
pod install --deployment
xcodebuild -workspace Runner.xcworkspace -scheme GlassAcceptance -configuration Debug-dev -sdk iphonesimulator -destination "platform=iOS Simulator,id=$APP_TEST_DEVICE_ID" -derivedDataPath ../build/glass-native -resultBundlePath ../build/glass-native-components.xcresult -only-testing:RunnerUITests/GlassInteractionUITests -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 -collect-test-diagnostics never FLUTTER_TARGET=tool/glass_acceptance_app.dart ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO test
```

实际页面从仓库根目录重新配置 `GLASS_ACCEPTANCE_PAGES=true`，改用 `RunnerUITests/RemotePageUITests` 和独立 result bundle。`.github/workflows/glass-native.yml` 为两种模式创建专用 iOS 26 模拟器，核对 runtime 并保留 `.xcresult`。

正式构建在仓库根目录指定 `lib/main.dart`：

```sh
dart run tool/build_metadata.dart --environment prod --output build/glass-0.2/prod-defines.json
flutter build apk --release --flavor prod --dart-define-from-file=build/glass-0.2/prod-defines.json -t lib/main.dart
flutter build ios --release --no-codesign --flavor prod --dart-define-from-file=build/glass-0.2/prod-defines.json -t lib/main.dart
```

iOS 命令只验证编译，不生成可直装 IPA；模拟器正式入口签名及安装见交付目录 `INSTALL.md`。`tool/glass_acceptance_app.dart` 不被生产入口引用，要求 Debug、dev flavor 和 `AGENTKIB_DEV=true`，否则拒绝启动；内存合成数据不访问真实工作区或派发付费模型。不得将专项宿主或 `GLASS_ACCEPTANCE_PAGES` 用作生产入口。

## 附录：证据索引与候选诊断

公开基线的 ignored 证据（下表“原交付目录”指 `build/glass-0.2-delivery/`）：

| 内容 | 路径 |
| --- | --- |
| iOS 26 的 6 组件＋1 页面 | `build/glass-ci-components-4/`、`build/glass-ci-pages-4/`；原交付目录 `baseline-0.2.0-*` |
| Android 正常页面、身份与系统截图 | 原交付目录 `android-fallback-page-flow-*`、`android-normal-surface-*.png` |
| iOS 18.6 正常页面 | 原交付目录 `ios18-normal-page-flow/` |
| iOS 27 已通过子项 | `build/` 下的 `glass-components-2.xcresult`、`glass-date-probe.xcresult`、`glass-pages-4.xcresult`、`glass-date-styles-1.xcresult` |
| 历史签名与设备编译 | 原交付目录 `ci-signed-simulator-*`、`ios-device-release-baseline/` |
| 最新三份构建与冷启动 | `build/remote-0.3.0-public-baseline/` |

以下只用于诊断，**没有改动主 App 的公开依赖，不是正式补丁接入或最终产物**：

| 候选／环境 | 有限结论与证据 |
| --- | --- |
| 固定 `259404bcaef81db748a5fdbe5536895622a58d44`，隔离 App、iOS 27 | 6 个组件＋1 个实际页面通过；后续加强颜色描述变化及取消／主题／标签恢复保留断言。`build/glass-candidate-021/` |
| `6730b45`，组件 catalog 云端 iOS 26.5 | [38113680500](https://github.com/starroyhq/flutter-adaptive-liquid-glass/actions/runs/38113680500) 色盘未呈现，已有完整 touchDown／touchUpInside／primaryActionTriggered，不能归因为未点击；未靠重复点击或放宽断言绕过 |
| 固定 `e07b64ce37940acecf06d742f8a0416cb2319cb6`，App 专项宿主、iOS 27 | 严格日期／颜色／标签往返单项通过，121.387 秒；`build/glass-candidate-021-e07b64c/` |
| 同一 `e07b64c`，App 专用 iOS `26.5 (23F73)`、SDK `27.0` | 严格单项通过，119.357 秒；`GLASS_ACCEPTANCE_PAGES=false` 合成专项宿主，**不是实际页面回归**；`build/glass-candidate-021-e07b64c-ios26/` |
| 固定 `e142e8c939adb3cd3682cff92fc6361f423e1527`，App 专项宿主、iOS `26.5 (23F73)`、SDK `27.0` | 严格日期／颜色／标签单项通过，117.656 秒；组件候选的云端 catalog 仍失败，未发布。`build/glass-candidate-021-e142e8c-ios26/` |
| 同一 `e142e8c` 的云端 SDK 26.5 示例 App，原始二进制安装到全新本地 iOS `26.5 (23F73)` 设备，UI runner 使用 SDK 27 | 原严格 catalog 单项 `1/1` 通过，34.886 秒；首次打开、关闭、tab 重建后重开均通过。归档、构建目录和安装目录的文件摘要一致。仅说明 SDK 26.5 App 加首次设备状态不足以解释云端失败；云端 runtime／runner／环境仍不同。`build/glass-cloud-sdk-cold-e142e8c/` |

两次 e07 的 App 宿主基线为 `cdd4418128ca265362e5efa6c7ed5c3c24649548`，未改变定位器、增加触摸重试或放宽断言；日期三模式、首次开颜色面板、真实拖动、关闭／取消、主题和标签恢复均验证，颜色名称及回调次数不硬编码。本机 iOS 26.5 构建 `23F73` 与云端 `23F77`、App 专项宿主与组件 catalog 都不同，不能用本机候选通过覆盖云端失败或代替公开包复验。

面向补丁版本的强化 Swift 回归已保存到 ignored `build/pending-glass-0.2.1/strict-native-regression.patch`，源文件摘要为 `ed241d9412997cffc8df9d2b62a320e745bef6eafa109464e6f7b8105616b800`。App 主工作区保留公开 `0.2.0` 的已提交测试；待组件公开发布后应用补丁、更新锁文件、执行完整回归并重建，不把未发布候选要求混入当前公开基线。
