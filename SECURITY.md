# Security Policy / 安全策略

If you discover a security vulnerability in AgentKib Remote, please do not open
a public GitHub issue or publish details before a fix is ready.

如果你发现 AgentKib Remote 的安全漏洞，请勿直接提交公开 GitHub Issue，也不要在修复发布前公开细节。

## Reporting a Vulnerability / 报告漏洞

Report vulnerabilities privately through GitHub Private Vulnerability Reporting:

请通过 GitHub 私密安全漏洞报告渠道提交：

https://github.com/starroyhq/agentkib-remote/security/advisories/new

Include enough information for maintainers to reproduce the issue:

请尽量提供足以复现的信息：

- affected app version, OS/platform (iOS or Android), and paired AgentKib Desktop version
- 受影响的 App 版本、系统平台（iOS 或 Android）以及配对的 AgentKib 桌面端版本
- minimal reproduction steps
- 最小复现步骤
- expected security boundary and actual behavior
- 预期的安全边界与实际行为
- impact assessment, if known
- 影响评估（如已知）

Do not include API keys, tokens, cookies, private keys, signing certificates,
complete transcripts, private repository contents, or real user data. Use
disposable synthetic data and placeholder credentials whenever possible.

请勿提交 API Key、Token、Cookie、私钥、签名证书、完整会话记录、私有仓库内容或真实用户数据。
请尽量使用合成数据和占位凭据复现问题。

Security issues include, but are not limited to, credential or keychain leakage,
account-token forwarding to untrusted hosts, TLS or certificate validation
bypasses, preview sandbox escapes, unauthorized control execution, and silent
mutation replays. Ordinary bugs and feature requests should use
[GitHub Issues](https://github.com/starroyhq/agentkib-remote/issues).

安全问题包括但不限于：凭据或钥匙串泄露、账号令牌误发到不可信主机、TLS/证书校验绕过、
预览沙箱逃逸、未授权控制执行和静默重放控制操作。普通缺陷和功能建议请使用
[GitHub Issues](https://github.com/starroyhq/agentkib-remote/issues)。

Maintainers will coordinate investigation, remediation, release timing, and
public disclosure through the private advisory. No fixed response-time SLA is
currently offered.

维护者将通过私密安全公告协调调查、修复、发布时间和公开披露。目前不承诺固定的响应时限。
