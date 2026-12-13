import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/features/sync/device_sync_page.dart';
import 'package:smart_helmet_hud/main.dart';
import 'package:smart_helmet_hud/models/helmet_telemetry.dart';
import 'package:smart_helmet_hud/models/ride_models.dart';
import 'package:smart_helmet_hud/models/ride_statistics.dart';
import 'package:smart_helmet_hud/providers/cross_device_sync_provider.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/providers/map_provider.dart';
import 'package:smart_helmet_hud/services/database/local_database_service.dart';
import 'package:smart_helmet_hud/services/sync/cross_device_sync_service.dart';
import 'package:smart_helmet_hud/services/sync/sync_crypto.dart';
import 'package:smart_helmet_hud/services/sync/sync_protocol.dart';

import '../../relay_server/bin/relay_server.dart' show serveRelay;

class _EmptyStatsDb extends LocalDatabaseService {
  @override
  Future<RideStatistics> getRideStatistics({
    required DateTime start,
    required DateTime end,
    required bool isDemo,
  }) async {
    return RideStatistics.fromRows(const []);
  }
}

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _RealHttpOverrides();
    addTearDown(() => HttpOverrides.global = previous);
  });

  test('同步信封只接受現行版本與完整的必要欄位', () {
    final envelope = SyncEnvelope(
      type: 'state_snapshot',
      msgId: 'test-1',
      originDeviceId: 'desktop',
      sentAtMs: DateTime(2026).millisecondsSinceEpoch,
      payload: {'deviceId': 'desktop'},
    ).toJson();
    expect(
      SyncEnvelope.tryParse(jsonEncode(envelope))?.originDeviceId,
      'desktop',
    );
    expect(SyncEnvelope.tryParse(jsonEncode({...envelope, 'v': 1})), isNull);
    expect(SyncEnvelope.tryParse(jsonEncode({...envelope, 'v': 3})), isNull);
    expect(
      SyncEnvelope.tryParse(jsonEncode({...envelope, 'origin': ''})),
      isNull,
    );
    expect(
      SyncEnvelope.tryParse(jsonEncode({...envelope, 'payload': []})),
      isNull,
    );
  });

  test('遠端設定拒絕過度超前時間戳，並可從已儲存的時鐘異常恢復', () {
    final now = DateTime.utc(2026, 12, 9);
    final timestamp = now.millisecondsSinceEpoch;
    final farFuture = now.add(const Duration(days: 30)).millisecondsSinceEpoch;
    bool accepts(int local, int remote) =>
        CrossDeviceSyncController.acceptsSettingsTimestamp(
          localMs: local,
          remoteMs: remote,
          now: now,
        );
    expect(accepts(timestamp, timestamp + 1), isTrue);
    expect(accepts(timestamp, timestamp - 1), isFalse);
    expect(accepts(timestamp, farFuture), isFalse);
    expect(accepts(farFuture, timestamp), isTrue);
  });

  test('同步批次保留完整軌跡與分段並以 UTF-8 容量分批', () async {
    final track = List.generate(
      11500,
      (index) => GeoPoint(25 + index / 1000000, 121 + index / 1000000),
    );
    final records = [
      for (var index = 0; index < 3; index++)
        RideRecord(
          startedAt: DateTime.utc(2026, 12, 9, index),
          durationSeconds: 7200,
          distanceMeters: 25000,
          avgSpeedKmh: 25,
          maxSpeedKmh: 50,
          alertCount: 0,
          isDemo: false,
          routePoints: track,
          routeSegmentStarts: {3901},
          notes: '跨裝置騎乘',
        ),
    ];
    final result = await DataSyncBundle.encodeForTransport(
      DataSyncBundle(rides: records),
    );
    expect(result.complete, isTrue);
    expect(result.batches.length, greaterThan(1));
    final restored = result.batches
        .expand((batch) => DataSyncBundle.fromJson(batch).rides)
        .toList();
    expect(restored.length, records.length);
    for (final ride in restored) {
      expect(ride.routePoints.length, track.length);
      expect(ride.routePoints.last.lat, track.last.lat);
      expect(ride.routeSegmentStarts, {3901});
    }
  });

  test('切換到新同步群組後只留下當前工作階段的通道', () async {
    final service = CrossDeviceSyncService();
    final peer = CrossDeviceSyncService();
    addTearDown(peer.dispose);
    addTearDown(service.dispose);
    Future<void> start(String code) => service.start(
      deviceId: 'tablet',
      deviceName: '平板',
      groupCode: code,
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );
    await Future.wait([
      start('FIRST1'),
      service.setPowerProfile(SyncPowerProfile.backgroundPaused),
      service.onAppResumed(),
      service.stop(),
      start('SECOND'),
    ]);
    await peer.start(
      deviceId: 'laptop',
      deviceName: '筆電',
      groupCode: 'SECOND',
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );
    expect(
      await peer.connectManualPeer('127.0.0.1:${service.boundWsPort}'),
      isTrue,
    );
    expect(peer.peers.single.deviceId, 'tablet');
    expect(service.isRunning, isTrue);
    expect(service.powerProfile, SyncPowerProfile.foregroundActive);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('三平台全功能對齊：Android / iOS / macOS 皆支援多地圖引擎自由切換含免金鑰 OSM', () {
    final prevAndroid = MapViewState.isAndroidRuntime;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      MapViewState.isAndroidRuntime = prevAndroid;
    });

    // Android 支援 Google Maps + OpenStreetMap
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    MapViewState.isAndroidRuntime = () => true;
    const androidGoogle = MapViewState(engine: NativeMapEngine.googleMaps);
    expect(androidGoogle.availableEngines, [
      NativeMapEngine.googleMaps,
      NativeMapEngine.openStreetMap,
    ]);
    const androidOsm = MapViewState(engine: NativeMapEngine.openStreetMap);
    expect(androidOsm.usesOpenStreetMap, isTrue);

    // iOS 支援 Google Maps + Apple 地圖 + OpenStreetMap
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    MapViewState.isAndroidRuntime = () => false;
    const iosState = MapViewState(engine: NativeMapEngine.googleMaps);
    expect(iosState.availableEngines, [
      NativeMapEngine.googleMaps,
      NativeMapEngine.appleMapKit,
      NativeMapEngine.openStreetMap,
    ]);
    expect(
      const MapViewState(engine: NativeMapEngine.openStreetMap)
          .usesOpenStreetMap,
      isTrue,
    );

    // macOS 與 iOS 享有完全一致的三引擎切換
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    const macState = MapViewState(engine: NativeMapEngine.googleMaps);
    expect(macState.availableEngines, iosState.availableEngines);
  });

  test('跨裝置區網直連（macOS ↔ iOS）：群組驗證、陌生隔離、遙測警報鏡像、導航接力、遠端解除與資料同步', () async {
    final macSync = CrossDeviceSyncService();
    final iosSync = CrossDeviceSyncService();
    final strangerSync = CrossDeviceSyncService();
    addTearDown(() async {
      await macSync.dispose();
      await iosSync.dispose();
      await strangerSync.dispose();
    });

    await macSync.start(
      deviceId: 'macos_dev_1',
      deviceName: 'MacBook Pro',
      platformOverride: 'macos',
      groupCode: 'HUD952',
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );
    await iosSync.start(
      deviceId: 'ios_dev_2',
      deviceName: 'Harold 的 iPhone',
      platformOverride: 'ios',
      groupCode: 'hud-952', // 正規化後應與 HUD952 相同
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );
    await strangerSync.start(
      deviceId: 'android_other_3',
      deviceName: '陌生手機',
      platformOverride: 'android',
      groupCode: 'BAD999',
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );

    expect(macSync.boundWsPort, isNotNull);
    final macPeersReady = Completer<SyncPeerSnapshot>();
    final iosHandoffReceived = Completer<NavHandoffPayload>();
    final iosCommandReceived = Completer<SyncRemoteCommand>();
    final macBundleReceived = Completer<DataSyncBundle>();

    final subMac = macSync.events.listen((e) {
      if (e is SyncPeerListChangedEvent) {
        for (final p in e.peers) {
          if (p.deviceId == 'ios_dev_2' &&
              p.isUrgentAlarm &&
              !macPeersReady.isCompleted) {
            macPeersReady.complete(p);
          }
        }
      } else if (e is SyncDataBundleEvent && !macBundleReceived.isCompleted) {
        macBundleReceived.complete(e.bundle);
      }
    });
    final subIos = iosSync.events.listen((e) {
      if (e is SyncNavHandoffEvent && !iosHandoffReceived.isCompleted) {
        iosHandoffReceived.complete(e.handoff);
      } else if (e is SyncRemoteCommandEvent &&
          !iosCommandReceived.isCompleted) {
        iosCommandReceived.complete(e.command);
      }
    });
    addTearDown(() async {
      await subMac.cancel();
      await subIos.cancel();
    });

    // 1. 陌生群組配對碼嘗試連 Mac，應被驗證拒絕不進入夥伴列表
    expect(
      await strangerSync.connectManualPeer('127.0.0.1:${macSync.boundWsPort}'),
      isFalse,
    );
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(macSync.peers.any((p) => p.deviceId == 'android_other_3'), isFalse);

    // 2. 同群組 iPhone 直連 Mac，並廣播即時安全帽連線＋緊急警報倒數
    final connected = await iosSync.connectManualPeer(
      '127.0.0.1:${macSync.boundWsPort}',
    );
    expect(connected, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 150));

    iosSync.broadcastStateSnapshot(
      SyncPeerSnapshot(
        deviceId: 'ios_dev_2',
        deviceName: 'Harold 的 iPhone',
        platform: 'ios',
        transport: SyncTransportKind.lanDirect,
        lastSeenAt: DateTime.now(),
        bleConnected: true,
        connectedHelmetCount: 2,
        primaryHelmetName: 'Helmet-S3',
        speedKmh: 48.5,
        alarmState: HelmetAlarmState.countdown,
        alarmSecondsLeft: 12,
      ),
    );

    final mirrored = await macPeersReady.future.timeout(
      const Duration(seconds: 3),
    );
    expect(mirrored.deviceName, 'Harold 的 iPhone');
    expect(mirrored.transport, SyncTransportKind.lanDirect);
    expect(mirrored.connectedHelmetCount, 2);
    expect(mirrored.speedKmh, closeTo(48.5, 0.01));
    expect(mirrored.alarmSecondsLeft, 12);
    expect(mirrored.isUrgentAlarm, isTrue);

    // 3. Mac 推送「台北 101」導航接力給 iPhone
    macSync.sendNavHandoff(
      const NavHandoffPayload(
        destinationName: '台北 101',
        address: '台北市信義區市府路 45 號',
        latitude: 25.033964,
        longitude: 121.564468,
        isDemo: false,
        fromDeviceId: 'macos_dev_1',
        fromDeviceName: 'MacBook Pro',
      ),
      targetDeviceId: 'ios_dev_2',
    );
    final handoff = await iosHandoffReceived.future.timeout(
      const Duration(seconds: 3),
    );
    expect(handoff.destinationName, '台北 101');
    expect(handoff.latitude, closeTo(25.033964, 1e-6));

    // 4. Mac 發送遠端解除警報給 iPhone
    macSync.sendRemoteCommand(
      const SyncRemoteCommand(
        command: SyncRemoteCommand.dismissAlarm,
        fromDeviceId: 'macos_dev_1',
        fromDeviceName: 'MacBook Pro',
        targetDeviceId: 'ios_dev_2',
      ),
    );
    final cmd = await iosCommandReceived.future.timeout(
      const Duration(seconds: 3),
    );
    expect(cmd.command, SyncRemoteCommand.dismissAlarm);

    // 5. iPhone 推送騎乘紀錄、停車位與緊急聯絡人設定同步包至 Mac
    final ride = RideRecord(
      startedAt: DateTime(2026, 12, 9, 8, 0),
      endedAt: DateTime(2026, 12, 9, 8, 25),
      durationSeconds: 1500,
      distanceMeters: 12400,
      avgSpeedKmh: 29.8,
      maxSpeedKmh: 58.2,
      alertCount: 0,
      isDemo: false,
      routePoints: const [GeoPoint(25.03, 121.56), GeoPoint(25.04, 121.57)],
    );
    final spot = ParkingSpot(
      savedAt: DateTime(2026, 12, 9, 8, 26),
      latitude: 25.04012,
      longitude: 121.57034,
      sourceLabel: '手機 GPS',
      note: '公司地下室 B1',
    );
    await iosSync.sendDataSyncBundle(
      DataSyncBundle(
        rides: [ride],
        parkingSpots: [spot],
        settings: const SyncableSettingsPayload(
          updatedAtMs: 1796800000000,
          themeModeName: 'dark',
          routeTravelMode: 'TWO_WHEELER',
          avoidHighwaysForTwoWheeler: true,
          gpsSourcePreferenceName: 'auto',
          roadSafetyAdvisorEnabled: true,
          autoSaveParkingSpot: true,
          emergencyContact: EmergencyContact(
            name: '王小明',
            phone: '0912-345-678',
            relation: '家人',
          ),
        ),
      ),
      targetDeviceId: 'macos_dev_1',
    );
    final bundle = await macBundleReceived.future.timeout(
      const Duration(seconds: 3),
    );
    expect(bundle.rides.length, 1);
    expect(
      SyncProtocol.rideFingerprint(bundle.rides.first),
      SyncProtocol.rideFingerprint(ride),
    );
    expect(bundle.parkingSpots.length, 1);
    expect(bundle.parkingSpots.first.note, '公司地下室 B1');
    expect(bundle.settings?.emergencyContact.name, '王小明');
  });

  test('跨網路遠端中繼伺服器端對端同步（Android ↔ macOS）', () async {
    final relayServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final serving = serveRelay(relayServer);
    addTearDown(() async {
      await relayServer.close(force: true);
      await serving;
    });

    final relayUrl = 'ws://127.0.0.1:${relayServer.port}/ws';
    final androidSync = CrossDeviceSyncService();
    final macSync = CrossDeviceSyncService();
    addTearDown(() async {
      await androidSync.dispose();
      await macSync.dispose();
    });

    final androidGotHandoff = Completer<NavHandoffPayload>();
    final macSawAndroid = Completer<SyncPeerSnapshot>();
    final subA = androidSync.events.listen((e) {
      if (e is SyncNavHandoffEvent && !androidGotHandoff.isCompleted) {
        androidGotHandoff.complete(e.handoff);
      }
    });
    final subM = macSync.events.listen((e) {
      if (e is SyncPeerListChangedEvent) {
        for (final p in e.peers) {
          if (p.deviceId == 'android_relay_1' && !macSawAndroid.isCompleted) {
            macSawAndroid.complete(p);
          }
        }
      }
    });
    addTearDown(() async {
      await subA.cancel();
      await subM.cancel();
    });

    await macSync.start(
      deviceId: 'mac_relay_2',
      deviceName: '家中 Mac',
      platformOverride: 'macos',
      groupCode: 'NET888',
      relayUrl: relayUrl,
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );
    await androidSync.start(
      deviceId: 'android_relay_1',
      deviceName: '外勤 Android',
      platformOverride: 'android',
      groupCode: 'NET888',
      relayUrl: relayUrl,
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );

    final seen = await macSawAndroid.future.timeout(const Duration(seconds: 4));
    expect(seen.transport, SyncTransportKind.relay);
    expect(seen.platform, 'android');

    macSync.sendNavHandoff(
      const NavHandoffPayload(
        destinationName: '台中火車站',
        address: '台灣大道一段 1 號',
        latitude: 24.137396,
        longitude: 120.686925,
        isDemo: false,
        fromDeviceId: 'mac_relay_2',
        fromDeviceName: '家中 Mac',
      ),
    );
    final handoff = await androidGotHandoff.future.timeout(
      const Duration(seconds: 4),
    );
    expect(handoff.destinationName, '台中火車站');
  });

  testWidgets('跨裝置連動中心在寬螢幕與 360px 窄螢幕大字體下皆零溢位且可切換開關', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: const DeviceSyncPage(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('跨裝置連動'), findsOneWidget);
    expect(find.text('群組配對碼'), findsOneWidget);
    expect(find.text('手動直連與遠端中繼（跨網路）'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('跨裝置省電與重連策略：差異去重略過重複快照、背景暫停零耗電、回前景秒喚醒並重連', () async {
    // 1. 動態退避探索間隔驗證
    expect(
      CrossDeviceSyncService.computeDiscoveryInterval(
        profile: SyncPowerProfile.foregroundActive,
        hasPeers: false,
        elapsedSinceStart: const Duration(seconds: 5),
      ),
      const Duration(seconds: 4),
    );
    expect(
      CrossDeviceSyncService.computeDiscoveryInterval(
        profile: SyncPowerProfile.foregroundActive,
        hasPeers: false,
        elapsedSinceStart: const Duration(seconds: 45),
      ),
      const Duration(seconds: 12),
    );
    expect(
      CrossDeviceSyncService.computeDiscoveryInterval(
        profile: SyncPowerProfile.foregroundActive,
        hasPeers: true,
        elapsedSinceStart: const Duration(seconds: 5),
      ),
      const Duration(seconds: 20),
    );
    expect(
      CrossDeviceSyncService.computeDiscoveryInterval(
        profile: SyncPowerProfile.backgroundLowPower,
        hasPeers: false,
        elapsedSinceStart: const Duration(seconds: 5),
      ),
      Duration.zero,
    );

    // 2. 行動端前後景省電策略決策驗證
    expect(
      CrossDeviceSyncController.resolvePowerProfile(
        isMobilePlatform: true,
        foreground: false,
        hasLiveTask: false,
      ),
      SyncPowerProfile.backgroundPaused,
    );
    expect(
      CrossDeviceSyncController.resolvePowerProfile(
        isMobilePlatform: true,
        foreground: false,
        hasLiveTask: true,
      ),
      SyncPowerProfile.backgroundLowPower,
    );
    expect(
      CrossDeviceSyncController.resolvePowerProfile(
        isMobilePlatform: false,
        foreground: false,
        hasLiveTask: false,
      ),
      SyncPowerProfile.foregroundActive,
    );

    // 3. 差異簽章推播去重＋背景暫停與前景自動重連實測
    final hostSync = CrossDeviceSyncService();
    final mobileSync = CrossDeviceSyncService();
    addTearDown(() async {
      await hostSync.dispose();
      await mobileSync.dispose();
    });

    await hostSync.start(
      deviceId: 'mac_host_1',
      deviceName: 'Mac',
      platformOverride: 'macos',
      groupCode: 'PWR777',
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );
    await mobileSync.start(
      deviceId: 'ios_client_2',
      deviceName: 'iPhone',
      platformOverride: 'ios',
      groupCode: 'PWR777',
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );
    expect(
      await mobileSync.connectManualPeer('127.0.0.1:${hostSync.boundWsPort}'),
      isTrue,
    );
    await Future<void>.delayed(const Duration(milliseconds: 120));

    final snap = SyncPeerSnapshot(
      deviceId: 'ios_client_2',
      deviceName: 'iPhone',
      platform: 'ios',
      transport: SyncTransportKind.lanDirect,
      lastSeenAt: DateTime.now(),
      bleConnected: true,
      speedKmh: 36.2,
    );
    // 第一次強制推送成功；短時間內相同狀態簽章應被略過節省耗電
    expect(mobileSync.broadcastStateSnapshot(snap, force: true), isTrue);
    expect(mobileSync.broadcastStateSnapshot(snap), isFalse);

    // 進入背景省電暫停：停止傳輸但保留記憶夥伴位址
    await mobileSync.setPowerProfile(SyncPowerProfile.backgroundPaused);
    expect(mobileSync.isRunning, isFalse);
    expect(mobileSync.isPausedForBackground, isTrue);

    // 切回前景：自動重啟並重新連回 Mac 主機
    final reconnected = Completer<void>();
    final sub = hostSync.events.listen((e) {
      if (e is SyncPeerListChangedEvent &&
          e.peers.any((p) => p.deviceId == 'ios_client_2') &&
          !reconnected.isCompleted) {
        reconnected.complete();
      }
    });
    addTearDown(sub.cancel);

    await mobileSync.onAppResumed();
    expect(mobileSync.isRunning, isTrue);
    expect(mobileSync.isPausedForBackground, isFalse);
    await reconnected.future.timeout(const Duration(seconds: 3));
  });

  testWidgets('iPad / 平板寬螢幕（1024px）自動升級左側 NavigationRail 側邊欄且零溢位', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('v2 密碼學核心：PBKDF2 房號、挑戰-回應 MAC、方向分離加解密、防竄改與滑動防重放', () {
    final keyA = SyncGroupKey.derive('HUD-952');
    final keyB = SyncGroupKey.derive('hud952');
    final keyOther = SyncGroupKey.derive('BAD999');

    expect(keyA.roomDigest, keyB.roomDigest);
    expect(keyA.roomDigest, matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(keyA.roomDigest, isNot(keyOther.roomDigest));

    final nonceA = SyncGroupKey.generateNonceHex();
    final nonceB = SyncGroupKey.generateNonceHex();
    expect(SyncGroupKey.isValidNonceHex(nonceA), isTrue);
    expect(SyncGroupKey.isValidNonceHex('not-a-nonce'), isFalse);

    final macA = keyA.computeAuthMac(
      originId: 'dev_a',
      peerId: 'dev_b',
      originNonce: nonceA,
      peerNonce: nonceB,
    );
    expect(
      keyB.verifyAuthMac(
        originId: 'dev_a',
        peerId: 'dev_b',
        originNonce: nonceA,
        peerNonce: nonceB,
        receivedMac: macA,
      ),
      isTrue,
    );
    // 錯誤配對碼或對調 Nonce 均應失敗
    expect(
      keyOther.verifyAuthMac(
        originId: 'dev_a',
        peerId: 'dev_b',
        originNonce: nonceA,
        peerNonce: nonceB,
        receivedMac: macA,
      ),
      isFalse,
    );
    expect(
      keyB.verifyAuthMac(
        originId: 'dev_a',
        peerId: 'dev_b',
        originNonce: nonceB,
        peerNonce: nonceA,
        receivedMac: macA,
      ),
      isFalse,
    );

    final cipherA = keyA.deriveSessionCipher(
      localId: 'dev_a',
      peerId: 'dev_b',
      localNonce: nonceA,
      peerNonce: nonceB,
    );
    final cipherB = keyB.deriveSessionCipher(
      localId: 'dev_b',
      peerId: 'dev_a',
      localNonce: nonceB,
      peerNonce: nonceA,
    );

    final enc1 = cipherA.encryptPayload(
      originId: 'dev_a',
      targetId: 'dev_b',
      plaintextJson: {'type': 'remote_command', 'secret': '台北101'},
    );
    // 反射攻擊防禦：A 自己解不了自己送出去的方向金鑰密文
    expect(
      cipherA.decryptPayload(
        originId: 'dev_a',
        targetId: 'dev_b',
        encPayload: enc1,
      ),
      isNull,
    );
    // 竄改目標 ID 或密文立即失敗（且不污染防重放視窗）
    expect(
      cipherB.decryptPayload(
        originId: 'dev_a',
        targetId: 'dev_c',
        encPayload: enc1,
      ),
      isNull,
    );
    expect(
      cipherB.decryptPayload(
        originId: 'dev_a',
        targetId: 'dev_b',
        encPayload: {...enc1, 'ct': '${enc1['ct']}A'},
      ),
      isNull,
    );
    // 合法封包成功解密
    final plain1 = cipherB.decryptPayload(
      originId: 'dev_a',
      targetId: 'dev_b',
      encPayload: enc1,
    );
    expect(plain1?['secret'], '台北101');
    // 重放同一筆封包立即拒收
    expect(
      cipherB.decryptPayload(
        originId: 'dev_a',
        targetId: 'dev_b',
        encPayload: enc1,
      ),
      isNull,
    );

    // 連續推進超過 64 格滑動視窗，過舊封包應被拒收
    final stale = cipherA.encryptPayload(
      originId: 'dev_a',
      targetId: 'dev_b',
      plaintextJson: {'seqCheck': 'stale'},
    );
    for (var i = 0; i < 70; i++) {
      final fresh = cipherA.encryptPayload(
        originId: 'dev_a',
        targetId: 'dev_b',
        plaintextJson: {'i': i},
      );
      expect(
        cipherB.decryptPayload(
          originId: 'dev_a',
          targetId: 'dev_b',
          encPayload: fresh,
        )?['i'],
        i,
      );
    }
    expect(
      cipherB.decryptPayload(
        originId: 'dev_a',
        targetId: 'dev_b',
        encPayload: stale,
      ),
      isNull,
    );
  });

  test('v2 區網通道嚴格拒收明文業務封包、竄改密文與重放封包', () async {
    final victim = CrossDeviceSyncService();
    addTearDown(victim.dispose);

    final receivedCommands = <String>[];
    final sub = victim.events.listen((e) {
      if (e is SyncRemoteCommandEvent) {
        receivedCommands.add(e.command.command);
      }
    });
    addTearDown(sub.cancel);

    await victim.start(
      deviceId: 'victim_mac',
      deviceName: 'Victim Mac',
      platformOverride: 'macos',
      groupCode: 'SEC452',
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );

    final groupKey = SyncGroupKey.derive('SEC452');
    final ws = await WebSocket.connect('ws://127.0.0.1:${victim.boundWsPort}/ws');
    addTearDown(ws.close);

    final serverHelloNonce = Completer<String>();
    final serverAuthAck = Completer<void>();
    ws.listen((raw) {
      if (raw is! String) return;
      final env = SyncEnvelope.tryParse(raw);
      if (env == null) return;
      if (env.type == 'hello' && !serverHelloNonce.isCompleted) {
        serverHelloNonce.complete(env.payload['nonce'] as String);
      } else if (env.type == 'auth_ack' && !serverAuthAck.isCompleted) {
        serverAuthAck.complete();
      }
    });

    final peerNonce = SyncGroupKey.generateNonceHex();
    final victimNonce = await serverHelloNonce.future.timeout(
      const Duration(seconds: 3),
    );

    // 1. 握手前直接塞明文 remote_command：必須被拒收
    ws.add(
      jsonEncode(
        SyncEnvelope(
          type: 'remote_command',
          msgId: 'unauth-cmd-1',
          originDeviceId: 'peer_client',
          targetDeviceId: 'victim_mac',
          sentAtMs: DateTime.now().millisecondsSinceEpoch,
          payload: const SyncRemoteCommand(
            command: SyncRemoteCommand.dismissAlarm,
            fromDeviceId: 'peer_client',
            fromDeviceName: 'Peer',
            targetDeviceId: 'victim_mac',
          ).toJson(),
        ).toJson(),
      ),
    );

    // 2. 完成合法 v2 hello + auth_ack 認證
    ws.add(
      jsonEncode(
        SyncEnvelope(
          type: 'hello',
          msgId: 'hello-1',
          originDeviceId: 'peer_client',
          sentAtMs: DateTime.now().millisecondsSinceEpoch,
          payload: {
            'deviceId': 'peer_client',
            'deviceName': 'Peer',
            'platform': 'ios',
            'room': groupKey.roomDigest,
            'nonce': peerNonce,
          },
        ).toJson(),
      ),
    );
    await serverAuthAck.future.timeout(const Duration(seconds: 3));
    ws.add(
      jsonEncode(
        SyncEnvelope(
          type: 'auth_ack',
          msgId: 'ack-1',
          originDeviceId: 'peer_client',
          targetDeviceId: 'victim_mac',
          sentAtMs: DateTime.now().millisecondsSinceEpoch,
          payload: {
            'deviceId': 'peer_client',
            'deviceName': 'Peer',
            'platform': 'ios',
            'nonce': peerNonce,
            'peerNonce': victimNonce,
            'mac': groupKey.computeAuthMac(
              originId: 'peer_client',
              peerId: 'victim_mac',
              originNonce: peerNonce,
              peerNonce: victimNonce,
            ),
          },
        ).toJson(),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    // 3. 認證後仍故意送明文 remote_command（繞過 type='enc'）：必須被拒收
    ws.add(
      jsonEncode(
        SyncEnvelope(
          type: 'remote_command',
          msgId: 'plain-after-auth',
          originDeviceId: 'peer_client',
          targetDeviceId: 'victim_mac',
          sentAtMs: DateTime.now().millisecondsSinceEpoch,
          payload: const SyncRemoteCommand(
            command: SyncRemoteCommand.stopRide,
            fromDeviceId: 'peer_client',
            fromDeviceName: 'Peer',
            targetDeviceId: 'victim_mac',
          ).toJson(),
        ).toJson(),
      ),
    );

    // 4. 透過合法會話密鑰送出加密封包，但先送一筆被竄改的密文
    final cipher = groupKey.deriveSessionCipher(
      localId: 'peer_client',
      peerId: 'victim_mac',
      localNonce: peerNonce,
      peerNonce: victimNonce,
    );
    final inner = SyncEnvelope(
      type: 'remote_command',
      msgId: 'enc-cmd-1',
      originDeviceId: 'peer_client',
      targetDeviceId: 'victim_mac',
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
      payload: const SyncRemoteCommand(
        command: SyncRemoteCommand.ping,
        fromDeviceId: 'peer_client',
        fromDeviceName: 'Peer',
        targetDeviceId: 'victim_mac',
      ).toJson(),
    );
    final encPayload = cipher.encryptPayload(
      originId: 'peer_client',
      targetId: 'victim_mac',
      plaintextJson: inner.toJson(),
    );
    final tamperedOuter = jsonEncode(
      SyncEnvelope(
        type: 'enc',
        msgId: 'outer-tampered',
        originDeviceId: 'peer_client',
        targetDeviceId: 'victim_mac',
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
        payload: {...encPayload, 'tag': '0' * 64},
      ).toJson(),
    );
    final validOuter = jsonEncode(
      SyncEnvelope(
        type: 'enc',
        msgId: 'outer-valid',
        originDeviceId: 'peer_client',
        targetDeviceId: 'victim_mac',
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
        payload: encPayload,
      ).toJson(),
    );
    final replayOuter = jsonEncode(
      SyncEnvelope(
        type: 'enc',
        msgId: 'outer-replay-new-msgid',
        originDeviceId: 'peer_client',
        targetDeviceId: 'victim_mac',
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
        payload: encPayload,
      ).toJson(),
    );

    ws.add(tamperedOuter);
    ws.add(validOuter);
    ws.add(replayOuter);
    await Future<void>.delayed(const Duration(milliseconds: 150));

    // 唯有那一筆合法且未重放的加密指令應被執行
    expect(receivedCommands, [SyncRemoteCommand.ping]);
  });

  test('中繼站端對端保密性：業務流量全程僅見 type=enc 密文，中繼伺服器無法讀取目的地與指令', () async {
    final observedWireFrames = <String>[];
    final relayServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final clients = <String, WebSocket>{};
    unawaited(() async {
      await for (final req in relayServer) {
        if (req.uri.path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
          final ws = await WebSocketTransformer.upgrade(req);
          String? id;
          ws.listen((raw) {
            if (raw is! String) return;
            observedWireFrames.add(raw);
            final map = jsonDecode(raw) as Map<String, dynamic>;
            if (map['type'] == 'relay_join') {
              id = map['deviceId'] as String;
              clients[id!] = ws;
              return;
            }
            if (map['type'] == 'relay_ping') return;
            final target = map['target'];
            for (final entry in clients.entries) {
              if (entry.key == id) continue;
              if (target == null || target == entry.key) {
                entry.value.add(raw);
              }
            }
          });
        }
      }
    }());
    addTearDown(() async {
      for (final ws in clients.values) {
        await ws.close();
      }
      await relayServer.close(force: true);
    });

    final relayUrl = 'ws://127.0.0.1:${relayServer.port}/ws';
    final macSync = CrossDeviceSyncService();
    final iosSync = CrossDeviceSyncService();
    addTearDown(() async {
      await macSync.dispose();
      await iosSync.dispose();
    });

    final iosReady = Completer<void>();
    final iosGotHandoff = Completer<NavHandoffPayload>();
    final subMac = macSync.events.listen((e) {
      if (e is SyncPeerListChangedEvent &&
          e.peers.any((p) => p.deviceId == 'ios_e2e') &&
          !iosReady.isCompleted) {
        iosReady.complete();
      }
    });
    final subIos = iosSync.events.listen((e) {
      if (e is SyncNavHandoffEvent && !iosGotHandoff.isCompleted) {
        iosGotHandoff.complete(e.handoff);
      }
    });
    addTearDown(() async {
      await subMac.cancel();
      await subIos.cancel();
    });

    await macSync.start(
      deviceId: 'mac_e2e',
      deviceName: 'Mac',
      platformOverride: 'macos',
      groupCode: 'E2E777',
      relayUrl: relayUrl,
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );
    await iosSync.start(
      deviceId: 'ios_e2e',
      deviceName: 'iPhone',
      platformOverride: 'ios',
      groupCode: 'E2E777',
      relayUrl: relayUrl,
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );

    await iosReady.future.timeout(const Duration(seconds: 4));
    macSync.sendNavHandoff(
      const NavHandoffPayload(
        destinationName: '最高機密座標地標',
        address: '秘密巷 99 號',
        latitude: 25.033964,
        longitude: 121.564468,
        isDemo: false,
        fromDeviceId: 'mac_e2e',
        fromDeviceName: 'Mac',
      ),
    );
    final handoff = await iosGotHandoff.future.timeout(
      const Duration(seconds: 4),
    );
    expect(handoff.destinationName, '最高機密座標地標');

    // 中繼站看到的原始封包絕不包含任何明文目的地、經緯度或業務型別名稱
    final joinedWire = observedWireFrames.join('\n');
    expect(joinedWire, contains('"type":"enc"'));
    expect(joinedWire, isNot(contains('最高機密座標地標')));
    expect(joinedWire, isNot(contains('秘密巷')));
    expect(joinedWire, isNot(contains('nav_handoff')));
    expect(joinedWire, isNot(contains('25.033964')));
  });

  test('原生 Bonjour / NSD 發現回呼可自動觸發 v2 加密區網直連', () async {
    final macHost = CrossDeviceSyncService();
    final iosClient = CrossDeviceSyncService();
    addTearDown(() async {
      await macHost.dispose();
      await iosClient.dispose();
    });

    await macHost.start(
      deviceId: 'z_mac_host',
      deviceName: 'Mac',
      platformOverride: 'macos',
      groupCode: 'BNJ452',
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );
    await iosClient.start(
      deviceId: 'a_ios_client',
      deviceName: 'iPhone',
      platformOverride: 'ios',
      groupCode: 'BNJ452',
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );

    final connected = Completer<SyncPeerSnapshot>();
    final sub = macHost.events.listen((e) {
      if (e is SyncPeerListChangedEvent) {
        for (final p in e.peers) {
          if (p.deviceId == 'a_ios_client' && !connected.isCompleted) {
            connected.complete(p);
          }
        }
      }
    });
    addTearDown(sub.cancel);

    // 模擬 iOS Bonjour 解析出 macOS 服務位址並回報給服務層
    iosClient.notifyDiscoveredLanPeer(
      peerId: 'z_mac_host',
      host: '127.0.0.1',
      port: macHost.boundWsPort!,
    );
    final peer = await connected.future.timeout(const Duration(seconds: 4));
    expect(peer.transport, SyncTransportKind.lanDirect);
    expect(peer.deviceName, 'iPhone');
  });
}
