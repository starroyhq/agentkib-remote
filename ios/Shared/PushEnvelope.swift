import CryptoKit
import Foundation

/// What an alert says once opened. The computer writes it; see `docs/remote/phone-access.md` in
/// the AgentKib repository.
struct PushAlertMessage: Decodable, Equatable {
  let v: Int
  /// The computer's relay device ID, which the phone subscribed with.
  let ref: String
  /// `approval`, `question`, `verify`, `completed` or `failed`.
  let kind: String
  let sessionId: String
  let agent: String
  let title: String?
  let computer: String?
  /// Milliseconds since the epoch.
  let at: Double
}

/// Opens an alert a computer encrypted for this phone. The computer used a new X25519 key for
/// it; the shared secret goes through HKDF-SHA256 (salt: that key, then this phone's public key;
/// info: `agentkib-push-v1`) to an AES-256-GCM key, with the computer's relay device ID as the
/// associated data. Layout, base64url: version 1 | public key (32) | nonce (12) | ciphertext |
/// tag (16).
enum PushEnvelope {
  enum Failure: Error { case malformed }

  static func open(
    _ envelope: String, with key: Curve25519.KeyAgreement.PrivateKey, deviceId: String
  ) throws -> PushAlertMessage {
    guard let data = Data(base64URLEncoded: envelope), data.count > 1 + 32 + 12 + 16 else {
      throw Failure.malformed
    }
    let bytes = [UInt8](data)
    guard bytes[0] == 1 else { throw Failure.malformed }
    let sender = Data(bytes[1..<33])
    let secret = try key.sharedSecretFromKeyAgreement(
      with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: sender))
    let symmetric = secret.hkdfDerivedSymmetricKey(
      using: SHA256.self,
      salt: sender + key.publicKey.rawRepresentation,
      sharedInfo: Data("agentkib-push-v1".utf8),
      outputByteCount: 32)
    let box = try AES.GCM.SealedBox(
      nonce: AES.GCM.Nonce(data: Data(bytes[33..<45])),
      ciphertext: Data(bytes[45..<(bytes.count - 16)]),
      tag: Data(bytes[(bytes.count - 16)...]))
    let plain = try AES.GCM.open(box, using: symmetric, authenticating: Data(deviceId.utf8))
    let message = try JSONDecoder().decode(PushAlertMessage.self, from: plain)
    guard message.v == 1 else { throw Failure.malformed }
    return message
  }
}
