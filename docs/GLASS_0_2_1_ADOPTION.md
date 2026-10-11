# AgentKib 0.3.0+5：公开组件 0.2.1 接入

更新：2026-10-12。本轮使用 pub.dev 公开包，独立候选诊断不计入正式验收。正式平台回归和产物结果在同一源码提交构建完成后补齐。

## 版本与边界

| 项目 | 值 |
| --- | --- |
| App | `agentkib_remote`，`0.3.0+5`，显示名 AgentKib |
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

此前私有 App Actions 存在账单／额度阻塞；本轮云端执行状态按对应新提交实际结果记录，不改动账单，也不向公开组件仓库上传私有 App 源码。

## 验收与产物

公开依赖安装已完成：`flutter pub get` 正常解析 hosted 0.2.1；Dart 和 Pod 锁文件仅改变该组件版本与校验值。`flutter analyze --no-pub` 无问题，`flutter test --no-pub --reporter expanded` 272 项通过，协议 `dart test --reporter expanded` 71 项通过；实际 diff 的独立只读审查无新增明确问题。

同一源码提交的正式平台验证与产物正在执行，完成后补充具体用例数量、SDK／runtime、证据路径、产物校验值和安装说明。历史 `0.3.0+4` 产物保持原样，不作本轮替代。
