import Flutter
import ImageIO
import LocalAuthentication
import Network
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var cloudPush: CloudPushBridge?
  private var workspaceFiles: WorkspaceFileExport?
  private var appearanceColors: AppearanceColorPicker?
  private var chatPhotoChannel: FlutterMethodChannel?
  private var accessibilityChannel: FlutterMethodChannel?
  private var historyTransferChannel: FlutterMethodChannel?
  private var linkChannel: FlutterMethodChannel?
  private let archiveAuthorization = ArchiveDeviceAuthorization()
  private let historyPathMonitor = NWPathMonitor()
  private var historyNetworkPath: NWPath?
  private var historyNetworkEpoch = UUID().uuidString
  private var transparencyObserver: NSObjectProtocol?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    do {
      var support = try FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask,
        appropriateFor: nil, create: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try support.setResourceValues(values)
      try FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: support.path)
    } catch {
      // Do not silently start persistent storage without its backup/protection policy.
      return false
    }
    cloudPush = CloudPushBridge()
    historyPathMonitor.pathUpdateHandler = { [weak self] path in
      DispatchQueue.main.async {
        self?.historyNetworkPath = path
        self?.historyNetworkEpoch = UUID().uuidString
      }
    }
    historyPathMonitor.start(queue: DispatchQueue(label: "dev.waken.bridge_mobile.history_network"))
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    cloudPush?.bind(engineBridge.applicationRegistrar.messenger())
    workspaceFiles = WorkspaceFileExport(engineBridge.applicationRegistrar.messenger())
    appearanceColors = AppearanceColorPicker(engineBridge.applicationRegistrar.messenger())
    let links = FlutterMethodChannel(name: "dev.waken.bridge_mobile/links",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    linkChannel = links
    links.setMethodCallHandler { call, result in
      guard call.method == "open" else { result(FlutterMethodNotImplemented); return }
      guard let args = call.arguments as? [String: Any], let raw = args["url"] as? String,
        let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
        ["https", "http"].contains(scheme), let host = url.host, !host.isEmpty else {
        result(false); return
      }
      UIApplication.shared.open(url, options: [:]) { result($0) }
    }
    let history = FlutterMethodChannel(
      name: "dev.waken.bridge_mobile/history_transfer",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    historyTransferChannel = history
    history.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      if call.method == "authorizeArchive" {
        let args = call.arguments as? [String: Any]
        self.archiveAuthorization.authorize(reason: args?["reason"] as? String ?? "Verify with your device screen lock", result: result)
        return
      }
      if call.method == "cancelArchiveAuthorization" { self.archiveAuthorization.cancel(); result(nil); return }
      if call.method == "archiveAuthenticationAvailable" {
        result(LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)); return
      }
      guard call.method == "conditions" else { result(FlutterMethodNotImplemented); return }
      let path = self.historyNetworkPath
      let reachable = path?.status == .satisfied
      var value: [String: Any] = [
        "available": reachable,
        "unmetered": reachable && path?.isExpensive == false && path?.isConstrained == false,
        "epoch": self.historyNetworkEpoch
      ]
      if let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
        appropriateFor: nil, create: false),
        let storage = try? FileManager.default.attributesOfFileSystem(forPath: support.path),
        let available = storage[.systemFreeSize] as? NSNumber {
        value["freeBytes"] = available.int64Value
      }
      result(value)
    }
    let chatPhotos = FlutterMethodChannel(
      name: "dev.waken.bridge_mobile/chat_photos",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    chatPhotoChannel = chatPhotos
    chatPhotos.setMethodCallHandler { call, result in
      guard call.method == "jpeg" else { result(FlutterMethodNotImplemented); return }
      guard let args = call.arguments as? [String: Any],
            let bytes = args["bytes"] as? FlutterStandardTypedData,
            !bytes.data.isEmpty, bytes.data.count <= 20 * 1024 * 1024,
            let maxEdge = args["maxEdge"] as? Int, (1...2560).contains(maxEdge) else {
        result(nil)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let converted = chatPhotoJpeg(bytes.data, maxEdge: maxEdge)
        DispatchQueue.main.async { result(converted.map { FlutterStandardTypedData(bytes: $0) }) }
      }
    }
    engineBridge.applicationRegistrar.register(
      BridgeGlassViewFactory(), withId: "dev.waken.bridge_mobile/liquid_glass")
    let channel = FlutterMethodChannel(
      name: "dev.waken.bridge_mobile/accessibility",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    accessibilityChannel = channel
    channel.setMethodCallHandler { call, result in
      if call.method == "reduceTransparency" {
        result(UIAccessibility.isReduceTransparencyEnabled)
      } else if call.method == "supportsLiquidGlass" {
        result(BridgeGlassViewFactory.supported)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    if let observer = transparencyObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    transparencyObserver = NotificationCenter.default.addObserver(
      forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      self?.accessibilityChannel?.invokeMethod("changed", arguments: nil)
    }
  }

  deinit {
    if let observer = transparencyObserver {
      NotificationCenter.default.removeObserver(observer)
    }
  }

  override func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    cloudPush?.registered(deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    cloudPush?.failedRegistration()
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }
}

private final class ArchiveDeviceAuthorization {
  private var context: LAContext?
  private var reply: FlutterResult?
  private var approved = false
  private var observers: [NSObjectProtocol] = []

  init() {
    for event in [UIApplication.didEnterBackgroundNotification, UIScene.didEnterBackgroundNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in self?.cancel() })
    }
    for event in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in self?.completeIfActive() })
    }
  }

  func authorize(reason: String, result: @escaping FlutterResult) {
    cancel()
    let request = LAContext()
    guard request.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
      result(FlutterError(code: "screen_lock_unavailable", message: "Set up a system screen lock first", details: nil)); return
    }
    context = request
    reply = result
    request.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self, weak request] success, _ in
      DispatchQueue.main.async {
        guard let self, let request, self.context === request else { return }
        guard success else { self.cancel(); return }
        self.approved = true
        self.completeIfActive()
      }
    }
  }

  private func completeIfActive() {
    guard approved, UIApplication.shared.applicationState == .active else { return }
    let result = reply
    reply = nil
    context?.invalidate()
    context = nil
    approved = false
    result?("authorized")
  }

  func cancel() {
    let result = reply
    reply = nil
    context?.invalidate()
    context = nil
    approved = false
    result?("cancelled")
  }
  deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
}

private func chatPhotoJpeg(_ data: Data, maxEdge: Int) -> Data? {
  let options = [
    kCGImageSourceCreateThumbnailFromImageAlways: true,
    kCGImageSourceCreateThumbnailWithTransform: true,
    kCGImageSourceThumbnailMaxPixelSize: maxEdge,
  ] as CFDictionary
  guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
        let context = CGContext(
          data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
  let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
  context.setFillColor(gray: 1, alpha: 1)
  context.fill(rect)
  context.draw(image, in: rect)
  let encoded = NSMutableData()
  guard let rendered = context.makeImage(),
        let destination = CGImageDestinationCreateWithData(
          encoded, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
  CGImageDestinationAddImage(destination, rendered,
    [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
  return CGImageDestinationFinalize(destination) ? encoded as Data : nil
}

private final class AppearanceColorPicker: NSObject, UIColorPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
  private let channel: FlutterMethodChannel
  private var pending: FlutterResult?
  private var selected: String?

  init(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "dev.waken.bridge_mobile/appearance_color", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "choose" else { result(FlutterMethodNotImplemented); return }
      guard let self else { result(nil); return }
      guard self.pending == nil else {
        result(FlutterError(code: "busy", message: "A color picker is already open", details: nil)); return
      }
      guard let args = call.arguments as? [String: Any], let raw = args["color"] as? String,
        raw.range(of: "^#[a-fA-F0-9]{6}$", options: .regularExpression) != nil,
        let rgb = UInt32(raw.dropFirst(), radix: 16) else {
        result(FlutterError(code: "invalid_color", message: "Expected a six-digit RGB color", details: nil)); return
      }
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      guard var presenter = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController else {
        result(FlutterError(code: "unavailable", message: "No active window", details: nil)); return
      }
      while let presented = presenter.presentedViewController { presenter = presented }
      let picker = UIColorPickerViewController()
      picker.supportsAlpha = false
      picker.selectedColor = UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
        green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
      picker.delegate = self
      picker.presentationController?.delegate = self
      self.selected = raw
      self.pending = result
      presenter.present(picker, animated: true)
    }
  }

  func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return }
    let value = String(format: "#%02x%02x%02x", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    selected = value
    channel.invokeMethod("changed", arguments: value)
  }
  func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) { finish() }
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish() }
  private func finish() {
    let reply = pending; pending = nil
    reply?(selected); selected = nil
  }
}

private final class WorkspaceFileExport: NSObject, UIDocumentPickerDelegate {
  private let channel: FlutterMethodChannel
  private var pending: FlutterResult?

  init(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "dev.waken.bridge_mobile/files", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "save" else { result(FlutterMethodNotImplemented); return }
      guard let self else { result(false); return }
      guard self.pending == nil else { result(FlutterError(code: "busy", message: "A save dialog is already open", details: nil)); return }
      guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
        result(FlutterError(code: "invalid_file", message: "Missing download", details: nil)); return
      }
      let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
      guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
            file.path.hasPrefix(support.appendingPathComponent("downloads").resolvingSymlinksInPath().path + "/"),
            file.deletingLastPathComponent().lastPathComponent == "ready",
            file.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
            (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
        result(FlutterError(code: "invalid_file", message: "Only completed workspace downloads can be exported", details: nil)); return
      }
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      guard var presenter = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController else {
        result(FlutterError(code: "unavailable", message: "No active window", details: nil)); return
      }
      while let presented = presenter.presentedViewController { presenter = presented }
      let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
      picker.delegate = self
      self.pending = result
      presenter.present(picker, animated: true)
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    let result = pending; pending = nil; result?(!urls.isEmpty)
  }
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let result = pending; pending = nil; result?(false)
  }
}
