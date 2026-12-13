import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/features/rides/ride_export.dart';
import 'package:smart_helmet_hud/features/sensors/gps_diagnostics.dart';
import 'package:smart_helmet_hud/main.dart';
import 'package:smart_helmet_hud/models/ride_models.dart';
import 'package:smart_helmet_hud/models/ride_fix.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/services/database/local_database_service.dart';
import 'package:smart_helmet_hud/services/location/location_session_manager.dart';

void main() {
  test(
    'resumed and interrupted tracks start new segments without adding distance',
    () {
      final start = DateTime.utc(2026, 12, 3);
      final initial = ActiveRideSession(startedAt: start)
          .recordPosition(const GeoPoint(25, 121), start)
          .recordPosition(
            const GeoPoint(25.0001, 121),
            start.add(const Duration(seconds: 1)),
          );
      final distance = initial.distanceMeters;
      expect(distance, greaterThan(10));

      // A repeated or older phone fix must not contribute a new track point.
      expect(
        initial.recordPosition(const GeoPoint(26, 121), start),
        same(initial),
      );
      final afterGap = initial.recordPosition(
        const GeoPoint(25.0002, 121),
        start.add(const Duration(seconds: 11)),
      );
      expect(afterGap.routeSegmentStarts, {2});
      expect(afterGap.distanceMeters, distance);

      final restored = ActiveRideSession.fromDraftJson(afterGap.toDraftJson());
      final resumed = restored.recordPosition(
        const GeoPoint(25.04, 121),
        start.add(const Duration(seconds: 12)),
      );
      expect(resumed.routeSegmentStarts, {2, 3});
      expect(resumed.distanceMeters, distance);

      final next = resumed.recordPosition(
        const GeoPoint(25.0401, 121),
        start.add(const Duration(seconds: 13)),
      );
      expect(next.routePoints, hasLength(5));
      expect(next.distanceMeters, greaterThan(distance + 10));
    },
  );

  test('legacy route arrays and GPX segments preserve their coordinates', () {
    final record = RideRecord(
      id: 3,
      startedAt: DateTime.utc(2026, 12, 3, 7),
      durationSeconds: 12,
      distanceMeters: 100,
      avgSpeedKmh: 30,
      maxSpeedKmh: 31,
      alertCount: 0,
      isDemo: true,
      routePoints: const [GeoPoint(25.25, 121.25), GeoPoint(25.50, 180)],
      routeSegmentStarts: const {1},
    );
    final row = record.toDbMap();
    final restored = RideRecord.fromDbMap(row);
    expect(restored.routeSegmentStarts, {1});
    expect(restored.routePoints.last.lng, 180);
    final gpx = encodeRideGpx(restored);
    expect('<trkseg>'.allMatches(gpx), hasLength(2));
    expect('<trkpt '.allMatches(gpx), hasLength(2));
    expect(gpx, contains('lon="-180.0000000"'));
    expect(gpx, contains('模擬騎乘 (Demo)'));
    expect(gpx, contains('<time>2026-12-03T07:00:00.000Z</time>'));
    expect(rideGpxFileName(restored), 'smart-helmet-demo-20261203T070000Z.gpx');
    final summary = formatRideSummary(restored);
    expect(summary, contains('模擬騎乘'));
    expect(summary, isNot(contains('121.25')));

    row['route_json'] = '[{"lat":25,"lng":121}]';
    final legacy = RideRecord.fromDbMap(row);
    expect(legacy.routePoints.single.lat, 25);
    expect(legacy.routeSegmentStarts, isEmpty);
  });

  test('舊騎乘的損壞座標不抹掉摘要，且有效路段不跨越缺口', () {
    final record = RideRecord(
      startedAt: DateTime.utc(2026, 12, 7),
      durationSeconds: 120,
      distanceMeters: 435,
      avgSpeedKmh: 13,
      maxSpeedKmh: 20,
      alertCount: 0,
      isDemo: false,
      routePoints: const [],
    );
    final map = record.toDbMap();
    final missingTrack = RideRecord.fromDbMap({...map, 'route_json': '{'});
    expect(missingTrack.distanceMeters, 435);
    expect(missingTrack.routePoints, isEmpty);

    final recovered = RideRecord.fromDbMap({
      ...map,
      'route_json':
          '[{"lat":25,"lng":121},{"lat":999,"lng":121},'
          '{"lat":25.1,"lng":120.1}]',
    });
    expect(recovered.routePoints, hasLength(2));
    expect(recovered.routeSegmentStarts, {1});
    final gpx = encodeRideGpx(recovered);
    expect(RegExp('<trkseg>').allMatches(gpx), hasLength(2));
    expect(gpx, isNot(contains('999')));
  });

  testWidgets(
    'finish waits for the active checkpoint and blocks switching ride mode',
    (tester) async {
      final db = _RideDb()..checkpoint = Completer<void>();
      final scope = await _openApp(tester, db, demo: true);
      final ctrl = scope.read(helmetAppProvider.notifier);

      ctrl.startRideRecording();
      final stop = ctrl.stopAndSaveRideRecording();
      expect(await ctrl.setDemoMode(false), isFalse);
      await tester.pump();
      expect(scope.read(helmetAppProvider).savingRide, isTrue);
      expect(db.finished, isEmpty);

      db.checkpoint!.complete();
      await stop;
      expect(db.finished, hasLength(1));
      expect(db.draft, isNull);
      expect(scope.read(helmetAppProvider).activeRide, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('slow draft writes retain just the latest queued checkpoint', (tester) async {
    final db = _RideDb()..checkpoint = Completer<void>();
    final scope = await _openApp(tester, db, demo: true);
    final controller = scope.read(helmetAppProvider.notifier);
    controller.startRideRecording();
    await tester.pump();
    expect(db.draftWrites, 1);
    for (var transition = 0; transition < 4; transition++) {
      controller.onAppPaused();
      controller.onAppResumed();
      await tester.pump();
    }
    expect(db.draftWrites, 1);

    db.checkpoint!.complete();
    await tester.pump();
    expect(db.draftWrites, 2);
    expect(db.draft, isNotNull);
    await controller.stopAndSaveRideRecording();
    expect(db.draft, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone-only fixes record speed and distance once per sample', (
    tester,
  ) async {
    final positions = StreamController<Position>.broadcast();
    addTearDown(positions.close);
    final db = _RideDb();
    final scope = await _openApp(
      tester,
      db,
      demo: false,
      location: LocationSessionManager(open: (_, _) async => positions.stream),
    );
    final ctrl = scope.read(helmetAppProvider.notifier);
    ctrl.startRideRecording();
    await tester.pump();
    expect(
      scope.read(helmetAppProvider).locationSession,
      LocationSession.rideBackup,
    );

    final started = scope.read(helmetAppProvider).activeRide!.startedAt;
    Position fix(double latitude, double speed, int seconds) => Position(
      longitude: 121,
      latitude: latitude,
      timestamp: started.add(Duration(seconds: seconds)),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 1,
      heading: 0,
      headingAccuracy: 1,
      speed: speed,
      speedAccuracy: 1,
    );
    positions.add(fix(25, 5, 0));
    await tester.pump();
    positions.add(fix(25.0001, 7, 1));
    await tester.pump();
    positions.add(fix(25.00015, 10, 1));
    await tester.pump();
    positions.add(fix(24.99, 25, -60));
    await tester.pump();
    expect(scope.read(helmetAppProvider).phoneFix?.location.lat, 25.0001);

    final ride = scope.read(helmetAppProvider).activeRide!;
    expect(ride.speedSamples, 2);
    expect(ride.maxSpeedKmh, closeTo(25.2, 0.01));
    expect(ride.avgSpeedKmh, closeTo(21.6, 0.01));
    expect(ride.routePoints, hasLength(2));
    expect(ride.distanceMeters, greaterThan(10));
    GpsDiagnostics.open(tester.element(find.text('智慧安全帽 HUD')));
    await tester.pumpAndSettle();
    expect(find.text('水平精度'), findsOneWidget);
    expect(find.text('±5.0 m'), findsOneWidget);
    expect(find.text('定位偏好'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await ctrl.stopAndSaveRideRecording();
    expect(db.finished.single.routePoints, hasLength(2));
    final fixPoint = db.finished.single.routePoints.last as RideFix;
    expect(fixPoint.speed, closeTo(25.2, .01));
    expect(fixPoint.elapsedMs, 1000);
    expect(fixPoint.roll, isNull);
    expect(fixPoint.frame, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

Future<ProviderContainer> _openApp(
  WidgetTester tester,
  _RideDb db, {
  required bool demo,
  LocationSessionManager? location,
}) async {
  SharedPreferences.setMockInitialValues({
    'demo_mode': demo,
    'auto_save_parking_spot': false,
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localDbServiceProvider.overrideWithValue(db),
        if (location != null)
          helmetAppProvider.overrideWith(
            () => HelmetAppController(location: location),
          ),
      ],
      child: const SmartHelmetHudApp(),
    ),
  );
  await tester.pump(const Duration(milliseconds: 350));
  final scope = ProviderScope.containerOf(
    tester.element(find.byType(SmartHelmetHudApp)),
  );
  expect(scope.read(helmetAppProvider).initialized, isTrue);
  return scope;
}

class _RideDb extends LocalDatabaseService {
  final finished = <RideRecord>[];
  Completer<void>? checkpoint;
  int draftWrites = 0;
  Map<String, dynamic>? draft;

  @override
  Future<List<RideRecord>> getRides({int limit = 100}) async =>
      List.of(finished);

  @override
  Future<List<AlertEventRecord>> getAlertEvents({int limit = 100}) async => [];

  @override
  Future<List<ParkingSpot>> getParkingSpots({int limit = 20}) async => [];

  @override
  Future<Map<String, dynamic>?> loadActiveRideDraft() async => draft;

  @override
  Future<void> saveActiveRideDraft(Map<String, dynamic> payload) async {
    draftWrites++;
    await checkpoint?.future;
    draft = payload;
  }

  @override
  Future<void> finishActiveRide(RideRecord ride) async {
    finished.add(ride);
    draft = null;
  }
}
