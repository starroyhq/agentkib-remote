import CryptoKit
import Foundation

/// What an alert says once opened. The computer writes it; see `docs/remote/phone-access.md` in
/// the AgentKib repository.
struct PushAlertMessage: Decodable, Equatable {
  let v: Int
  /// The phone's local reference for the computer, echoed by the subscription.
  let ref: String
  /// `approval`, `question`, `verify`, `completed` or `failed`.
  let kind: String
  let sessionId: String
  let agent: String
  let title: String?
  let computer: String?
  /// Milliseconds since the epoch.
  let at: Double
  let summary: String?
  let readOnly: Bool?
  private let interaction: PushApprovalInteraction?
  private let action: PushApprovalAction?

  private enum CodingKeys: String, CodingKey {
    case v, ref, kind, sessionId, agent, title, computer, at, summary, readOnly, interaction, action
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    v = try values.decode(Int.self, forKey: .v)
    ref = try values.decode(String.self, forKey: .ref)
    kind = try values.decode(String.self, forKey: .kind)
    sessionId = try values.decode(String.self, forKey: .sessionId)
    agent = try values.decode(String.self, forKey: .agent)
    title = try values.decodeIfPresent(String.self, forKey: .title)
    computer = try values.decodeIfPresent(String.self, forKey: .computer)
    at = try values.decode(Double.self, forKey: .at)
    // Optional previews from a newer computer do not affect the tap target.
    summary = try? values.decode(String.self, forKey: .summary)
    readOnly = try? values.decode(Bool.self, forKey: .readOnly)
    interaction = try? values.decode(PushApprovalInteraction.self, forKey: .interaction)
    action = values.contains(.readOnly) && readOnly == nil
      ? nil : try? values.decode(PushApprovalAction.self, forKey: .action)
  }

  var notificationSummary: String? {
    guard readOnly == true, kind == "approval" || kind == "question",
      let summary, summary.utf8.count <= 1024,
      summary.unicodeScalars.allSatisfy({
        !CharacterSet.controlCharacters.contains($0) ||
          CharacterSet.whitespacesAndNewlines.contains($0)
      })
    else { return nil }
    let line = summary.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.isEmpty ? nil : String(line.prefix(256))
  }

  var truncatedApprovalCommand: String? {
    guard kind == "approval", readOnly != true,
      let interaction, interaction.kind == "approval", interaction.version == 1,
      interaction.binding.isValid, interaction.binding.sessionId == sessionId,
      let preview = interaction.command?.preview, preview.truncated
    else { return nil }
    return preview.text
  }

  func approvalPresentation(at now: Date = Date()) -> PushApprovalPresentation? {
    guard kind == "approval", readOnly != true,
      let interaction, interaction.kind == "approval", interaction.version == 1,
      let action, Double(action.expiresAt) > now.timeIntervalSince1970 * 1000,
      UUID(uuidString: action.requestId) != nil, Self.isDisplayable(action.bootId, limit: 256),
      (8...64).contains(ref.utf8.count), ref.utf8.allSatisfy(Self.isBase64URLCharacter),
      Self.isDisplayable(sessionId, limit: 256),
      interaction.binding.isValid, interaction.binding.sessionId == sessionId,
      let description = interaction.notificationDescription
    else { return nil }

    var choices: [PushApprovalChoice: PushApprovalPresentation.Choice] = [:]
    var seenIds = Set<String>()
    var ambiguous = Set<PushApprovalChoice>()
    for decision in interaction.decisions where decision.available {
      guard seenIds.insert(decision.id).inserted else { return nil }
      guard Self.isDisplayable(decision.id, limit: 512),
        let token = action.choiceToken(decision.id),
        let choice = PushApprovalChoice(kind: decision.kind, scope: decision.scope)
      else { continue }
      if choices[choice] != nil { ambiguous.insert(choice) }
      choices[choice] = .init(id: decision.id, token: token)
    }
    // Two provider decisions with the same system label cannot safely share a button.
    for choice in ambiguous { choices.removeValue(forKey: choice) }
    guard !choices.isEmpty else { return nil }
    return .init(
      description: description, riskLevel: interaction.risk?.level, riskReason: interaction.risk?.reason,
      choices: choices, ref: ref, binding: interaction.binding, action: action)
  }

  fileprivate static func isDisplayable(_ value: String, limit: Int? = nil, allowBlank: Bool = false) -> Bool {
    (limit.map { value.utf8.count <= $0 } ?? true)
      && (allowBlank || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      && value.unicodeScalars.allSatisfy {
        switch $0.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: return false
        default: return true
        }
      }
  }

  fileprivate static func isBase64URLCharacter(_ byte: UInt8) -> Bool {
    switch byte {
    case 45, 48...57, 65...90, 95, 97...122: return true // -, 0–9, A–Z, _, a–z
    default: return false
    }
  }
}

/// Short-key payload from the Live Activity spec. The transport envelope keeps its version
/// byte; the encrypted JSON has its own version, independent of notification alerts.
struct ActivityEnvelopePayload: Decodable, Equatable {
  struct Item: Decodable, Equatable {
    let id: String
    let a: String
    let t: String?
    let s: Double?
    let k: String?
    let m: String?
    let w: Int?
  }

  let v: Int
  let c: String?
  let p: Item?
  let r: [Item]?
  let rm: Int?
}

enum PushApprovalChoice: Int, CaseIterable {
  // iOS displays the first two actions on compact banners.
  case allowOnce = 1, deny = 2, allowSession = 4, allowPersistent = 8
  case denySession = 16, denyPersistent = 32

  init?(kind: String, scope: String) {
    switch (kind, scope) {
    case ("allow", "once"): self = .allowOnce
    case ("deny", "once"): self = .deny
    case ("allow", "session"): self = .allowSession
    case ("allow", "persistent"): self = .allowPersistent
    case ("deny", "session"): self = .denySession
    case ("deny", "persistent"): self = .denyPersistent
    default: return nil
    }
  }

  var actionIdentifier: String {
    let name: String
    switch self {
    case .allowOnce: name = "allow-once"
    case .deny: name = "deny"
    case .allowSession: name = "allow-session"
    case .allowPersistent: name = "allow-persistent"
    case .denySession: name = "deny-session"
    case .denyPersistent: name = "deny-persistent"
    }
    return "agentkib.approval.\(name)"
  }

  var titleKey: String {
    switch self {
    case .allowOnce: return "AGENTKIB_PUSH_ALLOW_ONCE"
    case .deny: return "AGENTKIB_PUSH_DENY"
    case .allowSession: return "AGENTKIB_PUSH_ALLOW_SESSION"
    case .allowPersistent: return "AGENTKIB_PUSH_ALLOW_PERSISTENT"
    case .denySession: return "AGENTKIB_PUSH_DENY_SESSION"
    case .denyPersistent: return "AGENTKIB_PUSH_DENY_PERSISTENT"
    }
  }

  var isDenial: Bool { self == .deny || self == .denySession || self == .denyPersistent }
}

struct PushApprovalPresentation {
  fileprivate struct Choice {
    let id: String
    let token: String
  }

  static let categoryPrefix = "agentkib.approval.category."

  let description: String
  let riskLevel: String?
  let riskReason: String?
  fileprivate let choices: [PushApprovalChoice: Choice]
  fileprivate let ref: String
  fileprivate let binding: PushApprovalInteraction.Binding
  fileprivate let action: PushApprovalAction

  var categoryIdentifier: String {
    Self.categoryPrefix + String(choices.keys.reduce(0) { $0 | $1.rawValue })
  }

  func submission(actionIdentifier: String, device: String) -> [String: Any]? {
    guard let selected = choices.first(where: { $0.key.actionIdentifier == actionIdentifier })
    else { return nil }
    return [
      "device": device, "ref": ref, "sessionId": binding.sessionId, "turnId": binding.turnId,
      "approvalId": binding.requestId.platformValue,
      "interactionRuntimeBootId": binding.runtimeBootId, "expectedRevision": binding.revision,
      "requestId": action.requestId, "bootId": action.bootId,
      "interactionDecisionId": selected.value.id, "pushActionToken": selected.value.token,
      "expiresAt": action.expiresAt,
    ]
  }
}

private struct PushApprovalAction: Decodable, Equatable {
  let requestId: String
  let bootId: String
  let expiresAt: Int64
  let choices: [String: String]

  func choiceToken(_ decisionId: String) -> String? {
    guard let token = choices[decisionId] else { return nil }
    let parts = token.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0] == String(expiresAt, radix: 36), parts[1].utf8.count == 43,
      parts[1].utf8.allSatisfy(PushAlertMessage.isBase64URLCharacter)
    else { return nil }
    return token
  }
}

private struct PushApprovalInteraction: Decodable, Equatable {
  struct Binding: Decodable, Equatable {
    enum RequestID: Decodable, Equatable {
      case string(String), number(Int64)

      init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let number = try? value.decode(Int64.self),
          (-9_007_199_254_740_991...9_007_199_254_740_991).contains(number)
        {
          self = .number(number)
        } else {
          let text = try value.decode(String.self)
          guard PushAlertMessage.isDisplayable(text, limit: 256) else { throw PushEnvelope.Failure.malformed }
          self = .string(text)
        }
      }

      var platformValue: Any {
        switch self {
        case .string(let value): return value
        case .number(let value): return value
        }
      }
    }

    let sessionId: String
    let runtimeBootId: String
    let turnId: String
    let requestId: RequestID
    let revision: Int64

    var isValid: Bool {
      (0...9_007_199_254_740_991).contains(revision)
        && PushAlertMessage.isDisplayable(runtimeBootId, limit: 256)
        && PushAlertMessage.isDisplayable(turnId, limit: 256)
    }
  }

  struct Decision: Decodable, Equatable {
    let id: String
    let kind: String
    let scope: String
    let available: Bool
  }

  struct Risk: Decodable, Equatable {
    let level: String
    let reason: String
  }

  enum Command: Decodable, Equatable {
    case string(String), arguments([String])

    private static let notificationByteLimit = 280

    init(from decoder: Decoder) throws {
      let value = try decoder.singleValueContainer()
      if let command = try? value.decode(String.self) { self = .string(command) }
      else { self = .arguments(try value.decode([String].self)) }
    }

    var preview: (text: String, truncated: Bool)? {
      let line: String
      switch self {
      case .string(let command):
        guard PushAlertMessage.isDisplayable(command) else { return nil }
        line = command
      case .arguments(let arguments):
        guard let executable = arguments.first, arguments.count <= 16,
          !executable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          arguments.allSatisfy({ PushAlertMessage.isDisplayable($0, allowBlank: true) })
        else { return nil }
        line = arguments.map(Self.shellWord).joined(separator: " ")
      }
      guard line.utf8.count > Self.notificationByteLimit else { return (line, false) }

      let ellipsis = "…"
      let limit = Self.notificationByteLimit - ellipsis.utf8.count
      var prefix = ""
      var bytes = 0
      for character in line {
        bytes += String(character).utf8.count
        if bytes > limit { break }
        prefix.append(character)
      }
      return (prefix + ellipsis, true)
    }

    private static func shellWord(_ argument: String) -> String {
      if !argument.isEmpty && argument.utf8.allSatisfy({
        switch $0 {
        case 37, 43...58, 64...90, 95, 97...122: return true // %+,-./0–9:@A–Z_a–z
        default: return false
        }
      }) { return argument }
      return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
  }

  let version: Int
  let kind: String
  let binding: Binding
  let decisions: [Decision]
  let risk: Risk?
  let summary: String?
  let toolName: String?
  let command: Command?

  var notificationDescription: String? {
    let summary = summary.flatMap { PushAlertMessage.isDisplayable($0, limit: 240) ? $0 : nil }
    if let command {
      // An approval button must accompany the complete command.
      guard let preview = command.preview, !preview.truncated else { return nil }
      let text = preview.text
      return summary.map { $0 == text ? text : "\(text)\n\($0)" } ?? text
    }
    if let toolName, PushAlertMessage.isDisplayable(toolName, limit: 96), !toolName.hasSuffix("…") {
      return summary.map { $0 == toolName ? toolName : "\(toolName)\n\($0)" } ?? toolName
    }
    return summary.flatMap { $0.hasSuffix("…") ? nil : $0 }
  }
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
    let plain = try openBytes(envelope, with: key, deviceId: deviceId)
    let message = try JSONDecoder().decode(PushAlertMessage.self, from: plain)
    guard message.v == 1 else { throw Failure.malformed }
    return message
  }

  static func openActivity(
    _ envelope: String, with key: Curve25519.KeyAgreement.PrivateKey, deviceId: String
  ) throws -> ActivityEnvelopePayload {
    // The entire content-state is limited to 2 KiB. Bound work before Base64 or CryptoKit.
    guard !deviceId.isEmpty, envelope.utf8.count <= 2_048 else { throw Failure.malformed }
    let plain = try openBytes(envelope, with: key, deviceId: deviceId)
    let activity = try JSONDecoder().decode(ActivityEnvelopePayload.self, from: plain)
    guard activity.v == 2, (activity.r?.count ?? 0) <= 3 else { throw Failure.malformed }
    return activity
  }

  private static func openBytes(
    _ envelope: String, with key: Curve25519.KeyAgreement.PrivateKey, deviceId: String
  ) throws -> Data {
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
    return try AES.GCM.open(box, using: symmetric, authenticating: Data(deviceId.utf8))
  }
}
