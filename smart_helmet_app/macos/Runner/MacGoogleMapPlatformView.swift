import Cocoa
import FlutterMacOS
import WebKit

/// 避免 WKUserContentController 對原生物件形成強參考循環
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?

  init(_ target: WKScriptMessageHandler) {
    self.target = target
  }

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    target?.userContentController(userContentController, didReceive: message)
  }
}

/// macOS 原生 Google Maps PlatformView 工廠（透過 WKWebView 合法載入官方 Google Maps JavaScript API v3）
final class MacGoogleMapViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    return MacGoogleMapContainerView(
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }
}

/// macOS 原生 Google Maps 容器：支援標準／衛星混合、深色暗夜樣式、即時路況、左鍵點選導航、右鍵插針與全覽路線
final class MacGoogleMapContainerView: NSView, WKNavigationDelegate, WKScriptMessageHandler {
  private let webView: WKWebView
  private let channel: FlutterMethodChannel
  private var isMapReady = false
  private var pendingState: [String: Any]?
  private var pendingFitRoute = false
  private var activeApiKey: String = ""

  /// 從本機 Info.plist（由未入 Git 之 MapsApiKey.xcconfig 注入）讀取金鑰；不外洩或硬編碼金鑰
  static func bundledGoogleApiKey() -> String {
    let raw = (Bundle.main.object(forInfoDictionaryKey: "GMSApiKey") as? String) ?? ""
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed.contains("$(") { return "" }
    return trimmed
  }

  init(viewId: Int64, args: [String: Any]?, messenger: FlutterBinaryMessenger) {
    let config = WKWebViewConfiguration()
    let userContent = WKUserContentController()
    config.userContentController = userContent
    if #available(macOS 11.0, *) {
      config.defaultWebpagePreferences.allowsContentJavaScript = true
    }

    self.webView = WKWebView(frame: .zero, configuration: config)
    self.channel = FlutterMethodChannel(
      name: "tw.smarthelmet.hud/macos_google_map_\(viewId)",
      binaryMessenger: messenger
    )
    super.init(frame: .zero)

    wantsLayer = true
    userContent.add(WeakScriptMessageHandler(self), name: "hudMap")

    webView.frame = bounds
    webView.autoresizingMask = [.width, .height]
    webView.navigationDelegate = self
    webView.setValue(false, forKey: "drawsBackground")
    addSubview(webView)

    let initLat = (args?["lat"] as? Double) ?? 25.033964
    let initLng = (args?["lng"] as? Double) ?? 121.564468
    let isDark = (args?["isDark"] as? Bool) ?? false
    let isHybrid = (args?["isHybrid"] as? Bool) ?? false
    let showTraffic = (args?["showTraffic"] as? Bool) ?? true
    let suppliedKey = ((args?["apiKey"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedKey = suppliedKey.isEmpty ? Self.bundledGoogleApiKey() : suppliedKey
    self.activeApiKey = resolvedKey

    applyBackground(isDark: isDark)

    if !resolvedKey.isEmpty {
      loadGoogleMapsHtml(
        apiKey: resolvedKey,
        lat: initLat,
        lng: initLng,
        isDark: isDark,
        isHybrid: isHybrid,
        showTraffic: showTraffic
      )
    } else {
      channel.invokeMethod("onLoadError", arguments: [
        "reason": "missing_key",
        "message": "尚未配置 Google Maps API 金鑰",
      ])
    }

    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layout() {
    super.layout()
    webView.frame = bounds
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

  @objc private func visibilityChanged() {
    guard isMapReady else { return }
    if mapVisible, let pending = pendingState {
      pendingState = nil
      pushStateToWeb(pending)
    }
    evalJs(mapVisible ? "window.__hudVisible(true)" : "window.__hudVisible(false)")
  }

  deinit {
    NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    webView.navigationDelegate = nil
    webView.stopLoading()
    webView.configuration.userContentController.removeScriptMessageHandler(forName: "hudMap")
    channel.setMethodCallHandler(nil)
  }

  private func applyBackground(isDark: Bool) {
    layer?.backgroundColor = isDark
      ? NSColor(red: 0.031, green: 0.051, blue: 0.102, alpha: 1.0).cgColor
      : NSColor(red: 0.965, green: 0.973, blue: 0.988, alpha: 1.0).cgColor
  }

  private func loadGoogleMapsHtml(
    apiKey: String,
    lat: Double,
    lng: Double,
    isDark: Bool,
    isHybrid: Bool,
    showTraffic: Bool
  ) {
    isMapReady = false
    let escapedKey = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? apiKey
    let bgHex = isDark ? "#080D1A" : "#F6F8FC"
    let html = """
    <!DOCTYPE html>
    <html lang="zh-Hant">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
      <style>
        html, body, #map {
          margin: 0;
          padding: 0;
          width: 100%;
          height: 100%;
          overflow: hidden;
          background: \(bgHex);
          user-select: none;
          -webkit-user-select: none;
        }
        #map {
          opacity: 0;
          transition: opacity 180ms ease-out;
        }
        #map.map-ready {
          opacity: 1;
        }
      </style>
    </head>
    <body>
      <div id="map"></div>
      <script>
        const DARK_STYLE = [
          {"elementType":"geometry","stylers":[{"color":"#0c1424"}]},
          {"elementType":"labels.text.fill","stylers":[{"color":"#8fa7c7"}]},
          {"elementType":"labels.text.stroke","stylers":[{"color":"#09101d"}]},
          {"featureType":"road","elementType":"geometry","stylers":[{"color":"#1c2c47"}]},
          {"featureType":"road","elementType":"geometry.stroke","stylers":[{"color":"#101b2e"}]},
          {"featureType":"road.highway","elementType":"geometry","stylers":[{"color":"#24436b"}]},
          {"featureType":"road.highway","elementType":"geometry.stroke","stylers":[{"color":"#122640"}]},
          {"featureType":"water","elementType":"geometry","stylers":[{"color":"#07101f"}]},
          {"featureType":"poi.park","elementType":"geometry","stylers":[{"color":"#102626"}]},
          {"featureType":"transit","elementType":"geometry","stylers":[{"color":"#182840"}]}
        ];

        let map = null;
        let trafficLayer = null;
        let riderMarker = null;
        let riderHalo = null;
        let pinMarker = null;
        let destMarker = null;
        let routeLineOuter = null;
        let routeLineInner = null;
        let currentRoutePoints = [];
        let lastFollowAt = 0;
        let clickTimer = null;
        let programmaticMove = false;
        let authFailed = false;
        let lastApiErrorReason = null;
        let lastApiErrorMessage = null;
        let isDarkState = \(isDark ? "true" : "false");
        let isHybridState = \(isHybrid ? "true" : "false");
        let appliedMapTypeId = null;
        let appliedDarkStyle = null;
        let appliedShowTraffic = null;
        let appliedRouteKey = '';
        let loadWatchdog = null;

        document.addEventListener('contextmenu', function(e) {
          e.preventDefault();
        });

        function postMsg(payload) {
          try {
            window.webkit.messageHandlers.hudMap.postMessage(payload);
          } catch (_) {}
        }

        function classifyGoogleMapsError(raw) {
          const text = String(raw || '');
          if (text.includes('ApiNotActivatedMapError')) {
            return {
              reason: 'api_not_activated',
              message: '本機 Google API 金鑰尚未啟用「Maps JavaScript API」。請前往 Google Cloud Console 啟用後按「重試」，或改用免金鑰 Apple 地圖。'
            };
          }
          if (text.includes('RefererNotAllowedMapError')) {
            return {
              reason: 'referer_not_allowed',
              message: '此 Google API 金鑰設有網域限制，未允許本機 macOS 地圖來源，請調整金鑰限制或改用 Apple 地圖。'
            };
          }
          if (text.includes('BillingNotEnabledMapError')) {
            return {
              reason: 'billing_not_enabled',
              message: 'Google Cloud 專案尚未啟用計費帳戶，無法載入 Google Maps，請檢查設定或改用 Apple 地圖。'
            };
          }
          if (text.includes('InvalidKeyMapError') || text.includes('ApiTargetBlockedMapError')) {
            return {
              reason: 'invalid_key',
              message: 'Google Maps API 金鑰無效或未授權 Maps JavaScript API，請檢查金鑰設定或改用 Apple 地圖。'
            };
          }
          return null;
        }

        // 攔截 Google Maps JS SDK 實際寫入 console.error 的具體錯誤碼
        const _origConsoleError = console.error;
        console.error = function() {
          try {
            const joined = Array.from(arguments).join(' ');
            const classified = classifyGoogleMapsError(joined);
            if (classified) {
              lastApiErrorReason = classified.reason;
              lastApiErrorMessage = classified.message;
              if (!authFailed) {
                authFailed = true;
                if (loadWatchdog) { clearTimeout(loadWatchdog); loadWatchdog = null; }
                postMsg({ type: 'error', reason: classified.reason, message: classified.message });
              }
            }
          } catch (_) {}
          return _origConsoleError.apply(console, arguments);
        };

        window.gm_authFailure = function() {
          authFailed = true;
          if (loadWatchdog) { clearTimeout(loadWatchdog); loadWatchdog = null; }
          postMsg({
            type: 'error',
            reason: lastApiErrorReason || 'auth_failure',
            message: lastApiErrorMessage || 'Google Maps API 金鑰驗證失敗（請確認已於 Google Cloud 啟用 Maps JavaScript API 並檢查金鑰限制）'
          });
        };

        loadWatchdog = setTimeout(function() {
          if (!map && !authFailed) {
            postMsg({
              type: 'error',
              reason: 'load_timeout',
              message: 'Google Maps 載入逾時，請檢查網路連線或暫時改用 Apple 地圖。'
            });
          }
        }, 10000);

        window.__initSmartHelmetMap = function() {
          if (loadWatchdog) { clearTimeout(loadWatchdog); loadWatchdog = null; }
          try {
            const mapEl = document.getElementById('map');
            const initMapType = isHybridState ? 'hybrid' : 'roadmap';
            const initUseDarkStyle = !isHybridState && isDarkState;
            map = new google.maps.Map(mapEl, {
              center: { lat: \(lat), lng: \(lng) },
              zoom: 15.5,
              mapTypeId: initMapType,
              styles: initUseDarkStyle ? DARK_STYLE : null,
              disableDefaultUI: true,
              zoomControl: false,
              gestureHandling: 'greedy',
              clickableIcons: false,
              backgroundColor: isDarkState ? '#080D1A' : '#F6F8FC'
            });
            appliedMapTypeId = initMapType;
            appliedDarkStyle = initUseDarkStyle;

            trafficLayer = new google.maps.TrafficLayer();
            const initTraffic = \(showTraffic ? "true" : "false");
            if (initTraffic) {
              trafficLayer.setMap(map);
            }
            appliedShowTraffic = initTraffic;

            // 監聽容器尺寸變化（視窗縮放、初始 0x0 撐開）立即通知 Google Maps 重算瓦片佈局
            if (typeof ResizeObserver !== 'undefined' && mapEl) {
              let lastW = mapEl.clientWidth;
              let lastH = mapEl.clientHeight;
              const ro = new ResizeObserver(function() {
                const w = mapEl.clientWidth;
                const h = mapEl.clientHeight;
                if (w > 0 && h > 0 && (w !== lastW || h !== lastH)) {
                  const wasEmpty = (lastW === 0 || lastH === 0);
                  lastW = w;
                  lastH = h;
                  const c = map.getCenter();
                  google.maps.event.trigger(map, 'resize');
                  if (c) map.setCenter(c);
                  if (wasEmpty && currentRoutePoints.length >= 2) {
                    window.__fitRoute();
                  }
                }
              });
              ro.observe(mapEl);
            }

            map.addListener('dragstart', function() {
              if (!programmaticMove) {
                postMsg({ type: 'onUserDrag' });
              }
            });

            mapEl.addEventListener('wheel', function() {
              if (!programmaticMove) {
                postMsg({ type: 'onUserDrag' });
              }
            }, { passive: true });

            map.addListener('dblclick', function() {
              if (clickTimer) {
                clearTimeout(clickTimer);
                clickTimer = null;
              }
            });

            map.addListener('click', function(e) {
              if (!e || !e.latLng || authFailed) return;
              const lat = e.latLng.lat();
              const lng = e.latLng.lng();
              if (clickTimer) clearTimeout(clickTimer);
              clickTimer = setTimeout(function() {
                clickTimer = null;
                postMsg({ type: 'onTap', lat: lat, lng: lng });
              }, 220);
            });

            map.addListener('rightclick', function(e) {
              if (!e || !e.latLng || authFailed) return;
              if (clickTimer) {
                clearTimeout(clickTimer);
                clickTimer = null;
              }
              postMsg({ type: 'onLongPress', lat: e.latLng.lat(), lng: e.latLng.lng() });
            });

            // 等真實地圖磚載入成功且未發生金鑰授權錯誤時再淡入，避免閃現 Google 灰底錯誤畫面
            google.maps.event.addListenerOnce(map, 'tilesloaded', function() {
              if (!authFailed && mapEl) {
                mapEl.classList.add('map-ready');
              }
            });
            setTimeout(function() {
              if (!authFailed && mapEl) {
                mapEl.classList.add('map-ready');
              }
            }, 1800);

            if (!authFailed) {
              postMsg({ type: 'ready' });
            }
          } catch (err) {
            postMsg({ type: 'error', reason: 'init_exception', message: String(err) });
          }
        };

        window.__hudVisible = function(visible) {
          if (trafficLayer) trafficLayer.setMap(visible && appliedShowTraffic ? map : null);
        };
        window.__updateMapState = function(s) {
          if (!map || !window.google || !google.maps || authFailed) return;

          if (typeof s.isDark === 'boolean') isDarkState = s.isDark;
          if (typeof s.isHybrid === 'boolean') isHybridState = s.isHybrid;
          const nextMapType = isHybridState ? 'hybrid' : 'roadmap';
          const nextUseDarkStyle = !isHybridState && isDarkState;
          document.body.style.background = isDarkState ? '#080D1A' : '#F6F8FC';

          // 僅在圖層或淺深色實際變更時更新，避免每次座標更新引發底圖閃爍重繪
          if (nextMapType !== appliedMapTypeId || nextUseDarkStyle !== appliedDarkStyle) {
            appliedMapTypeId = nextMapType;
            appliedDarkStyle = nextUseDarkStyle;
            map.setOptions({
              mapTypeId: nextMapType,
              styles: nextUseDarkStyle ? DARK_STYLE : null
            });
          }

          if (trafficLayer && typeof s.showTraffic === 'boolean' && s.showTraffic !== appliedShowTraffic) {
            appliedShowTraffic = s.showTraffic;
            trafficLayer.setMap(s.showTraffic ? map : null);
          }

          // 騎士位置藍點
          if (typeof s.riderLat === 'number' && typeof s.riderLng === 'number') {
            const pos = { lat: s.riderLat, lng: s.riderLng };
            if (!riderHalo) {
              riderHalo = new google.maps.Marker({
                position: pos,
                map: map,
                clickable: false,
                zIndex: 90,
                icon: {
                  path: google.maps.SymbolPath.CIRCLE,
                  scale: 15,
                  fillColor: '#1D4ED8',
                  fillOpacity: 0.22,
                  strokeWeight: 0
                }
              });
            } else {
              riderHalo.setPosition(pos);
              if (!riderHalo.getMap()) riderHalo.setMap(map);
            }
            if (!riderMarker) {
              riderMarker = new google.maps.Marker({
                position: pos,
                map: map,
                title: '目前位置',
                zIndex: 100,
                icon: {
                  path: google.maps.SymbolPath.CIRCLE,
                  scale: 7.5,
                  fillColor: '#1D4ED8',
                  fillOpacity: 1.0,
                  strokeColor: '#FFFFFF',
                  strokeWeight: 2.6
                }
              });
            } else {
              riderMarker.setPosition(pos);
              if (!riderMarker.getMap()) riderMarker.setMap(map);
            }

            const now = Date.now();
            if (s.followUser && (now - lastFollowAt >= 1200)) {
              lastFollowAt = now;
              programmaticMove = true;
              map.panTo(pos);
              setTimeout(() => { programmaticMove = false; }, 450);
            }
          } else {
            if (riderMarker) riderMarker.setMap(null);
            if (riderHalo) riderHalo.setMap(null);
          }

          // 長按／右鍵紫色選點插針
          if (typeof s.pinnedLat === 'number' && typeof s.pinnedLng === 'number') {
            const pos = { lat: s.pinnedLat, lng: s.pinnedLng };
            if (!pinMarker) {
              pinMarker = new google.maps.Marker({
                position: pos,
                map: map,
                title: '地圖選取位置',
                zIndex: 110,
                icon: {
                  path: google.maps.SymbolPath.BACKWARD_CLOSED_ARROW,
                  scale: 6.5,
                  fillColor: '#6D28D9',
                  fillOpacity: 1.0,
                  strokeColor: '#FFFFFF',
                  strokeWeight: 2
                }
              });
            } else {
              pinMarker.setPosition(pos);
              if (!pinMarker.getMap()) pinMarker.setMap(map);
            }
          } else if (pinMarker) {
            pinMarker.setMap(null);
          }

          // 目的地紅色標記
          if (typeof s.destLat === 'number' && typeof s.destLng === 'number') {
            const pos = { lat: s.destLat, lng: s.destLng };
            const title = s.destTitle || '目的地';
            if (!destMarker) {
              destMarker = new google.maps.Marker({
                position: pos,
                map: map,
                title: title,
                zIndex: 120
              });
            } else {
              destMarker.setPosition(pos);
              destMarker.setTitle(title);
              if (!destMarker.getMap()) destMarker.setMap(map);
            }
          } else if (destMarker) {
            destMarker.setMap(null);
          }

          // 路線折線（快取簽章比對，避免定位更新時每秒刪除重建閃爍）
          const hasRoute = Array.isArray(s.routePoints) && s.routePoints.length >= 2;
          const nextRouteKey = hasRoute
            ? `${s.routePoints.length}|${s.routePoints[0][0].toFixed(5)},${s.routePoints[0][1].toFixed(5)}|${s.routePoints[s.routePoints.length - 1][0].toFixed(5)},${s.routePoints[s.routePoints.length - 1][1].toFixed(5)}|${s.routeVerifiedTwoWheeler === false ? 'W' : 'B'}`
            : '';
          if (nextRouteKey !== appliedRouteKey) {
            appliedRouteKey = nextRouteKey;
            if (routeLineOuter) { routeLineOuter.setMap(null); routeLineOuter = null; }
            if (routeLineInner) { routeLineInner.setMap(null); routeLineInner = null; }
            currentRoutePoints = [];
            if (hasRoute) {
              const pts = s.routePoints.map(p => ({ lat: p[0], lng: p[1] }));
              currentRoutePoints = pts;
              const strokeColor = s.routeVerifiedTwoWheeler === false ? '#D97706' : '#1D4ED8';
              routeLineOuter = new google.maps.Polyline({
                path: pts,
                geodesic: true,
                strokeColor: '#FFFFFF',
                strokeOpacity: 0.92,
                strokeWeight: 9,
                zIndex: 40,
                map: map
              });
              routeLineInner = new google.maps.Polyline({
                path: pts,
                geodesic: true,
                strokeColor: strokeColor,
                strokeOpacity: 0.96,
                strokeWeight: 5.5,
                zIndex: 50,
                map: map
              });
            }
          }
        };

        window.__fitRoute = function() {
          if (!map || !currentRoutePoints.length || authFailed) return;
          const bounds = new google.maps.LatLngBounds();
          currentRoutePoints.forEach(p => bounds.extend(p));
          const isWide = window.innerWidth >= 820;
          programmaticMove = true;
          map.fitBounds(bounds, {
            top: isWide ? 110 : 160,
            right: 88,
            bottom: isWide ? 110 : 140,
            left: isWide ? 440 : 48
          });
          setTimeout(() => { programmaticMove = false; }, 550);
        };

        window.__recenter = function(lat, lng) {
          if (!map || authFailed) return;
          lastFollowAt = Date.now();
          programmaticMove = true;
          map.panTo({ lat: lat, lng: lng });
          if ((map.getZoom() || 15) < 15.5) map.setZoom(16);
          setTimeout(() => { programmaticMove = false; }, 500);
        };

        window.__zoomDelta = function(delta) {
          if (!map || authFailed) return;
          const cur = map.getZoom() || 15;
          programmaticMove = true;
          map.setZoom(Math.max(3, Math.min(20, cur + delta)));
          setTimeout(() => { programmaticMove = false; }, 350);
        };
      </script>
      <script
        async
        defer
        src="https://maps.googleapis.com/maps/api/js?key=\(escapedKey)&language=zh-TW&region=TW&v=weekly&loading=async&callback=__initSmartHelmetMap"
        onerror="postMsg({type:'error',reason:'script_load_failed',message:'無法連線載入 Google Maps，請檢查網路連線或改用 Apple 地圖'})">
      </script>
    </body>
    </html>
    """
    webView.loadHTMLString(html, baseURL: URL(string: "https://maps.smarthelmet.local/"))
  }

  private func evalJs(_ js: String) {
    webView.evaluateJavaScript(js, completionHandler: nil)
  }

  private func pushStateToWeb(_ state: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: state),
          let json = String(data: data, encoding: .utf8) else { return }
    evalJs("window.__updateMapState && window.__updateMapState(\(json));")
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "updateState":
      guard let args = call.arguments as? [String: Any] else {
        result(nil)
        return
      }
      if let isDark = args["isDark"] as? Bool {
        applyBackground(isDark: isDark)
      }
      // 若使用者剛在設定頁填入或更新本機 Google API Key，自動重載 Google Maps
      if let suppliedKey = args["apiKey"] as? String {
        let trimmed = suppliedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? Self.bundledGoogleApiKey() : trimmed
        if !resolved.isEmpty && resolved != activeApiKey {
          activeApiKey = resolved
          pendingState = args
          loadGoogleMapsHtml(
            apiKey: resolved,
            lat: (args["riderLat"] as? Double) ?? 25.033964,
            lng: (args["riderLng"] as? Double) ?? 121.564468,
            isDark: (args["isDark"] as? Bool) ?? false,
            isHybrid: (args["isHybrid"] as? Bool) ?? false,
            showTraffic: (args["showTraffic"] as? Bool) ?? true
          )
          result(nil)
          return
        }
      }
      if isMapReady && mapVisible {
        pushStateToWeb(args)
      } else {
        pendingState = args
      }
      result(nil)

    case "fitRoute":
      if isMapReady {
        evalJs("window.__fitRoute && window.__fitRoute();")
      } else {
        pendingFitRoute = true
      }
      result(nil)

    case "recenter":
      if let args = call.arguments as? [String: Any],
         let lat = args["lat"] as? Double, let lng = args["lng"] as? Double {
        evalJs("window.__recenter && window.__recenter(\(lat), \(lng));")
      }
      result(nil)

    case "zoomIn":
      evalJs("window.__zoomDelta && window.__zoomDelta(1);")
      result(nil)

    case "zoomOut":
      evalJs("window.__zoomDelta && window.__zoomDelta(-1);")
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - WKScriptMessageHandler
  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    guard let body = message.body as? [String: Any],
          let type = body["type"] as? String else { return }

    switch type {
    case "ready":
      isMapReady = true
      visibilityChanged()
      if pendingFitRoute {
        pendingFitRoute = false
        evalJs("window.__fitRoute && window.__fitRoute();")
      }
      channel.invokeMethod("onReady", arguments: nil)

    case "onTap":
      if let lat = body["lat"] as? Double, let lng = body["lng"] as? Double {
        channel.invokeMethod("onTap", arguments: ["lat": lat, "lng": lng])
      }

    case "onLongPress":
      if let lat = body["lat"] as? Double, let lng = body["lng"] as? Double {
        channel.invokeMethod("onLongPress", arguments: ["lat": lat, "lng": lng])
      }

    case "onUserDrag":
      channel.invokeMethod("onUserDrag", arguments: nil)

    case "error":
      channel.invokeMethod("onLoadError", arguments: [
        "reason": (body["reason"] as? String) ?? "unknown",
        "message": (body["message"] as? String) ?? "Google Maps 載入失敗",
      ])

    default:
      break
    }
  }

  // MARK: - WKNavigationDelegate
  func webView(
    _ webView: WKWebView,
    didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    channel.invokeMethod("onLoadError", arguments: [
      "reason": "navigation_failed",
      "message": error.localizedDescription,
    ])
  }
}
