# 方案 4：面容 ID 确认

> 状态：方案，未实施。画面 9.1 ③、9.2，以及 11.2 的审批验证。需要：D（`local_auth`）；可选再加 P + N（电脑核验）。实施前需单独授权。

## 目标

高风险请求只能在 App 内、经设备主人验证后以「仅本次」允许。验证方式是面容 ID，没有时可以用设备密码代替。11.2 里选「全部」时，所有允许都要先验证。

## 现状

- 远程操作没有任何二次验证。主机现有的手段只有配对码、`extendedApproval`，以及扩大范围时的勾选确认；账号 TOTP 只用于账号登录。
- 设备凭据存在钥匙串里，可访问性为 `first_unlock_this_device`（`lib/core/secret_store.dart:12`）。Info.plist 没有 `NSFaceIDUsageDescription`。

## 两个层级

### A. App 内验证（DEV_PLAN 的基线）

- 新增依赖 `local_auth`（flutter.dev 官方插件，BSD-3 许可）。Info.plist 增加 `NSFaceIDUsageDescription`，提供四种语言。
- 用户点「验证并允许」或「使用面容 ID 允许」时调用系统验证，允许用设备密码代替；验证成功才发送决定。失败或取消时不发送，弹层保持打开。
- 按钮文字随设备能力变化：面容 ID、触控 ID 或设备密码。设备没有设置密码时，高风险按钮置灰，并说明「请在电脑上处理」。
- 局限：验证只发生在 App 里，电脑无法确认。App 的缺陷、被改过的客户端、被复制走的设备凭据，都可以绕过这一步；9.5 里的「面容 ID 验证」也只能是设备自报。

### B. 电脑核验（推荐在开放锁屏操作之前完成）

**密钥**：设备在 Secure Enclave 里生成一把 P-256 签名密钥，访问控制为 `biometryCurrentSet` 加 `privateKeyUsage`；如果允许用密码代替，则用 `userPresence` 代替 `biometryCurrentSet`。实现放在 Runner 的 Swift 代码里（CryptoKit、LocalAuthentication），通过 MethodChannel 调用，不需要额外的 Dart 依赖。

**登记公钥**：`POST /api/web/v1/device/verification-key`，正文 `{keyId, publicKey, algorithm:"ES256"}`。
- 新配对的设备在配对时一并登记。
- 已配对的设备第一次登记或更换密钥时，要在电脑上确认一次，交互与批准配对相同。这样被盗的凭据无法换掉密钥。

**批准请求附带断言**：高风险的批准请求带上签名：

```json
"verification": {
  "keyId": "vk-1",
  "signedAt": "2026-10-15T06:32:00Z",
  "nonce": "b64…",
  "signature": "b64…"
}
```

签名内容是 `{v:1, deviceId, sessionId, approvalId, turnId, digest, decision:"once", signedAt, nonce}` 的规范化 JSON。电脑依次核对：签名有效、在 60 秒内、nonce 没用过、`digest` 与当前审批一致。不通过时返回 `verification_required` 或 `verification_failed`，两者都是 `not-dispatched`。

**电脑侧规则**：
- 设备登记了密钥后，它的高风险批准必须带断言。
- 电脑设置里增加一项「远程批准高风险请求必须经设备验证」。打开后，没有密钥的设备（包括浏览器）不能批准高风险请求。默认值见「需要决定」3。

**状态与能力声明**：
- `/access.device.verification` 告诉 App 当前状态，取值 `none`、`pending` 或 `active`。
- 电脑在 `/info.capabilities.deviceVerification: 1` 里声明支持。
- 9.5 记录里的 `verification.verified: true` 由电脑核实。

### 后端

无。

### App

- 9.2 底部按钮：A 层调用 `local_auth`；B 层直接触发签名，系统会自动弹出面容 ID，不再单独调用 `local_auth`。
- 11.2「需要面容 ID 的审批：仅高风险｜全部」：选「全部」时，低、中风险的允许也先验证，用 A 层在本机完成即可。
- 控制路径：签名在进入 `_control` 之前完成。结果未知时不重新签名、不重发，按现有的待核对流程处理。

## 与现有约束的关系

| 约束 | 做法 |
| --- | --- |
| 能力门控来自电脑 | 哪些请求需要验证由电脑给出的风险等级决定；B 层由电脑声明并执行 |
| 结果未知不自动重放 | 断言绑定请求 ID、nonce 和时间，电脑拒绝重复使用；App 不会自动重新签名 |
| 账号与电脑身份分离 | 每台电脑各登记一把设备密钥，不复用账号凭据，也不在电脑之间共用 |
| 高风险必须在 App 内验证 | A 层在 App 内保证；B 层由电脑保证，锁屏、后台等其他路径都无法绕过 |

## 失败与降级

- 用户取消或验证失败：不发送，留在弹层。连续失败时系统会锁定生物识别，转为输入密码。
- 生物识别信息有变化（`biometryCurrentSet` 会让密钥失效）：提示重新登记，需要电脑确认。
- 电脑不支持 B 层：只用 A 层，记录里标为「设备自报」。
- 断言过期（用户在系统弹窗上停留超过 60 秒）：电脑返回 `verification_failed`，请求未发送。App 提示重试，用户再点一次才重新签名。

## 合成 fixture 与验证

- 主机：签名校验的各种情况（正确、签名错误、过期、nonce 重放、`digest` 不符、密钥未登记、更换密钥需要确认），并同步 Web 客户端的类型。
- `remote.json`：`access.device.verification` 的三种状态，带 `verification` 的批准请求，以及各错误响应。
- App：
  - `local_auth` 用假实现写单测。
  - 模拟器上用 `xcrun simctl spawn <设备> notifyutil -p com.apple.BiometricKit_Sim.pearl.match`（失败用 `…pearl.nomatch`）模拟面容 ID 成功和失败；XCUITest 覆盖 9.2 的完整流程。
  - Swift 签名代码用 XCTest 单测，测试里换成软件密钥；Secure Enclave 的路径在真机上验证。

## 工作量

| 部分 | 人日 |
| --- | --- |
| A 层：App | 1.5–2 |
| B 层：主机 | 2.5 |
| B 层：iOS 原生 | 2 |
| B 层：App | 1 |
| **A + B 合计** | **7–8** |

Android 如果也要做 B 层（Keystore 加 BiometricPrompt），另加 2–3 人日。

## 需要决定

1. 只做 A 层，还是 A 层加 B 层。推荐：M2 先上 A 层，在开放锁屏操作之前完成 B 层。
2. 没有生物识别时，是否允许用设备密码代替（推荐允许）。
3. B 层的电脑侧开关默认值：默认关闭、逐台电脑打开（推荐，避免已配对的浏览器突然无法批准高风险请求），还是默认打开。
4. Android 上高风险只做 A 层（推荐），还是同步做 B 层。
