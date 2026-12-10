import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  // Przesył działa dalej w tle (ikona na pasku menu), gdy okno jest zamknięte.
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  // Kliknięcie ikony w Docku pokazuje ukryte okno.
  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      for window in sender.windows {
        window.makeKeyAndOrderFront(self)
      }
      sender.activate(ignoringOtherApps: true)
    }
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
