import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:smart_helmet_hud/core/constants/ble_constants.dart';
import 'package:smart_helmet_hud/core/protocol/helmet_protocol.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/models/helmet_telemetry.dart';
import 'package:smart_helmet_hud/models/nav_models.dart';
import 'package:smart_helmet_hud/services/ble/ble_service.dart';
import 'package:smart_helmet_hud/services/location/location_session_manager.dart';
import 'package:smart_helmet_hud/services/maps/google_maps_service.dart';
import 'package:smart_helmet_hud/services/navigation/navigation_service.dart';
import 'package:smart_helmet_hud/services/power/power_mode_manager.dart';

void main() {
  test('adaptive rates, lock-screen behavior and emergency precedence', () {
    LinkPolicy choose({
      AppLifecycleState lifecycle = AppLifecycleState.resumed,
      bool navigation = false,
      bool recording = false,
      bool sensors = false,
      bool dashboard = false,
      bool mirror = false,
      bool urgent = false,
    }) => PowerModeManager.resolve(
      lifecycle: lifecycle,
      navigating: navigation,
      recording: recording,
      sensorsVisible: sensors,
      dashboardVisible: dashboard,
      mirrorVisible: mirror,
      urgent: urgent,
    );

    expect(choose().mode.hz, 0.5);
    expect(choose(dashboard: true).mode.hz, 2);
    expect(
      choose(navigation: true, lifecycle: AppLifecycleState.paused).mode.hz,
      5,
    );
    expect(choose(sensors: true).mode.hz, 10);
    expect(choose(sensors: true, urgent: true).mode, PowerMode.emergency);
    expect(
      choose(recording: true, lifecycle: AppLifecycleState.hidden).mode,
      PowerMode.monitoring,
    );
    expect(
      choose(lifecycle: AppLifecycleState.hidden, mirror: true).mirror,
      false,
    );
    expect(
      PowerModeManager.encode(choose(navigation: true, mirror: true)),
      0x82,
    );
    expect(PowerMode.standby.staleTimeout, const Duration(seconds: 7));
  });

  test(
    'map lock and tab transitions, navigation survival and ride backup policy',
    () {
      LocationSession choose({
        bool demo = false,
        bool foreground = true,
        bool map = false,
        bool nav = false,
        bool ride = false,
        bool fallback = true,
        bool helmet = false,
      }) => LocationSessionManager.choose(
        demo: demo,
        foreground: foreground,
        mapVisible: map,
        navigating: nav,
        recording: ride,
        phoneFallback: fallback,
        helmetUsable: helmet,
      );
      expect(choose(), LocationSession.off);
      expect(choose(map: true), LocationSession.map);
      expect(choose(map: true, foreground: false), LocationSession.off);
      expect(choose(nav: true), LocationSession.navigation);
      expect(choose(nav: true, foreground: false), LocationSession.navigation);
      expect(choose(ride: true), LocationSession.rideBackup);
      expect(choose(ride: true, helmet: true), LocationSession.off);
      expect(choose(ride: true, fallback: false), LocationSession.off);
      expect(
        choose(demo: true, nav: true, map: true, ride: true),
        LocationSession.off,
      );
    },
  );

  test(
    'location cancels a pending map start and keeps at most one listener',
    () async {
      final opening = Completer<Stream<Position>?>();
      final requested = Completer<void>();
      var listeners = 0;
      var peak = 0;
      final streams = <StreamController<Position>>[];
      Stream<Position> source() {
        final controller = StreamController<Position>(
          onListen: () {
            listeners++;
            if (listeners > peak) peak = listeners;
          },
          onCancel: () => listeners--,
        );
        streams.add(controller);
        return controller.stream;
      }

      final manager = LocationSessionManager(
        open: (session, _) async {
          if (!requested.isCompleted) {
            requested.complete();
            return opening.future;
          }
          return source();
        },
      );
      Future<void> set(LocationSession session) => manager.reconcile(
        session,
        foreground: true,
        onPosition: (_) {},
        onError: (e) => fail('$e'),
      );

      final mapStart = set(LocationSession.map);
      await requested.future;
      final stop = set(LocationSession.off);
      opening.complete(source());
      await Future.wait([mapStart, stop]);
      expect(manager.active, LocationSession.off);
      expect(listeners, 0);
      for (var i = 0; i < 100; i++) {
        await Future.wait([
          set(LocationSession.map),
          set(LocationSession.rideBackup),
        ]);
        expect(manager.active, LocationSession.rideBackup);
        await set(LocationSession.navigation);
        expect(listeners, 1);
        await set(LocationSession.off);
        expect(listeners, 0);
      }
      expect(peak, 1);
      await manager.dispose();
      for (final stream in streams) {
        unawaited(stream.close());
      }
    },
  );

  test('同一地圖分頁離開再返回時丟棄第一次開啟的定位串流', () async {
    final initial = Completer<Stream<Position>?>();
    final opening = Completer<void>();
    var opens = 0;
    var supersededListens = 0;
    final superseded = StreamController<Position>(
      onListen: () => supersededListens++,
    );
    final current = StreamController<Position>.broadcast();
    final manager = LocationSessionManager(open: (_, _) async {
      if (++opens == 1) {
        opening.complete();
        return initial.future;
      }
      return current.stream;
    });
    Future<void> set(LocationSession session) => manager.reconcile(
      session,
      foreground: true,
      onPosition: (_) {},
      onError: (error) => fail(error.toString()),
    );
    final first = set(LocationSession.map);
    await opening.future;
    final off = set(LocationSession.off);
    final reopened = set(LocationSession.map);
    initial.complete(superseded.stream);
    await Future.wait([first, off, reopened]);

    expect(opens, 2);
    expect(supersededListens, 0);
    expect(manager.active, LocationSession.map);
    expect(current.hasListener, isTrue);
    await manager.dispose();
    await current.close();
    unawaited(superseded.close());
  });

  test(
    'navigation ACK and event cannot consume a command ACK, CRC is tracked',
    () async {
      final ble = BleService();
      addTearDown(ble.dispose);
      final command = ble.awaitPendingAckSafelyForTest(27);
      List<int> receipt(int type) {
        final bytes = List<int>.filled(24, 0)
          ..[0] = 4
          ..[1] = BleConstants.pktAck
          ..[2] = 27
          ..[4] = type;
        final crc = HelmetProtocol.crc16Ccitt(bytes, 22);
        return bytes
          ..[22] = crc & 255
          ..[23] = crc >> 8;
      }

      ble.ingestAckBytesForTest(receipt(BleConstants.pktNav));
      ble.ingestAckBytesForTest(receipt(BleConstants.pktAck));
      final corrupt = receipt(BleConstants.pktCommand)..[23] ^= 0x80;
      ble.ingestAckBytesForTest(corrupt);
      ble.ingestAckBytesForTest(receipt(BleConstants.pktCommand));
      expect((await command)?.refPktType, BleConstants.pktCommand);
      expect(ble.traffic.crc, 1);
      expect(ble.traffic.rx, 4);
    },
  );

  test('location expiration pauses guidance, and a fresh valid location resumes it', () async {
    final maps = GoogleMapsService();
    final nav = NavigationService(mapsService: maps);
    addTearDown(nav.dispose);
    final route = maps.buildDemoRoute(
      origin: const GeoPoint(25.03396, 121.56447),
      destination: const GeoPoint(25.048, 121.517),
      destinationName: '台北車站',
    );
    final packets = <NavInstructionPayload>[];
    Future<bool> send(NavInstructionPayload packet) async {
      packets.add(packet);
      return true;
    }

    await nav.startRoute(route: route, onSendBleNav: send);
    nav.pauseForLocationLoss(send);
    expect(nav.snapshot.isNavigating, true);
    expect(nav.snapshot.guidancePaused, true);
    expect(nav.snapshot.matchedLocation, isNull);
    expect(packets.last.navState, HelmetNavState.linkLostExpired);
    expect(packets.last.maneuver, NavManeuver.none);
    await nav.updatePosition(
      currentPos: route.origin,
      speedKmh: 15,
      googleApiKey: '',
      travelMode: 'TWO_WHEELER',
      allowDemoFallback: true,
      onSendBleNav: send,
    );
    expect(nav.snapshot.guidancePaused, false);
    await nav.stopNavigation(onClearOled: () async {});
    expect(nav.snapshot.isNavigating, false);
  });

  test('offline route exposes a bearing without a road turn and Demo never calls network', () async {
    var requests = 0;
    final service = GoogleMapsService(
      client: MockClient((_) async {
        requests++;
        throw http.ClientException('simulated offline');
      }),
    );
    const start = GeoPoint(25.03396, 121.56447);
    const finish = GeoPoint(25.048, 121.517);
    final demo = await service.computeRoute(
      origin: start,
      destination: finish,
      destinationName: '台北車站',
      apiKey: 'test',
      allowDemoFallback: true,
    );
    expect(demo.isDemoRoute, true);
    expect(requests, 0);
    final real = await service.computeRoute(
      origin: start,
      destination: finish,
      destinationName: '台北車站',
      apiKey: 'test',
    );
    expect(requests, greaterThan(0));
    expect(real.complianceMode, RouteComplianceMode.offlineCompassDegraded);
    expect(real.steps.single.maneuver, NavManeuver.none);
  });
  test('reroute result cannot reopen a navigation the rider stopped', () async {
    final requested = Completer<void>();
    final response = Completer<http.Response>();
    final service = GoogleMapsService(
      client: MockClient((_) {
        if (!requested.isCompleted) requested.complete();
        return response.future;
      }),
    );
    final nav = NavigationService(mapsService: service);
    addTearDown(nav.dispose);
    final initial = service.buildDemoRoute(
      origin: const GeoPoint(25.03396, 121.56447),
      destination: const GeoPoint(25.048, 121.517),
      destinationName: '台北車站',
    );
    await nav.startRoute(route: initial, onSendBleNav: (_) async => true);
    Future<void> update() => nav.updatePosition(
      currentPos: const GeoPoint(25.074, 121.59),
      speedKmh: 30,
      googleApiKey: 'test',
      travelMode: 'TWO_WHEELER',
      allowDemoFallback: false,
      onSendBleNav: (_) async => true,
    );
    await update();
    await update();
    final reroute = update();
    await requested.future;
    await nav.stopNavigation(onClearOled: () async {});
    response.complete(http.Response('{"routes":[]}', 200));
    await reroute;
    expect(nav.snapshot.navState, HelmetNavState.idle);
    expect(nav.snapshot.activeRoute, isNull);
  });
}
