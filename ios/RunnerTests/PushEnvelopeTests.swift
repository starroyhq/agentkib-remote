import CryptoKit
import XCTest

@testable import Runner

/// Alerts from a computer open here exactly as the computer sealed them. The envelope is the
/// computer's own test vector (AgentKib `apps/desktop/electron/main/push/envelope.test.ts`),
/// sealed for the phone key made of the bytes 1 to 32.
final class PushEnvelopeTests: XCTestCase {
  private let key = try! Curve25519.KeyAgreement.PrivateKey(
    rawRepresentation: Data((1...32).map { UInt8($0) }))
  private let device = "0123456789abcdef0123456789abcdef"
  private let session = "019a7c2e-0000-7000-8000-000000000001"
  private let now = Date(timeIntervalSince1970: 1_762_900_000)
  private let requestId = "e5941c83-90e5-8751-82ac-8fb7aabf3e19"
  private let expiresAt: Int64 = 1_762_900_600_000
  private let envelope =
    "AdAr8Mlrgf9Axh4LAjpYZJmUFwQO_jAxAlZQR25D49sOuX0dP9_OzjC19uQofzRerbwKG-_nezlJkP4NoDxeohdFi_6SDyxCK88j4o1fpdseivT3UxqB-2-WlcFMMUFDJq3h9J0Ry2INvBXTV4pxvhmtat6PaVpawqij8cefuvfMruHwIK534V_CS1ugomXKfHQ8XrO9S6-IY8cp15tQV2fQRCQ380ktt46hpOAXiiVUP40m_eiikWANry1O85uhHA_qkOQKkinlCEgFUeG-WsC96KYFWReyW7Udp4BmsGQZRTWiyvSywUvoYA"

  private func message(_ overrides: [String: Any] = [:]) throws -> PushAlertMessage {
    let fields: [String: Any] = [
      "v": 1, "ref": "phone-ref-1", "kind": "approval",
      "sessionId": session, "agent": "codex",
      "title": "修复登录", "computer": "Studio", "at": 1_762_900_000_000,
    ]
    let json = try JSONSerialization.data(withJSONObject: fields.merging(overrides) { _, new in new })
    return try JSONDecoder().decode(PushAlertMessage.self, from: json)
  }

  func testOpensTheComputersVector() throws {
    XCTAssertEqual(
      key.publicKey.rawRepresentation.base64URLEncoded,
      "B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9_AsrhtHHw")
    XCTAssertEqual(
      try PushEnvelope.open(envelope, with: key, deviceId: device),
      try message())
    XCTAssertNil(try message().notificationSummary)
  }

  func testReadOnlySummaryKeepsItsSessionLink() throws {
    let preview = try message([
      "agent": "claude-code", "readOnly": true, "summary": " Write notes\n  with this change ",
    ])
    XCTAssertEqual(preview.notificationSummary, "Write notes with this change")
    XCTAssertEqual(preview.sessionId, "019a7c2e-0000-7000-8000-000000000001")
    XCTAssertEqual(preview.readOnly, true)
  }

  func testMissingOrMalformedSummaryUsesGenericCopy() throws {
    let valid: [String: Any] = ["readOnly": true, "summary": "Preview"]
    for fields in [
      ["summary": "Preview"],
      valid.merging(["summary": 42]) { _, new in new },
      valid.merging(["summary": " \n "]) { _, new in new },
      valid.merging(["summary": "preview\u{202E}unexpected"]) { _, new in new },
      valid.merging(["summary": String(repeating: "x", count: 1025)]) { _, new in new },
      valid.merging(["readOnly": "true"]) { _, new in new },
      valid.merging(["kind": "completed"]) { _, new in new },
    ] {
      XCTAssertNil(try message(fields).notificationSummary)
    }
  }

  private func decision(_ id: String, kind: String, scope: String, available: Bool = true) -> [String: Any] {
    ["id": id, "kind": kind, "scope": scope, "available": available, "lockScreen": false]
  }

  private func interaction(_ overrides: [String: Any] = [:]) -> [String: Any] {
    let fields: [String: Any] = [
      "version": 1, "kind": "approval", "summary": "Inspect working tree changes",
      "command": ["git", "status", "--", "example file", "", " "],
      "binding": ["sessionId": session, "requestId": 23, "turnId": "t", "runtimeBootId": "runtime", "revision": 5],
      "risk": ["level": "high", "reason": "unknown-operation"],
      "decisions": [
        decision("choice:allow", kind: "allow", scope: "once"),
        decision("choice:deny", kind: "deny", scope: "once"),
        decision("native:allow-session", kind: "allow", scope: "session"),
        decision("native:deny-persistent", kind: "deny", scope: "persistent"),
        decision("native:unavailable", kind: "allow", scope: "persistent", available: false),
        decision("choice:unknown", kind: "native", scope: "unknown"),
      ],
    ]
    return fields.merging(overrides) { _, new in new }
  }

  private func action(_ overrides: [String: Any] = [:]) -> [String: Any] {
    let fields: [String: Any] = [
      "requestId": requestId, "bootId": "host", "expiresAt": expiresAt,
      "choices": [
        "choice:allow": placeholderToken("a"), "choice:deny": placeholderToken("d"),
        "native:allow-session": placeholderToken("s"), "native:deny-persistent": placeholderToken("p"),
        "native:unavailable": "unused", "choice:unknown": "unknown",
      ],
    ]
    return fields.merging(overrides) { _, new in new }
  }

  private func placeholderToken(_ letter: String) -> String {
    String(expiresAt, radix: 36) + "." + String(repeating: letter, count: 43)
  }

  func testApprovalPreservesTheCommandAndExactChoiceAndDoesNotGateOnRiskOrLegacyFlag() throws {
    let preview = try message(["interaction": interaction(), "action": action()])
    let approval = try XCTUnwrap(preview.approvalPresentation(at: now))
    XCTAssertEqual(
      approval.description,
      "git status -- 'example file' '' ' '\nInspect working tree changes")
    XCTAssertEqual(approval.riskLevel, "high")
    XCTAssertEqual(approval.riskReason, "unknown-operation")
    XCTAssertEqual(approval.categoryIdentifier, "agentkib.approval.category.39")
    let submission = try XCTUnwrap(approval.submission(
      actionIdentifier: PushApprovalChoice.allowSession.actionIdentifier, device: device))
    XCTAssertEqual(submission["device"] as? String, device)
    XCTAssertEqual(submission["ref"] as? String, "phone-ref-1")
    XCTAssertEqual(submission["sessionId"] as? String, session)
    XCTAssertEqual(submission["turnId"] as? String, "t")
    XCTAssertEqual(submission["approvalId"] as? Int64, 23)
    XCTAssertEqual(submission["interactionRuntimeBootId"] as? String, "runtime")
    XCTAssertEqual(submission["expectedRevision"] as? Int64, 5)
    XCTAssertEqual(submission["requestId"] as? String, requestId)
    XCTAssertEqual(submission["bootId"] as? String, "host")
    XCTAssertEqual(submission["interactionDecisionId"] as? String, "native:allow-session")
    XCTAssertEqual(submission["pushActionToken"] as? String, placeholderToken("s"))
    XCTAssertEqual(submission["expiresAt"] as? Int64, expiresAt)
    XCTAssertNil(approval.submission(
      actionIdentifier: PushApprovalChoice.allowPersistent.actionIdentifier, device: device))
  }

  func testApprovalCommandQuotesShellMetacharactersAndPreservesShellSource() throws {
    for (command, expected) in [
      (["git", "push", "fixture-origin", "fixture-branch"] as Any, "git push fixture-origin fixture-branch"),
      (["printf", "don't", "$HOME", "*;|#", "path/to-file"] as Any, #"printf 'don'\''t' '$HOME' '*;|#' path/to-file"#),
      (#"printf '%s' "$HOME""# as Any, #"printf '%s' "$HOME""#),
    ] {
      let alert = try message(["interaction": interaction(["command": command, "summary": NSNull()]), "action": action()])
      XCTAssertEqual(alert.approvalPresentation(at: now)?.description, expected)
      XCTAssertNil(alert.truncatedApprovalCommand)
    }
  }

  func testLongCommandShowsBoundedPreviewWithoutApprovalButtons() throws {
    // Both encodings stay valid Swift strings. The array fits the host's 280-byte
    // JSON budget but its shell quoting pushes the display over that budget.
    let repeatedApostrophes = String(repeating: "'", count: 80)
    let emoji = "🇨🇳"
    let longShellSource = "echo " + String(repeating: emoji, count: 40)
    let inputs: [(Any, String)] = [
      (["printf", repeatedApostrophes], "printf '"),
      (longShellSource, "echo " + String(repeating: emoji, count: 34) + "…"),
    ]
    for (command, expectedPrefix) in inputs {
      let alert = try message(["interaction": interaction(["command": command]), "action": action()])
      let preview = try XCTUnwrap(alert.truncatedApprovalCommand)
      XCTAssertTrue(preview.hasPrefix(expectedPrefix))
      XCTAssertTrue(preview.hasSuffix("…"))
      XCTAssertLessThanOrEqual(preview.utf8.count, 280)
      XCTAssertNil(alert.approvalPresentation(at: now))
    }
    let boundary = "echo " + String(repeating: "x", count: 275)
    let exact = try message(["interaction": interaction(["command": boundary, "summary": NSNull()]), "action": action()])
    XCTAssertEqual(exact.approvalPresentation(at: now)?.description, boundary)
    XCTAssertNil(exact.truncatedApprovalCommand)
  }

  func testApprovalFallsBackWhenItIsOldReadOnlyExpiredAmbiguousOrNotDisplayable() throws {
    let valid: [String: Any] = ["interaction": interaction(), "action": action()]
    let untrusted = [
      ["readOnly": true],
      ["readOnly": "false"],
      ["kind": "question"],
      ["sessionId": "other-session"],
      ["interaction": interaction(["command": "git status\u{202E}unsupported"])],
      ["interaction": interaction(["command": 42])],
      ["interaction": interaction(["decisions": [
        decision("choice:allow", kind: "allow", scope: "once"),
        decision("choice:deny", kind: "allow", scope: "once"),
      ]])],
      ["action": action(["expiresAt": 1_762_900_000_000])],
      ["action": action(["choices": ["another-decision": placeholderToken("t")]])],
      ["action": action(["choices": ["choice:allow": "malformed-token"]])],
      ["action": NSNull()],
    ] as [[String: Any]]
    for overrides in untrusted {
      let tap = try message(valid.merging(overrides) { _, new in new })
      XCTAssertNil(tap.approvalPresentation(at: now), "\(overrides)")
      XCTAssertNil(tap.truncatedApprovalCommand, "\(overrides)")
    }
    XCTAssertNil(try message().approvalPresentation(at: now))
  }

  func testRefusesAnotherComputerOrKey() {
    // The relay names the sending computer; another name does not open the envelope.
    XCTAssertThrowsError(
      try PushEnvelope.open(envelope, with: key, deviceId: String(repeating: "f", count: 32)))
    XCTAssertThrowsError(
      try PushEnvelope.open(envelope, with: Curve25519.KeyAgreement.PrivateKey(), deviceId: device))
  }

  func testRefusesWhatIsNotAnEnvelope() {
    for text in ["", "AQ", "not base64!", "Ag" + envelope.dropFirst(2)] {
      XCTAssertThrowsError(try PushEnvelope.open(text, with: key, deviceId: device), text)
    }
    var tampered = Array(envelope)
    tampered[100] = tampered[100] == "A" ? "B" : "A"
    XCTAssertThrowsError(try PushEnvelope.open(String(tampered), with: key, deviceId: device))
  }
}
