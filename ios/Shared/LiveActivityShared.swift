import Foundation

enum LiveActivityShared {
  private static var countFile: URL? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "AgentKibWidgetAppGroup") as? String
    else { return nil }
    return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
      .appendingPathComponent("paired-computer-count")
  }

  // The widget group contains one integer. Host IDs, names and credentials stay with the app.
  static var multipleComputers: Bool {
    guard let file = countFile, let value = try? String(contentsOf: file, encoding: .utf8)
    else { return false }
    return (Int(value) ?? 0) >= 2
  }

  static func setPairedComputerCount(_ count: Int) throws {
    guard let file = countFile else { return }
    try Data(String(max(0, count)).utf8).write(to: file, options: .atomic)
  }
}

/// WidgetKit addresses the containing app. This scheme is deliberately absent from Info.plist.
struct LiveActivityLink: Equatable {
  let device: String
  var sessionId: String? = nil
  var focus = false
  var refresh = false

  var url: URL? {
    var components = URLComponents()
    components.scheme = "agentkib"
    components.host = sessionId == nil ? "inbox" : "conversation"
    if let sessionId { components.path = "/" + sessionId }
    components.queryItems = [URLQueryItem(name: "host", value: device)]
    if focus { components.queryItems?.append(.init(name: "focus", value: "interaction")) }
    if refresh { components.queryItems?.append(.init(name: "refresh", value: "1")) }
    return components.url
  }

  static func parse(_ url: URL) -> Self? {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.scheme == "agentkib", parts.port == nil, parts.user == nil, parts.password == nil,
      parts.fragment == nil, let items = parts.queryItems,
      Set(items.map(\.name)).count == items.count,
      let device = items.first(where: { $0.name == "host" })?.value,
      device.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil
    else { return nil }
    let extras = items.filter { $0.name != "host" }
    switch parts.host {
    case "inbox" where parts.path.isEmpty:
      guard extras.isEmpty || extras == [.init(name: "refresh", value: "1")] else { return nil }
      return Self(device: device, refresh: !extras.isEmpty)
    case "conversation":
      guard parts.path.first == "/",
        extras.isEmpty || extras == [.init(name: "focus", value: "interaction")]
      else { return nil }
      let id = String(parts.path.dropFirst())
      guard id.range(of: "^[a-zA-Z0-9_-]{1,64}$", options: .regularExpression) != nil else {
        return nil
      }
      return Self(device: device, sessionId: id, focus: !extras.isEmpty)
    default:
      return nil
    }
  }
}
