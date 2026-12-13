import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/core/constants/ble_constants.dart';
import 'package:smart_helmet_hud/core/protocol/helmet_protocol.dart';
import 'package:smart_helmet_hud/core/theme/app_theme.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/features/dashboard/dashboard_page.dart';
import 'package:smart_helmet_hud/features/navigation/navigation_page.dart';
import 'package:smart_helmet_hud/features/navigation/open_street_map_view.dart';
import 'package:smart_helmet_hud/features/settings/settings_page.dart';
import 'package:smart_helmet_hud/main.dart';
import 'package:smart_helmet_hud/models/helmet_telemetry.dart';
import 'package:smart_helmet_hud/models/nav_models.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/providers/routing_provider.dart';
import 'package:smart_helmet_hud/services/ble/ble_service.dart';
import 'package:smart_helmet_hud/services/database/local_database_service.dart';
import 'package:smart_helmet_hud/services/device/device_manager.dart';
import 'package:smart_helmet_hud/services/location/location_session_manager.dart';
import 'package:smart_helmet_hud/services/maps/google_maps_service.dart';
import 'package:smart_helmet_hud/services/navigation/gps_quality_manager.dart';
import 'package:smart_helmet_hud/services/navigation/navigation_service.dart';
import 'package:smart_helmet_hud/services/power/power_mode_manager.dart';
import 'package:smart_helmet_hud/services/safety/event_ring_buffer_service.dart';
import 'package:smart_helmet_hud/services/safety/road_safety_advisor.dart';

void main() {
  group('全系統校正與優化回歸測試', () {
    test('NavigationService 跨過短轉折步驟未踩 28m 終點半徑時，仍能前瞻自動推進不卡步驟', () async {
      final nav = NavigationService(mapsService: GoogleMapsService());
      addTearDown(nav.dispose);

      // 步驟 0：往北 120m；步驟 1：右轉往東 200m；步驟 2：再往北 150m
      const p0 = GeoPoint(25.03000, 121.56000);
      const p1 = GeoPoint(25.03108, 121.56000);
      const p2 = GeoPoint(25.03108, 121.56200);
      const p3 = GeoPoint(25.03240, 121.56200);

      final route = NavRoute(
        destinationName: '測試目的地',
        origin: p0,
        destination: p3,
        totalDistanceMeters: 470,
        totalDurationSeconds: 60,
        travelMode: 'TWO_WHEELER',
        overviewPolyline: const [p0, p1, p2, p3],
        steps: const [
          RouteStep(
            instruction: '往北直行',
            roadHintAscii: 'NORTH RD',
            maneuver: NavManeuver.straight,
            distanceMeters: 120,
            durationSeconds: 15,
            startLocation: p0,
            endLocation: p1,
            polyline: [p0, p1],
          ),
          RouteStep(
            instruction: '右轉往東',
            roadHintAscii: 'EAST RD',
            maneuver: NavManeuver.right,
            distanceMeters: 200,
            durationSeconds: 25,
            startLocation: p1,
            endLocation: p2,
            polyline: [p1, p2],
          ),
          RouteStep(
            instruction: '左轉抵達',
            roadHintAscii: 'GOAL RD',
            maneuver: NavManeuver.left,
            distanceMeters: 150,
            durationSeconds: 20,
            startLocation: p2,
            endLocation: p3,
            polyline: [p2, p3],
          ),
        ],
        isDemoRoute: true,
        complianceMode: RouteComplianceMode.demoSimulated,
      );

      await nav.startRoute(route: route, onSendBleNav: (_) async => true);
      expect(nav.snapshot.currentStepIndex, 0);

      // 騎士跳過 p1（距 p1 約 90m > 28m），已確實行駛於步驟 1（p1->p2）折線上且航向朝東 (90°)
      await nav.updatePosition(
        currentPos: const GeoPoint(25.03108, 121.56090),
        speedKmh: 45,
        headingDeg: 90.0,
        googleApiKey: '',
        travelMode: 'TWO_WHEELER',
        allowDemoFallback: true,
        onSendBleNav: (_) async => true,
      );

      expect(nav.snapshot.currentStepIndex, 1);
      expect(nav.snapshot.nextManeuver, NavManeuver.left);
    });

    test('NavigationService.simulateOffRouteReroute 期間結束導航不會在延遲後死灰復燃', () async {
      final maps = GoogleMapsService();
      final nav = NavigationService(mapsService: maps);
      addTearDown(nav.dispose);

      final demoRoute = maps.buildDemoRoute(
        origin: const GeoPoint(25.033964, 121.564468),
        destination: const GeoPoint(25.047760, 121.517055),
        destinationName: '台北車站',
      );
      await nav.startRoute(route: demoRoute, onSendBleNav: (_) async => true);
      expect(nav.snapshot.isNavigating, isTrue);

      final rerouteFuture = nav.simulateOffRouteReroute(
        shiftedOrigin: const GeoPoint(25.0352, 121.5656),
        googleApiKey: '',
        travelMode: 'TWO_WHEELER',
        onSendBleNav: (_) async => true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await nav.stopNavigation(onClearOled: () async {});
      await rerouteFuture;

      expect(nav.snapshot.navState, HelmetNavState.idle);
      expect(nav.snapshot.isNavigating, isFalse);
      expect(nav.snapshot.activeRoute, isNull);
    });

    test('GpsQualityManager 單點異常瞬移必濾除，但連續 3 筆一致新座標（出隧道）會自動重鎖不卡死', () {
      final mgr = GpsQualityManager();
      final t0 = DateTime(2026, 12, 6, 10, 0, 0);

      // 初始錨點（隧道口）
      final r0 = mgr.resolve(
        isDemoMode: false,
        telemetry: null,
        phoneFix: PhoneGpsFix(
          location: const GeoPoint(25.03390, 121.56440),
          accuracyMeters: 8,
          timestamp: t0,
        ),
        allowPhoneFallback: true,
        preference: GpsSourcePreference.auto,
        now: t0,
      );
      expect(r0.rejectedJump, isFalse);

      // 第 1 筆 500m 遠處座標：單點瞬移 -> 濾除
      final t1 = t0.add(const Duration(seconds: 1));
      final r1 = mgr.resolve(
        isDemoMode: false,
        telemetry: null,
        phoneFix: PhoneGpsFix(
          location: const GeoPoint(25.03850, 121.56440),
          accuracyMeters: 9,
          timestamp: t1,
        ),
        allowPhoneFallback: true,
        preference: GpsSourcePreference.auto,
        now: t1,
      );
      expect(r1.rejectedJump, isTrue);

      // 第 2 筆同區域新座標：仍待確認 -> 濾除
      final t2 = t0.add(const Duration(seconds: 2));
      final r2 = mgr.resolve(
        isDemoMode: false,
        telemetry: null,
        phoneFix: PhoneGpsFix(
          location: const GeoPoint(25.03855, 121.56442),
          accuracyMeters: 9,
          timestamp: t2,
        ),
        allowPhoneFallback: true,
        preference: GpsSourcePreference.auto,
        now: t2,
      );
      expect(r2.rejectedJump, isTrue);

      // 第 3 筆同區域一致座標：確認真實抵達新位置 -> 解除跳點鎖死並更新
      final t3 = t0.add(const Duration(seconds: 3));
      final r3 = mgr.resolve(
        isDemoMode: false,
        telemetry: null,
        phoneFix: PhoneGpsFix(
          location: const GeoPoint(25.03860, 121.56445),
          accuracyMeters: 8,
          timestamp: t3,
        ),
        allowPhoneFallback: true,
        preference: GpsSourcePreference.auto,
        now: t3,
      );
      expect(r3.rejectedJump, isFalse);
      expect(r3.location!.lat, closeTo(25.03860, 1e-5));
    });

    test('EventRingBufferService 滿載 150 筆抽樣匯出時必保留非步進整數倍之衝擊峰值樣本', () {
      final ring = EventRingBufferService();
      final base = DateTime(2026, 12, 6, 12, 0, 0);
      // 刻意讓衝擊點落在 index = 73（非 step=3 整數倍），確認抽樣絕不遺漏
      for (int i = 0; i < EventRingBufferService.capacity; i++) {
        final isPeak = i == 73;
        ring.push(
          SensorSamplePoint(
            timestamp: base.add(Duration(milliseconds: i * 100)),
            ax: isPeak ? 4.2 : 0.05,
            ay: isPeak ? 1.8 : 0.02,
            az: 1.0,
            roll: i == 77 ? -79.5 : 4.0,
            pitch: 1.0,
            impactDetected: isPeak,
          ),
        );
      }
      final rawJson = ring.exportSnapshotJson(maxPoints: 50);
      final decoded = (jsonDecode(rawJson) as List<dynamic>)
          .cast<Map<String, dynamic>>();

      expect(decoded.any((m) => m['imp'] == 1 && (m['ax'] as num) >= 4.0), isTrue);
      expect(decoded.any((m) => (m['r'] as num).abs() >= 79.0), isTrue);
      // 驗證匯出樣本維持嚴格時間遞增排序
      for (int i = 1; i < decoded.length; i++) {
        expect((decoded[i]['ts'] as num) > (decoded[i - 1]['ts'] as num), isTrue);
      }
    });

    test('RoadSafetyAdvisor 待機無作用中任務時不誤報 GPS_WEAK，作用中則誠實提醒', () {
      const noGps = ResolvedGpsState(
        location: null,
        source: ActiveGpsSource.none,
        quality: GpsQualityGrade.invalid,
        qualityDetail: '尚未取得定位',
        switchReason: '待機',
      );
      final idleList = RoadSafetyAdvisor.evaluate(
        enabled: true,
        telemetry: null,
        gpsState: noGps,
        nav: const NavigationSnapshot(),
        activeRideDuration: null,
        bleDataStale: false,
        isActiveSession: false,
      );
      expect(idleList.any((a) => a.code == 'GPS_WEAK'), isFalse);

      final activeList = RoadSafetyAdvisor.evaluate(
        enabled: true,
        telemetry: null,
        gpsState: noGps,
        nav: const NavigationSnapshot(),
        activeRideDuration: const Duration(minutes: 5),
        bleDataStale: false,
        isActiveSession: true,
      );
      expect(activeList.any((a) => a.code == 'GPS_WEAK'), isTrue);
    });

    test('GoogleMapsService 單步缺起終點座標時以折線補齊不報廢路線，且 DRIVE 備援遵守避開國道', () async {
      final capturedBodies = <Map<String, dynamic>>[];
      final mockClient = MockClient((req) async {
        if (req.url.host == 'routes.googleapis.com') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          capturedBodies.add(body);
          if (body['travelMode'] == 'TWO_WHEELER') {
            return http.Response(
              jsonEncode({
                'error': {
                  'code': 400,
                  'status': 'INVALID_ARGUMENT',
                  'message': 'TWO_WHEELER unsupported in test area',
                },
              }),
              400,
            );
          }
          // 回傳 DRIVE 路線，其中一個 step 刻意省略 startLocation/endLocation 但帶 polyline
          return http.Response(
            jsonEncode({
              'routes': [
                {
                  'distanceMeters': 1200,
                  'duration': '180s',
                  'polyline': {'encodedPolyline': '_p~iF~ps|U_ulLnnqC'},
                  'legs': [
                    {
                      'steps': [
                        {
                          'distanceMeters': 1200,
                          'staticDuration': '180s',
                          'polyline': {'encodedPolyline': '_p~iF~ps|U_ulLnnqC'},
                          'navigationInstruction': {
                            'maneuver': 'STRAIGHT',
                            'instructions': '沿道路直行',
                          },
                        },
                      ],
                    },
                  ],
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 404);
      });

      final svc = GoogleMapsService(client: mockClient);
      final route = await svc.computeRoute(
        origin: const GeoPoint(25.0339, 121.5644),
        destination: const GeoPoint(25.0477, 121.5170),
        destinationName: '測試目標',
        apiKey: 'DUMMY_UNIT_TEST_KEY',
        travelMode: 'TWO_WHEELER',
        avoidHighways: true,
      );

      expect(route.steps, isNotEmpty);
      expect(
        route.complianceMode,
        RouteComplianceMode.automobileFallbackUnverified,
      );
      expect(capturedBodies.length, 2);
      // 驗證第二次 DRIVE 備援請求同樣有帶 avoidHighways / avoidTolls
      final driveModifiers =
          capturedBodies[1]['routeModifiers'] as Map<String, dynamic>?;
      expect(driveModifiers?['avoidHighways'], isTrue);
      expect(driveModifiers?['avoidTolls'], isTrue);
    });

    testWidgets('OpenStreetMapView 起終點重合 showRoute 不拋例外且深淺色與插針標記正常', (
      tester,
    ) async {
      final mapKey = GlobalKey<OpenStreetMapViewState>();
      const samePoint = GeoPoint(25.033964, 121.564468);
      final degenerateRoute = NavRoute(
        destinationName: '原地測試點',
        origin: samePoint,
        destination: samePoint,
        totalDistanceMeters: 0,
        totalDurationSeconds: 1,
        travelMode: 'DRIVE',
        overviewPolyline: const [samePoint, samePoint],
        steps: const [
          RouteStep(
            instruction: '已抵達',
            roadHintAscii: 'ARRIVED',
            maneuver: NavManeuver.arrive,
            distanceMeters: 0,
            durationSeconds: 1,
            startLocation: samePoint,
            endLocation: samePoint,
            polyline: [samePoint, samePoint],
          ),
        ],
      );

      // 1. 先測試未導航長按插針（顯示紫色圖釘與 OSM 版權宣告）
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme(),
          home: Scaffold(
            body: OpenStreetMapView(
              key: mapKey,
              location: samePoint,
              pinnedPoint: const GeoPoint(25.035, 121.565),
              route: null,
              followUser: false,
              bottomOverlayHeight: 112,
              onTap: (_) {},
              onLongPress: (_) {},
              onUserMove: () {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);
      expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. 帶入退化重疊路線並呼叫 showRoute()：應安全改走 recenter，不拋例外
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme(),
          home: Scaffold(
            body: OpenStreetMapView(
              key: mapKey,
              location: samePoint,
              pinnedPoint: null,
              route: degenerateRoute,
              followUser: false,
              bottomOverlayHeight: 252,
              onTap: (_) {},
              onLongPress: (_) {},
              onUserMove: () {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      mapKey.currentState?.showRoute();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byIcon(Icons.location_on_rounded), findsOneWidget);
      expect(find.byIcon(Icons.push_pin_rounded), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('導航抵達目的地時隱藏頂部範例地點與 GPS 膠囊，避免遮擋終點', (tester) async {
      SharedPreferences.setMockInitialValues({
        'demo_mode': true,
        'auto_reconnect': false,
      });
      final container = ProviderContainer(
        overrides: [localDbServiceProvider.overrideWithValue(_NoopDb())],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.lightTheme(),
            home: NavigationPage(onOpenSettings: () {}),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('範例地點'), findsOneWidget);

      // 啟動近距 Demo 路線並推進座標至目的地（觸發 HelmetNavState.arrived）
      const dest = GeoPoint(25.0340, 121.5645);
      final started = await container
          .read(routingProvider.notifier)
          .startInAppNavigation(
            const PlaceSearchResult(
              placeId: 'arrived_test',
              name: '抵達測試點',
              address: '台北市信義區',
              location: dest,
              isDemo: true,
            ),
          );
      expect(started, isTrue);
      await container.read(navigationServiceProvider).updatePosition(
        currentPos: dest,
        speedKmh: 0,
        googleApiKey: '',
        travelMode: 'TWO_WHEELER',
        allowDemoFallback: true,
        onSendBleNav: (_) async => true,
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('已抵達目的地'), findsWidgets);
      expect(find.text('範例地點'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    test('Android BLE 權限判定精準區分 API 31+ 與 API 30-，不再被定位權限誤放行', () {
      // Android 12+ (API 31~35)：即使允許定位，缺 BLUETOOTH_SCAN 或 BLUETOOTH_CONNECT 仍必須回傳 false
      expect(
        BleService.evaluateAndroidBlePermissions(
          sdkInt: 35,
          scanGranted: false,
          connectGranted: true,
          locationGranted: true,
        ),
        isFalse,
      );
      expect(
        BleService.evaluateAndroidBlePermissions(
          sdkInt: 31,
          scanGranted: true,
          connectGranted: false,
          locationGranted: true,
        ),
        isFalse,
      );
      // 搭配 neverForLocation，具備附近裝置雙權限即放行（不強迫先開定位）
      expect(
        BleService.evaluateAndroidBlePermissions(
          sdkInt: 35,
          scanGranted: true,
          connectGranted: true,
          locationGranted: false,
        ),
        isTrue,
      );

      // Android 8~11 (API <= 30)：需具備定位權限才能掃描 BLE
      expect(
        BleService.evaluateAndroidBlePermissions(
          sdkInt: 30,
          scanGranted: false,
          connectGranted: false,
          locationGranted: true,
        ),
        isTrue,
      );
      expect(
        BleService.evaluateAndroidBlePermissions(
          sdkInt: 29,
          scanGranted: true,
          connectGranted: true,
          locationGranted: false,
        ),
        isFalse,
      );
    });

    test('Android BLE 連線優先權依省電模式自動切換高優先權與平衡模式', () {
      expect(
        BleService.androidPriorityForMode(PowerMode.navigation),
        ConnectionPriority.high,
      );
      expect(
        BleService.androidPriorityForMode(PowerMode.sensors),
        ConnectionPriority.high,
      );
      expect(
        BleService.androidPriorityForMode(PowerMode.emergency),
        ConnectionPriority.high,
      );
      expect(
        BleService.androidPriorityForMode(PowerMode.standby),
        ConnectionPriority.balanced,
      );
      expect(
        BleService.androidPriorityForMode(PowerMode.monitoring),
        ConnectionPriority.balanced,
      );
    });

    test('螢幕常亮條件正確聯集導航與專注騎乘，退出專注模式不誤關導航中常亮', () {
      expect(
        HelmetAppController.shouldKeepScreenOn(
          navigating: false,
          focusRidingActive: false,
        ),
        isFalse,
      );
      expect(
        HelmetAppController.shouldKeepScreenOn(
          navigating: true,
          focusRidingActive: false,
        ),
        isTrue,
      );
      expect(
        HelmetAppController.shouldKeepScreenOn(
          navigating: false,
          focusRidingActive: true,
        ),
        isTrue,
      );
      expect(
        HelmetAppController.shouldKeepScreenOn(
          navigating: true,
          focusRidingActive: true,
        ),
        isTrue,
      );
    });

    testWidgets('Android 返回鍵保護：非首頁先回儀表、首頁首次返回顯示再按一次提示且套用 Edge-to-Edge', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'demo_mode': true,
        'auto_reconnect': false,
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localDbServiceProvider.overrideWithValue(_NoopDb())],
          child: const SmartHelmetHudApp(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));

      // 確認套用透明 Edge-to-Edge SystemUiOverlayStyle
      final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
      );
      expect(region.value.statusBarColor, Colors.transparent);
      expect(region.value.systemNavigationBarColor, Colors.transparent);

      // 切換到「設定」分頁
      await tester.tap(find.text('設定'));
      await tester.pumpAndSettle();
      expect(find.text('裝置與系統設定'), findsOneWidget);

      // 按下系統返回鍵：應退回首頁（索引 0），而非結束 App
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      final navBar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(navBar.selectedIndex, 0);

      // 在首頁待機再按一次返回：顯示防誤觸退出提示 SnackBar
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('再按一次離開智慧安全帽 HUD'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('HudDisclosure 搭配 PageStorageKey 展開含 TextField 的設定群組不會與捲動狀態衝突', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'demo_mode': false,
        'auto_reconnect': false,
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localDbServiceProvider.overrideWithValue(_NoopDb())],
          child: MaterialApp(
            theme: AppTheme.lightTheme(),
            home: const SettingsPage(active: true),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));

      final navGroup = find.text('導航與騎乘');
      await tester.scrollUntilVisible(
        navGroup,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(navGroup);
      await tester.pumpAndSettle();

      expect(find.text('Google Places / Routes API 金鑰'), findsOneWidget);
      expect(find.text('導航背景運作'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    test('BLE 自動重連退避上限為 30 秒且即時重連固定 1 秒', () {
      expect(BleService.computeReconnectDelaySec(0, immediate: true), 1);
      expect(BleService.computeReconnectDelaySec(5, immediate: true), 1);
      expect(BleService.computeReconnectDelaySec(0), 1);
      expect(BleService.computeReconnectDelaySec(1), 2);
      expect(BleService.computeReconnectDelaySec(2), 4);
      expect(BleService.computeReconnectDelaySec(3), 8);
      expect(BleService.computeReconnectDelaySec(4), 15);
      expect(BleService.computeReconnectDelaySec(5), 30);
      expect(BleService.computeReconnectDelaySec(99), 30);
    });

    test('BLE 連線健康度兩段式自癒：先探活、持續無回音判定殭屍連線自動重連', () {
      const stale = Duration(seconds: 3);
      const dead = Duration(seconds: 14);
      expect(
        BleService.evaluateLinkHealth(
          silentDuration: const Duration(seconds: 2),
          staleTimeout: stale,
          deadTimeout: dead,
          canAutoRecover: true,
        ),
        BleHealthAction.healthy,
      );
      expect(
        BleService.evaluateLinkHealth(
          silentDuration: const Duration(seconds: 5),
          staleTimeout: stale,
          deadTimeout: dead,
          canAutoRecover: true,
        ),
        BleHealthAction.probeSync,
      );
      expect(
        BleService.evaluateLinkHealth(
          silentDuration: const Duration(seconds: 15),
          staleTimeout: stale,
          deadTimeout: dead,
          canAutoRecover: true,
        ),
        BleHealthAction.recoverReconnect,
      );
      // 關閉自動重連時不強制斷線，僅維持探活狀態
      expect(
        BleService.evaluateLinkHealth(
          silentDuration: const Duration(seconds: 20),
          staleTimeout: stale,
          deadTimeout: dead,
          canAutoRecover: false,
        ),
        BleHealthAction.probeSync,
      );
    });

    test('BLE 已記憶的離線設備也必須等待可用的連線名額', () async {
      final ble = BleService();
      addTearDown(ble.dispose);
      ble.setAutoReconnect(false);
      expect(ble.registerConnectedDeviceForTest(id: 'saved', name: 'Saved'), isTrue);
      await ble.disconnectDeviceForTest('saved', unexpected: true);
      for (var index = 0; index < 4; index++) {
        expect(ble.registerConnectedDeviceForTest(id: 'new-$index', name: 'Helmet $index'), isTrue);
      }
      expect(ble.connectedDevices.singleWhere((device) => device.id == 'saved').isConnected, isFalse);
      expect(ble.registerConnectedDeviceForTest(id: 'saved', name: 'Saved'), isFalse);
      expect(ble.connectedDevices.where((device) => device.isConnected), hasLength(4));
      await ble.disconnectDeviceForTest('new-0', unexpected: true);
      expect(ble.registerConnectedDeviceForTest(id: 'saved', name: 'Saved'), isTrue);
      expect(ble.connectedDevices.where((device) => device.isConnected), hasLength(4));
    });

    test('BleService 多設備並發連線：4 台上限、獨立防重放、主設備切換與斷線自動遞補', () async {
      final ble = BleService();
      addTearDown(ble.dispose);
      ble.setAutoReconnect(false);

      expect(
        ble.registerConnectedDeviceForTest(id: 'AA:01', name: 'Helmet-A'),
        isTrue,
      );
      expect(
        ble.registerConnectedDeviceForTest(id: 'AA:02', name: 'Helmet-B'),
        isTrue,
      );
      expect(
        ble.registerConnectedDeviceForTest(id: 'AA:03', name: 'Helmet-C'),
        isTrue,
      );
      expect(
        ble.registerConnectedDeviceForTest(id: 'AA:04', name: 'Helmet-D'),
        isTrue,
      );
      // 超過同時 4 台連線上限應被拒絕
      expect(
        ble.registerConnectedDeviceForTest(id: 'AA:05', name: 'Helmet-E'),
        isFalse,
      );
      expect(ble.connectedDevices.length, BleConstants.maxConcurrentConnections);
      expect(ble.diagnostics.connectedCount, 4);
      expect(ble.primaryDeviceId, 'AA:01');

      final primaryEvents = <HelmetTelemetry>[];
      final allEvents = <DeviceTelemetryEvent>[];
      final subPrimary = ble.telemetryStream.listen(primaryEvents.add);
      final subAll = ble.deviceTelemetryStream.listen(allEvents.add);
      addTearDown(() async {
        await subPrimary.cancel();
        await subAll.cancel();
      });

      // 兩台裝置各自送出相同序號 seq=42：獨立防重放視窗互不誤擋
      final pktA = _buildTestV4TelemetryPacket(seq: 42, speedKmh: 28.0);
      final pktB = _buildTestV4TelemetryPacket(seq: 42, speedKmh: 45.0);
      ble.ingestTelemetryForDeviceForTest('AA:01', pktA);
      ble.ingestTelemetryForDeviceForTest('AA:02', pktB);
      await Future<void>.delayed(Duration.zero);

      expect(ble.diagnostics.packetsReceived, 2);
      expect(ble.diagnostics.replayPacketsDropped, 0);
      expect(allEvents.length, 2);
      expect(primaryEvents.length, 1);
      expect(primaryEvents.single.speedKmh, closeTo(28.0, 0.2));

      // 同一台裝置重送 seq=42 仍須被防重放攔截
      ble.ingestTelemetryForDeviceForTest('AA:02', pktB);
      expect(ble.diagnostics.replayPacketsDropped, 1);

      // 切換主設備至 AA:02，應即時更新主設備並重推該台既有遙測
      expect(ble.setPrimaryDevice('AA:02'), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(ble.primaryDeviceId, 'AA:02');
      expect(ble.diagnostics.deviceId, 'AA:02');
      expect(ble.diagnostics.deviceName, 'Helmet-B');
      expect(primaryEvents.last.speedKmh, closeTo(45.0, 0.2));

      // 主設備非預期斷線後，自動遞補下一台在線設備，連線總數降為 3 且維持在線
      await ble.disconnectDeviceForTest('AA:02', unexpected: true);
      expect(ble.diagnostics.isConnected, isTrue);
      expect(ble.diagnostics.connectedCount, 3);
      expect(ble.primaryDeviceId, isNotNull);
      expect(ble.primaryDeviceId, isNot('AA:02'));

      // 單台手動中斷 AA:03 不影響其餘設備
      await ble.disconnectDeviceForTest('AA:03', unexpected: false);
      expect(ble.diagnostics.connectedCount, 2);
      expect(ble.diagnostics.isConnected, isTrue);
    });

    test('DeviceManager 多設備記憶清單持久化、排序與向下相容舊版 lastDeviceId', () async {
      SharedPreferences.setMockInitialValues({
        'last_device_id': 'OLD-01',
        'last_device_name': 'Helmet-Old',
      });
      final mgr = DeviceManager();
      final legacy = await mgr.load();
      expect(legacy.savedDeviceIds, ['OLD-01']);
      expect(legacy.savedDeviceNames['OLD-01'], 'Helmet-Old');

      await mgr.saveLastDevice('DEV-02', 'Helmet-2');
      await mgr.saveLastDevice('DEV-03', 'Helmet-3');
      await mgr.saveLastDevice('DEV-02', 'Helmet-2-Pro');
      final updated = await mgr.load();
      expect(updated.lastDeviceId, 'DEV-02');
      expect(updated.savedDeviceIds, ['DEV-02', 'DEV-03', 'OLD-01']);
      expect(updated.savedDeviceNames['DEV-02'], 'Helmet-2-Pro');

      await mgr.removeRememberedDevice('DEV-03');
      final pruned = await mgr.load();
      expect(pruned.savedDeviceIds, ['DEV-02', 'OLD-01']);
    });

    testWidgets('多設備 UI 與跨帽副設備緊急警報：設定頁與首頁小螢幕大字體零溢位且即時顯示副帽警報', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'demo_mode': false,
        'auto_reconnect': false,
      });
      final ble = BleService();
      addTearDown(ble.dispose);
      ble.setAutoReconnect(false);

      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1. 驗證 SettingsPage 在 2 台同時連線＋小螢幕 1.35x 字級下完整呈現多設備控制且無溢位
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localDbServiceProvider.overrideWithValue(_NoopDb()),
            bleServiceProvider.overrideWithValue(ble),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme(),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx).copyWith(
                textScaler: const TextScaler.linear(1.35),
              ),
              child: child!,
            ),
            home: const SettingsPage(active: true),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      ble.registerConnectedDeviceForTest(id: 'DEV-1', name: 'Helmet-主帽');
      ble.registerConnectedDeviceForTest(id: 'DEV-2', name: 'Helmet-副帽');
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('已連 2 台'), findsOneWidget);
      expect(find.text('已管理設備（2/4 台在線）'), findsOneWidget);
      expect(find.text('Helmet-主帽'), findsOneWidget);
      expect(find.text('Helmet-副帽'), findsOneWidget);
      expect(find.text('設為主設備'), findsOneWidget);
      expect(find.text('全部中斷'), findsOneWidget);
      expect(find.text('搜尋更多'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. 驗證 DashboardPage 顯示多台膠囊並即時偵測副設備傾倒警報，且支援一鍵切換檢視
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localDbServiceProvider.overrideWithValue(_NoopDb()),
            bleServiceProvider.overrideWithValue(ble),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme(),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx).copyWith(
                textScaler: const TextScaler.linear(1.35),
              ),
              child: child!,
            ),
            home: DashboardPage(
              onOpenNavigation: () {},
              onOpenSafety: () {},
              onOpenSettings: () {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      // 主設備正常待命，副設備觸發傾倒 12 秒倒數
      ble.registerConnectedDeviceForTest(id: 'DEV-1', name: 'Helmet-主帽');
      ble.registerConnectedDeviceForTest(id: 'DEV-2', name: 'Helmet-副帽');
      ble.ingestTelemetryForDeviceForTest(
        'DEV-1',
        _buildTestV4TelemetryPacket(seq: 1, alarmCode: 0, secondsLeft: 0),
      );
      ble.ingestTelemetryForDeviceForTest(
        'DEV-2',
        _buildTestV4TelemetryPacket(
          seq: 1,
          alarmCode: HelmetAlarmState.countdown.code,
          secondsLeft: 12,
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Helmet-副帽 傾倒倒數 · 12 秒'), findsOneWidget);
      expect(find.text('解除全部警報'), findsOneWidget);
      expect(find.text('副帽警報'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 點擊「切換檢視」立即將異常副設備切為主設備焦點
      await tester.tap(find.text('切換檢視'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(ble.primaryDeviceId, 'DEV-2');
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    test('NavigationService BLE 導航心跳保活與重連重推：防止停紅燈超過 TTL 自動失效', () async {
      final maps = GoogleMapsService();
      final nav = NavigationService(mapsService: maps);
      addTearDown(nav.dispose);

      final route = maps.buildDemoRoute(
        origin: const GeoPoint(25.033964, 121.564468),
        destination: const GeoPoint(25.047924, 121.517081),
        destinationName: '台北車站',
      );
      final packets = <NavInstructionPayload>[];
      Future<bool> send(NavInstructionPayload payload) async {
        packets.add(payload);
        return true;
      }

      await nav.startRoute(route: route, onSendBleNav: send);
      expect(packets.length, 1);
      expect(packets.last.ttlMs, BleConstants.defaultNavTtlMs);
      expect(packets.last.ttlMs, 30000);

      // 剛送完 1 秒內不重複送心跳
      final tooSoon = await nav.pushHeartbeatIfNeeded(
        send,
        now: DateTime.now().add(const Duration(seconds: 1)),
      );
      expect(tooSoon, isFalse);
      expect(packets.length, 1);

      // 超過心跳間隔（4 秒後）即使沒有新 GPS 座標也主動續傳，避免安全帽端 NAV_TTL_EXPIRED
      final sentHeartbeat = await nav.pushHeartbeatIfNeeded(
        send,
        now: DateTime.now().add(const Duration(seconds: 4)),
      );
      expect(sentHeartbeat, isTrue);
      expect(packets.length, 2);
      expect(packets.last.navState, HelmetNavState.navigating);
      expect(packets.last.seq, greaterThan(packets.first.seq));

      // 安全帽斷線重連或副設備加入後立即重推最新導航
      nav.markBleDisconnected();
      expect(nav.snapshot.syncedToOled, isFalse);
      await nav.repushCurrentToBle(send);
      expect(packets.length, 3);
      expect(nav.snapshot.syncedToOled, isTrue);

      // 導航已暫停時不應偷送正常導航心跳
      nav.pauseForLocationLoss(send);
      final afterPauseCount = packets.length;
      final skippedWhilePaused = await nav.pushHeartbeatIfNeeded(
        send,
        now: DateTime.now().add(const Duration(seconds: 10)),
      );
      expect(skippedWhilePaused, isFalse);
      expect(packets.length, afterPauseCount);
    });

    test('NavigationService 偏離重算失敗時不卡死在導航暫停，改以離線方位指引續航', () async {
      final offlineMaps = GoogleMapsService(
        client: MockClient((_) async => throw http.ClientException('offline')),
      );
      final nav = NavigationService(mapsService: offlineMaps);
      addTearDown(nav.dispose);

      const p0 = GeoPoint(25.033964, 121.564468);
      const p1 = GeoPoint(25.040000, 121.564468);
      final route = NavRoute(
        destinationName: '目的地',
        origin: p0,
        destination: p1,
        totalDistanceMeters: 670,
        totalDurationSeconds: 90,
        travelMode: 'TWO_WHEELER',
        overviewPolyline: const [p0, p1],
        steps: const [
          RouteStep(
            instruction: '往北直行',
            roadHintAscii: 'NORTH RD',
            maneuver: NavManeuver.straight,
            distanceMeters: 670,
            durationSeconds: 90,
            startLocation: p0,
            endLocation: p1,
            polyline: [p0, p1],
          ),
        ],
        isDemoRoute: false,
        complianceMode: RouteComplianceMode.googleTwoWheeler,
      );

      final packets = <NavInstructionPayload>[];
      Future<bool> send(NavInstructionPayload payload) async {
        packets.add(payload);
        return true;
      }

      await nav.startRoute(route: route, onSendBleNav: send);
      // 連續 3 次偏離路線約 120m，觸發重算且遭遇離線失敗
      const offPos = GeoPoint(25.035500, 121.565800);
      for (int i = 0; i < NavigationService.offRouteConsecutiveHits; i++) {
        await nav.updatePosition(
          currentPos: offPos,
          speedKmh: 30,
          googleApiKey: 'test',
          travelMode: 'TWO_WHEELER',
          allowDemoFallback: false,
          onSendBleNav: send,
        );
      }

      expect(nav.snapshot.isNavigating, isTrue);
      expect(nav.snapshot.isRerouting, isFalse);
      expect(nav.snapshot.guidancePaused, isFalse);
      expect(nav.snapshot.isOfflineDegraded, isTrue);
      expect(nav.snapshot.nextRoadHintAscii, startsWith('OFFLINE BRG '));
      expect(packets.last.navState, HelmetNavState.navigating);
    });

    test('無時間限制導航：路線即使超過 48 小時仍持續正常指引，不自動過期暫停', () async {
      final maps = GoogleMapsService();
      final nav = NavigationService(mapsService: maps);
      addTearDown(nav.dispose);

      const p0 = GeoPoint(25.033964, 121.564468);
      const p1 = GeoPoint(25.038000, 121.564468);
      final oldRoute = NavRoute(
        destinationName: '長途目的地',
        origin: p0,
        destination: p1,
        totalDistanceMeters: 450,
        totalDurationSeconds: 60,
        travelMode: 'TWO_WHEELER',
        overviewPolyline: const [p0, p1],
        steps: const [
          RouteStep(
            instruction: '持續往北直行',
            roadHintAscii: 'NORTH RD',
            maneuver: NavManeuver.straight,
            distanceMeters: 450,
            durationSeconds: 60,
            startLocation: p0,
            endLocation: p1,
            polyline: [p0, p1],
          ),
        ],
        isDemoRoute: false,
        complianceMode: RouteComplianceMode.googleTwoWheeler,
        computedAt: DateTime.now().subtract(const Duration(hours: 48)),
      );

      final packets = <NavInstructionPayload>[];
      Future<bool> send(NavInstructionPayload payload) async {
        packets.add(payload);
        return true;
      }

      await nav.startRoute(route: oldRoute, onSendBleNav: send);
      await nav.updatePosition(
        currentPos: const GeoPoint(25.035000, 121.564468),
        speedKmh: 35,
        googleApiKey: '',
        travelMode: 'TWO_WHEELER',
        allowDemoFallback: false,
        onSendBleNav: send,
      );

      expect(nav.snapshot.isNavigating, isTrue);
      expect(nav.snapshot.guidancePaused, isFalse);
      expect(packets.last.navState, HelmetNavState.navigating);
    });

    test('HelmetAppController.computePhoneFixMaxAge：導航中全平台無時間限制，非導航維持保鮮規則', () {
      final now = DateTime(2026, 12, 8, 11, 20, 0);
      // 導航中（macOS 桌機靜止）：無時間限制
      expect(
        HelmetAppController.computePhoneFixMaxAge(
          locationSession: LocationSession.navigation,
          navigating: true,
          recording: false,
          speedKmh: 0,
          navStartedAt: now.subtract(const Duration(hours: 12)),
          now: now,
          isMacOS: true,
        ),
        HelmetAppController.unlimitedNavFixMaxAge,
      );
      // 導航中（行動端靜止或高速皆不因時間自動失效）：無時間限制
      expect(
        HelmetAppController.computePhoneFixMaxAge(
          locationSession: LocationSession.navigation,
          navigating: true,
          recording: false,
          speedKmh: 0,
          navStartedAt: now.subtract(const Duration(hours: 6)),
          now: now,
          isMacOS: false,
        ),
        HelmetAppController.unlimitedNavFixMaxAge,
      );
      expect(
        HelmetAppController.computePhoneFixMaxAge(
          locationSession: LocationSession.navigation,
          navigating: true,
          recording: false,
          speedKmh: 65,
          navStartedAt: now.subtract(const Duration(hours: 6)),
          now: now,
          isMacOS: false,
        ),
        HelmetAppController.unlimitedNavFixMaxAge,
      );
      // 非導航地圖瀏覽維持既有規則：行動端 20 秒、macOS 10 分鐘
      expect(
        HelmetAppController.computePhoneFixMaxAge(
          locationSession: LocationSession.map,
          navigating: false,
          recording: false,
          now: now,
          isMacOS: false,
        ),
        const Duration(seconds: 20),
      );
      expect(
        HelmetAppController.computePhoneFixMaxAge(
          locationSession: LocationSession.map,
          navigating: false,
          recording: false,
          now: now,
          isMacOS: true,
        ),
        const Duration(minutes: 10),
      );
    });

    test('PhoneGpsFix receivedAt 保活：系統靜止確認回報不因微幅舊時間戳誤判過期', () {
      final now = DateTime(2026, 12, 8, 11, 25, 0);
      final rawTs = now.subtract(const Duration(seconds: 9));
      final fix = PhoneGpsFix(
        location: const GeoPoint(25.033964, 121.564468),
        accuracyMeters: 12,
        timestamp: rawTs,
        receivedAt: now,
      );
      expect(fix.isFreshAt(now, maxAge: const Duration(seconds: 12)), isTrue);
      expect(fix.timestamp, rawTs);

      final refreshed = fix.copyWithReceivedAt(
        now.add(const Duration(seconds: 8)),
      );
      expect(refreshed.timestamp, rawTs);
      expect(
        refreshed.isFreshAt(
          now.add(const Duration(seconds: 10)),
          maxAge: const Duration(seconds: 12),
        ),
        isTrue,
      );
    });
  });
}

Uint8List _buildTestV4TelemetryPacket({
  required int seq,
  int alarmCode = 0,
  int secondsLeft = 0,
  double speedKmh = 32.0,
}) {
  final buf = Uint8List(BleConstants.telemetryV4Size);
  final bd = ByteData.sublistView(buf);
  buf[0] = BleConstants.protocolVersionV4;
  buf[1] = BleConstants.pktTelemetry;
  bd.setUint16(2, seq & 0xFFFF, Endian.little);
  bd.setUint32(4, 10000 + seq * 125, Endian.little);
  const flags =
      (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4) | (1 << 9);
  bd.setUint16(8, flags, Endian.little);
  buf[10] = alarmCode;
  buf[11] = secondsLeft;
  bd.setUint16(12, (speedKmh * 10).round(), Endian.little);
  bd.setInt32(14, (25.033964 * 1000000).round(), Endian.little);
  bd.setInt32(18, (121.564468 * 1000000).round(), Endian.little);
  bd.setInt16(26, 100, Endian.little);
  bd.setInt16(28, -40, Endian.little);
  bd.setInt16(30, 990, Endian.little);
  bd.setInt16(32, 30, Endian.little);
  bd.setInt16(34, -10, Endian.little);
  buf[36] = 8;
  buf[37] = 10;
  buf[38] = 35;
  buf[39] = 0x10;
  buf[40] = 207;
  buf[41] = 0xFF;
  buf[55] = 8;
  buf[56] = 4;
  buf[57] = 3;
  bd.setUint16(58, 2500, Endian.little);
  bd.setUint16(
    64,
    BleConstants.v4FlagAuthValid | BleConstants.v4FlagImuCalibrated,
    Endian.little,
  );
  bd.setUint16(66, 1020, Endian.little);
  bd.setUint16(68, 12, Endian.little);
  final crc = HelmetProtocol.crc16Ccitt(buf, 74);
  bd.setUint16(74, crc, Endian.little);
  return buf;
}

class _NoopDb extends LocalDatabaseService {
  @override
  Future<void> close() async {}
}
