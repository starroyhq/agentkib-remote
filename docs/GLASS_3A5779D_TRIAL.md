# Liquid Glass 3a5779d 本地候选试用

日期：2026-10-13

后续状态：`35d3d95` 的复验已解决本文记录的取消组视觉问题，见 [新提交复验](GLASS_35D3D95_RECHECK.md)。下文保留 `3a5779d` 当时的失败与验证记录。

这是未发布组件提交的本地试用，不是 pub.dev 版本接入或正式发布验收。没有联系组件维护对话，没有修改组件仓库或 pub cache。

结论：候选与 App 的现有 API 兼容，受测交互通过；但 iOS 26.5 的 actionSheet 取消组存在已复现的原生玻璃背景高度异常，暂不切换正式依赖。App 仅调整了一处适配新布局的 XCTest，并保存本记录。

## 输入与隔离

- App 基线：`b2c65014c832e608a7a2442b4c537b9eed5d8959`，`0.3.0+9`
- 组件候选：`3a5779d177816ba4d37381bc12ff57212f01867c`
- 组件远端基线：`c0422939b650cf06af4db9ddb084441cd27fc6a6`
- 候选仍声明版本 `0.2.1`，本次开始时比远端多一个未推送提交
- Flutter `3.41.9` / Dart `3.11.5`，Xcode 27
- 独立 App 和组件副本通过 `pubspec_overrides.yaml` 指向上述固定提交
- 主 App `pubspec.yaml` / `pubspec.lock` 保留 hosted `0.2.1`，没有修改其他依赖
- 设备使用已有专用模拟器，账号、电脑、会话均为内存合成数据，没有真实控制派发

命令、输入身份、日志、xcresult 和截图保存在 `build/glass-candidate-3a5779d/`，入口为 `input.json`、`native-results.json`、`checks/summary.json` 和 `fallback/RESULTS.json`。

## 自动与设备检查

| 检查 | 结果 |
| --- | --- |
| App `flutter analyze --no-pub` | 通过 |
| App `flutter test --no-pub --reporter expanded` | 299 通过 |
| 组件 analyze / test | 分析通过，255 项测试通过 |
| iOS 18.6 默认 fallback 实际页面 | 1/1 通过 |
| Android 15 / API 35 默认 fallback 实际页面 | 环境恢复后原样复测 1/1 通过 |
| iOS 26.5 嵌套弹层、浅深色、输入保留、原生标签恢复 | 通过 |
| iOS 26.5 连续菜单、嵌套菜单、长按与独立返回值 | 通过 |
| iOS 26.5 实际页面、键盘、附件、草稿与主题 | 1/1 通过 |
| iOS 26.5 空页面切换残留 | 浅深色反复切换 1/1 通过，抽查截图无旧页面元素 |
| iOS 26.5 actionSheet 取消组 | 修正旧测试的滚动区假设后，交互 1/1 通过；视觉未通过 |

iOS 26 原生检查共覆盖 5 个不同用例。首轮组件组为 2 通过、1 失败；后两个页面用例通过，针对失败用例调整测试后单独复验通过。没有抹掉首轮失败或重复运行其他已通过用例。取消流程复验记录位于 `cancel-visible-recheck/`，单用例 83.191 秒，xcodebuild 墙钟 98.25 秒。

App 首次 analyze 因独立 checkout 的协议包没有初始化而缺少 `package:test`；执行该包 `dart pub get --enforce-lockfile` 后分析通过，未修改规则或源码。保留初始与最终日志。

Android 首轮系统出现 “System UI isn't responding”，抢占 `mCurrentFocus`，因此 IME 拒绝为 App 显示键盘。保留截图与 window/IME dumps；关闭专用模拟器的系统 ANR 弹窗后，不改源码、测试或依赖，原命令通过。不能把首轮失败当作候选组件回归。

## 发现的问题

### 原生取消组玻璃背景高度异常

在 iOS 26.5，actionSheet 新拆出的取消按钮具有完整点击区，但其原生玻璃背景仅呈现为顶部细条，文字落在背景之外。AX 中取消按钮、ScrollView 和 platform view 都是 `(16, 788, 370, 52)`；主操作组是 `(16, 651, 370, 129)`。

首轮截图来自测试失败后的状态，之前发生过五次主操作组拖拽。之后重新启动 App，在首次打开该 actionSheet、任何拖拽之前再次捕获截图和 AX，仍出现相同细条；因此可以排除这五次测试拖拽是必要触发条件。取消和删除操作均通过真实系统触摸及返回值断言，但视觉未通过。

首次打开截图：`build/glass-candidate-3a5779d/evidence/cancel-first-open.png`；对应 AX：同目录 `cancel-first-open.txt`。截图由 XCTest 原生合成捕获，没有启用 Flutter screenshot surface conversion。

优先排查 `native_liquid_glass 0.3.1` 中 `UIHostingController` / SwiftUI 的安全区处理：Flutter 已为弹层处理安全区，而上游 HostingController 未显式设置 `safeAreaRegions`，GeometryReader 的尺寸用于原生玻璃绘制。细条目测高度与 52 减去底部 34pt 安全区接近，但当前没有内部原生尺寸日志，**安全区仅为待验证推断，尚非已确认根因**。

详细定位和首轮原始截图见 `checks/NATIVE_CANCEL_SURFACE_REVIEW.md` 与 `components/all-attachments/manifest.json`；该初始审查的待复验项已由 `cancel-visible-recheck/attachments/manifest.json` 中的首次打开截图补齐。

### App XCTest 的滚动区假设过期

旧 `tap("Cancel action")` 会先把按钮滚动到面积最大的 ScrollView 中。候选将取消按钮放到主操作组之外的独立 52pt 高组；测试又排除了高度不超过 100pt 的 ScrollView，因此误报按钮不在可见滚动区，尚未实际点击。

App 测试改为使用现有 `tapVisible`，保留屏幕与键盘范围、稳定位置、启用状态检查、真实系统触摸和业务取消结果断言，并在点击前捕获截图。其余断言未放宽，组件源码未改。

## 覆盖范围

本次覆盖候选影响的弹窗布局、菜单与弹层、实际 App 页面、标签恢复以及组件自动测试。App 没有日期选择业务页，也未启用新 `fitContent` 参数，不能将组件单元测试描述为产品日期页面验收。

模拟器均为 Debug 构建。本次不包含新的 Release 打包、iPhone 安装、真机性能、中文输入法候选区、触感或无障碍完整验收；手机上的正式版本未被替换。
