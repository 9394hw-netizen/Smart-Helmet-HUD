import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/nav_models.dart';

class OpenStreetMapView extends StatefulWidget {
  const OpenStreetMapView({
    super.key,
    required this.location,
    required this.pinnedPoint,
    required this.route,
    required this.followUser,
    required this.bottomOverlayHeight,
    required this.onTap,
    required this.onLongPress,
    required this.onUserMove,
    this.createTileProvider,
  });

  final GeoPoint? location;
  final GeoPoint? pinnedPoint;
  final NavRoute? route;
  final bool followUser;
  final double bottomOverlayHeight;
  final ValueChanged<GeoPoint> onTap;
  final ValueChanged<GeoPoint> onLongPress;
  final VoidCallback onUserMove;
  final TileProvider Function()? createTileProvider;

  @override
  State<OpenStreetMapView> createState() => OpenStreetMapViewState();
}

class OpenStreetMapViewState extends State<OpenStreetMapView> {
  final _map = MapController();
  int _tileGeneration = 0;
  late TileLayer _tiles;
  bool? _useHighDensityTiles;
  bool _tileLoadFailed = false;
  bool _tileFailureScheduled = false;
  bool _ready = false;
  DateTime? _lastFollowAt;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final useHighDensityTiles =
        defaultTargetPlatform == TargetPlatform.android &&
        MediaQuery.devicePixelRatioOf(context) >= 2;
    if (useHighDensityTiles == _useHighDensityTiles) return;
    _useHighDensityTiles = useHighDensityTiles;
    _replaceTiles();
  }

  @override
  void didUpdateWidget(OpenStreetMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final routeChanged = oldWidget.route != widget.route;
    final locationChanged =
        oldWidget.location?.lat != widget.location?.lat ||
        oldWidget.location?.lng != widget.location?.lng;
    if (routeChanged || (widget.followUser && locationChanged)) {
      _scheduleCameraUpdate(fitRoute: routeChanged);
    }
  }

  void _scheduleCameraUpdate({required bool fitRoute}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_ready) return;
      if (fitRoute && widget.route != null) {
        showRoute();
        return;
      }
      final location = widget.location;
      if (!widget.followUser || location == null) return;
      final now = DateTime.now();
      final lastFollowAt = _lastFollowAt;
      if (lastFollowAt != null &&
          now.difference(lastFollowAt) < const Duration(seconds: 1)) {
        return;
      }
      _lastFollowAt = now;
      _map.move(_latLng(location), _map.camera.zoom);
    });
  }

  void recenter(GeoPoint location) {
    if (!_ready) return;
    _lastFollowAt = DateTime.now();
    _map.move(_latLng(location), 16);
  }

  void showRoute() {
    final route = widget.route;
    if (!_ready || route == null) return;
    final points = [...route.overviewPolyline, route.origin, route.destination];
    var minLat = points.first.lat;
    var maxLat = points.first.lat;
    var minLng = points.first.lng;
    var maxLng = points.first.lng;
    for (final p in points) {
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lng < minLng) minLng = p.lng;
      if (p.lng > maxLng) maxLng = p.lng;
    }
    // 防護起終點近乎重合導致 CameraFit 邊界退化
    if ((maxLat - minLat).abs() < 0.0001 && (maxLng - minLng).abs() < 0.0001) {
      recenter(route.destination);
      return;
    }
    final size = _map.camera.nonRotatedSize;
    if (size.isEmpty) return;
    final side = math.min(32.0, size.width * 0.2);
    final top = math.min(154.0, size.height * 0.30);
    final bottom = math.min(
      widget.bottomOverlayHeight + 24,
      size.height * 0.8 - top,
    );
    _map.fitCamera(
      CameraFit.coordinates(
        coordinates: points.map(_latLng).toList(),
        padding: EdgeInsets.fromLTRB(side, top, side, bottom),
        maxZoom: 17,
      ),
    );
  }

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  /// 深色模式柔和降眩夜間地圖濾鏡（反轉亮度並微調冷藍基調，保留道路辨識度）
  static const ColorFilter _darkMapTileFilter = ColorFilter.matrix(<double>[
    -0.82,
    0,
    0,
    0,
    224,
    0,
    -0.80,
    0,
    0,
    228,
    0,
    0,
    -0.74,
    0,
    236,
    0,
    0,
    0,
    1,
    0,
  ]);

  TileLayer _buildTiles(int generation) => TileLayer(
    key: ValueKey(generation),
    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    userAgentPackageName: 'tw.smarthelmet.smart_helmet_hud',
    tileProvider: widget.createTileProvider?.call(),
    // The standard OSM server serves 256 px images. FlutterMap combines
    // visible tiles from the next zoom level on high-density Android screens.
    retinaMode: _useHighDensityTiles == true,
    panBuffer: 0,
    evictErrorTileStrategy: EvictErrorTileStrategy.notVisible,
    errorTileCallback: (_, _, _) => _showTileFailure(generation),
    tileBuilder: (context, tile, _) =>
        Theme.of(context).brightness == Brightness.dark
        ? ColorFiltered(colorFilter: _darkMapTileFilter, child: tile)
        : tile,
  );

  void _showTileFailure(int generation) {
    if (!mounted ||
        generation != _tileGeneration ||
        _tileLoadFailed ||
        _tileFailureScheduled) {
      return;
    }
    _tileFailureScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (!mounted || generation != _tileGeneration) return;
      _tileFailureScheduled = false;
      setState(() => _tileLoadFailed = true);
    });
    binding.ensureVisualUpdate();
  }

  void _replaceTiles() {
    _tileLoadFailed = false;
    _tileFailureScheduled = false;
    _tiles = _buildTiles(++_tileGeneration);
  }

  void _pinPoint(TapPosition _, LatLng point) {
    widget.onLongPress(GeoPoint(point.latitude, point.longitude));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.hudColors;
    final route = widget.route;
    final location = widget.location;
    final destPoint = route?.destination;
    final pinPoint = route == null ? widget.pinnedPoint : null;
    final highDensity = _useHighDensityTiles == true;

    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: _latLng(
          location ?? const GeoPoint(25.033964, 121.564468),
        ),
        initialZoom: highDensity ? 16 : 15.5,
        // High-density tiles at camera zoom 18 already use OSM zoom 19.
        maxZoom: highDensity ? 18 : 19,
        onMapReady: () {
          _ready = true;
          _scheduleCameraUpdate(fitRoute: true);
        },
        onTap: (_, point) =>
            widget.onTap(GeoPoint(point.latitude, point.longitude)),
        onLongPress: _pinPoint,
        onSecondaryTap: _pinPoint,
        onPositionChanged: (_, byGesture) {
          if (byGesture) widget.onUserMove();
        },
      ),
      children: [
        _tiles,
        if (route != null && route.overviewPolyline.length >= 2)
          PolylineLayer(
            polylines: [
              Polyline(
                points: route.overviewPolyline.map(_latLng).toList(),
                strokeWidth: 6,
                borderStrokeWidth: 2,
                borderColor: Colors.white,
                color: route.isVerifiedTwoWheeler
                    ? colors.info
                    : colors.warning,
              ),
            ],
          ),
        MarkerLayer(
          markers: [
            if (location != null)
              Marker(
                point: _latLng(location),
                width: 30,
                height: 30,
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colors.info.withValues(alpha: 0.22),
                  ),
                  alignment: Alignment.center,
                  child: Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: colors.info,
                      border: Border.all(color: Colors.white, width: 2.5),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x40000000),
                          blurRadius: 4,
                          offset: Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (pinPoint != null)
              Marker(
                point: _latLng(pinPoint),
                width: 36,
                height: 36,
                alignment: Alignment.topCenter,
                child: Icon(
                  Icons.push_pin_rounded,
                  color: colors.accent,
                  size: 32,
                ),
              ),
            if (destPoint != null)
              Marker(
                point: _latLng(destPoint),
                width: 40,
                height: 40,
                alignment: Alignment.topCenter,
                child: Icon(
                  Icons.location_on_rounded,
                  color: colors.danger,
                  size: 38,
                ),
              ),
          ],
        ),
        Padding(
          padding: EdgeInsets.only(bottom: widget.bottomOverlayHeight),
          child: SimpleAttributionLayer.singleLink(
            alignment: Alignment.bottomLeft,
            text: '© OpenStreetMap contributors',
            backgroundColor: Theme.of(context).colorScheme.surface
                .withValues(alpha: 0.92),
            onTap: () => launchUrl(
              Uri.https('www.openstreetmap.org', '/copyright'),
              mode: LaunchMode.externalApplication,
            ),
          ),
        ),
        if (_tileLoadFailed)
          Positioned(
            left: 8,
            bottom: widget.bottomOverlayHeight + 28,
            child: Material(
              elevation: 2,
              color: Theme.of(context).colorScheme.surface,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: TextButton.icon(
                onPressed: () => setState(_replaceTiles),
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('底圖未完整載入 · 重試'),
              ),
            ),
          ),
      ],
    );
  }

  static LatLng _latLng(GeoPoint point) => LatLng(point.lat, point.lng);
}
