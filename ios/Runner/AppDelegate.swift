import Flutter
import QuickLook
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PrzesylQuickLook") {
      let channel = FlutterMethodChannel(name: "przesyl/quicklook", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "preview",
              let args = call.arguments as? [String: Any],
              let path = args["path"] as? String else {
          result(FlutterMethodNotImplemented)
          return
        }
        result(QuickLookPresenter.shared.present(path: path))
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PrzesylPasteboard") {
      let channel = FlutterMethodChannel(name: "przesyl/pasteboard", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
          result(FlutterMethodNotImplemented)
          return
        }
        switch call.method {
        case "copyImage":
          if let image = UIImage(contentsOfFile: path) {
            UIPasteboard.general.image = image
            result(true)
          } else {
            result(false)
          }
        case "copyFile":
          let url = URL(fileURLWithPath: path)
          let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
          // Schowek iPhone'a trzyma dane w pamięci: duże pliki pomijamy.
          guard size <= 100 * 1024 * 1024, let data = try? Data(contentsOf: url) else {
            result(false)
            return
          }
          let type = UTType(filenameExtension: url.pathExtension) ?? .data
          UIPasteboard.general.setItems([[type.identifier: data]])
          result(true)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PrzesylIncomingFiles") {
      IncomingFiles.shared.attach(registrar: registrar)
    }
  }
}

/// Pliki udostępnione do Przesyła z innych aplikacji („Udostępnij” →
/// Przesył, „Otwórz w…”). iOS podaje adres pliku; kopiujemy go do
/// własnego folderu aplikacji i przekazujemy ścieżkę do Darta.
final class IncomingFiles: NSObject, FlutterSceneLifeCycleDelegate {
  static let shared = IncomingFiles()
  private var channel: FlutterMethodChannel?
  private var pending: [String] = []

  func attach(registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "przesyl/incoming", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "takePending" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(self?.pending ?? [])
      self?.pending.removeAll()
    }
    self.channel = channel
    registrar.addSceneDelegate(self)
  }

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
             options connectionOptions: UIScene.ConnectionOptions?) -> Bool {
    guard let contexts = connectionOptions?.urlContexts, !contexts.isEmpty else { return false }
    return handle(contexts)
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    return handle(URLContexts)
  }

  private func handle(_ contexts: Set<UIOpenURLContext>) -> Bool {
    let paths = contexts.compactMap { copyIn($0.url) }
    guard !paths.isEmpty else { return false }
    pending.append(contentsOf: paths)
    // Aplikacja już działa: Dart odbierze pliki od razu.
    channel?.invokeMethod("filesShared", arguments: nil)
    return true
  }

  private func copyIn(_ url: URL) -> String? {
    guard url.isFileURL else { return nil }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let fm = FileManager.default
    guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      return nil
    }
    let dir = support
      .appendingPathComponent("przesyl-udostepnione", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      let target = dir.appendingPathComponent(url.lastPathComponent)
      try fm.copyItem(at: url, to: target)
      // Kopie z „Otwórz w…” trafiają też do Documents/Inbox: sprzątamy je.
      if url.path.contains("/Documents/Inbox/") { try? fm.removeItem(at: url) }
      return target.path
    } catch {
      return nil
    }
  }
}

/// Systemowy podgląd Apple (Quick Look): PDF, Word, Excel, PowerPoint,
/// Pages, Numbers, Keynote, zdjęcia, wideo, tekst i wiele innych.
final class QuickLookPresenter: NSObject, QLPreviewControllerDataSource {
  static let shared = QuickLookPresenter()
  private var url: URL?

  func present(path: String) -> Bool {
    let fileUrl = URL(fileURLWithPath: path)
    guard QLPreviewController.canPreview(fileUrl as QLPreviewItem),
          let top = QuickLookPresenter.topViewController() else {
      return false
    }
    url = fileUrl
    let controller = QLPreviewController()
    controller.dataSource = self
    top.present(controller, animated: true)
    return true
  }

  func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
    return url == nil ? 0 : 1
  }

  func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
    return url! as QLPreviewItem
  }

  static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = scenes.flatMap { $0.windows }
    let window = windows.first { $0.isKeyWindow } ?? windows.first
    var top = window?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }
}
