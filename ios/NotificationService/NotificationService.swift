import UserNotifications

/// Opens a computer's alert with this phone's key and writes what it says. Anything it cannot
/// open stays as the relay sent it: generic text from the app's Localizable.strings.
final class NotificationService: UNNotificationServiceExtension {
  private let deliveryLock = NSLock()
  private var pending: (handler: (UNNotificationContent) -> Void, fallback: UNNotificationContent)?

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    let fallback = Self.withoutApprovalCategory(request.content)
    deliveryLock.lock()
    pending = (contentHandler, fallback)
    deliveryLock.unlock()
    guard let payload = fallback.userInfo["agentkib"] as? [String: Any],
      payload["v"] as? Int == 1,
      let envelope = payload["envelope"] as? String,
      let device = payload["device"] as? String,
      let key = PushKeychain.agreementKey(create: false),
      // The relay names the sending computer; the envelope opens only with that name.
      let message = try? PushEnvelope.open(envelope, with: key, deviceId: device),
      let content = fallback.mutableCopy() as? UNMutableNotificationContent
    else {
      finish()
      return
    }
    content.title = message.title ?? text("AGENTKIB_PUSH_UNTITLED")
    content.subtitle = message.computer ?? ""
    let status = text(
      ["approval", "question", "verify", "delegation", "completed", "failed"].contains(message.kind)
        ? "AGENTKIB_PUSH_\(message.kind.uppercased())" : "AGENTKIB_PUSH_OTHER")
    let preview = message.notificationSummary ?? message.truncatedApprovalCommand
    content.body = preview.map { "\(status)\n\($0)" } ?? status
    if message.readOnly == true { content.categoryIdentifier = "" }
    content.threadIdentifier = message.ref
    var info: [String: Any] = [
      "v": 1, "device": device, "ref": message.ref, "sessionId": message.sessionId,
      "kind": message.kind,
    ]
    if let approval = message.approvalPresentation() {
      content.categoryIdentifier = approval.categoryIdentifier
      content.body = [approval.description, riskLine(approval)].compactMap { $0 }.joined(separator: "\n")
      // The main app reopens the original envelope on a button tap. Tokens stay encrypted here.
      info["envelope"] = envelope
    }
    content.userInfo = ["agentkib": info]
    finish(content)
  }

  override func serviceExtensionTimeWillExpire() {
    finish()
  }

  private func finish(_ content: UNNotificationContent? = nil) {
    deliveryLock.lock()
    let delivery = pending
    pending = nil
    deliveryLock.unlock()
    if let delivery { delivery.handler(content ?? delivery.fallback) }
  }

  private static func withoutApprovalCategory(_ original: UNNotificationContent) -> UNNotificationContent {
    guard original.categoryIdentifier.hasPrefix(PushApprovalPresentation.categoryPrefix),
      let safe = original.mutableCopy() as? UNMutableNotificationContent
    else { return original }
    // Approval buttons are assigned only after the encrypted details can be displayed.
    safe.categoryIdentifier = ""
    return safe
  }

  private func riskLine(_ approval: PushApprovalPresentation) -> String? {
    guard let level = approval.riskLevel, let label = riskText(level, prefix: "LEVEL")
    else { return nil }
    guard let reason = approval.riskReason, let detail = riskText(reason, prefix: "REASON")
    else { return label }
    return "\(label) · \(detail)"
  }

  private func riskText(_ code: String, prefix: String) -> String? {
    let key = "AGENTKIB_PUSH_RISK_\(prefix)_\(code.uppercased().replacingOccurrences(of: "-", with: "_"))"
    let localized = text(key)
    return localized == key ? nil : localized
  }

  private func text(_ key: String) -> String {
    NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
  }
}
