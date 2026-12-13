import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/features/riding/focus_riding_page.dart';
import 'package:smart_helmet_hud/main.dart';
import 'package:smart_helmet_hud/models/nav_models.dart';
import 'package:smart_helmet_hud/models/ride_statistics.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/providers/map_provider.dart';
import 'package:smart_helmet_hud/providers/routing_provider.dart';
import 'package:smart_helmet_hud/services/database/local_database_service.dart';
import 'package:smart_helmet_hud/services/device/device_manager.dart';
import 'package:smart_helmet_hud/services/navigation/gps_quality_manager.dart';
import 'package:smart_helmet_hud/services/maps/google_maps_service.dart';

class _EmptyStatsDb extends LocalDatabaseService {
  @override
  Future<RideStatistics> getRideStatistics({
    required DateTime start,
    required DateTime end,
    required bool isDemo,
  }) async {
    return RideStatistics.fromRows(const []);
  }
}

class _DelayedPlaceSearch extends GoogleMapsService {
  final pending = <String, Completer<List<PlaceSearchResult>>>{};

  @override
  Future<List<PlaceSearchResult>> searchPlaces({
    required String query,
    required String apiKey,
    GeoPoint? biasLocation,
    bool allowDemoFallback = false,
    bool preferAppleMapKit = false,
  }) {
    return pending.putIfAbsent(query, Completer.new).future;
  }
}

class _AppleMapViewController extends MapViewController {
  @override
  MapViewState build() =>
      const MapViewState(engine: NativeMapEngine.appleMapKit);
}

class _OsmMapViewController extends MapViewController {
  @override
  MapViewState build() =>
      const MapViewState(engine: NativeMapEngine.openStreetMap);
}

class _MapPointRoutes extends GoogleMapsService {
  final requested = Completer<void>();
  final pending = Completer<NavRoute>();
  GeoPoint? destination;
  bool? allowGoogleForRequest;

  @override
  Future<NavRoute> computeRoute({
    required GeoPoint origin,
    required GeoPoint destination,
    required String destinationName,
    required String apiKey,
    String travelMode = 'TWO_WHEELER',
    bool avoidHighways = true,
    bool allowDemoFallback = false,
    bool allowOfflineCompassFallback = true,
    bool allowGoogleRoutes = true,
  }) {
    this.destination = destination;
    allowGoogleForRequest = allowGoogleRoutes;
    requested.complete();
    return pending.future;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'demo_mode': true,
      'auto_reconnect': false,
    });
  });

  test('搜尋只顯示最新請求，清除後晚到結果不會回填', () async {
    final maps = _DelayedPlaceSearch();
    final container = ProviderContainer(
      overrides: [
        localDbServiceProvider.overrideWithValue(_EmptyStatsDb()),
        googleMapsServiceProvider.overrideWithValue(maps),
      ],
    );
    addTearDown(container.dispose);
    final ctrl = container.read(routingProvider.notifier);
    const recent = PlaceSearchResult(
      placeId: 'recent',
      name: '最近查詢',
      address: '',
      location: GeoPoint(25, 121),
    );

    final old = ctrl.searchDestination('A');
    final newer = ctrl.searchDestination('B');
    maps.pending['B']!.complete([recent]);
    await newer;
    maps.pending['A']!.complete([]);
    await old;
    expect(container.read(routingProvider).searchResults, [recent]);
    expect(container.read(routingProvider).errorMessage, isNull);

    final cleared = ctrl.searchDestination('C');
    ctrl.clearSearch();
    expect(container.read(routingProvider).isSearching, isFalse);
    maps.pending['C']!.complete([recent]);
    await cleared;
    expect(container.read(routingProvider).searchResults, isEmpty);
  });

  for (final engine in NativeMapEngine.values) {
    testWidgets('${engine.labelZh} 輕點即導航，規劃中和導航中保留原選點', (tester) async {
      final maps = _MapPointRoutes();
      final container = ProviderContainer(
        overrides: [
          localDbServiceProvider.overrideWithValue(_EmptyStatsDb()),
          googleMapsServiceProvider.overrideWithValue(maps),
          if (engine == NativeMapEngine.appleMapKit)
            mapProvider.overrideWith(_AppleMapViewController.new)
          else if (engine == NativeMapEngine.openStreetMap)
            mapProvider.overrideWith(_OsmMapViewController.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const SmartHelmetHudApp(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));

      final routing = container.read(routingProvider.notifier);
      const target = GeoPoint(25.039, 121.54);
      const other = GeoPoint(25.041, 121.55);
      expect(
        await routing.startNavigationFromMap(const GeoPoint(999, 121)),
        isFalse,
      );

      final navigation = routing.startNavigationFromMap(target);
      await maps.requested.future;
      expect(maps.destination, same(target));
      expect(maps.allowGoogleForRequest, engine == NativeMapEngine.googleMaps);
      expect(container.read(mapProvider).pinnedPoint, same(target));
      expect(container.read(routingProvider).isComputingRoute, isTrue);
      expect(await routing.startNavigationFromMap(other), isFalse);

      maps.pending.complete(
        maps.buildDemoRoute(
          origin: const GeoPoint(25.034, 121.564),
          destination: target,
          destinationName: '地圖選取位置',
        ),
      );
      expect(await navigation, isTrue);
      await tester.pump();
      final active = container.read(routingProvider).snapshot;
      expect(active.isNavigating, isTrue);
      expect(active.activeRoute?.destination, same(target));
      expect(container.read(mapProvider).pinnedPoint, isNull);
      expect(await routing.startNavigationFromMap(other), isFalse);

      await routing.stopInAppNavigation();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }

  testWidgets('小螢幕 (360x640) 搭配 1.35x 大字體走過全部主頁與次頁零溢位', (tester) async {
    // 模擬偏小螢幕（360x640 logical px）+ 系統較大文字（1.35x）
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
        child: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.35)),
            child: const SmartHelmetHudApp(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    final shell = tester.element(find.byType(NavigationBar));
    expect(MediaQuery.sizeOf(shell), const Size(360, 640));
    expect(MediaQuery.textScalerOf(shell).scale(10), closeTo(13.5, 0.001));
    expect(tester.takeException(), isNull, reason: 'Dashboard overflow');

    // 1. 儀表頁與次頁（專注騎乘、出發前檢查）
    expect(find.text('智慧安全帽 HUD'), findsOneWidget);
    await tester.tap(find.byTooltip('全螢幕專注騎乘模式'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull, reason: 'FocusRiding overflow');
    expect(find.text('退出專注'), findsOneWidget);
    await tester.tap(find.text('退出專注'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));

    await tester.scrollUntilVisible(
      find.text('出發前檢查'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('出發前檢查'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull, reason: 'Preflight overflow');
    expect(find.text('藍牙連線'), findsOneWidget);
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 2. 導航頁
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('導航'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull, reason: 'Navigation overflow');
    expect(find.text('範例地點'), findsOneWidget);

    // 3. 感測頁（2x2 網格自適應大字體）
    await tester.tap(find.descendant(
      of: find.byType(NavigationBar), matching: find.text('我的'),
    ));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('感測'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull, reason: 'Sensors overflow');
    expect(find.text('即時感測'), findsOneWidget);

    // 4. 紀錄頁與騎乘統計（含 3 個分頁：騎乘 / 警報 / 停車）
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('紀錄'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull, reason: 'Rides overflow');
    expect(find.text('騎乘紀錄'), findsOneWidget);
    await tester.tap(find.textContaining('警報 ('));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.textContaining('停車 ('));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.text('騎乘統計'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull, reason: 'RideStatistics overflow');
    expect(find.text('最近 7 天'), findsOneWidget);
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 5. 安全頁
    await tester.tap(find.descendant(
      of: find.byType(NavigationBar), matching: find.text('我的'),
    ));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('安全'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull, reason: 'Safety overflow');
    expect(find.text('安全與警報'), findsOneWidget);

    // 6. 設定頁與系統診斷
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('我的'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull, reason: 'Settings overflow');
    expect(find.text('裝置與系統設定'), findsOneWidget);
    await tester.tap(find.byTooltip('系統效能與診斷'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull, reason: 'Diagnostics overflow');
    expect(find.text('系統診斷'), findsOneWidget);

    // 釋放資源
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('感測頁在平板分割與手機寬度之間保留選取狀態', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('感測'));
    await tester.pumpAndSettle();
    for (final width in [840.0, 839.0, 1120.0, 390.0]) {
      tester.view.physicalSize = Size(width, 800);
      await tester.pumpAndSettle();
      expect(find.text('即時感測'), findsOneWidget);
      if (width >= 840) {
        expect(
          tester
              .widget<NavigationRail>(find.byType(NavigationRail))
              .selectedIndex,
          2,
        );
      } else {
        expect(
          tester
              .widget<NavigationBar>(find.byType(NavigationBar))
              .selectedIndex,
          3,
        );
      }
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('深色與大字體切換六個主頁可讀且無溢位', (tester) async {
    SharedPreferences.setMockInitialValues({
      'appearance_mode': 'dark',
      'demo_mode': true,
      'auto_reconnect': false,
    });
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2;
    tester.platformDispatcher.textScaleFactorTestValue = 1.35;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    for (final label in ['首頁', '導航', '紀錄', '我的', '感測', '安全', '設定']) {
      final tab = ['設定', '感測', '安全'].contains(label)
          ? find.text(label)
          : find.descendant(
              of: find.byType(NavigationBar),
              matching: find.text(label),
            );
      await tester.tap(tab);
      await tester.pump(const Duration(milliseconds: 350));
      expect(Theme.of(tester.element(tab)).brightness, Brightness.dark);
      expect(tester.takeException(), isNull, reason: label);
    }
    final ota = find.text('遠端更新 (OTA)');
    await tester.ensureVisible(ota);
    await tester.pumpAndSettle();
    expect(ota.hitTestable(), findsOneWidget);
    await tester.tap(ota);
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('未連線實體模式與空資料狀態清楚呈現提示與引導', (tester) async {
    SharedPreferences.setMockInitialValues({
      'demo_mode': false,
      'auto_reconnect': false,
    });

    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    // 實體未連線模式不應顯示 Demo 模擬橫幅，並提供搜尋安全帽按鈕
    expect(find.text('Demo 模擬'), findsNothing);
    expect(find.text('搜尋安全帽'), findsOneWidget);

    // 感測頁應顯示未連線引導卡
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('我的'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('感測'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('尚未連接安全帽'), findsOneWidget);

    // 紀錄頁三個分頁皆顯示清晰空狀態
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('紀錄'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('尚無騎乘紀錄'), findsOneWidget);
    await tester.tap(find.text('警報 (0)'));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('尚無警報'), findsOneWidget);
    await tester.tap(find.text('停車 (0)'));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('尚無停車位置'), findsOneWidget);

    // 安全頁應顯示未連接安全帽且強調安全帽可獨立監控
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('我的'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('安全'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('未連接安全帽'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Demo 警報倒數流程：安全頁與首頁同步高亮解除鈕並可成功解除', (tester) async {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    // 前往安全頁觸發測試倒數
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('我的'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('安全'));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('測試警報'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('測試倒數'));
    await tester.tap(find.text('測試倒數'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // 安全頁立即顯示特大解除警報按鈕
    expect(find.text('解除警報'), findsOneWidget);

    // 切回儀表首頁也應立即顯示高對比緊急警報橫幅與解除鈕
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('首頁'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('立即解除 / 靜音'), findsOneWidget);

    final emergency = find.descendant(
      of: find.byType(NavigationBar),
      matching: find.text('警報'),
    );
    await tester.tap(emergency);
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('解除警報'), findsOneWidget);
    await tester.tap(find.text('首頁'));
    await tester.pump(const Duration(milliseconds: 250));

    // 點擊解除警報後橫幅消失
    await tester.tap(find.text('立即解除 / 靜音'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('立即解除 / 靜音'), findsNothing);
    expect(find.text('我的'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('macOS 使用桌面側欄並支援 Google Maps 與 Apple 地圖自由切換', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1180, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    final rail = find.byType(NavigationRail);
    expect(rail, findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('HUD Desktop'), findsOneWidget);
    await tester.tap(find.descendant(of: rail, matching: find.text('導航')));
    await tester.pump(const Duration(milliseconds: 250));

    final mapState = container.read(mapProvider);
    expect(mapState.usesOpenStreetMap, isFalse);
    expect(
      mapState.availableEngines,
      containsAll([NativeMapEngine.googleMaps, NativeMapEngine.appleMapKit]),
    );
    expect(find.byTooltip('定位到目前位置'), findsOneWidget);
    expect(find.byTooltip('放大地圖'), findsOneWidget);
    expect(find.byTooltip('切換衛星混合圖'), findsNothing);
    expect(find.byTooltip('顯示即時路況'), findsNothing);
    expect(find.byTooltip('縮小地圖'), findsOneWidget);

    // 頂部雙引擎自由切換膠囊：可在 Google Maps 與 Apple 地圖之間即時切換
    await tester.tap(find.text('Apple 地圖'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(container.read(mapProvider).engine, NativeMapEngine.appleMapKit);

    await tester.tap(find.text('Google Maps'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(container.read(mapProvider).engine, NativeMapEngine.googleMaps);

    await tester.tap(find.byTooltip('地圖選項'));
    await tester.pumpAndSettle();
    expect(find.text('專注騎乘'), findsWidgets);
    expect(find.text('即時路況'), findsOneWidget);
    expect(find.text('切換到 Apple 地圖'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('地圖只顯示定位和選項，進階工具在小螢幕大字體下可操作', (tester) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2.0;
    tester.platformDispatcher.textScaleFactorTestValue = 1.35;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final container = ProviderContainer(
      overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('導航'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    final menu = find.byTooltip('地圖選項');
    expect(menu.hitTestable(), findsOneWidget);
    expect(find.byTooltip('定位到目前位置').hitTestable(), findsOneWidget);
    expect(find.text('即時路況'), findsNothing);
    expect(find.text('衛星混合圖'), findsNothing);
    expect(find.text('在 Google Maps 開啟'), findsNothing);
    expect(container.read(mapProvider).showOledPreview, isFalse);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('衛星混合圖'), findsOneWidget);
    expect(find.text('全覽路線'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('即時路況'));
    await tester.pumpAndSettle();
    expect(container.read(mapProvider).showTraffic, isFalse);
    expect(find.text('即時路況'), findsNothing);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('衛星混合圖'));
    await tester.pumpAndSettle();
    expect(container.read(mapProvider).layerStyle, MapLayerStyle.hybrid);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OLED 導航鏡像'));
    await tester.pumpAndSettle();
    expect(container.read(mapProvider).showOledPreview, isTrue);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Demo 導航啟動與專注騎乘同步顯示轉向與結束導航鈕', (tester) async {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    // 前往導航頁並選擇範例地點啟動導航
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('導航'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('範例地點'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('台北車站').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));

    // 導航頁應醒目顯示結束導航按鈕
    expect(find.text('結束導航'), findsOneWidget);

    // 切入全螢幕專注騎乘也應同步顯示轉向導引與結束導航鈕
    await tester.tap(find.byTooltip('地圖選項'));
    await tester.pumpAndSettle();
    expect(find.text('全覽路線'), findsOneWidget);
    expect(find.text('在 Google Maps 開啟'), findsNothing);
    await tester.tap(find.text('專注騎乘'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final focusStopBtn = find.descendant(
      of: find.byType(FocusRidingPage),
      matching: find.text('結束導航'),
    );
    expect(focusStopBtn, findsOneWidget);

    // 在專注騎乘頁即可一鍵結束導航
    await tester.tap(focusStopBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(focusStopBtn, findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('預設內嵌地圖引擎為 Google Maps 並支援圖層、路況與長按插針控制', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final ctrl = container.read(mapProvider.notifier);

    var state = container.read(mapProvider);
    expect(state.engine, NativeMapEngine.googleMaps);
    expect(state.availableEngines.first, NativeMapEngine.googleMaps);
    expect(state.layerStyle, MapLayerStyle.standard);
    expect(state.showTraffic, isTrue);

    ctrl.toggleLayerStyle();
    ctrl.toggleTraffic();
    ctrl.setPinnedPoint(const GeoPoint(25.04776, 121.51705));
    state = container.read(mapProvider);
    expect(state.layerStyle, MapLayerStyle.hybrid);
    expect(state.showTraffic, isFalse);
    expect(state.pinnedPoint, isNotNull);
    expect(state.followUser, isFalse);

    ctrl.clearPinnedPoint();
    expect(container.read(mapProvider).pinnedPoint, isNull);
  });

  test('手機定位在地圖靜止寬鬆視窗內不掉點、超過門檻仍誠實判定過期', () {
    final mgr = GpsQualityManager();
    final now = DateTime(2026, 12, 6, 23, 20, 0);
    final fix12sAgo = PhoneGpsFix(
      location: const GeoPoint(25.033964, 121.564468),
      accuracyMeters: 15.0,
      timestamp: now.subtract(const Duration(seconds: 12)),
    );

    // 導航／錄製嚴格 6 秒門檻：12 秒點應判為過期
    final strict = mgr.resolve(
      isDemoMode: false,
      telemetry: null,
      phoneFix: fix12sAgo,
      allowPhoneFallback: true,
      preference: GpsSourcePreference.auto,
      now: now,
    );
    expect(strict.location, isNull);

    // 地圖靜止瀏覽 20 秒緩衝：12 秒點仍有效，不中斷地圖定位
    final browsing = mgr.resolve(
      isDemoMode: false,
      telemetry: null,
      phoneFix: fix12sAgo,
      allowPhoneFallback: true,
      preference: GpsSourcePreference.auto,
      now: now,
      phoneFixMaxAge: const Duration(seconds: 20),
    );
    expect(browsing.location, isNotNull);
    expect(browsing.source, ActiveGpsSource.phoneFallback);
    expect(browsing.quality, GpsQualityGrade.good);
  });
}
