import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../core/constants/ble_constants.dart';
import '../core/utils/geo_utils.dart';
import '../models/helmet_telemetry.dart';
import '../models/nav_models.dart';
import '../models/oled_frame.dart';
import '../models/ride_models.dart';
import '../models/ride_fix.dart';
import '../services/alert/alert_service.dart';
import '../services/background/native_session_bridge.dart';
import '../services/ble/ble_service.dart';
import '../services/database/local_database_service.dart';
import '../services/device/device_manager.dart';
import '../services/device/smart_oled.dart';
import '../services/maps/google_maps_service.dart';
import '../services/location/location_session_manager.dart';
import '../services/power/power_mode_manager.dart';
import 'map_provider.dart';
import '../services/navigation/gps_quality_manager.dart';
import '../services/navigation/navigation_service.dart';
import '../services/safety/event_ring_buffer_service.dart';
import '../services/safety/road_safety_advisor.dart';
import '../services/sensor/sensor_data_service.dart';
import '../services/sync/sync_protocol.dart';

export '../services/navigation/gps_quality_manager.dart'
    show ActiveGpsSource, GpsQualityGrade, PhoneGpsFix, ResolvedGpsState;

class ActiveRideSession {
  /// 長途騎乘自動沖刷至 SQLite 分片表的門檻點數（記憶體恆定控制在 250 點以內）
  static const int chunkFlushThreshold = 250;

  final DateTime startedAt;
  final double distanceMeters;
  final double maxSpeedKmh;
  final double speedSum;
  final int speedSamples;
  final int alertCount;
  final int harshAccelCount;
  final int harshBrakeCount;
  final double maxLeftLeanDeg;
  final double maxRightLeanDeg;
  final List<GeoPoint> routePoints;
  final Set<int> routeSegmentStarts;
  final int flushedPointCount;
  final GeoPoint? lastTrackPoint;
  final DateTime? lastRouteFixAt;
  final bool isDemo;
  final bool recoveredFromCrash;

  const ActiveRideSession({
    required this.startedAt,
    this.distanceMeters = 0,
    this.maxSpeedKmh = 0,
    this.speedSum = 0,
    this.speedSamples = 0,
    this.alertCount = 0,
    this.harshAccelCount = 0,
    this.harshBrakeCount = 0,
    this.maxLeftLeanDeg = 0,
    this.maxRightLeanDeg = 0,
    this.routePoints = const [],
    this.routeSegmentStarts = const {},
    this.flushedPointCount = 0,
    this.lastTrackPoint,
    this.lastRouteFixAt,
    this.isDemo = false,
    this.recoveredFromCrash = false,
  });

  double get avgSpeedKmh => speedSamples > 0 ? speedSum / speedSamples : 0;

  /// 包含已落盤 SQLite 分片與記憶體尾端緩衝的總軌跡點數
  int get totalPointCount => flushedPointCount + routePoints.length;

  /// 最後一筆有效軌跡點（即使剛沖刷完記憶體緩衝仍可無縫接續步距與停車位置）
  GeoPoint? get latestTrackPoint =>
      routePoints.isNotEmpty ? routePoints.last : lastTrackPoint;

  Map<String, dynamic> toDraftJson() => {
        'startedAt': startedAt.millisecondsSinceEpoch,
        'distanceMeters': distanceMeters,
        'maxSpeedKmh': maxSpeedKmh,
        'speedSum': speedSum,
        'speedSamples': speedSamples,
        'alertCount': alertCount,
        'harshAccelCount': harshAccelCount,
        'harshBrakeCount': harshBrakeCount,
        'maxLeftLeanDeg': maxLeftLeanDeg,
        'maxRightLeanDeg': maxRightLeanDeg,
        'isDemo': isDemo,
        if (flushedPointCount > 0) 'flushedPointCount': flushedPointCount,
        if (latestTrackPoint != null)
          'lastTrackPoint': latestTrackPoint!.toJson(),
        'routePoints': encodeRideTrack(
          routePoints,
          routeSegmentStarts,
          preserveFirstSegmentStart: flushedPointCount > 0,
        ),
      };

  factory ActiveRideSession.fromDraftJson(Map<String, dynamic> json) {
    final flushedCount = ((json['flushedPointCount'] as num?) ?? 0).toInt();
    final (points, starts) = decodeRideTrack(
      (json['routePoints'] as List<dynamic>?) ?? const [],
      preserveFirstSegmentStart: flushedCount > 0,
    );
    GeoPoint? restoredLast;
    final rawLast = json['lastTrackPoint'];
    if (rawLast is Map) {
      final lat = rawLast['lat'];
      final lng = rawLast['lng'];
      if (lat is num && lng is num) {
        final candidate = GeoPoint(lat.toDouble(), lng.toDouble());
        if (candidate.isValid) restoredLast = candidate;
      }
    }
    return ActiveRideSession(
      startedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['startedAt'] as num).toInt(),
      ),
      distanceMeters: ((json['distanceMeters'] as num?) ?? 0).toDouble(),
      maxSpeedKmh: ((json['maxSpeedKmh'] as num?) ?? 0).toDouble(),
      speedSum: ((json['speedSum'] as num?) ?? 0).toDouble(),
      speedSamples: ((json['speedSamples'] as num?) ?? 0).toInt(),
      alertCount: ((json['alertCount'] as num?) ?? 0).toInt(),
      harshAccelCount: ((json['harshAccelCount'] as num?) ?? 0).toInt(),
      harshBrakeCount: ((json['harshBrakeCount'] as num?) ?? 0).toInt(),
      maxLeftLeanDeg: ((json['maxLeftLeanDeg'] as num?) ?? 0).toDouble(),
      maxRightLeanDeg: ((json['maxRightLeanDeg'] as num?) ?? 0).toDouble(),
      routePoints: points,
      routeSegmentStarts: starts,
      flushedPointCount: flushedCount,
      lastTrackPoint: points.isNotEmpty ? points.last : restoredLast,
      isDemo: (json['isDemo'] as bool?) ?? false,
      recoveredFromCrash: true,
    );
  }

  ActiveRideSession recordPosition(GeoPoint point, DateTime fixAt) {
    final lastFix = lastRouteFixAt;
    if (fixAt.isBefore(startedAt) ||
        (lastFix != null && !fixAt.isAfter(lastFix))) {
      return this;
    }
    final prevPoint = latestTrackPoint;
    if (prevPoint == null) {
      return copyWith(
        routePoints: [point],
        lastTrackPoint: point,
        lastRouteFixAt: fixAt,
      );
    }

    final step = GeoUtils.distanceMeters(prevPoint, point);
    final startsSegment = lastFix == null ||
        fixAt.difference(lastFix) >= const Duration(seconds: 10) ||
        step >= 300;
    if (!startsSegment && step < 3) return copyWith(lastRouteFixAt: fixAt);

    return copyWith(
      routePoints: [...routePoints, point],
      routeSegmentStarts: startsSegment
          ? {...routeSegmentStarts, routePoints.length}
          : routeSegmentStarts,
      lastTrackPoint: point,
      lastRouteFixAt: fixAt,
      distanceMeters: distanceMeters + (startsSegment ? 0 : step),
    );
  }

  /// 當記憶體中未落盤軌跡點達門檻時，切出前段分片並回傳精簡後的記憶體工作階段
  ({
    ActiveRideSession trimmed,
    List<GeoPoint> chunkPoints,
    Set<int> chunkSegmentStarts,
    bool preserveFirstSegmentStart,
  })? extractFlushChunk({int threshold = chunkFlushThreshold}) {
    if (routePoints.length < threshold) return null;
    final chunkPoints = routePoints.sublist(0, threshold);
    final remainingPoints = routePoints.sublist(threshold);
    final chunkStarts = <int>{};
    final remainingStarts = <int>{};
    for (final s in routeSegmentStarts) {
      if (s < threshold) {
        chunkStarts.add(s);
      } else {
        remainingStarts.add(s - threshold);
      }
    }
    final trimmed = copyWith(
      routePoints: remainingPoints,
      routeSegmentStarts: remainingStarts,
      flushedPointCount: flushedPointCount + chunkPoints.length,
      lastTrackPoint:
          remainingPoints.isNotEmpty ? remainingPoints.last : chunkPoints.last,
    );
    return (
      trimmed: trimmed,
      chunkPoints: chunkPoints,
      chunkSegmentStarts: chunkStarts,
      preserveFirstSegmentStart: flushedPointCount > 0,
    );
  }

  ActiveRideSession copyWith({
    double? distanceMeters,
    double? maxSpeedKmh,
    double? speedSum,
    int? speedSamples,
    int? alertCount,
    int? harshAccelCount,
    int? harshBrakeCount,
    double? maxLeftLeanDeg,
    double? maxRightLeanDeg,
    List<GeoPoint>? routePoints,
    Set<int>? routeSegmentStarts,
    int? flushedPointCount,
    GeoPoint? lastTrackPoint,
    DateTime? lastRouteFixAt,
  }) {
    return ActiveRideSession(
      startedAt: startedAt,
      distanceMeters: distanceMeters ?? this.distanceMeters,
      maxSpeedKmh: maxSpeedKmh ?? this.maxSpeedKmh,
      speedSum: speedSum ?? this.speedSum,
      speedSamples: speedSamples ?? this.speedSamples,
      alertCount: alertCount ?? this.alertCount,
      harshAccelCount: harshAccelCount ?? this.harshAccelCount,
      harshBrakeCount: harshBrakeCount ?? this.harshBrakeCount,
      maxLeftLeanDeg: maxLeftLeanDeg ?? this.maxLeftLeanDeg,
      maxRightLeanDeg: maxRightLeanDeg ?? this.maxRightLeanDeg,
      routePoints: routePoints ?? this.routePoints,
      routeSegmentStarts: routeSegmentStarts ?? this.routeSegmentStarts,
      flushedPointCount: flushedPointCount ?? this.flushedPointCount,
      lastTrackPoint: lastTrackPoint ?? this.lastTrackPoint,
      lastRouteFixAt: lastRouteFixAt ?? this.lastRouteFixAt,
      isDemo: isDemo,
      recoveredFromCrash: recoveredFromCrash,
    );
  }
}

/// 副設備（非目前主儀表焦點之其他已連線安全帽）的緊急傾倒／鳴響警報狀態
class SecondaryHelmetAlarm {
  final String deviceId;
  final String deviceName;
  final HelmetAlarmState state;
  final int secondsLeft;
  final int eventId;

  const SecondaryHelmetAlarm({
    required this.deviceId,
    required this.deviceName,
    required this.state,
    required this.secondsLeft,
    required this.eventId,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SecondaryHelmetAlarm &&
          deviceId == other.deviceId &&
          deviceName == other.deviceName &&
          state == other.state &&
          secondsLeft == other.secondsLeft &&
          eventId == other.eventId;

  @override
  int get hashCode =>
      Object.hash(deviceId, deviceName, state, secondsLeft, eventId);
}

class HelmetAppState {
  final bool initialized;
  final DeviceSettingsState settings;
  final BleDiagnostics ble;
  final List<BleConnectedDevice> connectedHelmets;
  final bool smartOled;
  final bool broadcastCommandsToAll;
  final SecondaryHelmetAlarm? secondaryUrgentAlarm;
  final List<DiscoveredHelmet> discoveredHelmets;
  final HelmetTelemetry? telemetry;
  final OledMirrorFrame? oledFrame;
  final List<SensorSamplePoint> sensorHistory;
  final double measuredHz;
  final PhoneGpsFix? phoneFix;
  final ResolvedGpsState gpsState;
  final NavigationSnapshot navigation;
  final List<RoadSafetyAdvisory> safetyAdvisories;
  final int ringBufferSampleCount;
  final bool ringBufferFrozen;
  final bool backgroundSessionActive;
  final bool liveActivityActive;
  final String liveActivityError;
  final int? androidSdkInt;
  final bool? androidBatteryUnrestricted;
  final bool appInForeground;
  final bool navigationTabActive;
  final AppLifecycleState lifecycle;
  final PowerMode powerMode;
  final LocationSession locationSession;
  final LocationAccessStatus locationAccessStatus;
  final ActiveRideSession? activeRide;
  final bool savingRide;
  final List<RideRecord> rideHistory;
  final List<AlertEventRecord> alertHistory;
  final List<ParkingSpot> parkingSpots;
  final String? bannerToast;
  final int syncDataRevision;
  final int syncSettingsRevision;

  const HelmetAppState({
    this.initialized = false,
    this.settings = const DeviceSettingsState(),
    this.ble = const BleDiagnostics(),
    this.connectedHelmets = const [],
    this.smartOled = false,
    this.broadcastCommandsToAll = false,
    this.secondaryUrgentAlarm,
    this.discoveredHelmets = const [],
    this.telemetry,
    this.oledFrame,
    this.sensorHistory = const [],
    this.measuredHz = 0,
    this.phoneFix,
    this.gpsState = const ResolvedGpsState(
      location: null,
      source: ActiveGpsSource.none,
      quality: GpsQualityGrade.invalid,
      qualityDetail: '尚未取得定位',
      switchReason: '初始化中',
    ),
    this.navigation = const NavigationSnapshot(),
    this.safetyAdvisories = const [],
    this.ringBufferSampleCount = 0,
    this.ringBufferFrozen = false,
    this.backgroundSessionActive = false,
    this.liveActivityActive = false,
    this.liveActivityError = '',
    this.androidSdkInt,
    this.androidBatteryUnrestricted,
    this.appInForeground = true,
    this.navigationTabActive = false,
    this.lifecycle = AppLifecycleState.resumed,
    this.powerMode = PowerMode.standby,
    this.locationSession = LocationSession.off,
    this.locationAccessStatus = LocationAccessStatus.unknown,
    this.activeRide,
    this.savingRide = false,
    this.rideHistory = const [],
    this.alertHistory = const [],
    this.parkingSpots = const [],
    this.bannerToast,
    this.syncDataRevision = 0,
    this.syncSettingsRevision = 0,
  });

  bool get isDemoMode => settings.demoMode;
  bool get isLiveConnected => !isDemoMode && ble.isConnected;
  bool get isLinkActive => isDemoMode || ble.isConnected;
  int get connectedHelmetCount {
    final fromList = connectedHelmets.where((d) => d.isConnected).length;
    return fromList > 0 ? fromList : ble.connectedCount;
  }
  GeoPoint? get phoneLocation => phoneFix?.location;
  ParkingSpot? get latestParkingSpot =>
      parkingSpots.isNotEmpty ? parkingSpots.first : null;

  /// 地圖是否應開啟原生定位藍點：僅在非 Demo、允許手機定位，且正在導航或正位於前景導航頁時啟用
  bool get shouldEnableMapUserLocation =>
      !isDemoMode &&
      settings.usePhoneGpsFallback &&
      (navigation.isNavigating || (appInForeground && navigationTabActive));

  /// 相容既有呼叫端之座標與來源雙元組
  (GeoPoint?, ActiveGpsSource) get resolvedLocation =>
      (gpsState.location, gpsState.source);

  HelmetAppState copyWith({
    bool? initialized,
    DeviceSettingsState? settings,
    BleDiagnostics? ble,
    List<BleConnectedDevice>? connectedHelmets,
    bool? smartOled,
    bool? broadcastCommandsToAll,
    SecondaryHelmetAlarm? secondaryUrgentAlarm,
    bool clearSecondaryUrgentAlarm = false,
    List<DiscoveredHelmet>? discoveredHelmets,
    HelmetTelemetry? telemetry,
    bool clearTelemetry = false,
    OledMirrorFrame? oledFrame,
    bool clearOledFrame = false,
    List<SensorSamplePoint>? sensorHistory,
    double? measuredHz,
    PhoneGpsFix? phoneFix,
    bool clearPhoneFix = false,
    ResolvedGpsState? gpsState,
    NavigationSnapshot? navigation,
    List<RoadSafetyAdvisory>? safetyAdvisories,
    int? ringBufferSampleCount,
    bool? ringBufferFrozen,
    bool? backgroundSessionActive,
    bool? liveActivityActive,
    String? liveActivityError,
    int? androidSdkInt,
    bool? androidBatteryUnrestricted,
    bool? appInForeground,
    bool? navigationTabActive,
    AppLifecycleState? lifecycle,
    PowerMode? powerMode,
    LocationSession? locationSession,
    LocationAccessStatus? locationAccessStatus,
    ActiveRideSession? activeRide,
    bool? savingRide,
    bool clearActiveRide = false,
    List<RideRecord>? rideHistory,
    List<AlertEventRecord>? alertHistory,
    List<ParkingSpot>? parkingSpots,
    String? bannerToast,
    bool clearToast = false,
    int? syncDataRevision,
    int? syncSettingsRevision,
  }) {
    return HelmetAppState(
      initialized: initialized ?? this.initialized,
      settings: settings ?? this.settings,
      ble: ble ?? this.ble,
      connectedHelmets: connectedHelmets ?? this.connectedHelmets,
      smartOled: smartOled ?? this.smartOled,
      broadcastCommandsToAll:
          broadcastCommandsToAll ?? this.broadcastCommandsToAll,
      secondaryUrgentAlarm: clearSecondaryUrgentAlarm
          ? null
          : (secondaryUrgentAlarm ?? this.secondaryUrgentAlarm),
      discoveredHelmets: discoveredHelmets ?? this.discoveredHelmets,
      telemetry: clearTelemetry ? null : (telemetry ?? this.telemetry),
      oledFrame: clearOledFrame ? null : (oledFrame ?? this.oledFrame),
      sensorHistory: sensorHistory ?? this.sensorHistory,
      measuredHz: measuredHz ?? this.measuredHz,
      phoneFix: clearPhoneFix ? null : phoneFix ?? this.phoneFix,
      gpsState: gpsState ?? this.gpsState,
      navigation: navigation ?? this.navigation,
      safetyAdvisories: safetyAdvisories ?? this.safetyAdvisories,
      ringBufferSampleCount:
          ringBufferSampleCount ?? this.ringBufferSampleCount,
      ringBufferFrozen: ringBufferFrozen ?? this.ringBufferFrozen,
      backgroundSessionActive:
          backgroundSessionActive ?? this.backgroundSessionActive,
      liveActivityActive: liveActivityActive ?? this.liveActivityActive,
      liveActivityError: liveActivityError ?? this.liveActivityError,
      androidSdkInt: androidSdkInt ?? this.androidSdkInt,
      androidBatteryUnrestricted:
          androidBatteryUnrestricted ?? this.androidBatteryUnrestricted,
      appInForeground: appInForeground ?? this.appInForeground,
      navigationTabActive: navigationTabActive ?? this.navigationTabActive,
      lifecycle: lifecycle ?? this.lifecycle,
      powerMode: powerMode ?? this.powerMode,
      locationSession: locationSession ?? this.locationSession,
      locationAccessStatus: locationAccessStatus ?? this.locationAccessStatus,
      activeRide: clearActiveRide ? null : (activeRide ?? this.activeRide),
      savingRide: savingRide ?? this.savingRide,
      rideHistory: rideHistory ?? this.rideHistory,
      alertHistory: alertHistory ?? this.alertHistory,
      parkingSpots: parkingSpots ?? this.parkingSpots,
      bannerToast: clearToast ? null : (bannerToast ?? this.bannerToast),
      syncDataRevision: syncDataRevision ?? this.syncDataRevision,
      syncSettingsRevision: syncSettingsRevision ?? this.syncSettingsRevision,
    );
  }
}

final bleServiceProvider = Provider<BleService>((ref) {
  final svc = BleService();
  ref.onDispose(svc.dispose);
  return svc;
});

final sensorDataServiceProvider = Provider<SensorDataService>((ref) {
  final svc = SensorDataService();
  ref.onDispose(svc.dispose);
  return svc;
});

final googleMapsServiceProvider = Provider<GoogleMapsService>((ref) {
  return GoogleMapsService();
});

final navigationServiceProvider = Provider<NavigationService>((ref) {
  final svc = NavigationService(mapsService: ref.read(googleMapsServiceProvider));
  ref.onDispose(svc.dispose);
  return svc;
});

final alertServiceProvider = Provider<AlertService>((ref) => AlertService());

final localDbServiceProvider = Provider<LocalDatabaseService>((ref) {
  final db = LocalDatabaseService();
  ref.onDispose(db.close);
  return db;
});

final deviceManagerProvider = Provider<DeviceManager>((ref) => DeviceManager());

final nativeSessionBridgeProvider = Provider<NativeSessionBridge>((ref) {
  final bridge = NativeSessionBridge();
  ref.onDispose(bridge.dispose);
  return bridge;
});

final helmetAppProvider =
    NotifierProvider<HelmetAppController, HelmetAppState>(
  HelmetAppController.new,
);

/// 跨模組主控制器 (V4)：整合 BLE v4、GPS 品質管理、事件環形緩衝、背景保活、Live Activities 與停車記憶
class HelmetAppController extends Notifier<HelmetAppState> {
  HelmetAppController({LocationSessionManager? location})
      : _location = location ?? LocationSessionManager();

  final List<StreamSubscription<dynamic>> _subs = [];
  final LocationSessionManager _location;
  int _tab = 0;
  bool _dashboardMirrorVisible = false;
  bool _focusRidingActive = false;
  Timer? _gpsWatchdog;
  Future<void>? _sessionTransition;
  bool _sessionDirty = false;
  SmartOled? _smart;
  bool _smartWriting = false;
  bool _disposed = false;
  ({bool location, bool bluetooth})? _nativeIntent;
  DateTime? _lastPositionAt;
  DateTime? _navStartedAt;
  DateTime? _lastActiveFixProbeAt;
  DateTime? _lastLocationStreamRecoveryAt;
  DateTime? _helmetRecoveryStartedAt;
  bool _helmetUsable = false;
  Future<void> _pendingRideCheckpoint = Future<void>.value();
  ActiveRideSession? _queuedRideCheckpoint;
  final List<
    ({
      int rideStartedAtMs,
      List<GeoPoint> points,
      Set<int> segmentStarts,
      bool preserveFirstSegmentStart,
      Map<String, dynamic> draftPayload,
    })
  > _pendingTrackChunks = [];
  bool _writingRideCheckpoint = false;
  bool _changingDemoMode = false;
  int _locationModeGeneration = 0;
  (int, HelmetAlarmState)? _lastAlarmNotified;
  final GpsQualityManager _gpsQuality = GpsQualityManager();
  final EventRingBufferService _eventRing = EventRingBufferService();

  HelmetAlarmState? _lastAlarmState;
  bool _wasBleConnected = false;
  String? _lastPrimaryDeviceId;
  final Set<String> _onlineDeviceIds = {};
  final Map<String, HelmetAlarmState> _secondaryLastAlarm = {};
  bool _bootstrapped = false;
  DateTime? _lastDraftCheckpointAt;
  double? _lastSpeedKmh;
  DateTime? _lastSpeedAt;
  DateTime? _lastSpeedSampleAt;
  ActiveGpsSource? _lastSpeedSource;
  DateTime? _lastHarshEventAt;

  BleService get _ble => ref.read(bleServiceProvider);
  SensorDataService get _sensor => ref.read(sensorDataServiceProvider);
  NavigationService get _nav => ref.read(navigationServiceProvider);
  AlertService get _alert => ref.read(alertServiceProvider);
  LocalDatabaseService get _db => ref.read(localDbServiceProvider);
  DeviceManager get _deviceMgr => ref.read(deviceManagerProvider);
  NativeSessionBridge get _nativeBridge => ref.read(nativeSessionBridgeProvider);

  /// 決定是否應啟用螢幕常亮（導航中或專注騎乘頁任一開啟時保持常亮，兩者皆結束才釋放）
  static bool shouldKeepScreenOn({
    required bool navigating,
    required bool focusRidingActive,
  }) => navigating || focusRidingActive;

  void _syncKeepScreenOn() {
    if (_disposed) return;
    final enabled = shouldKeepScreenOn(
      navigating: state.navigation.isNavigating,
      focusRidingActive: _focusRidingActive,
    );
    unawaited(_nativeBridge.setKeepScreenOn(enabled));
  }

  void setFocusRidingActive(bool active) {
    if (_focusRidingActive == active) return;
    _focusRidingActive = active;
    _syncKeepScreenOn();
  }

  /// 處理來自 macOS 右上角系統選單列（NSStatusItem）的快捷操作
  void handleMacMenuAction(String action) {
    if (_disposed) return;
    switch (action) {
      case 'cycleMapEngine':
        ref.read(mapProvider.notifier).cycleEngine();
      case 'scanHelmet':
        unawaited(startBleScan(autoConnect: true));
      case 'dismissAlarm':
        unawaited(sendHelmetCommand(BleConstants.cmdDismiss, 0));
    }
  }

  /// 同步 macOS 視窗副標題、系統選單列摘要、Dock 警報徽章與防 App Nap 斷言（具去重機制）
  void _syncMacDesktopStatus() {
    if (_disposed || !Platform.isMacOS) return;
    final primaryAlarm = state.telemetry?.alarmState;
    final primaryUrgent =
        primaryAlarm == HelmetAlarmState.countdown ||
        primaryAlarm == HelmetAlarmState.alarm;
    final sec = state.secondaryUrgentAlarm;
    final isUrgent = primaryUrgent || sec != null;

    final count = state.connectedHelmetCount;
    final bleSummary = state.isDemoMode
        ? 'Demo 模擬'
        : count >= 2
        ? '已連 $count 台 · ${state.ble.deviceName ?? "安全帽"}'
        : state.isLiveConnected
        ? '${state.ble.deviceName ?? "安全帽"} 已連線'
        : state.ble.state.labelZh;

    final nav = state.navigation;
    final String navSummary;
    if (primaryUrgent) {
      navSummary = primaryAlarm == HelmetAlarmState.countdown
          ? '警報倒數 ${state.telemetry?.secondsLeft ?? 0} 秒'
          : '安全帽警報鳴響中';
    } else if (sec != null) {
      navSummary = '${sec.deviceName} ${sec.state.labelZh}';
    } else if (nav.isNavigating) {
      navSummary = nav.isRerouting
          ? '導航中 · 重新規劃'
          : '導航中 · ${nav.nextManeuver.labelZh} ${GeoUtils.formatDistance(nav.distanceToNextTurnMeters)}';
    } else if (state.activeRide != null) {
      navSummary = '騎乘錄製中';
    } else {
      navSummary = '待命監控';
    }

    final subtitleParts = <String>[
      if (isUrgent)
        navSummary
      else ...[
        bleSummary,
        if (nav.isNavigating || state.activeRide != null) navSummary,
      ],
    ];
    final isLiveSessionActive =
        !state.isDemoMode &&
        (state.isLiveConnected ||
            nav.isNavigating ||
            state.activeRide != null);

    unawaited(
      _nativeBridge.updateMacDesktopStatus(
        subtitle: subtitleParts.join(' · '),
        bleSummary: bleSummary,
        navSummary: navSummary,
        isUrgentAlarm: isUrgent,
        isLiveSessionActive: isLiveSessionActive,
      ),
    );
  }

  Future<bool> moveAppToBackground() => _nativeBridge.moveToBackground();

  Future<void> _refreshAndroidBatteryStatus() async {
    if (_disposed || !Platform.isAndroid) return;
    final unrestricted = await _nativeBridge.refreshBatteryOptimizationStatus();
    if (_disposed || unrestricted == null) return;
    if (state.androidBatteryUnrestricted != unrestricted) {
      state = state.copyWith(androidBatteryUnrestricted: unrestricted);
    }
  }

  Future<void> openAndroidBatterySettings() async {
    if (!Platform.isAndroid) return;
    final opened = await _nativeBridge.openBatteryOptimizationSettings();
    if (!_disposed && !opened) {
      state = state.copyWith(bannerToast: '無法開啟系統電池設定，請至手機設定調整');
    }
  }

  @override
  HelmetAppState build() {
    final nativeBridge = _nativeBridge;
    ref.listen(mapProvider.select((s) => s.showOledPreview), (_, _) => _syncPower());
    ref.onDispose(() {
      _disposed = true;
      _focusRidingActive = false;
      nativeBridge.setMacMenuActionHandler(null);
      unawaited(nativeBridge.setKeepScreenOn(false));
      _gpsWatchdog?.cancel();
      for (final sub in _subs) {
        unawaited(sub.cancel());
      }
      unawaited(_location.dispose());
    });

    if (!_bootstrapped) {
      _bootstrapped = true;
      Future<void>.microtask(_bootstrap);
    }
    final lifecycle = WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    return HelmetAppState(
      lifecycle: lifecycle,
      appInForeground: lifecycle == AppLifecycleState.resumed,
    );
  }

  Future<void> _bootstrap() async {
    if (_disposed) return;
    // 設定與原生能力互不相依。桌面通知授權不阻擋啟動。
    final alertsReady = _alert.init();
    if (Platform.isMacOS) unawaited(alertsReady);
    final (loadedSettings, _, _) = await (
      _deviceMgr.load(),
      _nativeBridge.init(),
      Platform.isMacOS ? Future<void>.value() : alertsReady,
    ).wait;
    if (_disposed) return;
    _nativeBridge.setMacMenuActionHandler(handleMacMenuAction);
    if (DeviceManager.nativeMapsSdkConfigured) {
      ref.read(mapProvider.notifier).refreshNativeMapsAvailability();
    }
    if (Platform.isMacOS) {
      unawaited(
        _nativeBridge.setMacWindowAppearance(loadedSettings.themeMode.name),
      );
    }
    state = state.copyWith(
      settings: loadedSettings,
      androidSdkInt: _nativeBridge.androidSdkInt,
      androidBatteryUnrestricted: _nativeBridge.ignoringBatteryOptimizations,
    );

    _ble.onAuthTokenGranted = (deviceId, token) async {
      await _deviceMgr.saveDeviceAuthToken(deviceId, token);
      if (_disposed) return;
      final updated = Map<String, int>.from(state.settings.deviceAuthTokens)
        ..[deviceId] = token;
      state = state.copyWith(
        settings: state.settings.copyWith(deviceAuthTokens: updated),
      );
    };

    await _ble.init(
      savedDeviceId: loadedSettings.lastDeviceId,
      savedDeviceIds: loadedSettings.savedDeviceIds,
      savedDeviceNames: loadedSettings.savedDeviceNames,
      autoReconnect: loadedSettings.autoReconnect,
      savedDeviceTokens: loadedSettings.deviceAuthTokens,
      androidSdkInt: _nativeBridge.androidSdkInt,
    );

    if (_disposed) return;
    _subs.add(_ble.diagnosticsStream.listen((diag) {
      final justDisconnected = _wasBleConnected && !diag.isConnected;
      final justConnected = !_wasBleConnected && diag.isConnected;
      final primaryChanged =
          diag.isConnected &&
          diag.primaryDeviceId != null &&
          diag.primaryDeviceId != _lastPrimaryDeviceId;
      _wasBleConnected = diag.isConnected;
      _lastPrimaryDeviceId = diag.isConnected ? diag.primaryDeviceId : null;

      if (!state.isDemoMode && (primaryChanged || justDisconnected)) {
        setSmartOled(false);
      }
      state = state.copyWith(ble: diag);
      if (justConnected && diag.deviceId != null) {
        unawaited(
          _persistRememberedDevice(
            diag.deviceId!,
            diag.deviceName ?? BleConstants.deviceNamePrefix,
          ),
        );
      }

      if (primaryChanged && !state.isDemoMode) {
        _lastAlarmState = null;
        _lastAlarmNotified = null;
        state = state.copyWith(clearOledFrame: true);
      }

      if (justConnected) {
        unawaited(_reconcileLocationAndSession());
        if (!state.isDemoMode &&
            state.navigation.isNavigating &&
            !state.navigation.guidancePaused) {
          unawaited(_nav.repushCurrentToBle(sendNavToHelmetOrDemo));
        }
      } else if (justDisconnected) {
        // 所有 BLE 設備皆已斷線時：若設定啟用自動停車記憶、目前靜止且座標新鮮非跳點，自動保存最後有效停車點
        if (state.settings.autoSaveParkingSpot &&
            !state.gpsState.isStale &&
            !state.gpsState.rejectedJump) {
          final spd = state.gpsState.speedKmh ?? state.telemetry?.speedKmh ?? 0.0;
          if (spd <= 5.0 && state.gpsState.location != null) {
            unawaited(saveParkingSpot(
              note: '安全帽斷線自動記憶',
              isAutoSaved: true,
              silentToast: true,
            ));
          }
        }
        if (!state.isDemoMode) {
          _lastAlarmState = null;
          _lastAlarmNotified = null;
          _secondaryLastAlarm.clear();
          _eventRing.reset();
          state = state.copyWith(
            clearTelemetry: true,
            clearOledFrame: true,
            clearSecondaryUrgentAlarm: true,
          );
          _refreshGps();
          _nav.markBleDisconnected();
        }
        unawaited(_reconcileLocationAndSession());
      } else if (diag.isDataStale && state.gpsState.source == ActiveGpsSource.helmetNeo6m) {
        _refreshGps();
      }
      _syncMacDesktopStatus();
    }));

    _subs.add(_ble.connectedDevicesStream.listen((devices) {
      if (_disposed) return;
      final onlineNow = <String>{};
      var newlyJoinedDevice = false;
      for (final dev in devices) {
        if (dev.isConnected) {
          onlineNow.add(dev.id);
          if (!_onlineDeviceIds.contains(dev.id)) {
            newlyJoinedDevice = true;
            unawaited(_persistRememberedDevice(dev.id, dev.name));
          }
        }
      }
      _onlineDeviceIds
        ..clear()
        ..addAll(onlineNow);
      if (newlyJoinedDevice &&
          !state.isDemoMode &&
          state.navigation.isNavigating &&
          !state.navigation.guidancePaused) {
        unawaited(_nav.repushCurrentToBle(sendNavToHelmetOrDemo));
      }
      _secondaryLastAlarm.removeWhere((id, _) => !onlineNow.contains(id));

      SecondaryHelmetAlarm? nextSecondary = state.secondaryUrgentAlarm;
      var clearSecondary = false;
      if (nextSecondary != null) {
        final match = _findConnectedDevice(devices, nextSecondary.deviceId);
        if (match == null || !match.isConnected || match.isPrimary) {
          clearSecondary = true;
          nextSecondary = _findFallbackSecondaryAlarm(devices);
        }
      }

      state = state.copyWith(
        connectedHelmets: devices,
        secondaryUrgentAlarm: nextSecondary,
        clearSecondaryUrgentAlarm: clearSecondary && nextSecondary == null,
      );
      _syncMacDesktopStatus();
    }));

    _subs.add(_ble.deviceTelemetryStream.listen((event) {
      if (_disposed || state.isDemoMode) return;
      final primaryId = _ble.primaryDeviceId;
      if (primaryId == null || event.deviceId == primaryId) return;
      unawaited(_handleSecondaryTelemetry(event));
    }));

    _subs.add(_ble.discoveredDevicesStream.listen((devices) {
      state = state.copyWith(discoveredHelmets: devices);
    }));

    _subs.add(_ble.logStream.listen(_appendLog));

    _subs.add(_ble.ackEventStream.listen((ack) {
      if (ack.status == BleAckStatus.eventRecorded) {
        final alarm = HelmetAlarmState.fromCode(ack.cmdCode);
        if (!state.isDemoMode && (alarm == HelmetAlarmState.countdown ||
            alarm == HelmetAlarmState.alarm)) {
          unawaited(_notifyAlarmOnce(
            ack.eventId, alarm, alarm == HelmetAlarmState.countdown ? 15 : 0, false));
        }
        _appendLog(
          '安全帽 V4 事件回報 evt#${ack.eventId} (state=${ack.cmdCode}, ring=${ack.ringSampleCount})',
        );
      } else if (!ack.isSuccess) {
        _appendLog('指令 #${ack.ackSeq} 遭拒：${ack.status.labelZh}');
      }
    }));

    _subs.add(_ble.telemetryStream.listen((t) {
      _sensor.ingestHardwareTelemetry(t);
    }));

    _subs.add(_ble.oledFrameStream.listen((frame) {
      if (_wantsMirror) _sensor.ingestHardwareOledFrame(frame);
    }));

    _subs.add(_sensor.telemetryStream.listen(_onTelemetryUpdated));

    _subs.add(_sensor.oledFrameStream.listen((frame) {
      if (frame.isDemo == state.isDemoMode && _wantsMirror) {
        state = state.copyWith(oledFrame: frame);
      }
    }));

    _subs.add(_nav.snapshotStream.listen((snap) {
      final wasNavigating = state.navigation.isNavigating;
      final pausedChanged = state.navigation.guidancePaused != snap.guidancePaused;
      state = state.copyWith(
        navigation: snap,
        safetyAdvisories: _evaluateSafetyAdvisories(nav: snap),
      );
      if (wasNavigating != snap.isNavigating) {
        _lastPositionAt = null;
        _syncKeepScreenOn();
        unawaited(_reconcileLocationAndSession());
      } else if (snap.isNavigating) {
        unawaited(_syncNativeSessionOverlay(force: pausedChanged));
      }
      _syncMacDesktopStatus();
    }));

    if (!loadedSettings.demoMode && _nativeBridge.restoredCentralIds.isNotEmpty) {
      unawaited(_ble.handleIosRestoredPeripherals(_nativeBridge.restoredCentralIds));
    }

    // 載入本機 SQLite 歷史紀錄、停車位置與未完成騎乘自動恢復檢查點
    try {
      final (draft, rides, alerts, spots) = await (
        _db.loadActiveRideDraft(),
        _db.getRides(),
        _db.getAlertEvents(),
        _db.getParkingSpots(),
      ).wait;
      if (_disposed) return;
      ActiveRideSession? recoveredRide;
      if (draft != null && state.activeRide == null) {
        try {
          var parsed = ActiveRideSession.fromDraftJson(draft);
          if (parsed.flushedPointCount > 0) {
            final actualFlushed = await _db.countActiveRideTrackChunkPoints(
              parsed.startedAt.millisecondsSinceEpoch,
            );
            if (actualFlushed != parsed.flushedPointCount) {
              parsed = parsed.copyWith(flushedPointCount: actualFlushed);
            }
          }
          recoveredRide = parsed;
        } catch (_) {
          _appendLog('騎乘草稿格式無法讀取');
        }
      }
      if (_disposed) return;
      state = state.copyWith(
        rideHistory: rides,
        alertHistory: alerts,
        parkingSpots: spots,
        activeRide: state.activeRide ?? recoveredRide,
        bannerToast: recoveredRide != null && state.activeRide == null
            ? '已自動恢復上次未結束的騎乘紀錄（${GeoUtils.formatDistance(recoveredRide.distanceMeters)}）'
            : null,
      );
      if (recoveredRide != null) _syncPower();
    } catch (e) {
      if (_disposed) return;
      _appendLog('本機資料庫初始化略過: $e');
    }

    if (loadedSettings.demoMode) {
      _sensor.startDemoMode();
    }

    // 啟動時依實際導航／頁面狀態按需管理定位與動態島（未導航且未在導航頁時絕不佔用定位與動態島）
    state = state.copyWith(initialized: true);
    _syncMacDesktopStatus();
    unawaited(_reconcileLocationAndSession());
  }

  Future<void> _onTelemetryUpdated(HelmetTelemetry t) async {
    if (t.isDemo != state.isDemoMode) return;
    final now = t.receivedAt;

    // 1. 寫入 App 端事件前後 15 秒環形緩衝區
    if (t.imuValid && t.accelX != null && t.accelY != null && t.accelZ != null) {
      final justFroze = _eventRing.push(SensorSamplePoint(
        timestamp: now,
        ax: t.accelX!,
        ay: t.accelY!,
        az: t.accelZ!,
        roll: t.rollDeg ?? 0.0,
        pitch: t.pitchDeg ?? 0.0,
        speedKmh: t.speedKmh,
        alarmState: t.alarmState,
        impactDetected: t.impactDetected,
      ));
      if (justFroze) {
        unawaited(_persistFrozenEventSnapshot(t));
      }
    }

    // 2. 偵測異常狀態轉換 -> 啟動事件後 5 秒緩衝擷取、推播通知與寫入 SQLite
    final lastAlarm = _lastAlarmState;
    final urgent = t.alarmState == HelmetAlarmState.countdown ||
        t.alarmState == HelmetAlarmState.alarm;
    if ((lastAlarm != null || urgent) && lastAlarm != t.alarmState) {
      unawaited(_handleAlarmTransition(lastAlarm ?? HelmetAlarmState.armed, t));
    }
    _lastAlarmState = t.alarmState;

    // 3. GPS 品質判定、防跳點過濾與多來源智慧切換
    final resolvedGps = _gpsQuality.resolve(
      isDemoMode: state.isDemoMode,
      telemetry: t,
      phoneFix: state.phoneFix,
      allowPhoneFallback: _allowPhoneFix,
      preference: state.settings.gpsSourcePreference,
      now: now,
      phoneFixMaxAge: _phoneFixMaxAge,
    );

    var ride = state.activeRide;
    if (!state.savingRide && ride != null && ride.isDemo == t.isDemo) {
      final fixAt = resolvedGps.source == ActiveGpsSource.phoneFallback
          ? state.phoneFix?.timestamp
          : now;
      if (fixAt != null) {
        ride = _recordRideSample(ride, resolvedGps, fixAt, telemetry: t);
        ride = _flushRideTrackIfNeeded(ride);
        _checkpointRide(ride);
      }
    }

    // 5. 評估道路安全提醒（完全基於真實感測與幾何曲率，絕不虛構速限）
    final advisories = _evaluateSafetyAdvisories(
      telemetry: t,
      gpsState: resolvedGps,
      ride: ride,
      now: now,
    );

    state = state.copyWith(
      telemetry: t,
      gpsState: resolvedGps,
      sensorHistory: _sensor.history,
      measuredHz: _sensor.measuredHz,
      activeRide: ride,
      safetyAdvisories: advisories,
      ringBufferSampleCount: _eventRing.length,
      ringBufferFrozen: _eventRing.isFrozen,
    );

    if (state.smartOled) unawaited(_updateSmartOled(t));
    if (lastAlarm != t.alarmState) _syncPower();
    if (lastAlarm != t.alarmState ||
        t.alarmState == HelmetAlarmState.countdown) {
      _syncMacDesktopStatus();
    }
    _reconcileHelmetGps(now);
    _advanceNavigation(resolvedGps);

    // 7. 節流更新 Android 持續通知與 iOS Live Activities
    if (state.backgroundSessionActive || state.liveActivityActive) {
      unawaited(_syncNativeSessionOverlay(force: false));
    }
  }

  Future<void> _persistRememberedDevice(String id, String name) async {
    await _deviceMgr.saveLastDevice(id, name);
    if (_disposed) return;
    final cleanId = id.trim();
    if (cleanId.isEmpty) return;
    final cleanName = name.trim().isNotEmpty
        ? name.trim()
        : BleConstants.deviceNamePrefix;
    final nextIds = [
      cleanId,
      ...state.settings.savedDeviceIds.where((item) => item != cleanId),
    ].take(6).toList();
    final nextNames = Map<String, String>.from(state.settings.savedDeviceNames)
      ..[cleanId] = cleanName;
    state = state.copyWith(
      settings: state.settings.copyWith(
        lastDeviceId: cleanId,
        lastDeviceName: cleanName,
        savedDeviceIds: nextIds,
        savedDeviceNames: nextNames,
      ),
    );
  }

  SecondaryHelmetAlarm? _findFallbackSecondaryAlarm(
    List<BleConnectedDevice> devices, {
    String? excludeDeviceId,
  }) {
    for (final dev in devices) {
      if (!dev.isConnected || dev.isPrimary || dev.id == excludeDeviceId) {
        continue;
      }
      final tele = dev.lastTelemetry;
      if (tele != null &&
          (tele.alarmState == HelmetAlarmState.countdown ||
              tele.alarmState == HelmetAlarmState.alarm)) {
        return SecondaryHelmetAlarm(
          deviceId: dev.id,
          deviceName: dev.name,
          state: tele.alarmState,
          secondsLeft: tele.secondsLeft,
          eventId: tele.activeEventId,
        );
      }
    }
    return null;
  }

  Future<void> _handleSecondaryTelemetry(DeviceTelemetryEvent event) async {
    if (_disposed || state.isDemoMode) return;
    final t = event.telemetry;
    final alarm = t.alarmState;
    final prev = _secondaryLastAlarm[event.deviceId];
    _secondaryLastAlarm[event.deviceId] = alarm;

    final urgent =
        alarm == HelmetAlarmState.countdown || alarm == HelmetAlarmState.alarm;
    if (urgent) {
      final nextSec = SecondaryHelmetAlarm(
        deviceId: event.deviceId,
        deviceName: event.deviceName,
        state: alarm,
        secondsLeft: t.secondsLeft,
        eventId: t.activeEventId,
      );
      if (state.secondaryUrgentAlarm != nextSec) {
        state = state.copyWith(secondaryUrgentAlarm: nextSec);
        _syncPower();
        _syncMacDesktopStatus();
      }
      if (prev != alarm) {
        await _alert.notifyAlarmTransition(
          state: alarm,
          secondsLeft: t.secondsLeft,
          isDemo: false,
        );
        final loc = state.gpsState.location;
        final rec = AlertEventRecord(
          eventId: t.activeEventId,
          timestamp: t.receivedAt,
          eventType: alarm == HelmetAlarmState.alarm
              ? 'ALARM_TRIGGERED'
              : 'TILT_COUNTDOWN',
          detail: alarm == HelmetAlarmState.alarm
              ? '[副設備 ${event.deviceName}] 安全帽蜂鳴器與警示燈進入鳴響狀態（evt#${t.activeEventId}）'
              : '[副設備 ${event.deviceName}] 異常傾倒進入倒數 ${t.secondsLeft} 秒（evt#${t.activeEventId}）',
          latitude: loc?.lat,
          longitude: loc?.lng,
          rollDeg: t.rollDeg,
          pitchDeg: t.pitchDeg,
          isDemo: false,
        );
        try {
          await _db.insertAlertEvent(rec);
          final alerts = await _db.getAlertEvents();
          if (!_disposed) state = state.copyWith(alertHistory: alerts);
        } catch (_) {}
        unawaited(_syncNativeSessionOverlay(force: true));
      }
      return;
    }

    if (state.secondaryUrgentAlarm?.deviceId == event.deviceId) {
      final fallback = _findFallbackSecondaryAlarm(
        state.connectedHelmets,
        excludeDeviceId: event.deviceId,
      );
      state = state.copyWith(
        secondaryUrgentAlarm: fallback,
        clearSecondaryUrgentAlarm: fallback == null,
      );
      _syncPower();
      _syncMacDesktopStatus();
      unawaited(_syncNativeSessionOverlay(force: true));
    }
  }

  Future<void> _notifyAlarmOnce(
    int eventId, HelmetAlarmState alarm, int seconds, bool demo,
  ) async {
    final key = (eventId, alarm);
    if (eventId != 0 && _lastAlarmNotified == key) return;
    _lastAlarmNotified = key;
    await _alert.notifyAlarmTransition(state: alarm, secondsLeft: seconds, isDemo: demo);
  }

  Future<void> _handleAlarmTransition(
    HelmetAlarmState previous,
    HelmetTelemetry current,
  ) async {
    String eventType = 'STATE_CHANGE';
    String detail = '${previous.labelZh} -> ${current.alarmState.labelZh}';
    int reasonMask = 0;
    if (current.impactDetected) reasonMask |= BleConstants.reasonImpactPeak;
    if (current.freefallDetected) reasonMask |= BleConstants.reasonFreefall;
    if (current.stationary) reasonMask |= BleConstants.reasonStationary;
    if (current.speedDropDetected) reasonMask |= BleConstants.reasonSpeedDrop;

    if (current.alarmState == HelmetAlarmState.countdown) {
      eventType = 'TILT_COUNTDOWN';
      detail =
          '多條件異常偵測進入 15 秒靜音倒數（evt#${current.activeEventId}；非交通事故自動判定，請手動確認）';
      _eventRing.triggerEventCapture(current.activeEventId);
      await _notifyAlarmOnce(current.activeEventId, current.alarmState,
        current.secondsLeft, current.isDemo);
      if (!_disposed && !state.savingRide && state.activeRide?.isDemo == current.isDemo) {
        state = state.copyWith(
          activeRide: state.activeRide!.copyWith(
            alertCount: state.activeRide!.alertCount + 1,
          ),
        );
      }
    } else if (current.alarmState == HelmetAlarmState.alarm) {
      eventType = 'ALARM_TRIGGERED';
      detail = '15 秒內未解除，安全帽蜂鳴器與警示燈進入鳴響狀態（evt#${current.activeEventId}）';
      await _notifyAlarmOnce(current.activeEventId, current.alarmState, 0, current.isDemo);
    } else if (current.alarmState == HelmetAlarmState.waitRecovery) {
      eventType = 'CANCELLED';
      detail = '已手動解除倒數／靜音警報，等待安全帽扶正直立 3 秒復歸';
      _eventRing.releaseFreeze();
    } else if (previous == HelmetAlarmState.waitRecovery &&
        current.alarmState == HelmetAlarmState.armed) {
      eventType = 'RECOVERED';
      detail = '安全帽已直立 3 秒並恢復待命監控';
      _eventRing.releaseFreeze();
    } else if (current.alarmState == HelmetAlarmState.preTrigger) {
      return; // 短暫預觀察不污染事件紀錄列表
    }

    if (_disposed) return;
    final loc = state.isDemoMode == current.isDemo ? state.gpsState.location : null;
    final rec = AlertEventRecord(
      eventId: current.activeEventId,
      reasonMask: reasonMask,
      timestamp: current.receivedAt,
      eventType: eventType,
      detail: detail,
      latitude: loc?.lat,
      longitude: loc?.lng,
      rollDeg: current.rollDeg,
      pitchDeg: current.pitchDeg,
      isDemo: current.isDemo,
      telemetrySnapshotJson: current.alarmState == HelmetAlarmState.countdown
          ? _eventRing.exportSnapshotJson()
          : null,
    );

    try {
      await _db.insertAlertEvent(rec);
      final alerts = await _db.getAlertEvents();
      if (!_disposed) state = state.copyWith(alertHistory: alerts);
    } catch (_) {}
    unawaited(_syncNativeSessionOverlay(force: true));
  }

  Future<void> _persistFrozenEventSnapshot(HelmetTelemetry t) async {
    final summary = _eventRing.computeSummary();
    final loc = state.gpsState.location;
    final rec = AlertEventRecord(
      eventId: _eventRing.capturedEventId,
      timestamp: DateTime.now(),
      eventType: 'EVENT_BUFFER_FROZEN',
      detail:
          '已凍結異常事件前後 15 秒環形緩衝快照（${_eventRing.length} 筆，峰值 ${summary.maxImpactG.toStringAsFixed(2)}g，最大傾角 ${summary.maxAbsRollDeg.toStringAsFixed(1)}°）',
      latitude: loc?.lat,
      longitude: loc?.lng,
      rollDeg: t.rollDeg,
      pitchDeg: t.pitchDeg,
      isDemo: t.isDemo,
      telemetrySnapshotJson: _eventRing.exportSnapshotJson(),
    );
    try {
      await _db.insertAlertEvent(rec);
      final alerts = await _db.getAlertEvents();
      if (!_disposed) state = state.copyWith(alertHistory: alerts);
    } catch (_) {}
  }

  // ==================== 原生背景保活、Live Activities 與按需定位協調 ====================

  /// 單一真相來源：嚴格控制定位與動態島，確保未導航且未打開 App／不在導航頁時零佔用
  bool get _wantsMirror => state.appInForeground &&
      (state.activeRide != null || (_tab == 0 && _dashboardMirrorVisible) ||
          (_tab == 1 && ref.read(mapProvider).showOledPreview));

  void _syncPower() {
    if (_disposed) return;
    final alarm = state.telemetry?.alarmState;
    final policy = PowerModeManager.resolve(
      lifecycle: state.lifecycle,
      navigating: state.navigation.isNavigating,
      recording: state.activeRide != null,
      sensorsVisible: _tab == 2,
      dashboardVisible: _tab == 0,
      mirrorVisible: _wantsMirror,
      urgent:
          alarm == HelmetAlarmState.countdown ||
          alarm == HelmetAlarmState.alarm ||
          state.secondaryUrgentAlarm != null,
    );
    if (state.powerMode != policy.mode) state = state.copyWith(powerMode: policy.mode);
    _ble.setLinkPolicy(policy);
  }

  void setDashboardMirrorVisible(bool visible) {
    if (_dashboardMirrorVisible == visible) return;
    _dashboardMirrorVisible = visible;
    _syncPower();
  }

  void setSelectedTab(int tab) {
    _tab = tab;
    setNavigationTabVisible(tab == 1);
    _syncPower();
  }

  void setNavigationTabVisible(bool visible) {
    if (state.navigationTabActive == visible) return;
    state = state.copyWith(navigationTabActive: visible);
    unawaited(_reconcileLocationAndSession());
  }

  bool get _allowPhoneFix => state.settings.usePhoneGpsFallback ||
      state.navigation.isNavigating ||
      (state.appInForeground && state.navigationTabActive);

  /// 導航期間定位保活不設時間上限（只要未手動結束導航，絕不因時間經過而自動失效或暫停）
  static const Duration unlimitedNavFixMaxAge = Duration(days: 3650);

  /// 動態決定手機／Mac 定位新鮮度視窗：
  /// - 導航進行中（全平台）：無時間限制（unlimitedNavFixMaxAge），收到新座標即時更新，未收新座標時持續保留導航
  /// - macOS 非導航：CoreLocation 採 Wi-Fi 掃描定位（每 300 秒週期），給 10 分鐘視窗
  /// - 行動端騎乘錄製（非導航）：靜止 60 秒／行駛中 15 秒
  /// - 地圖瀏覽：20 秒
  @visibleForTesting
  static Duration computePhoneFixMaxAge({
    required LocationSession locationSession,
    required bool navigating,
    required bool recording,
    double? speedKmh,
    DateTime? navStartedAt,
    DateTime? now,
    bool isMacOS = false,
  }) {
    if (navigating) {
      return unlimitedNavFixMaxAge;
    }
    if (isMacOS) {
      return const Duration(minutes: 10);
    }
    final isStationary = speedKmh == null || !speedKmh.isFinite || speedKmh <= 5.0;
    if (recording) {
      return isStationary
          ? const Duration(seconds: 60)
          : const Duration(seconds: 15);
    }
    if (locationSession == LocationSession.map) {
      return const Duration(seconds: 20);
    }
    return const Duration(seconds: 15);
  }

  Duration _effectivePhoneFixMaxAge([DateTime? now]) => computePhoneFixMaxAge(
    locationSession: state.locationSession,
    navigating: state.navigation.isNavigating,
    recording: state.activeRide != null,
    speedKmh:
        state.phoneFix?.speedKmh ??
        state.gpsState.speedKmh ??
        state.telemetry?.speedKmh,
    navStartedAt: _navStartedAt,
    now: now,
    isMacOS: Platform.isMacOS,
  );

  Duration get diagnosticFixAge => _phoneFixMaxAge;

  Duration get _phoneFixMaxAge => _effectivePhoneFixMaxAge();

  Future<void> _probePhoneFixOnce(DateTime now) async {
    if (_disposed ||
        state.isDemoMode ||
        state.locationAccessStatus != LocationAccessStatus.ready) {
      return;
    }
    final lastProbe = _lastActiveFixProbeAt;
    if (lastProbe != null &&
        now.difference(lastProbe) < const Duration(seconds: 6)) {
      return;
    }
    _lastActiveFixProbeAt = now;
    final generation = _locationModeGeneration;
    final pos = await _location.oneFix(mayPrompt: false);
    if (_disposed ||
        state.isDemoMode ||
        generation != _locationModeGeneration ||
        pos == null) {
      return;
    }
    _onPhonePosition(pos, explicit: true);
  }

  /// 使用者點擊「定位到目前位置」或準備導航時，立即請求權限並抓取即時手機定位
  Future<GeoPoint?> requestImmediatePhoneLocation({
    bool switchToLiveIfDemo = false,
  }) async {
    if (_disposed) return null;
    if (state.isDemoMode) {
      if (!switchToLiveIfDemo) {
        return state.gpsState.location;
      }
      await setDemoMode(false);
    }
    final generation = _locationModeGeneration;
    final status = await _location.checkAccessStatus(requestPermission: true);
    if (_disposed ||
        state.isDemoMode ||
        generation != _locationModeGeneration) {
      return null;
    }
    state = state.copyWith(locationAccessStatus: status);
    if (status != LocationAccessStatus.ready) {
      final msg = switch (status) {
        LocationAccessStatus.serviceDisabled => '手機定位服務已關閉，請先開啟系統定位',
        LocationAccessStatus.deniedForever => '定位權限已遭拒絕，請至手機「設定」允許定位',
        LocationAccessStatus.denied => '尚未授予定位權限，請允許 App 使用定位',
        _ => '目前裝置不支援系統定位',
      };
      state = state.copyWith(bannerToast: msg);
      return null;
    }

    unawaited(_reconcileLocationAndSession());
    final pos = await _location.oneFix(mayPrompt: false);
    if (_disposed ||
        state.isDemoMode ||
        generation != _locationModeGeneration) {
      return null;
    }
    if (pos != null) {
      _onPhonePosition(pos, explicit: true);
    }
    final gps = state.gpsState;
    if (gps.rejectedJump || gps.isStale) return null;
    if (gps.source == ActiveGpsSource.phoneFallback &&
        state.phoneFix?.isFreshAt(
              DateTime.now(),
              maxAge: state.navigation.isNavigating
                  ? unlimitedNavFixMaxAge
                  : (Platform.isMacOS
                        ? const Duration(minutes: 10)
                        : const Duration(seconds: 15)),
            ) !=
            true) {
      return null;
    }
    if (gps.source == ActiveGpsSource.helmetNeo6m &&
        (state.ble.isDataStale ||
            state.telemetry?.isExpiredAt(DateTime.now()) != false)) {
      return null;
    }
    return gps.location;
  }

  Future<bool> openLocationSystemSettings() async {
    return _location.openSystemSettings();
  }

  void _reconcileHelmetGps(DateTime now) {
    final (grade, _) = GpsQualityManager.evaluateHelmetQuality(state.telemetry, now);
    final good = !state.isDemoMode && !state.ble.isDataStale &&
        grade.score >= GpsQualityGrade.fair.score;
    if (!good) {
      _helmetRecoveryStartedAt = null;
    } else {
      _helmetRecoveryStartedAt ??= now;
    }
    final usable = good && (state.activeRide == null ||
        now.difference(_helmetRecoveryStartedAt!) >= const Duration(seconds: 4));
    if (usable != _helmetUsable) {
      _helmetUsable = usable;
      if (state.activeRide != null && !state.navigation.isNavigating) {
        unawaited(_reconcileLocationAndSession());
      }
    }
  }

  /// 統一重算道路安全主動提醒（支援純手機導航／錄製與安全帽連線雙場景，並避免待機無活動時誤報 GPS 偏弱）
  List<RoadSafetyAdvisory> _evaluateSafetyAdvisories({
    bool? enabled,
    HelmetTelemetry? telemetry,
    ResolvedGpsState? gpsState,
    NavigationSnapshot? nav,
    ActiveRideSession? ride,
    bool clearRide = false,
    DateTime? now,
  }) {
    final effEnabled = enabled ?? state.settings.roadSafetyAdvisorEnabled;
    final effTelemetry = telemetry ?? state.telemetry;
    final effGps = gpsState ?? state.gpsState;
    final effNav = nav ?? state.navigation;
    final effRide = clearRide ? null : (ride ?? state.activeRide);
    final ts = now ?? DateTime.now();
    final rideDur = effRide != null ? ts.difference(effRide.startedAt) : null;
    final activeSession = effNav.isNavigating ||
        effRide != null ||
        state.isLiveConnected ||
        state.isDemoMode;
    return RoadSafetyAdvisor.evaluate(
      enabled: effEnabled,
      telemetry: effTelemetry,
      gpsState: effGps,
      nav: effNav,
      activeRideDuration: rideDur,
      bleDataStale: !state.isDemoMode && state.ble.isConnected && state.ble.isDataStale,
      isActiveSession: activeSession,
    );
  }

  void _refreshGps() {
    if (_disposed || state.isDemoMode) return;
    final now = DateTime.now();
    final maxAge = _effectivePhoneFixMaxAge(now);
    final resolved = _gpsQuality.resolve(
      isDemoMode: false,
      telemetry: state.ble.isDataStale ? null : state.telemetry,
      phoneFix: state.phoneFix,
      allowPhoneFallback: _allowPhoneFix,
      preference: state.settings.gpsSourcePreference,
      now: now,
      phoneFixMaxAge: maxAge,
    );
    final advisories = _evaluateSafetyAdvisories(gpsState: resolved, now: now);
    if (resolved.location == null ||
        state.gpsState.source != resolved.source ||
        state.gpsState.quality != resolved.quality ||
        state.safetyAdvisories.length != advisories.length) {
      state = state.copyWith(gpsState: resolved, safetyAdvisories: advisories);
    }
    _reconcileHelmetGps(now);

    if (state.navigation.isNavigating) {
      // 1. 若導航中底層手機定位串流意外終止且權限就緒，自動重啟串流，防止永久卡在「等待定位」
      if (_location.active == LocationSession.off &&
          state.locationAccessStatus == LocationAccessStatus.ready) {
        final lastRec = _lastLocationStreamRecoveryAt;
        if (lastRec == null ||
            now.difference(lastRec) >= const Duration(seconds: 4)) {
          _lastLocationStreamRecoveryAt = now;
          unawaited(_reconcileLocationAndSession());
        }
      }

      final hasUsableFix =
          resolved.location != null &&
          resolved.quality.score >= GpsQualityGrade.poor.score;

      // 2. 若目前無可用定位／暫停中，或距上次手機／Mac 定位已達主動探活門檻，背景補抓單次即時座標
      final phoneAge = state.phoneFix != null
          ? now.difference(state.phoneFix!.freshnessTimestamp)
          : null;
      final probeAfter = Platform.isMacOS
          ? const Duration(seconds: 60)
          : const Duration(seconds: 8);
      if (!hasUsableFix ||
          state.navigation.guidancePaused ||
          (resolved.source == ActiveGpsSource.phoneFallback &&
              phoneAge != null &&
              phoneAge >= probeAfter)) {
        unawaited(_probePhoneFixOnce(now));
      }

      // 3. 無時間限制導航：絕不因定位暫時未更新而自動暫停或清空導航；
      //    有可用定位且曾處於暫停時立刻恢復，並每 3 秒持續送出 BLE 導航心跳保活所有已連線安全帽 OLED。
      if (hasUsableFix && state.navigation.guidancePaused) {
        _advanceNavigation(resolved);
      } else if (!state.navigation.guidancePaused && state.isLiveConnected) {
        unawaited(_nav.pushHeartbeatIfNeeded(sendNavToHelmetOrDemo, now: now));
      }
    }
  }

  void _advanceNavigation(ResolvedGpsState gps) {
    if (!state.navigation.isNavigating) return;
    final location = gps.location;
    // 無時間限制導航：暫時無有效座標時單純保留現有導航狀態等待下筆定位，不主動切入暫停失效
    if (location == null || gps.quality.score < GpsQualityGrade.poor.score) {
      return;
    }
    if (gps.rejectedJump) return;
    final now = DateTime.now();
    final previous = _lastPositionAt;
    if (previous != null && now.difference(previous) < const Duration(milliseconds: 900)) return;
    _lastPositionAt = now;
    unawaited(_nav.updatePosition(
      currentPos: location,
      speedKmh: gps.speedKmh ?? 0,
      headingDeg: gps.headingDeg,
      googleApiKey: state.settings.googleApiKey,
      travelMode: state.settings.routeTravelMode,
      avoidHighways: state.settings.avoidHighwaysForTwoWheeler,
      allowDemoFallback: state.isDemoMode,
      onSendBleNav: sendNavToHelmetOrDemo,
    ));
  }

  void _onPhonePosition(Position position, {bool explicit = false}) {
    if (_disposed || state.isDemoMode) return;
    final now = DateTime.now();
    final lastFix = state.phoneFix;
    final rawAge = now.difference(position.timestamp);
    // 導航期間不設定位時間上限（無時間限制導航）；非導航時仍阻擋陳年舊快取
    if (!state.navigation.isNavigating) {
      final maxRawAge = Platform.isMacOS
          ? const Duration(minutes: 10)
          : const Duration(seconds: 35);
      if (rawAge > maxRawAge || rawAge < const Duration(seconds: -5)) {
        return;
      }
    }

    final incomingPt = GeoPoint(position.latitude, position.longitude);
    if (lastFix != null && !position.timestamp.isAfter(lastFix.timestamp)) {
      // 系統於停紅燈／靜止時常回報相同 timestamp 的位置確認；
      // 不重複寫入騎乘軌跡，但刷新 receivedAt 保活避免導航 6 秒內無故失效。
      if ((state.navigation.isNavigating ||
              state.locationSession == LocationSession.map) &&
          GeoUtils.distanceMeters(lastFix.location, incomingPt) <= 35.0) {
        final refreshed = lastFix.copyWithReceivedAt(now);
        final maxAge = _effectivePhoneFixMaxAge(now);
        final resolved = _gpsQuality.resolve(
          isDemoMode: false,
          telemetry: state.ble.isDataStale ? null : state.telemetry,
          phoneFix: refreshed,
          allowPhoneFallback: explicit || _allowPhoneFix,
          preference: state.settings.gpsSourcePreference,
          now: now,
          phoneFixMaxAge: maxAge,
        );
        state = state.copyWith(
          phoneFix: refreshed,
          gpsState: resolved,
          locationAccessStatus: LocationAccessStatus.ready,
        );
        if (state.navigation.isNavigating && state.navigation.guidancePaused) {
          _advanceNavigation(resolved);
        }
      }
      return;
    }

    // 保留真實硬體 timestamp（供騎乘去重與速度差計算），並在合理新鮮度內記錄收訊時刻 receivedAt，
    // 避免 Android / macOS 系統快取時間戳微幅落後數秒即觸發假性逾時。
    final fix = PhoneGpsFix(
      location: incomingPt,
      accuracyMeters: position.accuracy,
      speedKmh: position.speed.isFinite && position.speed >= 0
          ? position.speed * 3.6
          : null,
      headingDeg: position.heading.isFinite && position.heading >= 0
          ? position.heading
          : null,
      timestamp: position.timestamp,
      receivedAt: now,
    );
    final maxAge = explicit
        ? const Duration(seconds: 15)
        : _effectivePhoneFixMaxAge(now);
    final (grade, _) = GpsQualityManager.evaluatePhoneQuality(
      fix,
      now,
      maxAge: maxAge,
    );
    if (grade == GpsQualityGrade.invalid) return;
    final resolved = _gpsQuality.resolve(
      isDemoMode: false,
      telemetry: state.ble.isDataStale ? null : state.telemetry,
      phoneFix: fix,
      allowPhoneFallback: explicit || _allowPhoneFix,
      preference: state.settings.gpsSourcePreference,
      now: now,
      phoneFixMaxAge: maxAge,
    );
    if ((Platform.isAndroid || Platform.isIOS) &&
        resolved.source == ActiveGpsSource.phoneFallback &&
        !resolved.isStale &&
        !resolved.rejectedJump &&
        fix.speedKmh != null &&
        position.speedAccuracy.isFinite &&
        position.speedAccuracy >= 0 &&
        (fix.speedKmh! > 0 || position.speedAccuracy > 0) &&
        now.difference(fix.timestamp).abs() <= const Duration(seconds: 2)) {
      unawaited(_ble.syncHudDisplay(speedKmh: fix.speedKmh));
    }
    final ride = state.activeRide;
    ActiveRideSession? updatedRide = ride;
    if (!state.savingRide && ride != null && !ride.isDemo &&
        resolved.source == ActiveGpsSource.phoneFallback) {
      final next = _flushRideTrackIfNeeded(
        _recordRideSample(ride, resolved, fix.timestamp),
      );
      updatedRide = next;
      _checkpointRide(next);
    }
    state = state.copyWith(
      phoneFix: fix,
      gpsState: resolved,
      locationAccessStatus: LocationAccessStatus.ready,
      activeRide: updatedRide,
      safetyAdvisories: _evaluateSafetyAdvisories(
        gpsState: resolved,
        ride: updatedRide,
        now: now,
      ),
    );
    _advanceNavigation(resolved);
  }

  Future<void> _reconcileLocationAndSession() {
    if (_disposed || !state.initialized) return Future.value();
    _syncPower();
    _sessionDirty = true;
    return _sessionTransition ??= Future<void>.microtask(() async {
      while (_sessionDirty && !_disposed) {
        _sessionDirty = false;
        final navigating = state.navigation.isNavigating && !state.isDemoMode;
        final foreground = state.appInForeground;
        final recording = state.activeRide?.isDemo == false && !state.isDemoMode;
        final location = LocationSessionManager.choose(
          demo: state.isDemoMode,
          foreground: foreground,
          mapVisible: state.navigationTabActive,
          navigating: navigating,
          recording: recording,
          phoneFallback: state.settings.usePhoneGpsFallback,
          helmetUsable: _helmetUsable,
        );
        if (navigating || recording || location == LocationSession.map) {
          _gpsWatchdog ??= Timer.periodic(const Duration(seconds: 1), (_) => _refreshGps());
        } else {
          _gpsWatchdog?.cancel();
          _gpsWatchdog = null;
        }
        await _location.reconcile(location, foreground: foreground,
          onPosition: _onPhonePosition,
          onError: (_) {
            _appendLog('手機定位串流發生錯誤');
            if (!_disposed && _location.active == LocationSession.off) {
              // 若非刻意關閉定位（例如導航或錄製中串流意外中斷），保留最近一次有效座標並交由 watchdog 自動重啟串流
              final intentionallyOff = location == LocationSession.off;
              state = state.copyWith(
                locationSession: LocationSession.off,
                clearPhoneFix: intentionallyOff,
              );
              _refreshGps();
            }
          });
        if (_disposed) return;
        if (_sessionDirty) continue;
        final clearOnIntendedOff =
            location == LocationSession.off && _location.active == LocationSession.off;
        if (state.locationSession != _location.active ||
            state.locationAccessStatus != _location.accessStatus ||
            (clearOnIntendedOff && state.phoneFix != null)) {
          state = state.copyWith(
            locationSession: _location.active,
            locationAccessStatus: _location.accessStatus,
            clearPhoneFix: clearOnIntendedOff,
          );
          if (clearOnIntendedOff) _refreshGps();
        }

        final androidLocation = Platform.isAndroid &&
            ((recording && state.settings.usePhoneGpsFallback) ||
                _location.active == LocationSession.navigation ||
                _location.active == LocationSession.rideBackup);
        final androidBle = Platform.isAndroid && state.ble.isConnected && !state.isDemoMode;
        final enabled = state.settings.backgroundSessionEnabled;
        final wantSession = enabled && (navigating || androidLocation || androidBle);
        final intent = (location: androidLocation, bluetooth: androidBle);
        if (!wantSession) {
          if (_nativeIntent != null) await _nativeBridge.stopBackgroundSession();
          _nativeIntent = null;
        } else if (foreground &&
            (_nativeIntent != intent || !_nativeBridge.isForegroundRunning)) {
          await _ensureBackgroundSessionRunning(androidLocation, androidBle);
          _nativeIntent = intent;
        }
        if (_disposed) return;
        state = state.copyWith(
          backgroundSessionActive: _nativeBridge.isForegroundRunning,
          liveActivityActive: _nativeBridge.isLiveActivityActive,
          liveActivityError: _nativeBridge.lastLiveActivityError,
        );
      }
    }).whenComplete(() => _sessionTransition = null);
  }

  String _overlayBleStatus() => state.connectedHelmetCount >= 2
      ? '已連 ${state.connectedHelmetCount} 台安全帽'
      : state.ble.state.labelZh;

  String _overlayAlarmState() {
    final primary = state.telemetry?.alarmState;
    if (primary == HelmetAlarmState.countdown ||
        primary == HelmetAlarmState.alarm) {
      return primary!.labelZh;
    }
    final sec = state.secondaryUrgentAlarm;
    if (sec != null) {
      return '${sec.deviceName} ${sec.state.labelZh}';
    }
    return primary?.labelZh ?? '待命監控';
  }

  Future<void> _ensureBackgroundSessionRunning(bool androidLocation, bool androidBle) async {
    final nav = state.navigation;
    await _nativeBridge.startBackgroundSession(
      title: '智慧安全帽 HUD',
      subtitle: state.gpsState.qualityDetail,
      speedKmh: state.gpsState.speedKmh ?? state.telemetry?.speedKmh,
      bleStatus: _overlayBleStatus(),
      navInstruction: _overlayInstruction(nav),
      turnDistance: _overlayDistance(nav),
      alarmState: _overlayAlarmState(),
      isNavigating: nav.isNavigating,
      locationRequired: androidLocation,
      bluetoothRequired: androidBle,
    );
  }

  String _overlayInstruction(NavigationSnapshot nav) => !nav.isNavigating
      ? ''
      : nav.isRerouting
          ? '重新規劃中'
          : nav.guidancePaused
              ? '導航暫停'
              : nav.nextManeuver.labelZh;

  String _overlayDistance(NavigationSnapshot nav) =>
      nav.isNavigating && !nav.guidancePaused && !nav.isRerouting
          ? GeoUtils.formatDistance(nav.distanceToNextTurnMeters)
          : '';

  Future<void> _syncNativeSessionOverlay({required bool force}) async {
    final nav = state.navigation;
    await _nativeBridge.updateSession(
      title: '智慧安全帽 HUD',
      subtitle: state.gpsState.qualityDetail,
      speedKmh: state.gpsState.speedKmh ?? state.telemetry?.speedKmh,
      bleStatus: _overlayBleStatus(),
      navInstruction: _overlayInstruction(nav),
      turnDistance: _overlayDistance(nav),
      alarmState: _overlayAlarmState(),
      isNavigating: nav.isNavigating,
      force: force,
    );
  }

  Future<void> toggleBackgroundSession(bool enabled) async {
    await _deviceMgr.saveBackgroundSessionEnabled(enabled);
    state = state.copyWith(
      settings: state.settings.copyWith(backgroundSessionEnabled: enabled),
      bannerToast: enabled ? '已啟用背景服務偏好' : '已關閉背景服務偏好',
    );
    await _reconcileLocationAndSession();
  }

  void setLifecycle(AppLifecycleState lifecycle) {
    if (state.lifecycle == lifecycle) return;
    final wasForeground = state.appInForeground;
    final foreground = lifecycle == AppLifecycleState.resumed;
    state = state.copyWith(lifecycle: lifecycle, appInForeground: foreground);
    if (!foreground && wasForeground &&
        (state.navigation.isNavigating || state.activeRide != null || state.isLiveConnected)) {
      if (!state.isDemoMode) unawaited(_nativeBridge.requestShortBackgroundWindow());
      if (!state.savingRide && state.activeRide != null) {
        _checkpointRide(state.activeRide!, force: true);
      }
    }
    if (foreground) {
      if (Platform.isAndroid) {
        unawaited(_refreshAndroidBatteryStatus());
      }
      if (!state.isDemoMode) {
        _refreshGps();
        unawaited(_ble.onAppResumed());
        if (state.navigation.isNavigating && !state.navigation.guidancePaused) {
          unawaited(_nav.repushCurrentToBle(sendNavToHelmetOrDemo));
        }
      }
    }
    unawaited(_reconcileLocationAndSession());
  }

  void onMacWake() {
    if (_disposed || state.isDemoMode) return;
    _refreshGps();
    unawaited(_ble.onAppResumed());
    unawaited(_reconcileLocationAndSession());
  }

  void onAppPaused() => setLifecycle(AppLifecycleState.paused);
  void onAppResumed() => setLifecycle(AppLifecycleState.resumed);

  Future<bool> setDemoMode(bool enabled) async {
    if (_changingDemoMode || !state.initialized) return false;
    if (state.isDemoMode == enabled) return true;
    if (state.activeRide case final ride? when ride.isDemo != enabled) {
      state = state.copyWith(bannerToast: '請先結束並儲存騎乘，再切換資料來源');
      return false;
    }
    _changingDemoMode = true;
    _locationModeGeneration++;
    try {
      await _switchDemoMode(enabled);
      return true;
    } finally {
      _changingDemoMode = false;
    }
  }

  Future<void> _switchDemoMode(bool enabled) async {
    setSmartOled(false);
    await _deviceMgr.saveDemoMode(enabled);
    if (state.navigation.isNavigating) {
      await _nav.stopNavigation(onClearOled: () async {
        if (state.isDemoMode) {
          _sensor.clearDemoNav();
        } else {
          await _ble.sendCommand(BleConstants.cmdNavClear);
        }
      });
    }
    final nextSettings = state.settings.copyWith(demoMode: enabled);
    _gpsQuality.resetFilter();
    _eventRing.reset();
    if (enabled) {
      await _ble.disconnect(manual: true);
      _lastAlarmState = null;
      _secondaryLastAlarm.clear();
      _sensor.startDemoMode();
      state = state.copyWith(
        settings: nextSettings,
        clearTelemetry: true,
        clearOledFrame: true,
        clearPhoneFix: true,
        clearSecondaryUrgentAlarm: true,
        gpsState: const HelmetAppState().gpsState,
        bannerToast: '已切換至 Demo',
      );
    } else {
      _sensor.stopDemoMode();
      _lastAlarmState = null;
      _secondaryLastAlarm.clear();
      state = state.copyWith(
        settings: nextSettings,
        clearTelemetry: true,
        clearOledFrame: true,
        clearPhoneFix: true,
        clearSecondaryUrgentAlarm: true,
        gpsState: const HelmetAppState().gpsState,
        sensorHistory: const [],
        safetyAdvisories: const [],
        measuredHz: 0,
        bannerToast: '已切換至實體模式',
      );
    }
    _syncMacDesktopStatus();
    unawaited(_reconcileLocationAndSession());
  }

  Future<void> startBleScan({bool autoConnect = false}) async {
    if (state.isDemoMode && !await setDemoMode(false)) return;
    await _ble.startScan(autoConnectMatched: autoConnect);
  }

  Future<void> connectHelmet(DiscoveredHelmet helmet) async {
    if (state.isDemoMode && !await setDemoMode(false)) return;
    await _ble.connectToDevice(helmet);
  }

  Future<void> disconnectHelmet() async {
    await _ble.disconnect(manual: true);
    if (state.activeRide == null && !state.navigation.isNavigating) {
      await _nativeBridge.stopBackgroundSession();
      state = state.copyWith(
        backgroundSessionActive: false,
        liveActivityActive: false,
      );
    }
  }

  /// 只中斷指定單台安全帽設備，其餘已連線設備維持連線
  Future<void> disconnectHelmetById(String deviceId) async {
    await _ble.disconnectDevice(deviceId, manual: true);
    if (_ble.connectedDevices.every((d) => !d.isConnected) &&
        state.activeRide == null &&
        !state.navigation.isNavigating) {
      await _nativeBridge.stopBackgroundSession();
      state = state.copyWith(
        backgroundSessionActive: false,
        liveActivityActive: false,
      );
    }
  }

  BleConnectedDevice? _findConnectedDevice(
    List<BleConnectedDevice> devices,
    String deviceId,
  ) {
    for (final dev in devices) {
      if (dev.id == deviceId) return dev;
    }
    return null;
  }

  /// 切換主設備（儀表、感測、OLED 鏡像聚焦至指定設備）
  void setPrimaryHelmet(String deviceId) {
    final target = _findConnectedDevice(state.connectedHelmets, deviceId);
    final ok = _ble.setPrimaryDevice(deviceId);
    if (ok && target != null) {
      state = state.copyWith(
        clearSecondaryUrgentAlarm:
            state.secondaryUrgentAlarm?.deviceId == deviceId,
        bannerToast: '已將「${target.name}」設為主安全帽',
      );
      _syncMacDesktopStatus();
    }
  }

  void setBroadcastCommandsToAll(bool enabled) {
    state = state.copyWith(broadcastCommandsToAll: enabled);
  }

  Future<void> reconnectHelmet() async {
    if (state.isDemoMode && !await setDemoMode(false)) return;
    await _ble.reconnectAllSavedDevices();
  }

  void setSmartOled(bool enabled) {
    if (state.smartOled == enabled || (enabled && !state.isLinkActive)) return;
    _smart = enabled ? SmartOled() : null;
    state = state.copyWith(smartOled: enabled);
  }

  Future<void> _updateSmartOled(HelmetTelemetry t) async {
    final policy = _smart;
    if (policy == null || _smartWriting) return;
    final demo = state.isDemoMode;
    final primary = state.ble.primaryDeviceId;
    final gps = state.gpsState;
    final oldPhoneSpeed =
        gps.source == ActiveGpsSource.phoneFallback &&
        (state.phoneFix == null ||
            t.receivedAt.difference(state.phoneFix!.timestamp).abs() >
                const Duration(seconds: 3));
    final target = policy.observe(
      now: t.receivedAt,
      current: t.oledMode,
      speed: gps.isStale || gps.rejectedJump || oldPhoneSpeed
          ? null
          : gps.speedKmh,
      clockAvailable: (demo || t.supportsExtendedOledModes) && t.gpsTimeValid,
      blocked:
          !t.oledOk ||
          t.alarmState != HelmetAlarmState.armed ||
          state.secondaryUrgentAlarm != null ||
          t.navActive ||
          state.navigation.isNavigating ||
          _changingDemoMode ||
          (!demo &&
              (!state.isLiveConnected ||
                  primary == null ||
                  state.ble.isDataStale ||
                  t.isExpiredAt(DateTime.now()) ||
                  (t.protocolVersion >= 4 && !state.ble.authAuthorized))),
    );
    if (target == null) return;
    if (demo) {
      _sensor.applyDemoCommand(BleConstants.cmdSetOledMode, target.code);
      return;
    }
    if (primary == null) return;
    _smartWriting = true;
    var ok = false;
    try {
      ok = await _ble.sendCommand(
        BleConstants.cmdSetOledMode,
        target.code,
        primary,
        false,
      );
    } catch (_) {
      ok = false;
    } finally {
      _smartWriting = false;
    }
    if (!_disposed && !ok && identical(policy, _smart)) {
      setSmartOled(false);
      state = state.copyWith(bannerToast: '智慧顯示已暫停，請確認安全帽連線');
    }
  }

  Future<void> sendHelmetCommand(
    int cmd, [
    int arg = 0,
    String? deviceId,
    bool? broadcastAll,
  ]) async {
    if (cmd == BleConstants.cmdSetOledMode &&
        (deviceId == null || deviceId == state.ble.primaryDeviceId)) {
      setSmartOled(false);
    }
    if (state.isDemoMode) {
      _sensor.applyDemoCommand(cmd, arg);
      if (cmd == BleConstants.cmdCalibrateImu) {
        state = state.copyWith(bannerToast: 'Demo 校正中 · 1.5 秒');
      }
      return;
    }
    final shouldBroadcast = broadcastAll ?? state.broadcastCommandsToAll;
    final ok = await _ble.sendCommand(cmd, arg, deviceId, shouldBroadcast);
    if (!ok) {
      state = state.copyWith(bannerToast: '指令未確認，請檢查連線');
    } else if (cmd == BleConstants.cmdCalibrateImu) {
      state = state.copyWith(bannerToast: '請水平靜止 1.5 秒');
    }
  }

  void setDemoButtonPressed(bool pressed) {
    if (state.isDemoMode) {
      _sensor.setDemoButtonPressed(pressed);
    }
  }

  // ==================== 導航橋接（供 RoutingProvider 呼叫） ====================
  Future<bool> sendNavToHelmetOrDemo(NavInstructionPayload payload) async {
    if (state.isDemoMode) {
      _sensor.applyDemoNavInstruction(payload);
      return true;
    }
    if (payload.navState == HelmetNavState.linkLostExpired) {
      return _ble.sendCommand(BleConstants.cmdNavClear);
    }
    return _ble.sendNavigationInstruction(payload);
  }

  void notifyNavigationChanged(NavRoute route) {
    final now = DateTime.now();
    _navStartedAt = now;
    _lastActiveFixProbeAt = null;
    _lastLocationStreamRecoveryAt = null;
    unawaited(_reconcileLocationAndSession());
    if (!state.isDemoMode) {
      unawaited(_probePhoneFixOnce(now));
    }
    state = state.copyWith(
      bannerToast: route.complianceMode.shortLabelZh,
    );
  }

  void notifyNavigationStopped() {
    _navStartedAt = null;
    _lastActiveFixProbeAt = null;
    _lastLocationStreamRecoveryAt = null;
    state = state.copyWith(
      bannerToast: '已結束導航',
    );
    unawaited(_reconcileLocationAndSession());
  }

  // ==================== 騎乘紀錄 (SQLite + 中斷復原 + 停車記憶) ====================
  ActiveRideSession _recordRideSample(
    ActiveRideSession ride,
    ResolvedGpsState gps,
    DateTime fixAt, {
    HelmetTelemetry? telemetry,
  }) {
    if (gps.rejectedJump || gps.isStale || fixAt.isBefore(ride.startedAt)) {
      return ride;
    }
    final point = gps.location;

    final speed =
        gps.speedKmh ??
        (gps.source != ActiveGpsSource.phoneFallback &&
                telemetry?.gpsSpeedValid == true
            ? telemetry?.speedKmh
            : null);
    final validSpeed =
        speed != null &&
        speed.isFinite &&
        speed >= 0 &&
        speed <= GpsQualityManager.maxPlausibleSpeedKmh;
    if (point != null) {
      final linked =
          ride.isDemo || (state.isLiveConnected && !state.ble.isDataStale);
      final t = telemetry ?? state.telemetry;
      final frame = state.oledFrame;
      ride = ride.recordPosition(
        RideFix.capture(
          point,
          elapsedMs: fixAt.difference(ride.startedAt).inMilliseconds,
          source: gps.source.name,
          at: fixAt,
          speed: validSpeed ? speed : null,
          telemetry: linked && t?.isDemo == ride.isDemo ? t : null,
          mirror:
              linked &&
                  frame != null &&
                  frame.isDemo == ride.isDemo &&
                  frame.receivedAt.isAfter(ride.startedAt)
              ? frame
              : null,
        ),
        fixAt,
      );
    }
    if (!validSpeed) return ride;

    var harshAccel = ride.harshAccelCount;
    var harshBrake = ride.harshBrakeCount;
    final lastSample = _lastSpeedSampleAt;
    if (lastSample == null || fixAt.isAfter(lastSample)) {
      _lastSpeedSampleAt = fixAt;
      final lastAt = _lastSpeedAt;
      final switchedSource = _lastSpeedSource != gps.source;
      final dt = lastAt == null
          ? 0.0
          : fixAt.difference(lastAt).inMilliseconds / 1000.0;
      if (!switchedSource && dt >= 0.4 && dt <= 2.5) {
        final acceleration = (speed - _lastSpeedKmh!) / 3.6 / dt;
        final lastHarsh = _lastHarshEventAt;
        if (lastHarsh == null || fixAt.difference(lastHarsh).inSeconds >= 4) {
          if (acceleration >= 3.2) {
            harshAccel++;
            _lastHarshEventAt = fixAt;
          } else if (acceleration <= -3.8) {
            harshBrake++;
            _lastHarshEventAt = fixAt;
          }
        }
      }
      if (switchedSource || lastAt == null || dt >= 0.4) {
        _lastSpeedSource = gps.source;
        _lastSpeedKmh = speed;
        _lastSpeedAt = fixAt;
      }

      ride = ride.copyWith(
        speedSum: ride.speedSum + speed,
        speedSamples: ride.speedSamples + 1,
        maxSpeedKmh: speed > ride.maxSpeedKmh ? speed : ride.maxSpeedKmh,
        harshAccelCount: harshAccel,
        harshBrakeCount: harshBrake,
      );
    }

    final roll = telemetry?.rollDeg;
    if (speed < 8 || telemetry?.imuValid != true || roll == null) return ride;
    if (-roll > ride.maxLeftLeanDeg) return ride.copyWith(maxLeftLeanDeg: -roll);
    if (roll > ride.maxRightLeanDeg) return ride.copyWith(maxRightLeanDeg: roll);
    return ride;
  }

  ActiveRideSession _flushRideTrackIfNeeded(ActiveRideSession ride) {
    final split = ride.extractFlushChunk();
    if (split == null) return ride;
    _lastDraftCheckpointAt = DateTime.now();
    _pendingTrackChunks.add((
      rideStartedAtMs: ride.startedAt.millisecondsSinceEpoch,
      points: split.chunkPoints,
      segmentStarts: split.chunkSegmentStarts,
      preserveFirstSegmentStart: split.preserveFirstSegmentStart,
      draftPayload: split.trimmed.toDraftJson(),
    ));
    _drainRidePersistenceQueue();
    return split.trimmed;
  }

  void _checkpointRide(ActiveRideSession ride, {bool force = false}) {
    final now = DateTime.now();
    final lastAt = _lastDraftCheckpointAt;
    if (!force && lastAt != null && now.difference(lastAt).inSeconds < 10) {
      return;
    }
    _lastDraftCheckpointAt = now;
    _queuedRideCheckpoint = ride;
    _drainRidePersistenceQueue();
  }

  void _drainRidePersistenceQueue() {
    if (_writingRideCheckpoint) return;
    _writingRideCheckpoint = true;
    final db = _db;
    _pendingRideCheckpoint = _pendingRideCheckpoint.then((_) async {
      try {
        while (_pendingTrackChunks.isNotEmpty || _queuedRideCheckpoint != null) {
          if (_pendingTrackChunks.isNotEmpty) {
            final chunk = _pendingTrackChunks.removeAt(0);
            try {
              await db.appendActiveRideTrackChunkAndSaveDraft(
                rideStartedAtMs: chunk.rideStartedAtMs,
                chunkPoints: chunk.points,
                chunkSegmentStarts: chunk.segmentStarts,
                preserveFirstSegmentStart: chunk.preserveFirstSegmentStart,
                draftPayload: chunk.draftPayload,
              );
            } catch (_) {
              if (!_disposed) _appendLog('長途軌跡分段寫入失敗');
            }
            continue;
          }
          final latest = _queuedRideCheckpoint!;
          _queuedRideCheckpoint = null;
          try {
            await db.saveActiveRideDraft(latest.toDraftJson());
          } catch (_) {
            if (!_disposed) _appendLog('騎乘草稿自動儲存失敗');
          }
        }
      } finally {
        _writingRideCheckpoint = false;
      }
    });
  }

  void startRideRecording() {
    if (!state.initialized || state.activeRide != null ||
        state.savingRide || _changingDemoMode) {
      return;
    }
    final ride = ActiveRideSession(
      startedAt: DateTime.now(),
      isDemo: state.isDemoMode,
    );
    _lastSpeedKmh = null;
    _lastSpeedAt = null;
    _lastSpeedSampleAt = null;
    _lastSpeedSource = null;
    _lastHarshEventAt = null;
    _checkpointRide(ride, force: true);
    state = state.copyWith(
      activeRide: ride,
      bannerToast: '已開始記錄騎乘',
    );
    _syncPower();
    _syncMacDesktopStatus();
    unawaited(_reconcileLocationAndSession());
  }

  Future<void> stopAndSaveRideRecording({String? notes}) async {
    final active = state.activeRide;
    if (active == null || state.savingRide || _changingDemoMode) return;
    state = state.copyWith(savingRide: true);
    final end = DateTime.now();
    final gps = state.gpsState;
    final endLocation = state.isDemoMode == active.isDemo &&
            !gps.isStale && !gps.rejectedJump &&
            gps.quality.score >= GpsQualityGrade.fair.score
        ? gps.location
        : null;
    final lastLoc = endLocation ?? active.latestTrackPoint;
    final autoParking = state.settings.autoSaveParkingSpot && endLocation != null
        ? ParkingSpot(
            savedAt: end,
            latitude: endLocation.lat,
            longitude: endLocation.lng,
            sourceLabel: gps.source.labelZh,
            note: '結束騎乘自動記憶',
            isAutoSaved: true,
            isDemo: active.isDemo,
          )
        : null;

    final db = _db;
    try {
      await _pendingRideCheckpoint;
      var fullPoints = active.routePoints;
      var fullSegmentStarts = active.routeSegmentStarts;
      if (active.flushedPointCount > 0) {
        final flushed = await db.loadActiveRideTrackChunks(
          active.startedAt.millisecondsSinceEpoch,
        );
        if (flushed.points.isNotEmpty) {
          final offset = flushed.points.length;
          fullPoints = [...flushed.points, ...active.routePoints];
          fullSegmentStarts = {
            ...flushed.segmentStarts,
            for (final s in active.routeSegmentStarts)
              if (offset + s > 0) offset + s,
          };
        }
      }
      final record = RideRecord(
        startedAt: active.startedAt,
        endedAt: end,
        durationSeconds: end.difference(active.startedAt).inSeconds.clamp(1, 864000),
        distanceMeters: active.distanceMeters,
        avgSpeedKmh: active.avgSpeedKmh,
        maxSpeedKmh: active.maxSpeedKmh,
        alertCount: active.alertCount,
        isDemo: active.isDemo,
        routePoints: fullPoints,
        routeSegmentStarts: fullSegmentStarts,
        notes: notes,
        harshAccelCount: active.harshAccelCount,
        harshBrakeCount: active.harshBrakeCount,
        maxLeftLeanDeg: active.maxLeftLeanDeg,
        maxRightLeanDeg: active.maxRightLeanDeg,
        parkingLat: lastLoc?.lat,
        parkingLng: lastLoc?.lng,
      );
      await db.finishActiveRide(record);
    } catch (_) {
      if (!_disposed) {
        state = state.copyWith(
          savingRide: false,
          bannerToast: '騎乘紀錄儲存失敗，可重試',
        );
      }
      return;
    }
    if (_disposed) return;
    state = state.copyWith(
      clearActiveRide: true,
      savingRide: false,
      safetyAdvisories: _evaluateSafetyAdvisories(clearRide: true),
      bannerToast: '騎乘紀錄已儲存至本機',
    );
    _syncPower();
    _syncMacDesktopStatus();
    unawaited(_reconcileLocationAndSession());
    if (autoParking != null) unawaited(_storeParkingSpot(autoParking, silent: true));
    try {
      final rides = await db.getRides();
      if (!_disposed) {
        state = state.copyWith(
          rideHistory: rides,
          syncDataRevision: state.syncDataRevision + 1,
        );
      }
    } catch (_) {
      if (!_disposed) _appendLog('騎乘紀錄清單更新失敗');
    }
  }

  Future<bool> deleteRideRecord(int id) async {
    try {
      await _db.deleteRide(id);
      if (_disposed) return true;
      state = state.copyWith(
        rideHistory: state.rideHistory.where((ride) => ride.id != id).toList(),
      );
      return true;
    } catch (_) {
      if (!_disposed) state = state.copyWith(bannerToast: '無法刪除騎乘紀錄');
      return false;
    }
  }

  // ==================== 停車位置記憶 ====================
  Future<bool> saveParkingSpot({
    String? note,
    bool isAutoSaved = false,
    bool silentToast = false,
  }) async {
    if (!isAutoSaved) _refreshGps();
    final demo = state.isDemoMode;
    var loc = state.gpsState.location;
    // 若未常駐定位且非 Demo 模式，按下記停車時單次取位即刻釋放，絕不常駐佔用定位
    var source = state.gpsState.source;
    if (!isAutoSaved && !state.isDemoMode && loc == null) {
      final pos = await _location.oneFix();
      if (pos != null &&
          pos.accuracy >= 0 &&
          pos.accuracy <= 150 &&
          DateTime.now().difference(pos.timestamp) <=
              const Duration(seconds: 15)) {
        loc = GeoPoint(pos.latitude, pos.longitude);
        source = ActiveGpsSource.phoneFallback;
      }
    }
    if (_disposed || demo != state.isDemoMode) return false;
    if (loc == null) {
      if (!silentToast) {
        state = state.copyWith(bannerToast: '尚未定位，請稍後記停車');
      }
      return false;
    }

    final spot = ParkingSpot(
      savedAt: DateTime.now(),
      latitude: loc.lat,
      longitude: loc.lng,
      sourceLabel: source.labelZh,
      note: note,
      isAutoSaved: isAutoSaved,
      isDemo: demo,
    );
    return _storeParkingSpot(spot, silent: silentToast);
  }

  /// 支援於地圖長按選點直接標記停車位置
  Future<bool> saveParkingSpotAt(
    GeoPoint point, {
    String? note,
    bool silentToast = false,
  }) async {
    final spot = ParkingSpot(
      savedAt: DateTime.now(),
      latitude: point.lat,
      longitude: point.lng,
      sourceLabel: '地圖選點',
      note: note ?? '地圖長按標記停車',
      isAutoSaved: false,
      isDemo: state.isDemoMode,
    );
    return _storeParkingSpot(spot, silent: silentToast);
  }

  Future<bool> _storeParkingSpot(ParkingSpot spot, {required bool silent}) async {
    final db = _db;
    try {
      await db.insertParkingSpot(spot);
      final spots = await db.getParkingSpots();
      if (!_disposed) {
        state = state.copyWith(
          parkingSpots: spots,
          syncDataRevision: state.syncDataRevision + 1,
          bannerToast: silent ? null : '已記錄停車位置',
        );
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> deleteParkingSpot(int id) async {
    await _db.deleteParkingSpot(id);
    final spots = await _db.getParkingSpots();
    state = state.copyWith(parkingSpots: spots);
  }

  // ==================== 安全位置確認分享 ====================
  String buildEmergencySharePreview() {
    final loc = state.gpsState.location;
    return _alert.buildLocationShareMessage(
      contact: state.settings.emergencyContact,
      lat: loc?.lat,
      lng: loc?.lng,
      isHelmetGps: state.gpsState.source == ActiveGpsSource.helmetNeo6m,
      isDemo: state.isDemoMode,
    );
  }

  Future<void> shareLocationConfirmed({bool viaSms = false}) async {
    final msg = buildEmergencySharePreview();
    if (viaSms && state.settings.emergencyContact.phone.trim().isNotEmpty) {
      await _alert.openSmsComposerAfterUserConfirm(
        phoneNumber: state.settings.emergencyContact.phone,
        message: msg,
      );
    } else {
      await _alert.shareLocationAfterUserConfirm(msg);
    }

    final loc = state.gpsState.location;
    try {
      await _db.insertAlertEvent(AlertEventRecord(
        timestamp: DateTime.now(),
        eventType: 'LOCATION_SHARED',
        detail: viaSms
            ? '使用者確認後開啟簡訊分享位置給 ${state.settings.emergencyContact.name}'
            : '使用者確認後透過系統分享目前位置',
        latitude: loc?.lat,
        longitude: loc?.lng,
        isDemo: state.isDemoMode,
      ));
      final alerts = await _db.getAlertEvents();
      if (!_disposed) state = state.copyWith(alertHistory: alerts);
    } catch (_) {}
  }

  // ==================== 設定管理 ====================
  Future<void> setThemeMode(ThemeMode mode) async {
    await _deviceMgr.saveThemeMode(mode);
    if (Platform.isMacOS) {
      unawaited(_nativeBridge.setMacWindowAppearance(mode.name));
    }
    state = state.copyWith(
      settings: state.settings.copyWith(themeMode: mode),
      syncSettingsRevision: state.syncSettingsRevision + 1,
    );
  }

  Future<void> setAutoReconnect(bool enabled) async {
    await _deviceMgr.saveAutoReconnect(enabled);
    _ble.setAutoReconnect(enabled);
    state = state.copyWith(
      settings: state.settings.copyWith(autoReconnect: enabled),
    );
  }

  Future<void> setUsePhoneGpsFallback(bool enabled) async {
    await _deviceMgr.saveUsePhoneGpsFallback(enabled);
    state = state.copyWith(
      settings: state.settings.copyWith(usePhoneGpsFallback: enabled),
    );
    await _reconcileLocationAndSession();
  }

  Future<void> setGpsSourcePreference(GpsSourcePreference pref) async {
    await _deviceMgr.saveGpsSourcePreference(pref);
    state = state.copyWith(
      settings: state.settings.copyWith(gpsSourcePreference: pref),
      syncSettingsRevision: state.syncSettingsRevision + 1,
      bannerToast: '定位來源已切換為：${pref.labelZh}',
    );
    _refreshGps();
    unawaited(_reconcileLocationAndSession());
  }

  Future<void> setRoadSafetyAdvisorEnabled(bool enabled) async {
    await _deviceMgr.saveRoadSafetyAdvisorEnabled(enabled);
    state = state.copyWith(
      settings: state.settings.copyWith(roadSafetyAdvisorEnabled: enabled),
      syncSettingsRevision: state.syncSettingsRevision + 1,
      safetyAdvisories: enabled
          ? _evaluateSafetyAdvisories(enabled: true)
          : const [],
    );
  }

  Future<void> setAvoidHighways(bool enabled) async {
    await _deviceMgr.saveAvoidHighways(enabled);
    state = state.copyWith(
      settings: state.settings.copyWith(avoidHighwaysForTwoWheeler: enabled),
      syncSettingsRevision: state.syncSettingsRevision + 1,
    );
  }

  Future<void> setAutoSaveParkingSpot(bool enabled) async {
    await _deviceMgr.saveAutoSaveParkingSpot(enabled);
    state = state.copyWith(
      settings: state.settings.copyWith(autoSaveParkingSpot: enabled),
      syncSettingsRevision: state.syncSettingsRevision + 1,
    );
  }

  Future<void> saveEmergencyContact(EmergencyContact contact) async {
    await _deviceMgr.saveEmergencyContact(contact);
    state = state.copyWith(
      settings: state.settings.copyWith(emergencyContact: contact),
      syncSettingsRevision: state.syncSettingsRevision + 1,
      bannerToast: '已儲存緊急聯絡人設定',
    );
  }

  Future<void> saveGoogleApiKey(String key) async {
    await _deviceMgr.saveGoogleApiKey(key);
    state = state.copyWith(
      settings: state.settings.copyWith(googleApiKey: key.trim()),
      bannerToast: key.trim().isEmpty
          ? '已清除本機 API Key'
          : '已於本機安全儲存 Google API Key',
    );
    ref.read(mapProvider.notifier).refreshNativeMapsAvailability();
  }

  Future<void> setTravelMode(String mode) async {
    await _deviceMgr.saveTravelMode(mode);
    state = state.copyWith(
      settings: state.settings.copyWith(routeTravelMode: mode),
      syncSettingsRevision: state.syncSettingsRevision + 1,
    );
  }

  // ==================== 跨裝置資料同步匯出／增量合併 ====================
  Future<DataSyncBundle> exportDataSyncBundle({
    required int settingsUpdatedAtMs,
  }) async {
    final settings = SyncableSettingsPayload.fromDeviceSettings(
      state.settings,
      updatedAtMs: settingsUpdatedAtMs,
    );
    List<RideRecord> rides = state.rideHistory;
    List<ParkingSpot> spots = state.parkingSpots;
    List<AlertEventRecord> alerts = state.alertHistory;
    try {
      rides = await _db.getRides(limit: 60);
      spots = await _db.getParkingSpots(limit: 20);
      alerts = await _db.getAlertEvents(limit: 60);
    } catch (_) {}
    return DataSyncBundle(
      rides: rides,
      parkingSpots: spots,
      alerts: alerts,
      settings: settings,
    );
  }

  Future<
    ({
      int addedRides,
      int addedParking,
      int addedAlerts,
      bool settingsApplied,
    })
  >
  importDataSyncBundle(
    DataSyncBundle bundle, {
    required bool Function(int remoteUpdatedAtMs) shouldApplySettings,
    required Future<void> Function(int remoteUpdatedAtMs) onSettingsApplied,
  }) async {
    final merged = await _db.mergeSyncedRecords(
      rides: bundle.rides,
      parkingSpots: bundle.parkingSpots,
      alerts: bundle.alerts,
    );
    final (addedRides: addedRides, addedParking: addedParking, addedAlerts: addedAlerts) = merged;
    if (!_disposed && (addedRides > 0 || addedParking > 0 || addedAlerts > 0)) {
      final rides = await _db.getRides();
      final spots = await _db.getParkingSpots();
      final alerts = await _db.getAlertEvents();
      if (!_disposed) {
        state = state.copyWith(
          rideHistory: rides,
          parkingSpots: spots,
          alertHistory: alerts,
        );
      }
    }

    var settingsApplied = false;
    final remoteSettings = bundle.settings;
    if (remoteSettings != null &&
        shouldApplySettings(remoteSettings.updatedAtMs) &&
        !_disposed) {
      final nextTheme = ThemeMode.values.firstWhere(
        (m) => m.name == remoteSettings.themeModeName,
        orElse: () => state.settings.themeMode,
      );
      final nextGpsPref = GpsSourcePreference.fromName(
        remoteSettings.gpsSourcePreferenceName,
      );
      final nextTravel = remoteSettings.routeTravelMode == 'DRIVE'
          ? 'DRIVE'
          : 'TWO_WHEELER';

      await _deviceMgr.saveThemeMode(nextTheme);
      await _deviceMgr.saveTravelMode(nextTravel);
      await _deviceMgr.saveAvoidHighways(
        remoteSettings.avoidHighwaysForTwoWheeler,
      );
      await _deviceMgr.saveGpsSourcePreference(nextGpsPref);
      await _deviceMgr.saveRoadSafetyAdvisorEnabled(
        remoteSettings.roadSafetyAdvisorEnabled,
      );
      await _deviceMgr.saveAutoSaveParkingSpot(
        remoteSettings.autoSaveParkingSpot,
      );
      await _deviceMgr.saveEmergencyContact(remoteSettings.emergencyContact);
      if (Platform.isMacOS) {
        unawaited(_nativeBridge.setMacWindowAppearance(nextTheme.name));
      }
      await onSettingsApplied(remoteSettings.updatedAtMs);
      if (!_disposed) {
        state = state.copyWith(
          settings: state.settings.copyWith(
            themeMode: nextTheme,
            routeTravelMode: nextTravel,
            avoidHighwaysForTwoWheeler:
                remoteSettings.avoidHighwaysForTwoWheeler,
            gpsSourcePreference: nextGpsPref,
            roadSafetyAdvisorEnabled: remoteSettings.roadSafetyAdvisorEnabled,
            autoSaveParkingSpot: remoteSettings.autoSaveParkingSpot,
            emergencyContact: remoteSettings.emergencyContact,
          ),
        );
        _refreshGps();
      }
      settingsApplied = true;
    }

    return (
      addedRides: addedRides,
      addedParking: addedParking,
      addedAlerts: addedAlerts,
      settingsApplied: settingsApplied,
    );
  }

  void showSyncBannerToast(String message) {
    if (_disposed || message.trim().isEmpty) return;
    state = state.copyWith(bannerToast: message);
  }

  void clearToast() {
    state = state.copyWith(clearToast: true);
  }

  void _appendLog(String line) {
    if (_disposed) return;
    final next = [line, ...state.settings.diagnosticLogs];
    if (next.length > 60) next.removeRange(60, next.length);
    state = state.copyWith(
      settings: state.settings.copyWith(diagnosticLogs: next),
    );
  }
}
