import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // 遵循 macOS 原生桌面慣例：若正連著安全帽或導航中，關閉視窗僅收至背景保活；無任務時允許關閉退出
    return !(MacDesktopController.shared?.hasLiveSession ?? false)
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      MacDesktopController.shared?.showMainWindow()
    }
    return true
  }

  override func applicationWillTerminate(_ notification: Notification) {
    MacDesktopController.shared?.prepareForTermination()
    super.applicationWillTerminate(notification)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
