# AgentKib 0.3.0+5：公开组件 0.2.1 接入

更新：2026-10-12。**已完成公开 0.2.1 接入、重新打包及本轮完整复验；首次嵌套关闭偶发失败尚未定位。** 自动检查、四项 fallback 回归和三个系统的正式入口冷启动通过。iOS 26 首轮组件套件为 5 通过、1 失败，实际页面为 1 通过；两次隔离诊断后，未修改源码、无诊断插桩的公开包单次完整复验为组件 6/6、实际页面 1/1，共 7 通过、0 失败、0 跳过。复验通过不能计作已修复或完全稳定，也不能覆盖首轮失败。

## 版本与边界

| 项目 | 值 |
| --- | --- |
| App | `agentkib_remote`，`0.3.0+5`，显示名 AgentKib |
| 本轮源码／产物提交 | `e6f0fc3706255be01191047d688fc9cc58abce45`，`codex/mobile-beta` |
| 正式／开发身份 | `ai.agentkib.remote` / `ai.agentkib.remote.dev` |
| 组件声明／锁定版本 | `flutter_adaptive_liquid_glass: ^0.2.1` / `0.2.1` |
| pub.dev 归档 SHA-256 | `9b436d67c196262291b3f9afb8087ba3fa5a56eaa1794c77f423e74eae58f45e` |
| 上游源码／tag | `c0422939b650cf06af4db9ddb084441cd27fc6a6` / `v0.2.1` |
| 工具链 | Flutter 3.41.9、Dart 3.11.5；本机 Xcode / SDK 27 |

正式安装使用提交的 `pubspec.lock` 与 `ios/Podfile.lock`，不使用 Git/path override 或相邻组件目录。生产构建仍从 `lib/main.dart` 进入，指向已有生产 API。此次只升级 App 组件并加强回归，不改协议、后台、注册政策或生产数据。

## 回归补强

保留既有 6 项原生组件用例和 1 项真实 App 页面用例，新增可观察结果检查：

- 每次切换标签同时等待 UIKit 选中态与 Flutter 目标页内容，防止未真正离页却误判重建恢复。
- 三种日期模式同时确认 Dart 当前模式和原生选中态，再通过系统轮盘实际修改值。
- 单次正向、反向拖动滑块，分别断言 0.8 / 0.2、开始／结束次数及 `onChangeEnd` 实际参数；重建后保持值且不新增回调。
- 颜色选择器首次打开、真实选色、未改色关闭，以及主题／标签重建后分别单次重开，检查值、回调次数及可访问性描述保持。
- 嵌套弹层、连续菜单、长按、确认与取消、键盘、搜索、草稿和实际页面返回保持原有严格断言。

新增状态文本仅位于 Debug/dev 专项宿主 `tool/glass_acceptance_app.dart`，不进入产品设置或生产页面。测试使用系统输入，不注入原生回调，不重复触摸直到成功，也不放宽失败断言。

## 已知限制

组件公开记录仍保留首次系统色盘偶发不呈现的问题：独立普通 UIKit 程序在部分云端运行也复现，窗口有／无对照都曾失败。尚不能归因为已确认的 Apple 缺陷，也不能保证真机不受影响。组件选定的最终 [CI 38156966672](https://github.com/starroyhq/flutter-adaptive-liquid-glass/actions/runs/38156966672) 四项检查通过、原生 10 项通过，不能消除这条独立复现限制。App 产品页面未新增颜色选择设置，专项宿主用于验收公开组件。

实体 iPhone／Android 的中文输入法候选、触感、声音、VoiceOver／TalkBack、帧率及稳定内存仍属于单独的真机验收。模拟器通过、包编译和静态签名校验均不能替代真机安装。

本轮 `e6f0fc3` 的私有 App [Remote checks 38159391955](https://github.com/starroyhq/agentkib-flutter/actions/runs/38159391955) 与 [Remote native glass acceptance 38159392186](https://github.com/starroyhq/agentkib-flutter/actions/runs/38159392186) 均未启动作业。注解明确是近期付款失败／支出额度限制，属于云端运行环境阻塞，不能记作测试执行失败或云端通过。证据为本机 `build/glass-public-021-checks/ci-status.json`；本轮未改动账单，也未向公开组件仓库上传私有 App 源码。

## 自动检查与平台回归

公开依赖安装已完成：`flutter pub get` 正常解析 hosted 0.2.1；Dart 和 Pod 锁文件仅改变该组件版本与校验值。`flutter analyze --no-pub` 无问题，`flutter test --no-pub --reporter expanded` 272 项通过，协议 `dart test --reporter expanded` 71 项通过；实际 diff 的独立只读审查无新增明确问题。

所有正式平台结果与产物均基于上表同一源码提交和公开组件，使用干净独立 checkout、提交内锁文件且无本地 override。iOS 构建使用 Xcode 27.0（27A266a）／SDK 27.0；实际测试系统如下，SDK 版本不替代 runtime 版本。

| 系统与测试 | 结果 | 范围与证据 |
| --- | --- | --- |
| Android 15 / API 35，正常材质页面 | 1 通过，0 失败，0 跳过；13 秒 | 新建／附件取消、键盘避让、返回、浅深色和重入草稿 |
| Android 15 / API 35，长会话 | 1 通过，0 失败，0 跳过；42 秒 | 300 条历史、100 次更新、5 次重入及额外 60 次更新 |
| iOS 18.6（22G86），正常材质页面 | 1 通过，0 失败，0 跳过；15 秒 | 与 Android 相同的实际页面流程 |
| iOS 18.6（22G86），长会话 | 1 通过，0 失败，0 跳过；26 秒 | 与 Android 相同的合成状态流程 |
| iOS 26.5（23F73），原始原生组件套件 | **5 通过，1 失败，0 跳过** | `build/glass-public-0.2.1-native/components/` |
| iOS 26.5（23F73），原始实际页面 XCTest | 1 通过，0 失败，0 跳过 | `build/glass-public-0.2.1-native/pages/` |
| iOS 26.5（23F73），无诊断插桩的公开包组件套件单次复验 | 6 通过，0 失败，0 跳过 | `build/glass-public-0.2.1-native/public-repeat/components/` |
| iOS 26.5（23F73），公开包实际页面单次复验 | 1 通过，0 失败，0 跳过 | `build/glass-public-0.2.1-native/public-repeat/pages/` |

四项 fallback 回归的具体命令、日志与结果位于 `build/remote-0.3.0-glass-0.2.1/REGRESSION_RESULTS.json`。正常材质流程保持 `reduceTransparency=false`、`reduceMotion=false`，不转换 Flutter 截图渲染表面，控制请求为 0。长会话沿用 `reduceTransparency=true` 的合成宿主，订阅峰值为 1；生命周期由测试 binding 驱动，不能等同操作系统进程回收。调试模拟器 RSS 仅作观察，不构成真机性能或无内存泄漏结论。

原生验收使用 App 专用 `5D585EF8-4BDF-4FA9-BC19-D23DB1ED75D5`，arm64 Debug-dev，专项入口 `tool/glass_acceptance_app.dart`。组件 scope 为 `GLASS_ACCEPTANCE_PAGES=false`，真实页面 scope 为 `true`；scope 各自保存原始 `.xcresult`、日志、AX 树、截图、命令与输入身份。设备此前用于诊断，本轮不是全新模拟器首次系统色盘冷启动对照。

### 嵌套弹层失败与诊断边界

`testNestedPresentationsRetainDraftAndRestoreNativeTabs` 在单次点击 `Close layer 2` 后，第 82 行未找到父层草稿文本。失败截图与 AX 实际仍完整显示 Layer 2，关闭按钮可见；因此本次是第二层未退出，不能解释为父层草稿清空、关闭过多或草稿滚出视口。原始结果已封存，尚未确认是触摸／回调未送达还是路由关闭未生效。

随后仅在隔离 Debug/dev 宿主追加合成路由及关闭回调日志，公开组件、Swift 触摸与断言不变。该单例在浅色和深色均通过，日志依次显示 `close-before`、对应 Layer 2 的 `didPop`、`close-after` 及 `dispose`。这次诊断未复现原始失败，**不构成已修复，也不将首轮正式结果改为 6/6**。证据位于 `build/glass-public-0.2.1-native/nested-diagnostic/`。

第二次隔离诊断在组件原生胶囊与 Dart 回调链追加日志，共收集 2,258 条原生事件和 278 条 Dart 事件，无 JSON 解析错误、事件拒绝或编码错误。浅／深色的 `Close layer 2` 分别为 `viewId=32/89`，均以 `epoch=5, sequence=1` 完成单次触摸、原生通道发送、Dart 回调、对应路由 `didPop` 与销毁。证据位于 `build/glass-public-0.2.1-native/capsule-diagnostic/trace-analysis.json`。这只能确认诊断运行中的事件链正常；原生与 Dart 计时起点不同，不据此计算跨时钟延迟。该次仍未复现首轮失败，诊断插桩没有进入正式源码或产物，不计作修复或正式套件通过。

### 未修改公开包的单次完整复验

两次诊断后，在同一干净 App 提交 `e6f0fc3`、hosted 0.2.1、无 override、无诊断插桩的独立副本执行一次有界的完整 6+1 复验，保持原有触摸和断言，不改为重复点击直到成功。组件套件已完成 6/6，嵌套用例沿用相同前序操作，浅深色各单次点击关闭均通过；首轮失败的原因仍未定位。

| 组件用例 | 结果／用例耗时 |
| --- | --- |
| 实际 App 确认、输入与操作弹层 | 通过，85.921 秒 |
| 原生紧凑／内联日期往返 | 通过，91.251 秒 |
| 日期模式与颜色往返 | 通过，171.494 秒 |
| 嵌套弹层、草稿与原生标签恢复 | 通过，220.632 秒 |
| 连续菜单与长按独立结果 | 通过，75.371 秒 |
| 数值控件、工具栏、搜索与主题状态 | 通过，134.180 秒 |

组件 `xcodebuild` 墙钟耗时 837.273 秒，Xcode observer 耗时 783.997 秒；这两项不等于单个用例时间。实际页面 `testCatalogAttachmentDraftThemeAndReturn` 也已 1/1 通过，用例 146.312 秒、observer 151.004 秒、墙钟 173.810 秒。本轮单次完整复验合计 7 通过、0 失败、0 跳过。

输入身份、组件及页面原始结果、截图／AX 与分项汇总封存于 `build/glass-public-0.2.1-native/public-repeat/`。`result-summary.json` 确认两个 scope 均解析 hosted 0.2.1、无 override，测试前后源码与共享包缓存关键文件校验值不变，独立工作区保持干净。该次未修改代码的复验通过，保留首轮偶发失败及未定位限制；两次诊断运行不计入这 7 项正式结果。

## 本轮重新构建的产物

本机目录为 `build/remote-0.3.0-glass-0.2.1/`。三份均由干净 `e6f0fc3706255be01191047d688fc9cc58abce45` 构建，使用正式入口 `lib/main.dart`、`prod`、生产 API 与账号地址，无测试 CA 或测试地址覆盖。后续仅文档提交不改变这些二进制的源码身份。**本轮内测产物已完成构建及身份验证，同一源码与公开组件的完整复验通过；首次偶发失败、首次系统色盘呈现及真机待验收限制仍保留。**

| 文件 | SHA-256 |
| --- | --- |
| `AgentKib-0.3.0+5-e6f0fc3-glass-0.2.1-prod-release.apk` | `1d77324354b028602952e18c61ec7af079dd852a193b1dfc179dd0ec2d5cb3e2` |
| `AgentKib-0.3.0+5-e6f0fc3-glass-0.2.1-prod-ios-simulator.zip` | `1703ff52cea600721580c1aaf02cad8e525ae9245b5a1f308253590665b4cd15` |
| `AgentKib-0.3.0+5-e6f0fc3-glass-0.2.1-prod-ios-device-unsigned.zip` | `2ca61dc05239f92dfbd8620e60f75acaf84d98f831b6e45c261d6bc3b7078ddc` |

- Android APK 为 Release 内测包，最低 Android 8 / API 26。既有本机 Android Debug 证书的 v2/v3 签名及 16 KiB 对齐通过，不是商店签名。
- iOS 模拟器 ZIP 为 Apple Silicon arm64 Debug-prod App，Xcode ad hoc 严格验签通过；Mach-O 的 Keychain 权限与 `ai.agentkib.remote` 匹配，不能用于实体 iPhone。
- iOS 设备 ZIP 为 iOS 16+ arm64 Release AOT 编译包，四个 Dart snapshot 符号存在且无 `kernel_blob.bin`。没有签名或 provisioning profile，不是可直装 IPA。

独立复核确认三个归档校验值、产物自身版本／包 ID、内嵌 App SHA 和组件归档 SHA 均与 manifest 相符；iOS 归档关键文件与已验签／检查的构建目录一致。安装、构建命令与限制见同目录 `INSTALL.md`；完整身份与证据索引见 `BUILD_INFO.json`、`SHA256SUMS.txt`、`SCREENSHOTS.json`。可在产物目录执行 `shasum -a 256 -c SHA256SUMS.txt` 复核归档。

正式 `lib/main.dart` 已在 Android 15 / API 35、iOS 18.6（22G86）、iOS 26.5（23F73）安装并冷启动。三张系统截图已检查，显示未登录电脑页，启动日志未发现 Keychain 权限错误或未处理异常。iOS 26 使用封存模拟器 ZIP 解压后的 App 安装；冷启动通过不替代交互验收，也不改变嵌套弹层首轮失败的记录。

本轮未登录生产账号、连接真实工作区或触发付费模型；未执行真机验收或生成签名 IPA。历史 `0.3.0+4` 产物保持原样，不作本轮替代。
