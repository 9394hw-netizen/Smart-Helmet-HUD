import '../../models/helmet_telemetry.dart';

/// 只決定平時的底層模式。導航與警報保留給韌體原有的優先順序。
class SmartOled {
  HelmetOledMode? _pending;
  DateTime? _since, _last, _sent;
  void interrupt() {
    _pending = null;
    _since = null;
    _last = null;
  }

  HelmetOledMode? observe({
    required DateTime now,
    required HelmetOledMode current,
    required double? speed,
    required bool clockAvailable,
    required bool blocked,
  }) {
    if (blocked) {
      interrupt();
      return null;
    }
    if (_last != null && !now.isAfter(_last!)) return null;
    if (_last != null && now.difference(_last!) > const Duration(seconds: 3)) {
      interrupt();
    }
    _last = now;
    final valid = speed != null && speed.isFinite && speed >= 0 && speed <= 260;
    final target = !valid
        ? HelmetOledMode.hud
        : speed >= 10
        ? HelmetOledMode.bigSpeed
        : speed <= 3 && clockAvailable
        ? HelmetOledMode.clock
        : speed > 3 && current == HelmetOledMode.bigSpeed
        ? current
        : HelmetOledMode.hud;
    if (current == target) {
      _pending = null;
      return null;
    }
    if (_pending != target) {
      _pending = target;
      _since = now;
      return null;
    }
    final seconds = valid && speed <= 3 ? 8 : 3;
    if (now.difference(_since!) < Duration(seconds: seconds) ||
        (_sent != null &&
            now.difference(_sent!) < const Duration(seconds: 8))) {
      return null;
    }
    _sent = now;
    _pending = null;
    return target;
  }
}
