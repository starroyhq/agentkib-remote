import CryptoKit
import Foundation
import Security

/// Notification secrets in a keychain group the notification service extension shares: the key
/// computers encrypt alerts to, and what the app's native code needs to report Live Activity
/// tokens without the account's tokens. Readable after the first unlock, because notifications
/// arrive while the phone is locked; never synced or restored to another device.
enum PushKeychain {
  private static let service = "ai.agentkib.remote.push"

  /// The phone's X25519 key. Only the app creates it; the extension reads it.
  static func agreementKey(create: Bool) -> Curve25519.KeyAgreement.PrivateKey? {
    if let data = read("agreement-key"),
      let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
    {
      return key
    }
    guard create else { return nil }
    let key = Curve25519.KeyAgreement.PrivateKey()
    return write("agreement-key", key.rawRepresentation) ? key : nil
  }

  /// Approval previews need an existing key the service extension can read as well.
  static var hasSharedAgreementKey: Bool {
    sharedAgreementKey() != nil
  }

  /// Live Activity rendering may only read this existing key in the shared group.
  static func sharedAgreementKey() -> Curve25519.KeyAgreement.PrivateKey? {
    guard let group, let data = read("agreement-key", group: group) else { return nil }
    return try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
  }

  /// 32 random bytes the relay knows only as a hash; see `ActivityReporter`.
  static func reportKey() -> String? {
    if let data = read("report-key"), data.count == 32 { return data.base64URLEncoded }
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess,
      write("report-key", Data(bytes))
    else { return nil }
    return Data(bytes).base64URLEncoded
  }

  /// Where and as which registration the native code reports, set once the app registered.
  static func reporter() -> (apiOrigin: URL, registration: String)? {
    guard let data = read("reporter"),
      let value = try? JSONSerialization.jsonObject(with: data) as? [String: String],
      let origin = value["apiOrigin"].flatMap(URL.init(string:)),
      let registration = value["registration"]
    else { return nil }
    return (origin, registration)
  }

  static func setReporter(apiOrigin: String, registration: String) -> Bool {
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: ["apiOrigin": apiOrigin, "registration": registration])
    else { return false }
    return write("reporter", data)
  }

  static func clearReporter() { delete("reporter") }

  // MARK: - Keychain

  /// `AgentKibPushKeychainGroup` in Info.plist, expanded at build time. Without a signing team the
  /// group has no entitlement, and items go to the default group: the app still works, but the
  /// extension cannot decrypt and shows the generic text.
  private static var group: String? {
    guard let value = Bundle.main.object(forInfoDictionaryKey: "AgentKibPushKeychainGroup") as? String,
      !value.isEmpty, !value.hasPrefix(".")
    else { return nil }
    return value
  }

  private static func query(_ account: String, group: String?) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    if let group { query[kSecAttrAccessGroup as String] = group }
    return query
  }

  private static func read(_ account: String) -> Data? {
    for candidate in groups {
      if let data = read(account, group: candidate) { return data }
    }
    return nil
  }

  private static func read(_ account: String, group: String?) -> Data? {
    var item: CFTypeRef?
    var request = query(account, group: group)
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess else { return nil }
    return item as? Data
  }

  @discardableResult
  private static func write(_ account: String, _ data: Data) -> Bool {
    for candidate in groups {
      SecItemDelete(query(account, group: candidate) as CFDictionary)
      var item = query(account, group: candidate)
      item[kSecValueData as String] = data
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      let status = SecItemAdd(item as CFDictionary, nil)
      if status == errSecSuccess { return true }
      // Only a missing entitlement falls back to the default group.
      if status != errSecMissingEntitlement { return false }
    }
    return false
  }

  private static func delete(_ account: String) {
    for candidate in groups { SecItemDelete(query(account, group: candidate) as CFDictionary) }
  }

  private static var groups: [String?] { group.map { [$0, nil] } ?? [nil] }
}

extension Data {
  init?(base64URLEncoded text: String) {
    var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    value += String(repeating: "=", count: (4 - value.count % 4) % 4)
    self.init(base64Encoded: value)
  }

  var base64URLEncoded: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
      of: "/", with: "_"
    ).replacingOccurrences(of: "=", with: "")
  }

  var hexEncoded: String { map { String(format: "%02x", $0) }.joined() }
}
