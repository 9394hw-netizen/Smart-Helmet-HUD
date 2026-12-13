import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/constants/ble_constants.dart';
import '../../core/protocol/helmet_protocol.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import '../../models/oled_frame.dart';
import '../power/power_mode_manager.dart';

enum BleLinkState {
  idle('尚未連線'),
  scanning('搜尋安全帽中...'),
  connecting('連線與探索服務中...'),
  connected('已連線'),
  reconnecting('自動重連中...'),
  disconnected('已中斷'),
  error('連線異常');

  final String labelZh;
  const BleLinkState(this.labelZh);
}

enum BleHealthAction { healthy, probeSync, recoverReconnect }

class DiscoveredHelmet {
  final String id;
  final String name;
  final int rssi;
  final bool hasHelmetService;
  final BluetoothDevice? device;

  const DiscoveredHelmet({
    required this.id,
    required this.name,
    required this.rssi,
    required this.hasHelmetService,
    this.device,
  });
}

/// 單台已連線（或連線中／重連中）BLE 安全帽裝置的即時快照
class BleConnectedDevice {
  final String id;
  final String name;
  final BleLinkState state;
  final int? rssi;
  final int negotiatedMtu;
  final int protocolVersion;
  final bool authAuthorized;
  final bool isDataStale;
  final bool isPrimary;
  final DateTime? lastPacketAt;
  final String? deviceInfoJson;
  final String statusDetail;
  final HelmetTelemetry? lastTelemetry;
  final OledMirrorFrame? lastOledFrame;

  const BleConnectedDevice({
    required this.id,
    required this.name,
    this.state = BleLinkState.idle,
    this.rssi,
    this.negotiatedMtu = 23,
    this.protocolVersion = 4,
    this.authAuthorized = false,
    this.isDataStale = false,
    this.isPrimary = false,
    this.lastPacketAt,
    this.deviceInfoJson,
    this.statusDetail = '待命中',
    this.lastTelemetry,
    this.lastOledFrame,
  });

  bool get isConnected => state == BleLinkState.connected;

  BleConnectedDevice copyWith({
    String? name,
    BleLinkState? state,
    int? rssi,
    bool clearRssi = false,
    int? negotiatedMtu,
    int? protocolVersion,
    bool? authAuthorized,
    bool? isDataStale,
    bool? isPrimary,
    DateTime? lastPacketAt,
    bool clearLastPacketAt = false,
    String? deviceInfoJson,
    bool clearDeviceInfo = false,
    String? statusDetail,
    HelmetTelemetry? lastTelemetry,
    bool clearLastTelemetry = false,
    OledMirrorFrame? lastOledFrame,
    bool clearLastOledFrame = false,
  }) {
    return BleConnectedDevice(
      id: id,
      name: name ?? this.name,
      state: state ?? this.state,
      rssi: clearRssi ? null : (rssi ?? this.rssi),
      negotiatedMtu: negotiatedMtu ?? this.negotiatedMtu,
      protocolVersion: protocolVersion ?? this.protocolVersion,
      authAuthorized: authAuthorized ?? this.authAuthorized,
      isDataStale: isDataStale ?? this.isDataStale,
      isPrimary: isPrimary ?? this.isPrimary,
      lastPacketAt: clearLastPacketAt
          ? null
          : (lastPacketAt ?? this.lastPacketAt),
      deviceInfoJson: clearDeviceInfo
          ? null
          : (deviceInfoJson ?? this.deviceInfoJson),
      statusDetail: statusDetail ?? this.statusDetail,
      lastTelemetry: clearLastTelemetry
          ? null
          : (lastTelemetry ?? this.lastTelemetry),
      lastOledFrame: clearLastOledFrame
          ? null
          : (lastOledFrame ?? this.lastOledFrame),
    );
  }
}

class BleDiagnostics {
  final BleLinkState state;
  final BluetoothAdapterState adapterState;
  final String? deviceId;
  final String? deviceName;
  final int connectedCount;
  final String? primaryDeviceId;
  final int? rssi;
  final int negotiatedMtu;
  final int protocolVersion;
  final bool authAuthorized;
  final bool singleCentralRestoreEnabled;
  final int packetsReceived;
  final int packetErrors;
  final int expiredPacketsDropped;
  final int replayPacketsDropped;
  final int oledFramesReceived;
  final int commandsSent;
  final int acksReceived;
  final int ackFailures;
  final String? lastAckSummary;
  final int navPacketsSent;
  final bool isDataStale;
  final DateTime? lastPacketAt;
  final String? deviceInfoJson;
  final String statusDetail;

  const BleDiagnostics({
    this.state = BleLinkState.idle,
    this.adapterState = BluetoothAdapterState.unknown,
    this.deviceId,
    this.deviceName,
    this.connectedCount = 0,
    this.primaryDeviceId,
    this.rssi,
    this.negotiatedMtu = 23,
    this.protocolVersion = 4,
    this.authAuthorized = false,
    this.singleCentralRestoreEnabled = false,
    this.packetsReceived = 0,
    this.packetErrors = 0,
    this.expiredPacketsDropped = 0,
    this.replayPacketsDropped = 0,
    this.oledFramesReceived = 0,
    this.commandsSent = 0,
    this.acksReceived = 0,
    this.ackFailures = 0,
    this.lastAckSummary,
    this.navPacketsSent = 0,
    this.isDataStale = false,
    this.lastPacketAt,
    this.deviceInfoJson,
    this.statusDetail = '等待連線至 Helmet-S3',
  });

  bool get isConnected => state == BleLinkState.connected || connectedCount > 0;

  BleDiagnostics copyWith({
    BleLinkState? state,
    BluetoothAdapterState? adapterState,
    String? deviceId,
    bool clearDeviceId = false,
    String? deviceName,
    bool clearDeviceName = false,
    int? connectedCount,
    String? primaryDeviceId,
    bool clearPrimaryDeviceId = false,
    int? rssi,
    bool clearRssi = false,
    int? negotiatedMtu,
    int? protocolVersion,
    bool? authAuthorized,
    bool? singleCentralRestoreEnabled,
    int? packetsReceived,
    int? packetErrors,
    int? expiredPacketsDropped,
    int? replayPacketsDropped,
    int? oledFramesReceived,
    int? commandsSent,
    int? acksReceived,
    int? ackFailures,
    String? lastAckSummary,
    int? navPacketsSent,
    bool? isDataStale,
    DateTime? lastPacketAt,
    bool clearLastPacketAt = false,
    bool clearDeviceInfo = false,
    String? deviceInfoJson,
    String? statusDetail,
  }) {
    return BleDiagnostics(
      state: state ?? this.state,
      adapterState: adapterState ?? this.adapterState,
      deviceId: clearDeviceId ? null : (deviceId ?? this.deviceId),
      deviceName: clearDeviceName ? null : (deviceName ?? this.deviceName),
      connectedCount: connectedCount ?? this.connectedCount,
      primaryDeviceId: clearPrimaryDeviceId
          ? null
          : (primaryDeviceId ?? this.primaryDeviceId),
      rssi: clearRssi ? null : (rssi ?? this.rssi),
      negotiatedMtu: negotiatedMtu ?? this.negotiatedMtu,
      protocolVersion: protocolVersion ?? this.protocolVersion,
      authAuthorized: authAuthorized ?? this.authAuthorized,
      singleCentralRestoreEnabled:
          singleCentralRestoreEnabled ?? this.singleCentralRestoreEnabled,
      packetsReceived: packetsReceived ?? this.packetsReceived,
      packetErrors: packetErrors ?? this.packetErrors,
      expiredPacketsDropped:
          expiredPacketsDropped ?? this.expiredPacketsDropped,
      replayPacketsDropped: replayPacketsDropped ?? this.replayPacketsDropped,
      oledFramesReceived: oledFramesReceived ?? this.oledFramesReceived,
      commandsSent: commandsSent ?? this.commandsSent,
      acksReceived: acksReceived ?? this.acksReceived,
      ackFailures: ackFailures ?? this.ackFailures,
      lastAckSummary: lastAckSummary ?? this.lastAckSummary,
      navPacketsSent: navPacketsSent ?? this.navPacketsSent,
      isDataStale: isDataStale ?? this.isDataStale,
      lastPacketAt: clearLastPacketAt ? null : lastPacketAt ?? this.lastPacketAt,
      deviceInfoJson: clearDeviceInfo
          ? null
          : deviceInfoJson ?? this.deviceInfoJson,
      statusDetail: statusDetail ?? this.statusDetail,
    );
  }
}

typedef DeviceTelemetryEvent = ({
  String deviceId,
  String deviceName,
  HelmetTelemetry telemetry,
});

typedef DeviceAckEvent = ({
  String deviceId,
  String deviceName,
  BleAckEvent ack,
});

/// 單台 BLE 安全帽裝置的獨立連線會話（每台設備獨立緩衝、佇列、防重放、授權與重連）
class _BleDeviceSession {
  final String id;
  String name;
  BluetoothDevice? device;

  BluetoothCharacteristic? telemetryChar;
  BluetoothCharacteristic? commandChar;
  BluetoothCharacteristic? navChar;
  BluetoothCharacteristic? oledChar;
  BluetoothCharacteristic? infoChar;
  BluetoothCharacteristic? ackChar;

  StreamSubscription<BluetoothConnectionState>? connSub;
  StreamSubscription<List<int>>? telemetrySub;
  StreamSubscription<List<int>>? oledSub;
  StreamSubscription<List<int>>? ackSub;
  StreamSubscription<int>? mtuSub;

  final BleChunkReassembler telemetryReassembler = BleChunkReassembler(
    maxLength: 160,
  );
  final BleChunkReassembler oledReassembler = BleChunkReassembler(
    maxLength: 256,
  );
  final BleChunkReassembler ackReassembler = BleChunkReassembler(maxLength: 64);
  final BleReplayGuard telemetryReplayGuard = BleReplayGuard();
  final BleReplayGuard oledReplayGuard = BleReplayGuard();

  final writes =
      <
        ({
          BluetoothCharacteristic ch,
          Uint8List data,
          DateTime expiresAt,
          Completer<bool> result,
          bool urgent,
        })
      >[];
  bool writing = false;
  int linkGeneration = 0;
  int cmdSeq = 0;
  int outgoingMsgId = 0;
  int detectedProtoVersion = 4;
  final Map<int, Completer<BleAckEvent?>> pendingAcks = {};
  final Map<int, int> pendingCommandCodes = {};
  final Map<int, Completer<bool>> navAcks = {};
  Future<bool>? handshake;

  bool isConnecting = false;
  bool manualDisconnect = false;
  bool lastConnectFailed = false;
  bool connectionReady = false;
  bool adaptive = false;
  bool secure = false;
  bool supportsHudSample = false;
  bool sendingHudSample = false;
  DateTime? lastHudSampleAt;
  int sessionToken = 0;
  bool mirrorSubscribed = false;
  bool rssiInFlight = false;
  bool navWriting = false;
  int navEpoch = 0;
  bool recoveringDeadLink = false;
  int reconnectAttempts = 0;
  DateTime connectedAt = DateTime.now();
  DateTime? lastRssiPollAt;
  DateTime? lastSyncProbeAt;
  Timer? healthTimer;
  Timer? reconnectTimer;

  LinkPolicy? appliedPolicy;
  Future<void>? policyTask;
  ConnectionPriority? appliedAndroidPriority;
  int? lastSeq;

  BleConnectedDevice snapshot;

  _BleDeviceSession({
    required this.id,
    required this.name,
    this.device,
    BleLinkState initialState = BleLinkState.idle,
  }) : snapshot = BleConnectedDevice(
         id: id,
         name: name,
         state: initialState,
       );

  bool get isConnected => snapshot.state == BleLinkState.connected;
}

/// 跨平台多設備 BLE v4/v3/v2 雙向通訊服務
/// - 支援同時連線最多 [BleConstants.maxConcurrentConnections]（4）台智慧安全帽裝置。
/// - 區分「主設備」（驅動主儀表、OLED 鏡像與感測頁）與「副設備」（並行遙測、跨帽傾倒警報監控與導航同步廣播）。
/// - 每台設備擁有完全獨立之分片重組、防重放視窗、序列化 GATT 寫入佇列、ACK 追蹤、MTU 協商與殭屍連線自癒。
class BleService {
  static const _defaultTestSessionId = '__default_test__';

  final _diagCtrl = StreamController<BleDiagnostics>.broadcast();
  final _devicesCtrl = StreamController<List<DiscoveredHelmet>>.broadcast();
  final _connectedDevicesCtrl =
      StreamController<List<BleConnectedDevice>>.broadcast();
  final _telemetryCtrl = StreamController<HelmetTelemetry>.broadcast();
  final _deviceTelemetryCtrl =
      StreamController<DeviceTelemetryEvent>.broadcast();
  final _oledCtrl = StreamController<OledMirrorFrame>.broadcast();
  final _ackCtrl = StreamController<BleAckEvent>.broadcast();
  final _deviceAckCtrl = StreamController<DeviceAckEvent>.broadcast();
  final _logCtrl = StreamController<String>.broadcast();

  Stream<BleDiagnostics> get diagnosticsStream => _diagCtrl.stream;
  Stream<List<DiscoveredHelmet>> get discoveredDevicesStream =>
      _devicesCtrl.stream;
  Stream<List<BleConnectedDevice>> get connectedDevicesStream =>
      _connectedDevicesCtrl.stream;
  Stream<HelmetTelemetry> get telemetryStream => _telemetryCtrl.stream;
  Stream<DeviceTelemetryEvent> get deviceTelemetryStream =>
      _deviceTelemetryCtrl.stream;
  Stream<OledMirrorFrame> get oledFrameStream => _oledCtrl.stream;
  Stream<BleAckEvent> get ackEventStream => _ackCtrl.stream;
  Stream<DeviceAckEvent> get deviceAckEventStream => _deviceAckCtrl.stream;
  Stream<String> get logStream => _logCtrl.stream;

  BleDiagnostics _diag = const BleDiagnostics();
  BleDiagnostics get diagnostics => _diag;

  final Map<String, DiscoveredHelmet> _discoveredMap = {};
  final Map<String, _BleDeviceSession> _sessions = {};
  final Map<String, int> _deviceTokens = {};
  final List<String> _savedDeviceIds = [];
  final Map<String, String> _savedDeviceNames = {};
  void Function(String deviceId, int token)? onAuthTokenGranted;

  String? _primaryDeviceId;
  String? get primaryDeviceId => _primaryDeviceId;

  List<BleConnectedDevice> get connectedDevices {
    final list = _sessions.values
        .where((s) => s.id != _defaultTestSessionId)
        .map(
          (s) => s.snapshot.copyWith(isPrimary: s.id == _primaryDeviceId),
        )
        .toList();
    list.sort((a, b) {
      if (a.isPrimary != b.isPrimary) return a.isPrimary ? -1 : 1;
      if (a.isConnected != b.isConnected) return a.isConnected ? -1 : 1;
      return a.name.compareTo(b.name);
    });
    return List.unmodifiable(list);
  }

  StreamSubscription<BluetoothAdapterState>? _adapterSub;
  StreamSubscription<List<ScanResult>>? _scanSub;

  final _random = Random();
  bool _autoReconnectEnabled = true;
  bool _fbpOptionsConfigured = false;
  int _scanGeneration = 0;
  bool _isScanning = false;
  int? _androidSdkInt;
  LinkPolicy _desiredPolicy = (mode: PowerMode.standby, mirror: false);

  int _rxFrames = 0;
  int _txFrames = 0;
  int _rxBytes = 0;
  int _txBytes = 0;
  int _lostPackets = 0;
  int _crcErrors = 0;
  int _retries = 0;

  double? get negotiatedHz {
    final primary = _activePrimarySession;
    if (primary == null) return null;
    final mode = primary.appliedPolicy?.mode;
    return primary.adaptive ? mode?.hz : null;
  }

  ({int rx, int tx, int rxBytes, int txBytes, int lost, int crc, int retries})
  get traffic => (
    rx: _rxFrames,
    tx: _txFrames,
    rxBytes: _rxBytes,
    txBytes: _txBytes,
    lost: _lostPackets,
    crc: _crcErrors,
    retries: _retries,
  );

  _BleDeviceSession? get _activePrimarySession {
    if (_primaryDeviceId != null) {
      final s = _sessions[_primaryDeviceId!];
      if (s != null) return s;
    }
    for (final s in _sessions.values) {
      if (s.isConnected) return s;
    }
    return _sessions.values.isNotEmpty ? _sessions.values.first : null;
  }

  List<_BleDeviceSession> get _connectedSessions =>
      _sessions.values.where((s) => s.isConnected).toList(growable: false);

  int _authTokenFor(_BleDeviceSession session) =>
      session.secure ? session.sessionToken : (_deviceTokens[session.id] ?? 0);

  int get currentAuthToken {
    final primary = _activePrimarySession;
    return primary != null ? _authTokenFor(primary) : 0;
  }

  void setLinkPolicy(LinkPolicy target) {
    _desiredPolicy = target;
    for (final session in _sessions.values) {
      _syncLinkPolicy(session);
    }
  }

  /// 依省電模式決定 Android GATT 連線優先權（高頻率與緊急警報改低延遲，待機改平衡省電）
  @visibleForTesting
  static ConnectionPriority androidPriorityForMode(PowerMode mode) {
    return switch (mode) {
      PowerMode.navigation ||
      PowerMode.sensors ||
      PowerMode.emergency => ConnectionPriority.high,
      PowerMode.standby || PowerMode.monitoring => ConnectionPriority.balanced,
    };
  }

  /// Android 12+ (API >= 31) 與 Android 8~11 (API <= 30) 差異化 BLE 權限判定純函式
  @visibleForTesting
  static bool evaluateAndroidBlePermissions({
    required int sdkInt,
    required bool scanGranted,
    required bool connectGranted,
    required bool locationGranted,
  }) {
    if (sdkInt >= 31) {
      return scanGranted && connectGranted;
    }
    return locationGranted;
  }

  /// 斷線重連指數退避秒數（1 -> 2 -> 4 -> 8 -> 15 -> 30 秒，避免長時間乾等）
  @visibleForTesting
  static int computeReconnectDelaySec(int attempt, {bool immediate = false}) {
    if (immediate) return 1;
    const schedule = [1, 2, 4, 8, 15, 30];
    final idx = attempt.clamp(0, schedule.length - 1);
    return schedule[idx];
  }

  /// 連線健康度兩段式評估：逾時先主動探活，持續無回音判定殭屍連線並觸發自癒重連
  @visibleForTesting
  static BleHealthAction evaluateLinkHealth({
    required Duration silentDuration,
    required Duration staleTimeout,
    required Duration deadTimeout,
    required bool canAutoRecover,
  }) {
    if (canAutoRecover && silentDuration >= deadTimeout) {
      return BleHealthAction.recoverReconnect;
    }
    if (silentDuration > staleTimeout) {
      return BleHealthAction.probeSync;
    }
    return BleHealthAction.healthy;
  }

  /// 依設備為主或副計算實際要套用的頻寬政策：
  /// 僅主設備可按需訂閱高頻寬 OLED Mirror，副設備維持同頻率遙測與導航但不搶佔 OLED 頻寬。
  LinkPolicy _effectivePolicyFor(_BleDeviceSession session) {
    final isPrimary = session.id == _primaryDeviceId;
    return (
      mode: _desiredPolicy.mode,
      mirror: isPrimary && _desiredPolicy.mirror,
    );
  }

  void _syncLinkPolicy(_BleDeviceSession session) {
    final wanted = _effectivePolicyFor(session);
    if (!session.connectionReady ||
        session.policyTask != null ||
        session.appliedPolicy == wanted) {
      return;
    }
    final link = session.linkGeneration;
    session.policyTask = Future<void>.microtask(() async {
      while (session.connectionReady && link == session.linkGeneration) {
        final target = _effectivePolicyFor(session);
        if (session.appliedPolicy == target) break;
        final oled = session.oledChar;
        try {
          if (Platform.isAndroid && session.device != null) {
            final wantedPriority = androidPriorityForMode(target.mode);
            if (session.appliedAndroidPriority != wantedPriority) {
              try {
                await session.device!.requestConnectionPriority(
                  connectionPriorityRequest: wantedPriority,
                );
                if (link != session.linkGeneration) return;
                session.appliedAndroidPriority = wantedPriority;
              } catch (_) {}
            }
          }
          if (target.mirror && oled != null && !session.mirrorSubscribed) {
            await oled.setNotifyValue(true);
            if (link != session.linkGeneration) return;
            session.mirrorSubscribed = true;
          }
          var confirmed = false;
          if (session.adaptive) {
            final value = PowerModeManager.encode(target);
            final ack = await _sendCommandWithAckOnSession(
              session,
              BleConstants.cmdSetLinkPolicy,
              value,
            );
            confirmed = ack?.isSuccess == true && ack?.reasonMask == value;
          } else if (session.detectedProtoVersion >= 3) {
            confirmed = await _sendCommandOnSession(
              session,
              BleConstants.cmdSetTelemetryHz,
              target.mode.hz.ceil(),
            );
          }
          if (link != session.linkGeneration) return;
          if (!target.mirror && oled != null && session.mirrorSubscribed) {
            await oled.setNotifyValue(false);
            if (link != session.linkGeneration) return;
            session.mirrorSubscribed = false;
            session.oledReassembler.reset();
          } else if (target.mirror && oled != null) {
            await _sendCommandOnSession(session, BleConstants.cmdRequestSync, 0);
          }
          if (link != session.linkGeneration) return;
          if (!confirmed && session.adaptive) {
            _log('${session.name} 未確認省電模式');
            if (_effectivePolicyFor(session) == target) return;
            continue;
          }
          session.appliedPolicy = target;
        } catch (_) {
          _log('${session.name} BLE 頻率或 OLED 訂閱切換失敗');
          return;
        }
      }
    }).whenComplete(() {
      session.policyTask = null;
      if (link != session.linkGeneration ||
          session.appliedPolicy != _effectivePolicyFor(session)) {
        _syncLinkPolicy(session);
      }
    });
  }

  Future<void> init({
    String? savedDeviceId,
    List<String> savedDeviceIds = const [],
    Map<String, String> savedDeviceNames = const {},
    bool autoReconnect = true,
    Map<String, int> savedDeviceTokens = const {},
    int? androidSdkInt,
  }) async {
    _savedDeviceIds
      ..clear()
      ..addAll(savedDeviceIds.where((id) => id.trim().isNotEmpty));
    if (savedDeviceId != null &&
        savedDeviceId.trim().isNotEmpty &&
        !_savedDeviceIds.contains(savedDeviceId.trim())) {
      _savedDeviceIds.insert(0, savedDeviceId.trim());
    }
    _savedDeviceNames
      ..clear()
      ..addAll(savedDeviceNames);
    _autoReconnectEnabled = autoReconnect;
    if (androidSdkInt != null) {
      _androidSdkInt = androidSdkInt;
    }
    _deviceTokens
      ..clear()
      ..addAll(savedDeviceTokens);

    if (kIsWeb ||
        Platform.environment.containsKey('FLUTTER_TEST') ||
        (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS)) {
      _updateDiag(_diag.copyWith(statusDetail: '此執行環境未啟用原生 BLE 硬體'));
      return;
    }

    if (!_fbpOptionsConfigured) {
      _fbpOptionsConfigured = true;
      try {
        await FlutterBluePlus.setOptions(
          restoreState: true,
          showPowerAlert: false,
        );
        _updateDiag(_diag.copyWith(singleCentralRestoreEnabled: true));
        _log('已啟用單一 CBCentralManager 背景狀態恢復模式');
      } catch (e) {
        _log('設定 FlutterBluePlus restoreState 略過: $e');
      }
    }

    await _adapterSub?.cancel();
    try {
      _adapterSub = FlutterBluePlus.adapterState.listen(
        (state) {
          _updateDiag(_diag.copyWith(adapterState: state));
          if (state == BluetoothAdapterState.off) {
            for (final session in _sessions.values) {
              session.reconnectTimer?.cancel();
              unawaited(_cleanupSessionResources(session));
              session.snapshot = session.snapshot.copyWith(
                state: BleLinkState.disconnected,
                authAuthorized: false,
                clearRssi: true,
                statusDetail: '請開啟手機藍牙以連接 Helmet-S3',
              );
            }
            _log('系統藍牙已關閉');
            _publishAggregateState(
              overrideState: BleLinkState.disconnected,
              overrideDetail: '請開啟手機藍牙以連接 Helmet-S3',
            );
          } else if (state == BluetoothAdapterState.on &&
              _autoReconnectEnabled) {
            unawaited(_reconnectOfflineSessions());
          }
        },
        onError: (_) {},
      );
    } catch (_) {
      _updateDiag(_diag.copyWith(statusDetail: '藍牙介面初始化略過'));
    }
  }

  void setAutoReconnect(bool enabled) {
    _autoReconnectEnabled = enabled;
    if (!enabled) {
      for (final s in _sessions.values) {
        s.reconnectTimer?.cancel();
      }
    }
  }

  /// 切換目前「主設備」（儀表、感測、OLED 鏡像聚焦於此設備，其餘設備維持連線與同步導航）
  bool setPrimaryDevice(String deviceId) {
    final target = _sessions[deviceId];
    if (target == null || !target.isConnected) return false;
    if (_primaryDeviceId == deviceId) return true;

    final previous = _primaryDeviceId != null
        ? _sessions[_primaryDeviceId!]
        : null;
    _primaryDeviceId = deviceId;
    _log('已將主安全帽切換為 ${target.name} ($deviceId)');
    if (previous != null) _syncLinkPolicy(previous);
    _syncLinkPolicy(target);

    if (target.snapshot.lastTelemetry != null && !_telemetryCtrl.isClosed) {
      _telemetryCtrl.add(target.snapshot.lastTelemetry!);
    }
    if (target.snapshot.lastOledFrame != null && !_oledCtrl.isClosed) {
      _oledCtrl.add(target.snapshot.lastOledFrame!);
    }
    _publishAggregateState();
    return true;
  }

  /// 依 Android (API 26~35) 與 iOS 差異化檢查並申請 BLE 權限
  Future<bool> ensurePermissions() async {
    if (kIsWeb) return false;
    if (Platform.isAndroid) {
      final sdk = _androidSdkInt ?? 31;
      final isAndroid12Plus = sdk >= 31;
      final requested = isAndroid12Plus
          ? const [Permission.bluetoothScan, Permission.bluetoothConnect]
          : const [Permission.locationWhenInUse];
      final statuses = await requested.request();

      final scanOk =
          statuses[Permission.bluetoothScan]?.isGranted ?? !isAndroid12Plus;
      final connOk =
          statuses[Permission.bluetoothConnect]?.isGranted ?? !isAndroid12Plus;
      final locOk =
          statuses[Permission.locationWhenInUse]?.isGranted ?? isAndroid12Plus;

      if (evaluateAndroidBlePermissions(
        sdkInt: sdk,
        scanGranted: scanOk,
        connectGranted: connOk,
        locationGranted: locOk,
      )) {
        return true;
      }

      final permanentlyDenied = statuses.values.any(
        (s) => s.isPermanentlyDenied,
      );
      _log('Android (API $sdk) BLE 權限未授權');
      _updateDiag(_diag.copyWith(
        state: _connectedSessions.isEmpty
            ? BleLinkState.error
            : BleLinkState.connected,
        statusDetail: isAndroid12Plus
            ? (permanentlyDenied
                  ? '「附近裝置」權限已遭拒絕，請至系統設定開啟藍牙掃描與連線權限'
                  : '請允許「附近裝置」權限以搜尋並連線安全帽')
            : (permanentlyDenied
                  ? '定位權限已遭拒絕，Android 11 以下需至系統設定允許定位以掃描藍牙'
                  : 'Android 11 以下需允許定位權限才能搜尋藍牙裝置'),
      ));
      return false;
    }
    if (Platform.isIOS) {
      final bt = await Permission.bluetooth.request();
      if (bt.isPermanentlyDenied) {
        _updateDiag(_diag.copyWith(
          state: _connectedSessions.isEmpty
              ? BleLinkState.error
              : BleLinkState.connected,
          statusDetail: '請前往 iPhone 設定開啟本 App 的藍牙權限',
        ));
        return false;
      }
      return true;
    }
    return true;
  }

  /// 開始搜尋智慧安全帽（支援在已連線既有設備時繼續搜尋並加入更多設備）
  Future<void> startScan({bool autoConnectMatched = false}) async {
    final permOk = await ensurePermissions();
    if (!permOk) return;

    var adapterState = await FlutterBluePlus.adapterState.first;
    if (adapterState != BluetoothAdapterState.on) {
      if (Platform.isAndroid) {
        try {
          await FlutterBluePlus.turnOn();
          adapterState = await FlutterBluePlus.adapterState
              .firstWhere((s) => s == BluetoothAdapterState.on)
              .timeout(const Duration(seconds: 4));
        } catch (_) {}
      }
      if (adapterState != BluetoothAdapterState.on) {
        _updateDiag(_diag.copyWith(
          state: _connectedSessions.isEmpty
              ? BleLinkState.error
              : BleLinkState.connected,
          statusDetail: '手機藍牙尚未開啟',
        ));
        return;
      }
    }

    final scanGen = ++_scanGeneration;
    _isScanning = true;
    _discoveredMap.clear();
    _devicesCtrl.add(const []);
    _publishAggregateState(
      overrideState: _connectedSessions.isEmpty
          ? BleLinkState.scanning
          : BleLinkState.connected,
      overrideDetail: _connectedSessions.isEmpty
          ? '正在搜尋智慧安全帽 (${BleConstants.deviceNamePrefix})...'
          : '已連線 ${_connectedSessions.length} 台，正在搜尋更多智慧安全帽...',
    );
    _log('開始掃描 BLE 裝置（目前在線 ${_connectedSessions.length} 台）');

    final autoConnected = await _seedKnownSystemHelmets(
      autoConnectMatched: autoConnectMatched,
    );
    if ((autoConnected && _connectedSessions.length >= BleConstants.maxConcurrentConnections) ||
        scanGen != _scanGeneration) {
      _isScanning = false;
      return;
    }

    await _scanSub?.cancel();
    _scanSub = FlutterBluePlus.onScanResults.listen((results) {
      if (scanGen != _scanGeneration) return;
      for (final r in results) {
        final name = r.device.platformName.isNotEmpty
            ? r.device.platformName
            : r.advertisementData.advName;
        final serviceMatch = r.advertisementData.serviceUuids.any(
          (u) => u.str.toLowerCase() == BleConstants.serviceUuid,
        );
        final nameMatch =
            name.toLowerCase().contains(
              BleConstants.deviceNamePrefix.toLowerCase(),
            ) ||
            name.toLowerCase().contains('helmet');

        if (!serviceMatch && !nameMatch) continue;

        final item = DiscoveredHelmet(
          id: r.device.remoteId.str,
          name: name.isNotEmpty ? name : BleConstants.deviceNamePrefix,
          rssi: r.rssi,
          hasHelmetService: serviceMatch,
          device: r.device,
        );
        _discoveredMap[item.id] = item;
        final sorted = _discoveredMap.values.toList()
          ..sort((a, b) => b.rssi.compareTo(a.rssi));
        _devicesCtrl.add(sorted);

        if (autoConnectMatched &&
            _connectedSessions.length < BleConstants.maxConcurrentConnections) {
          final existing = _sessions[item.id];
          final alreadyBusy =
              existing != null &&
              (existing.isConnected || existing.isConnecting);
          final allowedTarget =
              _savedDeviceIds.isEmpty || _savedDeviceIds.contains(item.id);
          if (!alreadyBusy && allowedTarget) {
            unawaited(connectToDevice(item));
            // 單裝置自動重連且已覆蓋所有已記憶設備時即可提早停掃
            if (_savedDeviceIds.length <= 1) {
              unawaited(stopScan());
              return;
            }
          }
        }
      }
    });

    final isAndroid12Plus = Platform.isAndroid && (_androidSdkInt ?? 31) >= 31;
    try {
      await FlutterBluePlus.startScan(
        withServices: autoConnectMatched
            ? [Guid(BleConstants.serviceUuid)]
            : const [],
        timeout: BleConstants.scanTimeout,
        androidScanMode: AndroidScanMode.lowLatency,
        androidUsesFineLocation: !isAndroid12Plus,
        androidCheckLocationServices: !isAndroid12Plus,
      );
      try {
        await FlutterBluePlus.isScanning
            .where((scanning) => !scanning)
            .first
            .timeout(BleConstants.scanTimeout + const Duration(seconds: 1));
      } catch (_) {}
      if (scanGen == _scanGeneration) {
        _isScanning = false;
        if (_connectedSessions.isEmpty) {
          _publishAggregateState(
            overrideState: BleLinkState.idle,
            overrideDetail: _discoveredMap.isEmpty
                ? '未找到 Helmet-S3，請確認安全帽已通電'
                : '已找到 ${_discoveredMap.length} 台智慧安全帽，可點選加入連線',
          );
        } else {
          _publishAggregateState();
        }
      }
    } catch (e) {
      if (scanGen != _scanGeneration) return;
      _isScanning = false;
      _log('掃描失敗: $e');
      _publishAggregateState(
        overrideState: _connectedSessions.isEmpty
            ? BleLinkState.error
            : BleLinkState.connected,
        overrideDetail: 'BLE 掃描發生錯誤：$e',
      );
    }
  }

  /// 優先從系統已連線或曾綁定的安全帽清單秒級匯入，支援多台同時接續
  Future<bool> _seedKnownSystemHelmets({
    required bool autoConnectMatched,
  }) async {
    var startedAny = false;
    try {
      final candidates = <BluetoothDevice>[
        ...FlutterBluePlus.connectedDevices,
        ...await FlutterBluePlus.systemDevices([
          Guid(BleConstants.serviceUuid),
        ]),
      ];
      final seen = <String>{};
      final toConnect = <DiscoveredHelmet>[];
      for (final d in candidates) {
        final id = d.remoteId.str;
        if (!seen.add(id)) continue;
        final name = d.platformName;
        final lower = name.toLowerCase();
        final matchesSaved = _savedDeviceIds.contains(id);
        final matchesName =
            lower.contains(BleConstants.deviceNamePrefix.toLowerCase()) ||
            lower.contains('helmet');
        if (!matchesSaved && !matchesName) continue;

        final item = DiscoveredHelmet(
          id: id,
          name: name.isNotEmpty
              ? name
              : (_savedDeviceNames[id] ?? BleConstants.deviceNamePrefix),
          rssi: -60,
          hasHelmetService: true,
          device: d,
        );
        _discoveredMap[id] = item;
        final existing = _sessions[id];
        final alreadyBusy =
            existing != null && (existing.isConnected || existing.isConnecting);
        if (autoConnectMatched && !alreadyBusy) {
          toConnect.add(item);
        }
      }
      if (_discoveredMap.isNotEmpty) {
        _devicesCtrl.add(_discoveredMap.values.toList());
      }
      for (final item in toConnect) {
        if (_activeConnectionCount() >= BleConstants.maxConcurrentConnections) {
          break;
        }
        _log('由系統已連線裝置秒速接續 ${item.name}');
        startedAny = true;
        unawaited(connectToDevice(item));
      }
    } catch (_) {}
    return startedAny;
  }

  int _activeConnectionCount() => _sessions.values
      .where(
        (s) =>
            s.id != _defaultTestSessionId &&
            (s.isConnected || s.isConnecting),
      )
      .length;

  Future<void> stopScan() async {
    ++_scanGeneration;
    _isScanning = false;
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
  }

  /// 由 iOS 背景喚醒（launchOptions[.bluetoothCentrals]）觸發，支援恢復多台系統外設
  Future<void> handleIosRestoredPeripherals(List<String> restoredIds) async {
    _log('iOS 背景 CoreBluetooth 喚醒通知 (${restoredIds.join(", ")})，查詢系統外設...');

    final uuidLikeIds = restoredIds
        .where(
          (id) =>
              id.isNotEmpty &&
              !id.toLowerCase().contains('restoreidentifier') &&
              !id.toLowerCase().contains('smarthelmet'),
        )
        .toSet();
    for (final id in uuidLikeIds) {
      if (!_savedDeviceIds.contains(id)) _savedDeviceIds.add(id);
    }

    var matchedAny = false;
    try {
      final candidates = <BluetoothDevice>[
        ...FlutterBluePlus.connectedDevices,
        ...await FlutterBluePlus.systemDevices([
          Guid(BleConstants.serviceUuid),
        ]),
      ];
      final seen = <String>{};
      for (final d in candidates) {
        final id = d.remoteId.str;
        if (!seen.add(id)) continue;
        final name = d.platformName.toLowerCase();
        final matches =
            uuidLikeIds.contains(id) ||
            _savedDeviceIds.contains(id) ||
            name.contains(BleConstants.deviceNamePrefix.toLowerCase()) ||
            name.contains('helmet');
        if (!matches) continue;
        if (_activeConnectionCount() >= BleConstants.maxConcurrentConnections) {
          break;
        }
        matchedAny = true;
        unawaited(
          connectToDevice(
            DiscoveredHelmet(
              id: id,
              name: d.platformName.isNotEmpty
                  ? d.platformName
                  : (_savedDeviceNames[id] ?? BleConstants.deviceNamePrefix),
              rssi: -65,
              hasHelmetService: true,
              device: d,
            ),
          ),
        );
      }
    } catch (e) {
      _log('iOS 系統外設接續失敗，改走背景重連: $e');
    }
    if (!matchedAny) {
      unawaited(reconnectAllSavedDevices());
    }
  }

  bool _hasConnectionSlot() =>
      _activeConnectionCount() < BleConstants.maxConcurrentConnections;

  /// 連線至指定安全帽設備（支援多台同時連線，不會斷開其他已連線設備）
  Future<bool> connectToDevice(DiscoveredHelmet target) async {
    final dev = target.device;
    if (dev == null) return false;

    final existing = _sessions[target.id];
    if (existing != null) {
      if (existing.isConnected) return true;
      if (existing.isConnecting) {
        _log('略過重複連線請求：${target.name} 正在連線中');
        return false;
      }
    }
    if (!_hasConnectionSlot()) {
      final msg =
          '最多可同時連線 ${BleConstants.maxConcurrentConnections} 台設備，請先中斷其中一台';
      _log(msg);
      _publishAggregateState(overrideDetail: msg);
      return false;
    }

    final session = _sessions.putIfAbsent(
      target.id,
      () => _BleDeviceSession(
        id: target.id,
        name: target.name,
        device: dev,
      ),
    );
    session.name = target.name;
    session.device = dev;
    session.isConnecting = true;
    session.manualDisconnect = false;
    session.reconnectTimer?.cancel();
    await session.connSub?.cancel();
    session.connSub = null;
    await _cleanupSessionResources(session);
    final link = session.linkGeneration;

    if (!_savedDeviceIds.contains(target.id)) {
      _savedDeviceIds.insert(0, target.id);
    }
    _savedDeviceNames[target.id] = target.name;

    session.cmdSeq = 0;
    session.telemetryReassembler.reset();
    session.oledReassembler.reset();
    session.ackReassembler.reset();
    session.telemetryReplayGuard.reset();
    session.oledReplayGuard.reset();

    session.snapshot = session.snapshot.copyWith(
      name: target.name,
      state: BleLinkState.connecting,
      clearRssi: true,
      negotiatedMtu: 23,
      clearLastPacketAt: true,
      clearDeviceInfo: true,
      authAuthorized: false,
      statusDetail: '正在連線至 ${target.name}...',
    );
    _publishAggregateState();
    _log('嘗試連線至 ${target.name} (${target.id})');

    var linkSeen = false;
    session.connSub = dev.connectionState.listen((connState) {
      if (link != session.linkGeneration) return;
      if (connState == BluetoothConnectionState.connected) {
        linkSeen = true;
      } else if (linkSeen &&
          connState == BluetoothConnectionState.disconnected) {
        _handleUnexpectedDisconnect(session);
      }
    });

    try {
      final alreadyLinked = FlutterBluePlus.connectedDevices.any(
        (d) => d.remoteId.str == target.id,
      );
      if (!alreadyLinked) {
        await dev.connect(
          license: License.nonprofit,
          timeout: BleConstants.connectTimeout,
          mtu: Platform.isAndroid ? BleConstants.targetMtu : null,
        );
      } else {
        _log('偵測到系統層已維持與 ${target.name} 之連線，直接接續探索服務');
      }

      linkSeen = true;
      if (link != session.linkGeneration) return false;
      await session.mtuSub?.cancel();
      session.mtuSub = dev.mtu.listen((mtu) {
        if (mtu > 0) {
          session.snapshot = session.snapshot.copyWith(negotiatedMtu: mtu);
          _publishAggregateState();
        }
      });

      var currentMtu = dev.mtuNow;
      if (Platform.isAndroid && currentMtu < BleConstants.targetMtu) {
        try {
          currentMtu = await dev.requestMtu(BleConstants.targetMtu, timeout: 4);
        } catch (_) {}
      }
      if (link != session.linkGeneration) return false;
      if (currentMtu > 0) {
        session.snapshot = session.snapshot.copyWith(negotiatedMtu: currentMtu);
      }

      if (Platform.isAndroid && session.lastConnectFailed) {
        try {
          await dev.clearGattCache();
          _log('已清除 ${target.name} 的 Android 舊 GATT 快取');
        } catch (_) {}
      }

      BluetoothService? findHelmetService(List<BluetoothService> list) {
        for (final s in list) {
          if (s.uuid.str.toLowerCase() == BleConstants.serviceUuid) return s;
        }
        return null;
      }

      var services = await dev.discoverServices();
      if (link != session.linkGeneration) return false;
      var helmetService = findHelmetService(services);
      if (helmetService == null && Platform.isAndroid) {
        try {
          await dev.clearGattCache();
          services = await dev.discoverServices();
          if (link != session.linkGeneration) return false;
          helmetService = findHelmetService(services);
        } catch (_) {}
      }

      if (helmetService == null) {
        throw Exception(
          '裝置未提供智慧安全帽 GATT Service (${BleConstants.serviceUuid})',
        );
      }

      void bindCharacteristics(BluetoothService svc) {
        session.telemetryChar = null;
        session.commandChar = null;
        session.navChar = null;
        session.oledChar = null;
        session.infoChar = null;
        session.ackChar = null;
        for (final c in svc.characteristics) {
          final uuid = c.uuid.str.toLowerCase();
          if (uuid == BleConstants.telemetryCharUuid) session.telemetryChar = c;
          if (uuid == BleConstants.commandCharUuid) session.commandChar = c;
          if (uuid == BleConstants.navigationCharUuid) session.navChar = c;
          if (uuid == BleConstants.oledMirrorCharUuid) session.oledChar = c;
          if (uuid == BleConstants.deviceInfoCharUuid) session.infoChar = c;
          if (uuid == BleConstants.ackEventCharUuid) session.ackChar = c;
        }
      }

      bindCharacteristics(helmetService);

      if (session.telemetryChar == null || session.commandChar == null) {
        throw Exception('缺少必要 Telemetry 或 Command Characteristic');
      }

      session.detectedProtoVersion = session.ackChar != null
          ? 4
          : (session.oledChar != null ? 3 : 2);

      String? infoJson;
      if (session.infoChar != null) {
        try {
          final infoBytes = await session.infoChar!.read();
          infoJson = utf8.decode(infoBytes, allowMalformed: true);
          if (link != session.linkGeneration) return false;
          try {
            final parsed = jsonDecode(infoJson);
            if (parsed is Map && parsed['proto'] is num) {
              session.detectedProtoVersion = (parsed['proto'] as num).toInt();
              session.adaptive =
                  parsed['adaptive'] == 1 && session.ackChar != null;
              session.secure = parsed['secure'] == 1;
              session.supportsHudSample = parsed['hudSample'] == 1;
            }
          } catch (_) {}
        } catch (e) {
          _log('${target.name} 讀取 DeviceInfo 失敗: $e');
        }
      }

      if (Platform.isAndroid &&
          session.detectedProtoVersion >= 4 &&
          session.ackChar == null) {
        _log('偵測 ${target.name} 已升級 V4 但 GATT 快取為舊版，重新刷新服務...');
        try {
          await dev.clearGattCache();
          services = await dev.discoverServices();
          if (link != session.linkGeneration) return false;
          final refreshed = findHelmetService(services);
          if (refreshed != null) {
            bindCharacteristics(refreshed);
            if (infoJson != null) {
              try {
                final parsed = jsonDecode(infoJson);
                if (parsed is Map) {
                  session.adaptive =
                      parsed['adaptive'] == 1 && session.ackChar != null;
                }
              } catch (_) {}
            }
          }
        } catch (_) {}
      }

      if (session.secure && Platform.isAndroid) {
        final currentBond = await dev.bondState.first.catchError(
          (_) => BluetoothBondState.none,
        );
        if (currentBond != BluetoothBondState.bonded) {
          session.snapshot = session.snapshot.copyWith(
            statusDetail: '正在與 ${target.name} 進行安全配對...',
          );
          _publishAggregateState();
          await dev.createBond(timeout: 20);
        }
      }
      if (link != session.linkGeneration) return false;

      await session.telemetrySub?.cancel();
      if (link != session.linkGeneration) return false;
      session.telemetrySub = session.telemetryChar!.onValueReceived.listen(
        (raw) => _onTelemetryRaw(session, raw),
      );
      await session.telemetryChar!.setNotifyValue(true);
      if (link != session.linkGeneration) return false;

      await session.oledSub?.cancel();
      if (session.oledChar != null) {
        session.oledSub = session.oledChar!.onValueReceived.listen(
          (raw) => _onOledRaw(session, raw),
        );
      }

      await session.ackSub?.cancel();
      if (session.ackChar != null) {
        session.ackSub = session.ackChar!.onValueReceived.listen(
          (raw) => _onAckRaw(session, raw),
        );
        await session.ackChar!.setNotifyValue(true);
        if (link != session.linkGeneration) return false;
      }

      session.reconnectAttempts = 0;
      session.lastConnectFailed = false;
      session.lastSyncProbeAt = null;
      session.connectedAt = DateTime.now();

      // 若尚無主設備或原主設備已斷線，自動將這台設為主設備
      if (_primaryDeviceId == null ||
          _sessions[_primaryDeviceId!]?.isConnected != true) {
        _primaryDeviceId = session.id;
      }

      session.snapshot = session.snapshot.copyWith(
        state: BleLinkState.connected,
        isDataStale: false,
        protocolVersion: session.detectedProtoVersion,
        deviceInfoJson: infoJson,
        isPrimary: session.id == _primaryDeviceId,
        statusDetail:
            '已連線至 ${target.name}（Protocol v${session.detectedProtoVersion}）',
      );
      _publishAggregateState();
      _log(
        '${target.name} BLE 連線與訂閱完成，Proto=v${session.detectedProtoVersion}, MTU=${session.snapshot.negotiatedMtu}（共 ${_connectedSessions.length} 台在線）',
      );

      _startLinkHealthChecks(session);

      if (session.detectedProtoVersion >= 4 && session.ackChar != null) {
        await performAuthHandshake(session.id);
      } else {
        session.snapshot = session.snapshot.copyWith(authAuthorized: true);
        _publishAggregateState();
      }

      if (link != session.linkGeneration) return false;
      session.connectionReady = true;
      _syncLinkPolicy(session);
      return true;
    } catch (e) {
      if (link != session.linkGeneration) return false;
      session.lastConnectFailed = true;
      final errText = e.toString();
      final isAuthError = RegExp(
        r'encrypt|auth|bond|137|insufficient|status\s*[:=]?\s*15\b',
        caseSensitive: false,
      ).hasMatch(errText);
      if (Platform.isAndroid && isAuthError) {
        try {
          await dev.clearGattCache();
        } catch (_) {}
      }
      _log('${target.name} BLE 連線失敗: $e');
      await _cleanupSessionResources(session);
      try {
        await dev.disconnect();
      } catch (_) {}
      session.snapshot = session.snapshot.copyWith(
        state: BleLinkState.error,
        authAuthorized: false,
        clearRssi: true,
        statusDetail: isAuthError
            ? '${target.name} 藍牙加密配對異常，請至系統藍牙「忘記裝置」後重連'
            : '${target.name} 連線失敗：$e',
      );
      _ensureValidPrimaryDevice();
      _publishAggregateState(
        overrideDetail: _connectedSessions.isEmpty
            ? session.snapshot.statusDetail
            : null,
      );
      if (_autoReconnectEnabled && !session.manualDisconnect) {
        _scheduleReconnect(session);
      }
      return false;
    } finally {
      session.isConnecting = false;
    }
  }

  /// V4 裝置授權配對握手（預設針對主設備，或指定 [deviceId]）
  Future<bool> performAuthHandshake([String? deviceId]) {
    final session = deviceId != null
        ? _sessions[deviceId]
        : _activePrimarySession;
    if (session == null) return Future.value(false);
    return session.handshake ??= _performAuthHandshake(session).whenComplete(
      () => session.handshake = null,
    );
  }

  Future<bool> _performAuthHandshake(_BleDeviceSession session) async {
    if (!session.isConnected || session.commandChar == null) return false;
    final ack = await _sendCommandWithAckOnSession(
      session,
      BleConstants.cmdAuthHandshake,
      0,
      retryOnUnauthorized: false,
    );
    if (ack != null && ack.isSuccess && ack.grantedToken != 0) {
      if (session.secure) {
        session.sessionToken = ack.grantedToken;
      } else if (_deviceTokens[session.id] != ack.grantedToken) {
        _deviceTokens[session.id] = ack.grantedToken;
        onAuthTokenGranted?.call(session.id, ack.grantedToken);
      }
      session.snapshot = session.snapshot.copyWith(
        authAuthorized: true,
        statusDetail: '已連線並完成 V4 裝置授權',
      );
      _publishAggregateState();
      _log('${session.name} V4 裝置授權完成');
      return true;
    }
    return false;
  }

  /// App 從背景切回前景時呼叫：喚醒所有已連線設備同步狀態，並對離線記憶設備嘗試重連
  Future<void> onAppResumed() async {
    for (final session in _connectedSessions) {
      unawaited(_sendCommandOnSession(session, BleConstants.cmdRequestSync, 0));
    }
    if (_autoReconnectEnabled) {
      unawaited(_reconnectOfflineSessions());
    }
  }

  Future<void> _reconnectOfflineSessions() async {
    for (final session in _sessions.values) {
      if (!session.manualDisconnect &&
          !session.isConnected &&
          !session.isConnecting &&
          session.id != _defaultTestSessionId) {
        // 切回前景時重置退避計數，避免乾等背景累積的 30 秒退避
        session.reconnectAttempts = 0;
        _scheduleReconnect(session, immediate: true);
      }
    }
    if (_connectedSessions.isEmpty && _savedDeviceIds.isNotEmpty) {
      final hasAnyActiveSession = _sessions.values.any(
        (s) => s.id != _defaultTestSessionId && !s.manualDisconnect,
      );
      if (!hasAnyActiveSession) {
        await reconnectAllSavedDevices();
      }
    }
  }

  /// 只中斷指定單台設備，不影響其他已連線設備
  Future<void> disconnectDevice(String deviceId, {bool manual = true}) async {
    final session = _sessions[deviceId];
    if (session == null) return;
    session.manualDisconnect = manual;
    session.reconnectTimer?.cancel();
    await _cleanupSessionResources(session);
    try {
      await session.device?.disconnect();
    } catch (_) {}
    if (manual) {
      _sessions.remove(deviceId);
    } else {
      session.snapshot = session.snapshot.copyWith(
        state: BleLinkState.disconnected,
        isDataStale: false,
        authAuthorized: false,
        clearRssi: true,
        statusDetail: '藍牙連線已中斷',
      );
    }
    _ensureValidPrimaryDevice();
    _publishAggregateState();
    _log(
      manual
          ? '已手動中斷 ${session.name} 藍牙連線（剩餘 ${_connectedSessions.length} 台在線）'
          : '${session.name} 藍牙連線中斷',
    );
  }

  /// 中斷全部已連線與連線中之安全帽設備
  Future<void> disconnect({bool manual = true}) async {
    await stopScan();
    final allSessions = _sessions.values.toList(growable: false);
    for (final session in allSessions) {
      session.manualDisconnect = manual;
      session.reconnectTimer?.cancel();
      await _cleanupSessionResources(session);
      try {
        await session.device?.disconnect();
      } catch (_) {}
    }
    if (manual) {
      _sessions.removeWhere((id, _) => id != _defaultTestSessionId);
      _primaryDeviceId = null;
    } else {
      for (final session in allSessions) {
        session.snapshot = session.snapshot.copyWith(
          state: BleLinkState.disconnected,
          isDataStale: false,
          authAuthorized: false,
          clearRssi: true,
          statusDetail: '藍牙連線已中斷',
        );
      }
    }
    _publishAggregateState(
      overrideState: BleLinkState.disconnected,
      overrideDetail: manual ? '已手動中斷全部藍牙連線' : '藍牙連線已中斷',
    );
    _log(manual ? '已手動中斷全部 BLE 連線' : 'BLE 連線已全部中斷');
  }

  /// 快速重連已記憶之裝置（支援多台同時並行重連）
  Future<bool> reconnectSavedDevice() => reconnectAllSavedDevices();

  Future<bool> reconnectAllSavedDevices() async {
    final permOk = await ensurePermissions();
    if (!permOk) return false;

    await _seedKnownSystemHelmets(autoConnectMatched: true);

    final targetIds = <String>{
      ..._savedDeviceIds,
      ..._sessions.keys.where((id) => id != _defaultTestSessionId),
    }.where((id) {
      final s = _sessions[id];
      return s == null || (!s.isConnected && !s.isConnecting);
    }).toList();

    if (targetIds.isEmpty) {
      if (_connectedSessions.isNotEmpty) return true;
      await startScan(autoConnectMatched: true);
      return _connectedSessions.isNotEmpty;
    }

    final attempts = <Future<bool>>[];
    for (final id in targetIds) {
      if (!_hasConnectionSlot()) {
        break;
      }
      final existing = _sessions[id];
      final dev = existing?.device ?? BluetoothDevice.fromId(id);
      final name =
          existing?.name ??
          _savedDeviceNames[id] ??
          BleConstants.deviceNamePrefix;
      _log('嘗試快速直連上次配對設備 $name ($id)');
      attempts.add(
        connectToDevice(
          DiscoveredHelmet(
            id: id,
            name: name,
            rssi: existing?.snapshot.rssi ?? -65,
            hasHelmetService: true,
            device: dev,
          ),
        ),
      );
    }
    final results = await Future.wait(attempts);
    if (results.any((ok) => ok) || _connectedSessions.isNotEmpty) {
      return true;
    }
    await startScan(autoConnectMatched: true);
    return _connectedSessions.isNotEmpty;
  }

  /// 送出遠端控制指令：
  /// - 指定 [deviceId]：僅發送給該裝置；
  /// - [broadcastToAll] 或緊急 [cmdDismiss] / [cmdNavClear]：並行廣播給全部已連線裝置；
  /// - 其餘情況：發送給主設備。
  Future<bool> sendCommand(
    int cmd, [
    int arg = 0,
    String? deviceId,
    bool broadcastToAll = false,
  ]) async {
    if (deviceId != null) {
      final session = _sessions[deviceId];
      if (session == null) return false;
      return _sendCommandOnSession(session, cmd, arg);
    }

    final shouldBroadcast =
        broadcastToAll ||
        cmd == BleConstants.cmdDismiss ||
        cmd == BleConstants.cmdNavClear;
    if (shouldBroadcast) {
      final targets = _connectedSessions;
      if (targets.isEmpty) return false;
      final results = await Future.wait(
        targets.map((s) => _sendCommandOnSession(s, cmd, arg)),
      );
      return results.any((ok) => ok);
    }

    final primary = _activePrimarySession;
    if (primary == null) return false;
    return _sendCommandOnSession(primary, cmd, arg);
  }

  Future<bool> _sendCommandOnSession(
    _BleDeviceSession session,
    int cmd,
    int arg,
  ) async {
    if (cmd == BleConstants.cmdNavClear) {
      session.navEpoch++;
      for (final receipt in session.navAcks.values) {
        if (!receipt.isCompleted) receipt.complete(false);
      }
      session.navAcks.clear();
    }
    if (!session.isConnected || session.commandChar == null) return false;
    if (session.detectedProtoVersion >= 4 && session.ackChar != null) {
      final ack = await _sendCommandWithAckOnSession(session, cmd, arg);
      return ack?.isSuccess ?? false;
    }
    final payload = session.detectedProtoVersion >= 3
        ? HelmetProtocol.encodeCommandV3(cmd, arg)
        : HelmetProtocol.encodeCommandV2(cmd, arg);
    final ok = await _enqueueWrite(session, session.commandChar!, payload);
    if (ok) {
      _updateDiag(_diag.copyWith(commandsSent: _diag.commandsSent + 1));
    }
    return ok;
  }

  /// 傳送 OLED 專用時間／時速資料至所有支援的已連線安全帽（定位權限、騎乘紀錄與導航流程維持原有管理）
  Future<void> syncHudDisplay({double? speedKmh}) async {
    final targets = _connectedSessions
        .where((s) => s.supportsHudSample)
        .toList(growable: false);
    if (targets.isEmpty) return;
    await Future.wait(
      targets.map((s) => _syncHudDisplayOnSession(s, speedKmh: speedKmh)),
    );
  }

  Future<void> _syncHudDisplayOnSession(
    _BleDeviceSession session, {
    double? speedKmh,
  }) async {
    final ch = session.commandChar;
    if (ch == null ||
        !session.supportsHudSample ||
        !session.isConnected ||
        !session.snapshot.authAuthorized ||
        session.sendingHudSample) {
      return;
    }
    final now = DateTime.now();
    final previous = session.lastHudSampleAt;
    final interval = speedKmh == null
        ? const Duration(minutes: 1)
        : const Duration(seconds: 1);
    if (previous != null &&
        !now.isBefore(previous) &&
        now.difference(previous) < interval) {
      return;
    }
    final generation = session.linkGeneration;
    session.sendingHudSample = true;
    try {
      final ok = await _enqueueWrite(
        session,
        ch,
        HelmetProtocol.encodeHudSample(
          systemTime: now,
          cmdSeq: (++session.cmdSeq) & 0xFFFF,
          authToken: _authTokenFor(session),
          speedKmh: speedKmh,
        ),
        expiresAt: now.add(const Duration(seconds: 1)),
      );
      if (ok && generation == session.linkGeneration) {
        session.lastHudSampleAt = now;
      }
    } finally {
      if (generation == session.linkGeneration) {
        session.sendingHudSample = false;
      }
    }
  }

  /// 發送 V4 指令並等待安全帽回傳對應序號之 ACK（含逾時重試與未授權自動重新握手）
  Future<BleAckEvent?> sendCommandWithAck(
    int cmd,
    int arg, {
    String? deviceId,
    bool retryOnUnauthorized = true,
  }) {
    final session = deviceId != null
        ? _sessions[deviceId]
        : _activePrimarySession;
    if (session == null) return Future.value(null);
    return _sendCommandWithAckOnSession(
      session,
      cmd,
      arg,
      retryOnUnauthorized: retryOnUnauthorized,
    );
  }

  Future<BleAckEvent?> _sendCommandWithAckOnSession(
    _BleDeviceSession session,
    int cmd,
    int arg, {
    bool retryOnUnauthorized = true,
  }) async {
    if (!session.isConnected || session.commandChar == null) return null;

    final link = session.linkGeneration;
    final deadline = DateTime.now().add(
      const Duration(milliseconds: BleConstants.defaultCommandTtlMs),
    );
    final mayRetry =
        session.adaptive ||
        const {
          BleConstants.cmdAuthHandshake,
          BleConstants.cmdRequestSync,
          BleConstants.cmdSetTelemetryHz,
          BleConstants.cmdNavClear,
        }.contains(cmd);
    final issuedAt = DateTime.now().millisecondsSinceEpoch;
    final originalSeq = (++session.cmdSeq) & 0xffff;
    for (int attempt = 0; attempt < (mayRetry ? 2 : 1); attempt++) {
      final ch = session.commandChar;
      if (ch == null || link != session.linkGeneration) return null;
      if (attempt > 0) _retries++;
      final seq = attempt == 0 || session.adaptive
          ? originalSeq
          : (++session.cmdSeq) & 0xffff;
      final payload = HelmetProtocol.encodeCommandV4(
        cmd: cmd,
        arg: arg,
        cmdSeq: seq,
        authToken: _authTokenFor(session),
        issuedAtMs: issuedAt,
      );

      final completer = Completer<BleAckEvent?>();
      session.pendingAcks[seq] = completer;
      session.pendingCommandCodes[seq] = cmd;

      try {
        final ok = await _enqueueWrite(
          session,
          ch,
          payload,
          urgent: cmd == BleConstants.cmdDismiss,
          expiresAt: deadline,
        );
        if (link != session.linkGeneration) return null;
        if (!ok) continue;
        _updateDiag(_diag.copyWith(commandsSent: _diag.commandsSent + 1));
        final ack = await completer.future.timeout(
          BleConstants.commandAckTimeout,
        );
        if (ack == null || link != session.linkGeneration) return null;
        if (ack.status == BleAckStatus.rejectedBadCrc &&
            mayRetry &&
            attempt == 0) {
          continue;
        }
        if (ack.status == BleAckStatus.rejectedUnauthorized &&
            retryOnUnauthorized &&
            cmd != BleConstants.cmdAuthHandshake) {
          _log('${session.name} 指令 0x${cmd.toRadixString(16)} 未授權，自動重新握手');
          final reAuth = await performAuthHandshake(session.id);
          if (reAuth) {
            return await _sendCommandWithAckOnSession(
              session,
              cmd,
              arg,
              retryOnUnauthorized: false,
            );
          }
        }
        return ack;
      } on TimeoutException {
        _updateDiag(_diag.copyWith(
          ackFailures: _diag.ackFailures + 1,
          lastAckSummary:
              '${session.name} #$seq 等待 ACK 逾時 (第 ${attempt + 1} 次)',
        ));
        _log('${session.name} 指令 #$seq (0x${cmd.toRadixString(16)}) ACK 逾時');
      } on StateError catch (e) {
        _updateDiag(_diag.copyWith(
          ackFailures: _diag.ackFailures + 1,
          lastAckSummary: '${session.name} #$seq 因連線中斷取消',
        ));
        _log('${session.name} 指令 #$seq 因 BLE 斷線安全取消: ${e.message}');
        return null;
      } catch (e) {
        _updateDiag(_diag.copyWith(
          ackFailures: _diag.ackFailures + 1,
          lastAckSummary: '${session.name} #$seq 等待 ACK 異常中斷',
        ));
        _log('${session.name} 指令 #$seq ACK 例外: $e');
        return null;
      } finally {
        if (session.pendingAcks[seq] == completer) {
          session.pendingAcks.remove(seq);
          session.pendingCommandCodes.remove(seq);
        }
      }
    }
    return null;
  }

  /// 透過 BLE 同步廣播導航轉向指令至所有已連線的 ESP32-S3 安全帽 OLED
  Future<bool> sendNavigationInstruction(NavInstructionPayload nav) async {
    final targets = _connectedSessions
        .where((s) => s.navChar != null)
        .toList(growable: false);
    if (targets.isEmpty) return false;
    final results = await Future.wait(
      targets.map((s) => _sendNavigationOnSession(s, nav)),
    );
    return results.any((ok) => ok);
  }

  Future<bool> _sendNavigationOnSession(
    _BleDeviceSession session,
    NavInstructionPayload nav,
  ) async {
    final ch = session.navChar;
    if (!session.isConnected || ch == null || session.navWriting) return false;
    session.navWriting = true;
    final link = session.linkGeneration;
    final expiresAt = DateTime.now().add(Duration(milliseconds: nav.ttlMs));
    final epoch = session.navEpoch;
    final usesAck = session.adaptive;
    final receipt = usesAck ? Completer<bool>() : null;
    if (receipt != null) session.navAcks[nav.seq] = receipt;
    try {
      final enriched = NavInstructionPayload(
        navState: nav.navState,
        maneuver: nav.maneuver,
        turnDistanceMeters: nav.turnDistanceMeters,
        remainingDistanceMeters: nav.remainingDistanceMeters,
        etaMinutes: nav.etaMinutes,
        seq: nav.seq,
        roadHintAscii: nav.roadHintAscii,
        issuedAtMs: DateTime.now().millisecondsSinceEpoch,
        ttlMs: nav.ttlMs,
        authToken: _authTokenFor(session),
        routeFlags: nav.routeFlags,
      );

      final payload = session.detectedProtoVersion >= 4
          ? HelmetProtocol.encodeNavInstructionV4(enriched)
          : HelmetProtocol.encodeNavInstructionV3(enriched);

      final maxAtt = (session.snapshot.negotiatedMtu - 3).clamp(20, 512);
      final frames = HelmetProtocol.frameForMtu(
        payload: payload,
        packetType: BleConstants.pktNav,
        maxAttPayload: maxAtt,
        msgId: (++session.outgoingMsgId) & 0xFF,
      );

      for (final f in frames) {
        if (link != session.linkGeneration || epoch != session.navEpoch) {
          return false;
        }
        final ok = await _enqueueWrite(session, ch, f, expiresAt: expiresAt);
        if (!ok) return false;
        if (frames.length > 1) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }
      _updateDiag(_diag.copyWith(navPacketsSent: _diag.navPacketsSent + 1));
      return receipt == null ||
          await receipt.future.timeout(
            BleConstants.commandAckTimeout,
            onTimeout: () => false,
          );
    } finally {
      if (session.navAcks[nav.seq] == receipt) session.navAcks.remove(nav.seq);
      session.navWriting = false;
    }
  }

  /// 單裝置獨立序列化 GATT 寫入佇列（各設備互不阻塞）
  Future<bool> _enqueueWrite(
    _BleDeviceSession session,
    BluetoothCharacteristic ch,
    Uint8List data, {
    bool urgent = false,
    DateTime? expiresAt,
  }) {
    final result = Completer<bool>();
    if (session.writes.length >= 24 && !urgent) return Future.value(false);
    session.writes.add((
      ch: ch,
      data: data,
      urgent: urgent,
      result: result,
      expiresAt: expiresAt ?? DateTime.now().add(const Duration(seconds: 5)),
    ));
    if (!session.writing) unawaited(_drainWrites(session));
    return result.future;
  }

  Future<void> _drainWrites(_BleDeviceSession session) async {
    session.writing = true;
    try {
      while (session.writes.isNotEmpty) {
        final urgent = session.writes.indexWhere((w) => w.urgent);
        final write = session.writes.removeAt(urgent >= 0 ? urgent : 0);
        final link = session.linkGeneration;
        var sent = false;
        if (session.isConnected && DateTime.now().isBefore(write.expiresAt)) {
          try {
            await write.ch.write(
              write.data,
              withoutResponse:
                  !write.ch.properties.write &&
                  write.ch.properties.writeWithoutResponse,
              timeout: 2,
            );
            sent = link == session.linkGeneration;
            if (sent) {
              _txFrames++;
              _txBytes += write.data.length;
            }
          } catch (_) {
            _log('${session.name} BLE GATT 寫入失敗');
          }
        }
        write.result.complete(sent);
      }
    } finally {
      session.writing = false;
    }
  }

  void _countReceived(List<int> raw) {
    _rxFrames++;
    _rxBytes += raw.length;
  }

  void _countCrc(List<int> packet, int type, List<int> supportedLengths) {
    if (!supportedLengths.contains(packet.length) || packet[1] != type) return;
    final end = packet.length - 2;
    if (HelmetProtocol.crc16Ccitt(packet, end) !=
        (packet[end] | (packet[end + 1] << 8))) {
      _crcErrors++;
    }
  }

  void _onTelemetryRaw(_BleDeviceSession session, List<int> raw) {
    _countReceived(raw);
    final assembled = session.telemetryReassembler.feed(raw);
    if (assembled == null) return;

    final parsed = HelmetProtocol.decodeTelemetry(assembled);
    if (parsed == null) {
      _countCrc(assembled, BleConstants.pktTelemetry, const [60, 76]);
      _updateDiag(_diag.copyWith(packetErrors: _diag.packetErrors + 1));
      _log('${session.name} Telemetry 封包校驗失敗（len=${assembled.length}）');
      return;
    }

    if (parsed.protocolVersion >= 3 &&
        !session.telemetryReplayGuard.accept(parsed.seq)) {
      _updateDiag(
        _diag.copyWith(replayPacketsDropped: _diag.replayPacketsDropped + 1),
      );
      return;
    }

    if (parsed.protocolVersion >= 3) {
      final previous = session.lastSeq;
      if (previous != null) {
        final gap = ((parsed.seq - previous) & 0xffff) - 1;
        if (gap > 0 && gap <= 512) _lostPackets += gap;
      }
      session.lastSeq = parsed.seq;
    }

    session.detectedProtoVersion = parsed.protocolVersion;
    session.snapshot = session.snapshot.copyWith(
      protocolVersion: parsed.protocolVersion,
      authAuthorized: parsed.protocolVersion >= 4
          ? parsed.authSessionValid
          : session.snapshot.authAuthorized,
      isDataStale: false,
      lastPacketAt: parsed.receivedAt,
      lastTelemetry: parsed,
    );

    final isPrimary =
        session.id == _primaryDeviceId || session.id == _defaultTestSessionId;
    _updateDiag(
      _diag.copyWith(
        packetsReceived: _diag.packetsReceived + 1,
        protocolVersion: isPrimary
            ? parsed.protocolVersion
            : _diag.protocolVersion,
        authAuthorized: isPrimary
            ? session.snapshot.authAuthorized
            : _diag.authAuthorized,
        isDataStale: isPrimary ? false : _diag.isDataStale,
        lastPacketAt: isPrimary ? parsed.receivedAt : _diag.lastPacketAt,
      ),
    );
    _emitConnectedDevices();

    if (!_deviceTelemetryCtrl.isClosed) {
      _deviceTelemetryCtrl.add((
        deviceId: session.id,
        deviceName: session.name,
        telemetry: parsed,
      ));
    }
    if (isPrimary && !_telemetryCtrl.isClosed) {
      _telemetryCtrl.add(parsed);
    }

    if (isPrimary && session.oledChar == null && _desiredPolicy.mirror) {
      final fallbackFrame = OledMirrorFrame.fromTelemetryFallback(
        parsed,
        bleConnected: true,
      );
      session.snapshot = session.snapshot.copyWith(
        lastOledFrame: fallbackFrame,
      );
      if (!_oledCtrl.isClosed) _oledCtrl.add(fallbackFrame);
    }
  }

  void _onOledRaw(_BleDeviceSession session, List<int> raw) {
    _countReceived(raw);
    final assembled = session.oledReassembler.feed(raw);
    if (assembled == null) return;

    final frame = HelmetProtocol.decodeOledFrame(assembled);
    if (frame == null) {
      _countCrc(assembled, BleConstants.pktOled, const [156, 164]);
      _updateDiag(_diag.copyWith(packetErrors: _diag.packetErrors + 1));
      _log('${session.name} OLED Mirror 封包校驗失敗（len=${assembled.length}）');
      return;
    }

    if (!session.oledReplayGuard.accept(frame.seq)) {
      _updateDiag(
        _diag.copyWith(replayPacketsDropped: _diag.replayPacketsDropped + 1),
      );
      return;
    }

    session.snapshot = session.snapshot.copyWith(lastOledFrame: frame);
    _updateDiag(
      _diag.copyWith(oledFramesReceived: _diag.oledFramesReceived + 1),
    );
    if ((session.id == _primaryDeviceId ||
            session.id == _defaultTestSessionId) &&
        !_oledCtrl.isClosed) {
      _oledCtrl.add(frame);
    }
  }

  void _onAckRaw(_BleDeviceSession session, List<int> raw) {
    _countReceived(raw);
    final assembled = session.ackReassembler.feed(raw);
    if (assembled == null) return;

    final ack = HelmetProtocol.decodeAckV4(assembled);
    if (ack == null) {
      _countCrc(assembled, BleConstants.pktAck, const [24]);
      _updateDiag(_diag.copyWith(packetErrors: _diag.packetErrors + 1));
      _log('${session.name} ACK 封包 CRC 校驗失敗（len=${assembled.length}）');
      return;
    }

    if (ack.refPktType == BleConstants.pktNav) {
      final receipt = session.navAcks[ack.ackSeq];
      if (receipt != null && !receipt.isCompleted) {
        receipt.complete(ack.isSuccess);
      }
    }
    final commandCode = session.pendingCommandCodes[ack.ackSeq];
    final waiter =
        ack.refPktType == BleConstants.pktCommand &&
            (commandCode == null || commandCode == ack.cmdCode)
        ? session.pendingAcks[ack.ackSeq]
        : null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete(ack);
    }

    _updateDiag(_diag.copyWith(
      acksReceived: _diag.acksReceived + 1,
      ackFailures: ack.isSuccess ? _diag.ackFailures : _diag.ackFailures + 1,
      lastAckSummary:
          '${session.name} #${ack.ackSeq} ${ack.status.labelZh}${ack.eventId > 0 ? " (evt#${ack.eventId})" : ""}',
    ));
    if (!_deviceAckCtrl.isClosed) {
      _deviceAckCtrl.add((
        deviceId: session.id,
        deviceName: session.name,
        ack: ack,
      ));
    }
    if (!_ackCtrl.isClosed) {
      _ackCtrl.add(ack);
    }
  }

  void _handleUnexpectedDisconnect(_BleDeviceSession session) {
    if (session.manualDisconnect) return;
    _log('偵測到 ${session.name} 非預期斷線（安全帽端將自動作廢過期導航並維持獨立安全監控）');
    unawaited(_cleanupSessionResources(session));
    session.snapshot = session.snapshot.copyWith(
      state: _autoReconnectEnabled
          ? BleLinkState.reconnecting
          : BleLinkState.disconnected,
      authAuthorized: false,
      clearRssi: true,
      isDataStale: false,
      statusDetail: _autoReconnectEnabled
          ? '${session.name} 連線中斷，準備自動重新連線...'
          : '${session.name} 連線已中斷',
    );
    _ensureValidPrimaryDevice();
    _publishAggregateState();
    if (_autoReconnectEnabled) {
      _scheduleReconnect(session);
    }
  }

  void _scheduleReconnect(_BleDeviceSession session, {bool immediate = false}) {
    session.reconnectTimer?.cancel();
    if (session.manualDisconnect ||
        !_autoReconnectEnabled ||
        _diag.adapterState == BluetoothAdapterState.off) {
      return;
    }

    final delaySec = computeReconnectDelaySec(
      session.reconnectAttempts,
      immediate: immediate,
    );
    session.reconnectAttempts++;
    _log('${session.name} 將於 $delaySec 秒後自動重連（第 ${session.reconnectAttempts} 次）');

    session.reconnectTimer = Timer(
      Duration(
        seconds: delaySec,
        milliseconds: immediate ? 0 : _random.nextInt(500),
      ),
      () async {
        if (session.manualDisconnect || session.isConnected) return;
        if (session.isConnecting) {
          _scheduleReconnect(session);
          return;
        }
        session.snapshot = session.snapshot.copyWith(
          state: BleLinkState.reconnecting,
          statusDetail: '${session.name} 自動重連中（第 ${session.reconnectAttempts} 次）...',
        );
        _publishAggregateState();
        final dev = session.device ?? BluetoothDevice.fromId(session.id);
        await connectToDevice(
          DiscoveredHelmet(
            id: session.id,
            name: session.name,
            rssi: -70,
            hasHelmetService: true,
            device: dev,
          ),
        );
      },
    );
  }

  void _startLinkHealthChecks(_BleDeviceSession session) {
    session.healthTimer?.cancel();
    session.lastRssiPollAt = null;
    session.lastSyncProbeAt = null;
    session.healthTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!session.isConnected || session.device == null) return;
      unawaited(_syncHudDisplayOnSession(session));
      final now = DateTime.now();
      final age = now.difference(
        session.snapshot.lastPacketAt ?? session.connectedAt,
      );
      final mode = session.appliedPolicy?.mode;
      final staleTimeout =
          mode?.staleTimeout ?? BleConstants.telemetryStaleTimeout;
      final deadMs = (staleTimeout.inMilliseconds * 3).clamp(14000, 30000);
      final deadTimeout = Duration(milliseconds: deadMs);
      final action = evaluateLinkHealth(
        silentDuration: age,
        staleTimeout: staleTimeout,
        deadTimeout: deadTimeout,
        canAutoRecover: _autoReconnectEnabled && !session.manualDisconnect,
      );
      final stale = action != BleHealthAction.healthy;
      if (stale != session.snapshot.isDataStale) {
        session.snapshot = session.snapshot.copyWith(
          isDataStale: stale,
          statusDetail: stale
              ? '${session.name} 已超過 ${age.inSeconds} 秒未收到有效資料'
              : '已連線至 ${session.name}',
        );
        _publishAggregateState();
        if (stale) _log('${session.name} 遙測封包逾時（${age.inMilliseconds} ms）');
      }

      if (action == BleHealthAction.recoverReconnect &&
          !session.recoveringDeadLink) {
        session.recoveringDeadLink = true;
        _log('${session.name} 超過 ${age.inSeconds} 秒無回音，判定殭屍連線，主動斷開並重連...');
        final deadDev = session.device;
        try {
          await _cleanupSessionResources(session);
          try {
            await deadDev?.disconnect();
          } catch (_) {}
          session.snapshot = session.snapshot.copyWith(
            state: BleLinkState.reconnecting,
            authAuthorized: false,
            clearRssi: true,
            isDataStale: true,
            statusDetail: '${session.name} 長時間無回應，正在自動重連...',
          );
          _ensureValidPrimaryDevice();
          _publishAggregateState();
          _scheduleReconnect(session, immediate: true);
        } finally {
          session.recoveringDeadLink = false;
        }
        return;
      }

      if (action == BleHealthAction.probeSync && session.connectionReady) {
        final lastProbe = session.lastSyncProbeAt;
        if (lastProbe == null ||
            now.difference(lastProbe) >= const Duration(seconds: 4)) {
          session.lastSyncProbeAt = now;
          unawaited(
            _sendCommandOnSession(session, BleConstants.cmdRequestSync, 0),
          );
        }
      }

      final lastPoll = session.lastRssiPollAt;
      final interval = switch (mode) {
        PowerMode.standby => const Duration(seconds: 15),
        PowerMode.sensors => const Duration(seconds: 2),
        _ => const Duration(seconds: 4),
      };
      if (session.rssiInFlight ||
          (lastPoll != null && now.difference(lastPoll) < interval)) {
        return;
      }
      final link = session.linkGeneration;
      session.lastRssiPollAt = now;
      session.rssiInFlight = true;
      try {
        final rssi = await session.device!.readRssi(timeout: 2);
        if (link == session.linkGeneration) {
          session.snapshot = session.snapshot.copyWith(rssi: rssi);
          _publishAggregateState();
        }
      } catch (_) {
      } finally {
        session.rssiInFlight = false;
      }
    });
  }

  void _ensureValidPrimaryDevice() {
    if (_primaryDeviceId != null &&
        _sessions[_primaryDeviceId!]?.isConnected == true) {
      return;
    }
    final nextConnected = _connectedSessions;
    if (nextConnected.isNotEmpty) {
      final promoted = nextConnected.first;
      _primaryDeviceId = promoted.id;
      _log('原主安全帽已離線，自動切換主設備為 ${promoted.name}');
      _syncLinkPolicy(promoted);
      if (promoted.snapshot.lastTelemetry != null && !_telemetryCtrl.isClosed) {
        _telemetryCtrl.add(promoted.snapshot.lastTelemetry!);
      }
      if (promoted.snapshot.lastOledFrame != null && !_oledCtrl.isClosed) {
        _oledCtrl.add(promoted.snapshot.lastOledFrame!);
      }
    } else {
      _primaryDeviceId = null;
    }
  }

  void _publishAggregateState({
    BleLinkState? overrideState,
    String? overrideDetail,
  }) {
    final activeList = _connectedSessions;
    final primary = _activePrimarySession;
    final count = activeList.length;

    if (count > 0 && primary != null) {
      final detail =
          overrideDetail ??
          (count == 1
              ? primary.snapshot.statusDetail
              : '已同時連線 $count 台設備（主：${primary.name} · v${primary.snapshot.protocolVersion}）');
      _updateDiag(
        _diag.copyWith(
          state: overrideState ?? BleLinkState.connected,
          connectedCount: count,
          primaryDeviceId: _primaryDeviceId,
          deviceId: primary.id,
          deviceName: primary.name,
          rssi: primary.snapshot.rssi,
          clearRssi: primary.snapshot.rssi == null,
          negotiatedMtu: primary.snapshot.negotiatedMtu,
          protocolVersion: primary.snapshot.protocolVersion,
          authAuthorized: primary.snapshot.authAuthorized,
          isDataStale: primary.snapshot.isDataStale,
          lastPacketAt: primary.snapshot.lastPacketAt,
          deviceInfoJson: primary.snapshot.deviceInfoJson,
          clearDeviceInfo: primary.snapshot.deviceInfoJson == null,
          statusDetail: detail,
        ),
      );
    } else {
      final fallbackState =
          overrideState ??
          (_isScanning
              ? BleLinkState.scanning
              : primary?.snapshot.state ?? BleLinkState.idle);
      final fallbackDetail =
          overrideDetail ??
          primary?.snapshot.statusDetail ??
          '等待連線至 Helmet-S3';
      _updateDiag(
        _diag.copyWith(
          state: fallbackState,
          connectedCount: 0,
          clearPrimaryDeviceId: true,
          deviceId: primary?.id,
          clearDeviceId: primary == null,
          deviceName: primary?.name,
          clearDeviceName: primary == null,
          clearRssi: true,
          authAuthorized: false,
          isDataStale: false,
          statusDetail: fallbackDetail,
        ),
      );
    }
    _emitConnectedDevices();
  }

  void _emitConnectedDevices() {
    if (!_connectedDevicesCtrl.isClosed) {
      _connectedDevicesCtrl.add(connectedDevices);
    }
  }

  Future<void> _cleanupSessionResources(_BleDeviceSession session) async {
    ++session.linkGeneration;
    session.connectionReady = false;
    session.adaptive = false;
    session.secure = false;
    session.supportsHudSample = false;
    session.sendingHudSample = false;
    session.lastHudSampleAt = null;
    session.sessionToken = 0;
    session.lastSyncProbeAt = null;
    for (final receipt in session.navAcks.values) {
      if (!receipt.isCompleted) receipt.complete(false);
    }
    session.navAcks.clear();
    session.mirrorSubscribed = false;
    session.appliedPolicy = null;
    session.appliedAndroidPriority = null;
    session.lastSeq = null;
    session.healthTimer?.cancel();
    session.telemetryReplayGuard.reset();
    session.oledReplayGuard.reset();
    session.telemetryReassembler.reset();
    session.oledReassembler.reset();
    session.ackReassembler.reset();
    session.cmdSeq = 0;
    for (final c in session.pendingAcks.values) {
      if (!c.isCompleted) c.complete(null);
    }
    session.pendingAcks.clear();
    session.pendingCommandCodes.clear();
    for (final write in session.writes) {
      if (!write.result.isCompleted) write.result.complete(false);
    }
    session.writes.clear();
    final subs = [
      session.telemetrySub,
      session.oledSub,
      session.ackSub,
      session.mtuSub,
    ];
    session.telemetrySub = session.oledSub = session.ackSub = null;
    session.mtuSub = null;
    session.telemetryChar =
        session.commandChar =
            session.navChar =
                session.oledChar = session.infoChar = session.ackChar = null;
    await Future.wait(
      subs.whereType<StreamSubscription<dynamic>>().map((sub) => sub.cancel()),
    );
  }

  _BleDeviceSession _ensureDefaultTestSession() {
    return _sessions.putIfAbsent(
      _defaultTestSessionId,
      () => _BleDeviceSession(
        id: _defaultTestSessionId,
        name: BleConstants.deviceNamePrefix,
      ),
    );
  }

  /// 單元測試專用：直接餵入原始或分片 Telemetry 封包驗證解碼、防重放與統計
  @visibleForTesting
  void ingestTelemetryBytesForTest(List<int> raw) =>
      _onTelemetryRaw(_ensureDefaultTestSession(), raw);

  /// 單元測試專用：針對指定裝置 ID 餵入 Telemetry 封包驗證多設備並發獨立防重放與事件推送
  @visibleForTesting
  void ingestTelemetryForDeviceForTest(String deviceId, List<int> raw) {
    final session = _sessions[deviceId];
    if (session == null) return;
    _onTelemetryRaw(session, raw);
  }

  /// 單元測試專用：直接餵入 V4 ACK 封包驗證對應 pending Completer 解鎖
  @visibleForTesting
  void ingestAckBytesForTest(List<int> raw) =>
      _onAckRaw(_ensureDefaultTestSession(), raw);

  /// 單元測試專用：模擬等待指定 seq 之 ACK，驗證斷線清理不會外洩未捕捉 StateError
  @visibleForTesting
  Future<BleAckEvent?> awaitPendingAckSafelyForTest(
    int seq, {
    Duration timeout = const Duration(milliseconds: 500),
  }) async {
    final session = _ensureDefaultTestSession();
    final completer = Completer<BleAckEvent?>();
    session.pendingAcks[seq] = completer;
    try {
      final ack = await completer.future.timeout(timeout);
      session.pendingAcks.remove(seq);
      return ack;
    } on TimeoutException {
      session.pendingAcks.remove(seq);
      return null;
    } on StateError {
      session.pendingAcks.remove(seq);
      return null;
    } catch (_) {
      session.pendingAcks.remove(seq);
      return null;
    }
  }

  /// 單元測試專用：模擬非預期藍牙斷線並執行連線清理與防重放重置
  @visibleForTesting
  Future<void> triggerUnexpectedDisconnectForTest() async {
    final session = _ensureDefaultTestSession();
    session.manualDisconnect = false;
    await _cleanupSessionResources(session);
    session.snapshot = session.snapshot.copyWith(
      state: _autoReconnectEnabled
          ? BleLinkState.reconnecting
          : BleLinkState.disconnected,
      authAuthorized: false,
      clearRssi: true,
      isDataStale: false,
      statusDetail: '連線中斷（測試模擬斷線）',
    );
    _publishAggregateState(
      overrideState: _autoReconnectEnabled
          ? BleLinkState.reconnecting
          : BleLinkState.disconnected,
      overrideDetail: '連線中斷（測試模擬斷線）',
    );
  }

  /// 單元測試專用：註冊模擬已連線設備，驗證多設備同時在線、上限與主設備切換邏輯
  @visibleForTesting
  bool registerConnectedDeviceForTest({
    required String id,
    required String name,
    int protocolVersion = 4,
    int rssi = -60,
    HelmetTelemetry? telemetry,
  }) {
    if (_sessions[id]?.isConnected != true && !_hasConnectionSlot()) {
      return false;
    }
    final session = _sessions.putIfAbsent(
      id,
      () => _BleDeviceSession(id: id, name: name),
    );
    session.name = name;
    session.detectedProtoVersion = protocolVersion;
    session.connectionReady = true;
    if (_primaryDeviceId == null ||
        _sessions[_primaryDeviceId!]?.isConnected != true) {
      _primaryDeviceId = id;
    }
    session.snapshot = session.snapshot.copyWith(
      name: name,
      state: BleLinkState.connected,
      rssi: rssi,
      protocolVersion: protocolVersion,
      authAuthorized: true,
      isDataStale: false,
      isPrimary: id == _primaryDeviceId,
      lastTelemetry: telemetry,
      statusDetail: '已連線至 $name（測試模擬）',
    );
    _publishAggregateState();
    return true;
  }

  /// 單元測試專用：模擬單台設備斷線（驗證主設備斷線自動遞補其他在線設備）
  @visibleForTesting
  Future<void> disconnectDeviceForTest(
    String deviceId, {
    bool unexpected = false,
  }) async {
    final session = _sessions[deviceId];
    if (session == null) return;
    if (unexpected) {
      _handleUnexpectedDisconnect(session);
    } else {
      await disconnectDevice(deviceId, manual: true);
    }
  }

  void _updateDiag(BleDiagnostics next) {
    _diag = next;
    if (!_diagCtrl.isClosed) _diagCtrl.add(next);
  }

  void _log(String msg) {
    final ts = DateTime.now().toIso8601String().substring(11, 19);
    if (!_logCtrl.isClosed) _logCtrl.add('[$ts] $msg');
  }

  Future<void> dispose() async {
    await _adapterSub?.cancel();
    await _scanSub?.cancel();
    for (final session in _sessions.values.toList(growable: false)) {
      session.reconnectTimer?.cancel();
      await session.connSub?.cancel();
      await _cleanupSessionResources(session);
    }
    _sessions.clear();
    await _diagCtrl.close();
    await _devicesCtrl.close();
    await _connectedDevicesCtrl.close();
    await _telemetryCtrl.close();
    await _deviceTelemetryCtrl.close();
    await _oledCtrl.close();
    await _ackCtrl.close();
    await _deviceAckCtrl.close();
    await _logCtrl.close();
  }
}
