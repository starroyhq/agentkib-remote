import Flutter
import UIKit
import Network

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let networkMonitor = RemoteNetworkMonitor()
  private var networkChannel: FlutterEventChannel?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    // Before Flutter runs: a background launch may only be iOS handing over a Live Activity token.
    PushBridge.shared.start()
    return launched
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    PushBridge.shared.didRegister(deviceToken: deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    PushBridge.shared.didFailToRegister()
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AgentKibNetwork") {
      let channel = FlutterEventChannel(
        name: "ai.agentkib.remote/network", binaryMessenger: registrar.messenger())
      channel.setStreamHandler(networkMonitor)
      networkChannel = channel
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AgentKibPush") {
      PushBridge.shared.register(with: registrar.messenger())
    }
  }
}

private final class RemoteNetworkMonitor: NSObject, FlutterStreamHandler {
  private var monitor: NWPathMonitor?
  private var generation = 0

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    stop()
    let epoch = generation
    let next = NWPathMonitor()
    monitor = next
    next.pathUpdateHandler = { [weak self] path in
      DispatchQueue.main.async {
        guard let self, self.generation == epoch, self.monitor != nil else { return }
        // Path changes only trigger verified probes; satisfied is not host authorization.
        events(["available": path.status == .satisfied])
      }
    }
    next.start(queue: DispatchQueue(label: "ai.agentkib.remote.network"))
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stop()
    return nil
  }

  private func stop() {
    generation += 1
    monitor?.cancel()
    monitor = nil
  }

  deinit { monitor?.cancel() }
}
