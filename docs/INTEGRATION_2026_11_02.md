# 2026-11-02 本地主线整合

本轮只整合 AgentKib Remote。未修改云端、桌面或玻璃组件仓库，未推送、部署、上传或安装新包。

## 来源与差异决策

| 来源 | 固定版本 | 处理 |
| --- | --- | --- |
| 原本地 main | `40ce94816ea983be8e85a976abe8be3049a6d591` | 保留至整合验证完成；它是远端 main 的祖先 |
| 获取到的 origin/main | `7b7a07b3d3c0f2f0113898cecd7252e2a74f1ffc` | 用作整合起点，包含后续已完成的页面和协议工作 |
| PR #4 | `3278e07e74aa8b3de5c7a4c8d9214a0a69348f74` | 保留云端电脑名、64 字符校验／改名读回、开放注册与活动行布局修复 |
| feat/redesign-p8 | `4fb37e0` | 合入文件链接／系统打开、安装标记、账号配对生命周期、目录折叠、运行状态、输入区与历史游标恢复 |
| 原工作区 27 个代码／配置文件 | 未提交内容 | 核对快照：业务实现与测试已被 PR #4 覆盖；版本统一为 `1.0.0+2`。Info.plist 仅排版差异；本机签名改用忽略的 xcconfig，不带回 Xcode 硬编码 build 1 |

云端电脑名是当前账号的显示覆盖，不写入本地 `SavedHost.name`。退出账号后恢复本地标签；电脑自己报告的名称只有在本地名称仍是地址时才补入。P8 的「退出登录结束配对、保留电脑条目」行为保留，但不将账号 token 发送给电脑。

本轮审查补上账号结束／同地址新配对的异步隔离、账号绑定暂未成功时重试、安装标记 IO 失败保护、初始化中的目录展开选择与文件路径提示边界回归。退出事件在 UI 清理前同步捕获旧连接，界面立即隔离，电脑端撤销请求完成后再关闭连接；后继连接沿用存储 drain，可能短暂等待旧请求的超时。初始化期间的新配对通过代次保护，仍清理旧磁盘电脑的凭据。系统打开文件的下载副本在离页／权限失效后清理。

所有 Runner 配置可选包含 `ios/Flutter/Signing.local.xcconfig`；模板已提交，实际 team 只留本机。App 版本来自 `pubspec.yaml`，不在 pbxproj 写固定构建号。组件保持锁定的 pub.dev `0.7.0`，未使用相邻目录覆盖。

## 验证

以下为本次整合工作区的实际执行结果，工具链 Flutter 3.41.9／Dart 3.11.5；未使用依赖覆盖。

| 检查 | 结果 |
| --- | --- |
| `flutter analyze --no-pub` | 无问题 |
| `flutter test --no-pub --reporter expanded` | 753 通过，1 条条件跳过 |
| 协议 `dart analyze` / `dart test` | 无问题／232 通过，含新增 P8 HTTP 合同测试 |
| 真实隔离桌面 `integration/real_service_test.dart` | 2 通过，TLS、SSE、LAN 线路及匿名预览；不包含桌面尚未合并的账号绑定接口 |
| 真实隔离账号 `tool/integration_account/account_service_test.dart` | 3 通过；使用 PR #4 对应后端 `07e6613`，覆盖开放注册、共享电脑名和原生账号生命周期 |
| code-review Standards / Spec | 基线 `7b7a07b`，修复后复核至 `ad80be1`，两路均 no finding |

复现账号检查时必须设置 `AGENTKIB_BACKEND_SOURCE` 为含 PR #4 电脑名／开放注册实现的后端 checkout；旧后端工作区默认邀请码策略会使测试夹具在启动时退出。未改动任何后端文件或策略配置。

Release 构建使用干净提交 `d1c334f592485086201b41ac25a553041211ea8b` 重新生成的 prod metadata。之后仅补充本文构建记录，业务源码未变。

- `flutter build ios --release --no-codesign --flavor prod --dart-define-from-file=build/metadata/prod-integration-20261102.json`：通过，产物 `build/ios/iphoneos/Runner.app`，未签名；核对应用标识 `ai.agentkib.remote`、版本 `1.0.0`、构建号 `2`、最低 iOS `16.0`。
- `flutter build apk --release --flavor prod --dart-define-from-file=build/metadata/prod-integration-20261102.json`：通过，产物 `build/app/outputs/flutter-apk/app-prod-release.apk`；SHA-256 `97ac5dc2ffef0912f6fc3b8dc4fa79ea8e484a749b641fe4516fe74bc648c54e`。
- 工具链 Flutter 3.41.9／Dart 3.11.5、Xcode 27.1（27A9275），组件 0.7.0 的归档 SHA-256 `f5181a87ba9528876e7eb03ffca0534dced6753d8bfcc7df57334b05d3970406`。
- 上述产物保存在 `codex/integrate-main-20261102` 的整合工作区，不代表原工作区 `build/` 内的旧产物已更新。

## 兼容与尚未执行的验收

- 当前桌面 main 尚无 `account-binding` 路由。App 对 404 保持兼容；只有支持该接口的桌面版本才可实现电脑端的账号绑定、撤销与租约续期，本轮没有合并该桌面分支。
- 本地测试只使用合成账号、临时工作区与回环服务，不修改生产账号，不派发真实模型任务。
- 系统 Keychain 重装、文件系统查看、实际换网、相机／分享、键盘及 iOS 原生玻璃交互仍需实体设备验收；构建通过不等于这些行为已验证。
- 本轮仅合并本地 main，PR #4 的远端状态不因本地合并而改变。
