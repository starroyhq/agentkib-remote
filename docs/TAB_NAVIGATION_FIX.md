# 0.3.0+6 主标签切换修复

## 原因与改动

用户在 iPhone 上报告从会话切换到电脑后，旧空状态的电脑图标、提示和按钮短暂残留。三个同级路由原先使用 `GoRoute.builder` 生成默认 MaterialPage，在 iOS 触发约 500ms 的 Cupertino 页面转场；退出页在新页入场期间仍参与绘制，而页内没有独立的不透明背景。旧内容约向左移动三分之一屏的现象与该转场一致。

三个主标签改为 `NoTransitionPage`，页面内容使用随主题变化的不透明背景，旧页在切换时退出；会话详情、文件等页面仍使用原有推入／返回动画。组件继续锁定公开 `flutter_adaptive_liquid_glass 0.2.1`，没有修改组件源码或版本。本次不处理此前嵌套弹层关闭的独立偶发问题。

构建源码：`44994fb693b2a730813084bd2d144bda551dfc43`。版本：`0.3.0+6`，正式入口 `lib/main.dart`，生产地址与 `ai.agentkib.remote` 身份不变。后续文档提交不替换安装包的源码身份。

## 自动回归

- 修复前，新增未配对回归在 iOS／Android、浅／深色四种组合均检测到旧页面首帧仍 onstage；两个 iOS 详情转场用例通过。
- 修复后，同一组 6 个测试全部通过。覆盖首个已应用路由帧、120ms 中间帧、连续七次切换、旧提示与玻璃按钮退出，以及详情页推入／返回的实际位置变化。
- `flutter analyze` 无问题；`flutter test --no-pub --reporter expanded` 共 278 项通过。
- 原生测试增加 Debug-dev 隔离空态：`GLASS_ACCEPTANCE_PAGES=true`、`GLASS_ACCEPTANCE_EMPTY=true`，不连接生产账号／电脑。`RemoteEmptyTabUITests` 使用真实 UIKit 标签点击，检查当前内容与旧文字／原生按钮退出，截图核对装饰图标。
- XCTest 等待系统空闲，仅覆盖稳定后的原生合成；首帧保证由 Widget 回归提供，不能将 XCTest 截图描述为逐帧验证。

## 平台与安装记录

原生测试首次在初始页定位失败，尚未点击标签：iOS 把标题和说明合并成一个无障碍节点，精确整段 label 与单行标题不相等。随后将测试查询改为完整语义行匹配，保留旧页面消失断言。第二次运行已通过电脑→我的切换，账户按钮断言因错误预期“登录”而失败，实际文案为“登录 / 注册”；同样只修正定位。最终测试提交 `d7ca17951c94e5968f3635f6d7c87492492111b2` 只改 XCTest，产品源码仍与 `44994fb` 相同。两次原失败及截图均保留，不能记为产品回归通过。

两个 Release 包均来自独立干净 checkout，正式入口、生产地址、无本地依赖覆盖；Flutter 3.41.9／Dart 3.11.5，iOS 使用 Xcode 27。

| 产物 | SHA-256 | 验证 |
| --- | --- | --- |
| `android/AgentKib-0.3.0+6-44994fb-glass-0.2.1-prod-release.apk` | `ea1bfb2db2bb45ec2fa8bc159d3ebdee3f54c1838ea8e84ae9030d09d267dd3c` | Release AOT、包身份、内嵌提交及生产地址、v2/v3 签名、16 KiB 对齐 |
| `ios/AgentKib-0.3.0+6-44994fb-glass-0.2.1-prod-development-signed.ipa` | `fe85b58343a102ab434bac4d866f69fee0eaf4709a5d9d8cd2046eb01ccedbe3` | arm64 Release AOT、包身份、内嵌提交及生产地址、严格深度验签、归档完整性 |

产物位于本机 `build/tab-navigation-0.3.0+6/`。Android 使用已有本机内测证书，未安装设备；iOS 使用已有 Apple Development 身份和 profile，仅供登记的 iPhone 直装。签名材料、安装包及详细构建日志不提交 Git。Android 首轮 `--no-pub` 导致生成目录保留 integration_test 注册，按既有标准 Release 命令让 Flutter 重新生成注册后通过，未修改源码或依赖。

iOS 26.5 专用模拟器（iPhone 17 Pro，Xcode 27 编译）执行 `xcodebuild -scheme GlassAcceptance -configuration Debug-dev -only-testing:RunnerUITests/RemoteEmptyTabUITests test` 与 `RemotePageUITests`，最终各 1/1 通过、0 跳过。前者覆盖浅深色各两轮真实原生 tab 点击；后者覆盖目录、详情、附件取消、系统键盘输入、主题切换和草稿保留。`build/tab-route-build6-native/` 保存初始定位失败、最终 `.xcresult`、截图与 AX；Widget 首帧回归和原生稳定态验收分别记录。

独立核对浅深色会话→电脑／我的截图和 AX：会话中央的灰电脑图标及非 TabBar 的“电脑”胶囊随页面退出，电脑页显示正确标题和扫码／连接工具栏，账号页没有旧空状态。底部原生标签栏保留，深色未选中标签也正常显示。

实体 iPhone Air（iOS 27.0.1）使用原 bundle、签名身份和 Keychain 前缀覆盖更新，未卸载。`devicectl device install app` 已返回成功；首次启动因锁屏被拒绝。用户解锁后，已在设备 App 清单确认 `ai.agentkib.remote` 为 **0.3.0+6**，启动成功，并在后续进程查询中确认仍在运行。本机 `ios/INSTALLATION.json` 保留安装、解锁后的版本与启动核验结果；这不等同于真机快速切换和完整交互验收。

本次没有登录生产账号、派发模型任务或修改服务端。真机快速切换、性能、输入法和系统权限未作为本次通过项；组件此前嵌套弹层的独立偶发问题也未据此宣称修复。
