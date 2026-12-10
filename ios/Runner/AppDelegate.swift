import Flutter
import QuickLook
import UIKit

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
