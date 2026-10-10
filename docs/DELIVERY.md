# 本地交付

原交付版本位于 `main`，保留 `codex/flutter-app` 分支。组件拆包在 `codex/extract-liquid-glass` 收尾，后续内测开发使用 `codex/mobile-beta`。应用与协议分别位于 `lib/`、`packages/agentkib_client/`；玻璃组件改为独立仓库的固定 Git SHA 依赖，Dart 包名为 `flutter_adaptive_liquid_glass`，公开类型使用 `LiquidGlass` 前缀。独立组件由另一任务维护，本仓库只接入已推送提交。下列原交付产物不代表新内测版本；新版证据单独记录。

## 构建产物

以下为原 `0.1.0` 交付记录。`0.2.0` 的构建、验收和限制单独记录在 [Mobile 内测记录](MOBILE_BETA.md)，旧产物不得替代本轮验证。

本机 `build/delivery/` 保存下列文件，均由正式应用入口 `lib/main.dart` 构建，不包含预览或集成测试入口。产物目录不提交到 Git。

| 文件 | 用途 |
| --- | --- |
| `AgentKib-dev-debug.apk` | Android 开发身份，应用标识 `com.agentkib.mobile.dev` |
| `AgentKib-prod-debug.apk` | Android 正式身份的调试测试包，应用标识 `com.agentkib.mobile`；不是商店签名包 |
| `AgentKib-dev-ios-simulator.zip` | iOS arm64 模拟器 `Runner.app`，不能安装到实体 iPhone |
| `SHA256SUMS.txt` | 三个本机构建文件的校验值 |

复现命令：

```sh
flutter pub get --enforce-lockfile
flutter build apk --debug --flavor dev --dart-define=AGENTKIB_DEV=true -t lib/main.dart
flutter build apk --debug --flavor prod --dart-define=AGENTKIB_DEV=false -t lib/main.dart
flutter run --debug --no-resident --flavor dev --dart-define=AGENTKIB_DEV=true -t lib/main.dart -d <dedicated-ios-simulator-id>
```

Android 输出位于 `build/app/outputs/flutter-apk/`，iOS 模拟器输出位于 `build/ios/iphonesimulator/Runner.app`。GitHub Actions 的独立构建产物保留14天；远程执行结果以对应提交的 Actions 记录为准。

## 启用条件

- 每台电脑必须开启现有 AgentKib Web 访问并单独配对。账号登录不授予远程控制权。
- 移动账号授权需要另行部署相邻后端与账号网页的本地适配，详见 [后端交付说明](BACKEND_ADAPTATION.md)。本轮没有生产部署。
- 实体设备签名、认证浏览器冷/热回调、系统中文输入法、相机/文件选择/分享、LAN权限和安全存储需要继续执行真机验收；不能把模拟器结果当作生产可用结论。
- 未创建后台推送服务，没有发布商店、公共组件包或签名发行版本。
