import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationWillTerminate(_ notification: Notification) {
    // 释放 App 内直接打开的 USB 接口（Mac App Store 版的 ADB / fastboot 连接）
    for window in NSApp.windows {
      (window as? MainFlutterWindow)?.usbTransport?.closeAll()
    }
    super.applicationWillTerminate(notification)
  }
}
