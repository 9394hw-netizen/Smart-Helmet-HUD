import 'dart:convert';
import 'dart:typed_data';

import '../constants/ble_constants.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import '../../models/oled_frame.dart';

/// 智慧安全帽 BLE v4 / v3 / v2 雙向通訊協定編解碼與分片重組模組
/// 與 ESP32-S3 端 `HelmetProtocol.h` 位元組偏移量與 CRC-16/CCITT-FALSE 演算法 100% 一致。
class HelmetProtocol {
  HelmetProtocol._();

  /// CRC-16/CCITT-FALSE (多項式 0x1021，初值 0xFFFF)
  static int crc16Ccitt(List<int> data, [int? length]) {
    final len = length ?? data.length;
    int crc = 0xFFFF;
    for (int i = 0; i < len; i++) {
      crc ^= (data[i] & 0xFF) << 8;
      for (int b = 0; b < 8; b++) {
        if ((crc & 0x8000) != 0) {
          crc = ((crc << 1) ^ 0x1021) & 0xFFFF;
        } else {
          crc = (crc << 1) & 0xFFFF;
        }
      }
    }
    return crc;
  }

  /// 依協商後之 ATT payload 上限決定直接傳送或切分為 20-byte 分片
  static List<Uint8List> frameForMtu({
    required Uint8List payload,
    required int packetType,
    required int maxAttPayload,
    required int msgId,
  }) {
    if (payload.length <= maxAttPayload) {
      return [payload];
    }
    const chunkDataSize = 15; // 5-byte header + 15-byte payload = 20 bytes
    final total = (payload.length + chunkDataSize - 1) ~/ chunkDataSize;
    final chunks = <Uint8List>[];
    for (int idx = 0; idx < total; idx++) {
      final start = idx * chunkDataSize;
      final end = (start + chunkDataSize > payload.length)
          ? payload.length
          : start + chunkDataSize;
      final n = end - start;
      final frame = Uint8List(5 + n);
      frame[0] = BleConstants.chunkMagic;
      frame[1] = packetType & 0xFF;
      frame[2] = msgId & 0xFF;
      frame[3] = idx & 0xFF;
      frame[4] = total & 0xFF;
      frame.setRange(5, 5 + n, payload, start);
      chunks.add(frame);
    }
    return chunks;
  }

  /// 編碼 V4 完整控制指令（18 bytes，含序號、時間戳、TTL、32-bit 裝置授權 Token 與 CRC-16）
  static Uint8List encodeCommandV4({
    required int cmd,
    int arg = 0,
    required int cmdSeq,
    int? issuedAtMs,
    int ttlMs = BleConstants.defaultCommandTtlMs,
    int authToken = 0,
  }) {
    final out = Uint8List(BleConstants.commandV4Size);
    final bd = ByteData.sublistView(out);
    out[0] = BleConstants.protocolVersionV4;
    out[1] = BleConstants.pktCommand;
    bd.setUint16(2, cmdSeq & 0xFFFF, Endian.little);
    bd.setUint32(
      4,
      (issuedAtMs ?? DateTime.now().millisecondsSinceEpoch) & 0xFFFFFFFF,
      Endian.little,
    );
    bd.setUint16(8, ttlMs.clamp(500, 60000), Endian.little);
    bd.setUint32(10, authToken & 0xFFFFFFFF, Endian.little);
    out[14] = cmd & 0xFF;
    out[15] = arg & 0xFF;
    final crc = crc16Ccitt(out, 16);
    bd.setUint16(16, crc, Endian.little);
    return out;
  }

  static Uint8List encodeHudSample({
    required DateTime systemTime,
    required int cmdSeq,
    required int authToken,
    double? speedKmh,
  }) {
    final taipei = systemTime.toUtc().add(const Duration(hours: 8));
    final seconds = taipei.hour * 3600 + taipei.minute * 60 + taipei.second;
    final speedTenths = speedKmh != null &&
            speedKmh.isFinite &&
            speedKmh >= 0 &&
            speedKmh <= BleConstants.hudMaxSpeedTenths / 10
        ? (speedKmh * 10).round()
        : BleConstants.hudSpeedUnavailable;
    final out = Uint8List(20);
    final bd = ByteData.sublistView(out);
    out[0] = BleConstants.protocolVersionV4;
    out[1] = BleConstants.pktHudSample;
    bd.setUint16(2, cmdSeq & 0xFFFF, Endian.little);
    bd.setUint32(4, systemTime.millisecondsSinceEpoch & 0xFFFFFFFF, Endian.little);
    bd.setUint16(8, 2000, Endian.little);
    bd.setUint32(10, authToken & 0xFFFFFFFF, Endian.little);
    bd.setUint32(14, seconds | (speedTenths << 17), Endian.little);
    bd.setUint16(18, crc16Ccitt(out, 18), Endian.little);
    return out;
  }

  /// 編碼 v3 帶 CRC-16 遠端控制指令（6 bytes，向下相容 v3 裝置）
  static Uint8List encodeCommandV3(int cmd, [int arg = 0]) {
    final out = Uint8List(BleConstants.commandV3Size);
    out[0] = BleConstants.protocolVersionV3;
    out[1] = cmd & 0xFF;
    out[2] = arg & 0xFF;
    out[3] = 0;
    final crc = crc16Ccitt(out, 4);
    out[4] = crc & 0xFF;
    out[5] = (crc >> 8) & 0xFF;
    return out;
  }

  /// 編碼相容舊版 v2 的 2-byte 控制指令
  static Uint8List encodeCommandV2(int cmd, [int arg = 0]) {
    return Uint8List.fromList([cmd & 0xFF, arg & 0xFF]);
  }

  /// 淨化文字為 SSD1306 OLED 可直接顯示的純 ASCII（最長 20 字元）
  static String sanitizeAsciiForOled(String input, {int maxLen = 20}) {
    final buf = StringBuffer();
    for (final rune in input.runes) {
      if (buf.length >= maxLen) break;
      if (rune >= 32 && rune <= 126) {
        buf.writeCharCode(rune);
      }
    }
    final cleaned = buf.toString().trim().replaceAll(RegExp(r'\s+'), ' ');
    return cleaned.length > maxLen ? cleaned.substring(0, maxLen) : cleaned;
  }

  /// 編碼 V4 導航指令封包（50 bytes，含時間戳、TTL、授權 Token、合規旗標與 CRC-16）
  static Uint8List encodeNavInstructionV4(NavInstructionPayload nav) {
    final out = Uint8List(BleConstants.navV4Size);
    final bd = ByteData.sublistView(out);
    out[0] = BleConstants.protocolVersionV4;
    out[1] = BleConstants.pktNav;
    out[2] = nav.navState.code;
    out[3] = nav.maneuver.code;
    bd.setUint32(4, nav.turnDistanceMeters.clamp(0, 0x7FFFFFFF), Endian.little);
    bd.setUint32(
      8,
      nav.remainingDistanceMeters.clamp(0, 0x7FFFFFFF),
      Endian.little,
    );
    bd.setUint16(12, nav.etaMinutes.clamp(0, 65535), Endian.little);
    bd.setUint16(14, nav.seq & 0xFFFF, Endian.little);

    final hint = sanitizeAsciiForOled(nav.roadHintAscii, maxLen: 20);
    final hintBytes = ascii.encode(hint);
    for (int i = 0; i < hintBytes.length && i < 20; i++) {
      out[16 + i] = hintBytes[i];
    }

    final issued = nav.issuedAtMs != 0
        ? nav.issuedAtMs
        : DateTime.now().millisecondsSinceEpoch;
    bd.setUint32(36, issued & 0xFFFFFFFF, Endian.little);
    bd.setUint16(40, nav.ttlMs.clamp(2000, 30000), Endian.little);
    bd.setUint32(42, nav.authToken & 0xFFFFFFFF, Endian.little);
    bd.setUint16(46, nav.routeFlags & 0xFFFF, Endian.little);

    final crc = crc16Ccitt(out, 48);
    bd.setUint16(48, crc, Endian.little);
    return out;
  }

  /// 編碼 v3 導航指令封包（38 bytes，含 CRC-16，供 v3 裝置相容使用）
  static Uint8List encodeNavInstructionV3(NavInstructionPayload nav) {
    final out = Uint8List(BleConstants.navV3Size);
    final bd = ByteData.sublistView(out);
    out[0] = BleConstants.protocolVersionV3;
    out[1] = BleConstants.pktNav;
    out[2] = nav.navState.code > 3 ? 0 : nav.navState.code;
    out[3] = nav.maneuver.code;
    bd.setUint32(4, nav.turnDistanceMeters.clamp(0, 0x7FFFFFFF), Endian.little);
    bd.setUint32(
      8,
      nav.remainingDistanceMeters.clamp(0, 0x7FFFFFFF),
      Endian.little,
    );
    bd.setUint16(12, nav.etaMinutes.clamp(0, 65535), Endian.little);
    bd.setUint16(14, nav.seq & 0xFFFF, Endian.little);

    final hint = sanitizeAsciiForOled(nav.roadHintAscii, maxLen: 20);
    final hintBytes = ascii.encode(hint);
    for (int i = 0; i < hintBytes.length && i < 20; i++) {
      out[16 + i] = hintBytes[i];
    }

    final crc = crc16Ccitt(out, 36);
    bd.setUint16(36, crc, Endian.little);
    return out;
  }

  /// 解碼 V4 Command ACK & Event 封包（24 bytes + CRC-16）
  static BleAckEvent? decodeAckV4(List<int> raw, {DateTime? receivedAt}) {
    if (raw.length != BleConstants.ackV4Size) return null;
    if (raw[0] != BleConstants.protocolVersionV4 ||
        raw[1] != BleConstants.pktAck) {
      return null;
    }
    final bytes = Uint8List.fromList(raw);
    final bd = ByteData.sublistView(bytes);
    final expectedCrc = bd.getUint16(22, Endian.little);
    if (expectedCrc != crc16Ccitt(bytes, 22)) return null;

    return BleAckEvent(
      ackSeq: bd.getUint16(2, Endian.little),
      refPktType: bytes[4],
      cmdCode: bytes[5],
      status: BleAckStatus.fromCode(bytes[6]),
      reasonMask: bytes[7],
      deviceUptimeMs: bd.getUint32(8, Endian.little),
      eventId: bd.getUint32(12, Endian.little),
      grantedToken: bd.getUint32(16, Endian.little),
      ringSampleCount: bd.getUint16(20, Endian.little),
      receivedAt: receivedAt ?? DateTime.now(),
    );
  }

  /// 解碼 Telemetry 封包（自動識別 v4 76B、v3 60B 與舊版 v2 20B）
  static HelmetTelemetry? decodeTelemetry(
    List<int> raw, {
    DateTime? receivedAt,
    bool isDemo = false,
  }) {
    if (raw.isEmpty) return null;
    final now = receivedAt ?? DateTime.now();

    // v4 完整遙測封包（76 bytes + CRC-16）
    if (raw.length == BleConstants.telemetryV4Size &&
        raw[0] == BleConstants.protocolVersionV4 &&
        raw[1] == BleConstants.pktTelemetry) {
      final bytes = Uint8List.fromList(raw);
      final bd = ByteData.sublistView(bytes);
      final expectedCrc = bd.getUint16(74, Endian.little);
      if (expectedCrc != crc16Ccitt(bytes, 74)) return null;
      return _decodeCommonV3V4Body(
        bytes: bytes,
        bd: bd,
        protoVersion: 4,
        now: now,
        isDemo: isDemo,
        ttlMs: bd.getUint16(58, Endian.little),
        activeEventId: bd.getUint32(60, Endian.little),
        v4Flags: bd.getUint16(64, Endian.little),
        peakImpactG: bd.getUint16(66, Endian.little) / 1000.0,
        rawHdopTenths: bd.getUint16(68, Endian.little),
        calRollOffsetDeg: bd.getInt16(70, Endian.little) / 10.0,
        calPitchOffsetDeg: bd.getInt16(72, Endian.little) / 10.0,
      );
    }

    // v3 遙測封包（60 bytes + CRC-16）
    if (raw.length == BleConstants.telemetryV3Size &&
        raw[0] == BleConstants.protocolVersionV3 &&
        raw[1] == BleConstants.pktTelemetry) {
      final bytes = Uint8List.fromList(raw);
      final bd = ByteData.sublistView(bytes);
      final expectedCrc = bd.getUint16(58, Endian.little);
      if (expectedCrc != crc16Ccitt(bytes, 58)) return null;
      return _decodeCommonV3V4Body(
        bytes: bytes,
        bd: bd,
        protoVersion: 3,
        now: now,
        isDemo: isDemo,
      );
    }

    // 向下相容舊版 v2 20-byte 遙測封包（SmartHelmet_BLE_Control v2）
    if (raw.length == BleConstants.telemetryV2Size &&
        raw[0] == BleConstants.protocolVersionV2) {
      final bytes = Uint8List.fromList(raw);
      final bd = ByteData.sublistView(bytes);
      final f = bytes[1];
      final gpsFix = (f & 0x01) != 0;
      final speedValid = (f & 0x02) != 0;
      final imuValid = (f & 0x04) != 0;
      final gpsRx = (f & 0x08) != 0;
      final detectEn = (f & 0x10) != 0;
      final muted = (f & 0x20) != 0;
      final ledOn = (f & 0x40) != 0;
      final buzOn = (f & 0x80) != 0;

      final ctrl = bytes[18];
      final ledMode = HelmetLedMode.fromCode(ctrl & 0x03);
      final v2Oled = (ctrl >> 2) & 0x03;
      final oledMode = v2Oled == 2
          ? HelmetOledMode.sleep
          : (v2Oled == 1 ? HelmetOledMode.bigSpeed : HelmetOledMode.hud);
      final tiltLevel = (ctrl >> 4) & 0x03;
      final tiltDeg = tiltLevel == 0 ? 45 : (tiltLevel == 2 ? 75 : 60);

      return HelmetTelemetry(
        protocolVersion: 2,
        seq: 0,
        uptimeMs: 0,
        receivedAt: now,
        isDemo: isDemo,
        gpsFix: gpsFix,
        gpsSpeedValid: speedValid,
        imuValid: imuValid,
        gpsReceiving: gpsRx,
        detectEnabled: detectEn,
        buzzerMuted: muted,
        ledOn: ledOn,
        buzzerOn: buzOn,
        buttonPressed: false,
        oledOk: true,
        navActive: false,
        batterySensorPresent: false,
        gpsAltValid: false,
        gpsCourseValid: false,
        gpsTimeValid: false,
        hasLastFix: gpsFix,
        alarmState: HelmetAlarmState.fromCode(bytes[2]),
        secondsLeft: bytes[3],
        speedKmh: speedValid ? bd.getUint16(4, Endian.little) / 10.0 : null,
        latitude: gpsFix ? bd.getInt32(8, Endian.little) / 1000000.0 : null,
        longitude: gpsFix ? bd.getInt32(12, Endian.little) / 1000000.0 : null,
        satsUsed: (bytes[17] >> 4) & 0x0F,
        satsView: bytes[17] & 0x0F,
        firstSnr: bytes[19] <= 99 ? bytes[19] : null,
        gpsBytes: 0,
        gpsChecksumOk: 0,
        gpsChecksumFail: 0,
        rollDeg: imuValid ? bd.getInt16(6, Endian.little) / 10.0 : null,
        pitchDeg: imuValid ? bd.getInt8(16).toDouble() : null,
        ledMode: ledMode,
        oledMode: oledMode,
        tiltThresholdDeg: tiltDeg,
        telemetryHz: 4,
        oledContrast: 207,
        batteryPercent: null,
        navState: HelmetNavState.idle,
        navManeuver: NavManeuver.none,
        fwMajor: 2,
        fwMinor: 0,
      );
    }

    return null;
  }

  static HelmetTelemetry _decodeCommonV3V4Body({
    required Uint8List bytes,
    required ByteData bd,
    required int protoVersion,
    required DateTime now,
    required bool isDemo,
    int ttlMs = 2500,
    int activeEventId = 0,
    int v4Flags = 0,
    double? peakImpactG,
    int rawHdopTenths = 0xFFFF,
    double calRollOffsetDeg = 0.0,
    double calPitchOffsetDeg = 0.0,
  }) {
    final seq = bd.getUint16(2, Endian.little);
    final uptimeMs = bd.getUint32(4, Endian.little);
    final flags = bd.getUint16(8, Endian.little);

    final gpsFix = (flags & (1 << 0)) != 0;
    final gpsSpeedValid = (flags & (1 << 1)) != 0;
    final imuValid = (flags & (1 << 2)) != 0;
    final gpsReceiving = (flags & (1 << 3)) != 0;
    final detectEnabled = (flags & (1 << 4)) != 0;
    final buzzerMuted = (flags & (1 << 5)) != 0;
    final ledOn = (flags & (1 << 6)) != 0;
    final buzzerOn = (flags & (1 << 7)) != 0;
    final buttonPressed = (flags & (1 << 8)) != 0;
    final oledOk = (flags & (1 << 9)) != 0;
    final navActive = (flags & (1 << 10)) != 0;
    final batteryPresent = (flags & (1 << 11)) != 0;
    final gpsAltValid = (flags & (1 << 12)) != 0;
    final gpsCourseValid = (flags & (1 << 13)) != 0;
    final gpsTimeValid = (flags & (1 << 14)) != 0;
    final hasLastFix = (flags & (1 << 15)) != 0;

    final alarmState = HelmetAlarmState.fromCode(bytes[10]);
    final secondsLeft = bytes[11];

    final speedKmh =
        gpsSpeedValid ? bd.getUint16(12, Endian.little) / 10.0 : null;
    final lat = (gpsFix || hasLastFix)
        ? bd.getInt32(14, Endian.little) / 1000000.0
        : null;
    final lon = (gpsFix || hasLastFix)
        ? bd.getInt32(18, Endian.little) / 1000000.0
        : null;
    final altM = gpsAltValid ? bd.getInt16(22, Endian.little) / 10.0 : null;
    final course =
        gpsCourseValid ? bd.getUint16(24, Endian.little) / 10.0 : null;

    final ax = imuValid ? bd.getInt16(26, Endian.little) / 1000.0 : null;
    final ay = imuValid ? bd.getInt16(28, Endian.little) / 1000.0 : null;
    final az = imuValid ? bd.getInt16(30, Endian.little) / 1000.0 : null;
    final roll = imuValid ? bd.getInt16(32, Endian.little) / 10.0 : null;
    final pitch = imuValid ? bd.getInt16(34, Endian.little) / 10.0 : null;

    final satsUsed = bytes[36];
    final satsView = bytes[37];
    final rawSnr = bytes[38];
    final ctrlPacked = bytes[39];
    final ledMode = HelmetLedMode.fromCode(ctrlPacked & 0x03);
    final supportsExtendedOledModes =
        (v4Flags & BleConstants.v4FlagExtendedOled) != 0;
    final oledMode = HelmetOledMode.fromCode(
      supportsExtendedOledModes
          ? (v4Flags >> BleConstants.v4OledModeShift) & 0x07
          : (ctrlPacked >> 2) & 0x03,
    );
    final tiltLevel = (ctrlPacked >> 4) & 0x03;
    final tiltDeg = tiltLevel == 0 ? 45 : (tiltLevel == 2 ? 75 : 60);

    final oledContrast = bytes[40];
    final rawBat = bytes[41];
    final gpsBytes = bd.getUint32(42, Endian.little);
    final gpsOk = bd.getUint16(46, Endian.little);
    final gpsFail = bd.getUint16(48, Endian.little);

    String? twTime;
    if (gpsTimeValid && bytes[50] < 24 && bytes[51] < 60 && bytes[52] < 60) {
      twTime = '${bytes[50].toString().padLeft(2, '0')}:'
          '${bytes[51].toString().padLeft(2, '0')}:'
          '${bytes[52].toString().padLeft(2, '0')}';
    }

    return HelmetTelemetry(
      protocolVersion: protoVersion,
      seq: seq,
      uptimeMs: uptimeMs,
      receivedAt: now,
      isDemo: isDemo,
      gpsFix: gpsFix,
      gpsSpeedValid: gpsSpeedValid,
      imuValid: imuValid,
      gpsReceiving: gpsReceiving,
      detectEnabled: detectEnabled,
      buzzerMuted: buzzerMuted,
      ledOn: ledOn,
      buzzerOn: buzzerOn,
      buttonPressed: buttonPressed,
      oledOk: oledOk,
      navActive: navActive,
      batterySensorPresent: batteryPresent,
      gpsAltValid: gpsAltValid,
      gpsCourseValid: gpsCourseValid,
      gpsTimeValid: gpsTimeValid,
      hasLastFix: hasLastFix,
      alarmState: alarmState,
      secondsLeft: secondsLeft,
      speedKmh: speedKmh,
      latitude: lat,
      longitude: lon,
      altitudeMeters: altM,
      courseDeg: course,
      satsUsed: satsUsed,
      satsView: satsView,
      firstSnr: rawSnr <= 99 ? rawSnr : null,
      gpsBytes: gpsBytes,
      gpsChecksumOk: gpsOk,
      gpsChecksumFail: gpsFail,
      twTimeText: twTime,
      accelX: ax,
      accelY: ay,
      accelZ: az,
      rollDeg: roll,
      pitchDeg: pitch,
      ledMode: ledMode,
      oledMode: oledMode,
      supportsExtendedOledModes: supportsExtendedOledModes,
      tiltThresholdDeg: tiltDeg,
      telemetryHz: bytes[55].clamp(1, 10),
      oledContrast: oledContrast,
      batteryPercent: (batteryPresent && rawBat <= 100) ? rawBat : null,
      navState: HelmetNavState.fromCode(bytes[53]),
      navManeuver: NavManeuver.fromCode(bytes[54]),
      fwMajor: bytes[56],
      fwMinor: bytes[57],
      ttlMs: ttlMs.clamp(500, 30000),
      activeEventId: activeEventId,
      authSessionValid: (v4Flags & BleConstants.v4FlagAuthValid) != 0,
      imuCalibrated: (v4Flags & BleConstants.v4FlagImuCalibrated) != 0,
      impactDetected: (v4Flags & BleConstants.v4FlagImpactDetected) != 0,
      freefallDetected: (v4Flags & BleConstants.v4FlagFreefall) != 0,
      stationary: protoVersion >= 4
          ? (v4Flags & BleConstants.v4FlagStationary) != 0
          : true,
      speedDropDetected: (v4Flags & BleConstants.v4FlagSpeedDrop) != 0,
      navExpiredFlag: (v4Flags & BleConstants.v4FlagNavExpired) != 0,
      ringBufferFrozen: (v4Flags & BleConstants.v4FlagRingFrozen) != 0,
      peakImpactG: peakImpactG,
      gpsHdop: (rawHdopTenths != 0xFFFF && rawHdopTenths < 5000)
          ? rawHdopTenths / 10.0
          : null,
      calRollOffsetDeg: calRollOffsetDeg,
      calPitchOffsetDeg: calPitchOffsetDeg,
    );
  }

  /// 解碼 OLED Mirror 封包（自動識別 v4 164B 與 v3 156B，含 CRC-16 校驗）
  static OledMirrorFrame? decodeOledFrame(
    List<int> raw, {
    DateTime? receivedAt,
    bool isDemo = false,
  }) {
    final isV4 = raw.length == BleConstants.oledV4Size &&
        raw[0] == BleConstants.protocolVersionV4 &&
        raw[1] == BleConstants.pktOled;
    final isV3 = raw.length == BleConstants.oledV3Size &&
        raw[0] == BleConstants.protocolVersionV3 &&
        raw[1] == BleConstants.pktOled;
    if (!isV4 && !isV3) return null;

    final bytes = Uint8List.fromList(raw);
    final bd = ByteData.sublistView(bytes);
    final crcOffset = isV4 ? 162 : 154;
    final expectedCrc = bd.getUint16(crcOffset, Endian.little);
    if (expectedCrc != crc16Ccitt(bytes, crcOffset)) return null;

    final seq = bd.getUint16(2, Endian.little);
    final mode = OledFrameMode.fromCode(bytes[4]);
    final navIcon = NavManeuver.fromCode(bytes[5]);
    final flags = bytes[6];
    final contrast = bytes[7];

    String readNullTerminatedAscii(int start, int maxLen) {
      int end = start;
      while (end < start + maxLen && bytes[end] != 0) {
        end++;
      }
      return ascii.decode(bytes.sublist(start, end), allowInvalid: true);
    }

    final heroText = readNullTerminatedAscii(8, 12);
    final heroUnit = readNullTerminatedAscii(20, 8);
    final lines = <String>[];
    for (int i = 0; i < BleConstants.oledLineCount; i++) {
      lines.add(
        readNullTerminatedAscii(
          28 + i * BleConstants.oledLineCols,
          BleConstants.oledLineCols,
        ),
      );
    }

    return OledMirrorFrame(
      protocolVersion: isV4 ? 4 : 3,
      seq: seq,
      mode: mode,
      navIcon: navIcon,
      invertedHeader: (flags & (1 << 0)) != 0,
      blanked: (flags & (1 << 1)) != 0,
      bigHero: (flags & (1 << 2)) != 0,
      navSplit: (flags & (1 << 3)) != 0,
      bleConnected: (flags & (1 << 4)) != 0,
      calibrated: (flags & (1 << 5)) != 0,
      authOk: (flags & (1 << 6)) != 0,
      contrast: contrast,
      heroText: heroText,
      heroUnit: heroUnit,
      lines: lines,
      uptimeMs: isV4 ? bd.getUint32(154, Endian.little) : 0,
      ttlMs: isV4 ? bd.getUint16(158, Endian.little).clamp(500, 30000) : 3000,
      eventIdLow: isV4 ? bd.getUint16(160, Endian.little) : 0,
      receivedAt: receivedAt ?? DateTime.now(),
      isDemo: isDemo,
    );
  }
}

/// 低 MTU 分片封包重組器（V4 強化逾時自動重置與亂序容錯，與 ESP32 ChunkReassembler 對稱）
class BleChunkReassembler {
  final int maxLength;
  final Duration timeout;
  bool _active = false;
  int _msgId = 0;
  int _pktType = 0;
  int _expectedTotal = 0;
  int _receivedMask = 0;
  int _assembledLen = 0;
  DateTime? _startedAt;
  late final Uint8List _buffer;

  BleChunkReassembler({
    this.maxLength = 256,
    this.timeout = BleConstants.chunkReassemblyTimeout,
  }) {
    _buffer = Uint8List(maxLength);
  }

  void reset() {
    _active = false;
    _msgId = 0;
    _pktType = 0;
    _expectedTotal = 0;
    _receivedMask = 0;
    _assembledLen = 0;
    _startedAt = null;
  }

  /// 餵入收到的 BLE 封包，若為完整封包或完成重組則回傳完整 bytes，否則回傳 null
  Uint8List? feed(List<int> data, {DateTime? now}) {
    if (data.isEmpty) return null;
    if (data[0] != BleConstants.chunkMagic) {
      return Uint8List.fromList(data);
    }
    if (data.length < 6 || data.length > 20) return null;

    final ts = now ?? DateTime.now();
    if (_active && _startedAt != null && ts.difference(_startedAt!) > timeout) {
      reset();
    }

    final pktType = data[1];
    final msgId = data[2];
    final idx = data[3];
    final total = data[4];
    if (total == 0 || total > 16 || idx >= total ||
        (idx + 1 < total && data.length != 20)) {
      return null;
    }

    if (!_active ||
        msgId != _msgId ||
        pktType != _pktType ||
        total != _expectedTotal) {
      reset();
      _active = true;
      _msgId = msgId;
      _pktType = pktType;
      _expectedTotal = total;
      _startedAt = ts;
      _buffer.fillRange(0, _buffer.length, 0);
    }

    final payloadLen = data.length - 5;
    final offset = idx * 15;
    if (offset + payloadLen > maxLength) {
      reset();
      return null;
    }

    for (int i = 0; i < payloadLen; i++) {
      _buffer[offset + i] = data[5 + i];
    }
    if (offset + payloadLen > _assembledLen) {
      _assembledLen = offset + payloadLen;
    }
    _receivedMask |= (1 << idx);

    final expectedMask = (1 << _expectedTotal) - 1;
    if (_receivedMask == expectedMask) {
      final result = Uint8List.fromList(_buffer.sublist(0, _assembledLen));
      reset();
      return result;
    }
    return null;
  }
}

/// 16-bit 單調序號防重放保護器（與 ESP32 `HelmetProto::ReplayGuard` 邏輯 100% 對稱）
/// 支援 65535 -> 0 自然溢位、斷線重置與過舊重放封包拒收。
class BleReplayGuard {
  bool _initialized = false;
  int _lastSeq = 0;

  bool get isInitialized => _initialized;
  int get lastSeq => _lastSeq;

  void reset() {
    _initialized = false;
    _lastSeq = 0;
  }

  /// 僅在 [seq] 嚴格大於上次序號（以 16-bit 有號差值判斷，允許 1..32767 前進）時回傳 true
  bool accept(int seq) {
    final s = seq & 0xFFFF;
    if (!_initialized) {
      _initialized = true;
      _lastSeq = s;
      return true;
    }
    final rawDiff = (s - _lastSeq) & 0xFFFF;
    final signedDiff = rawDiff >= 0x8000 ? rawDiff - 0x10000 : rawDiff;
    if (signedDiff <= 0) {
      return false;
    }
    _lastSeq = s;
    return true;
  }
}
