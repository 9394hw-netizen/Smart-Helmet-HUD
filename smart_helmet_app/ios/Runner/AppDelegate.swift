import Flutter
import UIKit
import GoogleMaps

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // 若由系統背景 CoreBluetooth 事件喚醒，立即接手狀態恢復
    BackgroundSessionBridge.shared.handleLaunchOptions(launchOptions)

    // 從未納入 Git 的 Secrets.xcconfig -> Info.plist (GMSApiKey) 安全讀取 Google Maps API Key
    if let apiKey = Bundle.main.object(forInfoDictionaryKey: "GMSApiKey") as? String {
      let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty && !trimmed.contains("$(") && trimmed != "YOUR_IOS_GOOGLE_MAPS_API_KEY" {
        GMSServices.provideAPIKey(trimmed)
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func applicationWillTerminate(_ application: UIApplication) {
    // App 關閉時立即清除任何殘留動態島、背景視窗與 Bonjour 區網廣播，確保不再佔用系統資源
    LanBonjourDiscovery.shared.stopDiscovery()
    BackgroundSessionBridge.shared.cleanupAllSessionsOnTerminate()
    super.applicationWillTerminate(application)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // 註冊 iOS 原生 Apple MapKit 內嵌地圖視圖與免 API Key 地點搜尋／路線規劃服務
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AppleMapPlatformPlugin") {
      let factory = AppleMapViewFactory(messenger: registrar.messenger())
      registrar.register(factory, withId: "tw.smarthelmet.hud/apple_map_view")
      AppleMapKitServiceBridge.register(with: registrar.messenger())
      BackgroundSessionBridge.shared.register(with: registrar.messenger())
      LanBonjourDiscovery.shared.register(with: registrar.messenger())
    }
  }
}
