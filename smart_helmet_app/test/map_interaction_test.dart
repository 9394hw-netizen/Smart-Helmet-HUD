import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/features/navigation/navigation_page.dart';
import 'package:smart_helmet_hud/features/navigation/open_street_map_view.dart';
import 'package:smart_helmet_hud/models/nav_models.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/providers/map_provider.dart';
import 'package:smart_helmet_hud/services/device/device_manager.dart';
import 'package:smart_helmet_hud/services/location/location_session_manager.dart';

class _FailedImage extends ImageProvider<_FailedImage> {
  @override
  Future<_FailedImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _FailedImage key,
    ImageDecoderCallback decode,
  ) {
    return OneFrameImageStreamCompleter(
      Future<ImageInfo>.error(StateError('Tile request failed')),
    );
  }
}

class _TileProvider extends TileProvider {
  _TileProvider(this.image);

  final ImageProvider image;
  bool disposed = false;

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      image;

  @override
  void dispose() => disposed = true;
}

class _PendingLocation extends HelmetAppController {
  var result = Completer<GeoPoint?>();
  int requests = 0;

  @override
  HelmetAppState build() => const HelmetAppState(
    settings: DeviceSettingsState(demoMode: false),
    navigationTabActive: true,
    locationAccessStatus: LocationAccessStatus.ready,
  );

  @override
  Future<GeoPoint?> requestImmediatePhoneLocation({
    bool switchToLiveIfDemo = false,
  }) {
    requests++;
    return result.future;
  }
}

void main() {
  final blankTile = MemoryImage(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
      'AAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=',
    ),
  );

  testWidgets('高密度 Android 讀取較細的圖磚，並限制過度放大', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final providers = <_TileProvider>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OpenStreetMapView(
            location: const GeoPoint(25.03, 121.56),
            pinnedPoint: null,
            route: null,
            followUser: false,
            bottomOverlayHeight: 12,
            onTap: (_) {},
            onLongPress: (_) {},
            onUserMove: () {},
            createTileProvider: () {
              final provider = _TileProvider(blankTile);
              providers.add(provider);
              return provider;
            },
          ),
        ),
      ),
    );
    final layer = find.byType(TileLayer);
    final map = find.byType(FlutterMap);
    expect(
      tester.widget<TileLayer>(layer).resolvedRetinaMode,
      RetinaMode.disabled,
    );
    expect(tester.widget<FlutterMap>(map).options.maxZoom, 19);

    tester.view.devicePixelRatio = 3;
    await tester.pumpAndSettle();
    final sharp = tester.widget<TileLayer>(layer);
    expect(sharp.resolvedRetinaMode, RetinaMode.simulation);
    expect(sharp.tileDimension, 128);
    expect(sharp.zoomOffset, 1);
    expect(sharp.maxNativeZoom, 18);
    expect(sharp.panBuffer, 0);
    expect(tester.widget<FlutterMap>(map).options.maxZoom, 18);
    expect(providers, hasLength(2));
    expect(providers.first.disposed, isTrue);
  });

  testWidgets('底圖重試會釋放舊資源並保留視野，左右鍵各有用途', (tester) async {
    final providers = <_TileProvider>[];
    final taps = <GeoPoint>[];
    final pins = <GeoPoint>[];
    Widget app(GeoPoint location) => MaterialApp(
      home: Scaffold(
        body: OpenStreetMapView(
          location: location,
          pinnedPoint: null,
          route: null,
          followUser: false,
          bottomOverlayHeight: 12,
          onTap: taps.add,
          onLongPress: pins.add,
          onUserMove: () {},
          createTileProvider: () {
            final provider = _TileProvider(
              providers.isEmpty ? _FailedImage() : blankTile,
            );
            providers.add(provider);
            return provider;
          },
        ),
      ),
    );

    await tester.pumpWidget(app(const GeoPoint(25, 121.5)));
    await tester.pumpAndSettle();
    final retry = find.text('底圖未完整載入 · 重試');
    expect(retry, findsOneWidget);

    await tester.pumpWidget(app(const GeoPoint(25.01, 121.5)));
    expect(providers, hasLength(1));
    final map = tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .mapController!;
    map.move(const LatLng(25.02, 121.51), 15);
    await tester.pumpAndSettle();

    final target = tester.getCenter(find.byType(FlutterMap));
    await tester.tapAt(
      target,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(pins.single.lat, closeTo(25.02, 0.0001));
    expect(taps, isEmpty);
    await tester.tapAt(target, kind: PointerDeviceKind.mouse);
    await tester.pump(kDoubleTapTimeout);
    await tester.pumpAndSettle();
    expect(taps.single.lng, closeTo(121.51, 0.0001));

    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(providers, hasLength(2));
    expect(providers.first.disposed, isTrue);
    expect(map.camera.center, const LatLng(25.02, 121.51));
    expect(map.camera.zoom, 15);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(providers.last.disposed, isTrue);
  });

  testWidgets('小視窗全覽路線會將起終點放在底部卡片上方', (tester) async {
    tester.view.physicalSize = const Size(360, 460);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const origin = GeoPoint(25.07, 121.51);
    const destination = GeoPoint(24.95, 121.52);
    const bottom = 210.0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OpenStreetMapView(
            location: origin,
            pinnedPoint: null,
            route: const NavRoute(
              destinationName: '目的地',
              origin: origin,
              destination: destination,
              totalDistanceMeters: 15000,
              totalDurationSeconds: 1500,
              travelMode: 'DRIVE',
              overviewPolyline: [origin, destination],
              steps: [],
            ),
            followUser: false,
            bottomOverlayHeight: bottom,
            onTap: (_) {},
            onLongPress: (_) {},
            onUserMove: () {},
            createTileProvider: () => _TileProvider(blankTile),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final map = tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .mapController!;
    final camera = map.camera;
    final start = camera.latLngToScreenOffset(const LatLng(25.07, 121.51));
    final end = camera.latLngToScreenOffset(const LatLng(24.95, 121.52));
    expect(start.dy, greaterThan(100));
    expect(end.dy, lessThan(460 - bottom));
  });

  testWidgets('定位失敗保留選點，晚到的定位不會覆蓋新選點', (tester) async {
    final controller = _PendingLocation();
    final container = ProviderContainer(
      overrides: [helmetAppProvider.overrideWith(() => controller)],
    );
    addTearDown(container.dispose);
    final map = container.read(mapProvider.notifier);
    const firstPin = GeoPoint(25, 121.5);
    const secondPin = GeoPoint(25.01, 121.51);
    map.setPinnedPoint(firstPin);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: NavigationPage(onOpenSettings: () {})),
      ),
    );
    final recenter = find.byTooltip('定位到目前位置');
    await tester.tap(recenter);
    await tester.pump();
    await tester.tap(recenter);
    expect(controller.requests, 1);
    controller.result.complete(null);
    await tester.pump();
    expect(container.read(mapProvider).pinnedPoint, firstPin);
    expect(container.read(mapProvider).followUser, isFalse);
    expect(find.text('目前取不到定位，請稍後再試。'), findsOneWidget);

    controller.result = Completer<GeoPoint?>();
    await tester.tap(recenter);
    await tester.pump();
    map.setPinnedPoint(secondPin);
    controller.result.complete(const GeoPoint(25.02, 121.52));
    await tester.pump();
    expect(container.read(mapProvider).pinnedPoint, secondPin);
    expect(container.read(mapProvider).followUser, isFalse);

    controller.result = Completer<GeoPoint?>();
    await tester.tap(recenter);
    await tester.pump();
    controller.result.complete(const GeoPoint(25.02, 121.52));
    await tester.pump();
    expect(container.read(mapProvider).pinnedPoint, isNull);
    expect(container.read(mapProvider).followUser, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
