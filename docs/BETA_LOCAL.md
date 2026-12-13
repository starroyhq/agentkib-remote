# 隔离本地内测环境

该工具运行隔离的本地账号后端、四语言账号网页、桌面 `WebAccessService` / `ConversationHub` 和合成 Agent runtime。它不连接生产数据库、生产 relay 或模型服务，不读取真实工作区，不改写后端源码。账号 API、账号网页、电脑入口各自使用独立 HTTPS 端口。

> 注意：本指南面向同时持有私有账号后端仓库（`agentkib-backend`）与开源桌面仓库（[`agentkib`](https://github.com/starroyhq/agentkib)）的维护者联调。开源贡献者无需私有后端即可直接运行 `flutter analyze`、`flutter test`、`packages/agentkib_client` 单测，以及配合开源桌面端做局域网/独立配对开发。

需要本机已有 Node、OpenSSL，以及相邻 `agentkib-backend`、`agentkib` 源码和后者现有 Node 依赖。Flutter / Dart 版本沿用 App，不安装或升级全局工具链。

## 启动和停止

仅本机访问（默认地址与端口）：

```sh
node tool/beta/start.mjs --backend ../agentkib-backend --agentkib ../agentkib
```

手机与电脑位于同一可信局域网时，显式指定电脑实际 LAN IPv4；下面的文档地址需要替换：

```sh
node tool/beta/start.mjs --backend ../agentkib-backend --agentkib ../agentkib \
  --bind 0.0.0.0 --host 192.0.2.10 \
  --account-port 8443 --api-port 8444 --host-port 8445
```

默认仅监听 `127.0.0.1`；非回环监听必须明确给出 `--host`。也可使用能在手机上正常解析的 DNS 名称。防火墙只需允许当前局域网访问这三个端口，不做公网转发。自动化可将端口设为 `0` 使用随机端口。

启动成功只输出 `ready`、地址和运行目录，不输出密码、配对码、Cookie、令牌或私钥。运行目录为 `.dart_tool/beta/run-*`，由 Git 忽略，目录仅当前用户可访问；内容包括：

| 文件 | 用途 |
| --- | --- |
| `credentials.json` | 本轮合成账号密码、电脑地址、八位配对码，仅通过本机编辑器查看 |
| `build-defines.json` | 显式 dev 身份、API/网页地址及本轮公开测试 CA，供 Flutter 编译使用 |
| `test-ca.pem` | 可安装到测试设备的公开 CA 证书，不含私钥 |
| `environment.json` | 自动化读取的服务地址与文件位置 |

用本机编辑器打开 `credentials.json`，不要将它粘贴到聊天、终端日志或 Git。不要分享 `*-key.pem`。`Ctrl+C` 或关闭启动进程标准输入会停止所有服务并删除该运行目录及主机临时数据。强制杀进程或断电无法保证清理；确认没有对应服务进程后手动删除遗留运行目录。测试账号、令牌、配对授权仅本轮有效，重启不会恢复。

配对码有效期为五分钟。编译完成后若已过期，在**正在运行本工具的终端**输入 `pair` 并回车。看到 `{"event":"pair-refreshed"}` 后，用编辑器重新打开 `credentials.json` 读取新码。工具将原子更新该文件并保持 `0600` 权限；终端不会输出配对码，旧码立即失效。CA、服务地址、账号和 `build-defines.json` 保持不变，无需重新安装证书或重新编译 App。此命令只刷新测试主机的配对入口，不撤销已经配对的设备。未知命令会被拒绝；无需退出或重启服务。

## 设备信任与开发构建

每次运行生成独立 CA 与服务器证书，有效期两天；证书 SAN 只覆盖显式 `--host`，不会绕过域名或证书链校验。

1. 保持服务运行，仅将 `test-ca.pem` 安装到专用测试设备或模拟器。
2. iOS 安装描述文件后，在“关于本机 → 证书信任设置”中显式启用该测试 CA 的完全信任；Android 在安全设置安装为 CA 证书。不同 OS 的具体菜单可能不同。
3. 在设备系统浏览器访问输出的账号页地址，确认没有证书警告。不要点选忽略证书错误继续。
4. 从 App 仓库构建，路径替换为启动输出的实际运行目录：

```sh
flutter run --flavor dev \
  --dart-define-from-file=.dart_tool/beta/run-REPLACE/build-defines.json
```

`createDevelopmentHttpClient` 仅在 `development: true` 且显式提供 `AGENTKIB_TEST_CA_PEM_BASE64` 时增加该信任根；正式身份携带测试 CA 会直接拒绝启动该客户端。它不使用 `badCertificateCallback`，正常系统信任及 hostname 验证仍然生效。账号和每台电脑仍使用各自独立客户端及凭据。原生账号流程使用此 Dart 客户端工厂；账号网页仅用于旧网页／PKCE 兼容验证。

不要将测试 CA 放进正式 Android manifest、系统全局 Dart HttpOverrides 或生产网络配置。证书或 hostname 校验失败应保留失败证据，不能关闭校验。结束后从专用测试设备移除临时 CA 和开发 App；不要更改用户其他项目的模拟器。

## 手动验收路径

在 App 选择账号登录，应打开 Flutter 原生页面，不打开浏览器。输入本轮合成账号，同页选择验证码或恢复码（未开启时留空）。覆盖登录、恢复密码、取消与迟到响应、前后台返回、进程回收后重新登录，以及简中、繁中、英文、日文。原生注册与恢复码确认通过下方真实账号集成创建新的隔离账号验证，不传注册策略配置或邀请码，新账号使用默认三台配额。

在电脑页使用 `credentials.json` 中的 `hostOrigin` 和八位配对码连接。该电脑只包含合成工作区与会话，支持读取、SSE 和受控的合成发送回复。它没有登记到账号的公网电脑列表，账号列表为空是预期结果；不要用生产设备补齐此测试。当前合成 runtime 未声明的附件、搜索、模型设置等入口应保持不可用。

真机另外验收键盘、中文组合输入、LAN 权限、扫码、文件选择、分享、安全存储、Wi-Fi 切换和锁屏恢复。开发环境证书配置与 API smoke 不能替代这些验收。

## 自动验证

```sh
node --test tool/beta/smoke.test.mjs
flutter test tool/beta/development_transport_test.dart
AGENTKIB_BACKEND_SOURCE=../agentkib-backend \
  flutter test tool/integration_account/account_service_test.dart
```

Node smoke 会启动随机 HTTPS 端口，验证真实四语言静态资源与安全响应头、严格 CA/hostname 校验、Cookie/CORS、原生密码登录与旧 PKCE 兑换／授权码重放拒绝、refresh 轮换、重新认证、退出、真实主机配对、`pair` 刷新且 CA 不变，以及停机删除。Flutter 测试验证 Dart dev 客户端的信任根选择与正式身份拒绝测试 CA。Dart 账号集成直接验证 AccountRepository 与真实后端的原生注册、登录、刷新、安全设置、恢复码重置和退出，不再模拟浏览器。

这些结果不代表真机原生账号交互、iPhone 签名安装、生产 relay、生产部署或完整高级能力已经验证。后端适配仍只保留本地，部署需另行处理。
