import 'dart:ui';

enum PowerMode {
  standby('待機', 0.5),
  monitoring('一般監控', 2),
  navigation('導航', 5),
  sensors('感測器監控', 10),
  emergency('緊急警報', 10);

  const PowerMode(this.label, this.hz);
  final String label;
  final double hz;

  Duration get staleTimeout =>
      Duration(milliseconds: (3500 / hz).round().clamp(2500, 7500));
}

typedef LinkPolicy = ({PowerMode mode, bool mirror});

class PowerModeManager {
  static const mirrorBit = 0x80;

  static LinkPolicy resolve({
    required AppLifecycleState lifecycle,
    required bool navigating,
    required bool recording,
    required bool sensorsVisible,
    required bool dashboardVisible,
    required bool mirrorVisible,
    required bool urgent,
  }) {
    final visible = lifecycle == AppLifecycleState.resumed;
    final mode = urgent
        ? PowerMode.emergency
        : visible && sensorsVisible
        ? PowerMode.sensors
        : navigating
        ? PowerMode.navigation
        : visible && dashboardVisible || recording
        ? PowerMode.monitoring
        : PowerMode.standby;
    return (mode: mode, mirror: visible && mirrorVisible);
  }

  static int encode(LinkPolicy policy) =>
      policy.mode.index | (policy.mirror ? mirrorBit : 0);
}
