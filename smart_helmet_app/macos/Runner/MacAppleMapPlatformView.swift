import Cocoa
import FlutterMacOS
import MapKit

/// macOS 原生 Apple MapKit 服務橋接：提供免 API Key 的台灣繁中地點搜尋 (MKLocalSearch) 與真實道路路線規劃 (MKDirections)
final class MacAppleMapKitServiceBridge {
  static let channelName = "tw.smarthelmet.hud/apple_mapkit_service"

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "searchPlaces":
        guard let args = call.arguments as? [String: Any],
              let query = args["query"] as? String else {
          result([])
          return
        }
        let biasLat = args["lat"] as? Double
        let biasLng = args["lng"] as? Double
        performSearch(query: query, biasLat: biasLat, biasLng: biasLng, result: result)

      case "computeRoute":
        guard let args = call.arguments as? [String: Any],
              let oLat = args["originLat"] as? Double,
              let oLng = args["originLng"] as? Double,
              let dLat = args["destLat"] as? Double,
              let dLng = args["destLng"] as? Double else {
          result(nil)
          return
        }
        performDirections(
          origin: CLLocationCoordinate2D(latitude: oLat, longitude: oLng),
          destination: CLLocationCoordinate2D(latitude: dLat, longitude: dLng),
          result: result
        )

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func performSearch(
    query: String,
    biasLat: Double?,
    biasLng: Double?,
    result: @escaping FlutterResult
  ) {
    let request = MKLocalSearch.Request()
    request.naturalLanguageQuery = query
    if let lat = biasLat, let lng = biasLng {
      request.region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
        latitudinalMeters: 30000,
        longitudinalMeters: 30000
      )
    }
    let search = MKLocalSearch(request: request)
    search.start { response, error in
      guard error == nil, let items = response?.mapItems else {
        result([])
        return
      }
      let mapped: [[String: Any]] = items.prefix(6).enumerated().map { idx, item in
        let coord = item.placemark.coordinate
        let addressParts = [
          item.placemark.administrativeArea,
          item.placemark.locality,
          item.placemark.thoroughfare,
          item.placemark.subThoroughfare,
        ].compactMap { $0 }
        let address = addressParts.isEmpty
          ? (item.placemark.title ?? "")
          : addressParts.joined()
        return [
          "id": "apple_\(idx)_\(Int(coord.latitude * 1e5))_\(Int(coord.longitude * 1e5))",
          "name": item.name ?? query,
          "address": address,
          "lat": coord.latitude,
          "lng": coord.longitude,
        ]
      }
      result(mapped)
    }
  }

  private static func performDirections(
    origin: CLLocationCoordinate2D,
    destination: CLLocationCoordinate2D,
    result: @escaping FlutterResult
  ) {
    let req = MKDirections.Request()
    req.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
    req.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
    req.transportType = .automobile
    req.requestsAlternateRoutes = false

    let directions = MKDirections(request: req)
    directions.calculate { response, error in
      guard error == nil, let route = response?.routes.first else {
        result(nil)
        return
      }

      let overviewCoords = extractPoints(from: route.polyline)
      let stepsPayload: [[String: Any]] = route.steps.compactMap { step in
        let pts = extractPoints(from: step.polyline)
        if pts.isEmpty && step.distance <= 0 { return nil }
        return [
          "instructions": step.instructions,
          "distanceMeters": step.distance,
          "points": pts,
        ]
      }

      result([
        "distanceMeters": route.distance,
        "durationSeconds": Int(route.expectedTravelTime.rounded()),
        "overviewPoints": overviewCoords,
        "steps": stepsPayload,
      ])
    }
  }

  private static func extractPoints(from polyline: MKPolyline) -> [[Double]] {
    let count = polyline.pointCount
    guard count > 0 else { return [] }
    var coords = [CLLocationCoordinate2D](
      repeating: CLLocationCoordinate2D(latitude: 0, longitude: 0),
      count: count
    )
    polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
    return coords.map { [$0.latitude, $0.longitude] }
  }
}

/// macOS 原生 Apple MapKit PlatformView 工廠
final class MacAppleMapViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    return MacAppleMapContainerView(
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }
}

/// macOS 原生 MKMapView 容器：支援深淺色切換、即時路況、衛星混合、左鍵點選導航、右鍵／長按插針與桌機縮放
final class MacAppleMapContainerView: NSView, MKMapViewDelegate, NSGestureRecognizerDelegate {
  private let mapView: MKMapView
  private let channel: FlutterMethodChannel
  private var riderAnnotation: MKPointAnnotation?
  private var destAnnotation: MKPointAnnotation?
  private var pinnedAnnotation: MKPointAnnotation?
  private var routeOverlay: MKPolyline?
  private var lastFollowTime: Date = .distantPast
  private var routeIsVerifiedTwoWheeler: Bool = true
  private var isProgrammaticRegionChange: Bool = false
  private var pendingSingleClickWork: DispatchWorkItem?
  private var lastLeftClickAt: Date = .distantPast

  init(viewId: Int64, args: [String: Any]?, messenger: FlutterBinaryMessenger) {
    self.mapView = MKMapView(frame: .zero)
    self.channel = FlutterMethodChannel(
      name: "tw.smarthelmet.hud/apple_map_\(viewId)",
      binaryMessenger: messenger
    )
    super.init(frame: .zero)

    wantsLayer = true
    mapView.frame = bounds
    mapView.autoresizingMask = [.width, .height]
    mapView.delegate = self
    wantsLocation = (args?["showUserLocation"] as? Bool) ?? false
    mapView.showsCompass = true
    mapView.showsScale = true
    wantsTraffic = (args?["showTraffic"] as? Bool) ?? true
    mapView.mapType = ((args?["isHybrid"] as? Bool) ?? false) ? .hybrid : .standard
    addSubview(mapView)

    let isDark = (args?["isDark"] as? Bool) ?? false
    applyAppearance(isDark: isDark)

    // 左鍵單擊：220ms 延遲過濾雙擊縮放與標記點擊，確保桌機滑鼠單擊規劃路線自然不誤觸
    let leftClick = NSClickGestureRecognizer(target: self, action: #selector(handleLeftClick(_:)))
    leftClick.buttonMask = 0x1
    leftClick.numberOfClicksRequired = 1
    leftClick.delaysPrimaryMouseButtonEvents = false
    leftClick.delegate = self
    mapView.addGestureRecognizer(leftClick)

    // 左鍵雙擊偵測：取消待發出的單擊導航事件，讓 MKMapView 原生雙擊縮放順暢執行
    let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(handleDoubleClick(_:)))
    doubleClick.buttonMask = 0x1
    doubleClick.numberOfClicksRequired = 2
    doubleClick.delaysPrimaryMouseButtonEvents = false
    doubleClick.delegate = self
    mapView.addGestureRecognizer(doubleClick)

    // 右鍵單擊插針選點（macOS 桌機直覺互動）
    let rightClick = NSClickGestureRecognizer(target: self, action: #selector(handleRightClick(_:)))
    rightClick.buttonMask = 0x2
    rightClick.numberOfClicksRequired = 1
    rightClick.delegate = self
    mapView.addGestureRecognizer(rightClick)

    // 觸控板／滑鼠長按也支援插針選點
    let longPress = NSPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
    longPress.minimumPressDuration = 0.55
    longPress.buttonMask = 0x1
    longPress.delegate = self
    mapView.addGestureRecognizer(longPress)

    let initLat = (args?["lat"] as? Double) ?? 25.033964
    let initLng = (args?["lng"] as? Double) ?? 121.564468
    setProgrammaticRegion(
      MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: initLat, longitude: initLng),
        latitudinalMeters: 1600,
        longitudinalMeters: 1600
      ),
      animated: false
    )

    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layout() {
    super.layout()
    mapView.frame = bounds
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    if let window {
      center.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }
    visibilityChanged()
  }

  private var mapVisible: Bool { window?.occlusionState.contains(.visible) == true }

  private var wantsTraffic = false
  private var wantsLocation = false

  @objc private func visibilityChanged() {
    let traffic = mapVisible && wantsTraffic
    let location = mapVisible && wantsLocation
    if mapView.showsTraffic != traffic { mapView.showsTraffic = traffic }
    if mapView.showsUserLocation != location { mapView.showsUserLocation = location }
  }

  deinit {
    NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    pendingSingleClickWork?.cancel()
    mapView.delegate = nil
    channel.setMethodCallHandler(nil)
  }

  private func applyAppearance(isDark: Bool) {
    let name: NSAppearance.Name = isDark ? .darkAqua : .aqua
    mapView.appearance = NSAppearance(named: name)
  }

  private func setProgrammaticRegion(_ region: MKCoordinateRegion, animated: Bool) {
    isProgrammaticRegionChange = true
    mapView.setRegion(region, animated: animated)
    DispatchQueue.main.asyncAfter(deadline: .now() + (animated ? 0.55 : 0.1)) { [weak self] in
      self?.isProgrammaticRegionChange = false
    }
  }

  @objc private func handleDoubleClick(_ recognizer: NSClickGestureRecognizer) {
    pendingSingleClickWork?.cancel()
    pendingSingleClickWork = nil
  }

  @objc private func handleLeftClick(_ recognizer: NSClickGestureRecognizer) {
    guard recognizer.state == .ended else { return }
    let now = Date()
    if now.timeIntervalSince(lastLeftClickAt) < 0.3 {
      pendingSingleClickWork?.cancel()
      pendingSingleClickWork = nil
      lastLeftClickAt = .distantPast
      return
    }
    lastLeftClickAt = now

    let point = recognizer.location(in: mapView)
    if isClickOnAnnotationOrControl(point) { return }
    let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
    guard CLLocationCoordinate2DIsValid(coordinate) else { return }

    pendingSingleClickWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.channel.invokeMethod("onTap", arguments: [
        "lat": coordinate.latitude,
        "lng": coordinate.longitude,
      ])
    }
    pendingSingleClickWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: work)
  }

  @objc private func handleRightClick(_ recognizer: NSClickGestureRecognizer) {
    guard recognizer.state == .ended else { return }
    pendingSingleClickWork?.cancel()
    let point = recognizer.location(in: mapView)
    let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
    guard CLLocationCoordinate2DIsValid(coordinate) else { return }
    channel.invokeMethod("onLongPress", arguments: [
      "lat": coordinate.latitude,
      "lng": coordinate.longitude,
    ])
  }

  @objc private func handleLongPress(_ recognizer: NSPressGestureRecognizer) {
    guard recognizer.state == .began else { return }
    pendingSingleClickWork?.cancel()
    let point = recognizer.location(in: mapView)
    if isClickOnAnnotationOrControl(point) { return }
    let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
    guard CLLocationCoordinate2DIsValid(coordinate) else { return }
    channel.invokeMethod("onLongPress", arguments: [
      "lat": coordinate.latitude,
      "lng": coordinate.longitude,
    ])
  }

  private func isClickOnAnnotationOrControl(_ point: NSPoint) -> Bool {
    guard let hit = mapView.hitTest(point) else { return false }
    var cur: NSView? = hit
    while let view = cur, view !== mapView {
      if view is MKAnnotationView || view is NSControl { return true }
      cur = view.superview
    }
    return false
  }

  func gestureRecognizer(
    _ gestureRecognizer: NSGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: NSGestureRecognizer
  ) -> Bool {
    return true
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "updateState":
      guard let args = call.arguments as? [String: Any] else {
        result(nil)
        return
      }
      if let isDark = args["isDark"] as? Bool {
        applyAppearance(isDark: isDark)
      }
      if let flag = args["showUserLocation"] as? Bool { wantsLocation = flag }
      if let flag = args["showTraffic"] as? Bool { wantsTraffic = flag }
      visibilityChanged()
      if let isHybrid = args["isHybrid"] as? Bool {
        let targetType: MKMapType = isHybrid ? .hybrid : .standard
        if mapView.mapType != targetType {
          mapView.mapType = targetType
        }
      }
      if let verified = args["routeVerifiedTwoWheeler"] as? Bool {
        routeIsVerifiedTwoWheeler = verified
      }

      let hideRiderPin = (args["hideRiderPin"] as? Bool) ?? false
      if let rLat = args["riderLat"] as? Double, let rLng = args["riderLng"] as? Double {
        let coord = CLLocationCoordinate2D(latitude: rLat, longitude: rLng)
        if hideRiderPin {
          if let existing = riderAnnotation {
            mapView.removeAnnotation(existing)
            riderAnnotation = nil
          }
        } else {
          if riderAnnotation == nil {
            let ann = MKPointAnnotation()
            ann.title = "安全帽位置"
            riderAnnotation = ann
            mapView.addAnnotation(ann)
          }
          riderAnnotation?.coordinate = coord
        }

        let follow = (args["followUser"] as? Bool) ?? false
        if follow && Date().timeIntervalSince(lastFollowTime) >= 1.2 {
          lastFollowTime = Date()
          isProgrammaticRegionChange = true
          mapView.setCenter(coord, animated: true)
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.isProgrammaticRegionChange = false
          }
        }
      }

      if let pLat = args["pinnedLat"] as? Double, let pLng = args["pinnedLng"] as? Double {
        let coord = CLLocationCoordinate2D(latitude: pLat, longitude: pLng)
        if pinnedAnnotation == nil {
          let ann = MKPointAnnotation()
          ann.title = "地圖選取位置"
          pinnedAnnotation = ann
          mapView.addAnnotation(ann)
        }
        pinnedAnnotation?.coordinate = coord
      } else if let existing = pinnedAnnotation {
        mapView.removeAnnotation(existing)
        pinnedAnnotation = nil
      }

      if let dLat = args["destLat"] as? Double, let dLng = args["destLng"] as? Double {
        let coord = CLLocationCoordinate2D(latitude: dLat, longitude: dLng)
        let title = (args["destTitle"] as? String) ?? "目的地"
        if destAnnotation == nil {
          let ann = MKPointAnnotation()
          destAnnotation = ann
          mapView.addAnnotation(ann)
        }
        destAnnotation?.title = title
        destAnnotation?.coordinate = coord
      } else if let existing = destAnnotation {
        mapView.removeAnnotation(existing)
        destAnnotation = nil
      }

      if let oldOverlay = routeOverlay {
        mapView.removeOverlay(oldOverlay)
        routeOverlay = nil
      }
      if let rawPts = args["routePoints"] as? [[Double]], rawPts.count >= 2 {
        let coords = rawPts.compactMap { pair -> CLLocationCoordinate2D? in
          guard pair.count >= 2 else { return nil }
          return CLLocationCoordinate2D(latitude: pair[0], longitude: pair[1])
        }
        if coords.count >= 2 {
          let poly = MKPolyline(coordinates: coords, count: coords.count)
          routeOverlay = poly
          mapView.addOverlay(poly)
        }
      }
      result(nil)

    case "fitRoute":
      if let poly = routeOverlay {
        let isWide = bounds.width >= 820
        isProgrammaticRegionChange = true
        mapView.setVisibleMapRect(
          poly.boundingMapRect,
          edgePadding: NSEdgeInsets(
            top: isWide ? 110 : 160,
            left: isWide ? 440 : 48,
            bottom: isWide ? 110 : 150,
            right: 88
          ),
          animated: true
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
          self?.isProgrammaticRegionChange = false
        }
      }
      result(nil)

    case "recenter":
      if let args = call.arguments as? [String: Any],
         let lat = args["lat"] as? Double, let lng = args["lng"] as? Double {
        setProgrammaticRegion(
          MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
            latitudinalMeters: 950,
            longitudinalMeters: 950
          ),
          animated: true
        )
      }
      result(nil)

    case "zoomIn":
      var region = mapView.region
      region.span.latitudeDelta = max(0.0008, region.span.latitudeDelta * 0.5)
      region.span.longitudeDelta = max(0.0008, region.span.longitudeDelta * 0.5)
      setProgrammaticRegion(region, animated: true)
      result(nil)

    case "zoomOut":
      var region = mapView.region
      region.span.latitudeDelta = min(60.0, region.span.latitudeDelta * 2.0)
      region.span.longitudeDelta = min(60.0, region.span.longitudeDelta * 2.0)
      setProgrammaticRegion(region, animated: true)
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - MKMapViewDelegate
  func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
    if let polyline = overlay as? MKPolyline {
      let renderer = MKPolylineRenderer(polyline: polyline)
      renderer.strokeColor = routeIsVerifiedTwoWheeler
        ? NSColor(red: 0.114, green: 0.306, blue: 0.847, alpha: 0.94)
        : NSColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 0.94)
      renderer.lineWidth = 6.0
      renderer.lineCap = .round
      renderer.lineJoin = .round
      return renderer
    }
    return MKOverlayRenderer(overlay: overlay)
  }

  func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
    if annotation is MKUserLocation { return nil }
    if let rider = riderAnnotation, annotation === rider {
      let id = "mac_helmet_rider_pin"
      let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
        ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
      v.annotation = annotation
      v.markerTintColor = NSColor(red: 0.114, green: 0.306, blue: 0.847, alpha: 1.0)
      v.glyphImage = NSImage(systemSymbolName: "scooter", accessibilityDescription: "安全帽")
        ?? NSImage(systemSymbolName: "location.fill", accessibilityDescription: "安全帽")
      return v
    }
    if let pin = pinnedAnnotation, annotation === pin {
      let id = "mac_helmet_selected_pin"
      let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
        ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
      v.annotation = annotation
      v.markerTintColor = NSColor(red: 0.427, green: 0.157, blue: 0.851, alpha: 1.0)
      v.glyphImage = NSImage(systemSymbolName: "mappin", accessibilityDescription: "選取位置")
      return v
    }
    let id = "mac_helmet_dest_pin"
    let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
      ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
    v.annotation = annotation
    v.markerTintColor = NSColor(red: 0.745, green: 0.071, blue: 0.235, alpha: 1.0)
    v.glyphImage = NSImage(systemSymbolName: "flag.fill", accessibilityDescription: "目的地")
    return v
  }

  func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
    if !isProgrammaticRegionChange {
      channel.invokeMethod("onUserDrag", arguments: nil)
    }
  }
}
