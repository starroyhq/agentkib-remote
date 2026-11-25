import ActivityKit
import Flutter
import UIKit
import UserNotifications

/// Notifications and Live Activities for the Flutter side: permission, tokens, the key computers
/// encrypt alerts to, and opening a tapped notification. It starts at launch, before Flutter
/// runs: iOS launches the app in the background to hand over the token of a Live Activity a
/// computer started, and that token is reported natively.
final class PushBridge: NSObject, FlutterStreamHandler, UNUserNotificationCenterDelegate {
  static let shared = PushBridge()

  private var events: FlutterEventSink?
  private var alertToken: String?
  private var activityStartToken: String?
  /// A notification tapped before Flutter listened.
  private var pendingOpen: [String: Any]?
  /// The session on screen: its alerts are not shown as banners.
  private var visible: (device: String, session: String)?
  private var started = false

  func start() {
    guard !started else { return }
    started = true
    UNUserNotificationCenter.current().delegate = self
    if #available(iOS 17.2, *) {
      LiveActivityWatcher.shared.start { [weak self] token in
        self?.activityStartToken = token
        self?.emit(["type": "tokens"])
      }
    }
    // The device token can change between launches; iOS hands it over again.
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      guard Self.allowed(settings.authorizationStatus) else { return }
      DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
    }
  }

  func register(with messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "ai.agentkib.remote/push", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in self?.handle(call, result: result) }
    FlutterEventChannel(name: "ai.agentkib.remote/push/events", binaryMessenger: messenger)
      .setStreamHandler(self)
  }

  func didRegister(deviceToken: Data) {
    alertToken = deviceToken.hexEncoded
    emit(["type": "tokens"])
  }

  func didFailToRegister() {
    alertToken = nil
    emit(["type": "tokens"])
  }

  // MARK: - Flutter

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "state":
      state(result)
    case "requestPermission":
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) {
        granted, _ in
        DispatchQueue.main.async {
          if granted { UIApplication.shared.registerForRemoteNotifications() }
          result(granted)
        }
      }
    case "configureReporter":
      guard let origin = arguments["apiOrigin"] as? String,
        let registration = arguments["registration"] as? String,
        PushKeychain.setReporter(apiOrigin: origin, registration: registration)
      else {
        result(FlutterError(code: "invalid_reporter", message: nil, details: nil))
        return
      }
      if #available(iOS 17.2, *) { LiveActivityWatcher.shared.flush() }
      result(nil)
    case "signedOut":
      // Another account must not inherit this one's reports or its computers' activities.
      PushKeychain.clearReporter()
      if #available(iOS 17.2, *) { LiveActivityWatcher.shared.endAll() }
      result(nil)
    case "setVisible":
      if let device = arguments["device"] as? String, let session = arguments["sessionId"] as? String {
        visible = (device, session)
      } else {
        visible = nil
      }
      result(nil)
    case "takeOpen":
      result(pendingOpen)
      pendingOpen = nil
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func state(_ result: @escaping FlutterResult) {
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      DispatchQueue.main.async {
        var value: [String: Any] = [
          "permission": Self.permission(settings.authorizationStatus),
          "environment": Self.environment,
          "bundleId": Bundle.main.bundleIdentifier ?? "",
          "liveActivitiesSupported": false,
          "liveActivitiesEnabled": false,
        ]
        if let key = PushKeychain.agreementKey(create: true) {
          value["publicKey"] = key.publicKey.rawRepresentation.base64URLEncoded
        }
        if let reportKey = PushKeychain.reportKey() { value["reportKey"] = reportKey }
        if let alertToken = self.alertToken { value["alertToken"] = alertToken }
        // Computers start Live Activities by push, which needs iOS 17.2.
        if #available(iOS 17.2, *) {
          value["liveActivitiesSupported"] = true
          value["liveActivitiesEnabled"] = ActivityAuthorizationInfo().areActivitiesEnabled
          if let token = self.activityStartToken { value["activityStartToken"] = token }
        }
        result(value)
      }
    }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    self.events = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    events = nil
    return nil
  }

  private func emit(_ event: [String: Any]) {
    DispatchQueue.main.async { self.events?(event) }
  }

  // MARK: - Notifications

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let info = notification.request.content.userInfo["agentkib"] as? [String: Any]
    if let visible, info?["device"] as? String == visible.device,
      info?["sessionId"] as? String == visible.session
    {
      completionHandler([])
    } else {
      completionHandler([.banner, .list, .sound])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    defer { completionHandler() }
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
      let info = response.notification.request.content.userInfo["agentkib"] as? [String: Any],
      let device = info["device"] as? String
    else { return }
    // Without an opened envelope there is no session: the computer opens.
    var open: [String: Any] = ["type": "open", "device": device]
    if let session = info["sessionId"] as? String { open["sessionId"] = session }
    if let events {
      events(open)
    } else {
      pendingOpen = open
    }
  }

  // MARK: - Helpers

  private static func allowed(_ status: UNAuthorizationStatus) -> Bool {
    status == .authorized || status == .provisional || status == .ephemeral
  }

  private static func permission(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized, .provisional, .ephemeral: return "granted"
    case .denied: return "denied"
    default: return "undetermined"
    }
  }

  /// WidgetKit opens the same inbox without a host or a session identifier.
  func openWidgetInbox() {
    let open: [String: Any] = ["type": "open", "inbox": true]
    if let events {
      events(open)
    } else {
      pendingOpen = open
    }
  }

  /// The APNs gateway the device token belongs to: the signing profile's `aps-environment`.
  /// App Store and TestFlight builds carry no profile and use production.
  private static let environment: String = {
    #if targetEnvironment(simulator)
      return "development"
    #else
      guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
        let data = try? Data(contentsOf: url),
        let start = data.range(of: Data("<?xml".utf8)),
        let end = data.range(of: Data("</plist>".utf8)),
        start.lowerBound < end.upperBound,
        let profile = try? PropertyListSerialization.propertyList(
          from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil)
          as? [String: Any],
        let entitlements = profile["Entitlements"] as? [String: Any]
      else { return "production" }
      return entitlements["aps-environment"] as? String == "development"
        ? "development" : "production"
    #endif
  }()
}

/// Follows the computers' Live Activities: reports each one's update token and its end, so the
/// computer updates it, and stops when the person removes it.
@available(iOS 17.2, *)
final class LiveActivityWatcher {
  static let shared = LiveActivityWatcher()
  private var watched = Set<String>()
  private let reporter = ActivityReporter()

  func start(onStartToken: @escaping (String) -> Void) {
    Task { @MainActor in
      for activity in Activity<ComputerActivityAttributes>.activities { self.watch(activity) }
    }
    Task { @MainActor in
      for await activity in Activity<ComputerActivityAttributes>.activityUpdates {
        self.watch(activity)
      }
    }
    Task {
      for await token in Activity<ComputerActivityAttributes>.pushToStartTokenUpdates {
        let hex = token.hexEncoded
        await MainActor.run { onStartToken(hex) }
      }
    }
  }

  func flush() { Task { await reporter.flush() } }

  func endAll() {
    Task {
      for activity in Activity<ComputerActivityAttributes>.activities {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
    }
  }

  @MainActor private func watch(_ activity: Activity<ComputerActivityAttributes>) {
    guard watched.insert(activity.id).inserted else { return }
    let device = activity.attributes.deviceId, id = activity.id
    let reporter = reporter
    Task {
      for await token in activity.pushTokenUpdates {
        await reporter.report(device: device, activity: id, token: token.hexEncoded)
      }
    }
    Task {
      for await state in activity.activityStateUpdates where state == .dismissed || state == .ended {
        await reporter.remove(device: device, activity: id)
        break
      }
    }
  }
}

/// Reports to the relay with the registration's report key, not the account's tokens, which
/// only Flutter refreshes. One request at a time, in order; what fails waits for the next report
/// or the next launch.
@available(iOS 17.2, *)
actor ActivityReporter {
  private struct Report: Equatable {
    let activity: String
    /// Nil reports that the activity ended.
    let token: String?
  }
  private var pending: [String: Report] = [:]
  private var sending = false

  func report(device: String, activity: String, token: String) async {
    pending[device] = Report(activity: activity, token: token)
    await flush()
  }

  func remove(device: String, activity: String) async {
    // A newer activity of the same computer keeps its token.
    if let report = pending[device], report.activity != activity { return }
    pending[device] = Report(activity: activity, token: nil)
    await flush()
  }

  func flush() async {
    guard !sending, let reporter = PushKeychain.reporter(), let key = PushKeychain.reportKey()
    else { return }
    sending = true
    defer { sending = false }
    while let (device, report) = pending.first {
      var body: [String: Any] = [
        "registration": reporter.registration, "reportKey": key, "deviceId": device,
        "activityId": report.activity,
      ]
      if let token = report.token { body["updateToken"] = token }
      guard
        let url = URL(
          string: report.token == nil ? "/v1/push/activity/remove" : "/v1/push/activity",
          relativeTo: reporter.apiOrigin),
        let data = try? JSONSerialization.data(withJSONObject: body)
      else { return }
      var request = URLRequest(url: url, timeoutInterval: 20)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = data
      let task = await MainActor.run { UIApplication.shared.beginBackgroundTask(expirationHandler: nil) }
      let status = await Self.send(request)
      await MainActor.run { UIApplication.shared.endBackgroundTask(task) }
      // Taken, or refused for good (the login or the computer ended): either way it is done.
      guard let status, status != 429, status < 500 else { return }
      if pending[device] == report { pending[device] = nil }
    }
  }

  private static func send(_ request: URLRequest) async -> Int? {
    guard let (_, response) = try? await URLSession.shared.data(for: request) else { return nil }
    return (response as? HTTPURLResponse)?.statusCode
  }
}
