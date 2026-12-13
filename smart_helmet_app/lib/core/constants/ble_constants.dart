/// 智慧安全帽 BLE GATT 服務與通訊協定常數（v4，100% 向下相容 v3 / v2）
class BleConstants {
  BleConstants._();

  static const String deviceNamePrefix = 'Helmet-S3';
  static const int protocolVersionV2 = 2;
  static const int protocolVersionV3 = 3;
  static const int protocolVersionV4 = 4;
  static const int protocolVersion = protocolVersionV3; // 保留既有常數名稱避免舊呼叫端失效
  static const int chunkMagic = 0xF3;

  // BLE Service & Characteristics UUID（完整保留 v2/v3，新增 V4 ACK & Event）
  static const String serviceUuid = 'f65015a0-7ee0-4c0d-ae35-c9d7149b1500';
  static const String telemetryCharUuid = 'f65015a1-7ee0-4c0d-ae35-c9d7149b1500';
  static const String commandCharUuid = 'f65015a2-7ee0-4c0d-ae35-c9d7149b1500';
  static const String navigationCharUuid = 'f65015a3-7ee0-4c0d-ae35-c9d7149b1500';
  static const String oledMirrorCharUuid = 'f65015a4-7ee0-4c0d-ae35-c9d7149b1500';
  static const String deviceInfoCharUuid = 'f65015a5-7ee0-4c0d-ae35-c9d7149b1500';
  static const String ackEventCharUuid = 'f65015a6-7ee0-4c0d-ae35-c9d7149b1500';

  // 封包類型
  static const int pktTelemetry = 0x01;
  static const int pktCommand = 0x02;
  static const int pktNav = 0x03;
  static const int pktOled = 0x04;
  static const int pktAck = 0x05;

  // 封包長度
  static const int telemetryV2Size = 20;
  static const int telemetryV3Size = 60;
  static const int telemetryV4Size = 76;
  static const int commandV3Size = 6;
  static const int commandV4Size = 18;
  static const int navV3Size = 38;
  static const int navV4Size = 50;
  static const int oledV3Size = 156;
  static const int oledV4Size = 164;
  static const int ackV4Size = 24;
  static const int oledLineCount = 6;
  static const int oledLineCols = 21;

  // 控制指令碼（對應 ESP32 HelmetProto::BleCmdCode）
  static const int cmdDismiss = 0x01;
  static const int cmdStartTest = 0x02;
  static const int cmdResetArmed = 0x03;
  static const int cmdSetDetect = 0x04;
  static const int cmdSetLedMode = 0x05;
  static const int cmdSetMute = 0x06;
  static const int cmdBeepTest = 0x07;
  static const int cmdSetOledMode = 0x08;
  static const int cmdSetTiltDeg = 0x09;
  static const int cmdSetOledBrightness = 0x0A;
  static const int cmdLedTest = 0x0B;
  static const int cmdSetTelemetryHz = 0x0C;
  static const int cmdNavClear = 0x0D;
  static const int cmdRequestSync = 0x0E;
  // V4 新增控制指令
  static const int cmdCalibrateImu = 0x0F;
  static const int cmdAuthHandshake = 0x10;
  static const int cmdClearCalibration = 0x11;
  static const int cmdQueryEventBuf = 0x12;
  static const int cmdSetLinkPolicy = 0x13;
  static const int pktHudSample = 0x06;
  static const int hudSpeedUnavailable = 0x7FFF;
  static const int hudMaxSpeedTenths = 2600;

  // V4 遙測延伸旗標位元（v4Flags）
  static const int v4FlagAuthValid = 1 << 0;
  static const int v4FlagImuCalibrated = 1 << 1;
  static const int v4FlagImpactDetected = 1 << 2;
  static const int v4FlagFreefall = 1 << 3;
  static const int v4FlagStationary = 1 << 4;
  static const int v4FlagSpeedDrop = 1 << 5;
  static const int v4FlagNavExpired = 1 << 6;
  static const int v4FlagRingFrozen = 1 << 7;
  static const int v4FlagHwExpansionOn = 1 << 8;
  static const int v4FlagExtendedOled = 1 << 9;
  static const int v4OledModeShift = 10;

  // V4 導航旗標位元（routeFlags）
  static const int navFlagTwoWheeler = 1 << 0;
  static const int navFlagAutoWarning = 1 << 1;
  static const int navFlagOfflineDegrade = 1 << 2;
  static const int navFlagSharpCurve = 1 << 3;
  static const int navFlagDemo = 1 << 4;

  // V4 多條件異常觸發原因遮罩（對應 ESP32 FallAlarm::TriggerReasonBit）
  static const int reasonSustainedTilt = 1 << 0;
  static const int reasonImpactPeak = 1 << 1;
  static const int reasonFreefall = 1 << 2;
  static const int reasonStationary = 1 << 3;
  static const int reasonSpeedDrop = 1 << 4;
  static const int reasonManualTest = 1 << 5;

  // 逾時與重連常數
  static const Duration scanTimeout = Duration(seconds: 8);
  static const Duration connectTimeout = Duration(seconds: 12);
  static const Duration telemetryStaleTimeout = Duration(milliseconds: 2500);
  static const Duration commandAckTimeout = Duration(milliseconds: 1800);
  static const Duration chunkReassemblyTimeout = Duration(milliseconds: 1200);
  static const Duration rssiPollInterval = Duration(seconds: 2);
  static const Duration reconnectBaseDelay = Duration(seconds: 2);
  static const int defaultCommandTtlMs = 5000;
  static const int defaultNavTtlMs = 30000;
  static const Duration navHeartbeatInterval = Duration(seconds: 3);
  static const int targetMtu = 247;
  static const int maxConcurrentConnections = 4;
}
