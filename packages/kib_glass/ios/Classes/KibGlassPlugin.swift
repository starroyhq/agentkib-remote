import Flutter
import UIKit

/// Keeps every native platform view in the Flutter window on the app theme.
/// This uses only public UIKit APIs; system mode always clears both overrides.
public final class KibGlassPlugin: NSObject, FlutterPlugin {
  private let registrar: FlutterPluginRegistrar
  private var appearance: UIUserInterfaceStyle = .unspecified
  private var activationObserver: NSObjectProtocol?

  private init(registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
    super.init()
    activationObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.applyAppearance()
    }
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "kib_glass/appearance", binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(KibGlassPlugin(registrar: registrar), channel: channel)
    registrar.register(KibGlassCapsuleFactory(messenger: registrar.messenger()), withId: "kib_glass/capsule")
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "setAppearance" else {
      result(FlutterMethodNotImplemented)
      return
    }
    switch call.arguments as? String {
    case "system": appearance = .unspecified
    case "light": appearance = .light
    case "dark": appearance = .dark
    default:
      result(FlutterError(code: "invalid_appearance", message: "Unknown appearance mode", details: nil))
      return
    }
    applyAppearance()
    result(nil)
  }

  private func applyAppearance() {
    // Resolve lazily: implicit engines may register before attaching their VC.
    guard let controller = registrar.viewController else { return }
    controller.overrideUserInterfaceStyle = appearance
    controller.viewIfLoaded?.window?.overrideUserInterfaceStyle = appearance
  }

  deinit {
    if let activationObserver {
      NotificationCenter.default.removeObserver(activationObserver)
    }
  }
}
