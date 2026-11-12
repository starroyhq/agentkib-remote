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
  private let envelope =
    "AdAr8Mlrgf9Axh4LAjpYZJmUFwQO_jAxAlZQR25D49sOuX0dP9_OzjC19uQofzRerbwKG-_nezlJkP4NoDxeohdFi_6SDyxCK88j4o1fpdseivT3UxqB-2-WlcFMMUFDJq3h9J0Ry2INvBXTV4pxvhmtat6PaVpawqij8cefuvfMruHwIK534V_CS1ugomXKfHQ8XrO9S6-IY8cp15tQV2fQRCQ380ktt46hpOAXiiVUP40m_eiikWANry1O85uhHA_qkOQKkinlCEgFUeG-WsC96KYFWReyW7Udp4BmsGQZRTWiyvSywUvoYA"

  func testOpensTheComputersVector() throws {
    XCTAssertEqual(
      key.publicKey.rawRepresentation.base64URLEncoded,
      "B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9_AsrhtHHw")
    XCTAssertEqual(
      try PushEnvelope.open(envelope, with: key, deviceId: device),
      PushAlertMessage(
        v: 1, ref: "phone-ref-1", kind: "approval",
        sessionId: "019a7c2e-0000-7000-8000-000000000001", agent: "codex", title: "修复登录",
        computer: "Studio", at: 1_762_900_000_000))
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
