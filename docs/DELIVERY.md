# 本地交付

原交付版本位于 `main`，保留 `codex/flutter-app` 分支。组件拆包在 `codex/extract-liquid-glass` 收尾，后续内测开发使用 `codex/mobile-beta`。应用与协议分别位于 `lib/`、`packages/agentkib_client/`；当前源码通过 pub.dev 引用 `flutter_adaptive_liquid_glass: ^0.3.0`，锁文件固定版本与包归档 SHA-256，公开类型使用 `LiquidGlass` 前缀。独立组件由另一任务维护，本仓库只接入已发布版本。

## 0.3.0+10 正式玻璃组件与 iPhone 安装

2026-10-13，构建源码 `0924b6e9680b924f108a6d3a4b2de0c5e83eff93`，组件为 pub.dev `flutter_adaptive_liquid_glass 0.3.0`，归档 SHA-256 为 `9a6a373d03ad81e4b4baf7d0fedf0578de96f40b0150fdf70e53bf5978a75535`。本轮只递增构建号及更新交付文档；组件接入已通过分析与 299 项 App 测试，完整记录及已接受的首次系统色盘呈现限制见 [0.3.0 接入](GLASS_0_3_0_ADOPTION.md)。

从独立干净 checkout 执行 `flutter pub get --enforce-lockfile`，生成生产构建身份后运行 `flutter build ios --release --no-codesign --flavor prod --dart-define-from-file=build/metadata/prod.json -t lib/main.dart`，Xcode 编译 68.1 秒。无本地依赖覆盖，沿用原开发证书、设备 profile、bundle 与 Keychain 身份签名：

- `build/glass-0.3.0+10/ios/AgentKib-0.3.0+10-0924b6e-glass-0.3.0-prod-development-signed.ipa`
- SHA-256：`7d22be133f9651a58f5fdf8d3910fa8ead4420babb2f85166d35ba0048609112`
- arm64 Release AOT、二进制中的源码/组件身份与生产地址、27 个 Agent 图标及许可、21 个嵌套签名项、严格深度验签、IPA 完整性核对通过
- 已向用户 iPhone Air 原地覆盖安装，没有卸载或清除应用数据；设备 App 清单确认 `0.3.0` / 构建号 `10`
- 首次启动命令遇到 CoreDevice XPC 连接不可用；连接恢复后启动成功，随后按新安装路径确认同一 PID 仍在运行

同目录保存 `BUILD_INFO.json`、`SHA256SUMS.txt`、安装说明及构建、签名、设备检查记录。本轮完成 Release 构建、安装与启动检查，未重新执行完整真机交互或性能验收，也未构建 Android、推送 App 分支或上传商店。IPA 仅供已有 profile 登记的设备直装。

## 历史 0.3.0+9 Agent 来源图标

源码 `defa645d1aabfa0cda110a72278e1610eb964e4f`，组件仍为公开 `0.2.1`，未新增依赖。复用 Web 的 9 种 Agent 图标与规范名称，补齐会话列表、来源筛选、会话页头和历史搜索；未知来源保留原名称及通用图标，筛选和请求继续使用原始 Agent ID。素材及 MIT 许可见 `assets/agents/`，使用系统 WebKit 从原 SVG 生成三档透明 PNG，避免 CoreSVG 路径错误及低分辨率滤镜栅格化。

`flutter analyze --no-pub` 无问题；`flutter test --no-pub --reporter expanded` 全部 299 项通过。最终资产另通过资源解码/主题/语义测试与实际目录 Widget 截图检查，独立浏览器对照确认全部来源图标正常。这些检查不代替完整原生交互回归。

iPhone 产物来自独立干净 checkout、正式入口和生产地址，沿用已有开发签名和登记设备 profile：

- `build/agent-identity-0.3.0+9/ios/AgentKib-0.3.0+9-defa645-glass-0.2.1-prod-development-signed.ipa`
- SHA-256：`e7bcfee3bdadae51f030a99fe2001b1c91b8dd19ae7d33c54246b5a2e00ed4a1`
- arm64 Release AOT、27 个打包图标、许可、嵌入身份、严格深度签名和归档完整性核对通过
- 已原地安装用户 iPhone 并成功启动，设备查询确认为 `0.3.0` / 构建号 `9`；原应用数据保留

同目录保存构建、签名、安装和启动日志、`BUILD_INFO.json`、`SHA256SUMS.txt`、Widget 截图。本轮未重新生成 Android 包、未执行完整真机交互回归，未部署服务器或发布商店。

## 历史 0.3.0+8 会话目录过滤修复

源码 `af49af3aa0bc55e3a264c786d799d9f9799d6a68`，包含 `6ae61a7` 的目录与访问隔离修复，组件继续锁定公开 `0.2.1`。按 Web 规则从列表、搜索、分组、筛选和空状态排除 `auxiliary` / `execution`，保留来源未知与普通分叉会话；旧链接不能绕过，目录刷新后关闭已被排除的会话，不停止或重放任务，未决回执身份继续保留。修复代码通过 `flutter analyze` 和 294 项 App 测试；本次随后只递增构建号。

本机产物位于 `build/session-catalog-0.3.0+8/`，两个平台均从独立干净 checkout 使用原工具链、正式入口、生产地址及锁文件构建，无本地组件覆盖：

- `android/AgentKib-0.3.0+8-af49af3-glass-0.2.1-prod-release.apk`：Release AOT，沿用本机内测签名；实际包名和构建号、三架构 AOT、16 KiB 对齐、签名及嵌入的源码/组件身份、生产地址均通过核对
- `ios/AgentKib-0.3.0+8-af49af3-glass-0.2.1-prod-development-signed.ipa`：arm64 Release AOT，沿用已有开发签名与登记设备 profile；21 个嵌套项签名、严格深度验签、归档完整性、版本和嵌入身份核对通过，仅供登记设备直装

各平台子目录保存 `BUILD_INFO.json`、`SHA256SUMS.txt`、metadata 与构建日志。首轮完成构建和静态验包，随后按用户要求已原地安装 iPhone、成功启动并确认设备版本 `0.3.0+8`；Android 未安装，也未执行本轮完整真机回归。没有部署服务器、发布 TestFlight 或商店。

## 历史 0.3.0+7 界面文案标点

源码 `1fdc08fafeff2147fd77a71d38df69f893176bd9`，组件继续固定公开 `0.2.1`。452 条四语言界面提示及 15 条 iOS 权限说明移除最末句号；多句说明中间的断句、问号、省略号及用户／Agent 正文不变。未引入全局文本过滤或业务逻辑变更。已有 21 处精确文案断言同步更新；`flutter analyze`、278 项 App 测试、Swift 测试语法与五份 iOS 本地化配置校验通过，独立差异复核确认只改文案末尾。

本机 Release 产物目录为 `build/ui-copy-0.3.0+7/`，Android APK 与开发签名 iOS IPA 均从独立干净 checkout、正式入口、生产地址构建通过；准确文件名、SHA-256、签名及安装状态保存在各平台子目录的 `BUILD_INFO.json` 和 `SHA256SUMS.txt`。iOS 严格深度验签、AOT 身份及 15 条编译后权限文案校验通过，已向现有 iPhone 原地安装，安装命令返回成功；设备锁屏拒绝启动，尚未复核设备内版本和运行状态。Android 未安装实体设备。本次纯文案调整未重新执行完整原生交互套件，不复用旧结果宣称本轮设备交互通过。

## 历史 0.3.0+6 主标签切换修复

三个主标签改为即时切换并提供独立主题背景，详情页仍保留原有转场。源码 `44994fb693b2a730813084bd2d144bda551dfc43`，组件继续固定公开 `0.2.1`；本轮测试与安装记录见 [标签切换修复](TAB_NAVIGATION_FIX.md)。下方旧包不包含此修复。

## 历史 0.3.0+5 公开组件补丁接入

源码接入 pub.dev `0.2.1`，锁文件固定公开包归档，沿用生产地址与 Remote 身份。干净提交 `e6f0fc3706255be01191047d688fc9cc58abce45` 的新 APK、模拟器 App 与无签名设备 AOT ZIP 已保存到本机 `build/remote-0.3.0-glass-0.2.1/`；272 项 App 测试、71 项协议测试、四项 fallback 回归及 Android／iOS 18／iOS 26 正式入口冷启动通过。

**已完成接入、重新打包及本轮完整复验；首次嵌套关闭偶发失败尚未定位。** iOS 26 首轮组件套件为 5 通过、1 失败，实际页面为 1 通过；随后宿主路由和组件事件链两次隔离诊断均未复现，不算修复或正式通过。相同干净源码与公开 0.2.1 在无 override、无诊断插桩的单次完整复验中，组件 6/6、实际页面 1/1，共 7 通过、0 失败、0 跳过。该次通过不覆盖首轮失败，也不代表问题已修复或完全稳定。三份产物的准确身份、校验值、安装限制及证据见 [0.2.1 接入](GLASS_0_2_1_ADOPTION.md)。设备 ZIP 不是可直装 IPA；已知系统色盘首次呈现限制、私有 CI 账单阻塞及真机待验收分别保留。

## 历史 0.3.0+4 页面接入与回归

当时源码版本为 `0.3.0+4`，组件为 pub.dev `0.2.0`，应用显示名仍为 AgentKib，应用标识使用 `ai.agentkib.remote` / `ai.agentkib.remote.dev`。本轮菜单、确认弹窗、输入弹层及系统输入回归记录见 [0.2.0 组件接入](GLASS_0_2_ADOPTION.md)。构建和设备验收分别记录，不能用下方旧安装包替代本轮交付。

历史公开依赖基线位于本机 `build/remote-0.3.0-public-baseline/`，三份产物均由干净提交 `e16105adcbbafb00d22b7057eccd3e8c692c7ad1`、正式入口 `lib/main.dart`、生产地址构建，无本地组件覆盖：

- `AgentKib-0.3.0-e16105a-public-0.2.0-prod-release.apk`：Android Release，本机 Debug 证书供内测安装，API 35 冷启动通过。
- `AgentKib-0.3.0-e16105a-public-0.2.0-prod-ios-simulator.zip`：arm64 `Debug-prod`，Xcode 临时签名；iOS 18.6／26.5 冷启动通过。
- `AgentKib-0.3.0-e16105a-public-0.2.0-prod-ios-device-unsigned.zip`：arm64 `Release-prod` AOT 无签名 App；编译通过，不能直装 iPhone。

完整身份、校验值和安装说明保存在同目录 `BUILD_INFO.json`、`SHA256SUMS.txt`、`INSTALL.md`，摘要也记录在 [产物表](GLASS_0_2_ADOPTION.md#可用基线产物与校验值)。**此段保留 `0.2.0` 基线交付时的状态；公开 `0.2.1` 已于后续发布，接入结果见上方新记录。** 私有仓库最新 CI 因账单／额度限制未启动，不能把本地构建当作云端检查通过。后续仅文档提交不改变产物的实际源码身份。

以下 0.2.1 及更早章节是对应版本交付时的历史状态。后续原生账号服务部署与 Remote 身份变更见 [Remote 命名与迁移](REMOTE_IDENTITY.md)；本轮组件接入不改动服务器，也不创建生产账号。

## 历史 0.2.1 原生账号交付

当时版本为 `0.2.1+3`，账号登录、注册、密码恢复及双重验证已改为 Flutter 原生流程。当时组件锁定 pub.dev `0.1.1`，构建元数据记录包归档 SHA-256；切换依赖前生成的产物仍以各自 manifest 中的身份为准，需重新构建才会采用新身份。具体协议与验收见 [原生账号改造](NATIVE_AUTH.md)。

本机交付目录为 `build/delivery-native-auth/`：Android `AgentKib-0.2.1-prod-release.apk`、iPhone `AgentKib-0.2.1-prod-signed.ipa`，以及 `BUILD_INFO.json`、`SHA256SUMS.txt` 和 `INSTALL.md`。产物使用正式入口、`prod`、生产 API 默认地址；实际 App SHA 以交付 manifest 和二进制嵌入身份为准。

APK 为 Release AOT，使用本机 Android 调试证书供内测安装；IPA 为 Release AOT 开发签名，仅可安装到现有 profile 登记的设备。均不属于商店发布。签名配置与安装包不提交 Git。

后端适配只保留本地，**没有部署生产**；生产原生登录需先部署四个新接口，已不需要账号网页移动授权入口。未升级的服务会显示“账号服务需要更新”。实体设备的系统自动填充、安全存储、中文输入与进程回收未验收；构建、验签和模拟器检查不等于真机通过。

## 历史 0.2.0 内测交付

构建源码为已推送的 `eed52f3e327b71bd33dc508671285340f853b546`，组件仍固定 `d5acda752f4ce291a8353e8a901c8e586004d035`，没有接入另一任务的新 fallback。后续 docs-only 提交不应替换产物实际构建 SHA。运行方式、可复现命令和详细验收见 [Mobile 内测记录](MOBILE_BETA.md)。

本机 `build/delivery-beta/` 保存本轮产物；目录和本机签名配置均不提交 Git：

| 文件 | 用途 |
| --- | --- |
| `AgentKib-0.2.0-dev-debug.apk` | Android 开发身份的调试包，正式入口 `lib/main.dart` |
| `AgentKib-0.2.0-dev-ios-simulator.zip` | iOS arm64 模拟器 App，正式入口 `lib/main.dart`，不能安装到实体 iPhone |
| `AgentKib-0.2.0-dev-signed.ipa` | iPhone 开发签名 Release-dev AOT 主安装包，已验签并解包复验，尚未安装到实体 iPhone |
| `BUILD_INFO.json` | 动态构建身份、产物路径和校验记录，以最终汇总为准 |
| `INSTALL.md` | 本轮安装说明和环境限制 |
| `SIMULATOR_METRICS.json` | 模拟器测量数据，不代表真机性能 |

已确认 App 213 项、协议 71 项、HTTPS smoke 4 项、TLS 单元 8 项通过，真实账号与主机集成各 1 项通过；iOS 27、iOS 18、Android 专用模拟器的 `app_flow` 通过，iOS 27／18 的真实 TLS 客户端测试通过。账号针对性 25 项回归确认取消登录误报已修复，修复后的人工取消操作未复测。

手工仅确认 iOS 27 正式 App 启动，以及真实系统认证浏览器加载本地 HTTPS 账号页面；完整认证回调没有完成验收。因另一任务同时操作同一 App 的 UI 状态，本轮停止进一步 UI 操作以避免干扰。真实 OS 后台／恢复、进程回收、相机、中文 IME、文件选择、分享、LAN 权限与安全存储仍待设备验证。实体 iPhone 离线，开发 IPA 的静态验签不等同于真机安装或日常可用。

主 IPA 已确认使用 Release-dev、arm64 AOT、正式 `main` 入口，实际二进制嵌入本轮 App／组件 SHA，签名与 embedded profile 匹配并通过深度严格验签。开发证书于 `2027-05-15T14:53:04Z` 到期，profile 于 `2027-06-16T04:00:38Z` 到期，签名材料需在较早的证书到期日前更新。旧 Debug IPA 已明确改名为 `AgentKib-0.2.0-dev-debug-signed.ipa`，仅供需要 Flutter tooling／Xcode 的调试，不作为主安装包。

[CI 38034721477](https://github.com/starroyhq/agentkib-flutter/actions/runs/38034721477) 已全部成功，包括 quality、iOS、Android dev／prod；产物身份与校验值由交付 manifest 确认。生产移动登录仍需另行部署后端／账号网页适配，本轮没有部署、TestFlight 或商店发布。

## 原 0.1.0 构建产物

以下为原 `0.1.0` 交付记录。`0.2.0` 的构建、验收和限制单独记录在 [Mobile 内测记录](MOBILE_BETA.md)，旧产物不得替代本轮验证。

本机 `build/delivery/` 保存下列文件，均由正式应用入口 `lib/main.dart` 构建，不包含预览或集成测试入口。产物目录不提交到 Git。

| 文件 | 用途 |
| --- | --- |
| `AgentKib-dev-debug.apk` | Android 开发身份，应用标识 `com.agentkib.mobile.dev` |
| `AgentKib-prod-debug.apk` | Android 正式身份的调试测试包，应用标识 `com.agentkib.mobile`；不是商店签名包 |
| `AgentKib-dev-ios-simulator.zip` | iOS arm64 模拟器 `Runner.app`，不能安装到实体 iPhone |
| `SHA256SUMS.txt` | 三个本机构建文件的校验值 |

以上仅为历史产物，不用于本轮内测；当前复现命令见 [Mobile 内测记录](MOBILE_BETA.md)，使用显式测试地址与构建 metadata。

Android 输出位于 `build/app/outputs/flutter-apk/`，iOS 模拟器输出位于 `build/ios/iphonesimulator/Runner.app`。GitHub Actions 的独立构建产物保留14天；远程执行结果以对应提交的 Actions 记录为准。

## 启用条件

- 每台电脑必须开启现有 AgentKib Web 访问并单独配对。账号登录不授予远程控制权。
- 原生账号与新 Remote clientId 的后端部署记录见 [Remote 身份验收](REMOTE_IDENTITY.md#2026-10-10-验证)。新版原生流程无需账号网页；本轮组件升级没有修改或重新部署后端，也没有创建生产测试账号。
- 实体设备安装、系统自动填充／中文输入法、相机/文件选择/分享、LAN权限和安全存储需要继续执行真机验收；不能把模拟器结果当作生产可用结论。
- 本轮没有新增后台推送服务或发布到商店。组件由独立仓库发布；App 只使用锁文件中已发布的版本，安装包的构建模式与签名类型以本轮交付记录为准。
