import Cocoa
import Darwin
import FlutterMacOS
import UniformTypeIdentifiers

/// macOS 桌面執行期管理器：
/// 1. 原生電源管理：導航／專注騎乘防螢幕休眠（idleDisplaySleepDisabled），BLE 連線／錄製防 App Nap 凍結。
/// 2. 視窗外觀同步：依 App 內淺色／深色／依系統即時同步原生標題列、底色與動態副標題。
/// 3. 系統選單列狀態圖示（NSStatusItem）＋ Dock 緊急警報徽章與提醒。
/// 4. 原生 NSSavePanel 檔案另存（支援 GPX 軌跡與診斷報告直接存檔並在 Finder 顯示）。
final class MacDesktopController: NSObject, NSWindowDelegate {
  static weak var shared: MacDesktopController?

  private weak var window: NSWindow?
  private let channel: FlutterMethodChannel

  private var keepScreenOnActivity: NSObjectProtocol?
  private var antiAppNapActivity: NSObjectProtocol?
  private var isLiveSessionActive = false
  private var isUrgentAlarm = false
  private var allowCloseToTerminate = false
  private var displayRequested = false
  private var sleeping = false
  private var lastSymbol: String?

  private var statusItem: NSStatusItem?
  private var statusBleItem: NSMenuItem?
  private var statusNavItem: NSMenuItem?
  private var statusDismissItem: NSMenuItem?

  init(window: NSWindow, channel: FlutterMethodChannel) {
    self.window = window
    self.channel = channel
    super.init()
    Self.shared = self
    window.delegate = self
    setupMenuBarExtra()
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(self, selector: #selector(powerChanged(_:)), name: NSWorkspace.willSleepNotification, object: nil)
    center.addObserver(self, selector: #selector(powerChanged(_:)), name: NSWorkspace.didWakeNotification, object: nil)
  }

  @objc private func powerChanged(_ note: Notification) {
    guard !allowCloseToTerminate else { return }
    let next = note.name == NSWorkspace.willSleepNotification
    guard sleeping != next else { return }
    sleeping = next
    if sleeping { MacLanBonjourDiscovery.shared.stopDiscovery() }
    reconcilePower()
    channel.invokeMethod("onMacSleepChanged", arguments: sleeping)
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    reconcilePower()
  }

  deinit {
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    releaseAllActivities()
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
    }
  }

  var isKeepScreenOnActive: Bool { keepScreenOnActivity != nil }
  var isAntiAppNapActive: Bool { antiAppNapActivity != nil }
  var hasLiveSession: Bool { isLiveSessionActive }

  func releaseAllActivities() {
    if let token = keepScreenOnActivity {
      ProcessInfo.processInfo.endActivity(token)
      keepScreenOnActivity = nil
    }
    if let token = antiAppNapActivity {
      ProcessInfo.processInfo.endActivity(token)
      antiAppNapActivity = nil
    }
  }

  func prepareForTermination() {
    allowCloseToTerminate = true
    MacLanBonjourDiscovery.shared.stopDiscovery()
    releaseAllActivities()
    NSApp.dockTile.badgeLabel = nil
  }

  func showMainWindow() {
    DispatchQueue.main.async { [weak self] in
      guard let window = self?.window else { return }
      NSApp.activate(ignoringOtherApps: true)
      if window.isMiniaturized {
        window.deminiaturize(nil)
      }
      window.makeKeyAndOrderFront(nil)
    }
  }

  func setKeepScreenOn(_ enabled: Bool) {
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.allowCloseToTerminate else { return }
      self.displayRequested = enabled
      self.reconcilePower()
    }
  }

  private func reconcilePower() {
    guard !sleeping, !allowCloseToTerminate else {
      releaseAllActivities()
      return
    }
    if displayRequested && window?.occlusionState.contains(.visible) == true {
      if keepScreenOnActivity == nil {
        keepScreenOnActivity = ProcessInfo.processInfo.beginActivity(
          options: [.idleDisplaySleepDisabled, .userInitiatedAllowingIdleSystemSleep],
          reason: "智慧安全帽導航或專注騎乘畫面顯示中")
      }
    } else if let token = keepScreenOnActivity {
      ProcessInfo.processInfo.endActivity(token)
      keepScreenOnActivity = nil
    }
    if isLiveSessionActive {
      if antiAppNapActivity == nil {
        antiAppNapActivity = ProcessInfo.processInfo.beginActivity(
          options: [.userInitiatedAllowingIdleSystemSleep],
          reason: "維持藍牙安全帽連線與導航心跳")
      }
    } else if let token = antiAppNapActivity {
      ProcessInfo.processInfo.endActivity(token)
      antiAppNapActivity = nil
    }
  }

  func setWindowAppearance(_ mode: String) {
    DispatchQueue.main.async { [weak self] in
      guard let window = self?.window else { return }
      let appearance: NSAppearance?
      let effectiveDark: Bool
      switch mode {
      case "dark":
        appearance = NSAppearance(named: .darkAqua)
        effectiveDark = true
      case "light":
        appearance = NSAppearance(named: .aqua)
        effectiveDark = false
      default:
        appearance = nil
        let match = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        effectiveDark = (match == .darkAqua)
      }
      NSApp.appearance = appearance
      window.appearance = appearance
      window.backgroundColor = effectiveDark
        ? NSColor(calibratedRed: 8.0 / 255.0, green: 13.0 / 255.0, blue: 26.0 / 255.0, alpha: 1.0)
        : NSColor(calibratedRed: 246.0 / 255.0, green: 248.0 / 255.0, blue: 252.0 / 255.0, alpha: 1.0)
    }
  }

  func updateDesktopStatus(args: [String: Any]) {
    let subtitle = (args["subtitle"] as? String) ?? ""
    let bleSummary = (args["bleSummary"] as? String) ?? "尚未連線"
    let navSummary = (args["navSummary"] as? String) ?? "待命監控"
    let urgent = (args["isUrgentAlarm"] as? Bool) ?? false
    let liveActive = (args["isLiveSessionActive"] as? Bool) ?? false

    DispatchQueue.main.async { [weak self] in
      guard let self, !self.allowCloseToTerminate else { return }
      if self.isLiveSessionActive != liveActive {
        self.isLiveSessionActive = liveActive
        self.reconcilePower()
      }
      if #available(macOS 11.0, *), let window = self.window, window.subtitle != subtitle {
        window.subtitle = subtitle
      }
      let ble = "藍牙：\(bleSummary)"
      let nav = "狀態：\(navSummary)"
      if self.statusBleItem?.title != ble { self.statusBleItem?.title = ble }
      if self.statusNavItem?.title != nav { self.statusNavItem?.title = nav }
      self.statusDismissItem?.isEnabled = urgent || liveActive

      if let button = self.statusItem?.button {
        let symbolName = urgent
          ? "exclamationmark.triangle.fill"
          : (liveActive ? "location.north.circle.fill" : "shield.lefthalf.filled")
        if self.lastSymbol != symbolName, let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "智慧安全帽 HUD") {
          self.lastSymbol = symbolName
          img.isTemplate = !urgent
          button.image = img
          button.contentTintColor = urgent ? .systemRed : nil
        }
        button.toolTip = subtitle.isEmpty ? "智慧安全帽 HUD" : "智慧安全帽 HUD — \(subtitle)"
      }

      let becameUrgent = urgent && !self.isUrgentAlarm
      self.isUrgentAlarm = urgent
      NSApp.dockTile.badgeLabel = urgent ? "!" : nil
      if becameUrgent {
        NSApp.requestUserAttention(.criticalRequest)
      }
    }
  }

  func saveTextFile(args: [String: Any], result: @escaping FlutterResult) {
    let suggestedName = (args["suggestedName"] as? String) ?? "export.txt"
    let content = (args["content"] as? String) ?? ""
    let ext = (args["allowedExtension"] as? String) ?? "txt"
    let revealInFinder = (args["revealInFinder"] as? Bool) ?? true

    DispatchQueue.main.async { [weak self] in
      let panel = NSSavePanel()
      panel.nameFieldStringValue = suggestedName
      panel.canCreateDirectories = true
      panel.isExtensionHidden = false
      panel.title = "另存檔案"
      if let utType = UTType(filenameExtension: ext) {
        panel.allowedContentTypes = [utType]
      }

      let finishSave: (NSApplication.ModalResponse) -> Void = { response in
        guard response == .OK, let url = panel.url else {
          result(nil)
          return
        }
        do {
          try content.write(to: url, atomically: true, encoding: .utf8)
          if revealInFinder {
            NSWorkspace.shared.activateFileViewerSelecting([url])
          }
          result(url.path)
        } catch {
          result(FlutterError(
            code: "save_failed",
            message: error.localizedDescription,
            details: nil
          ))
        }
      }

      if let window = self?.window {
        panel.beginSheetModal(for: window, completionHandler: finishSave)
      } else {
        finishSave(panel.runModal())
      }
    }
  }

  // MARK: - NSWindowDelegate（連線或導航中按紅叉改縮小隱藏，不誤殺 BLE 連線）
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if allowCloseToTerminate || !isLiveSessionActive {
      return true
    }
    sender.orderOut(nil)
    return false
  }

  // MARK: - 系統選單列（Menu Bar Extra）
  private func setupMenuBarExtra() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = item.button,
       let img = NSImage(systemSymbolName: "shield.lefthalf.filled", accessibilityDescription: "智慧安全帽 HUD") {
      img.isTemplate = true
      button.image = img
      button.toolTip = "智慧安全帽 HUD"
    }

    let menu = NSMenu()
    let titleItem = NSMenuItem(title: "智慧安全帽 HUD", action: nil, keyEquivalent: "")
    titleItem.isEnabled = false
    menu.addItem(titleItem)

    let bleItem = NSMenuItem(title: "藍牙：待命中", action: nil, keyEquivalent: "")
    bleItem.isEnabled = false
    menu.addItem(bleItem)

    let navItem = NSMenuItem(title: "狀態：待命監控", action: nil, keyEquivalent: "")
    navItem.isEnabled = false
    menu.addItem(navItem)

    menu.addItem(NSMenuItem.separator())

    let showItem = NSMenuItem(title: "顯示主視窗", action: #selector(handleShowWindow), keyEquivalent: "")
    showItem.target = self
    menu.addItem(showItem)

    let cycleMapItem = NSMenuItem(title: "切換地圖引擎（Google / Apple）", action: #selector(handleCycleMap), keyEquivalent: "")
    cycleMapItem.target = self
    menu.addItem(cycleMapItem)

    let scanItem = NSMenuItem(title: "搜尋並連線安全帽", action: #selector(handleScanHelmet), keyEquivalent: "")
    scanItem.target = self
    menu.addItem(scanItem)

    let dismissItem = NSMenuItem(title: "解除全部安全帽警報", action: #selector(handleDismissAlarm), keyEquivalent: "")
    dismissItem.target = self
    menu.addItem(dismissItem)

    menu.addItem(NSMenuItem.separator())

    let quitItem = NSMenuItem(title: "結束智慧安全帽 HUD", action: #selector(handleQuitApp), keyEquivalent: "q")
    quitItem.target = self
    menu.addItem(quitItem)

    item.menu = menu
    self.statusItem = item
    self.statusBleItem = bleItem
    self.statusNavItem = navItem
    self.statusDismissItem = dismissItem
  }

  @objc private func handleShowWindow() {
    showMainWindow()
  }

  @objc private func handleCycleMap() {
    showMainWindow()
    channel.invokeMethod("onMacMenuAction", arguments: "cycleMapEngine")
  }

  @objc private func handleScanHelmet() {
    showMainWindow()
    channel.invokeMethod("onMacMenuAction", arguments: "scanHelmet")
  }

  @objc private func handleDismissAlarm() {
    channel.invokeMethod("onMacMenuAction", arguments: "dismissAlarm")
  }

  @objc private func handleQuitApp() {
    prepareForTermination()
    NSApp.terminate(nil)
  }
}

class MainFlutterWindow: NSWindow {
  private static let nativeSessionChannel = "tw.smarthelmet.hud/native_session"
  private var desktopController: MacDesktopController?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    self.title = "智慧安全帽 HUD"
    self.tabbingMode = .disallowed
    self.titlebarAppearsTransparent = true
    self.collectionBehavior.insert(.fullScreenPrimary)
    self.contentMinSize = NSSize(width: 760, height: 540)

    let visibleSize = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1360, height: 860)
    self.setContentSize(NSSize(
      width: min(1320, max(760, visibleSize.width - 72)),
      height: min(840, max(540, visibleSize.height - 72))
    ))
    self.center()
    self.setFrameAutosaveName("SmartHelmetMainWindow")

    RegisterGeneratedPlugins(registry: flutterViewController)

    // 註冊 macOS 原生雙地圖引擎（Apple MapKit MKMapView + Google Maps JS API WKWebView）
    let messenger = flutterViewController.engine.binaryMessenger
    MacAppleMapKitServiceBridge.register(with: messenger)
    MacLanBonjourDiscovery.shared.register(with: messenger)

    let appleMapRegistrar = flutterViewController.registrar(forPlugin: "MacAppleMapPlugin")
    appleMapRegistrar.register(
      MacAppleMapViewFactory(messenger: messenger),
      withId: "tw.smarthelmet.hud/apple_map_view"
    )

    let googleMapRegistrar = flutterViewController.registrar(forPlugin: "MacGoogleMapPlugin")
    googleMapRegistrar.register(
      MacGoogleMapViewFactory(messenger: messenger),
      withId: "tw.smarthelmet.hud/macos_google_map_view"
    )

    // 註冊 macOS 原生能力、防休眠、標題列外觀、系統狀態列與 NSSavePanel 通道
    let sessionChannel = FlutterMethodChannel(
      name: Self.nativeSessionChannel,
      binaryMessenger: messenger
    )
    let controller = MacDesktopController(window: self, channel: sessionChannel)
    self.desktopController = controller

    sessionChannel.setMethodCallHandler { [weak controller] call, result in
      guard let controller else {
        result(false)
        return
      }
      switch call.method {
      case "getCapabilities":
        result([
          "platform": "macos",
          "foregroundServiceSupported": false,
          "liveActivitiesSupported": false,
          "nativeMapsConfigured": !MacGoogleMapContainerView.bundledGoogleApiKey().isEmpty,
          "appleMapsSupported": true,
          "keepScreenOnSupported": true,
          "menuBarExtraEnabled": true,
          "savePanelSupported": true,
        ])
      case "setKeepScreenOn":
        let enabled = (call.arguments as? Bool) ?? false
        controller.setKeepScreenOn(enabled)
        result(true)
      case "setMacWindowAppearance":
        let mode = (call.arguments as? String) ?? "system"
        controller.setWindowAppearance(mode)
        result(true)
      case "updateMacDesktopStatus":
        if let args = call.arguments as? [String: Any] {
          controller.updateDesktopStatus(args: args)
        }
        result(true)
      case "saveTextFile":
        if let args = call.arguments as? [String: Any] {
          controller.saveTextFile(args: args, result: result)
        } else {
          result(nil)
        }
      case "getMacRuntimeStatus":
        result([
          "keepScreenOn": controller.isKeepScreenOnActive,
          "antiAppNap": controller.isAntiAppNapActive,
          "menuBarExtra": true,
        ])
      case "stopSession":
        controller.setKeepScreenOn(false)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}

/// macOS 原生 Bonjour 區網自動發現橋接（_smarthelmet._tcp.）
/// 與 iOS Bonjour / Android NsdManager 互通，支援免額外權限憑證自動探索並建立 v2 加密連線。
final class MacLanBonjourDiscovery: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
  static let shared = MacLanBonjourDiscovery()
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
      let platform = (args["platform"] as? String) ?? "macos"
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
