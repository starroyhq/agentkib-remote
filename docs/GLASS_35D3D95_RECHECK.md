# Liquid Glass 35d3d95 取消组复验

日期：2026-10-13

针对 [3a5779d 试用](GLASS_3A5779D_TRIAL.md) 中原生 actionSheet 取消组背景变成细条的问题，固定新提交进行本地复验。没有联系组件维护对话，没有修改组件源码或 pub cache。

结论：此前的取消组视觉问题在 iOS 26.5 本轮浅深色复验中均已解决，原生专项与实际页面 3/3 用例通过，无新增失败。App 业务代码不需要兼容补丁。

## 固定输入

- 组件：`35d3d95b1e91445d07a34c7b144f891aa70e60c4`，父提交 `3a5779d177816ba4d37381bc12ff57212f01867c`
- App：`b2c65014c832e608a7a2442b4c537b9eed5d8959`，加本轮 XCTest 浅深色覆盖
- XCTest SHA-256：`a1c4fd2d2f461db62aea991cbb6edf507a7da06f400dba4a89d26ba24ce1c64a`
- Flutter `3.41.9` / Dart `3.11.5`，Xcode 27，iOS 26.5 专用模拟器 `5D585EF8-4BDF-4FA9-BC19-D23DB1ED75D5`
- 组件仍声明 `0.2.1`；本次查询时远端 main 为 `c0422939b650cf06af4db9ddb084441cd27fc6a6`

使用独立 App 和固定组件副本，只有副本通过 `pubspec_overrides.yaml` 接入候选。主 App 的 hosted 依赖与锁文件未变；此记录不是已发布版本接入、Release 构建或真机验收。

完整输入和命令保存在 `build/glass-candidate-35d3d95/input.json`、`app-test-change.diff`、各 scope 的 `command.json` 和 `execution.json`。

## 实际改动与验收方式

组件只修改原生 actionSheet 的转场选择，取消从底部滑入，保留淡入及原有轻微缩放。fallback actionSheet、普通 alert、普通 sheet 和 popover 分支未变。

App 测试在浅色、深色下分别打开操作弹层，在任何滚动或点击取消之前捕获实际原生合成截图和 AX。继续检查按钮的屏幕与键盘范围、稳定位置及启用状态，以 XCTest 系统触摸执行取消／删除，并断言业务返回值。没有注入 bridge 回调，没有放宽点击或结果断言，没有启用 Flutter screenshot surface conversion。

## 结果

| 验证 | 结果 |
| --- | --- |
| App analyze / test | 静态分析通过，299 项测试通过 |
| 组件 analyze / test | 静态分析通过，255 项测试通过 |
| iOS 26.5 确认、输入、浅深色 actionSheet 取消／删除 | 1/1 通过，119.296 秒 |
| iOS 26.5 连续菜单、嵌套菜单、长按、标签恢复 | 1/1 通过，74.318 秒 |
| iOS 26.5 实际页面、键盘、附件弹层、草稿、主题、返回 | 1/1 通过，151.610 秒 |
| 取消组首次打开视觉 | 浅色、深色均恢复完整背景，文字位于玻璃内 |

新旧 AX 中取消组均为 `(16, 788, 370, 52)`；新截图玻璃完整覆盖该组，旧截图仅顶部细条。新的浅色截图与上轮复现使用相同位置和尺寸，因此可以直接比较。本轮同时确认了深色主题下的完整轮廓。

证据目录：`build/glass-candidate-35d3d95/evidence/`

- `cancel-first-open-light.png` / `.txt`
- `cancel-first-open-dark.png` / `.txt`

旧图保存在 `build/glass-candidate-3a5779d/evidence/cancel-first-open.png`。组件专项的原始 XCTest 记录为 `components/result.xcresult`。

实际页面的原始记录为 `pages/result.xcresult`。本轮每个原生用例执行一次，3 通过、0 失败、0 跳过，没有靠重跑获得通过结果。独立截图对照记录为 `checks/VISUAL_REVIEW.md`。

这证明新转场在受测场景下解决了持续变短的玻璃背景；本轮没有加入原生内部尺寸日志，不将上游 safe-area 的完整内部机制标为已独立证实。

## 范围与交付状态

本轮只改 App 的原生验收测试，并保存复验记录，没有业务页面适配。iOS 18 / Android 的 fallback 设备回归沿用上一轮记录，本次没有重新执行；这次差异不改变其运行路径，组件自动测试已重跑。

测试使用合成账号、电脑和会话，无真实控制派发。没有新的 Release 安装包或 iPhone 安装，正式组件依赖和手机版本不变。
