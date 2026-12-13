import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/models/ride_models.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/services/database/local_database_service.dart';
import 'package:smart_helmet_hud/services/location/location_session_manager.dart';

void main() {
  test('交易內跨完整歷史去重，匯入警報時不保留來源資料庫索引', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final directory = await Directory.systemTemp.createTemp('helmet-sync-db-');
    await databaseFactory.setDatabasesPath(directory.path);
    final db = LocalDatabaseService();
    addTearDown(() async {
      await db.close();
      await directory.delete(recursive: true);
    });

    final start = DateTime.utc(2026, 12, 9);
    RideRecord rideAt(int offset) => RideRecord(
      startedAt: start.add(Duration(minutes: offset)),
      durationSeconds: 42,
      distanceMeters: 100,
      avgSpeedKmh: 7,
      maxSpeedKmh: 10,
      alertCount: 0,
      isDemo: false,
      routePoints: const [],
    );
    final seeded = await db.mergeSyncedRecords(
      rides: List.generate(501, rideAt),
      parkingSpots: [],
      alerts: [],
    );
    expect(seeded.addedRides, 501);

    Future<({int addedRides, int addedParking, int addedAlerts})> merge() =>
        db.mergeSyncedRecords(
          rides: [rideAt(0), rideAt(501), rideAt(501)],
          parkingSpots: [],
          alerts: [
            AlertEventRecord(
              rideId: 1,
              timestamp: start,
              eventType: 'alarm',
              detail: '測試紀錄',
            ),
          ],
        );
    final results = await Future.wait([merge(), merge()]);
    expect(results.fold(0, (count, result) => count + result.addedRides), 1);
    expect(results.fold(0, (count, result) => count + result.addedAlerts), 1);
    expect(await db.getRides(limit: 600), hasLength(502));
    expect((await db.getAlertEvents()).single.rideId, isNull);
  });

  test('長途騎乘軌跡分段寫入 SQLite：恆定記憶體、跨片斷點無損、崩潰重啟完整合併', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final directory = await Directory.systemTemp.createTemp('helmet-chunks-');
    await databaseFactory.setDatabasesPath(directory.path);
    final db = LocalDatabaseService();
    addTearDown(() async {
      await db.close();
      await directory.delete(recursive: true);
    });

    final start = DateTime.utc(2026, 12, 9, 8, 0, 0);
    var session = ActiveRideSession(startedAt: start, isDemo: false);
    var elapsedSec = 0;

    for (var i = 0; i < 620; i++) {
      // 在第 250 點（跨第 1→2 片邊界）與第 510 點製造 20 秒斷訊，檢驗跨片斷點保留
      elapsedSec += (i == 250 || i == 510) ? 20 : 1;
      final pt = GeoPoint(25.0 + i * 0.0001, 121.5 + i * 0.00005);
      session = session.recordPosition(
        pt,
        start.add(Duration(seconds: elapsedSec)),
      );
      final split = session.extractFlushChunk();
      if (split != null) {
        await db.appendActiveRideTrackChunkAndSaveDraft(
          rideStartedAtMs: start.millisecondsSinceEpoch,
          chunkPoints: split.chunkPoints,
          chunkSegmentStarts: split.chunkSegmentStarts,
          preserveFirstSegmentStart: split.preserveFirstSegmentStart,
          draftPayload: split.trimmed.toDraftJson(),
        );
        session = split.trimmed;
      }
      // 記憶體緩衝恆定嚴格小於 250 點
      expect(session.routePoints.length, lessThan(ActiveRideSession.chunkFlushThreshold));
    }

    await db.saveActiveRideDraft(session.toDraftJson());
    expect(session.flushedPointCount, 500);
    expect(session.routePoints.length, 120);
    expect(session.totalPointCount, 620);

    // 模擬 App 閃退重啟：從草稿恢復後再續記 15 點（重啟點索引 620 應自動標為新斷點）
    final draft = await db.loadActiveRideDraft();
    expect(draft, isNotNull);
    var recovered = ActiveRideSession.fromDraftJson(draft!);
    expect(recovered.flushedPointCount, 500);
    expect(recovered.routePoints.length, 120);
    expect(
      await db.countActiveRideTrackChunkPoints(start.millisecondsSinceEpoch),
      500,
    );

    for (var i = 620; i < 635; i++) {
      elapsedSec += 1;
      final pt = GeoPoint(25.0 + i * 0.0001, 121.5 + i * 0.00005);
      recovered = recovered.recordPosition(
        pt,
        start.add(Duration(seconds: elapsedSec)),
      );
    }

    // 合併所有 SQLite 分片與尾端點，寫入正式 rides 紀錄
    final flushed = await db.loadActiveRideTrackChunks(
      start.millisecondsSinceEpoch,
    );
    final offset = flushed.points.length;
    final allPoints = [...flushed.points, ...recovered.routePoints];
    final allStarts = {
      ...flushed.segmentStarts,
      for (final s in recovered.routeSegmentStarts)
        if (offset + s > 0) offset + s,
    };

    expect(allPoints.length, 635);
    expect(allPoints.first.lat, closeTo(25.0, 1e-9));
    expect(allPoints.last.lat, closeTo(25.0 + 634 * 0.0001, 1e-9));
    expect(allStarts, containsAll([250, 510, 620]));

    await db.finishActiveRide(
      RideRecord(
        startedAt: start,
        endedAt: start.add(Duration(seconds: elapsedSec)),
        durationSeconds: elapsedSec,
        distanceMeters: recovered.distanceMeters,
        avgSpeedKmh: 36,
        maxSpeedKmh: 50,
        alertCount: 0,
        isDemo: false,
        routePoints: allPoints,
        routeSegmentStarts: allStarts,
      ),
    );
    // 結束騎乘後分片與草稿表均應原子清空，且 rides 完整保留 635 點與跨片斷點
    expect(
      await db.countActiveRideTrackChunkPoints(start.millisecondsSinceEpoch),
      0,
    );
    expect(await db.loadActiveRideDraft(), isNull);
    final saved = (await db.getRides()).single;
    expect(saved.routePoints.length, 635);
    expect(saved.routeSegmentStarts, containsAll([250, 510, 620]));
  });

  test('HelmetAppController 長途錄製 280 點自動分片落盤並於結束時無損還原', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final directory = await Directory.systemTemp.createTemp('helmet-ctrl-');
    await databaseFactory.setDatabasesPath(directory.path);
    final db = LocalDatabaseService();
    final positions = StreamController<Position>.broadcast();
    SharedPreferences.setMockInitialValues({
      'demo_mode': false,
      'auto_save_parking_spot': false,
    });
    final container = ProviderContainer(
      overrides: [
        localDbServiceProvider.overrideWithValue(db),
        helmetAppProvider.overrideWith(
          () => HelmetAppController(
            location: LocationSessionManager(
              open: (_, _) async => positions.stream,
            ),
          ),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await positions.close();
      await db.close();
      await directory.delete(recursive: true);
    });

    // 預設一筆 30 秒前開始的進行中草稿，讓 _bootstrap 恢復後接收 280 個合規時間戳與速度的定位點
    final started = DateTime.now().subtract(const Duration(seconds: 30));
    await db.saveActiveRideDraft(
      ActiveRideSession(startedAt: started, isDemo: false).toDraftJson(),
    );

    // 觸發 bootstrap 初始化並等待恢復草稿完成
    final ctrl = container.read(helmetAppProvider.notifier);
    for (var i = 0; i < 40 && !container.read(helmetAppProvider).initialized; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(container.read(helmetAppProvider).initialized, isTrue);
    expect(container.read(helmetAppProvider).activeRide, isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // 連續推送 280 筆相隔 100ms、步距約 3.56m（約 128 km/h）的有效手機定位點
    for (var i = 0; i < 280; i++) {
      positions.add(
        Position(
          longitude: 121.5,
          latitude: 25.0 + i * 0.000032,
          timestamp: started.add(Duration(milliseconds: (i + 1) * 100)),
          accuracy: 5,
          altitude: 0,
          altitudeAccuracy: 1,
          heading: 0,
          headingAccuracy: 1,
          speed: 12,
          speedAccuracy: 1,
        ),
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 150));

    final active = container.read(helmetAppProvider).activeRide!;
    expect(active.flushedPointCount, ActiveRideSession.chunkFlushThreshold);
    expect(active.routePoints.length, 30);
    expect(active.totalPointCount, 280);

    await ctrl.stopAndSaveRideRecording();
    final saved = (await db.getRides()).single;
    expect(saved.routePoints.length, 280);
    expect(
      await db.countActiveRideTrackChunkPoints(started.millisecondsSinceEpoch),
      0,
    );
  });
}
