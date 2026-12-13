# Contributing to AgentKib Remote / 参与 AgentKib Remote

[English](#english) · [简体中文](#简体中文)

<a id="english"></a>

## English

Thank you for helping improve AgentKib Remote. Read [README.md](README.md), [ios/README.md](ios/README.md), [android/README.md](android/README.md), and the [documentation index](docs/README.md) before making changes.

### Contribution workflow

1. Create a focused branch from the latest `main`.
2. Solve one concrete problem with the smallest necessary change. Keep UI implementation in `lib/` and platform-independent protocol code in `packages/agentkib_client/`.
3. Follow the pinned toolchain (Flutter **3.41.9** / Dart **3.11.5**) and do not commit `pubspec_overrides.yaml` or local signing files (`ios/Flutter/Signing.local.xcconfig`).
4. Use Conventional Commits style, such as `fix(scope): ...`, `feat(scope): ...`, or `docs(scope): ...`.
5. Run validation before opening a pull request:
   ```sh
   flutter pub get --enforce-lockfile
   (cd packages/agentkib_client && dart pub get --enforce-lockfile)
   flutter analyze
   flutter test
   (cd packages/agentkib_client && dart analyze && dart test)
   ```

### Protocol and safety invariants

- Unknown control outcomes must never trigger automatic replay; reconcile via host receipts first.
- Account credentials and per-computer pairing credentials must remain strictly isolated.
- Capability and permission gates always come from the paired host; validate protocol changes against synthetic fixtures.

### Privacy and security

- Never include API keys, tokens, cookies, signing keys, complete transcripts, real local paths, or personal data in issues, pull requests, fixtures, logs, or screenshots.
- Sanitize UI screenshots and diagnostic output before attaching them.
- Do not open a public issue for a vulnerability. Follow the [security policy](SECURITY.md) and use GitHub Private Vulnerability Reporting.

---

<a id="简体中文"></a>

## 简体中文

感谢你帮助改进 AgentKib Remote。改动前请先阅读 [README.zh-CN.md](README.zh-CN.md)、[ios/README.md](ios/README.md)、[android/README.md](android/README.md) 及[文档目录](docs/README.md)。

### 贡献流程

1. 从最新 `main` 创建聚焦的分支。
2. 围绕一个具体问题做最小必要改动：应用代码放在 `lib/`，平台无关协议与客户端逻辑放在 `packages/agentkib_client/`。
3. 使用锁定的工具链（Flutter **3.41.9** / Dart **3.11.5**），不要提交 `pubspec_overrides.yaml` 或本机签名文件（`ios/Flutter/Signing.local.xcconfig`）。
4. 使用 Conventional Commits 风格，例如 `fix(scope): ...`、`feat(scope): ...` 或 `docs(scope): ...`。
5. 提交 PR 前运行本地校验：
   ```sh
   flutter pub get --enforce-lockfile
   (cd packages/agentkib_client && dart pub get --enforce-lockfile)
   flutter analyze
   flutter test
   (cd packages/agentkib_client && dart analyze && dart test)
   ```

### 协议与安全不变式

- 控制结果不明时绝不自动重放，必须先通过主机回执核对。
- 账号凭据与各电脑配对凭据必须严格隔离，账号令牌不得发往电脑或预览源。
- 所有能力与权限门禁均以配对主机下发为准；协议改动需用合成 fixture 覆盖。

### 隐私与安全

- 不要在 Issue、PR、测试数据、日志或截图中包含 API Key、Token、Cookie、签名密钥、完整会话、真实本机路径或个人数据。
- 附带 UI 截图或诊断输出前请确保已使用合成数据或完成脱敏。
- 安全漏洞不要创建公开 Issue；请遵循[安全策略](SECURITY.md)，使用 GitHub Private Vulnerability Reporting。
