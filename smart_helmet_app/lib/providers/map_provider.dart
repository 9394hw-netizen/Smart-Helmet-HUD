import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/utils/geo_utils.dart';
import '../services/device/device_manager.dart';
import '../services/maps/apple_mapkit_service.dart';

/// 內嵌地圖渲染引擎（iOS / Android / macOS 全平台皆支援多引擎自由切換）
enum NativeMapEngine {
  googleMaps('Google Maps'),
  appleMapKit('Apple 地圖'),
  openStreetMap('OpenStreetMap');

  final String labelZh;
  const NativeMapEngine(this.labelZh);
}

/// 地圖圖層樣式（標準道路 / 衛星混合）
enum MapLayerStyle {
  standard('標準地圖'),
  hybrid('衛星混合');

  final String labelZh;
  const MapLayerStyle(this.labelZh);
}

/// 獨立 MapProvider 狀態（將地圖視圖控制與路由／遙測核心解耦，減少不必要重繪）
class MapViewState {
  final NativeMapEngine engine;
  final MapLayerStyle layerStyle;
  final bool followUser;
  final bool showOledPreview;
  final bool showTraffic;
  final GeoPoint? pinnedPoint;
  final String? googleMapError;
  final int googleMapGeneration;
  final int appleMapGeneration;

  const MapViewState({
    required this.engine,
    this.layerStyle = MapLayerStyle.standard,
    this.followUser = true,
    this.showOledPreview = false,
    this.showTraffic = true,
    this.pinnedPoint,
    this.googleMapError,
    this.googleMapGeneration = 0,
    this.appleMapGeneration = 0,
  });

  /// 供自動化測試驗證 Android 無金鑰回退 OSM 邏輯的平台檢查掛鉤
  @visibleForTesting
  static bool Function() isAndroidRuntime = () => !kIsWeb && Platform.isAndroid;

  /// 全平台皆可手動切換至免金鑰 OpenStreetMap；Android 缺少原生 Google Maps SDK 金鑰時亦自動回退。
  bool get usesOpenStreetMap =>
      engine == NativeMapEngine.openStreetMap ||
      (engine == NativeMapEngine.googleMaps &&
          isAndroidRuntime() &&
          !DeviceManager.nativeMapsSdkConfigured);

  /// macOS 採用原生 WKWebView 承載官方 Google Maps JavaScript API v3
  bool get usesMacGoogleMap =>
      engine == NativeMapEngine.googleMaps &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.macOS;

  List<NativeMapEngine> get availableEngines {
    final list = <NativeMapEngine>[NativeMapEngine.googleMaps];
    if (AppleMapKitService.supportsPlatformEngine) {
      list.add(NativeMapEngine.appleMapKit);
    }
    list.add(NativeMapEngine.openStreetMap);
    return list;
  }

  MapViewState copyWith({
    NativeMapEngine? engine,
    MapLayerStyle? layerStyle,
    bool? followUser,
    bool? showOledPreview,
    bool? showTraffic,
    GeoPoint? pinnedPoint,
    bool clearPinnedPoint = false,
    String? googleMapError,
    bool clearGoogleMapError = false,
    int? googleMapGeneration,
    int? appleMapGeneration,
  }) {
    return MapViewState(
      engine: engine ?? this.engine,
      layerStyle: layerStyle ?? this.layerStyle,
      followUser: followUser ?? this.followUser,
      showOledPreview: showOledPreview ?? this.showOledPreview,
      showTraffic: showTraffic ?? this.showTraffic,
      pinnedPoint: clearPinnedPoint ? null : (pinnedPoint ?? this.pinnedPoint),
      googleMapError: clearGoogleMapError
          ? null
          : (googleMapError ?? this.googleMapError),
      googleMapGeneration: googleMapGeneration ?? this.googleMapGeneration,
      appleMapGeneration: appleMapGeneration ?? this.appleMapGeneration,
    );
  }
}

class MapViewController extends Notifier<MapViewState> {
  static const _kPreferredEngineKey = 'preferred_map_engine';
  bool _loadedPreference = false;
  bool _userChangedEngine = false;

  @override
  MapViewState build() {
    if (!_loadedPreference) {
      _loadedPreference = true;
      unawaited(_restorePreferredEngine());
    }
    // 預設 Google Maps；macOS 與 iOS 隨時可一鍵切換 Apple 地圖並記住偏好
    return const MapViewState(engine: NativeMapEngine.googleMaps);
  }

  Future<void> _restorePreferredEngine() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_kPreferredEngineKey);
      if (!ref.mounted || _userChangedEngine || saved == null) return;
      final parsed = NativeMapEngine.values.where((e) => e.name == saved);
      if (parsed.isEmpty) return;
      final target = parsed.first;
      if (state.availableEngines.contains(target) && state.engine != target) {
        state = state.copyWith(
          engine: target,
          clearGoogleMapError: true,
          googleMapGeneration: state.googleMapGeneration + 1,
          appleMapGeneration: state.appleMapGeneration + 1,
        );
      }
    } catch (_) {}
  }

  Future<void> _persistPreferredEngine(NativeMapEngine engine) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPreferredEngineKey, engine.name);
    } catch (_) {}
  }

  /// 當原生層回報 Google Maps SDK 金鑰已就緒或使用者更新本機 API Key 時觸發地圖重繪
  void refreshNativeMapsAvailability() {
    if (state.engine == NativeMapEngine.googleMaps) {
      state = state.copyWith(
        clearGoogleMapError: true,
        googleMapGeneration: state.googleMapGeneration + 1,
      );
    }
  }

  /// 直接指定切換地圖引擎（Google Maps ↔ Apple 地圖）
  void setEngine(NativeMapEngine next) {
    if (!state.availableEngines.contains(next) || state.engine == next) return;
    _userChangedEngine = true;
    state = state.copyWith(
      engine: next,
      clearGoogleMapError: true,
      googleMapGeneration: state.googleMapGeneration + 1,
      appleMapGeneration: state.appleMapGeneration + 1,
    );
    unawaited(_persistPreferredEngine(next));
  }

  void cycleEngine() {
    final list = state.availableEngines;
    if (list.length <= 1) return;
    final idx = list.indexOf(state.engine);
    setEngine(list[(idx + 1) % list.length]);
  }

  void setGoogleMapError(String? message) {
    if (message == null || message.isEmpty) {
      if (state.googleMapError != null) {
        state = state.copyWith(clearGoogleMapError: true);
      }
    } else {
      state = state.copyWith(googleMapError: message);
    }
  }

  void toggleLayerStyle() {
    state = state.copyWith(
      layerStyle: state.layerStyle == MapLayerStyle.standard
          ? MapLayerStyle.hybrid
          : MapLayerStyle.standard,
    );
  }

  void setPinnedPoint(GeoPoint? point) {
    if (point == null) {
      state = state.copyWith(clearPinnedPoint: true);
    } else {
      state = state.copyWith(pinnedPoint: point, followUser: false);
    }
  }

  void clearPinnedPoint() {
    if (state.pinnedPoint != null) {
      state = state.copyWith(clearPinnedPoint: true);
    }
  }

  void setFollowUser(bool follow) {
    if (state.followUser != follow) {
      state = state.copyWith(followUser: follow);
    }
  }

  void toggleOledPreview() {
    state = state.copyWith(showOledPreview: !state.showOledPreview);
  }

  void toggleTraffic() {
    state = state.copyWith(showTraffic: !state.showTraffic);
  }
}

final mapProvider = NotifierProvider<MapViewController, MapViewState>(
  MapViewController.new,
);
