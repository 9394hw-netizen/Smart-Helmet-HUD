import Darwin
import Flutter
import UIKit
#if canImport(ActivityKit)
import ActivityKit
#endif

/// iOS 原生背景喚醒協調、背景任務視窗與 Live Activities 控制器 (V4.1)
/// 重要架構修正 (V4.1)：
/// - 不再建立第二個 CBCentralManager，完全避免與 flutter_blue_plus_darwin 內建
///   CBCentralManager (restoreIdentifier = "flutterBluePlusRestoreIdentifier") 產生重複連線或狀態不同步。
/// - 僅檢查系統 launchOptions[.bluetoothCentrals] 並通知 Flutter 層的唯一 BLE 堆疊接手恢復。
final class BackgroundSessionBridge: NSObject {
  static let shared = BackgroundSessionBridge()
  static let channelName = "tw.smarthelmet.hud/native_session"

  private var channel: FlutterMethodChannel?
  private var restoredCentralIds: [String] = []
  private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
  private var sessionActive: Bool = false
  private var lastLiveActivityError: String = ""

  #if canImport(ActivityKit)
  @available(iOS 16.2, *)
  private var currentActivity: Activity<HelmetHudActivityAttributes>? {
    get { _activityBox as? Activity<HelmetHudActivityAttributes> }
    set { _activityBox = newValue }
  }
  private var _activityBox: Any?
  private var pendingUpdate: Task<Void, Never>?
  #endif

  /// 記錄 App 是否由系統背景 CoreBluetooth 事件喚醒（絕不建立額外 CBCentralManager）
  func handleLaunchOptions(_ launchOptions: [UIApplication.LaunchOptionsKey: Any]?) {
    if let ids = launchOptions?[.bluetoothCentrals] as? [String], !ids.isEmpty {
      restoredCentralIds = ids
    }
  }

  func register(with messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    self.channel = ch
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }

    // 冷啟動時清理前次異常退出可能殘留的孤兒動態島，避免未導航時佔用動態島
    endLiveActivity()
    let center = NotificationCenter.default
    center.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
    center.addObserver(self, selector: #selector(returnedToForeground(_:)),
                       name: UIApplication.didBecomeActiveNotification, object: nil)
  }

  @objc private func returnedToForeground(_ notification: Notification) {
    endBackgroundWindow()
  }

  /// App 終止時立即結束動態島、防休眠鎖與背景任務，避免退出後仍佔用系統資源
  func cleanupAllSessionsOnTerminate() {
    NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
    sessionActive = false
    setKeepScreenOn(false)
    endBackgroundWindow()
    endLiveActivity()
  }

  private func setKeepScreenOn(_ enabled: Bool) {
    if Thread.isMainThread {
      UIApplication.shared.isIdleTimerDisabled = enabled
    } else {
      DispatchQueue.main.async {
        UIApplication.shared.isIdleTimerDisabled = enabled
      }
    }
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getCapabilities":
      var laSupported = false
      #if canImport(ActivityKit)
      if #available(iOS 16.2, *) {
        laSupported = ActivityAuthorizationInfo().areActivitiesEnabled
      }
      #endif
      let rawMapsKey = (Bundle.main.object(forInfoDictionaryKey: "GMSApiKey") as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let nativeMapsConfigured = !rawMapsKey.isEmpty
        && !rawMapsKey.contains("$(")
        && rawMapsKey != "YOUR_IOS_GOOGLE_MAPS_API_KEY"
      result([
        "platform": "ios",
        "foregroundServiceSupported": true,
        "liveActivitiesSupported": laSupported,
        "keepScreenOnSupported": true,
        "singleCentralManagerMode": true,
        "nativeMapsConfigured": nativeMapsConfigured,
        "lastLiveActivityError": lastLiveActivityError,
        "restoredCentralIds": restoredCentralIds,
      ])

    case "getIosRuntimeStatus":
      var status: [String: Any] = [
        "backgroundWindow": bgTaskId != .invalid,
        "keepScreenOn": UIApplication.shared.isIdleTimerDisabled,
      ]
      #if canImport(ActivityKit)
      if #available(iOS 16.2, *) {
        let states = Activity<HelmetHudActivityAttributes>.activities.map { $0.activityState }
        if states.contains(.active) {
          status["liveActivity"] = "active"
        } else if states.contains(.stale) {
          status["liveActivity"] = "stale"
        } else {
          status["liveActivity"] = "off"
        }
      }
      #endif
      result(status)

    case "startSession":
      sessionActive = true
      result(true)

    case "updateSession":
      result(sessionActive)

    case "stopSession":
      sessionActive = false
      endBackgroundWindow()
      #if canImport(ActivityKit)
      if #available(iOS 16.2, *), currentActivity != nil { endLiveActivity() }
      #endif
      result(true)

    case "beginBackgroundWindow":
      beginBackgroundWindow()
      result(true)

    case "startLiveActivity":
      let args = call.arguments as? [String: Any] ?? [:]
      let isNavigating = (args["isNavigating"] as? Bool) ?? false
      if !isNavigating {
        // 未導航時絕不佔用動態島，並主動結束殘留實例
        endLiveActivity()
        result([
          "ok": false,
          "error": "",
        ])
        return
      }
      let ok = startOrUpdateLiveActivity(args: args, createIfNeeded: true)
      result([
        "ok": ok,
        "error": lastLiveActivityError,
      ])

    case "updateLiveActivity":
      let args = call.arguments as? [String: Any] ?? [:]
      let isNavigating = (args["isNavigating"] as? Bool) ?? false
      if !isNavigating {
        endLiveActivity()
        result(false)
        return
      }
      let ok = startOrUpdateLiveActivity(args: args, createIfNeeded: false)
      result(ok)

    case "setKeepScreenOn":
      let enabled = (call.arguments as? Bool) ?? false
      setKeepScreenOn(enabled)
      result(true)

    case "endLiveActivity":
      endLiveActivity()
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func beginBackgroundWindow() {
    guard bgTaskId == .invalid else { return }
    bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "SmartHelmetHudSync") { [weak self] in
      self?.endBackgroundWindow()
    }
  }

  private func endBackgroundWindow() {
    if bgTaskId != .invalid {
      UIApplication.shared.endBackgroundTask(bgTaskId)
      bgTaskId = .invalid
    }
  }

  private func startOrUpdateLiveActivity(args: [String: Any], createIfNeeded: Bool) -> Bool {
    #if canImport(ActivityKit)
    if #available(iOS 16.2, *) {
      guard ActivityAuthorizationInfo().areActivitiesEnabled else {
        lastLiveActivityError = "系統設定尚未允許即時動態（Live Activities）"
        return false
      }
      let state = HelmetHudActivityAttributes.ContentState(
        speedText: (args["speedText"] as? String) ?? "--",
        bleStatus: (args["bleStatus"] as? String) ?? "待命",
        navInstruction: (args["navInstruction"] as? String) ?? "",
        turnDistance: (args["turnDistance"] as? String) ?? "",
        alarmState: (args["alarmState"] as? String) ?? "待命監控",
        isNavigating: (args["isNavigating"] as? Bool) ?? false
      )
      // 預留 45 秒新鮮視窗，避免停紅燈或背景省電定位間隔期間動態島頻繁誤跳資料逾時
      let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(45))

      if let existing = currentActivity,
         existing.activityState == .active || existing.activityState == .stale {
        currentActivity = existing
        lastLiveActivityError = ""
        pendingUpdate?.cancel()
        pendingUpdate = Task {
          guard !Task.isCancelled else { return }
          await existing.update(content)
        }
        return true
      }

      currentActivity = nil
      guard createIfNeeded else { return false }
      // 建立新實例前先結束任何系統殘留舊動態島，杜絕雙動態島重複佔用
      let staleActivities = Activity<HelmetHudActivityAttributes>.activities
      for orphan in staleActivities {
        Task {
          await orphan.end(nil, dismissalPolicy: .immediate)
        }
      }
      let attrs = HelmetHudActivityAttributes(
        sessionTitle: (args["title"] as? String) ?? "智慧安全帽 HUD"
      )
      do {
        currentActivity = try Activity<HelmetHudActivityAttributes>.request(
          attributes: attrs,
          content: content,
          pushType: nil
        )
        lastLiveActivityError = ""
        return true
      } catch {
        lastLiveActivityError = error.localizedDescription
        return false
      }
    }
    #endif
    lastLiveActivityError = "此 iOS 版本不支援 ActivityKit Live Activities"
    return false
  }

  private func endLiveActivity() {
    #if canImport(ActivityKit)
    if #available(iOS 16.2, *) {
      pendingUpdate?.cancel()
      pendingUpdate = nil
      var activities = Activity<HelmetHudActivityAttributes>.activities
      if let current = currentActivity, !activities.contains(where: { $0.id == current.id }) {
        activities.append(current)
      }
      currentActivity = nil
      for act in activities {
        Task {
          await act.end(nil, dismissalPolicy: .immediate)
        }
      }
    }
    #endif
  }
}

/// iOS 原生 Bonjour 區網自動發現橋接（_smarthelmet._tcp.）
/// 不需要額外申請 Apple Multicast Entitlement，僅依賴 Info.plist 的 NSBonjourServices 即可與 macOS / Android 自動互連。
final class LanBonjourDiscovery: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
  static let shared = LanBonjourDiscovery()
  static let channelName = "tw.smarthelmet.hud/lan_discovery"
  private static let serviceType = "_smarthelmet._tcp."
  private static let serviceDomain = "local."

  private var channel: FlutterMethodChannel?
  private var publishedService: NetService?
  private var browser: NetServiceBrowser?
  private var resolvingServices: [NetService] = []
  private var activeDeviceId: String = ""
  private var activeRoom: String = ""

  func register(with messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    self.channel = ch
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startDiscovery":
      guard let args = call.arguments as? [String: Any],
            let deviceId = args["deviceId"] as? String,
            let room = args["room"] as? String,
            let port = args["port"] as? Int,
            !deviceId.isEmpty, !room.isEmpty, port > 0, port <= 65535 else {
        result(false)
        return
      }
      let platform = (args["platform"] as? String) ?? "ios"
      DispatchQueue.main.async { [weak self] in
        self?.startDiscovery(deviceId: deviceId, room: room, port: port, platform: platform)
      }
      result(true)

    case "stopDiscovery":
      DispatchQueue.main.async { [weak self] in
        self?.stopDiscovery()
      }
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func startDiscovery(deviceId: String, room: String, port: Int, platform: String) {
    stopDiscovery()
    activeDeviceId = deviceId
    activeRoom = room

    let safePrefix = deviceId
      .replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "", options: .regularExpression)
      .prefix(24)
    let serviceName = "sh-\(safePrefix)-\(room.prefix(6))"
    let service = NetService(
      domain: Self.serviceDomain,
      type: Self.serviceType,
      name: serviceName,
      port: Int32(port)
    )
    let txt: [String: Data] = [
      "id": Data(deviceId.utf8),
      "room": Data(room.utf8),
      "v": Data("2".utf8),
      "pf": Data(platform.utf8),
    ]
    service.setTXTRecord(NetService.data(fromTXTRecord: txt))
    service.delegate = self
    service.publish()
    publishedService = service

    let newBrowser = NetServiceBrowser()
    newBrowser.delegate = self
    newBrowser.searchForServices(ofType: Self.serviceType, inDomain: Self.serviceDomain)
    browser = newBrowser
  }

  func stopDiscovery() {
    browser?.stop()
    browser?.delegate = nil
    browser = nil

    publishedService?.stop()
    publishedService?.delegate = nil
    publishedService = nil

    for svc in resolvingServices {
      svc.stop()
      svc.delegate = nil
    }
    resolvingServices.removeAll()
    activeDeviceId = ""
    activeRoom = ""
  }

  // MARK: - NetServiceBrowserDelegate
  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    guard browser === self.browser, !activeRoom.isEmpty,
          !resolvingServices.contains(where: { $0 === service }) else { return }
    if let pub = publishedService, service.name == pub.name {
      return
    }
    service.delegate = self
    resolvingServices.append(service)
    service.resolve(withTimeout: 8.0)
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
    guard browser === self.browser else { return }
    resolvingServices.removeAll { pending in
      guard pending === service || pending.name == service.name else { return false }
      pending.delegate = nil
      pending.stop()
      return true
    }
  }

  // MARK: - NetServiceDelegate
  func netServiceDidResolveAddress(_ sender: NetService) {
    defer {
      sender.stop()
      sender.delegate = nil
      resolvingServices.removeAll { $0 === sender }
    }
    guard resolvingServices.contains(where: { $0 === sender }),
          !activeRoom.isEmpty, sender.port > 0, sender.port <= 65535 else { return }
    guard let txtData = sender.txtRecordData() else { return }
    let dict = NetService.dictionary(fromTXTRecord: txtData)
    guard let idData = dict["id"],
          let roomData = dict["room"],
          let peerId = String(data: idData, encoding: .utf8),
          let room = String(data: roomData, encoding: .utf8),
          !peerId.isEmpty,
          peerId != activeDeviceId,
          room == activeRoom else {
      return
    }
    guard let host = Self.extractIpv4Address(from: sender.addresses) else { return }
    let port = sender.port
    guard let source = browser else { return }
    DispatchQueue.main.async { [weak self, weak source] in
      guard let self, let source, self.browser === source, self.activeRoom == room else { return }
      self.channel?.invokeMethod("onPeerDiscovered", arguments: [
        "deviceId": peerId,
        "host": host,
        "port": port,
        "room": room,
      ])
    }
  }

  func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
    sender.stop()
    sender.delegate = nil
    resolvingServices.removeAll { $0 === sender }
  }

  private static func extractIpv4Address(from addresses: [Data]?) -> String? {
    guard let addresses else { return nil }
    for data in addresses {
      let host: String? = data.withUnsafeBytes { rawBuf -> String? in
        guard let base = rawBuf.baseAddress else { return nil }
        let sockAddr = base.assumingMemoryBound(to: sockaddr.self).pointee
        guard sockAddr.sa_family == sa_family_t(AF_INET) else { return nil }
        var addrIn = base.assumingMemoryBound(to: sockaddr_in.self).pointee
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addrIn.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
          return nil
        }
        return String(cString: buffer)
      }
      if let ip = host, !ip.isEmpty, ip != "127.0.0.1", !ip.hasPrefix("169.254.") {
        return ip
      }
    }
    return nil
  }
}
