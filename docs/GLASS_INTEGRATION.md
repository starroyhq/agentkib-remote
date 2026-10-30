# Liquid Glass 组件接入验收

日期：2026-10-10。本文记录独立组件新版接入，不替换既有内测产物的构建身份或验收结果。

本文保留 0.1.1 及此前组件接入的历史结果。当前 App `0.3.0+5` / 组件 `0.2.1` 的页面迁移、构建和系统输入验收请看 [公开补丁接入记录](GLASS_0_2_1_ADOPTION.md)。

## 历史 pub.dev 0.1.1 接入

App 通过 `flutter_adaptive_liquid_glass: ^0.1.1` 引用公开包，`pubspec.lock`
固定实际版本 `0.1.1` 和归档 SHA-256。正常构建不再获取组件 Git 仓库，也不使用本地覆盖。
`AGENTKIB_GLASS_SHA` / 诊断导出的 `componentSha` 保留原字段名，当前值改为
pub.dev 锁文件中的包归档 SHA-256；旧产物记录的 Git SHA 保持原样。
iOS 锁文件同步到组件 pod `0.1.1`。本次变更不修改组件实现，也不重新定义下方历史产物的验收状态。

本次接入验证：`flutter pub get --enforce-lockfile`、`pod install`、
`flutter analyze --no-pub` 与 `flutter test --no-pub` 全部通过（App 共 260 项测试，
含新增 8 项构建身份测试）。实际 Dart 缓存与 iOS 插件链接均指向 pub.dev `0.1.1`。
实际依赖文件在独立临时干净 Git 目录中生成构建元数据成功；保留拒绝脏工作区和
本地覆盖的检查。本次没有重新生成 APK/IPA，后续交付需在统一提交后重新构建。

## 历史 Git 接入版本与范围

- 旧固定提交：`d5acda752f4ce291a8353e8a901c8e586004d035`。
- 组件交付提交：`0dbd9cc99b86a8abdbb963700d8c335ae53f34df`。
- 当时状态：组件 [CI 38035711296](https://github.com/starroyhq/flutter-adaptive-liquid-glass/actions/runs/38035711296) 与 App [CI 38036280047](https://github.com/starroyhq/agentkib-flutter/actions/runs/38036280047) 均成功；App 的 Git ref 与锁文件已更新，实际依赖缓存确认使用目标提交。
- 使用已推送的 Git 提交，不使用 sibling path 或本地 dependency override 代替交付验证。
- App 保持默认中性色和现有深浅主题设置，本轮不新增颜色选择或主题设置页。
- 自定义颜色由组件公共 `LiquidGlassColors` 接口提供；测试单独向真实聊天页面注入蓝、绿配色，不表示 App 已有用户可选自定义颜色功能。

## App 针对性测试

新增 `test/glass_integration_test.dart`，全部使用既有内存凭据与合成主机数据，不访问真实账号或会话。

| 场景 | 验证内容 | 状态 |
| --- | --- | --- |
| 电脑、会话、我的 | 实际 `AgentKibApp` 导航、共享胶囊、主题与分段选中状态同步 | Widget 测试通过 |
| 新建会话弹层 | 代理选择 sheet 使用根 Navigator，覆盖 tab 所属根路由；取消后恢复，不选择代理或派发任务 | Widget 测试通过 |
| 聊天输入 | 动态深浅切换后保持控制器、中文/emoji 草稿与文本选择；不自动发送 | Widget 测试通过 |
| 工具详情 | 详情往返和详情页切主题后保留原草稿，仍可单次发送 | Widget 测试通过 |
| 颜色注入 | 真实聊天页面中切换蓝/绿、深/浅，发送按钮材质使用注入 accent，草稿不重建 | Widget 测试通过 |
| 退出页面 | 挂载树释放后取消合成流订阅 | Widget 测试通过 |

实际执行命令：

```sh
flutter test test/glass_integration_test.dart --reporter expanded
flutter analyze
flutter test --reporter expanded
```

结果：定向测试 **2 项通过**；静态分析 **No issues found**；App 根目录全量单元/Widget 测试 **215 项通过**。未为通过测试修改业务逻辑或降低断言；本结果不包含设备集成测试。

## 构建与平台验收

| 检查 | 状态 |
| --- | --- |
| 新 ref 与 resolved-ref 一致，实际 package cache 为目标提交 | 已确认，缓存 Git HEAD 也是 `0dbd9cc99b86a8abdbb963700d8c335ae53f34df` |
| 无本地依赖覆盖的 App 静态分析和全量测试 | 通过，无 `pubspec_overrides.yaml` 或 `dependency_overrides` |
| Android App 构建 | 正式 `lib/main.dart` dev Debug APK 本地构建通过，包标识 `com.agentkib.mobile.dev`、版本 `0.2.0+2` |
| iOS App 构建 | 正式 `lib/main.dart` dev Debug 模拟器 arm64 构建通过；`--config-only` + `pod install --deployment` + `xcodebuild`，关闭签名 |
| iOS 26+ 原生弹层、嵌套弹层及 tab 恢复 | 组件独立示例在 iOS 27.0 模拟器通过混合 sheet、嵌套 dialog、交互状态保留、深浅色与蓝/绿配色、关闭后 tab 恢复；已移除强制 fallback 规避 |
| 旧版 iOS / Android fallback 深浅色、键盘、切页和列表 | 组件示例的 iOS 18.6 深浅色/Green、切页、键盘避让通过；Android API 35 深浅色、共享胶囊、切页及 options sheet 通过；App 三个平台集成测试见下文 |

Widget 测试只验证 Flutter 页面结构、业务状态与 fallback 的颜色传播，不能证明 UIKit 合成、原生点击或玻璃效果正确。系统中文输入法候选词、实体设备性能、VoiceOver/TalkBack 等项目只有实际执行后才更新验收状态。

## App 原生界面操作

使用 `tool/preview_app.dart` 合成预览，在本任务 iOS 27.0 模拟器运行，减少透明度和减少动效均关闭：

- 实际点击电脑、会话、我的原生标签栏，标签选中态与页面一致。
- 我的页面从深色切到浅色，原生分段与标签栏保持当前选择，页面可继续操作。
- 从共享顶部胶囊打开新建会话 sheet，底层原生胶囊/tab 被遮挡；点击遮罩取消后恢复，可以继续切换原生 tab。
- 浅色聊天中正文、工具活动、浮动输入区正常显示；软件键盘弹出后输入区移至键盘上方，点击正文收起后恢复。
- 实际注音输入法候选文字可确认；工具详情页进入/返回后中文草稿保留。自动化另覆盖中文/emoji、颜色切换与文本选择。

预览 fixture 未实现 control inspection/settings 请求，因此会话控制页显示错误状态，不能据此宣称设置弹窗业务联调通过。本轮原生混合弹层的实际合成证据来自独立组件示例和 App 的新建会话 sheet。

## 设备集成测试

从干净的 App `14be8dd36434f230c3d2c6cb0a400fec5f16e2fd` 隔离工作区执行 `integration_test/app_flow_test.dart`。全部使用内存凭据、合成账号/主机数据，不连接生产服务或运行模型任务。

| 平台 | 结果 |
| --- | --- |
| Android API 35 模拟器 | 1/1 通过 |
| iOS 18.6 模拟器 | 1/1 通过 |
| iOS 27.0 模拟器 | 1/1 通过 |

每次包含 300 条历史记录、首轮 100 次流更新、5 次页面退出/重入和额外 60 次流更新，检查草稿、阅读锚点、断连/恢复及前后台生命周期；各轮会话页活跃/峰值会话订阅均为 1，退出页面后为 0。中文与 emoji 由测试输入链路注入，不能替代真实输入法候选词验收。

该测试启用减少透明度以使 Flutter 测试点击可控，因此不作为原生材质合成证据。原生 tab 在新版 iOS 仍启用；混合原生 sheet/dialog 由组件独立示例验证；App 手工验证范围仅为上节所列场景，不包含控制设置的业务联调。

Android 测试结束时 Flutter 工具报告卸载默认包 `com.agentkib.mobile` 失败；测试为 `All tests passed`、退出码 0，后续 dev 正式入口 APK 构建通过，未为此改动设备上的其他应用。

可复现命令（为当前测试设备设置 `DEVICE_ID`）：

```sh
flutter pub get --enforce-lockfile
dart run tool/build_metadata.dart --environment dev --output build/glass-qa/defines.json --extra-defines tool/beta/compile-only-defines.json
flutter test integration_test/app_flow_test.dart --flavor dev --dart-define-from-file=build/glass-qa/defines.json --no-pub -d "$DEVICE_ID"
flutter build apk --debug --flavor dev --dart-define-from-file=build/glass-qa/defines.json --no-pub -t lib/main.dart
flutter build ios --simulator --debug --config-only --flavor dev --dart-define-from-file=build/glass-qa/defines.json --no-pub -t lib/main.dart
(cd ios && pod install --deployment && xcodebuild -workspace Runner.xcworkspace -scheme dev -configuration Debug-dev -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath ../build/ios-glass-qa ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build)
```

RSS 日志仅用于调试模拟器观察，不作为无内存泄漏或真机性能结论。

## 交付记录

- App 代码提交：`14be8dd36434f230c3d2c6cb0a400fec5f16e2fd`。
- 组件源代码提交：`0dbd9cc99b86a8abdbb963700d8c335ae53f34df`；后续 `9b146a7e41de68d86d1006a7afe2d26ef072a891` 仅更新组件验证文档，两个提交的独立 CI 均成功。
- App CI 的 quality、Android dev/prod、iOS simulator 全部通过，产物为 `android-dev-debug-apk`、`android-prod-debug-apk`、`ios-simulator-app`，保留至 2026-10-24。
- App 本轮产物保存在 `build/glass-delivery/14be8dd/`：`app-dev-debug.apk`、`ios-dev-simulator-arm64.tar.gz`、`defines.json`、含 SHA256 的 `manifest.json` 及本轮日志。构建元数据记录上述源提交，正式入口为 `lib/main.dart`；既有 `build/delivery-beta/` 保持原样。
- 本地产物使用独立 dev 标识与仅用于编译的回环地址配置；账号等功能需本地隔离测试服务。预览由另一个临时启动运行合成数据，不是本轮安装包入口。
- 独立临时 `PUB_CACHE` 从远端解析目标组件 SHA 成功，无本地路径覆盖；App 锁文件由包管理器生成。
- 真机 iOS 26、真实 GPU 性能、完整输入法、VoiceOver/TalkBack 与无障碍整条流程仍待实体设备验收。
