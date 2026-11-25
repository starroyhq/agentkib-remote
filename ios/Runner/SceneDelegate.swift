import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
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
