import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_helmet_hud/core/constants/ble_constants.dart';
import 'package:smart_helmet_hud/core/protocol/helmet_protocol.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/models/helmet_telemetry.dart';
import 'package:smart_helmet_hud/models/nav_models.dart';
import 'package:smart_helmet_hud/models/oled_frame.dart';
import 'package:smart_helmet_hud/services/maps/google_maps_service.dart';
import 'package:smart_helmet_hud/services/navigation/navigation_service.dart';
import 'package:smart_helmet_hud/services/sensor/sensor_data_service.dart';

void main() {
  group('BLE Protocol v3/v2 編解碼、CRC-16 與低 MTU 分片重組測試', () {
    Uint8List buildStandardV3TelemetryVector() {
      // 與 firmware/tests/test_firmware_core.cpp 完全相同的測試向量，驗證 C++ 與 Dart CRC16 皆為 0xB12E
      final pkt = Uint8List(BleConstants.telemetryV3Size);
      final bd = ByteData.sublistView(pkt);
      pkt[0] = 3;
      pkt[1] = 1;
      bd.setUint16(2, 42, Endian.little);
      bd.setUint32(4, 123456, Endian.little);

      // flags: gpsFix|speed|imu|gpsRx|detect|ledOn|btn|oledOk|navActive|timeValid
      final flags = (1 << 0) |
          (1 << 1) |
          (1 << 2) |
          (1 << 3) |
          (1 << 4) |
          (1 << 6) |
          (1 << 8) |
          (1 << 9) |
          (1 << 10) |
          (1 << 14);
      bd.setUint16(8, flags, Endian.little);
      pkt[10] = HelmetAlarmState.countdown.code;
      pkt[11] = 11;
      bd.setUint16(12, 486, Endian.little); // 48.6 km/h
      bd.setInt32(14, 25033964, Endian.little);
      bd.setInt32(18, 121564468, Endian.little);
      // altValid=false, courseValid=false -> 0
      bd.setInt16(26, 125, Endian.little); // 0.125g
      bd.setInt16(28, -342, Endian.little); // -0.342g
      bd.setInt16(30, 941, Endian.little); // 0.941g
      bd.setInt16(32, -185, Endian.little); // -18.5 deg
      bd.setInt16(34, 62, Endian.little); // 6.2 deg
      pkt[36] = 9;
      pkt[37] = 13;
      pkt[38] = 38;
      // ledMode=0, oledMode=2 (NAV), tiltLevel=1, hzPreset=1 (8Hz)
      pkt[39] = 0 | (2 << 2) | (1 << 4) | (1 << 6);
      pkt[40] = 220;
      pkt[41] = 255; // 無電池 ADC
      bd.setUint32(42, 98765, Endian.little);
      bd.setUint16(46, 512, Endian.little);
      bd.setUint16(48, 3, Endian.little);
      pkt[50] = 18;
      pkt[51] = 30;
      pkt[52] = 45;
      pkt[53] = HelmetNavState.navigating.code;
      pkt[54] = NavManeuver.left.code;
      pkt[55] = 8;
      pkt[56] = 3;
      pkt[57] = 0;

      final crc = HelmetProtocol.crc16Ccitt(pkt, 58);
      bd.setUint16(58, crc, Endian.little);
      return pkt;
    }

    test('Telemetry v3 跨語言 CRC-16 與完整欄位解碼（含三軸加速度與按鈕狀態）', () {
      final raw = buildStandardV3TelemetryVector();
      final crc = ByteData.sublistView(raw).getUint16(58, Endian.little);
      expect(crc, equals(0xB12E));

      final t = HelmetProtocol.decodeTelemetry(raw);
      expect(t, isNotNull);
      expect(t!.protocolVersion, 3);
      expect(t.seq, 42);
      expect(t.alarmState, HelmetAlarmState.countdown);
      expect(t.secondsLeft, 11);
      expect(t.speedKmh, closeTo(48.6, 0.01));
      expect(t.latitude, closeTo(25.033964, 0.000001));
      expect(t.longitude, closeTo(121.564468, 0.000001));
      expect(t.accelX, closeTo(0.125, 0.001));
      expect(t.accelY, closeTo(-0.342, 0.001));
      expect(t.accelZ, closeTo(0.941, 0.001));
      expect(t.rollDeg, closeTo(-18.5, 0.1));
      expect(t.pitchDeg, closeTo(6.2, 0.1));
      expect(t.buttonPressed, isTrue);
      expect(t.oledMode, HelmetOledMode.navigation);
      expect(t.oledContrast, 220);
      expect(t.batterySensorPresent, isFalse);
      expect(t.batteryPercent, isNull); // 絕不虛構電池電量
      expect(t.twTimeText, '18:30:45');
      expect(t.navManeuver, NavManeuver.left);
    });

    test('Telemetry v3 封包位元損毀時 CRC 校驗應拒收', () {
      final raw = buildStandardV3TelemetryVector();
      raw[12] ^= 0x04;
      expect(HelmetProtocol.decodeTelemetry(raw), isNull);
    });

    test('向下相容舊版 v2 20-byte 封包解碼', () {
      final v2 = Uint8List(20);
      final bd = ByteData.sublistView(v2);
      v2[0] = 2;
      v2[1] = 0x01 | 0x02 | 0x04 | 0x08 | 0x10;
      v2[2] = 0; // ARMED
      v2[3] = 0;
      bd.setUint16(4, 355, Endian.little); // 35.5 km/h
      bd.setInt16(6, 125, Endian.little); // 12.5 deg roll
      bd.setInt32(8, 25033964, Endian.little);
      bd.setInt32(12, 121564468, Endian.little);
      bd.setInt8(16, -4); // -4 deg pitch
      v2[17] = (7 << 4) | 11;
      v2[18] = 0x14; // led=0, oled=1 (BIG_SPEED), tilt=1 (60)
      v2[19] = 35;

      final t = HelmetProtocol.decodeTelemetry(v2);
      expect(t, isNotNull);
      expect(t!.protocolVersion, 2);
      expect(t.speedKmh, closeTo(35.5, 0.01));
      expect(t.rollDeg, closeTo(12.5, 0.1));
      expect(t.pitchDeg, closeTo(-4.0, 0.1));
      expect(t.oledMode, HelmetOledMode.bigSpeed);
      expect(t.satsUsed, 7);
      expect(t.satsView, 11);
    });

    test('低 MTU (20 bytes) 分片傳輸與重組完整 156-byte OLED Mirror 封包', () {
      final raw = Uint8List(BleConstants.oledV3Size);
      final bd = ByteData.sublistView(raw);
      raw[0] = 3;
      raw[1] = BleConstants.pktOled;
      bd.setUint16(2, 99, Endian.little);
      raw[4] = OledFrameMode.navigation.code;
      raw[5] = NavManeuver.right.code;
      raw[6] = (1 << 3) | (1 << 4);
      raw[7] = 180;
      raw.setRange(8, 12, '120m'.codeUnits);
      raw.setRange(28, 38, 'TURN RIGHT'.codeUnits);
      raw.setRange(28 + 21 * 5, 28 + 21 * 5 + 11, '42.0km/h BT'.codeUnits);
      bd.setUint16(154, HelmetProtocol.crc16Ccitt(raw, 154), Endian.little);

      final chunks = HelmetProtocol.frameForMtu(
        payload: raw,
        packetType: BleConstants.pktOled,
        maxAttPayload: 20,
        msgId: 7,
      );
      expect(chunks.length, greaterThan(1));
      for (final c in chunks) {
        expect(c.length, lessThanOrEqualTo(20));
      }

      final reasm = BleChunkReassembler(maxLength: 256);
      Uint8List? assembled;
      for (final c in chunks) {
        assembled = reasm.feed(c);
      }
      expect(assembled, isNotNull);
      final frame = HelmetProtocol.decodeOledFrame(assembled!);
      expect(frame, isNotNull);
      expect(frame!.seq, 99);
      expect(frame.mode, OledFrameMode.navigation);
      expect(frame.navIcon, NavManeuver.right);
      expect(frame.heroText, '120m');
      expect(frame.lines[0], 'TURN RIGHT');
      expect(frame.lines[5], '42.0km/h BT');
    });

    test('導航指令 v3 編碼含 CRC-16 與純 ASCII 路名過濾', () {
      final nav = const NavInstructionPayload(
        navState: HelmetNavState.navigating,
        maneuver: NavManeuver.uTurn,
        turnDistanceMeters: 85,
        remainingDistanceMeters: 1850,
        etaMinutes: 6,
        seq: 12,
        roadHintAscii: '信義路 Xinyi Rd Sec.5',
      );
      final encoded = HelmetProtocol.encodeNavInstructionV3(nav);
      expect(encoded.length, BleConstants.navV3Size);
      expect(encoded[0], 3);
      expect(encoded[1], BleConstants.pktNav);
      expect(encoded[3], NavManeuver.uTurn.code);
      final crc = ByteData.sublistView(encoded).getUint16(36, Endian.little);
      expect(crc, HelmetProtocol.crc16Ccitt(encoded, 36));
    });
  });

  group('地理運算、路線導航與偏離重算測試', () {
    test('Haversine 距離與 Polyline 解碼正確', () {
      const a = GeoPoint(25.033964, 121.564468); // 台北 101
      const b = GeoPoint(25.029659, 121.536287); // 大安森林公園
      final dist = GeoUtils.distanceMeters(a, b);
      expect(dist, inInclusiveRange(2700, 3100));

      // 標準 Google Encoded Polyline 測試向量
      final pts = GeoUtils.decodePolyline('_p~iF~ps|U_ulLnnqC_mqNvxq`@');
      expect(pts.length, 3);
      expect(pts[0].lat, closeTo(38.5, 0.01));
      expect(pts[0].lng, closeTo(-120.2, 0.01));
    });

    test('NavigationService 導航同步 OLED、偏離偵測重算與抵達狀態', () async {
      final maps = GoogleMapsService();
      final nav = NavigationService(mapsService: maps);
      final pushed = <NavInstructionPayload>[];

      final route = maps.buildDemoRoute(
        origin: const GeoPoint(25.033964, 121.564468),
        destination: const GeoPoint(25.029659, 121.536287),
        destinationName: '大安森林公園',
      );

      await nav.startRoute(
        route: route,
        onSendBleNav: (p) async {
          pushed.add(p);
          return true;
        },
      );
      expect(nav.snapshot.isNavigating, isTrue);
      expect(pushed, isNotEmpty);

      // 連續 3 次大幅偏離路線 -> 自動觸發重新規劃
      const offPoint = GeoPoint(25.042000, 121.560000);
      for (int i = 0; i < 3; i++) {
        await nav.updatePosition(
          currentPos: offPoint,
          speedKmh: 35,
          googleApiKey: '',
          travelMode: 'TWO_WHEELER',
          allowDemoFallback: true,
          onSendBleNav: (p) async {
            pushed.add(p);
            return true;
          },
        );
      }
      expect(pushed.any((p) => p.navState == HelmetNavState.offRoute), isTrue);

      // 移動到終點 -> 觸發 ARRIVED 並傳送抵達指示至 OLED
      await nav.updatePosition(
        currentPos: route.destination,
        speedKmh: 10,
        googleApiKey: '',
        travelMode: 'TWO_WHEELER',
        allowDemoFallback: true,
        onSendBleNav: (p) async {
          pushed.add(p);
          return true;
        },
      );
      expect(nav.snapshot.navState, HelmetNavState.arrived);
      expect(pushed.last.navState, HelmetNavState.arrived);
      expect(pushed.last.maneuver, NavManeuver.arrive);

      await nav.dispose();
    });

    test('SensorDataService Demo Mode 同源 OLED 與警報控制測試', () async {
      final svc = SensorDataService();
      svc.startDemoMode();
      await Future<void>.delayed(const Duration(milliseconds: 220));

      expect(svc.latestTelemetry, isNotNull);
      expect(svc.latestTelemetry!.isDemo, isTrue);
      expect(svc.latestTelemetry!.batterySensorPresent, isFalse);
      expect(svc.latestTelemetry!.batteryPercent, isNull);
      expect(svc.latestOledFrame, isNotNull);

      svc.applyDemoCommand(BleConstants.cmdSetOledMode, HelmetOledMode.clock.code);
      expect(svc.latestOledFrame!.mode, OledFrameMode.clock);
      expect(svc.latestOledFrame!.heroText, matches(RegExp(r'^\d{2}:\d{2}$')));
      expect(svc.latestOledFrame!.isDemo, isTrue);
      svc.applyDemoCommand(BleConstants.cmdSetOledMode, HelmetOledMode.course.code);
      expect(svc.latestOledFrame!.mode, OledFrameMode.course);
      svc.applyDemoCommand(BleConstants.cmdSetOledMode, HelmetOledMode.status.code);
      expect(svc.latestOledFrame!.mode, OledFrameMode.status);
      expect(svc.latestOledFrame!.lines, contains('HELMET STATUS'));

      svc.applyDemoCommand(BleConstants.cmdStartTest, 0);
      expect(svc.latestTelemetry!.alarmState, HelmetAlarmState.countdown);
      expect(svc.latestOledFrame!.mode, OledFrameMode.countdown);

      svc.applyDemoCommand(BleConstants.cmdDismiss, 0);
      expect(svc.latestTelemetry!.alarmState, HelmetAlarmState.waitRecovery);

      svc.applyDemoCommand(BleConstants.cmdSetOledBrightness, 128);
      expect(svc.latestOledFrame!.contrast, 128);

      await svc.dispose();
    });
  });
}
