# Liquid Glass 0.3.0 发布候选状态

日期：2026-10-13

后续：维护者已明确接受下述已知限制，组件 `0.3.0` 已发布，App 正式接入记录见 [0.3.0 接入验收](GLASS_0_3_0_ADOPTION.md)。下文保留首次发布尝试的原始失败和暂停状态，不代表当前仍未发布。

组件已完成 `0.3.0` 版本准备并推送，尚未发布到 pub.dev 或创建 GitHub Release。App 继续使用已发布的 hosted `0.2.1`，锁文件与 App 版本 `0.3.0+9` 保持不变。

## 发布身份与结果

- 组件候选：`9f3176842925c09978ba14300b7dd7e929a062da`
- 唯一选定 CI：[Component checks 38367232872](https://github.com/starroyhq/flutter-adaptive-liquid-glass/actions/runs/38367232872)
- 组件和示例静态分析通过，组件 255 项、示例 7 项测试通过
- Android 示例 APK 与 iOS 模拟器示例构建通过
- iOS 26.5 原生交互：10 项中 9 通过、1 失败；482.690 秒

失败用例为 `testBackgroundCancelsPaletteWhileItsFullScreenChildIsPresented`，在 `NativeAccessibilityUITests.swift:237` 的首次打开调用中触发 `The system palette must appear`，尚未进入全屏覆盖或后台操作。其余 8 项无障碍／色盘用例及 Slider 用例通过。

本次 xcresult 的失败录像末帧和 AX 均只有宿主页，没有色盘或模态背景；`Color calls: 0`，颜色保持 `ff808080`。因此不是可见色盘仅缺少 AX 标识导致的定位误报；日志未记录原生 `present` 的内部执行，不能据此断言其已完成。

这一表征与组件已记录的系统色盘首次打开问题一致；相关原生色盘实现和该测试在本次版本中均未变更。这些证据不能证明平台根因，也不能将已知限制写成已修复。此前纯 UIKit 的复现及原生验证边界见组件 [原生验收记录](https://github.com/starroyhq/flutter-adaptive-liquid-glass/blob/9f3176842925c09978ba14300b7dd7e929a062da/doc/native-accessibility-validation.md#release-decision-and-remaining-boundary)。

现有发布规则要求选定运行的全部 10 项原生测试通过，并禁止无改动重跑或空提交求绿。本轮保留失败结果，没有重跑、创建版本标签或发布包。发布需先解决失败，或由维护者明确接受已知限制并调整本次发布决定。

原始 CI 日志、结果 JSON 与准备信息保存在本机 `build/glass-release-0.3.0/`。GitHub 运行链接保留完整作业与测试产物，受仓库的产物保留期限制。

## App 已完成的改动

App actionSheet 测试改为依据独立取消组自身的可见区域进行真实系统点击，保留稳定位置、启用状态、屏幕／键盘范围和业务返回结果断言；浅深色均检查取消与删除流程，并在首次打开时记录原生合成截图。

候选的实际 App 验证见 [3a5779d 试用](GLASS_3A5779D_TRIAL.md) 和 [35d3d95 复验](GLASS_35D3D95_RECHECK.md)。后者与 `0.3.0` 发布候选的 Dart／Swift 运行代码相同，差异仅为版本、锁文件和文档。独立审查确认 App 测试未削弱真实点击与业务结果断言，历史记录没有冒充正式包或真机验收。

提交前在仍使用正式 `0.2.1` 的 App 工作区执行 `flutter analyze --no-pub` 和 `flutter test --no-pub --reporter expanded`：分析无问题，299 项测试全部通过。这些是当前 App 提交检查，不是已发布 `0.3.0` 接入的测试结果。

App 正式依赖接入、发布后回归与新安装包尚未执行。本轮没有 iPhone 安装或商店发布。
