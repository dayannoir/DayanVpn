import Flutter
import UIKit
import NetworkExtension

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var statusSink: FlutterEventSink?
  private var statusObserver: NSObjectProtocol?
  private var vpnManager: NETunnelProviderManager?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    statusObserver = NotificationCenter.default.addObserver(
      forName: NSNotification.Name.NEVPNStatusDidChange,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      let manager = notification.object as? NETunnelProviderSession
      let status = manager?.status ?? .invalid
      self?.statusSink?(statusName(status))
    }

    GeneratedPluginRegistrant.register(with: self)
    guard let controller = window?.rootViewController as? FlutterViewController else {
      let controller = FlutterViewController()
      window = UIWindow(frame: UIScreen.main.bounds)
      window?.rootViewController = controller
      window?.makeKeyAndVisible()
      registerChannels(controller)
      return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }
    registerChannels(controller)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func registerChannels(_ controller: FlutterViewController) {
    let messenger = controller.binaryMessenger
    let channel = FlutterMethodChannel(name: "app/ios", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    FlutterEventChannel(name: "app/ios/status", binaryMessenger: messenger)
      .setStreamHandler(StatusStreamHandler(statusObserver: { [weak self] sink in
        self?.statusSink = sink
      }))
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "dataDir":
      result(FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.com.dayanvpn.client"
      )?.path)
    case "isRunning":
      loadManager { manager, error in
        if let error = error { result(FlutterError(code: "vpn_error", message: error.localizedDescription, details: nil)); return }
        let running = manager?.connection.status == .connected || manager?.connection.status == .connecting
        result(running)
      }
    case "startCore":
      guard let dir = dataDir() else {
        result("the iOS App Group is unavailable"); return
      }
      let args = call.arguments as? [String: Any]
      let on = args?["on"] as? Bool ?? false
      var startError: NSError?
      MobileStart(dir as NSString, on, &startError)
      if let startError = startError {
        result(startError.localizedDescription)
      } else {
        result(nil)
      }
    case "dashboardAddress":
      result(MobileDashboardAddress())
    case "setOn":
      guard let on = (call.arguments as? [String: Any])?["on"] as? Bool else {
        result(FlutterError(code: "bad_arguments", message: "on is required", details: nil)); return
      }
      setOn(on, result: result)
    case "setTimeZone":
      guard let args = call.arguments as? [String: Any],
            let name = args["name"] as? String,
            let offset = args["offsetSeconds"] as? Int else {
        result(FlutterError(code: "bad_arguments", message: "name and offsetSeconds are required", details: nil)); return
      }
      MobileSetTimeZone(name, Int32(offset))
      result(nil)
    case "networkChanged":
      let connected = (call.arguments as? [String: Any])?["connected"] as? Bool ?? false
      MobileNetworkChanged(connected)
      result(nil)
    case "tunConfig":
      guard let mtu = (call.arguments as? [String: Any])?["mtu"] as? Int else {
        result(FlutterError(code: "bad_arguments", message: "mtu is required", details: nil)); return
      }
      var tunError: NSError?
      let path = MobileTunConfig(Int32(mtu), &tunError)
      if let tunError = tunError { result(tunError.localizedDescription) } else { result(path) }
    case "stopTun":
      MobilePacketStop()
      MobileStopTun()
      result(nil)
    case "openUrl":
      guard let url = (call.arguments as? [String: Any])?["url"] as? String,
            let parsed = URL(string: url) else { result(false); return }
      UIApplication.shared.open(parsed) { result($0) }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func dataDir() -> String? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.dayanvpn.client")?.path
  }

  private func setOn(_ on: Bool, result: @escaping FlutterResult) {
    loadManager { [weak self] manager, error in
      if let error = error { result(FlutterError(code: "vpn_error", message: error.localizedDescription, details: nil)); return }
      guard let manager = manager else { result(FlutterError(code: "vpn_error", message: "VPN manager unavailable", details: nil)); return }
      if on {
        if let dir = self?.dataDir() {
          var startError: NSError?
          MobileStart(dir as NSString, true, &startError)
          if let startError = startError {
            result(FlutterError(code: "core_error", message: startError.localizedDescription, details: nil)); return
          }
        }
        do {
          try manager.connection.startVPNTunnel()
          result(nil)
        } catch {
          result(FlutterError(code: "vpn_error", message: error.localizedDescription, details: nil))
        }
      } else {
        manager.connection.stopVPNTunnel()
        MobileSetOn(false)
        result(nil)
      }
    }
  }

  private func loadManager(_ completion: @escaping (NETunnelProviderManager?, Error?) -> Void) {
    NETunnelProviderManager.loadAllFromPreferences { managers, error in
      if let error = error { DispatchQueue.main.async { completion(nil, error) }; return }
      if let existing = managers?.first(where: {
        ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == "com.dayanvpn.client.PacketTunnel"
      }) {
        self.vpnManager = existing
        DispatchQueue.main.async { completion(existing, nil) }
        return
      }
      let manager = NETunnelProviderManager()
      let protocolConfiguration = NETunnelProviderProtocol()
      protocolConfiguration.providerBundleIdentifier = "com.dayanvpn.client.PacketTunnel"
      protocolConfiguration.serverAddress = "DayanVPN"
      protocolConfiguration.providerConfiguration = [
        "dataDir": self.dataDir() as Any
      ]
      manager.protocolConfiguration = protocolConfiguration
      manager.localizedDescription = "DayanVPN"
      manager.isEnabled = true
      manager.saveToPreferences { error in
        DispatchQueue.main.async {
          if let error = error { completion(nil, error); return }
          self.vpnManager = manager
          completion(manager, nil)
        }
      }
    }
  }

  override func applicationDidEnterBackground(_ application: UIApplication) {
    super.applicationDidEnterBackground(application)
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    super.applicationDidBecomeActive(application)
  }
}

private final class StatusStreamHandler: NSObject, FlutterStreamHandler {
  private let statusObserver: (FlutterEventSink?) -> Void
  init(statusObserver: @escaping (FlutterEventSink?) -> Void) { self.statusObserver = statusObserver }
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    statusObserver(events)
    NETunnelProviderManager.loadAllFromPreferences { managers, _ in
      let manager = managers?.first
      events(statusName(manager?.connection.status ?? .invalid))
    }
    return nil
  }
  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    statusObserver(nil)
    return nil
  }
}

private func statusName(_ status: NEVPNStatus) -> String {
  switch status {
  case .connected: return "connected"
  case .connecting: return "connecting"
  case .reasserting: return "reasserting"
  case .disconnecting: return "disconnecting"
  case .disconnected: return "disconnected"
  case .invalid: return "invalid"
  @unknown default: return "invalid"
  }
}
