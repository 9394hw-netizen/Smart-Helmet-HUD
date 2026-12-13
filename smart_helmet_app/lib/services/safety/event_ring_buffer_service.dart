import 'dart:convert';
import 'dart:math' as math;

import '../../models/helmet_telemetry.dart';

/// 事件前後感測環形緩衝區服務（手機端同步留存 15 秒 / 150 筆感測資料）
/// 異常進入倒數時保留事件前 10 秒歷史，並再補錄事件後 5 秒凍結成證據快照寫入 SQLite。
class EventRingBufferService {
  static const int capacity = 150;
  static const int postEventSamples = 40;

  final List<SensorSamplePoint> _ring = [];
  bool _capturingPost = false;
  bool _frozen = false;
  int _postRemaining = 0;
  int _capturedEventId = 0;

  bool get isFrozen => _frozen;
  bool get isCapturingPost => _capturingPost;
  int get capturedEventId => _capturedEventId;
  int get length => _ring.length;
  List<SensorSamplePoint> get samples => List.unmodifiable(_ring);

  void reset() {
    _ring.clear();
    _capturingPost = false;
    _frozen = false;
    _postRemaining = 0;
    _capturedEventId = 0;
  }

  /// 餵入最新一筆感測樣本；若剛完成事件後錄製並凍結則回傳 true
  bool push(SensorSamplePoint sample) {
    if (_frozen) return false;
    _ring.add(sample);
    if (_ring.length > capacity) {
      _ring.removeAt(0);
    }

    if (_capturingPost) {
      _postRemaining--;
      if (_postRemaining <= 0) {
        _capturingPost = false;
        _frozen = true;
        return true;
      }
    }
    return false;
  }

  void triggerEventCapture(int eventId) {
    final effId = eventId > 0 ? eventId : DateTime.now().millisecondsSinceEpoch;
    if (_capturedEventId == effId && (_capturingPost || _frozen)) return;
    _capturedEventId = effId;
    _frozen = false;
    _capturingPost = true;
    _postRemaining = postEventSamples;
  }

  void releaseFreeze() {
    _capturingPost = false;
    _frozen = false;
    _postRemaining = 0;
  }

  /// 產生精簡快照 JSON（均勻抽樣並強制保留首尾、衝擊觸發點、最高 G 峰值與最大傾角峰值）
  String exportSnapshotJson({int maxPoints = 60}) {
    if (_ring.isEmpty) return '[]';
    final cap = maxPoints.clamp(4, capacity);
    if (_ring.length <= cap) {
      return jsonEncode(_ring.map((s) => s.toJson()).toList());
    }

    // 先保留關鍵證據點位（首尾、所有衝擊觸發點、最大合加速度峰值、最大傾角峰值）
    final indices = <int>{0, _ring.length - 1};
    int peakGIdx = 0;
    double peakG = -1;
    int peakRollIdx = 0;
    double peakRoll = -1;
    for (int i = 0; i < _ring.length; i++) {
      final s = _ring[i];
      if (s.impactDetected) indices.add(i);
      if (s.totalG > peakG) {
        peakG = s.totalG;
        peakGIdx = i;
      }
      final absRoll = s.roll.abs();
      if (absRoll > peakRoll) {
        peakRoll = absRoll;
        peakRollIdx = i;
      }
    }
    indices
      ..add(peakGIdx)
      ..add(peakRollIdx);

    // 再均勻補齊其餘時間軸樣本
    final step = (_ring.length / cap).ceil().clamp(1, 10);
    for (int i = 0; i < _ring.length; i += step) {
      indices.add(i);
    }

    final sorted = indices.toList()..sort();
    return jsonEncode([for (final i in sorted) _ring[i].toJson()]);
  }

  ({double maxImpactG, double maxAbsRollDeg, double maxAbsPitchDeg})
      computeSummary() {
    double maxG = 0;
    double maxR = 0;
    double maxP = 0;
    for (final s in _ring) {
      maxG = math.max(maxG, s.totalG);
      maxR = math.max(maxR, s.roll.abs());
      maxP = math.max(maxP, s.pitch.abs());
    }
    return (maxImpactG: maxG, maxAbsRollDeg: maxR, maxAbsPitchDeg: maxP);
  }
}
