import UserNotifications

/// Opens a computer's alert with this phone's key and writes what it says. Anything it cannot
/// open stays as the relay sent it: generic text from the app's Localizable.strings.
final class NotificationService: UNNotificationServiceExtension {
  private var deliver: ((UNNotificationContent) -> Void)?
  private var original: UNNotificationContent?

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    deliver = contentHandler
    original = request.content
    guard let payload = request.content.userInfo["agentkib"] as? [String: Any],
      payload["v"] as? Int == 1,
      let envelope = payload["envelope"] as? String,
      let device = payload["device"] as? String,
      let key = PushKeychain.agreementKey(create: false),
      // The relay names the sending computer; the envelope opens only with that name.
      let message = try? PushEnvelope.open(envelope, with: key, deviceId: device),
      let content = request.content.mutableCopy() as? UNMutableNotificationContent
    else {
      contentHandler(request.content)
      return
    }
    content.title = message.title ?? text("AGENTKIB_PUSH_UNTITLED")
    content.subtitle = message.computer ?? ""
    let status = text(
      ["approval", "question", "verify", "delegation", "completed", "failed"].contains(message.kind)
        ? "AGENTKIB_PUSH_\(message.kind.uppercased())" : "AGENTKIB_PUSH_OTHER")
    content.body = message.notificationSummary.map { "\(status)\n\($0)" } ?? status
    if message.readOnly == true { content.categoryIdentifier = "" }
    content.threadIdentifier = message.ref
    // The envelope is not kept; a tap opens the session on that computer.
    content.userInfo = [
      "agentkib": [
        "v": 1, "device": device, "ref": message.ref, "sessionId": message.sessionId,
        "kind": message.kind,
      ]
    ]
    contentHandler(content)
  }

  override func serviceExtensionTimeWillExpire() {
    if let deliver, let original { deliver(original) }
  }

  private func text(_ key: String) -> String {
    NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
  }
}
