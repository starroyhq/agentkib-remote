import Flutter
import UIKit
import WidgetKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    for activity in connectionOptions.userActivities {
      openInbox(for: activity)
    }
    for context in connectionOptions.urlContexts {
      _ = openLiveActivity(context.url)
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    if let response = connectionOptions.notificationResponse {
      PushBridge.shared.receiveOnSceneLaunch(response)
    }
    guard #available(iOS 26.0, *),
          let window,
          window.traitCollection.userInterfaceIdiom == .pad,
          let controller = window.rootViewController else { return }

    // Measure at the window so the Flutter controller's own inset cannot
    // feed back into the layout guide. Only the extra top inset is needed.
    let inset = WindowControlsInsetView()
    inset.controller = controller
    inset.isUserInteractionEnabled = false
    inset.translatesAutoresizingMaskIntoConstraints = false
    window.addSubview(inset)
    let unobscured = window.layoutGuide(for: .safeArea(cornerAdaptation: .vertical))
    NSLayoutConstraint.activate([
      inset.leadingAnchor.constraint(equalTo: window.leadingAnchor),
      inset.widthAnchor.constraint(equalToConstant: 0),
      inset.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor),
      inset.bottomAnchor.constraint(equalTo: unobscured.topAnchor),
    ])
  }

  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if !openInbox(for: userActivity) { super.scene(scene, continue: userActivity) }
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    let remaining = contexts.filter { !openLiveActivity($0.url) }
    if !remaining.isEmpty { super.scene(scene, openURLContexts: remaining) }
  }

  private func openLiveActivity(_ url: URL) -> Bool {
    guard url.scheme == "agentkib" else { return false }
    if let link = LiveActivityLink.parse(url) { PushBridge.shared.openLiveActivity(link) }
    return true
  }

  @discardableResult
  private func openInbox(for activity: NSUserActivity) -> Bool {
    guard activity.userInfo?[WidgetCenter.UserInfoKey.kind] as? String == AgentKibWidget.inboxKind
      || activity.activityType == NSUserActivityTypeLiveActivity
    else { return false }
    PushBridge.shared.openWidgetInbox()
    return true
  }
}

private final class WindowControlsInsetView: UIView {
  weak var controller: UIViewController?

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let controller else { return }
    var insets = controller.additionalSafeAreaInsets
    let top = max(0, bounds.height)
    guard insets.top != top else { return }
    insets.top = top
    controller.additionalSafeAreaInsets = insets
  }
}
