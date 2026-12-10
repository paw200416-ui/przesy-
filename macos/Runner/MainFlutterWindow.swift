import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    PasteboardChannel.register(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}

/// Schowek macOS dla Przesyła: licznik zmian, skopiowane pliki i obrazki.
enum PasteboardChannel {
  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "przesyl/pasteboard", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let pasteboard = NSPasteboard.general
      switch call.method {
      case "changeCount":
        result(pasteboard.changeCount)
      case "files":
        let urls = pasteboard.readObjects(
          forClasses: [NSURL.self],
          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        result(urls.map { $0.path })
      case "image":
        guard let image = NSImage(pasteboard: pasteboard),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
          result(nil)
          return
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Przesyl-wklejone", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Wklejony obraz \(formatter.string(from: Date())).png")
        do {
          try png.write(to: url)
          result(url.path)
        } catch {
          result(nil)
        }
      case "copyFile", "copyImage":
        guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
          result(false)
          return
        }
        pasteboard.clearContents()
        if call.method == "copyImage", let image = NSImage(contentsOfFile: path) {
          result(pasteboard.writeObjects([image]))
        } else {
          result(pasteboard.writeObjects([URL(fileURLWithPath: path) as NSURL]))
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
