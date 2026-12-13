import 'dart:convert';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../core/utils/geo_utils.dart';
import '../../models/ride_models.dart';
import '../../models/ride_statistics.dart';

/// 本機 SQLite 資料庫服務 (V4.5.2: DB Schema v3，支援長途騎乘軌跡分段寫入)
/// 儲存騎乘紀錄、騎乘進階分析、未完成騎乘自動恢復檢查點與分段軌跡、警報事件與環形緩衝快照、
/// 停車位置記憶與離線合法降級路線快取，完全離線運作不需雲端伺服器。
class LocalDatabaseService {
  static const _dbName = 'smart_helmet_hud.db';
  static const _dbVersion = 3;

  Database? _db;
  Future<Database>? _opening;

  Future<Database> _getDb() =>
      _opening ??= _openDb().whenComplete(() => _opening = null);

  Future<Database> _openDb() async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    final fullPath = p.join(dbPath, _dbName);
    _db = await openDatabase(
      fullPath,
      version: _dbVersion,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE rides (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            started_at INTEGER NOT NULL,
            ended_at INTEGER,
            duration_seconds INTEGER NOT NULL,
            distance_meters REAL NOT NULL,
            avg_speed_kmh REAL NOT NULL,
            max_speed_kmh REAL NOT NULL,
            alert_count INTEGER NOT NULL DEFAULT 0,
            is_demo INTEGER NOT NULL DEFAULT 0,
            route_json TEXT NOT NULL,
            notes TEXT,
            harsh_accel_count INTEGER NOT NULL DEFAULT 0,
            harsh_brake_count INTEGER NOT NULL DEFAULT 0,
            max_left_lean_deg REAL NOT NULL DEFAULT 0,
            max_right_lean_deg REAL NOT NULL DEFAULT 0,
            parking_lat REAL,
            parking_lng REAL
          )
        ''');

        await db.execute('''
          CREATE TABLE alert_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ride_id INTEGER,
            event_id INTEGER NOT NULL DEFAULT 0,
            reason_mask INTEGER NOT NULL DEFAULT 0,
            timestamp INTEGER NOT NULL,
            event_type TEXT NOT NULL,
            detail TEXT NOT NULL,
            latitude REAL,
            longitude REAL,
            roll_deg REAL,
            pitch_deg REAL,
            is_demo INTEGER NOT NULL DEFAULT 0,
            telemetry_snapshot_json TEXT
          )
        ''');

        await _createV2Tables(db);
        await _createV3Tables(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          Future<void> safeAlter(String sql) async {
            try {
              await db.execute(sql);
            } catch (_) {}
          }

          await safeAlter(
            'ALTER TABLE rides ADD COLUMN harsh_accel_count INTEGER NOT NULL DEFAULT 0',
          );
          await safeAlter(
            'ALTER TABLE rides ADD COLUMN harsh_brake_count INTEGER NOT NULL DEFAULT 0',
          );
          await safeAlter(
            'ALTER TABLE rides ADD COLUMN max_left_lean_deg REAL NOT NULL DEFAULT 0',
          );
          await safeAlter(
            'ALTER TABLE rides ADD COLUMN max_right_lean_deg REAL NOT NULL DEFAULT 0',
          );
          await safeAlter('ALTER TABLE rides ADD COLUMN parking_lat REAL');
          await safeAlter('ALTER TABLE rides ADD COLUMN parking_lng REAL');

          await safeAlter(
            'ALTER TABLE alert_events ADD COLUMN event_id INTEGER NOT NULL DEFAULT 0',
          );
          await safeAlter(
            'ALTER TABLE alert_events ADD COLUMN reason_mask INTEGER NOT NULL DEFAULT 0',
          );
          await safeAlter(
            'ALTER TABLE alert_events ADD COLUMN telemetry_snapshot_json TEXT',
          );

          await _createV2Tables(db);
        }
        if (oldVersion < 3) {
          await _createV3Tables(db);
        }
      },
      onOpen: (db) async {
        // 建立非破壞性查詢索引以加速騎乘統計、警報歷史與停車記憶讀取
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_rides_demo_started ON rides (is_demo, started_at DESC)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_alert_events_ts ON alert_events (timestamp DESC)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_parking_spots_saved ON parking_spots (saved_at DESC)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_active_track_chunks_ride ON active_ride_track_chunks (ride_started_at, seq)',
        );
      },
    );
    return _db!;
  }

  Future<void> _createV2Tables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS active_ride_draft (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        updated_at INTEGER NOT NULL,
        payload_json TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS parking_spots (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        saved_at INTEGER NOT NULL,
        latitude REAL NOT NULL,
        longitude REAL NOT NULL,
        source_label TEXT NOT NULL,
        note TEXT,
        is_auto INTEGER NOT NULL DEFAULT 1,
        is_demo INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS cached_routes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        cached_at INTEGER NOT NULL,
        destination_name TEXT NOT NULL,
        route_json TEXT NOT NULL
      )
    ''');
  }

  Future<void> _createV3Tables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS active_ride_track_chunks (
        seq INTEGER PRIMARY KEY AUTOINCREMENT,
        ride_started_at INTEGER NOT NULL,
        chunk_json TEXT NOT NULL,
        point_count INTEGER NOT NULL
      )
    ''');
  }

  // ==================== 騎乘紀錄 CRUD ====================
  // 長途紀錄可能含數千張畫面，先在交易之外完成編碼。
  static Future<Map<String, Object?>> encodeFinishedRide(RideRecord ride) async {
    if (ride.routePoints.length < 250) return ride.toDbMap();
    return Isolate.run(() => ride.toDbMap());
  }

  Future<void> finishActiveRide(RideRecord ride) async {
    final row = await encodeFinishedRide(ride);
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.insert('rides', row);
      await txn.delete('active_ride_draft', where: 'id = 1');
      await txn.delete('active_ride_track_chunks');
    });
  }

  Future<List<RideRecord>> getRides({int limit = 100}) async {
    final db = await _getDb();
    final rows = await db.query(
      'rides',
      orderBy: 'started_at DESC',
      limit: limit,
    );
    return decodeHistory(rows);
  }

  // 僅將較大的軌跡批次送到背景解析，避免傳遞資料庫連線與小查詢的啟動成本。
  static Future<List<RideRecord>> decodeHistory(
    List<Map<String, Object?>> rows,
  ) async {
    final size = rows.fold<int>(
      0,
      (n, row) => n + ((row['route_json'] as String?)?.length ?? 0),
    );
    List<RideRecord> decode() => rows.map(RideRecord.fromDbMap).toList();
    if (size < 65536) return decode();
    return Isolate.run(decode);
  }

  Future<RideStatistics> getRideStatistics({
    required DateTime start,
    required DateTime end,
    required bool isDemo,
  }) async {
    final db = await _getDb();
    final rows = await db.query(
      'rides',
      columns: ['started_at', 'distance_meters', 'duration_seconds'],
      where: 'is_demo = ? AND started_at >= ? AND started_at < ?',
      whereArgs: [
        isDemo ? 1 : 0,
        start.millisecondsSinceEpoch,
        end.millisecondsSinceEpoch,
      ],
    );
    return RideStatistics.fromRows(rows);
  }

  Future<void> deleteRide(int id) async {
    final db = await _getDb();
    await db.delete('rides', where: 'id = ?', whereArgs: [id]);
  }

  // ==================== 騎乘中斷自動恢復檢查點 ====================
  Future<void> saveActiveRideDraft(Map<String, dynamic> payload) async {
    final db = await _getDb();
    await db.insert('active_ride_draft', {
      'id': 1,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
      'payload_json': jsonEncode(payload),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Map<String, dynamic>?> loadActiveRideDraft() async {
    final db = await _getDb();
    final rows = await db.query('active_ride_draft', where: 'id = 1', limit: 1);
    if (rows.isEmpty) return null;
    try {
      final raw = rows.first['payload_json'] as String?;
      if (raw == null || raw.isEmpty) return null;
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> clearActiveRideDraft() async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.delete('active_ride_draft');
      await txn.delete('active_ride_track_chunks');
    });
  }

  // ==================== 長途騎乘軌跡分段寫入（常數記憶體＋原子交易） ====================
  Future<void> appendActiveRideTrackChunkAndSaveDraft({
    required int rideStartedAtMs,
    required List<GeoPoint> chunkPoints,
    required Set<int> chunkSegmentStarts,
    required Map<String, dynamic> draftPayload,
    bool preserveFirstSegmentStart = false,
  }) async {
    final db = await _getDb();
    await db.transaction((txn) async {
      await txn.delete(
        'active_ride_track_chunks',
        where: 'ride_started_at != ?',
        whereArgs: [rideStartedAtMs],
      );
      if (chunkPoints.isNotEmpty) {
        await txn.insert('active_ride_track_chunks', {
          'ride_started_at': rideStartedAtMs,
          'chunk_json': jsonEncode(
            encodeRideTrack(
              chunkPoints,
              chunkSegmentStarts,
              preserveFirstSegmentStart: preserveFirstSegmentStart,
            ),
          ),
          'point_count': chunkPoints.length,
        });
      }
      await txn.insert('active_ride_draft', {
        'id': 1,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
        'payload_json': jsonEncode(draftPayload),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<({List<GeoPoint> points, Set<int> segmentStarts})>
  loadActiveRideTrackChunks(int rideStartedAtMs) async {
    final db = await _getDb();
    final rows = await db.query(
      'active_ride_track_chunks',
      columns: ['chunk_json'],
      where: 'ride_started_at = ?',
      whereArgs: [rideStartedAtMs],
      orderBy: 'seq ASC',
    );
    if (rows.isEmpty) {
      return (points: const <GeoPoint>[], segmentStarts: const <int>{});
    }
    final allPoints = <GeoPoint>[];
    final allStarts = <int>{};
    for (final row in rows) {
      final raw = row['chunk_json'] as String?;
      if (raw == null || raw.isEmpty) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! List) continue;
        final offset = allPoints.length;
        final (chunkPts, chunkStarts) = decodeRideTrack(
          decoded,
          preserveFirstSegmentStart: offset > 0,
        );
        for (final s in chunkStarts) {
          final shifted = offset + s;
          if (shifted > 0) allStarts.add(shifted);
        }
        allPoints.addAll(chunkPts);
      } catch (_) {}
    }
    return (points: allPoints, segmentStarts: allStarts);
  }

  Future<int> countActiveRideTrackChunkPoints(int rideStartedAtMs) async {
    final db = await _getDb();
    final rows = await db.rawQuery(
      'SELECT COALESCE(SUM(point_count), 0) AS total FROM active_ride_track_chunks WHERE ride_started_at = ?',
      [rideStartedAtMs],
    );
    return ((rows.first['total'] as num?) ?? 0).toInt();
  }

  Future<void> clearActiveRideTrackChunks() async {
    final db = await _getDb();
    await db.delete('active_ride_track_chunks');
  }

  // ==================== 警報事件與環形緩衝快照 ====================
  Future<int> insertAlertEvent(AlertEventRecord event) async {
    final db = await _getDb();
    return db.insert('alert_events', event.toDbMap());
  }

  Future<List<AlertEventRecord>> getAlertEvents({int limit = 100}) async {
    final db = await _getDb();
    final rows = await db.query(
      'alert_events',
      orderBy: 'timestamp DESC',
      limit: limit,
    );
    return rows.map(AlertEventRecord.fromDbMap).toList();
  }

  // ==================== 停車位置記憶 ====================
  Future<int> insertParkingSpot(ParkingSpot spot) async {
    final db = await _getDb();
    return db.insert('parking_spots', spot.toDbMap());
  }

  Future<List<ParkingSpot>> getParkingSpots({int limit = 20}) async {
    final db = await _getDb();
    final rows = await db.query(
      'parking_spots',
      orderBy: 'saved_at DESC',
      limit: limit,
    );
    return rows.map(ParkingSpot.fromDbMap).toList();
  }

  Future<void> deleteParkingSpot(int id) async {
    final db = await _getDb();
    await db.delete('parking_spots', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearAllDemoRecords() async {
    final db = await _getDb();
    await db.delete('rides', where: 'is_demo = 1');
    await db.delete('alert_events', where: 'is_demo = 1');
    await db.delete('parking_spots', where: 'is_demo = 1');
  }

  /// 跨裝置雙向增量合併（依決定性指紋鍵去重，僅補入本機缺少的紀錄，絕不覆蓋既有資料）
  Future<({int addedRides, int addedParking, int addedAlerts})>
  mergeSyncedRecords({
    required List<RideRecord> rides,
    required List<ParkingSpot> parkingSpots,
    required List<AlertEventRecord> alerts,
  }) async {
    final db = await _getDb();
    if (rides.isEmpty && parkingSpots.isEmpty && alerts.isEmpty) {
      return (addedRides: 0, addedParking: 0, addedAlerts: 0);
    }
    var addedRides = 0;
    var addedParking = 0;
    var addedAlerts = 0;

    await db.transaction((txn) async {
      for (final ride in rides) {
        final existing = await txn.query(
          'rides',
          columns: ['id'],
          where: 'is_demo = ? AND started_at = ? AND duration_seconds = ?',
          whereArgs: [
            ride.isDemo ? 1 : 0,
            ride.startedAt.millisecondsSinceEpoch,
            ride.durationSeconds,
          ],
          limit: 1,
        );
        if (existing.isNotEmpty) continue;
        await txn.insert('rides', ride.toDbMap()..remove('id'));
        addedRides++;
      }

      for (final spot in parkingSpots) {
        final existing = await txn.query(
          'parking_spots',
          columns: ['latitude', 'longitude'],
          where: 'saved_at = ?',
          whereArgs: [spot.savedAt.millisecondsSinceEpoch],
        );
        final lat = spot.latitude.toStringAsFixed(5);
        final lng = spot.longitude.toStringAsFixed(5);
        if (existing.any(
          (row) =>
              (row['latitude'] as num).toStringAsFixed(5) == lat &&
              (row['longitude'] as num).toStringAsFixed(5) == lng,
        )) {
          continue;
        }
        await txn.insert('parking_spots', spot.toDbMap()..remove('id'));
        addedParking++;
      }

      for (final event in alerts) {
        final existing = await txn.query(
          'alert_events',
          columns: ['id'],
          where: 'timestamp = ? AND event_type = ? AND event_id = ?',
          whereArgs: [
            event.timestamp.millisecondsSinceEpoch,
            event.eventType,
            event.eventId,
          ],
          limit: 1,
        );
        if (existing.isNotEmpty) continue;
        // A source database's local ride ID has no meaning on this device.
        await txn.insert(
          'alert_events',
          event.toDbMap()
            ..remove('id')
            ..remove('ride_id'),
        );
        addedAlerts++;
      }
    });

    return (
      addedRides: addedRides,
      addedParking: addedParking,
      addedAlerts: addedAlerts,
    );
  }

  Future<void> close() async {
    await _opening;
    await _db?.close();
    _db = null;
  }
}
