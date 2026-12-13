import '../core/utils/geo_utils.dart';
import 'helmet_telemetry.dart';
import 'oled_frame.dart';

/// 只附加於騎乘軌跡，其他使用 GeoPoint 的定位分享仍只輸出經緯度。
class RideFix extends GeoPoint {
  final int elapsedMs;
  final double? speed, roll, pitch, ax, ay, az;
  final String source;
  final HelmetAlarmState? alarm;
  final OledMirrorFrame? frame;
  const RideFix(
    super.lat,
    super.lng, {
    required this.elapsedMs,
    required this.source,
    this.speed,
    this.roll,
    this.pitch,
    this.ax,
    this.ay,
    this.az,
    this.alarm,
    this.frame,
  });

  static double? _finite(Object? v) =>
      v is num && v.isFinite ? v.toDouble() : null;

  factory RideFix.capture(
    GeoPoint point, {
    required int elapsedMs,
    required String source,
    required DateTime at,
    double? speed,
    HelmetTelemetry? telemetry,
    OledMirrorFrame? mirror,
  }) {
    final t =
        telemetry != null &&
            !telemetry.isExpiredAt(at) &&
            telemetry.receivedAt.difference(at).inMilliseconds.abs() <= 1500
        ? telemetry
        : null;
    final imu = t?.imuValid == true ? t : null;
    final f =
        mirror != null &&
            !mirror.isExpiredAt(at) &&
            mirror.receivedAt.difference(at).inMilliseconds.abs() <= 1500 &&
            mirror.lines.length == 6
        ? mirror
        : null;
    return RideFix(
      point.lat,
      point.lng,
      elapsedMs: elapsedMs,
      source: source,
      speed: _finite(speed),
      roll: _finite(imu?.rollDeg),
      pitch: _finite(imu?.pitchDeg),
      ax: _finite(imu?.accelX),
      ay: _finite(imu?.accelY),
      az: _finite(imu?.accelZ),
      alarm: t?.alarmState,
      frame: f,
    );
  }

  // 緊湊的可選欄位，舊版仍可讀取 lat、lng 及 segmentStart。
  List<Object?> encodeSample() {
    final f = frame;
    return [
      elapsedMs,
      source,
      speed,
      roll,
      pitch,
      ax,
      ay,
      az,
      alarm?.code,
      if (f != null)
        [
          f.mode.code,
          f.navIcon.code,
          f.invertedHeader,
          f.blanked,
          f.bigHero,
          f.navSplit,
          f.contrast,
          f.heroText,
          f.heroUnit,
          f.lines,
          f.synthesizedFromV2,
        ],
    ];
  }

  static GeoPoint decode(GeoPoint p, Object? data) {
    if (data is! List ||
        data.length < 9 ||
        data[0] is! int ||
        data[0] < 0 ||
        data[0] > 9007199254740991 ||
        data[1] is! String) {
      return p;
    }
    final alarm = HelmetAlarmState.values
        .where((a) => a.code == data[8])
        .firstOrNull;
    return RideFix(
      p.lat,
      p.lng,
      elapsedMs: data[0],
      source: data[1],
      speed: _finite(data[2]),
      roll: _finite(data[3]),
      pitch: _finite(data[4]),
      ax: _finite(data[5]),
      ay: _finite(data[6]),
      az: _finite(data[7]),
      alarm: alarm,
      frame: data.length > 9 ? _decodeFrame(data[9]) : null,
    );
  }

  static OledMirrorFrame? _decodeFrame(Object? v) {
    if (v is! List ||
        v.length != 11 ||
        v[1] is! int ||
        v[6] is! int ||
        v[6] < 0 ||
        v[6] > 255 ||
        v[7] is! String ||
        v[8] is! String ||
        v[9] is! List ||
        v[9].length != 6 ||
        !(v[9] as List).every((s) => s is String && s.length <= 128)) {
      return null;
    }
    final mode = OledFrameMode.values.where((m) => m.code == v[0]).firstOrNull;
    if (mode == null) return null;
    // 僅供離線畫布重繪，沒有實時連線或可用的接收時間。
    return OledMirrorFrame(
      seq: 0,
      mode: mode,
      navIcon: NavManeuver.fromCode(v[1]),
      invertedHeader: v[2] == true,
      blanked: v[3] == true,
      bigHero: v[4] == true,
      navSplit: v[5] == true,
      bleConnected: false,
      contrast: v[6],
      heroText: v[7],
      heroUnit: v[8],
      lines: List<String>.from(v[9]),
      synthesizedFromV2: v[10] == true,
      receivedAt: DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}
