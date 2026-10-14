# Liquid Glass 0.4.0 正式包接入

日期：2026-10-14

App 的组件依赖升级到 pub.dev `flutter_adaptive_liquid_glass: ^0.4.0`，版本与归档摘要由 `pubspec.lock` 固定。接入同时让弹层按内容定高并用上组件的操作条（`lib/ui/sheets.dart`），没有协议或业务逻辑变更。会话头部随内容增高是此前单独提交的改动，见 [UI 一致性](UI_CONSISTENCY.md#会话头部)。App 自身版本仍是 `0.3.0+10`，没有重新构建或安装 iPhone 包：设备上已安装的 `0.3.0+10` 仍带组件 `0.3.0`。

## 发布与依赖身份

- 组件：[pub.dev 0.4.0](https://pub.dev/packages/flutter_adaptive_liquid_glass/versions/0.4.0)
- GitHub：[v0.4.0](https://github.com/starroyhq/flutter-adaptive-liquid-glass/releases/tag/v0.4.0)
- 发布标签提交：`595896a3a7d9e2d97d02c56103e07d64309d204e`
- pub.dev 归档 SHA-256：`0c941f6d2ed60324b65861e7cac1042415ae5ac5eb934a21b02756a4046d115f`
- iOS 组件 Pod 版本：`0.4.0`，podspec checksum：`320a4525e560f7d95e1bbbb261313e1b88eba532`
- 原生依赖仍固定 `native_liquid_glass 0.3.1`

直接下载的 pub.dev 归档摘要与 API 及 App 锁文件一致。归档中 `lib/`、`ios/` 的 42 个文件与 `pubspec.yaml` 同发布标签逐字节一致。App 的 `package_config.json` 解析到 pub.dev hosted `0.4.0`，没有 `pubspec_overrides.yaml` 或相邻目录覆盖。`pub get` 在上传后几分钟内命中过旧的 CDN 索引（提示该约束不匹配任何版本），约一分钟后正常解析，没有手改解析缓存或锁文件。

## 发布门禁

组件 [Component checks 38510623761](https://github.com/starroyhq/flutter-adaptive-liquid-glass/actions/runs/38510623761) 对应发布标签提交：质量、Android 与 iOS 示例构建通过，iOS 26.5 原生交互 10/10 首次运行通过，其中包括 `0.3.0` 发布时失败的系统色盘首次打开用例。这只是一次结果：该问题的根因仍未确认，没有据此宣称已修复。GitHub Release 由 `Publish release assets`（run 38512555750）从该轮成功的构建作业发布，附 `SHA256SUMS`。

## App 变更

- `lib/ui/sheets.dart`：`showAppSheet` 改用 `showLiquidGlassSheet(fitContent: true)`，面板与内容等高，最高占可用空间的 92%，贴底部安全区，键盘出现时在键盘之上；`AppSheetPage` 的按钮行改用 `LiquidGlassActionBar`，最后一个动作是靠右的主按钮，其余动作合并为靠左的一个胶囊。不可关闭的弹层仍没有手柄且忽略遮罩。
- 原生玻璃面板在弹层滑入时偏矮或缺失的症状（见 [首次试用记录](GLASS_3A5779D_TRIAL.md)）由组件处理：组件改用自有 UIKit 面板，其验证记录见组件的 `doc/native-surface-validation.md`。App 没有自绘玻璃，也没有为此绕行。
- 确认键仍以 `input-confirm` 标识被原生测试找到：组件把动作 id 作为原生按钮的无障碍标识。Swift 测试没有改动。
- `test/support/sheet_actions.dart` 改为读 `LiquidGlassActionBar` 的动作，新增 `test/app_sheet_test.dart` 5 项。

## App 验证

验证使用与工作区相同源码和锁文件的临时副本（锁文件逐字节一致），工具链仍为 Flutter `3.41.9` / Dart `3.11.5`，所有检查都通过正式 hosted 包解析。

| 检查 | 结果 |
| --- | --- |
| App `flutter pub get --enforce-lockfile` | 通过，hosted `0.4.0`，归档摘要正确 |
| 协议包 `dart pub get --enforce-lockfile` | 通过，协议源码未变更 |
| `flutter analyze --no-pub` | 无问题 |
| `flutter test --no-pub` | 331 通过、0 失败；基线 323，会话头部新增 3，弹层新增 5 |
| `pod install --deployment` | 通过，Podfile.lock 与 `0.4.0` 一致 |
| iOS 26.5 原生 XCUITest（`GlassAcceptance`，Debug-dev） | `GlassInteractionUITests` 6/6、`RemotePageUITests` 1/1、`RemoteEmptyTabUITests` 1/1 |
| iOS 18.6 fallback 流程 `glass_app_flow_test` | 通过 |
| Android Dev Debug APK | 构建通过，Gradle 147.9 秒；183,779,634 字节，SHA-256 `d3c71078b8fe8fc55282baf85871b10918f22ca7cc7743a72a1fdbfd2e6227b9` |

Android 构建使用 `flutter build apk --debug --no-pub --flavor dev --dart-define-from-file=tool/beta/compile-only-defines.json`。构建产物只用于本轮依赖兼容检查，不是新增交付。

此前对同一组件代码（发布前的 `9935ca7` 快照，与 `0.4.0` 只差版本号与文档）的模拟器截图检查记录在 [UI 一致性](UI_CONSISTENCY.md#弹层按内容定高)。

## 未覆盖

- 没有真机验证，也没有构建或安装新的 iPhone 包；组件的示例下载不是 AgentKib App 的安装包。
- 其余弹层（新建会话、会话设置、目标、提问、审批）只由 Widget 测试与验收宿主覆盖，没有在原生模式下逐个看过。
- 系统色盘首次打开的原生问题没有处理，也没有在 App 里复现过。
