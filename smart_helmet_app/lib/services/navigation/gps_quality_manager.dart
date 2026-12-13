import 'package:flutter/foundation.dart';

import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../device/device_manager.dart';

/// 定位資料品質分級（依真實衛星數、HDOP、手機定位精度與資料新鮮度判定，絕不虛構）
enum GpsQualityGrade {
  excellent('優', 4),
  good('良', 3),
  fair('普通', 2),
  poor('偏弱', 1),
  invalid('無效', 0);

  final String labelZh;
  final int score;
  const GpsQualityGrade(this.labelZh, this.score);
}

enum ActiveGpsSource {
  none('尚未取得定位'),
  helmetNeo6m('安全帽 NEO-6M GPS'),
  phoneFallback('手機定位'),
  demoSimulated('模擬定位 (Demo)');

  final String _labelZh;
  const ActiveGpsSource(this._labelZh);

  String get labelZh =>
      this == phoneFallback && defaultTargetPlatform == TargetPlatform.macOS
      ? 'Mac 定位'
      : _labelZh;
}

/// 手機端即時 GPS 定位快照（保留真實精度與硬體時間戳，並可記錄 App 實際收訊時刻以防靜止誤判過期）
class PhoneGpsFix {
  final GeoPoint location;
  final double accuracyMeters;
  final double? speedKmh;
  final double? headingDeg;
  final DateTime timestamp;
  final DateTime? receivedAt;

  const PhoneGpsFix({
    required this.location,
    required this.accuracyMeters,
    this.speedKmh,
    this.headingDeg,
    required this.timestamp,
    this.receivedAt,
  });

  DateTime get freshnessTimestamp => receivedAt ?? timestamp;

  PhoneGpsFix copyWithReceivedAt(DateTime receivedAt) => PhoneGpsFix(
    location: location,
    accuracyMeters: accuracyMeters,
    speedKmh: speedKmh,
    headingDeg: headingDeg,
    timestamp: timestamp,
    receivedAt: receivedAt,
  );

  bool isFreshAt(DateTime now, {Duration maxAge = const Duration(seconds: 6)}) {
    final age = now.difference(freshnessTimestamp);
    return age >= const Duration(seconds: -2) && age <= maxAge;
  }
}

/// 經品質判定與防跳點過濾後之最終定位結果
class ResolvedGpsState {
  final GeoPoint? location;
  final ActiveGpsSource source;
  final GpsQualityGrade quality;
  final double? speedKmh;
  final double? headingDeg;
  final String qualityDetail;
  final String switchReason;
  final bool isStale;
  final bool rejectedJump;

  const ResolvedGpsState({
    required this.location,
    required this.source,
    required this.quality,
    this.speedKmh,
    this.headingDeg,
    required this.qualityDetail,
    required this.switchReason,
    this.isStale = false,
    this.rejectedJump = false,
  });
}

/// GPS 資料品質判定、反跳點過濾與多來源智慧切換引擎
class GpsQualityManager {
  static const double maxPlausibleSpeedKmh = 260.0;

  GeoPoint? _lastAcceptedPoint;
  DateTime? _lastAcceptedAt;
  GeoPoint? _pendingJumpPoint;
  DateTime? _pendingAt;
  ActiveGpsSource? _pendingSource;
  int _consecutiveJumpRejects = 0;

  void resetFilter() {
    _lastAcceptedPoint = null;
    _lastAcceptedAt = null;
    _clearPending();
  }

  void _clearPending() {
    _pendingJumpPoint = null;
    _pendingAt = null;
    _pendingSource = null;
    _consecutiveJumpRejects = 0;
  }

  static bool _validCoordinates(double lat, double lng) =>
      lat.isFinite && lng.isFinite && lat.abs() <= 90 && lng.abs() <= 180;

  /// 評估安全帽 NEO-6M GPS 品質
  static (GpsQualityGrade, String) evaluateHelmetQuality(
    HelmetTelemetry? t,
    DateTime now,
  ) {
    if (t == null || !t.gpsFix || t.latitude == null || t.longitude == null) {
      return (GpsQualityGrade.invalid, '安全帽未鎖定衛星');
    }
    if (!_validCoordinates(t.latitude!, t.longitude!) || t.isExpiredAt(now)) {
      return (GpsQualityGrade.invalid, '安全帽 GPS 資料已過期');
    }

    final hdop = t.gpsHdop;
    final sats = t.satsUsed;
    if (hdop != null) {
      if (sats >= 8 && hdop <= 1.5) {
        return (
          GpsQualityGrade.excellent,
          '衛星 $sats 顆 · HDOP ${hdop.toStringAsFixed(1)}',
        );
      }
      if (sats >= 6 && hdop <= 2.5) {
        return (
          GpsQualityGrade.good,
          '衛星 $sats 顆 · HDOP ${hdop.toStringAsFixed(1)}',
        );
      }
      if (sats >= 4 && hdop <= 4.5) {
        return (
          GpsQualityGrade.fair,
          '衛星 $sats 顆 · HDOP ${hdop.toStringAsFixed(1)}',
        );
      }
      return (
        GpsQualityGrade.poor,
        '衛星 $sats 顆 · HDOP ${hdop.toStringAsFixed(1)} (訊號偏弱)',
      );
    }

    // 舊版 v2/v3 韌體未提供 HDOP 時依真實衛星數量判定
    if (sats >= 8) return (GpsQualityGrade.excellent, '衛星 $sats 顆');
    if (sats >= 6) return (GpsQualityGrade.good, '衛星 $sats 顆');
    if (sats >= 4) return (GpsQualityGrade.fair, '衛星 $sats 顆');
    return (GpsQualityGrade.poor, '衛星僅 $sats 顆');
  }

  /// 評估手機 GPS 品質
  static (GpsQualityGrade, String) evaluatePhoneQuality(
    PhoneGpsFix? fix,
    DateTime now, {
    Duration maxAge = const Duration(seconds: 6),
  }) {
    if (fix == null || !fix.isFreshAt(now, maxAge: maxAge)) {
      return (GpsQualityGrade.invalid, '手機定位未就緒或逾時');
    }
    final acc = fix.accuracyMeters;
    final maxAccuracy =
        defaultTargetPlatform == TargetPlatform.macOS ? 350.0 : 200.0;
    if (!_validCoordinates(fix.location.lat, fix.location.lng) ||
        !acc.isFinite || acc < 0 || acc > maxAccuracy) {
      return (GpsQualityGrade.invalid, '手機定位精度不足');
    }
    if (acc <= 10.0) {
      return (GpsQualityGrade.excellent, '精度 ±${acc.round()}m');
    }
    if (acc <= 25.0) {
      return (GpsQualityGrade.good, '精度 ±${acc.round()}m');
    }
    if (acc <= 50.0) {
      return (GpsQualityGrade.fair, '精度 ±${acc.round()}m');
    }
    return (GpsQualityGrade.poor, '精度 ±${acc.round()}m (偏弱)');
  }

  /// 依使用者偏好與真實品質動態決定目前應採用的定位來源
  ResolvedGpsState resolve({
    required bool isDemoMode,
    required HelmetTelemetry? telemetry,
    required PhoneGpsFix? phoneFix,
    required bool allowPhoneFallback,
    required GpsSourcePreference preference,
    DateTime? now,
    Duration phoneFixMaxAge = const Duration(seconds: 6),
  }) {
    final ts = now ?? DateTime.now();

    if (isDemoMode &&
        telemetry != null &&
        telemetry.latitude != null &&
        telemetry.longitude != null) {
      final pt = GeoPoint(telemetry.latitude!, telemetry.longitude!);
      return ResolvedGpsState(
        location: pt,
        source: ActiveGpsSource.demoSimulated,
        quality: GpsQualityGrade.good,
        speedKmh: telemetry.speedKmh,
        headingDeg: telemetry.courseDeg,
        qualityDetail: 'Demo 模擬衛星 ${telemetry.satsUsed} 顆',
        switchReason: 'Demo 模擬模式',
      );
    }

    final (hGrade, hDetail) = evaluateHelmetQuality(telemetry, ts);
    final (pGrade, pDetail) = allowPhoneFallback
        ? evaluatePhoneQuality(phoneFix, ts, maxAge: phoneFixMaxAge)
        : (GpsQualityGrade.invalid, '已停用手機定位');

    final helmetPoint = (hGrade != GpsQualityGrade.invalid &&
            telemetry?.latitude != null &&
            telemetry?.longitude != null)
        ? GeoPoint(telemetry!.latitude!, telemetry.longitude!)
        : null;
    final phonePoint =
        pGrade != GpsQualityGrade.invalid ? phoneFix?.location : null;

    ActiveGpsSource chosenSource = ActiveGpsSource.none;
    GeoPoint? chosenPoint;
    GpsQualityGrade chosenGrade = GpsQualityGrade.invalid;
    String chosenDetail = '無有效 GPS 定位';
    String reason = '等待衛星或手機定位';
    double? chosenSpeed;
    double? chosenHeading;

    switch (preference) {
      case GpsSourcePreference.preferHelmet:
        if (helmetPoint != null) {
          chosenSource = ActiveGpsSource.helmetNeo6m;
          chosenPoint = helmetPoint;
          chosenGrade = hGrade;
          chosenDetail = hDetail;
          chosenSpeed = telemetry?.speedKmh;
          chosenHeading = telemetry?.courseDeg;
          reason = '偏好安全帽 NEO-6M';
        } else if (phonePoint != null) {
          chosenSource = ActiveGpsSource.phoneFallback;
          chosenPoint = phonePoint;
          chosenGrade = pGrade;
          chosenDetail = pDetail;
          chosenSpeed = phoneFix?.speedKmh;
          chosenHeading = phoneFix?.headingDeg;
          reason = '安全帽無定位，改由手機備援';
        }
        break;

      case GpsSourcePreference.preferPhone:
        if (phonePoint != null) {
          chosenSource = ActiveGpsSource.phoneFallback;
          chosenPoint = phonePoint;
          chosenGrade = pGrade;
          chosenDetail = pDetail;
          chosenSpeed = phoneFix?.speedKmh;
          chosenHeading = phoneFix?.headingDeg;
          reason = '偏好手機 GPS';
        } else if (helmetPoint != null) {
          chosenSource = ActiveGpsSource.helmetNeo6m;
          chosenPoint = helmetPoint;
          chosenGrade = hGrade;
          chosenDetail = hDetail;
          chosenSpeed = telemetry?.speedKmh;
          chosenHeading = telemetry?.courseDeg;
          reason = '手機無定位，改由安全帽提供';
        }
        break;

      case GpsSourcePreference.auto:
        // 智慧品質切換：安全帽品質 >= 良 或 >= 手機品質時優先使用安全帽；
        // 若安全帽訊號偏弱而手機精度顯著較佳（高出至少 1 級），自動無縫切換手機定位
        if (helmetPoint != null &&
            (phonePoint == null || hGrade.score >= pGrade.score || hGrade.score >= GpsQualityGrade.good.score)) {
          chosenSource = ActiveGpsSource.helmetNeo6m;
          chosenPoint = helmetPoint;
          chosenGrade = hGrade;
          chosenDetail = hDetail;
          chosenSpeed = telemetry?.speedKmh;
          chosenHeading = telemetry?.courseDeg;
          reason = '智慧選擇安全帽 GPS ($hDetail)';
        } else if (phonePoint != null) {
          chosenSource = ActiveGpsSource.phoneFallback;
          chosenPoint = phonePoint;
          chosenGrade = pGrade;
          chosenDetail = pDetail;
          chosenSpeed = phoneFix?.speedKmh;
          chosenHeading = phoneFix?.headingDeg;
          reason = helmetPoint == null
              ? '安全帽尚未鎖星，自動切換手機 GPS'
              : '手機定位品質較佳 ($pDetail > $hDetail)';
        }
        break;
    }

    if (chosenPoint == null) {
      _clearPending();
      return ResolvedGpsState(
        location: null,
        source: ActiveGpsSource.none,
        quality: GpsQualityGrade.invalid,
        qualityDetail: chosenDetail,
        switchReason: reason,
        isStale: true,
      );
    }

    // 使用來源時間，避免同一筆快取定位被週期性更新當成多筆。
    final sampleAt = chosenSource == ActiveGpsSource.phoneFallback
        ? phoneFix!.timestamp
        : telemetry!.receivedAt;
    // 反瞬移跳點檢查：短時間內位移推算速度超過 260 km/h 視為 GPS 漂移異常點；
    // 但若連續 3 筆新座標彼此收斂一致（例如剛出隧道／室內切室外重新鎖定），則自動接受新錨點避免卡死
    if (_lastAcceptedPoint != null && _lastAcceptedAt != null) {
      final dtSec = ts.difference(_lastAcceptedAt!).inMilliseconds / 1000.0;
      if (dtSec <= 5.0 || (_pendingSource == chosenSource && _pendingAt != null && !sampleAt.isAfter(_pendingAt!))) {
        final jumpMeters = GeoUtils.distanceMeters(_lastAcceptedPoint!, chosenPoint);
        final impliedKmh = (jumpMeters / dtSec.clamp(0.05, 5.0)) * 3.6;
        if (impliedKmh > maxPlausibleSpeedKmh && jumpMeters > 80.0) {
          if (_pendingSource != chosenSource || _pendingAt == null ||
              sampleAt.isAfter(_pendingAt!)) {
            final consistent = _pendingSource == chosenSource &&
                _pendingJumpPoint != null &&
                GeoUtils.distanceMeters(_pendingJumpPoint!, chosenPoint) <= 60.0;
            _pendingAt = sampleAt;
            _pendingSource = chosenSource;
            _pendingJumpPoint = chosenPoint;
            _consecutiveJumpRejects = consistent ? _consecutiveJumpRejects + 1 : 1;
          }
          if (_consecutiveJumpRejects < 3) {
            return ResolvedGpsState(
              location: _lastAcceptedPoint,
              source: chosenSource,
              quality: GpsQualityGrade.poor,

              qualityDetail: '偵測到異常 GPS 跳點 (${jumpMeters.round()}m)，已濾除',
              switchReason: '跳點保護',
              rejectedJump: true,
            );
          }
        }
      }
    }

    _clearPending();
    _lastAcceptedPoint = chosenPoint;
    _lastAcceptedAt = ts;

    return ResolvedGpsState(
      location: chosenPoint,
      source: chosenSource,
      quality: chosenGrade,
      speedKmh: chosenSpeed,
      headingDeg: chosenHeading,
      qualityDetail: chosenDetail,
      switchReason: reason,
    );
  }
}
