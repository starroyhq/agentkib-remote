# Liquid Glass 0.3.0 正式包接入

日期：2026-10-13

App 的组件依赖升级到 pub.dev `flutter_adaptive_liquid_glass: ^0.3.0`，版本与归档摘要由 `pubspec.lock` 固定。接入验证时 App 自身版本为 `0.3.0+9`，没有新增业务组件调用或修改协议；随后 iPhone 交付递增至 `0.3.0+10`。

## 发布与依赖身份

- 组件：[pub.dev 0.3.0](https://pub.dev/packages/flutter_adaptive_liquid_glass/versions/0.3.0)
- GitHub：[v0.3.0](https://github.com/starroyhq/flutter-adaptive-liquid-glass/releases/tag/v0.3.0)
- 发布标签提交：`a05e008fec0335a7fd87acf1589ad16d824b5de4`
- pub.dev 归档 SHA-256：`9a6a373d03ad81e4b4baf7d0fedf0578de96f40b0150fdf70e53bf5978a75535`
- iOS 组件 Pod 版本：`0.3.0`，podspec checksum：`9dde3e55f1816cf3f08a125f8b04a98b9b26dc66`
- 原生依赖仍固定 `native_liquid_glass 0.3.1`；其 CocoaPods 内部版本不同于 Dart 包版本，不代表依赖回退

直接下载的 pub.dev 归档摘要与 API 及 App 锁文件一致。归档中的 40 个受 Git 管理的 `lib/`、`ios/` 与 `pubspec.yaml` 文件逐字节匹配发布标签。App 的 `package_config.json` 解析到 pub.dev hosted `0.3.0`，没有 `pubspec_overrides.yaml` 或相邻目录覆盖。`pub get` 最初命中发布前的 CDN 索引缓存，缓存更新后正常解析成功，没有手改解析缓存或锁文件。

## 已接受的原生限制

唯一选定的组件 [CI 38367232872](https://github.com/starroyhq/flutter-adaptive-liquid-glass/actions/runs/38367232872) 对应 `9f3176842925c09978ba14300b7dd7e929a062da`：分析、组件 255 项／示例 7 项测试和双端示例构建通过；iOS 26.5 原生交互为 9/10，通过项包含 Slider，失败为系统色盘首次打开未显示，根因未确认。

维护者明确接受该已知限制并授权发布。原始失败、截图、断言和测试顺序保留，没有重跑以求绿，也没有把整轮 CI 标为成功。最终标签只比受测提交多四份发布文档，运行代码、原生代码、测试、依赖和构建元数据相同。GitHub Release 附件来自该轮成功的 Android／iOS 构建作业，原始 ZIP 的 API 摘要、ZIP 完整性及上传后的 GitHub 摘要均已核对；Release 附有 `SHA256SUMS` 与公开来源记录。

这次发布决定只适用于 `0.3.0`。历史失败见 [首次发布尝试](GLASS_0_3_0_RELEASE_STATUS.md)，完整限制与发布例外见 [组件发布说明](https://github.com/starroyhq/flutter-adaptive-liquid-glass/blob/v0.3.0/doc/release-0.3.0.md)。

## App 验证

验证使用独立 checkout，基于 App `9c31d0e` 加本次三个依赖文件的变更，工具链仍为 Flutter `3.41.9` / Dart `3.11.5`。所有检查均通过正式 hosted 包解析，日志保存在本机 `build/glass-release-0.3.0/hosted-*`。

| 检查 | 结果 |
| --- | --- |
| App `flutter pub get --enforce-lockfile` | 通过，正式 hosted `0.3.0`，归档摘要正确 |
| 协议包 `dart pub get --enforce-lockfile` | 通过，协议源码未变更 |
| `flutter analyze --no-pub` | 无问题 |
| `flutter test --no-pub --reporter expanded` | 299 通过、0 失败、0 跳过，执行一次 |
| Android Dev Debug APK | 构建通过，Gradle 51.3 秒 |
| iOS arm64 Dev Debug 模拟器 App | `pod install --deployment` 与 `xcodebuild` 通过，编译 52.230 秒 |
| iOS 模拟器签名检查 | `codesign --verify --deep --strict` 通过 |

Android 构建使用 `flutter build apk --debug --no-pub --flavor dev --dart-define-from-file=tool/beta/compile-only-defines.json`。APK 为 183,749,514 字节，SHA-256 `fc30d1210f00000ec86a7cdb69d50c44465091152d86c2a2c354f3c1f0857810`。iOS 使用相同开发定义，先生成 Flutter 配置，再以 `Debug-dev`、`ARCHS=arm64` 和模拟器 ad-hoc 签名构建。构建产物仅用于本轮依赖兼容检查，不是新增 Release 交付。

自动检查与构建结束后，副本中的三个依赖文件仍与主工作区一致，没有为测试修改锁文件、源码或校验规则。App 的既有公共 API 无需兼容补丁。

此前同一运行代码的 iOS 26.5 实际交互复验见 [35d3d95 复验](GLASS_35D3D95_RECHECK.md)：浅深色取消／删除、连续与嵌套菜单、长按、标签恢复以及实际页面、键盘、附件、草稿三个用例通过。该候选验证与本轮正式包构建分别记录，没有将其当作新真机测试。

上述接入验证没有安装新的 iPhone 构建。随后按用户要求，以干净提交 `0924b6e` 构建生产地址的 `0.3.0+10` Release，并原地安装、成功启动 iPhone Air；版本与运行进程已核对，见 [iPhone 交付记录](DELIVERY.md#03010-正式玻璃组件与-iphone-安装)。未上传商店，组件 Release 的示例下载也不是 AgentKib App 的安装包。
