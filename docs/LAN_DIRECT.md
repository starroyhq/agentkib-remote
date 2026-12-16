# 局域网自动直连与换网恢复

本轮只修改 Remote App 和 `agentkib` 桌面端，不涉及云端或玻璃组件。桌面开启远程访问后提供局域网 HTTPS 候选；Remote 验证成功后优先直连，失效时恢复公网中继。原主机 origin、配对 Cookie、CSRF、设备权限和请求回执作用域不变，不进入旧 HTTP LAN 配对模式。

## 启用与兼容

- 桌面和 Remote 都需要包含本轮改动。仅升级 App 时，旧桌面未返回 `directConnection`，App 继续公网连接。
- IPv4 候选只来自已批准的 `/api/web/v1/access`，可作为无授权能力的提示随配对凭据保存在安全存储。App 冷启动须重新验证原 HTTPS 身份及新 access，不能恢复旧权限；不扫描网段、不使用 mDNS。账号令牌不会交给主机或预览服务。官方中继的云登录与额度边界见 [官方中继用量与登录](RELAY_USAGE.md)。
- 桌面每 5 秒更新实际私有 IPv4 listener，保留原域名 Host/SNI 和 TLS 证书。每个地址的 control、preview 使用独立随机端口；防火墙拒绝或地址绑定失败时保留公网。
- LAN 仍受原云端授权租约限制。电脑无法续租、被撤销、休眠或关闭远程访问后，直连也关闭；不能作为长期离线授权。
- iOS 保留系统局域网权限提示；拒绝后保持公网。Android 当前 target SDK 36 只新增网络状态监听权限，不添加 SDK 37 的 `ACCESS_LOCAL_NETWORK`，依据 [Android 官方说明](https://developer.android.com/privacy-and-security/local-network-permission)。

## 线路与请求

`AgentKibClient(enableDirectConnections: true)` 内部维护两类连接池。候选使用 TCP 私有地址、TLS 原域名验证，不设置忽略证书错误的回调。系统网络事件由 iOS NWPathMonitor／Android ConnectivityManager 经 EventChannel 通知。前台周期刷新为 30 秒，直连候选最多并行探测 2 个，默认探测超时 5 秒，失败候选冷却 30 秒。

主动切线先验证新线路，旧有限请求继续完成，SSE 单独取消后从最后已应用 cursor 恢复。会话收到有效 ready 前不能发送控制或新上传。已派发的控制始终按原 requestId 核对；未知结果及 not-found 不会触发自动重发。线路变化不调用切换电脑，也不清除草稿、已完成附件、阅读位置或未决请求。

从后台返回时，`HostRepository.resume()` 先启用线路探测，再等待首先验证成功的授权线路并刷新目录。已验证的 LAN 不等待旧公网请求超时，迟到公网结果不能覆盖新线路授权。限流期间回到前台会等退避到期后再探测。首次读取失败后，即使线路没变，新目录读回也会带动当前可见会话重建 SSE。离页或再次进入后台会取消恢复意图。

恢复意图从请求恢复时登记，此时页面可能还显示原线路。当前探测被主机限流或被本地探测额度挡住时，保留应重试的读取。恢复期间当前线路的普通 GET 收到 429，也让已有的公网恢复在预算到期后继续。负责线路核验的一个定时循环同时核对主机退避、本地额度和在途请求。换线流准备被限流时，公网恢复还等流额度放行。公网只等自己的请求退出，直连只等自己的候选扫描退出。直连沿用候选冷却。旧探测的迟到 429 仍记入共享额度，其清理不会登记新重试。退后台、身份变化、关闭和线路换代会作废对应的待办。普通探测失败仍按原周期刷新。

系统换网的通知经过 250 ms 防抖后核验当时的线路。同一线路代次、同一身份的待办与在途核验可以合用。首次核验和至少 500 ms 后的二次核验都可以等预算，周期刷新也会合用已有的核验。连续两次实际核验失败才回退公网。旧探测完成后不会覆盖新线路或重设新线路的刷新时间。

仅短暂失焦（例如展开通知栏）且没有进入后台时，App 仍核对授权和未决回执。授权不变、订阅正常的目录和会话沿用现有快照。核验暂时失败后，新的有效目录或成功的授权复核会清除本次核验错误，并继续按原请求号查回执。若授权已变，则重新读取会话。核验期间点击历史重试会共用在途授权请求，成功时等目录和历史重读完成。若这次核验失败，会保留重读请求，恢复后补读一次历史。离页、切换电脑或再次进入后台都会取消这次补读。重读历史本身失败后，接收新的当前页会清除该次历史错误，保留后续其他操作的错误。

旧线路 GET 响应因切线而过期时，客户端在当前线路最多补发两次，全部尝试共用原请求超时，避免首次目录加载中断后未能建立目录订阅。只补发纯换线引起的 GET；主机身份、设备权限或授权读取顺序变化，以及后台、关闭、取消后都不补发。POST 不自动重放。

电脑页和会话列表显示「局域网直连」「公网中继」「正在恢复连接」。诊断只记录线路状态和匿名错误类别，不记录候选 IP、URL、Cookie 或正文。`routeFailure` 事件仅含匿名电脑编号及线路、阶段（候选探测／网络验证／传输／恢复）、错误类别（TLS／超时／网络／授权／无效响应／身份不符／未知）。取消和已过期探测不记为线路故障。

## 预览隔离

图片、音视频和下载使用独立匿名 preview transport，只共享物理选路。音视频继续下载到本地再播放。

HTML／SVG 由每张预览独立的 `127.0.0.1` 随机端口内容桥呈现。随机能力路径只映射当前票据和 manifest；SVG 仅映射入口。桥保留 Range、限制 GET／HEAD／OPTIONS、拒绝跨票据／路径穿越／重定向，并过滤 Cookie、Location、Refresh、认证挑战等响应头。HTML 保持 `sandbox="allow-scripts"`，不启用 same-origin、文件访问或 JS 原生桥。切线路不改变页面 URL；后台、离页、授权失效或票据过期会关闭桥。

新桌面 ticket 接收可选 `expectedRevision`，返回实际入口快照的 `sourceRevision`。原 `revision` 仍是 HTML 整包 hash。续期只有入口、整包版本和 manifest 都一致才替换票据；旧主机缺少 HTML `sourceRevision` 时明确提示更新主机。

桥按已匹配 manifest 的实际 MIME 校验 CSP：HTML 文档必须保留 sandbox，包括整包内非入口 HTML；JS、CSS、图片、字体和 JSON 保留桌面的非 HTML 策略，不额外要求 sandbox。测试 fixture 与真实桌面契约保持相同区分。

## 可复现检查

```sh
flutter analyze
flutter test
AGENTKIB_SOURCE=/absolute/path/to/agentkib flutter test test/artifact_preview_real_service_test.dart
cd packages/agentkib_client
dart test
AGENTKIB_SOURCE=/absolute/path/to/agentkib dart test integration/real_service_test.dart
```

真实服务测试使用隔离 `WebAccessService`、合成工作区、临时证书和匿名预览，绝不启动付费模型。直连模式必须有本机已分配的私有 IPv4；通过私有 stdin 控制线路可达性和响应丢失，统计派发次数。它验证真实 TLS／HTTP／SSE，但不代表蜂窝网络实测。桌面 RelayManager 的证书、租约和 listener 生命周期由桌面 Vitest 单独覆盖。

实际 WebView 回归：

```sh
flutter test --no-pub integration_test/artifact_preview_bridge_test.dart \
  --flavor dev --dart-define-from-file=tool/beta/compile-only-defines.json \
  -d <dedicated-device-id> --reporter expanded
```

此测试运行生产预览页面、真实 WebView 与本机内容桥，匿名上游为合成 fixture；覆盖相对 JS／CSS／图片／字体／fetch、Range／CORS、CSP、sandbox、SVG、Flutter 生命周期恢复和撤权。它不能单独证明外部 LAN TLS 链路或真实系统切后台，需结合协议及真机网络验收。

Android 会将嵌套 iframe 的 CSP 拒绝上报为子框架错误，URL 可能与正常入口相同。页面仅忽略原生 `-1 / unknown / ERR_BLOCKED_BY_CSP` 且明确为子框架的组合，不能用 URL 相同判断整页失败；主页面、网络及 HTTP 失败仍正常显示。实际 WebView 测试同时确认隔离生效、迟到错误回调后页面仍存在。

## 本轮验收记录

2026-10-15，以下验收在提交前的工作区完成；Release 编译检查产物不标记为干净提交的正式发布包。代码和测试使用 Flutter 3.41.9 / Dart 3.11.5，组件版本保持 0.4.0。

| 检查 | 结果 |
| --- | --- |
| 桌面 8 组相关 Vitest | 282/282 通过 |
| 桌面 Node TypeScript | 通过 |
| App `flutter analyze` | 通过，无问题 |
| App `flutter test --no-pub` | 398/398 通过 |
| Dart 协议测试 | 88/88 通过 |
| 真实隔离桌面服务 | 2/2 通过；实际 TLS/HTTP/SSE 与匿名预览，控制派发一次 |
| iOS 26.5 专用模拟器 | 网络订阅与实际 WebView 2/2 通过 |
| iOS 18.6 专用模拟器 | 网络订阅与实际 WebView 2/2 通过 |
| Android API 35 专用模拟器 | 网络订阅与实际 WebView 2/2 通过 |
| Howard’s Air（iPhone Air，iOS 27.0.1） | Profile-dev 真机 2/2 通过；合成预览与网络监听，不连接生产账号 |
| Android Release-prod | 编译通过，未配置分发签名 |
| iOS Release-prod | arm64 编译通过，`ai.agentkib.remote`；未签名 |

真机通过无线连接使用 `flutter drive --profile --publish-port --driver integration_test/glass_app_flow_driver.dart --target integration_test/artifact_preview_bridge_test.dart --flavor dev --dart-define-from-file=tool/beta/compile-only-defines.json -d <device-id>`。签名团队仅在忽略目录的本机 xcconfig 中提供，没有写入工程；测试不修改正式 App 的账号或配对数据。`flutter test` 本身不支持此无线设备启动方式，故使用现有 integration driver。测试后工具报告停止 App 失败，但再次查询测试 App 进程已不存在，测试退出码为 0。

本机产物位于忽略目录 `build/lan-direct/`，包含未签名 APK、未签名 iOS App ZIP、`SHA256SUMS.txt`、`BUILD_INFO.json` 和源文件校验清单。App 仍为 `0.3.0+10`，构建明确标记未提交状态，不冒充干净提交的正式发布。正式 App 入口是 `lib/main.dart`，没有将集成测试入口用于 Release。

Release 使用正常的 `flutter build apk --release --flavor prod` 和 `flutter build ios --release --no-codesign --flavor prod`，传入本轮 `prod-defines.json`。不要在刚跑完集成测试后添加 `--no-pub`：Flutter 3.41 会跳过插件注册文件重建，可能残留 Android 的 `integration_test` 注册而编译失败。恢复正常构建可修复生成文件；本轮依赖与锁文件没有变化，没有修改全局工具链或手改插件注册代码。

真实 Wi-Fi／蜂窝切换、设备 LAN 权限拒绝与恢复、DHCP 变化、真实系统后台恢复及持续内存／帧率验收仍需单独记录，不以协议注入故障或 Flutter 生命周期模拟替代。当前没有连接可用于本轮验证的 Android 真机。

### 提交后审查修复回归

2026-10-15，修复首次目录读取与 LAN 探测竞态、补齐路线失败诊断，并统一控制就绪判断。`flutter analyze --no-pub`、协议 `dart analyze` 均通过；App 测试 401/401、协议测试 115/115、真实隔离服务测试 2/2 通过，独立代码审查未发现新增缺陷。

新增回归覆盖目录补读及 SSE 后续刷新、连续换线补发上限、共用原超时、授权读取被取代、取消／后台／撤权／身份变化不补发、控制只派发一次，以及诊断脱敏和旧连接事件隔离。以上是代码与自动测试结果，未重新打包或替代真机换网验收。

### 第二轮审查闭环

2026-10-15，以功能前 `9826f73` 为固定基线，审查至 `76edf57` 并叠加本轮未提交修复。修复匿名预览在关闭直连时未应用安全限制、前台恢复等待坏公网及可见会话未自动续连、HTML 子资源错误要求 sandbox、页面重复判断 HTML/SVG 四项问题。复审又发现验证被拒绝的 LAN 候选未进入冷却，已补齐与异常失败相同的 30 秒冷却。

新增测试先复现 JS 返回 502、四种候选拒绝绕过冷却，再验证修复。覆盖匿名预览真实 TLS 重定向及凭据隔离、六项前台恢复/撤销/迟到响应、HTML 与非 HTML MIME 策略、30 秒冷却边界及网络事件提前重试。真实桌面服务到生产内容桥的新增测试验证 HTML/JS/CSS、Range、manifest 拒绝及同一预览 URL 跨 LAN/公网继续读取。

| 最终检查 | 结果 |
| --- | --- |
| App `flutter analyze --no-pub`、协议 `dart analyze` | 通过 |
| App `flutter test --no-pub` | 414 项通过；真实服务桥测试默认跳过，另行显式运行 |
| 协议 `dart test` | 129/129 通过 |
| 真实隔离桌面服务协议测试 | 2/2 通过 |
| 真实隔离桌面服务内容桥测试 | 1/1 通过 |
| iOS 26.5、iOS 18.6、Android API 35 专用模拟器 | 各 2/2 通过，使用修正后的真实 MIME/CSP fixture |
| 独立 Standards / Spec 最终复审 | 各 0 finding |

本轮只修改 Remote，桌面仅作为真实契约及隔离测试服务使用；未改云端和组件，未自动提交、推送、部署或安装正式 App。此次模拟器 WebView 验证不替代下面的真实 Wi-Fi/蜂窝、权限和长时性能验收。

## 真机换网待验收步骤

1. 安装包含本轮代码的桌面和 Remote，在隔离合成工作区内开启远程访问，完成原 HTTPS 配对。相同 Wi-Fi 下确认显示「局域网直连」，再打开会话和 HTML／SVG 预览。
2. 保留草稿、已完成附件和上翻位置，关闭手机 Wi-Fi 切到蜂窝。确认短暂恢复后显示「公网中继」，正文、附件和位置保留；恢复 Wi-Fi 后重新直连。
3. 对合成主机派发一次控制并在响应期间换网，确认未知结果先核对回执且主机派发次数仍为一次。上传中断只提示失败，不自动重传。
4. 从系统设置拒绝／恢复局域网权限；更新电脑 DHCP 地址；短时关闭所有网络；切后台再回前台。分别记录线路、授权状态和页面恢复，确认被撤销后无法继续访问。
5. 使用 Release 构建反复进出预览、切线及加载长会话，采集稳定后的内存、帧率、监听端口和连接数。当前没有完成此真机长时性能采样。
