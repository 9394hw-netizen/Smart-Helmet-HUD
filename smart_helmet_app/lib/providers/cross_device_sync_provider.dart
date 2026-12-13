import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/ble_constants.dart';
import '../models/helmet_telemetry.dart';
import '../models/nav_models.dart';
import '../services/sync/cross_device_sync_service.dart';
import '../services/sync/sync_protocol.dart';
import 'helmet_app_provider.dart';
import 'routing_provider.dart';

/// 跨裝置即時連動（iOS ↔ Android ↔ macOS）整體狀態
class CrossDeviceSyncState {
  final bool initialized;
  final bool enabled;
  final bool running;
  final bool pausedForBackground;
  final SyncPowerProfile powerProfile;
  final String deviceId;
  final String deviceName;
  final String groupCode;
  final String relayUrl;
  final String lastManualPeer;
  final int? wsPort;
  final List<String> localAddresses;
  final RelayConnectionState relayState;
  final String? relayError;
  final List<SyncPeerSnapshot> peers;
  final DateTime? lastSyncedAt;
  final String? lastSyncSummary;

  const CrossDeviceSyncState({
    this.initialized = false,
    this.enabled = false,
    this.running = false,
    this.pausedForBackground = false,
    this.powerProfile = SyncPowerProfile.foregroundActive,
    this.deviceId = '',
    this.deviceName = '',
    this.groupCode = '',
    this.relayUrl = '',
    this.lastManualPeer = '',
    this.wsPort,
    this.localAddresses = const [],
    this.relayState = RelayConnectionState.disabled,
    this.relayError,
    this.peers = const [],
    this.lastSyncedAt,
    this.lastSyncSummary,
  });

  int get peerCount => peers.length;
  bool get hasPeers => peers.isNotEmpty;

  /// 若有任何夥伴裝置目前處於緊急警報狀態，優先回傳該裝置
  SyncPeerSnapshot? get urgentAlarmPeer {
    for (final p in peers) {
      if (p.isUrgentAlarm) return p;
    }
    return null;
  }

  /// 尋找正在連線實體安全帽的夥伴裝置（可供本機鏡像顯示車速、傾角與安全帽狀態）
  SyncPeerSnapshot? get activeHelmetMirrorPeer {
    for (final p in peers) {
      if (p.bleConnected && !p.isDemoMode) return p;
    }
    return null;
  }

  String get statusLabelZh {
    if (!enabled) return '未啟用';
    if (pausedForBackground) return '背景省電暫停';
    if (urgentAlarmPeer != null) return '夥伴警報中';
    if (peers.isNotEmpty) return '已連動 ${peers.length} 台';
    if (relayState == RelayConnectionState.connected) return '中繼待機中';
    if (running) return '區網搜尋中';
    return '啟動中…';
  }

  CrossDeviceSyncState copyWith({
    bool? initialized,
    bool? enabled,
    bool? running,
    bool? pausedForBackground,
    SyncPowerProfile? powerProfile,
    String? deviceId,
    String? deviceName,
    String? groupCode,
    String? relayUrl,
    String? lastManualPeer,
    int? wsPort,
    bool clearWsPort = false,
    List<String>? localAddresses,
    RelayConnectionState? relayState,
    String? relayError,
    bool clearRelayError = false,
    List<SyncPeerSnapshot>? peers,
    DateTime? lastSyncedAt,
    String? lastSyncSummary,
  }) {
    return CrossDeviceSyncState(
      initialized: initialized ?? this.initialized,
      enabled: enabled ?? this.enabled,
      running: running ?? this.running,
      pausedForBackground: pausedForBackground ?? this.pausedForBackground,
      powerProfile: powerProfile ?? this.powerProfile,
      deviceId: deviceId ?? this.deviceId,
      deviceName: deviceName ?? this.deviceName,
      groupCode: groupCode ?? this.groupCode,
      relayUrl: relayUrl ?? this.relayUrl,
      lastManualPeer: lastManualPeer ?? this.lastManualPeer,
      wsPort: clearWsPort ? null : (wsPort ?? this.wsPort),
      localAddresses: localAddresses ?? this.localAddresses,
      relayState: relayState ?? this.relayState,
      relayError: clearRelayError ? null : (relayError ?? this.relayError),
      peers: peers ?? this.peers,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      lastSyncSummary: lastSyncSummary ?? this.lastSyncSummary,
    );
  }
}

final crossDeviceSyncServiceProvider = Provider<CrossDeviceSyncService>((ref) {
  final svc = CrossDeviceSyncService();
  ref.onDispose(svc.dispose);
  return svc;
});

final crossDeviceSyncProvider =
    NotifierProvider<CrossDeviceSyncController, CrossDeviceSyncState>(
      CrossDeviceSyncController.new,
    );

class CrossDeviceSyncController extends Notifier<CrossDeviceSyncState> {
  static const _kDeviceId = 'sync_device_id';
  static const _kDeviceName = 'sync_device_name';
  static const _kEnabled = 'sync_enabled';
  static const _kGroupCode = 'sync_group_code';
  static const _kRelayUrl = 'sync_relay_url';
  static const _kLastManualPeer = 'sync_last_manual_peer';
  static const _kSettingsUpdatedAtMs = 'sync_settings_updated_at_ms';

  StreamSubscription<SyncIncomingEvent>? _eventSub;
  Timer? _snapshotTimer;
  bool _macSleeping = false;
  bool _bootstrapped = false;
  bool _disposed = false;
  int _settingsUpdatedAtMs = 0;
  int _configurationRevision = 0;
  Future<void> _incomingData = Future<void>.value();
  Future<void> _configChanges = Future<void>.value();
  static const _settingsClockAllowance = Duration(minutes: 5);
  final Set<String> _alarmingPeerIds = {};

  CrossDeviceSyncService get _service =>
      ref.read(crossDeviceSyncServiceProvider);

  @override
  CrossDeviceSyncState build() {
    if (Platform.isMacOS) {
      final bridge = ref.read(nativeSessionBridgeProvider);
      bridge.onMacSleepChanged = _handleMacSleep;
      ref.onDispose(() => bridge.onMacSleepChanged = null);
    }
    ref.listen(helmetAppProvider.select((s) => s.syncDataRevision), (
      prev,
      next,
    ) {
      if (prev != null && next > prev && state.running && state.hasPeers) {
        unawaited(_broadcastLocalDataBundle());
      }
    });

    ref.listen(helmetAppProvider.select((s) => s.syncSettingsRevision), (
      prev,
      next,
    ) {
      if (prev != null && next > prev) {
        final now = DateTime.now();
        final previous =
            _settingsUpdatedAtMs <=
                now.add(_settingsClockAllowance).millisecondsSinceEpoch
            ? _settingsUpdatedAtMs
            : 0;
        _settingsUpdatedAtMs = max(now.millisecondsSinceEpoch, previous + 1);
        unawaited(_persistSettingsUpdatedAt(_settingsUpdatedAtMs));
        if (state.running && state.hasPeers) {
          unawaited(_broadcastLocalDataBundle());
        }
      }
    });

    // 核心狀態改變時立即同步快照給夥伴裝置（連線、警報、導航、騎乘）
    ref.listen(
      helmetAppProvider.select(
        (s) => (
          s.isDemoMode,
          s.isLiveConnected,
          s.connectedHelmetCount,
          s.telemetry?.alarmState,
          s.secondaryUrgentAlarm?.deviceId,
          s.navigation.isNavigating,
          s.navigation.activeRoute?.destinationName,
          s.activeRide != null,
        ),
      ),
      (_, _) {
        if (state.running && state.hasPeers) {
          _pushLocalSnapshot(force: true);
        }
      },
    );

    // 智慧背景省電與前景自動喚回：
    // - 手機退至背景且無安全帽連線／導航／錄製 -> 暫停同步省電；
    // - 手機退至背景但有任務進行 -> 切換低耗電模式（關 UDP 廣播）；
    // - 切回前景 -> 自動檢查休眠斷線並立即重連。
    ref.listen(
      helmetAppProvider.select(
        (s) => (
          foreground: s.appInForeground,
          liveTask:
              s.isLiveConnected ||
              s.navigation.isNavigating ||
              s.activeRide != null,
        ),
      ),
      (prev, next) {
        if (!state.enabled || _macSleeping) return;
        final resumed = prev != null && !prev.foreground && next.foreground;
        if (resumed) {
          unawaited(_service.onAppResumed());
          return;
        }
        _syncPowerProfile(
          foreground: next.foreground,
          hasLiveTask: next.liveTask,
        );
      },
    );

    ref.onDispose(() {
      _disposed = true;
      _snapshotTimer?.cancel();
      _snapshotTimer = null;
      unawaited(_eventSub?.cancel());
      _eventSub = null;
    });

    if (!_bootstrapped) {
      _bootstrapped = true;
      // 首頁也會訂閱連動摘要，從建置流程進入時延到首幀後才查詢配對資料。
      final scheduler = SchedulerBinding.instance;
      if (scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks) {
        scheduler.addPostFrameCallback((_) {
          if (!_disposed) unawaited(_bootstrap());
        });
      } else {
        Future<void>.microtask(_bootstrap);
      }
    }

    return const CrossDeviceSyncState();
  }

  static String _defaultDeviceName() {
    if (Platform.isMacOS) return 'MacBook (macOS)';
    if (Platform.isIOS) return 'iPhone (iOS)';
    if (Platform.isAndroid) return 'Android 手機';
    return '智慧安全帽裝置';
  }

  static String _generateDeviceId() {
    final rng = Random.secure();
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final platform = SyncProtocol.currentPlatformKey();
    final suffix = List.generate(
      10,
      (_) => chars[rng.nextInt(chars.length)],
    ).join();
    return '${platform}_$suffix';
  }

  static String generateRandomGroupCode() {
    final rng = Random.secure();
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    return List.generate(6, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  Future<void> _bootstrap() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;

    var deviceId = prefs.getString(_kDeviceId) ?? '';
    if (deviceId.isEmpty) {
      deviceId = _generateDeviceId();
      await prefs.setString(_kDeviceId, deviceId);
    }

    var deviceName = prefs.getString(_kDeviceName) ?? '';
    if (deviceName.trim().isEmpty) {
      deviceName = _defaultDeviceName();
      await prefs.setString(_kDeviceName, deviceName);
    }

    var groupCode = SyncProtocol.normalizeGroupCode(
      prefs.getString(_kGroupCode) ?? '',
    );
    if (groupCode.length < 4) {
      groupCode = generateRandomGroupCode();
      await prefs.setString(_kGroupCode, groupCode);
    }

    final enabled = prefs.getBool(_kEnabled) ?? false;
    final relayUrl = prefs.getString(_kRelayUrl) ?? '';
    final lastManualPeer = prefs.getString(_kLastManualPeer) ?? '';
    _settingsUpdatedAtMs = prefs.getInt(_kSettingsUpdatedAtMs) ?? 0;

    if (_disposed) return;
    state = state.copyWith(
      initialized: true,
      enabled: enabled,
      deviceId: deviceId,
      deviceName: deviceName,
      groupCode: groupCode,
      relayUrl: relayUrl,
      lastManualPeer: lastManualPeer,
    );

    _eventSub?.cancel();
    _eventSub = _service.events.listen(_handleIncomingEvent);

    if (enabled && !Platform.environment.containsKey('FLUTTER_TEST')) {
      await _startService();
    }
  }

  Future<void> _persistSettingsUpdatedAt(int ms) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kSettingsUpdatedAtMs, ms);
    } catch (_) {}
  }

  Future<void> _changeConfig(Future<void> Function() action) {
    final change = _configChanges.then((_) async {
      if (!_disposed) await action();
    });
    _configChanges = change.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return change;
  }

  Future<void> setEnabled(bool enabled) => _changeConfig(() async {
    _configurationRevision++;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kEnabled, enabled);
    if (_disposed) return;
    state = state.copyWith(enabled: enabled);
    if (enabled) {
      await _startService();
    } else {
      _stopTimers();
      await _service.stop();
    }
  });

  Future<void> updateConfig({
    String? deviceName,
    String? groupCode,
    String? relayUrl,
  }) => _changeConfig(() async {
    _configurationRevision++;
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    final nextName = (deviceName ?? state.deviceName).trim();
    final effectiveName = nextName.isEmpty ? _defaultDeviceName() : nextName;
    final normalizedCode = groupCode != null
        ? SyncProtocol.normalizeGroupCode(groupCode)
        : state.groupCode;
    final effectiveCode = normalizedCode.length >= 4
        ? normalizedCode
        : state.groupCode;
    final effectiveRelay = (relayUrl ?? state.relayUrl).trim();

    await prefs.setString(_kDeviceName, effectiveName);
    await prefs.setString(_kGroupCode, effectiveCode);
    await prefs.setString(_kRelayUrl, effectiveRelay);
    if (_disposed) return;

    state = state.copyWith(
      deviceName: effectiveName,
      groupCode: effectiveCode,
      relayUrl: effectiveRelay,
    );

    if (state.enabled) {
      await _startService();
    }
  });

  Future<void> regenerateGroupCode() async {
    await updateConfig(groupCode: generateRandomGroupCode());
  }

  /// 使用者手動重整區網探索與記憶夥伴重連（切換 Wi-Fi 或開熱點後秒恢復）
  Future<void> refreshDiscoveryNow() async {
    if (!state.enabled) {
      await setEnabled(true);
      return;
    }
    await _service.onAppResumed();
    if (!_disposed) {
      ref.read(helmetAppProvider.notifier).showSyncBannerToast('已重新探索區網並檢查連線');
    }
  }

  Future<bool> connectManualPeer(String hostPort) async {
    final clean = hostPort.trim();
    if (clean.isEmpty) return false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kLastManualPeer, clean);
    if (_disposed) return false;
    state = state.copyWith(lastManualPeer: clean);

    if (!state.enabled) {
      await setEnabled(true);
    } else if (!state.running) {
      await _startService();
    }
    final ok = await _service.connectManualPeer(clean);
    if (!_disposed) {
      ref
          .read(helmetAppProvider.notifier)
          .showSyncBannerToast(
            ok ? '已向 $clean 建立跨裝置直連' : '無法連線至 $clean，請確認同網路與埠號',
          );
    }
    return ok;
  }

  Future<void> _startService() async {
    if (_disposed) return;
    final revision = _configurationRevision;
    final isTest = Platform.environment.containsKey('FLUTTER_TEST');
    await _service.start(
      deviceId: state.deviceId.isEmpty ? _generateDeviceId() : state.deviceId,
      deviceName: state.deviceName.isEmpty
          ? _defaultDeviceName()
          : state.deviceName,
      groupCode: state.groupCode,
      relayUrl: state.relayUrl,
      preferredWsPort: isTest ? 0 : SyncProtocol.defaultWsPort,
      enableUdpDiscovery: !isTest,
    );
    if (_disposed || !state.enabled || revision != _configurationRevision) {
      return;
    }
    _service.updateLocalSnapshot(_buildLocalSnapshot(), force: true);
    if (state.lastManualPeer.isNotEmpty && !isTest) {
      unawaited(_service.connectManualPeer(state.lastManualPeer));
    }
    final app = ref.read(helmetAppProvider);
    _syncPowerProfile(
      foreground: app.appInForeground,
      hasLiveTask:
          app.isLiveConnected ||
          app.navigation.isNavigating ||
          app.activeRide != null,
    );
  }

  void _handleMacSleep(bool sleeping) {
    if (_disposed || sleeping == _macSleeping) return;
    _macSleeping = sleeping;
    if (!sleeping) ref.read(helmetAppProvider.notifier).onMacWake();
    if (!state.enabled) return;
    if (sleeping) {
      unawaited(_service.setPowerProfile(SyncPowerProfile.backgroundPaused));
    } else {
      unawaited(_service.onAppResumed());
    }
  }

  void _updateSnapshotTimer(bool running) {
    if (!running) {
      _snapshotTimer?.cancel();
      _snapshotTimer = null;
      return;
    }
    if (_snapshotTimer != null) return;
    // 僅每 5 秒執行一次輕量檢查：無狀態變化時由差異簽章跳過封包（每 15 秒送一次保活）
    _snapshotTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_disposed && state.running && state.hasPeers) {
        _pushLocalSnapshot();
      }
    });
  }

  /// 依平台與目前前後景／任務狀態決定連動省電策略
  static SyncPowerProfile resolvePowerProfile({
    required bool isMobilePlatform,
    required bool foreground,
    required bool hasLiveTask,
  }) {
    if (!isMobilePlatform || foreground) {
      return SyncPowerProfile.foregroundActive;
    }
    return hasLiveTask
        ? SyncPowerProfile.backgroundLowPower
        : SyncPowerProfile.backgroundPaused;
  }

  void _syncPowerProfile({
    required bool foreground,
    required bool hasLiveTask,
  }) {
    if (_disposed || !state.enabled) return;
    final profile = resolvePowerProfile(
      isMobilePlatform: Platform.isIOS || Platform.isAndroid,
      foreground: foreground,
      hasLiveTask: hasLiveTask,
    );
    unawaited(
      _service.setPowerProfile(
        _macSleeping ? SyncPowerProfile.backgroundPaused : profile,
      ),
    );
  }

  void _stopTimers() {
    _snapshotTimer?.cancel();
    _snapshotTimer = null;
    _alarmingPeerIds.clear();
  }

  SyncPeerSnapshot _buildLocalSnapshot() {
    final app = ref.read(helmetAppProvider);
    final nav = app.navigation;
    final tele = app.telemetry;
    final gps = app.gpsState;
    return SyncPeerSnapshot(
      deviceId: state.deviceId,
      deviceName: state.deviceName,
      platform: SyncProtocol.currentPlatformKey(),
      transport: SyncTransportKind.lanDirect,
      lastSeenAt: DateTime.now(),
      isDemoMode: app.isDemoMode,
      bleConnected: app.isLiveConnected,
      connectedHelmetCount: app.connectedHelmetCount,
      primaryHelmetName: app.ble.deviceName,
      speedKmh: gps.speedKmh ?? tele?.speedKmh,
      rollDeg: tele?.rollDeg,
      pitchDeg: tele?.pitchDeg,
      latitude: gps.location?.lat,
      longitude: gps.location?.lng,
      alarmState: tele?.alarmState ?? HelmetAlarmState.armed,
      alarmSecondsLeft: tele?.secondsLeft ?? 0,
      secondaryAlarmDevice: app.secondaryUrgentAlarm?.deviceName,
      isNavigating: nav.isNavigating,
      navDestinationName: nav.activeRoute?.destinationName,
      navDestLat: nav.activeRoute?.destination.lat,
      navDestLng: nav.activeRoute?.destination.lng,
      navInstruction: nav.isNavigating ? nav.nextManeuver.labelZh : null,
      navDistanceMeters: nav.isNavigating ? nav.distanceToNextTurnMeters : null,
      isRecordingRide: app.activeRide != null,
      rideDistanceMeters: app.activeRide?.distanceMeters,
    );
  }

  void _pushLocalSnapshot({bool force = false}) {
    if (_disposed || !state.running) return;
    _service.broadcastStateSnapshot(_buildLocalSnapshot(), force: force);
  }

  /// 推送目的地／目前導航至其他已連線裝置（例如 Mac 規劃好一鍵推給手機開始導航）
  bool pushNavigationToPeers({
    PlaceSearchResult? place,
    String? targetDeviceId,
  }) {
    if (!state.running || !state.hasPeers) {
      ref
          .read(helmetAppProvider.notifier)
          .showSyncBannerToast('目前沒有已連動的裝置，請先於「跨裝置連動」完成配對');
      return false;
    }
    final app = ref.read(helmetAppProvider);
    final routing = ref.read(routingProvider);
    final activeRoute = app.navigation.activeRoute;
    final targetPlace = place ?? routing.selectedPlace;

    final String destName;
    final String address;
    final double lat;
    final double lng;
    final bool isDemo;
    if (targetPlace != null) {
      destName = targetPlace.name;
      address = targetPlace.address;
      lat = targetPlace.location.lat;
      lng = targetPlace.location.lng;
      isDemo = targetPlace.isDemo;
    } else if (activeRoute != null) {
      destName = activeRoute.destinationName;
      address =
          '${activeRoute.destination.lat.toStringAsFixed(5)}, ${activeRoute.destination.lng.toStringAsFixed(5)}';
      lat = activeRoute.destination.lat;
      lng = activeRoute.destination.lng;
      isDemo = activeRoute.isDemoRoute;
    } else {
      ref.read(helmetAppProvider.notifier).showSyncBannerToast('請先選擇目的地或開始導航');
      return false;
    }

    _service.sendNavHandoff(
      NavHandoffPayload(
        destinationName: destName,
        address: address,
        latitude: lat,
        longitude: lng,
        isDemo: isDemo,
        fromDeviceId: state.deviceId,
        fromDeviceName: state.deviceName,
      ),
      targetDeviceId: targetDeviceId,
    );
    ref
        .read(helmetAppProvider.notifier)
        .showSyncBannerToast('已將導航「$destName」推送至連動裝置');
    return true;
  }

  /// 同步結束全部已連動裝置的導航
  void syncStopNavigationToPeers({String? targetDeviceId}) {
    if (!state.running || !state.hasPeers) return;
    _service.sendRemoteCommand(
      SyncRemoteCommand(
        command: SyncRemoteCommand.stopNavigation,
        fromDeviceId: state.deviceId,
        fromDeviceName: state.deviceName,
        targetDeviceId: targetDeviceId,
      ),
    );
  }

  /// 遠端解除夥伴裝置所連安全帽的全部警報
  void sendRemoteDismissAlarm({String? targetDeviceId}) {
    if (!state.running || !state.hasPeers) return;
    _service.sendRemoteCommand(
      SyncRemoteCommand(
        command: SyncRemoteCommand.dismissAlarm,
        fromDeviceId: state.deviceId,
        fromDeviceName: state.deviceName,
        targetDeviceId: targetDeviceId,
      ),
    );
    ref.read(helmetAppProvider.notifier).showSyncBannerToast('已發送遠端解除警報指令');
  }

  /// 發送跨裝置連線測試提醒
  void sendRemotePing({String? targetDeviceId}) {
    if (!state.running || !state.hasPeers) return;
    _service.sendRemoteCommand(
      SyncRemoteCommand(
        command: SyncRemoteCommand.ping,
        fromDeviceId: state.deviceId,
        fromDeviceName: state.deviceName,
        targetDeviceId: targetDeviceId,
      ),
    );
  }

  /// 立即雙向同步騎乘紀錄、停車位置、警報歷史與偏好設定
  Future<void> triggerDataSyncNow({String? targetDeviceId}) async {
    if (!state.running || !state.hasPeers) return;
    _service.requestDataSync(targetDeviceId: targetDeviceId);
    await _broadcastLocalDataBundle(targetDeviceId: targetDeviceId);
  }

  Future<void> _broadcastLocalDataBundle({String? targetDeviceId}) async {
    if (_disposed || !state.running) return;
    final revision = _configurationRevision;
    try {
      final bundle = await ref
          .read(helmetAppProvider.notifier)
          .exportDataSyncBundle(settingsUpdatedAtMs: _settingsUpdatedAtMs);
      if (_disposed || !state.running || revision != _configurationRevision) {
        return;
      }
      final complete = await _service.sendDataSyncBundle(
        bundle,
        targetDeviceId: targetDeviceId,
      );
      if (!complete &&
          !_disposed &&
          state.running &&
          revision == _configurationRevision) {
        ref
            .read(helmetAppProvider.notifier)
            .showSyncBannerToast('部分同步資料超過傳輸上限');
      }
    } catch (_) {
      if (!_disposed && revision == _configurationRevision) {
        ref
            .read(helmetAppProvider.notifier)
            .showSyncBannerToast('同步傳送失敗，請稍後再試');
      }
    }
  }

  void _handleIncomingEvent(SyncIncomingEvent event) {
    if (_disposed) return;
    switch (event) {
      case SyncStatusChangedEvent():
        _updateSnapshotTimer(event.running && state.enabled);
        state = state.copyWith(
          running: event.running,
          pausedForBackground: event.pausedForBackground,
          powerProfile: event.powerProfile,
          wsPort: event.wsPort,
          clearWsPort: event.wsPort == null,
          localAddresses: event.localAddresses,
          relayState: event.relayState,
          relayError: event.relayError,
          clearRelayError: event.relayError == null,
        );
      case SyncPeerListChangedEvent():
        final nextAlarming = <String>{};
        for (final peer in event.peers) {
          if (peer.isUrgentAlarm) {
            nextAlarming.add(peer.deviceId);
            if (!_alarmingPeerIds.contains(peer.deviceId)) {
              unawaited(
                ref
                    .read(alertServiceProvider)
                    .notifyAlarmTransition(
                      state: peer.alarmState == HelmetAlarmState.countdown
                          ? HelmetAlarmState.countdown
                          : HelmetAlarmState.alarm,
                      secondsLeft: peer.alarmSecondsLeft,
                      isDemo: peer.isDemoMode,
                    ),
              );
              ref
                  .read(helmetAppProvider.notifier)
                  .showSyncBannerToast('⚠️ 連動裝置「${peer.deviceName}」回報安全帽緊急警報！');
            }
          }
        }
        _alarmingPeerIds
          ..clear()
          ..addAll(nextAlarming);
        state = state.copyWith(peers: event.peers);
      case SyncNavHandoffEvent():
        unawaited(_applyNavHandoff(event.handoff));
      case SyncDataRequestedEvent():
        unawaited(
          _broadcastLocalDataBundle(targetDeviceId: event.fromDeviceId),
        );
      case SyncDataBundleEvent():
        final revision = _configurationRevision;
        _incomingData = _incomingData.then((_) async {
          if (_disposed ||
              !state.enabled ||
              revision != _configurationRevision) {
            return;
          }
          try {
            await _applyDataBundle(event, revision);
          } catch (_) {
            if (!_disposed && revision == _configurationRevision) {
              ref
                  .read(helmetAppProvider.notifier)
                  .showSyncBannerToast('同步資料儲存失敗，請稍後再試');
            }
          }
        });
      case SyncRemoteCommandEvent():
        unawaited(_applyRemoteCommand(event.command));
    }
  }

  Future<void> _applyNavHandoff(NavHandoffPayload handoff) async {
    if (_disposed) return;
    final app = ref.read(helmetAppProvider);
    final place = PlaceSearchResult(
      placeId: 'handoff_${handoff.latitude}_${handoff.longitude}',
      name: handoff.destinationName,
      address: handoff.address.isNotEmpty
          ? handoff.address
          : '${handoff.latitude.toStringAsFixed(5)}, ${handoff.longitude.toStringAsFixed(5)}',
      location: handoff.location,
      // 實體模式一律當作真實座標接力啟動，不受對方是否曾於 Demo 選點限制
      isDemo: app.isDemoMode && handoff.isDemo,
      sourceLabel: '來自 ${handoff.fromDeviceName}',
    );
    ref
        .read(helmetAppProvider.notifier)
        .showSyncBannerToast(
          '已接收「${handoff.fromDeviceName}」推送的導航：${handoff.destinationName}',
        );
    await ref.read(routingProvider.notifier).startInAppNavigation(place);
  }

  Future<void> _applyDataBundle(SyncDataBundleEvent event, int revision) async {
    if (_disposed) return;
    final res = await ref
        .read(helmetAppProvider.notifier)
        .importDataSyncBundle(
          event.bundle,
          shouldApplySettings: (remoteMs) {
            if (_disposed ||
                !state.enabled ||
                revision != _configurationRevision) {
              return false;
            }
            return acceptsSettingsTimestamp(
              localMs: _settingsUpdatedAtMs,
              remoteMs: remoteMs,
              now: DateTime.now(),
            );
          },
          onSettingsApplied: (remoteMs) async {
            _settingsUpdatedAtMs = remoteMs;
            await _persistSettingsUpdatedAt(remoteMs);
          },
        );
    if (_disposed || revision != _configurationRevision) return;
    final parts = <String>[
      if (res.addedRides > 0) '${res.addedRides} 筆騎乘',
      if (res.addedParking > 0) '${res.addedParking} 筆停車',
      if (res.addedAlerts > 0) '${res.addedAlerts} 筆警報',
      if (res.settingsApplied) '偏好設定與聯絡人',
    ];
    final summary = parts.isEmpty
        ? '與「${event.fromDeviceName}」資料已是最新'
        : '已從「${event.fromDeviceName}」同步：${parts.join("、")}';
    state = state.copyWith(
      lastSyncedAt: DateTime.now(),
      lastSyncSummary: summary,
    );
    if (parts.isNotEmpty) {
      ref.read(helmetAppProvider.notifier).showSyncBannerToast(summary);
    }
  }

  static bool acceptsSettingsTimestamp({
    required int localMs,
    required int remoteMs,
    required DateTime now,
  }) {
    final latest = now.add(_settingsClockAllowance).millisecondsSinceEpoch;
    final effectiveLocal = localMs <= latest ? localMs : 0;
    return remoteMs > effectiveLocal && remoteMs <= latest;
  }

  Future<void> _applyRemoteCommand(SyncRemoteCommand cmd) async {
    if (_disposed) return;
    final appCtrl = ref.read(helmetAppProvider.notifier);
    switch (cmd.command) {
      case SyncRemoteCommand.dismissAlarm:
        await appCtrl.sendHelmetCommand(BleConstants.cmdDismiss, 0, null, true);
        appCtrl.showSyncBannerToast('已依「${cmd.fromDeviceName}」遠端指令解除警報');
      case SyncRemoteCommand.startRide:
        appCtrl.startRideRecording();
      case SyncRemoteCommand.stopRide:
        await appCtrl.stopAndSaveRideRecording();
      case SyncRemoteCommand.stopNavigation:
        await ref.read(routingProvider.notifier).stopInAppNavigation();
        appCtrl.showSyncBannerToast('已依「${cmd.fromDeviceName}」同步結束導航');
      case SyncRemoteCommand.ping:
        appCtrl.showSyncBannerToast('收到來自「${cmd.fromDeviceName}」的跨裝置連線測試');
    }
  }
}
