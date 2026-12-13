import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:smart_helmet_hud/core/constants/ble_constants.dart';
import 'package:smart_helmet_hud/core/protocol/helmet_protocol.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/models/helmet_telemetry.dart';
import 'package:smart_helmet_hud/models/nav_models.dart';
import 'package:smart_helmet_hud/models/ride_models.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/services/ble/ble_service.dart';
import 'package:smart_helmet_hud/services/device/device_manager.dart';
import 'package:smart_helmet_hud/services/maps/google_maps_service.dart';
import 'package:smart_helmet_hud/services/navigation/gps_quality_manager.dart';
import 'package:smart_helmet_hud/services/safety/event_ring_buffer_service.dart';
import 'package:smart_helmet_hud/services/safety/road_safety_advisor.dart';

/// 建立標準合法 V4 Telemetry 封包（76 bytes + CRC-16）供單元測試使用
Uint8List buildValidV4TelemetryPacket({
  required int seq,
  bool imuValid = true,
  bool gpsFix = true,
  bool gpsSpeedValid = true,
  bool batterySensorPresent = false,
  int alarmCode = 0,
  double lat = 25.033964,
  double lng = 121.564468,
  double speedKmh = 36.5,
}) {
  final buf = Uint8List(BleConstants.telemetryV4Size);
  final bd = ByteData.sublistView(buf);
  buf[0] = BleConstants.protocolVersionV4;
  buf[1] = BleConstants.pktTelemetry;
  bd.setUint16(2, seq & 0xFFFF, Endian.little);
  bd.setUint32(4, 12000 + seq * 125, Endian.little);

  int flags = (1 << 4) | (1 << 9); // detectEnabled | oledOk
  if (gpsFix) flags |= (1 << 0) | (1 << 3);
  if (gpsSpeedValid) flags |= (1 << 1);
  if (imuValid) flags |= (1 << 2);
  if (batterySensorPresent) flags |= (1 << 11);
  bd.setUint16(8, flags, Endian.little);

  buf[10] = alarmCode;
  buf[11] = 0;
  bd.setUint16(12, (speedKmh * 10).round(), Endian.little);
  bd.setInt32(14, (lat * 1000000).round(), Endian.little);
  bd.setInt32(18, (lng * 1000000).round(), Endian.little);
  bd.setInt16(26, 120, Endian.little); // ax = 0.12g
  bd.setInt16(28, -50, Endian.little); // ay = -0.05g
  bd.setInt16(30, 995, Endian.little); // az = 0.995g
  bd.setInt16(32, 45, Endian.little); // roll = 4.5 deg
  bd.setInt16(34, -20, Endian.little); // pitch = -2.0 deg
  buf[36] = gpsFix ? 8 : 0;
  buf[37] = gpsFix ? 11 : 2;
  buf[38] = 35;
  buf[39] = 0x10; // tilt 60 deg
  buf[40] = 207;
  buf[41] = 0xFF; // 無電池 ADC
  buf[55] = 8; // 8 Hz
  buf[56] = 4; // fwMajor
  buf[57] = 1; // fwMinor
  bd.setUint16(58, 2500, Endian.little); // ttlMs
  bd.setUint32(60, 0, Endian.little);
  bd.setUint16(
    64,
    BleConstants.v4FlagAuthValid | BleConstants.v4FlagImuCalibrated,
    Endian.little,
  );
  bd.setUint16(66, 1020, Endian.little); // peakImpactG = 1.02g
  bd.setUint16(68, 12, Endian.little); // HDOP = 1.2
  final crc = HelmetProtocol.crc16Ccitt(buf, 74);
  bd.setUint16(74, crc, Endian.little);
  return buf;
}

void main() {
  group('V4.1 GPS 失效、過期與異常跳點測試', () {
    test('安全帽未定位且手機 GPS 逾時時不應虛構座標', () {
      final mgr = GpsQualityManager();
      final now = DateTime(2026, 12, 1, 10, 0, 30);

      final staleHelmet = HelmetProtocol.decodeTelemetry(
        buildValidV4TelemetryPacket(seq: 1, gpsFix: false, gpsSpeedValid: false),
        receivedAt: now,
      );
      final expiredPhone = PhoneGpsFix(
        location: const GeoPoint(25.033964, 121.564468),
        accuracyMeters: 8.0,
        timestamp: now.subtract(const Duration(seconds: 20)),
      );

      final resolved = mgr.resolve(
        isDemoMode: false,
        telemetry: staleHelmet,
        phoneFix: expiredPhone,
        allowPhoneFallback: true,
        preference: GpsSourcePreference.auto,
        now: now,
      );

      expect(resolved.location, isNull);
      expect(resolved.source, ActiveGpsSource.none);
      expect(resolved.quality, GpsQualityGrade.invalid);
      expect(resolved.isStale, isTrue);
    });

    test('GPS 瞬移異常跳點應被濾除，後續正常座標可自動恢復', () {
      final mgr = GpsQualityManager();
      final t0 = DateTime(2026, 12, 1, 10, 1, 0);

      final fix1 = PhoneGpsFix(
        location: const GeoPoint(25.033964, 121.564468),
        accuracyMeters: 6.0,
        speedKmh: 35.0,
        timestamp: t0,
      );
      final r1 = mgr.resolve(
        isDemoMode: false,
        telemetry: null,
        phoneFix: fix1,
        allowPhoneFallback: true,
        preference: GpsSourcePreference.preferPhone,
        now: t0,
      );
      expect(r1.rejectedJump, isFalse);
      expect(r1.location!.lat, closeTo(25.033964, 1e-6));

      // 0.5 秒內瞬移約 1.1 公里（推算時速 > 7000 km/h）應判定跳點並沿用舊點
      final t1 = t0.add(const Duration(milliseconds: 500));
      final jumpFix = PhoneGpsFix(
        location: const GeoPoint(25.044000, 121.564468),
        accuracyMeters: 20.0,
        speedKmh: 35.0,
        timestamp: t1,
      );
      final rJump = mgr.resolve(
        isDemoMode: false,
        telemetry: null,
        phoneFix: jumpFix,
        allowPhoneFallback: true,
        preference: GpsSourcePreference.preferPhone,
        now: t1,
      );
      expect(rJump.rejectedJump, isTrue);
      expect(rJump.location!.lat, closeTo(25.033964, 1e-6));

      // 1 秒後回到合理位移 (~10m)，應恢復接受
      final t2 = t0.add(const Duration(seconds: 1));
      final normalFix = PhoneGpsFix(
        location: const GeoPoint(25.034054, 121.564468),
        accuracyMeters: 6.0,
        speedKmh: 36.0,
        timestamp: t2,
      );
      final rRecover = mgr.resolve(
        isDemoMode: false,
        telemetry: null,
        phoneFix: normalFix,
        allowPhoneFallback: true,
        preference: GpsSourcePreference.preferPhone,
        now: t2,
      );
      expect(rRecover.rejectedJump, isFalse);
      expect(rRecover.location!.lat, closeTo(25.034054, 1e-6));
    });
  });

  group('V4.1 BLE 防重放、封包遺失、分片逾時與斷線例外防護', () {
    test('BleReplayGuard 支援 16-bit 溢位、拒收重放並於斷線 reset 後重新接受', () {
      final guard = BleReplayGuard();
      expect(guard.accept(1), isTrue);
      expect(guard.accept(1), isFalse); // 重複封包拒收
      expect(guard.accept(2), isTrue);
      expect(guard.accept(1), isFalse); // 過舊封包拒收
      expect(guard.accept(5), isTrue); // 中間遺失 3,4 後仍可繼續

      // 驗證 16-bit 自然溢位：65534 -> 65535 -> 0 -> 1
      guard.reset();
      expect(guard.accept(65534), isTrue);
      expect(guard.accept(65535), isTrue);
      expect(guard.accept(0), isTrue);
      expect(guard.accept(65535), isFalse); // 溢位後回頭重放拒收
      expect(guard.accept(1), isTrue);

      // 模擬斷線 reset
      guard.reset();
      expect(guard.accept(0), isTrue);
    });

    test('BleService 遇非預期斷線時取消等待中之 ACK 絕不外洩 StateError', () async {
      final ble = BleService();
      final pendingFuture = ble.awaitPendingAckSafelyForTest(
        42,
        timeout: const Duration(seconds: 2),
      );

      // 立即觸發斷線清理（內部會對 _pendingAcks 執行 completeError(StateError)）
      await ble.triggerUnexpectedDisconnectForTest();

      final result = await pendingFuture;
      expect(result, isNull);
      expect(ble.diagnostics.state, BleLinkState.reconnecting);
      await ble.dispose();
    });

    test('BleService 整合封包遺失、重放攔截、CRC 損毀與斷線重連後序號歸零', () async {
      final ble = BleService();
      final received = <HelmetTelemetry>[];
      final sub = ble.telemetryStream.listen(received.add);

      // 1. 正常接收 seq=10
      final p10 = buildValidV4TelemetryPacket(seq: 10);
      ble.ingestTelemetryBytesForTest(p10);

      // 2. 重放同一筆 seq=10 應被攔截
      ble.ingestTelemetryBytesForTest(p10);

      // 3. 封包遺失 seq=11,12 後收到 seq=13 應正常接收
      ble.ingestTelemetryBytesForTest(buildValidV4TelemetryPacket(seq: 13));

      // 4. CRC 損毀封包應計入 packetErrors 且不推送
      final corrupted = Uint8List.fromList(buildValidV4TelemetryPacket(seq: 14));
      corrupted[20] ^= 0xFF;
      ble.ingestTelemetryBytesForTest(corrupted);

      // 5. 低 MTU (20B) 分片傳輸 seq=15 應正確重組
      final p15 = buildValidV4TelemetryPacket(seq: 15);
      final chunks = HelmetProtocol.frameForMtu(
        payload: p15,
        packetType: BleConstants.pktTelemetry,
        maxAttPayload: 20,
        msgId: 7,
      );
      expect(chunks.length, greaterThan(1));
      for (final c in chunks) {
        ble.ingestTelemetryBytesForTest(c);
      }

      // 6. 斷線清理後防重放視窗重置，新連線從 seq=1 開始可正常接收
      await ble.triggerUnexpectedDisconnectForTest();
      ble.ingestTelemetryBytesForTest(buildValidV4TelemetryPacket(seq: 1));

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received.map((e) => e.seq).toList(), [10, 13, 15, 1]);
      expect(ble.diagnostics.replayPacketsDropped, 1);
      expect(ble.diagnostics.packetErrors, 1);

      await sub.cancel();
      await ble.dispose();
    });

    test('低 MTU 分片遺失逾時後，下一筆新封包能自動重置並完成重組', () {
      final reassembler = BleChunkReassembler(
        maxLength: 160,
        timeout: const Duration(milliseconds: 500),
      );
      final t0 = DateTime(2026, 12, 1, 11, 0, 0);

      final lostPkt = buildValidV4TelemetryPacket(seq: 20);
      final badChunks = HelmetProtocol.frameForMtu(
        payload: lostPkt,
        packetType: BleConstants.pktTelemetry,
        maxAttPayload: 20,
        msgId: 1,
      );
      // 故意遺失最後一片
      for (int i = 0; i < badChunks.length - 1; i++) {
        expect(reassembler.feed(badChunks[i], now: t0), isNull);
      }

      // 超過逾時門檻後收到新封包 msgId=2
      final t1 = t0.add(const Duration(milliseconds: 900));
      final goodPkt = buildValidV4TelemetryPacket(seq: 21);
      final goodChunks = HelmetProtocol.frameForMtu(
        payload: goodPkt,
        packetType: BleConstants.pktTelemetry,
        maxAttPayload: 20,
        msgId: 2,
      );
      Uint8List? assembled;
      for (final c in goodChunks) {
        assembled = reassembler.feed(c, now: t1);
      }
      expect(assembled, isNotNull);
      final decoded = HelmetProtocol.decodeTelemetry(assembled!);
      expect(decoded?.seq, 21);
    });
  });

  group('V4.1 手機關機 / 系統回收後騎乘紀錄完整恢復測試', () {
    test('ActiveRideSession 草稿持久化序列化與異常關機復原一致', () {
      final started = DateTime(2026, 12, 1, 9, 30, 0);
      final session = ActiveRideSession(
        startedAt: started,
        distanceMeters: 4820.5,
        maxSpeedKmh: 62.4,
        speedSum: 1840.0,
        speedSamples: 50,
        alertCount: 1,
        harshAccelCount: 2,
        harshBrakeCount: 3,
        maxLeftLeanDeg: 27.5,
        maxRightLeanDeg: 31.2,
        routePoints: const [
          GeoPoint(25.033964, 121.564468),
          GeoPoint(25.035100, 121.566200),
          GeoPoint(25.037200, 121.568100),
        ],
        isDemo: false,
      );

      final encodedJson = jsonEncode(session.toDraftJson());
      final restored = ActiveRideSession.fromDraftJson(
        Map<String, dynamic>.from(jsonDecode(encodedJson) as Map),
      );

      expect(restored.recoveredFromCrash, isTrue);
      expect(restored.startedAt, started);
      expect(restored.distanceMeters, closeTo(4820.5, 1e-6));
      expect(restored.maxSpeedKmh, closeTo(62.4, 1e-6));
      expect(restored.avgSpeedKmh, closeTo(36.8, 1e-6));
      expect(restored.alertCount, 1);
      expect(restored.harshAccelCount, 2);
      expect(restored.harshBrakeCount, 3);
      expect(restored.maxLeftLeanDeg, closeTo(27.5, 1e-6));
      expect(restored.maxRightLeanDeg, closeTo(31.2, 1e-6));
      expect(restored.routePoints.length, 3);
    });
  });

  group('V4.1 感測器異常與事件環形緩衝快照測試', () {
    test('IMU 離線與無電池 ADC 時絕不虛構姿態、加速度或電量，且不誤報大傾角', () {
      final raw = buildValidV4TelemetryPacket(
        seq: 1,
        imuValid: false,
        gpsFix: true,
        gpsSpeedValid: false,
        batterySensorPresent: false,
      );
      final t = HelmetProtocol.decodeTelemetry(raw)!;

      expect(t.imuValid, isFalse);
      expect(t.accelX, isNull);
      expect(t.accelY, isNull);
      expect(t.accelZ, isNull);
      expect(t.rollDeg, isNull);
      expect(t.pitchDeg, isNull);
      expect(t.totalG, isNull);
      expect(t.speedKmh, isNull);
      expect(t.batteryPercent, isNull);

      final advisories = RoadSafetyAdvisor.evaluate(
        enabled: true,
        telemetry: t,
        gpsState: const ResolvedGpsState(
          location: GeoPoint(25.033964, 121.564468),
          source: ActiveGpsSource.helmetNeo6m,
          quality: GpsQualityGrade.good,
          speedKmh: 40.0,
          qualityDetail: '衛星 8 顆',
          switchReason: '測試',
        ),
        nav: const NavigationSnapshot(),
        activeRideDuration: const Duration(minutes: 10),
        bleDataStale: false,
      );
      expect(advisories.any((a) => a.code == 'HIGH_LEAN_ANGLE'), isFalse);
    });

    test('事件環形緩衝於事件觸發後補錄並凍結快照，且 AlertEventRecord 可正確統計筆數', () {
      final ring = EventRingBufferService();
      final t0 = DateTime(2026, 12, 1, 12, 0, 0);

      for (int i = 0; i < 60; i++) {
        ring.push(SensorSamplePoint(
          timestamp: t0.add(Duration(milliseconds: i * 100)),
          ax: 0.05,
          ay: 0.02,
          az: 1.0,
          roll: 3.0,
          pitch: -1.0,
          speedKmh: 35.0,
        ));
      }

      ring.triggerEventCapture(99);
      bool froze = false;
      for (int i = 0; i < EventRingBufferService.postEventSamples; i++) {
        froze = ring.push(SensorSamplePoint(
          timestamp: t0.add(Duration(milliseconds: (60 + i) * 100)),
          ax: i == 2 ? 2.4 : 0.1,
          ay: i == 2 ? 1.5 : 0.0,
          az: i == 2 ? 1.8 : 0.2,
          roll: 74.0,
          pitch: 12.0,
          speedKmh: 0.0,
          alarmState: HelmetAlarmState.countdown,
          impactDetected: i == 2,
        ));
      }

      expect(froze, isTrue);
      expect(ring.isFrozen, isTrue);
      final summary = ring.computeSummary();
      expect(summary.maxImpactG, greaterThan(3.0));
      expect(summary.maxAbsRollDeg, closeTo(74.0, 0.1));

      final snapJson = ring.exportSnapshotJson();
      final rec = AlertEventRecord(
        eventId: 99,
        timestamp: t0,
        eventType: 'EVENT_BUFFER_FROZEN',
        detail: '測試快照',
        telemetrySnapshotJson: snapJson,
      );
      expect(rec.snapshotSampleCount, greaterThan(10));
    });
  });

  group('V4.1 Google Routes API TWO_WHEELER 合規驗證與 HTTP 403 降級', () {
    test('Google Routes 回傳 HTTP 403 PERMISSION_DENIED 時記錄診斷且絕不冒充合法機車路線',
        () async {
      final mockClient = MockClient((request) async {
        if (request.url.host == 'routes.googleapis.com') {
          return http.Response(
            jsonEncode({
              'error': {
                'code': 403,
                'message': 'Permission denied on the service: routes.googleapis.com',
                'status': 'PERMISSION_DENIED',
              },
            }),
            403,
            headers: {'content-type': 'application/json'},
          );
        }
        // OSRM 備援回傳汽車路線
        return http.Response(
          jsonEncode({
            'routes': [
              {
                'distance': 2450.0,
                'duration': 310.0,
                'geometry': 'gmxwC}`~dVwd@|wCoo@jnC',
                'legs': [
                  {
                    'steps': [
                      {
                        'name': '信義路',
                        'distance': 2450.0,
                        'duration': 310.0,
                        'geometry': '',
                        'maneuver': {
                          'type': 'depart',
                          'modifier': 'straight',
                          'location': [121.564468, 25.033964],
                        },
                      },
                    ],
                  },
                ],
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final svc = GoogleMapsService(client: mockClient);
      final route = await svc.computeRoute(
        origin: const GeoPoint(25.033964, 121.564468),
        destination: const GeoPoint(25.047760, 121.517055),
        destinationName: '台北車站',
        apiKey: 'TEST_FAKE_KEY_FOR_MOCK_ONLY',
        travelMode: 'TWO_WHEELER',
        avoidHighways: true,
        allowDemoFallback: false,
      );

      expect(
        route.complianceMode,
        RouteComplianceMode.automobileFallbackUnverified,
      );
      expect(route.complianceMode.requiresComplianceBanner, isTrue);
      expect(route.complianceMode.isVerifiedTwoWheeler, isFalse);
      expect(svc.lastGoogleRouteDiagnostic, contains('403'));
      expect(route.complianceWarning, contains('汽車引擎'));
      expect(route.complianceWarning, contains('403'));
    });

    test('Google Routes API 啟用後回傳 HTTP 200 TWO_WHEELER 應顯示機車路線來源與測試提醒',
        () async {
      Map<String, dynamic>? capturedRequest;
      final mockClient = MockClient((request) async {
        expect(request.url.host, 'routes.googleapis.com');
        capturedRequest = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'routes': [
              {
                'distanceMeters': 3120,
                'duration': '420s',
                'polyline': {'encodedPolyline': 'gmxwC}`~dVwd@|wCoo@jnC'},
                'legs': [
                  {
                    'steps': [
                      {
                        'distanceMeters': 1800,
                        'staticDuration': '240s',
                        'startLocation': {
                          'latLng': {'latitude': 25.033964, 'longitude': 121.564468},
                        },
                        'endLocation': {
                          'latLng': {'latitude': 25.040000, 'longitude': 121.540000},
                        },
                        'navigationInstruction': {
                          'maneuver': 'TURN_LEFT',
                          'instructions': '向左轉進入仁愛路',
                        },
                        'polyline': {'encodedPolyline': ''},
                      },
                    ],
                  },
                ],
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final svc = GoogleMapsService(client: mockClient);
      final route = await svc.computeRoute(
        origin: const GeoPoint(25.033964, 121.564468),
        destination: const GeoPoint(25.047760, 121.517055),
        destinationName: '台北車站',
        apiKey: 'TEST_FAKE_KEY_FOR_MOCK_ONLY',
        travelMode: 'TWO_WHEELER',
        avoidHighways: true,
        allowDemoFallback: false,
      );

      expect(capturedRequest?['travelMode'], 'TWO_WHEELER');
      expect(
        (capturedRequest?['routeModifiers'] as Map?)?['avoidHighways'],
        isTrue,
      );
      expect(route.complianceMode, RouteComplianceMode.googleTwoWheeler);
      expect(route.complianceMode.requiresComplianceBanner, isTrue);
      expect(route.complianceWarning, contains('仍為測試功能'));
      expect(route.complianceMode.isVerifiedTwoWheeler, isTrue);
      expect(route.steps.first.maneuver, NavManeuver.left);
      expect(svc.lastGoogleRouteDiagnostic, contains('TWO_WHEELER 正常'));
    });
  });

  group('V4.1.1 待機零定位與零動態島佔用保護測試', () {
    test('未導航且不在前景導航頁、或切至背景時，shouldEnableMapUserLocation 必為 false', () {
      const liveSettings = DeviceSettingsState(
        demoMode: false,
        usePhoneGpsFallback: true,
      );

      // 1. 剛開 App 在首頁且未導航 -> 不開定位
      const homeIdle = HelmetAppState(
        settings: liveSettings,
        appInForeground: true,
        navigationTabActive: false,
      );
      expect(homeIdle.shouldEnableMapUserLocation, isFalse);

      // 2. 切進導航頁（前景瀏覽）-> 僅前景開啟
      final onNavTab = homeIdle.copyWith(navigationTabActive: true);
      expect(onNavTab.shouldEnableMapUserLocation, isTrue);

      // 3. 把 App 切回背景且未導航 -> 立即關閉定位
      final bgIdle = onNavTab.copyWith(appInForeground: false);
      expect(bgIdle.shouldEnableMapUserLocation, isFalse);

      // 4. 實際導航中（即使背景）-> 允許導航定位
      final bgNavigating = bgIdle.copyWith(
        navigation: const NavigationSnapshot(
          navState: HelmetNavState.navigating,
        ),
      );
      expect(bgNavigating.shouldEnableMapUserLocation, isTrue);

      // 5. Demo 模式 -> 不佔用真實手機定位
      final demoOnNavTab = onNavTab.copyWith(
        settings: const DeviceSettingsState(
          demoMode: true,
          usePhoneGpsFallback: true,
        ),
      );
      expect(demoOnNavTab.shouldEnableMapUserLocation, isFalse);
    });
  });
}
