import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_helmet_hud/core/constants/ble_constants.dart';
import 'package:smart_helmet_hud/core/protocol/helmet_protocol.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/models/helmet_telemetry.dart';
import 'package:smart_helmet_hud/models/nav_models.dart';
import 'package:smart_helmet_hud/models/oled_frame.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/services/device/device_manager.dart';
import 'package:smart_helmet_hud/services/maps/google_maps_service.dart';
import 'package:smart_helmet_hud/services/navigation/gps_quality_manager.dart';
import 'package:smart_helmet_hud/services/navigation/route_matcher.dart';
import 'package:smart_helmet_hud/services/safety/event_ring_buffer_service.dart';
import 'package:smart_helmet_hud/services/safety/road_safety_advisor.dart';

void main() {
  group('V4 BLE 協定、CRC-16、分片、過期資料與 ACK 測試', () {
    test('HUD 同步封包可用最低 MTU，台灣時間跨日且缺速不會補零', () {
      final time = DateTime.utc(2026, 12, 8, 16, 0, 2);
      final raw = HelmetProtocol.encodeHudSample(
        systemTime: time,
        cmdSeq: 7,
        authToken: 0x12345678,
      );
      final bytes = ByteData.sublistView(raw);
      final packed = bytes.getUint32(14, Endian.little);
      expect(raw, hasLength(20));
      expect(raw[1], BleConstants.pktHudSample);
      expect(packed & 0x1FFFF, 2);
      expect(packed >> 17, BleConstants.hudSpeedUnavailable);
      expect(bytes.getUint16(18, Endian.little),
          HelmetProtocol.crc16Ccitt(raw, 18));
      final moving = HelmetProtocol.encodeHudSample(
        systemTime: time,
        cmdSeq: 8,
        authToken: 0x12345678,
        speedKmh: 24.5,
      );
      expect(ByteData.sublistView(moving).getUint32(14, Endian.little) >> 17, 245);
    });

    test('Telemetry v4 與 ESP32 C++ 基準封包跨語言 CRC-16 完全一致 (0x4ECD)', () {
      final raw = Uint8List(BleConstants.telemetryV4Size);
      final bd = ByteData.sublistView(raw);

      raw[0] = 4; // PROTO_VERSION_V4
      raw[1] = BleConstants.pktTelemetry;
      bd.setUint16(2, 42, Endian.little);
      bd.setUint32(4, 123456, Endian.little);
      // flags: gpsFix|gpsSpeedValid|imuValid|gpsReceiving|detectEnabled|oledOk
      const flags = (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4) | (1 << 9);
      bd.setUint16(8, flags, Endian.little);
      raw[10] = 0; // ARMED
      raw[11] = 0;
      bd.setUint16(12, 485, Endian.little); // 48.5 km/h
      bd.setInt32(14, 25033964, Endian.little);
      bd.setInt32(18, 121564468, Endian.little);
      bd.setInt16(26, 120, Endian.little); // 0.12g
      bd.setInt16(28, -250, Endian.little); // -0.25g
      bd.setInt16(30, 960, Endian.little); // 0.96g
      bd.setInt16(32, -125, Endian.little); // -12.5 deg
      bd.setInt16(34, 32, Endian.little); // 3.2 deg
      raw[36] = 10; // satsUsed
      raw[37] = 13; // satsView
      raw[38] = 255; // firstSnr
      // ctrlPacked: ledMode=0, oledMode=0, tiltLevel=1, hzPreset=1(8Hz)
      raw[39] = (0 & 0x03) | ((0 & 0x03) << 2) | ((1 & 0x03) << 4) | ((1 & 0x03) << 6);
      raw[40] = 207;
      raw[41] = 255; // 無電池 ADC
      raw[50] = 255;
      raw[51] = 255;
      raw[52] = 255;
      raw[53] = 0;
      raw[54] = 0;
      raw[55] = 8;
      raw[56] = 4;
      raw[57] = 0;

      // V4 擴充欄位（對應 test_firmware_v4.cpp 完全相同輸入）
      bd.setUint16(58, 2500, Endian.little); // ttlMs
      bd.setUint32(60, 9, Endian.little); // activeEventId
      bd.setUint16(
        64,
        BleConstants.v4FlagAuthValid | BleConstants.v4FlagImuCalibrated,
        Endian.little,
      );
      bd.setUint16(66, 2850, Endian.little); // peakImpactG = 2.85g
      bd.setUint16(68, 11, Endian.little); // gpsHdop = 1.1
      bd.setInt16(70, 45, Endian.little); // calRollOffset = 4.5 deg
      bd.setInt16(72, -20, Endian.little); // calPitchOffset = -2.0 deg

      final crc = HelmetProtocol.crc16Ccitt(raw, 74);
      expect(crc, 0x4ECD);
      bd.setUint16(74, crc, Endian.little);

      final t0 = DateTime(2026, 12, 1, 20, 0, 0);
      final parsed = HelmetProtocol.decodeTelemetry(raw, receivedAt: t0);
      expect(parsed, isNotNull);
      expect(parsed!.protocolVersion, 4);
      expect(parsed.seq, 42);
      expect(parsed.ttlMs, 2500);
      expect(parsed.activeEventId, 9);
      expect(parsed.authSessionValid, isTrue);
      expect(parsed.supportsExtendedOledModes, isFalse);
      expect(parsed.imuCalibrated, isTrue);
      expect(parsed.peakImpactG, closeTo(2.85, 0.01));
      expect(parsed.gpsHdop, closeTo(1.1, 0.05));
      expect(parsed.calRollOffsetDeg, closeTo(4.5, 0.05));
      expect(parsed.calPitchOffsetDeg, closeTo(-2.0, 0.05));
      expect(parsed.batterySensorPresent, isFalse);
      expect(parsed.batteryPercent, isNull);

      // TTL 過期檢查
      expect(parsed.isExpiredAt(t0.add(const Duration(milliseconds: 1200))), isFalse);
      expect(parsed.isExpiredAt(t0.add(const Duration(milliseconds: 2600))), isTrue);
    });

    test('新 OLED 能力只透過 V4 延伸旗標啟用，保留舊模式及其他旗標', () {
      final raw = Uint8List(BleConstants.telemetryV4Size);
      final bytes = ByteData.sublistView(raw);
      raw[0] = 4;
      raw[1] = BleConstants.pktTelemetry;
      raw[39] = HelmetOledMode.sleep.code << 2;
      const baseFlags =
          BleConstants.v4FlagAuthValid | BleConstants.v4FlagRingFrozen;

      HelmetTelemetry decode(int flags) {
        bytes.setUint16(64, flags, Endian.little);
        bytes.setUint16(74, HelmetProtocol.crc16Ccitt(raw, 74), Endian.little);
        return HelmetProtocol.decodeTelemetry(raw)!;
      }

      final older = decode(baseFlags | (5 << BleConstants.v4OledModeShift));
      expect(older.supportsExtendedOledModes, isFalse);
      expect(older.oledMode, HelmetOledMode.sleep);
      expect(HelmetOledMode.available(extended: false), hasLength(4));
      expect(HelmetOledMode.available(extended: true), hasLength(7));
      for (final mode in [
        HelmetOledMode.clock,
        HelmetOledMode.course,
        HelmetOledMode.status,
      ]) {
        final current = decode(
          baseFlags |
              BleConstants.v4FlagExtendedOled |
              (mode.code << BleConstants.v4OledModeShift),
        );
        expect(current.supportsExtendedOledModes, isTrue);
        expect(current.oledMode, mode);
        expect(current.authSessionValid, isTrue);
        expect(current.ringBufferFrozen, isTrue);
      }
    });

    test('Command V4 / Navigation V4 / ACK V4 / OLED V4 編解碼與竄改拒收', () {
      final cmdBytes = HelmetProtocol.encodeCommandV4(
        cmd: BleConstants.cmdCalibrateImu,
        arg: 0,
        cmdSeq: 88,
        issuedAtMs: 556677,
        ttlMs: 5000,
        authToken: 0x1234ABCD,
      );
      expect(cmdBytes.length, BleConstants.commandV4Size);
      expect(cmdBytes[0], 4);
      expect(cmdBytes[1], BleConstants.pktCommand);
      final cmdBd = ByteData.sublistView(cmdBytes);
      expect(cmdBd.getUint16(16, Endian.little), HelmetProtocol.crc16Ccitt(cmdBytes, 16));

      final navBytes = HelmetProtocol.encodeNavInstructionV4(
        const NavInstructionPayload(
          navState: HelmetNavState.navigating,
          maneuver: NavManeuver.left,
          turnDistanceMeters: 160,
          remainingDistanceMeters: 2200,
          etaMinutes: 7,
          seq: 15,
          roadHintAscii: 'XINYI RD',
          issuedAtMs: 12345,
          ttlMs: 10000,
          authToken: 0x1234ABCD,
          routeFlags: BleConstants.navFlagTwoWheeler | BleConstants.navFlagSharpCurve,
        ),
      );
      expect(navBytes.length, BleConstants.navV4Size);
      final navBd = ByteData.sublistView(navBytes);
      expect(navBd.getUint16(48, Endian.little), HelmetProtocol.crc16Ccitt(navBytes, 48));

      // ACK V4 解碼與 CRC 竄改拒收
      final ackRaw = Uint8List(BleConstants.ackV4Size);
      final ackBd = ByteData.sublistView(ackRaw);
      ackRaw[0] = 4;
      ackRaw[1] = BleConstants.pktAck;
      ackBd.setUint16(2, 88, Endian.little);
      ackRaw[4] = BleConstants.pktCommand;
      ackRaw[5] = BleConstants.cmdAuthHandshake;
      ackRaw[6] = BleAckStatus.ok.code;
      ackRaw[7] = BleConstants.reasonImpactPeak;
      ackBd.setUint32(8, 99999, Endian.little);
      ackBd.setUint32(12, 3, Endian.little);
      ackBd.setUint32(16, 0xCAFEBABE, Endian.little);
      ackBd.setUint16(20, 150, Endian.little);
      ackBd.setUint16(22, HelmetProtocol.crc16Ccitt(ackRaw, 22), Endian.little);

      final ack = HelmetProtocol.decodeAckV4(ackRaw);
      expect(ack, isNotNull);
      expect(ack!.ackSeq, 88);
      expect(ack.grantedToken, 0xCAFEBABE);
      expect(ack.ringSampleCount, 150);

      ackRaw[16] ^= 0x01;
      expect(HelmetProtocol.decodeAckV4(ackRaw), isNull);

      // OLED V4 解碼與分片亂序重組 + 逾時清理
      final oledRaw = Uint8List(BleConstants.oledV4Size);
      final oledBd = ByteData.sublistView(oledRaw);
      oledRaw[0] = 4;
      oledRaw[1] = BleConstants.pktOled;
      oledBd.setUint16(2, 21, Endian.little);
      oledRaw[4] = OledFrameMode.navExpired.code;
      oledRaw[5] = NavManeuver.none.code;
      oledRaw[6] = 0x01;
      oledRaw[7] = 200;
      oledBd.setUint32(154, 44444, Endian.little);
      oledBd.setUint16(158, 3000, Endian.little);
      oledBd.setUint16(160, 7, Endian.little);
      oledBd.setUint16(162, HelmetProtocol.crc16Ccitt(oledRaw, 162), Endian.little);

      final chunks = HelmetProtocol.frameForMtu(
        payload: oledRaw,
        packetType: BleConstants.pktOled,
        maxAttPayload: 20,
        msgId: 9,
      );
      expect(chunks.length, greaterThan(5));

      final reasm = BleChunkReassembler(
        maxLength: 256,
        timeout: const Duration(milliseconds: 500),
      );
      final baseTime = DateTime(2026, 12, 1, 20, 0, 0);
      // 餵入第 0 片後逾時，應自動拋棄髒半包
      expect(reasm.feed(chunks.first, now: baseTime), isNull);
      // 逾時後重新餵入（故意打亂中間兩片順序），仍可完整重組
      final reordered = List<Uint8List>.from(chunks);
      final tmp = reordered[1];
      reordered[1] = reordered[2];
      reordered[2] = tmp;

      Uint8List? assembled;
      final afterTimeout = baseTime.add(const Duration(seconds: 2));
      for (final c in reordered) {
        assembled = reasm.feed(c, now: afterTimeout);
      }
      expect(assembled, isNotNull);
      final decodedOled = HelmetProtocol.decodeOledFrame(assembled!, receivedAt: afterTimeout);
      expect(decodedOled, isNotNull);
      expect(decodedOled!.mode, OledFrameMode.navExpired);
      expect(decodedOled.protocolVersion, 4);
      expect(decodedOled.isExpiredAt(afterTimeout.add(const Duration(seconds: 4))), isTrue);
    });
  });

  group('V4 GPS 品質切換、路線匹配、轉向平滑、離線降級與合規測試', () {
    test('GPS 品質判定、智慧切換與異常瞬移跳點過濾', () {
      final mgr = GpsQualityManager();
      final t0 = DateTime(2026, 12, 1, 20, 10, 0);

      final weakHelmet = HelmetTelemetry(
        protocolVersion: 4,
        seq: 1,
        uptimeMs: 1000,
        receivedAt: t0,
        gpsFix: true,
        gpsSpeedValid: true,
        imuValid: true,
        gpsReceiving: true,
        detectEnabled: true,
        buzzerMuted: false,
        ledOn: false,
        buzzerOn: false,
        buttonPressed: false,
        oledOk: true,
        navActive: false,
        batterySensorPresent: false,
        gpsAltValid: false,
        gpsCourseValid: false,
        gpsTimeValid: false,
        hasLastFix: true,
        alarmState: HelmetAlarmState.armed,
        secondsLeft: 0,
        speedKmh: 30,
        latitude: 25.0339,
        longitude: 121.5644,
        satsUsed: 3,
        satsView: 5,
        gpsBytes: 100,
        gpsChecksumOk: 10,
        gpsChecksumFail: 0,
        ledMode: HelmetLedMode.auto,
        oledMode: HelmetOledMode.hud,
        tiltThresholdDeg: 60,
        telemetryHz: 8,
        oledContrast: 207,
        navState: HelmetNavState.idle,
        navManeuver: NavManeuver.none,
        fwMajor: 4,
        fwMinor: 0,
        gpsHdop: 6.2,
      );

      final goodPhone = PhoneGpsFix(
        location: const GeoPoint(25.03396, 121.56447),
        accuracyMeters: 6.0,
        speedKmh: 32.0,
        headingDeg: 90.0,
        timestamp: t0,
      );

      // 智慧切換：安全帽 HDOP 6.2 偏弱 -> 自動切至精度 ±6m 的手機 GPS
      final r1 = mgr.resolve(
        isDemoMode: false,
        telemetry: weakHelmet,
        phoneFix: goodPhone,
        allowPhoneFallback: true,
        preference: GpsSourcePreference.auto,
        now: t0,
      );
      expect(r1.source, ActiveGpsSource.phoneFallback);
      expect(r1.quality, GpsQualityGrade.excellent);

      // 模擬 0.5 秒內瞬移 500 公尺（推算時速 3600 km/h）-> 應判定為 GPS 跳點並濾除
      final jumpedPhone = PhoneGpsFix(
        location: const GeoPoint(25.03850, 121.56447),
        accuracyMeters: 8.0,
        timestamp: t0.add(const Duration(milliseconds: 500)),
      );
      final r2 = mgr.resolve(
        isDemoMode: false,
        telemetry: null,
        phoneFix: jumpedPhone,
        allowPhoneFallback: true,
        preference: GpsSourcePreference.auto,
        now: t0.add(const Duration(milliseconds: 500)),
      );
      expect(r2.rejectedJump, isTrue);
      expect(r2.location!.lat, closeTo(25.03396, 1e-4));

      // GPS 全部逾時失效 -> 誠實回傳 invalid + null 座標，絕不虛構位置
      final r3 = mgr.resolve(
        isDemoMode: false,
        telemetry: weakHelmet,
        phoneFix: goodPhone,
        allowPhoneFallback: true,
        preference: GpsSourcePreference.auto,
        now: t0.add(const Duration(seconds: 20)),
      );
      expect(r3.location, isNull);
      expect(r3.quality, GpsQualityGrade.invalid);
    });

    test('路線匹配、急彎曲率偵測與轉向距離 EMA 平滑防抖動', () {
      // L 型 90 度急彎折線（先往北 100m，再右轉往東 120m）
      const poly = [
        GeoPoint(25.03000, 121.56000),
        GeoPoint(25.03090, 121.56000),
        GeoPoint(25.03090, 121.56120),
      ];
      // 騎士偏離路線約 6 公尺
      final match = RouteMatcher.matchToPolyline(
        currentPos: const GeoPoint(25.03030, 121.56006),
        polyline: poly,
        headingDeg: 0.0,
      );
      expect(match.distanceFromRouteMeters, lessThan(10.0));
      expect(match.snappedPoint.lng, closeTo(121.56000, 1e-5));
      expect(match.headingAligned, isTrue);
      expect(match.sharpCurveAhead, isTrue);
      expect(match.upcomingCurveAngleDeg, greaterThan(80.0));

      // 轉向距離平滑器抑制 5m 微小反向倒退跳動
      final smoother = TurnDistanceSmoother();
      final d1 = smoother.smooth(stepIndex: 0, rawDistanceMeters: 100.0);
      final d2 = smoother.smooth(stepIndex: 0, rawDistanceMeters: 105.0);
      final d3 = smoother.smooth(stepIndex: 0, rawDistanceMeters: 80.0);
      expect(d1, 100.0);
      expect(d2, 100.0); // 抑制微小反向跳動
      expect(d3, lessThan(100.0));
      expect(d3, greaterThan(80.0)); // EMA 平滑過渡
    });

    test('無網路離線降級不虛構轉向與道路速限，且汽車路線必顯示合規警告', () {
      final offline = GoogleMapsService.buildOfflineDegradedRoute(
        origin: const GeoPoint(25.0339, 121.5644),
        destination: const GeoPoint(25.0477, 121.5170),
        destinationName: '台北車站',
      );
      expect(offline.complianceMode, RouteComplianceMode.offlineCompassDegraded);
      expect(offline.isVerifiedTwoWheeler, isFalse);
      expect(offline.complianceMode.requiresComplianceBanner, isTrue);
      expect(offline.steps.length, 1);

      final advisories = RoadSafetyAdvisor.evaluate(
        enabled: true,
        telemetry: null,
        gpsState: const ResolvedGpsState(
          location: GeoPoint(25.0339, 121.5644),
          source: ActiveGpsSource.phoneFallback,
          quality: GpsQualityGrade.good,
          qualityDetail: '精度 ±8m',
          switchReason: 'test',
        ),
        nav: NavigationSnapshot(
          navState: HelmetNavState.navigating,
          activeRoute: offline.copyWith(
            complianceMode: RouteComplianceMode.automobileFallbackUnverified,
          ),
          sharpCurveAhead: true,
          upcomingCurveAngleDeg: 65,
        ),
        activeRideDuration: const Duration(minutes: 50),
        bleDataStale: false,
      );
      expect(advisories.any((a) => a.code == 'AUTO_ROUTE_WARNING'), isTrue);
      expect(advisories.any((a) => a.code == 'SHARP_CURVE'), isTrue);
      expect(advisories.any((a) => a.code == 'FATIGUE_REST'), isTrue);
    });
  });

  group('V4 事件環形緩衝區與騎乘紀錄中斷恢復測試', () {
    test('EventRingBufferService 觸發後錄製滿事件後樣本即自動凍結並匯出 JSON', () {
      final ring = EventRingBufferService();
      final base = DateTime(2026, 12, 1, 20, 20, 0);
      for (int i = 0; i < 60; i++) {
        ring.push(SensorSamplePoint(
          timestamp: base.add(Duration(milliseconds: i * 100)),
          ax: 0.1,
          ay: 0.0,
          az: 1.0,
          roll: 5.0,
          pitch: 2.0,
          speedKmh: 35.0,
        ));
      }
      expect(ring.isFrozen, isFalse);

      ring.triggerEventCapture(12);
      bool frozeNow = false;
      for (int i = 0; i < EventRingBufferService.postEventSamples + 5; i++) {
        final f = ring.push(SensorSamplePoint(
          timestamp: base.add(Duration(milliseconds: (60 + i) * 100)),
          ax: i == 0 ? 3.2 : 0.0,
          ay: 0.0,
          az: 1.0,
          roll: 70.0,
          pitch: -10.0,
          speedKmh: 0.0,
          alarmState: HelmetAlarmState.countdown,
          impactDetected: i == 0,
        ));
        if (f) frozeNow = true;
      }
      expect(frozeNow, isTrue);
      expect(ring.isFrozen, isTrue);
      expect(ring.capturedEventId, 12);
      final summary = ring.computeSummary();
      expect(summary.maxImpactG, greaterThan(3.0));
      expect(summary.maxAbsRollDeg, closeTo(70.0, 0.1));
      expect(ring.exportSnapshotJson(), contains('"imp":1'));
    });

    test('ActiveRideSession 中斷恢復草稿序列化／反序列化完整還原騎乘分析數據', () {
      final orig = ActiveRideSession(
        startedAt: DateTime(2026, 12, 1, 19, 30, 0),
        distanceMeters: 4250.5,
        maxSpeedKmh: 62.4,
        speedSum: 1200.0,
        speedSamples: 30,
        alertCount: 1,
        harshAccelCount: 2,
        harshBrakeCount: 3,
        maxLeftLeanDeg: 28.5,
        maxRightLeanDeg: 31.2,
        routePoints: const [
          GeoPoint(25.0339, 121.5644),
          GeoPoint(25.0350, 121.5610),
        ],
      );
      final restored = ActiveRideSession.fromDraftJson(orig.toDraftJson());
      expect(restored.recoveredFromCrash, isTrue);
      expect(restored.distanceMeters, closeTo(4250.5, 0.01));
      expect(restored.maxSpeedKmh, closeTo(62.4, 0.01));
      expect(restored.harshAccelCount, 2);
      expect(restored.harshBrakeCount, 3);
      expect(restored.maxLeftLeanDeg, closeTo(28.5, 0.01));
      expect(restored.maxRightLeanDeg, closeTo(31.2, 0.01));
      expect(restored.routePoints.length, 2);
    });
  });
}
