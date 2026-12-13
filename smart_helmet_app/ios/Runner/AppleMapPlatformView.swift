import Flutter
import MapKit
import UIKit

/// 原生 Apple MapKit 服務橋接：提供免 API Key 的台灣中文地點搜尋 (MKLocalSearch) 與真實道路轉向路線規劃 (MKDirections)
final class AppleMapKitServiceBridge {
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

/// iOS 原生 Apple MapKit 內嵌地圖視圖工廠 (FlutterPlatformViewFactory)
final class AppleMapViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return AppleMapPlatformView(
      frame: frame,
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }
}

/// iOS 原生 MKMapView 平台視圖（120Hz 流暢縮放、支援深淺色、即時路況、衛星混合、長按插針與電鈷藍路線折線）
final class AppleMapPlatformView: NSObject, FlutterPlatformView, MKMapViewDelegate, UIGestureRecognizerDelegate {
  private let mapView: MKMapView
  private let channel: FlutterMethodChannel
  private var riderAnnotation: MKPointAnnotation?
  private var destAnnotation: MKPointAnnotation?
  private var pinnedAnnotation: MKPointAnnotation?
  private var routeOverlay: MKPolyline?
  private var lastFollowTime: Date = .distantPast
  private var routeIsVerifiedTwoWheeler: Bool = true

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    self.mapView = MKMapView(frame: frame)
    self.channel = FlutterMethodChannel(
      name: "tw.smarthelmet.hud/apple_map_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()

    mapView.delegate = self
    // 預設不自動啟動系統定位藍點，僅由 Flutter 層於前景導航頁／導航中才動態開啟
    mapView.showsUserLocation = (args?["showUserLocation"] as? Bool) ?? false
    mapView.showsCompass = true
    mapView.showsTraffic = (args?["showTraffic"] as? Bool) ?? true
    mapView.mapType = ((args?["isHybrid"] as? Bool) ?? false) ? .hybrid : .standard
    mapView.showsScale = false
    mapView.layoutMargins = UIEdgeInsets(top: 130, left: 12, bottom: 115, right: 12)

    let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
    longPress.minimumPressDuration = 0.55
    mapView.addGestureRecognizer(longPress)

    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    tap.cancelsTouchesInView = false
    tap.delegate = self
    tap.require(toFail: longPress)
    mapView.addGestureRecognizer(tap)

    let initLat = (args?["lat"] as? Double) ?? 25.033964
    let initLng = (args?["lng"] as? Double) ?? 121.564468
    let isDark = (args?["isDark"] as? Bool) ?? false
    mapView.overrideUserInterfaceStyle = isDark ? .dark : .light

    let region = MKCoordinateRegion(
      center: CLLocationCoordinate2D(latitude: initLat, longitude: initLng),
      latitudinalMeters: 1200,
      longitudinalMeters: 1200
    )
    mapView.setRegion(region, animated: false)

    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
  }

  @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
    guard recognizer.state == .ended else { return }
    sendCoordinateEvent("onTap", recognizer: recognizer)
  }

  @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
    guard recognizer.state == .began else { return }
    sendCoordinateEvent("onLongPress", recognizer: recognizer)
  }

  private func sendCoordinateEvent(_ method: String, recognizer: UIGestureRecognizer) {
    let point = recognizer.location(in: mapView)
    let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
    guard CLLocationCoordinate2DIsValid(coordinate) else { return }
    channel.invokeMethod(method, arguments: [
      "lat": coordinate.latitude,
      "lng": coordinate.longitude,
    ])
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    guard let otherTap = otherGestureRecognizer as? UITapGestureRecognizer else {
      return false
    }
    return otherTap.numberOfTapsRequired > 1
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    guard let otherTap = otherGestureRecognizer as? UITapGestureRecognizer else {
      return false
    }
    return otherTap.numberOfTapsRequired == 1 && otherTap.numberOfTouchesRequired == 1
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldReceive touch: UITouch
  ) -> Bool {
    var view = touch.view
    while let touchedView = view, touchedView !== mapView {
      if touchedView is UIControl || touchedView is MKAnnotationView { return false }
      view = touchedView.superview
    }
    return true
  }

  deinit {
    mapView.delegate = nil
    channel.setMethodCallHandler(nil)
  }

  func view() -> UIView {
    return mapView
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "updateState":
      guard let args = call.arguments as? [String: Any] else {
        result(nil)
        return
      }
      if let isDark = args["isDark"] as? Bool {
        mapView.overrideUserInterfaceStyle = isDark ? .dark : .light
      }
      if let showLoc = args["showUserLocation"] as? Bool,
         mapView.showsUserLocation != showLoc {
        mapView.showsUserLocation = showLoc
      }
      if let showTraffic = args["showTraffic"] as? Bool,
         mapView.showsTraffic != showTraffic {
        mapView.showsTraffic = showTraffic
      }
      if let isHybrid = args["isHybrid"] as? Bool {
        let targetType: MKMapType = isHybrid ? .hybrid : .standard
        if mapView.mapType != targetType {
          mapView.mapType = targetType
        }
      }
      if let verified = args["routeVerifiedTwoWheeler"] as? Bool {
        routeIsVerifiedTwoWheeler = verified
      }

      // 更新騎士目前位置標記（使用原生藍點時隱藏重複圖釘，Demo 或安全帽 GPS 時顯示）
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
          mapView.setCenter(coord, animated: true)
        }
      }

      // 更新長按插針位置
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

      // 更新目的地大頭針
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

      // 更新路線折線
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
        mapView.setVisibleMapRect(
          poly.boundingMapRect,
          edgePadding: UIEdgeInsets(top: 170, left: 48, bottom: 160, right: 48),
          animated: true
        )
      }
      result(nil)

    case "recenter":
      if let args = call.arguments as? [String: Any],
         let lat = args["lat"] as? Double, let lng = args["lng"] as? Double {
        let region = MKCoordinateRegion(
          center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
          latitudinalMeters: 900,
          longitudinalMeters: 900
        )
        mapView.setRegion(region, animated: true)
      }
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - MKMapViewDelegate
  func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
    if let polyline = overlay as? MKPolyline {
      let renderer = MKPolylineRenderer(polyline: polyline)
      // 合法機車路線使用質感電鈷藍，汽車參考路線使用琥珀色以與 Google Maps 保持視覺一致
      renderer.strokeColor = routeIsVerifiedTwoWheeler
        ? UIColor(red: 0.114, green: 0.306, blue: 0.847, alpha: 0.94)
        : UIColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 0.94)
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
      let id = "helmet_rider_pin"
      let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
        ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
      v.annotation = annotation
      v.markerTintColor = UIColor(red: 0.114, green: 0.306, blue: 0.847, alpha: 1.0)
      v.glyphImage = UIImage(systemName: "scooter")
      return v
    }
    if let pin = pinnedAnnotation, annotation === pin {
      let id = "helmet_selected_pin"
      let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
        ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
      v.annotation = annotation
      v.markerTintColor = UIColor(red: 0.427, green: 0.157, blue: 0.851, alpha: 1.0)
      v.glyphImage = UIImage(systemName: "mappin")
      return v
    }
    let id = "helmet_dest_pin"
    let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
      ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
    v.annotation = annotation
    v.markerTintColor = UIColor(red: 0.745, green: 0.071, blue: 0.235, alpha: 1.0)
    v.glyphImage = UIImage(systemName: "flag.fill")
    return v
  }

  func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
    // 若由使用者觸控拖曳觸發，通知 Dart 層暫停自動跟隨
    let gestureTriggered = mapView.subviews.first?.gestureRecognizers?.contains(where: {
      $0.state == .began || $0.state == .ended || $0.state == .changed
    }) ?? false
    if gestureTriggered {
      channel.invokeMethod("onUserDrag", arguments: nil)
    }
  }
}
