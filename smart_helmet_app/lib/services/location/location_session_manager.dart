import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

enum LocationSession { off, map, rideBackup, navigation }

/// 手機定位服務與權限狀態（供 UI 提供明確提示與一鍵導向設定）
enum LocationAccessStatus {
  unknown('尚未檢查定位權限'),
  ready('定位權限已開啟'),
  serviceDisabled('手機定位服務已關閉'),
  denied('尚未授予定位權限'),
  deniedForever('定位權限已遭永久拒絕'),
  unsupported('此環境不支援系統定位');

  final String labelZh;
  const LocationAccessStatus(this.labelZh);

  bool get needsUserAction =>
      this == LocationAccessStatus.serviceDisabled ||
      this == LocationAccessStatus.denied ||
      this == LocationAccessStatus.deniedForever;
}

typedef OpenLocationStream = Future<Stream<Position>?> Function(
  LocationSession session,
  bool mayPrompt,
);

class LocationSessionManager {
  LocationSessionManager({OpenLocationStream? open})
    : _open = open ?? _openPlatformStream;

  final OpenLocationStream _open;
  StreamSubscription<Position>? _subscription;
  Future<void>? _transition;
  Future<Position?>? _singleFix;
  LocationSession _requested = LocationSession.off;
  LocationSession active = LocationSession.off;
  LocationAccessStatus accessStatus = LocationAccessStatus.unknown;
  bool _foreground = false;
  bool _disposed = false;
  int _requestGeneration = 0;
  int _activeGeneration = 0;

  static LocationSession choose({
    required bool demo,
    required bool foreground,
    required bool mapVisible,
    required bool navigating,
    required bool recording,
    required bool phoneFallback,
    required bool helmetUsable,
  }) {
    if (demo) return LocationSession.off;
    if (navigating) return LocationSession.navigation;
    if (recording && phoneFallback && !helmetUsable) {
      return LocationSession.rideBackup;
    }
    return foreground && mapVisible ? LocationSession.map : LocationSession.off;
  }

  /// 檢查目前定位服務與權限狀態（可選是否彈出系統授權對話框）
  Future<LocationAccessStatus> checkAccessStatus({
    bool requestPermission = false,
  }) async {
    final status = await _checkPlatformAccess(mayPrompt: requestPermission);
    accessStatus = status;
    return status;
  }

  /// 引導使用者開啟系統定位設定或 App 權限設定
  Future<bool> openSystemSettings() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return false;
    }
    try {
      if (accessStatus == LocationAccessStatus.serviceDisabled) {
        return await Geolocator.openLocationSettings();
      }
      return await Geolocator.openAppSettings();
    } catch (_) {
      return false;
    }
  }

  Future<void> reconcile(
    LocationSession desired, {
    required bool foreground,
    required void Function(Position) onPosition,
    required void Function(Object) onError,
  }) {
    if (_disposed) return Future.value();
    if (desired != _requested) _requestGeneration++;
    _requested = desired;
    _foreground = foreground;
    return _transition ??= Future<void>.microtask(() async {
      while (!_disposed &&
          (active != _requested || _activeGeneration != _requestGeneration)) {
        final target = _requested;
        final generation = _requestGeneration;
        _activeGeneration = generation;
        active = LocationSession.off;
        final previous = _subscription;
        _subscription = null;
        await previous?.cancel();
        if (target == LocationSession.off ||
            _disposed ||
            generation != _requestGeneration) {
          continue;
        }
        try {
          final stream = await _open(target, _foreground);
          if (_disposed || generation != _requestGeneration) continue;
          if (stream == null) {
            final status = await _checkPlatformAccess(mayPrompt: false);
            if (_disposed || generation != _requestGeneration) continue;
            accessStatus = status;
            break;
          }
          accessStatus = LocationAccessStatus.ready;
          _subscription = stream.listen(
            (position) {
              if (!_disposed && generation == _requestGeneration) {
                onPosition(position);
              }
            },
            onError: (Object error) {
              if (!_disposed && generation == _requestGeneration) {
                onError(error);
              }
            },
            onDone: () {
              if (_disposed || generation != _requestGeneration) return;
              _subscription = null;
              active = LocationSession.off;
              onError(StateError('Location stream ended'));
            },
          );
          active = target;
        } catch (error) {
          if (!_disposed && generation == _requestGeneration) {
            onError(error);
            break;
          }
        }
      }
    }).whenComplete(() => _transition = null);
  }

  Future<Position?> oneFix({bool mayPrompt = true}) {
    if (_disposed) return Future.value();
    return _singleFix ??= Future<Position?>(() async {
      try {
        final status = await checkAccessStatus(requestPermission: mayPrompt);
        if (_disposed || status != LocationAccessStatus.ready) return null;
        try {
          return await Geolocator.getCurrentPosition(
            locationSettings: LocationSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: Duration(seconds: Platform.isMacOS ? 4 : 8),
            ),
          );
        } catch (_) {
          // macOS locationd 每 300 秒才主動掃描一次 Wi-Fi 定位，且 geolocator_apple 會跳過
          // 超過 5 秒的快取位置導致 getCurrentPosition 逾時；靜止桌面環境改採系統最新已知位置。
          if (Platform.isMacOS) {
            return await Geolocator.getLastKnownPosition();
          }
          return null;
        }
      } catch (_) {
        return null;
      }
    }).whenComplete(() => _singleFix = null);
  }

  Future<void> dispose() async {
    _disposed = true;
    _requested = LocationSession.off;
    await _transition;
    await _subscription?.cancel();
    _subscription = null;
    active = LocationSession.off;
  }

  static Future<LocationAccessStatus> _checkPlatformAccess({
    required bool mayPrompt,
  }) async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return LocationAccessStatus.unsupported;
    }
    if (!await Geolocator.isLocationServiceEnabled()) {
      return LocationAccessStatus.serviceDisabled;
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied && mayPrompt) {
      permission = await Geolocator.requestPermission();
    }
    return switch (permission) {
      LocationPermission.always ||
      LocationPermission.whileInUse => LocationAccessStatus.ready,
      LocationPermission.deniedForever => LocationAccessStatus.deniedForever,
      LocationPermission.denied ||
      LocationPermission.unableToDetermine => LocationAccessStatus.denied,
    };
  }

  static Future<Stream<Position>?> _openPlatformStream(
    LocationSession session,
    bool mayPrompt,
  ) async {
    final status = await _checkPlatformAccess(mayPrompt: mayPrompt);
    if (status != LocationAccessStatus.ready) return null;
    final navigation = session == LocationSession.navigation;
    final background = session != LocationSession.map;
    // 地圖前景瀏覽時採 0m distanceFilter 與禁止自動暫停，避免靜止或等紅燈 6 秒後無新座標而被判定過期
    final distance = 0;
    final settings = (Platform.isIOS || Platform.isMacOS)
        ? AppleSettings(
            accuracy: navigation
                ? LocationAccuracy.bestForNavigation
                : LocationAccuracy.high,
            activityType: background
                ? ActivityType.automotiveNavigation
                : ActivityType.other,
            distanceFilter: distance,
            pauseLocationUpdatesAutomatically: false,
            showBackgroundLocationIndicator: Platform.isIOS && background,
            allowBackgroundLocationUpdates: Platform.isIOS && background,
          )
        : Platform.isAndroid
        ? AndroidSettings(
            accuracy: navigation
                ? LocationAccuracy.bestForNavigation
                : LocationAccuracy.high,
            distanceFilter: distance,
            intervalDuration: Duration(seconds: navigation ? 1 : 2),
          )
        : LocationSettings(distanceFilter: distance);
    return Geolocator.getPositionStream(locationSettings: settings);
  }
}
