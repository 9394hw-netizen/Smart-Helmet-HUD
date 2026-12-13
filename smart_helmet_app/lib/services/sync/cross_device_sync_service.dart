import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'native_lan_discovery_bridge.dart';
import 'sync_crypto.dart';
import 'sync_protocol.dart';

/// 跨裝置連動省電策略模式
enum SyncPowerProfile {
  /// 前景運作：動態退避探索（4s -> 12s -> 20s）＋即時差異同步＋自動重連
  foregroundActive('前景即時'),

  /// 背景低耗電（導航／安全帽連線／錄製中）：停用 UDP 廣播，僅維持既有連線與低頻差異同步
  backgroundLowPower('背景低耗電'),

  /// 背景暫停（手機無任務待機）：暫停區網與中繼 Socket，零背景耗電，回前景立即自動恢復
  backgroundPaused('背景省電暫停');

  final String labelZh;
  const SyncPowerProfile(this.labelZh);
}

/// 遠端中繼伺服器連線狀態
enum RelayConnectionState {
  disabled('未設定中繼'),
  connecting('中繼連線中…'),
  connected('遠端中繼已連線'),
  reconnecting('中繼重連中…'),
  error('中繼連線失敗');

  final String labelZh;
  const RelayConnectionState(this.labelZh);
}

/// 跨裝置同步事件（交由 Provider 層處理導航接力、資料合併與遠端指令）
sealed class SyncIncomingEvent {
  const SyncIncomingEvent();
}

class SyncPeerListChangedEvent extends SyncIncomingEvent {
  final List<SyncPeerSnapshot> peers;
  const SyncPeerListChangedEvent(this.peers);
}

class SyncNavHandoffEvent extends SyncIncomingEvent {
  final NavHandoffPayload handoff;
  const SyncNavHandoffEvent(this.handoff);
}

class SyncDataBundleEvent extends SyncIncomingEvent {
  final String fromDeviceId;
  final String fromDeviceName;
  final DataSyncBundle bundle;
  const SyncDataBundleEvent({
    required this.fromDeviceId,
    required this.fromDeviceName,
    required this.bundle,
  });
}

class SyncDataRequestedEvent extends SyncIncomingEvent {
  final String fromDeviceId;
  const SyncDataRequestedEvent(this.fromDeviceId);
}

class SyncRemoteCommandEvent extends SyncIncomingEvent {
  final SyncRemoteCommand command;
  const SyncRemoteCommandEvent(this.command);
}

class SyncStatusChangedEvent extends SyncIncomingEvent {
  final bool running;
  final bool pausedForBackground;
  final int? wsPort;
  final List<String> localAddresses;
  final RelayConnectionState relayState;
  final String? relayError;
  final SyncPowerProfile powerProfile;
  const SyncStatusChangedEvent({
    required this.running,
    required this.pausedForBackground,
    required this.wsPort,
    required this.localAddresses,
    required this.relayState,
    required this.powerProfile,
    this.relayError,
  });
}

class _PeerSocketEntry {
  final WebSocket socket;
  final String? remoteAddress;
  final ({String host, int port})? dialedEndpoint;
  final String localNonce = SyncGroupKey.generateNonceHex();
  String? deviceId;
  String? pendingPeerId;
  String? pendingPeerNonce;
  String? pendingDeviceName;
  String? pendingPlatform;
  int? pendingWsPort;
  bool sentAuthAck = false;
  bool verified = false;
  SyncSessionCipher? cipher;
  DateTime lastSeenAt = DateTime.now();
  final handshake = Completer<bool>();
  Timer? handshakeTimer;
  StreamSubscription<dynamic>? sub;

  _PeerSocketEntry(this.socket, {this.remoteAddress, this.dialedEndpoint});
}

class _RelayPeerSession {
  final String peerId;
  String peerNonce;
  String deviceName;
  String platform;
  bool sentAuthAck = false;
  bool verified = false;
  SyncSessionCipher? cipher;
  DateTime lastSeenAt = DateTime.now();

  _RelayPeerSession({
    required this.peerId,
    required this.peerNonce,
    required this.deviceName,
    required this.platform,
  });
}

/// 跨平台即時連動引擎（純 Dart dart:io ＋ 原生 Bonjour/NSD，支援 iOS / Android / macOS）：
/// 1. 協定 v2：PBKDF2-HMAC-SHA256 密鑰派生、雙向隨機 Nonce 挑戰-回應與 Encrypt-then-MAC 端對端加密；
/// 2. 雙軌區網自動探索：原生 Bonjour（iOS/macOS）＋ NSD（Android）免額外憑證自動互連，搭配動態退避 UDP 探索；
/// 3. 差異簽章推播（狀態有變化才立即送出，無變化僅每 15 秒送一次保活，省電 85%+）；
/// 4. 手機背景智慧降頻／暫停，回前景自動偵測休眠斷線並快速重建伺服器與重連記憶夥伴。
class CrossDeviceSyncService {
  String _deviceId = '';
  String _deviceName = '';
  String _platform = SyncProtocol.currentPlatformKey();
  String _roomDigest = '';
  SyncGroupKey? _groupKey;
  String _relayUrl = '';
  int _preferredWsPort = SyncProtocol.defaultWsPort;
  bool _enableUdpDiscovery = true;
  bool _configured = false;
  bool _running = false;
  bool _pausedForBackground = false;
  bool _disposed = false;
  int _msgSeq = 0;
  int _transportEpoch = 0;
  Future<void> _transportChanges = Future<void>.value();
  final _pendingDials = <String, Future<bool>>{};
  int? _relayConnectingEpoch;
  DateTime? _relayLastSeenAt;
  String _relayLocalNonce = '';
  final Map<String, _RelayPeerSession> _relaySessions = {};
  final NativeLanDiscoveryBridge _nativeLanDiscovery =
      NativeLanDiscoveryBridge();

  SyncPowerProfile _powerProfile = SyncPowerProfile.foregroundActive;
  DateTime? _startedAt;
  DateTime? _lastSnapshotSentAt;
  String? _lastSnapshotDigest;

  HttpServer? _wsServer;
  RawDatagramSocket? _udpSocket;
  Timer? _beaconTimer;
  Timer? _housekeepingTimer;
  Timer? _relayReconnectTimer;
  Timer? _relayPingTimer;

  WebSocket? _relaySocket;
  StreamSubscription<dynamic>? _relaySub;
  RelayConnectionState _relayState = RelayConnectionState.disabled;
  String? _relayError;
  int _relayBackoffSec = 3;

  final List<_PeerSocketEntry> _lanSockets = [];
  final Map<String, SyncPeerSnapshot> _peers = {};
  final Map<String, ({String host, int port})> _knownLanEndpoints = {};
  final Map<String, Timer> _lanReconnectTimers = {};
  final Map<String, int> _lanReconnectAttempts = {};
  ({String host, int port})? _manualPeerEndpoint;

  final Map<String, DateTime> _dialCooldown = {};
  final Map<String, DateTime> _discoveredFirstSeen = {};
  final ListQueue<String> _seenMsgIds = ListQueue<String>();
  final Set<String> _seenMsgIdSet = {};
  List<String> _localAddresses = const [];
  SyncPeerSnapshot? _latestLocalSnapshot;

  final _eventCtrl = StreamController<SyncIncomingEvent>.broadcast();

  Stream<SyncIncomingEvent> get events => _eventCtrl.stream;
  bool get isRunning => _running;
  bool get isPausedForBackground => _pausedForBackground;
  SyncPowerProfile get powerProfile => _powerProfile;
  int? get boundWsPort => _wsServer?.port;
  List<String> get localAddresses => List.unmodifiable(_localAddresses);
  RelayConnectionState get relayState => _relayState;
  String? get relayError => _relayError;
  List<SyncPeerSnapshot> get peers => List.unmodifiable(_peers.values);

  /// 依目前省電策略與連線狀態計算下一次 UDP 探索間隔（大幅降低無線電喚醒頻率）
  static Duration computeDiscoveryInterval({
    required SyncPowerProfile profile,
    required bool hasPeers,
    required Duration elapsedSinceStart,
  }) {
    if (profile != SyncPowerProfile.foregroundActive) {
      return Duration.zero; // 背景模式一律不發送 UDP 廣播
    }
    if (hasPeers) return const Duration(seconds: 20);
    if (elapsedSinceStart < const Duration(seconds: 30)) {
      return const Duration(seconds: 4);
    }
    return const Duration(seconds: 12);
  }

  /// 計算區網夥伴斷線自動重連延遲（指數退避上限 30 秒）
  static int computeLanReconnectDelaySec(int attempt) {
    final exp = attempt.clamp(0, 4);
    return (2 << exp).clamp(2, 30);
  }

  String _nextMsgId() =>
      '${_deviceId}_${DateTime.now().microsecondsSinceEpoch}_${++_msgSeq}';

  void updateLocalSnapshot(SyncPeerSnapshot snapshot, {bool force = false}) {
    _latestLocalSnapshot = snapshot;
    if (_running) {
      broadcastStateSnapshot(snapshot, force: force);
    }
  }

  Future<void> _changeTransports(Future<void> Function() action) {
    final change = _transportChanges.then((_) => action());
    _transportChanges = change.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return change;
  }

  bool _isCurrentTransport(int epoch) =>
      !_disposed && _running && epoch == _transportEpoch;

  /// 啟動區網直連與（若已設定）遠端中繼連線
  Future<void> start({
    required String deviceId,
    required String deviceName,
    required String groupCode,
    String? platformOverride,
    String relayUrl = '',
    int preferredWsPort = SyncProtocol.defaultWsPort,
    bool enableUdpDiscovery = true,
  }) => _changeTransports(() async {
    if (_disposed) return;
    await _stop();
    if (_disposed) return;
    final cleanCode = SyncProtocol.normalizeGroupCode(groupCode);
    if (cleanCode.length < 4) {
      _configured = false;
      _emitStatus();
      return;
    }

    _deviceId = deviceId;
    _deviceName = deviceName;
    _platform = platformOverride ?? SyncProtocol.currentPlatformKey();
    final key = await _deriveGroupKey(cleanCode);
    if (_disposed) return;
    _groupKey = key;
    _roomDigest = _groupKey!.roomDigest;
    _relayUrl = relayUrl.trim();
    _preferredWsPort = preferredWsPort;
    _enableUdpDiscovery = enableUdpDiscovery;
    _configured = true;
    _pausedForBackground = false;
    _powerProfile = SyncPowerProfile.foregroundActive;

    await _startTransports();
  });

  // 工作者只捕捉配對碼，連線、方向序號與防重放視窗仍由原本的執行緒持有。
  static Future<SyncGroupKey> _deriveGroupKey(String code) =>
      Isolate.run(() => SyncGroupKey.derive(code));

  Future<void> _startTransports({List<String>? addresses}) async {
    if (_disposed || !_configured) return;
    _running = true;
    _startedAt = DateTime.now();
    _lastSnapshotDigest = null;
    _lastSnapshotSentAt = null;

    _localAddresses = addresses ?? await _enumerateLocalIpv4Addresses();
    await _startWsServer(_preferredWsPort);
    if (_enableUdpDiscovery &&
        _powerProfile == SyncPowerProfile.foregroundActive) {
      await _startUdpDiscovery();
      await _startNativeLanDiscovery();
    }

    _housekeepingTimer?.cancel();
    _housekeepingTimer = Timer.periodic(
      const Duration(seconds: 6),
      (_) => _runHousekeeping(),
    );

    if (_relayUrl.isNotEmpty) {
      _relayBackoffSec = 3;
      unawaited(_connectRelay());
    } else {
      _relayState = RelayConnectionState.disabled;
      _relayError = null;
    }

    final endpoints = {..._knownLanEndpoints.values, ?_manualPeerEndpoint};
    for (final endpoint in endpoints) {
      unawaited(
        _dialLanPeer(endpoint.host, endpoint.port, bypassCooldown: true),
      );
    }
    _emitStatus();
  }

  /// 切換省電策略（前景即時 / 背景低耗電 / 背景省電暫停）
  Future<void> setPowerProfile(SyncPowerProfile next) =>
      _changeTransports(() async {
        if (_disposed || _powerProfile == next) return;
        _powerProfile = next;
        if (!_configured) {
          _emitStatus();
          return;
        }

        if (next == SyncPowerProfile.backgroundPaused) {
          _pausedForBackground = true;
          await _stopTransports(clearRememberedPeers: false);
          _emitStatus();
          return;
        }

        if (_pausedForBackground || !_running) {
          _pausedForBackground = false;
          await _startTransports();
          return;
        }

        if (next == SyncPowerProfile.backgroundLowPower) {
          // 背景低耗電：立刻關閉 UDP 廣播與 Bonjour/NSD 掃描，僅保留既有連線與中繼
          _stopUdpDiscovery();
          await _nativeLanDiscovery.stop();
        } else if (next == SyncPowerProfile.foregroundActive) {
          if (_enableUdpDiscovery && _udpSocket == null) {
            await _startUdpDiscovery();
          } else {
            _scheduleNextBeacon(immediate: true);
          }
          if (_enableUdpDiscovery) {
            await _startNativeLanDiscovery();
          }
        }
        _emitStatus();
      });

  /// App 從背景切回前景時呼叫：恢復暫停的通道、偵測休眠半開 Socket 並立刻重連夥伴與中繼
  Future<void> onAppResumed() => _changeTransports(() async {
    if (_disposed || !_configured) return;
    _powerProfile = SyncPowerProfile.foregroundActive;
    _startedAt = DateTime.now();

    if (_pausedForBackground || !_running) {
      _pausedForBackground = false;
      await _startTransports();
      return;
    }

    // 確認本機區網伺服器與 IP 在休眠後仍然健康
    if (await _applyNetworkChange(await _enumerateLocalIpv4Addresses())) return;
    if (_wsServer == null) {
      await _startWsServer(_preferredWsPort);
    }

    // 清理已關閉或休眠半開的區網 Socket
    final now = DateTime.now();
    for (final entry in List<_PeerSocketEntry>.from(_lanSockets)) {
      if (entry.socket.readyState != WebSocket.open ||
          now.difference(entry.lastSeenAt) > const Duration(seconds: 35)) {
        await _handleLanDisconnected(entry, scheduleReconnect: false);
      }
    }

    // 歸零重連退避，立刻嘗試重連所有已記憶的區網夥伴與手動位址
    _lanReconnectAttempts.clear();
    _dialCooldown.clear();
    final endpointsToRedial = <String, ({String host, int port})>{
      ..._knownLanEndpoints,
    };
    if (_manualPeerEndpoint != null) {
      endpointsToRedial['_manual'] = _manualPeerEndpoint!;
    }
    for (final entry in endpointsToRedial.entries) {
      final peerId = entry.key;
      final alreadyOpen =
          peerId != '_manual' &&
          _lanSockets.any(
            (s) =>
                s.deviceId == peerId &&
                s.verified &&
                s.socket.readyState == WebSocket.open,
          );
      if (!alreadyOpen) {
        unawaited(
          _dialLanPeer(
            entry.value.host,
            entry.value.port,
            bypassCooldown: true,
          ),
        );
      }
    }

    // 喚醒 UDP 與原生 Bonjour/NSD 探索並立即補送一次廣播
    if (_enableUdpDiscovery) {
      if (_udpSocket == null) {
        await _startUdpDiscovery();
      } else {
        _sendUdpBeacon();
        _scheduleNextBeacon();
      }
      await _startNativeLanDiscovery();
    }

    // 檢查遠端中繼連線；若休眠時中斷立刻歸零退避重連
    if (_relayUrl.isNotEmpty &&
        (_relaySocket == null ||
            _relaySocket!.readyState != WebSocket.open ||
            (_relayLastSeenAt != null &&
                now.difference(_relayLastSeenAt!) >
                    const Duration(seconds: 60)))) {
      final relay = _relaySocket;
      if (relay != null) _handleRelayDropped(relay);
      _relayBackoffSec = 3;
      unawaited(_connectRelay());
    }

    // 對所有在線夥伴強制推播一次最新快照
    if (_latestLocalSnapshot != null && _peers.isNotEmpty) {
      broadcastStateSnapshot(_latestLocalSnapshot!, force: true);
    }
    _emitStatus();
  });

  Future<void> _stopTransports({required bool clearRememberedPeers}) async {
    _running = false;
    _transportEpoch++;
    _pendingDials.clear();
    _stopUdpDiscovery();
    await _nativeLanDiscovery.stop();
    _housekeepingTimer?.cancel();
    _housekeepingTimer = null;
    _relayReconnectTimer?.cancel();
    _relayReconnectTimer = null;
    _relayPingTimer?.cancel();
    _relayPingTimer = null;
    for (final timer in _lanReconnectTimers.values) {
      timer.cancel();
    }
    _lanReconnectTimers.clear();
    _lanReconnectAttempts.clear();

    await _closeRelaySocket();
    final entries = List<_PeerSocketEntry>.of(_lanSockets);
    _lanSockets.clear();
    await Future.wait(entries.map(_closeLanEntry));

    try {
      await _wsServer?.close(force: true);
    } catch (_) {}
    _wsServer = null;

    _peers.clear();
    _dialCooldown.clear();
    _discoveredFirstSeen.clear();
    if (clearRememberedPeers) {
      _knownLanEndpoints.clear();
      _manualPeerEndpoint = null;
      _seenMsgIds.clear();
      _seenMsgIdSet.clear();
      _latestLocalSnapshot = null;
    }
    _relayState = RelayConnectionState.disabled;
    _relayError = null;
    if (!_disposed) {
      _emitPeers();
    }
  }

  /// 完全停止所有區網與中繼連線並釋放資源
  Future<void> stop() => _changeTransports(_stop);

  Future<void> _stop() async {
    _configured = false;
    _groupKey = null;
    _roomDigest = '';
    _pausedForBackground = false;
    await _stopTransports(clearRememberedPeers: true);
    if (!_disposed) {
      _emitStatus();
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await stop();
    await _eventCtrl.close();
  }

  /// 手動輸入 IP 或 IP:Port 建立區網直連（並記住位址以供斷線自動重連）
  Future<bool> connectManualPeer(String hostPort) async {
    if (!_running) return false;
    final trimmed = hostPort.trim();
    if (trimmed.isEmpty) return false;
    String host = trimmed;
    int port = SyncProtocol.defaultWsPort;
    if (trimmed.startsWith('ws://') || trimmed.startsWith('wss://')) {
      final parsed = Uri.tryParse(trimmed);
      if (parsed == null || parsed.host.isEmpty) return false;
      host = parsed.host;
      port = parsed.hasPort ? parsed.port : SyncProtocol.defaultWsPort;
    } else if (trimmed.contains(':')) {
      final parts = trimmed.split(':');
      host = parts.first.trim();
      port = int.tryParse(parts.last.trim()) ?? SyncProtocol.defaultWsPort;
    }
    if (host.isEmpty || port <= 0 || port > 65535) return false;
    _manualPeerEndpoint = (host: host, port: port);
    return _dialLanPeer(host, port, bypassCooldown: true);
  }

  /// 差異推播狀態快照：有變化才立即送出（最高 1 Hz），無變化時每 15 秒送一次保活
  bool broadcastStateSnapshot(SyncPeerSnapshot snapshot, {bool force = false}) {
    _latestLocalSnapshot = snapshot;
    if (!_running) return false;
    final now = DateTime.now();
    final digest = snapshot.stateDigest();
    final changed = digest != _lastSnapshotDigest;
    final heartbeatInterval =
        _powerProfile == SyncPowerProfile.backgroundLowPower
        ? const Duration(seconds: 18)
        : const Duration(seconds: 15);
    final minInterval = _powerProfile == SyncPowerProfile.backgroundLowPower
        ? const Duration(seconds: 4)
        : const Duration(milliseconds: 900);

    if (!force && _lastSnapshotSentAt != null) {
      final elapsed = now.difference(_lastSnapshotSentAt!);
      if (!changed && elapsed < heartbeatInterval) {
        return false;
      }
      if (changed && !snapshot.isUrgentAlarm && elapsed < minInterval) {
        return false;
      }
    }

    _lastSnapshotDigest = digest;
    _lastSnapshotSentAt = now;
    _sendEnvelope(type: 'state_snapshot', payload: snapshot.toPayloadJson());
    return true;
  }

  void sendNavHandoff(NavHandoffPayload handoff, {String? targetDeviceId}) {
    if (!_running) return;
    _sendEnvelope(
      type: 'nav_handoff',
      targetDeviceId: targetDeviceId,
      payload: handoff.toJson(),
    );
  }

  void sendRemoteCommand(SyncRemoteCommand cmd) {
    if (!_running) return;
    _sendEnvelope(
      type: 'remote_command',
      targetDeviceId: cmd.targetDeviceId,
      payload: cmd.toJson(),
    );
  }

  void requestDataSync({String? targetDeviceId}) {
    if (!_running) return;
    _sendEnvelope(
      type: 'data_sync_request',
      targetDeviceId: targetDeviceId,
      payload: {'deviceId': _deviceId, 'deviceName': _deviceName},
    );
  }

  Future<bool> sendDataSyncBundle(
    DataSyncBundle bundle, {
    String? targetDeviceId,
  }) async {
    if (!_running) return false;
    final epoch = _transportEpoch;
    final encoded = await DataSyncBundle.encodeForTransport(bundle);
    for (final batch in encoded.batches) {
      if (!_isCurrentTransport(epoch)) return false;
      _sendEnvelope(
        type: 'data_sync_bundle',
        targetDeviceId: targetDeviceId,
        payload: {'deviceName': _peerLabel(_deviceName, '連動裝置'), ...batch},
      );
      if (encoded.batches.length > 1) await Future<void>.delayed(Duration.zero);
    }
    return encoded.complete && _isCurrentTransport(epoch);
  }

  // ==================== 區網 WebSocket 伺服器 ====================
  Future<void> _startWsServer(int preferredPort) async {
    Future<HttpServer?> tryBind(int port) async {
      try {
        return await HttpServer.bind(
          InternetAddress.anyIPv4,
          port,
          shared: true,
        );
      } catch (_) {
        return null;
      }
    }

    var server = await tryBind(preferredPort);
    if (server == null && preferredPort != 0) {
      server = await tryBind(0);
    }
    if (server == null || !_running || _disposed) {
      await server?.close(force: true);
      return;
    }
    _wsServer = server;
    unawaited(_serveWsRequests(server));
  }

  Future<void> _serveWsRequests(HttpServer server) async {
    try {
      await for (final req in server) {
        if (!_running || !identical(server, _wsServer)) {
          req.response.statusCode = HttpStatus.serviceUnavailable;
          await req.response.close();
          break;
        }
        if (req.uri.path == '/ws' &&
            WebSocketTransformer.isUpgradeRequest(req)) {
          if (_lanSockets.length >= 24) {
            req.response.statusCode = HttpStatus.serviceUnavailable;
            await req.response.close();
            continue;
          }
          try {
            final remoteIp = req.connectionInfo?.remoteAddress.address;
            final ws = await WebSocketTransformer.upgrade(
              req,
              maxPayloadLength: SyncProtocol.maxMessageBytes,
            );
            if (!_running || !identical(server, _wsServer)) {
              unawaited(_closeSocket(ws));
              continue;
            }
            _attachLanSocket(ws, remoteAddress: remoteIp);
          } catch (_) {}
        } else if (req.uri.path == '/health') {
          req.response
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'ok': true,
                'app': SyncProtocol.appTag,
                'platform': _platform,
              }),
            );
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      }
    } catch (_) {}
  }

  Future<bool> _dialLanPeer(
    String host,
    int port, {
    bool bypassCooldown = false,
  }) async {
    if (!_running || _disposed) return false;
    final endpoint = (host: host, port: port);
    if (_lanSockets.any(
      (entry) =>
          entry.verified &&
          entry.socket.readyState == WebSocket.open &&
          (entry.dialedEndpoint == endpoint ||
              _knownLanEndpoints[entry.deviceId] == endpoint),
    )) {
      return true;
    }
    final uri = Uri(scheme: 'ws', host: host, port: port, path: '/ws');
    final key = uri.toString();
    final pending = _pendingDials[key];
    if (pending != null) return pending;
    if (_pendingDials.length >= 8 || _lanSockets.length >= 24) return false;

    final now = DateTime.now();
    final lastDial = _dialCooldown[key];
    if (!bypassCooldown &&
        lastDial != null &&
        now.difference(lastDial) < const Duration(seconds: 3)) {
      return false;
    }

    _dialCooldown[key] = now;
    final epoch = _transportEpoch;
    final attempt = _openLanPeer(uri, endpoint, epoch);
    _pendingDials[key] = attempt;
    try {
      return await attempt;
    } finally {
      if (identical(_pendingDials[key], attempt)) _pendingDials.remove(key);
    }
  }

  Future<bool> _openLanPeer(
    Uri uri,
    ({String host, int port}) endpoint,
    int epoch,
  ) async {
    try {
      final ws = await _openSocket(uri.toString(), const Duration(seconds: 4));
      if (!_isCurrentTransport(epoch) || _lanSockets.length >= 24) {
        unawaited(_closeSocket(ws));
        return false;
      }
      final entry = _attachLanSocket(
        ws,
        remoteAddress: uri.authority,
        dialedEndpoint: endpoint,
      );
      return await entry.handshake.future;
    } catch (_) {
      return false;
    }
  }

  Future<WebSocket> _openSocket(String url, Duration timeout) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final socket = await WebSocket.connect(
        url,
        customClient: client,
        maxPayloadLength: SyncProtocol.maxMessageBytes,
      ).timeout(timeout);
      client.close();
      return socket;
    } catch (_) {
      client.close(force: true);
      rethrow;
    }
  }

  static Future<void> _closeSocket(WebSocket socket) async {
    try {
      await socket.close().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  _PeerSocketEntry _attachLanSocket(
    WebSocket ws, {
    String? remoteAddress,
    ({String host, int port})? dialedEndpoint,
  }) {
    ws.pingInterval = const Duration(seconds: 15);
    final entry = _PeerSocketEntry(
      ws,
      remoteAddress: remoteAddress,
      dialedEndpoint: dialedEndpoint,
    );
    _lanSockets.add(entry);
    entry.handshakeTimer = Timer(const Duration(seconds: 6), () {
      unawaited(_handleLanDisconnected(entry, scheduleReconnect: false));
    });
    entry.sub = ws.listen(
      (data) {
        if (data is String) {
          _handleLanMessage(entry, data);
        }
      },
      onDone: () => unawaited(_handleLanDisconnected(entry)),
      onError: (_) => unawaited(_handleLanDisconnected(entry)),
      cancelOnError: true,
    );

    // 連線後立即送出 v2 hello 挑戰封包（僅含隨機 Nonce 與房號，不含固定憑證）
    final hello = SyncEnvelope(
      type: 'hello',
      msgId: _nextMsgId(),
      originDeviceId: _deviceId,
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
      payload: {
        'deviceId': _deviceId,
        'deviceName': _deviceName,
        'platform': _platform,
        'room': _roomDigest,
        'nonce': entry.localNonce,
        if (_wsServer?.port != null) 'wsPort': _wsServer!.port,
      },
    );
    _safeSendRaw(ws, jsonEncode(hello.toJson()));
    return entry;
  }

  void _sendLanAuthAck(
    _PeerSocketEntry entry,
    String peerId,
    String peerNonce,
  ) {
    final groupKey = _groupKey;
    if (groupKey == null || entry.sentAuthAck) return;
    final mac = groupKey.computeAuthMac(
      originId: _deviceId,
      peerId: peerId,
      originNonce: entry.localNonce,
      peerNonce: peerNonce,
    );
    entry.sentAuthAck = true;
    _sendToSocket(
      entry.socket,
      type: 'auth_ack',
      targetDeviceId: peerId,
      payload: {
        'deviceId': _deviceId,
        'deviceName': _deviceName,
        'platform': _platform,
        'nonce': entry.localNonce,
        'peerNonce': peerNonce,
        'mac': mac,
        if (_wsServer?.port != null) 'wsPort': _wsServer!.port,
      },
    );
  }

  void _handleLanMessage(_PeerSocketEntry entry, String raw) {
    if (!_running || !_lanSockets.contains(entry)) return;
    final env = SyncEnvelope.tryParse(raw);
    if (env == null || env.originDeviceId == _deviceId) return;

    if (env.type == 'hello') {
      if (entry.verified) return;
      final groupKey = _groupKey;
      final room = env.payload['room'];
      final peerNonce = env.payload['nonce'];
      if (groupKey == null ||
          room != _roomDigest ||
          !SyncGroupKey.isValidNonceHex(peerNonce)) {
        unawaited(_handleLanDisconnected(entry, scheduleReconnect: false));
        return;
      }
      final peerId = env.originDeviceId;
      if (entry.pendingPeerId != null && entry.pendingPeerId != peerId) {
        unawaited(_handleLanDisconnected(entry, scheduleReconnect: false));
        return;
      }
      entry.pendingPeerId = peerId;
      entry.pendingPeerNonce = peerNonce as String;
      entry.pendingDeviceName = _peerLabel(env.payload['deviceName'], '連動裝置');
      entry.pendingPlatform = _peerLabel(env.payload['platform'], 'unknown');
      final rawWsPort = env.payload['wsPort'];
      if (rawWsPort is int && rawWsPort > 0 && rawWsPort <= 65535) {
        entry.pendingWsPort = rawWsPort;
      }
      _sendLanAuthAck(entry, peerId, peerNonce);
      return;
    }

    if (env.type == 'auth_ack') {
      if (entry.verified) return;
      final groupKey = _groupKey;
      final originNonce = env.payload['nonce'];
      final echoedPeerNonce = env.payload['peerNonce'];
      final mac = env.payload['mac'];
      final peerId = env.originDeviceId;
      if (groupKey == null ||
          echoedPeerNonce != entry.localNonce ||
          !SyncGroupKey.isValidNonceHex(originNonce) ||
          mac is! String ||
          (entry.pendingPeerId != null && entry.pendingPeerId != peerId) ||
          (entry.pendingPeerNonce != null &&
              entry.pendingPeerNonce != originNonce)) {
        unawaited(_handleLanDisconnected(entry, scheduleReconnect: false));
        return;
      }
      final ok = groupKey.verifyAuthMac(
        originId: peerId,
        peerId: _deviceId,
        originNonce: originNonce as String,
        peerNonce: entry.localNonce,
        receivedMac: mac,
      );
      if (!ok) {
        unawaited(_handleLanDisconnected(entry, scheduleReconnect: false));
        return;
      }

      // 若對方 auth_ack 先於 hello 抵達，補記身分並立刻回送我們的 auth_ack
      entry.pendingPeerId ??= peerId;
      entry.pendingPeerNonce ??= originNonce;
      entry.pendingDeviceName ??= _peerLabel(env.payload['deviceName'], '連動裝置');
      entry.pendingPlatform ??= _peerLabel(env.payload['platform'], 'unknown');
      final rawWsPort = env.payload['wsPort'];
      if (entry.pendingWsPort == null &&
          rawWsPort is int &&
          rawWsPort > 0 &&
          rawWsPort <= 65535) {
        entry.pendingWsPort = rawWsPort;
      }
      if (!entry.sentAuthAck) {
        _sendLanAuthAck(entry, peerId, originNonce);
      }

      for (final other in List<_PeerSocketEntry>.of(_lanSockets)) {
        if (identical(other, entry) || other.deviceId != peerId) continue;
        // Both devices choose the same physical connection if they dial at once.
        final preferOutgoing = _deviceId.compareTo(peerId) < 0;
        final preferNew =
            (entry.dialedEndpoint != null) == preferOutgoing &&
            (other.dialedEndpoint != null) != preferOutgoing;
        if (other.socket.readyState == WebSocket.open && !preferNew) {
          if (!entry.handshake.isCompleted) entry.handshake.complete(true);
          unawaited(_handleLanDisconnected(entry, scheduleReconnect: false));
          return;
        }
        _lanSockets.remove(other);
        unawaited(_closeLanEntry(other));
      }

      entry.deviceId = peerId;
      entry.verified = true;
      entry.cipher = groupKey.deriveSessionCipher(
        localId: _deviceId,
        peerId: peerId,
        localNonce: entry.localNonce,
        peerNonce: originNonce,
      );
      entry.lastSeenAt = DateTime.now();
      entry.handshakeTimer?.cancel();
      if (!entry.handshake.isCompleted) entry.handshake.complete(true);

      // 記住夥伴可重連的區網端點（支援非預期斷線自動重連）
      if (entry.dialedEndpoint != null) {
        _knownLanEndpoints[peerId] = entry.dialedEndpoint!;
      } else {
        final peerWsPort = entry.pendingWsPort;
        final remoteIp = entry.remoteAddress?.split(':').first;
        if (remoteIp != null &&
            remoteIp.isNotEmpty &&
            peerWsPort != null &&
            peerWsPort > 0 &&
            peerWsPort <= 65535) {
          _knownLanEndpoints[peerId] = (host: remoteIp, port: peerWsPort);
        }
      }
      _lanReconnectTimers.remove(peerId)?.cancel();
      _lanReconnectAttempts.remove(peerId);

      _upsertBasicPeer(
        deviceId: peerId,
        deviceName: entry.pendingDeviceName ?? '連動裝置',
        platform: entry.pendingPlatform ?? 'unknown',
        transport: SyncTransportKind.lanDirect,
        remoteAddress: entry.remoteAddress,
      );

      // 有夥伴連上後即時調整探索頻率至低頻（20s）省電
      _scheduleNextBeacon();

      if (_latestLocalSnapshot != null) {
        _sendEncryptedToLanEntry(
          entry,
          type: 'state_snapshot',
          targetDeviceId: peerId,
          payload: _latestLocalSnapshot!.toPayloadJson(),
        );
      }
      _sendEncryptedToLanEntry(
        entry,
        type: 'data_sync_request',
        targetDeviceId: peerId,
        payload: {'deviceId': _deviceId, 'deviceName': _deviceName},
      );
      return;
    }

    // 已認證後的業務通訊一律只接受 v2 加密封包（拒絕任何明文業務封包）
    if (!entry.verified ||
        entry.cipher == null ||
        env.originDeviceId != entry.deviceId ||
        env.type != 'enc') {
      return;
    }
    final innerEnv = _decryptAndParseEnvelope(
      cipher: entry.cipher!,
      outerEnv: env,
    );
    if (innerEnv == null) return;
    entry.lastSeenAt = DateTime.now();
    _receiveVerifiedEnvelope(
      innerEnv,
      transport: SyncTransportKind.lanDirect,
      remoteAddress: entry.remoteAddress,
    );
  }

  Future<void> _handleLanDisconnected(
    _PeerSocketEntry entry, {
    bool scheduleReconnect = true,
  }) async {
    if (!_lanSockets.remove(entry)) return;
    final epoch = _transportEpoch;
    await _closeLanEntry(entry);
    if (!_isCurrentTransport(epoch)) return;
    final peerId = entry.deviceId;
    if (peerId != null &&
        !_lanSockets.any((s) => s.deviceId == peerId && s.verified) &&
        _peers[peerId]?.transport == SyncTransportKind.lanDirect) {
      _peers.remove(peerId);
      _emitPeers();
      if (scheduleReconnect &&
          _running &&
          _powerProfile == SyncPowerProfile.foregroundActive) {
        _scheduleLanPeerReconnect(peerId);
      }
    }
  }

  void _scheduleLanPeerReconnect(String peerId) {
    final ep = _knownLanEndpoints[peerId];
    if (ep == null || !_running || _disposed) return;
    _lanReconnectTimers[peerId]?.cancel();
    final attempt = _lanReconnectAttempts[peerId] ?? 0;
    if (attempt >= 8) return; // 連續失敗 8 次後交由 UDP 探索或前景喚醒重試，避免白耗電
    _lanReconnectAttempts[peerId] = attempt + 1;
    final delaySec = computeLanReconnectDelaySec(attempt);
    _lanReconnectTimers[peerId] = Timer(Duration(seconds: delaySec), () async {
      _lanReconnectTimers.remove(peerId);
      if (!_running ||
          _disposed ||
          _powerProfile != SyncPowerProfile.foregroundActive) {
        return;
      }
      if (_lanSockets.any((s) => s.deviceId == peerId && s.verified)) return;
      final ok = await _dialLanPeer(ep.host, ep.port, bypassCooldown: true);
      if (!ok &&
          _running &&
          !_disposed &&
          _powerProfile == SyncPowerProfile.foregroundActive) {
        _scheduleLanPeerReconnect(peerId);
      }
    });
  }

  Future<void> _closeLanEntry(_PeerSocketEntry entry) async {
    entry.handshakeTimer?.cancel();
    if (!entry.handshake.isCompleted) entry.handshake.complete(false);
    try {
      await entry.sub?.cancel();
    } catch (_) {}
    entry.sub = null;
    await _closeSocket(entry.socket);
  }

  // ==================== UDP 區網動態退避探索 ====================
  Future<void> _startUdpDiscovery() async {
    _stopUdpDiscovery();
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        SyncProtocol.discoveryUdpPort,
        reuseAddress: true,
        reusePort: Platform.isMacOS || Platform.isIOS,
      );
    } catch (_) {
      try {
        sock = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          0,
          reuseAddress: true,
        );
      } catch (_) {
        sock = null;
      }
    }
    if (sock == null ||
        !_running ||
        _disposed ||
        _powerProfile != SyncPowerProfile.foregroundActive) {
      sock?.close();
      return;
    }
    sock.broadcastEnabled = true;
    _udpSocket = sock;
    sock.listen((event) {
      if (event != RawSocketEvent.read || !identical(sock, _udpSocket)) return;
      final dg = sock?.receive();
      if (dg == null) return;
      _handleUdpBeacon(dg);
    });

    _sendUdpBeacon();
    _scheduleNextBeacon();
  }

  void _stopUdpDiscovery() {
    _beaconTimer?.cancel();
    _beaconTimer = null;
    try {
      _udpSocket?.close();
    } catch (_) {}
    _udpSocket = null;
  }

  void _scheduleNextBeacon({bool immediate = false}) {
    _beaconTimer?.cancel();
    _beaconTimer = null;
    if (!_running || !_enableUdpDiscovery || _udpSocket == null) return;
    final elapsed = _startedAt != null
        ? DateTime.now().difference(_startedAt!)
        : Duration.zero;
    final interval = computeDiscoveryInterval(
      profile: _powerProfile,
      hasPeers: _peers.isNotEmpty,
      elapsedSinceStart: elapsed,
    );
    if (interval <= Duration.zero) return;
    if (immediate) _sendUdpBeacon();
    _beaconTimer = Timer(interval, () {
      if (!_running || _udpSocket == null) return;
      _sendUdpBeacon();
      _scheduleNextBeacon();
    });
  }

  void _sendUdpBeacon() {
    final sock = _udpSocket;
    final wsPort = _wsServer?.port;
    if (!_running ||
        sock == null ||
        wsPort == null ||
        _powerProfile != SyncPowerProfile.foregroundActive) {
      return;
    }
    final data = utf8.encode(
      jsonEncode({
        'app': SyncProtocol.appTag,
        'v': SyncProtocol.version,
        'id': _deviceId,
        'name': _deviceName,
        'platform': _platform,
        'port': wsPort,
        'room': _roomDigest,
      }),
    );
    final targets = <InternetAddress>{InternetAddress('255.255.255.255')};
    for (final ip in _localAddresses) {
      final parts = ip.split('.');
      if (parts.length == 4) {
        targets.add(InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255'));
      }
    }
    for (final target in targets) {
      try {
        sock.send(data, target, SyncProtocol.discoveryUdpPort);
      } catch (_) {}
    }
  }

  void _handleUdpBeacon(Datagram dg) {
    try {
      final decoded = jsonDecode(utf8.decode(dg.data));
      if (decoded is! Map) return;
      if (decoded['app'] != SyncProtocol.appTag ||
          decoded['v'] != SyncProtocol.version) {
        return;
      }
      if (decoded['room'] != _roomDigest) return;
      final peerId = decoded['id'];
      final peerPort = decoded['port'];
      if (peerId is! String ||
          peerId.isEmpty ||
          peerId.length > 128 ||
          peerId == _deviceId) {
        return;
      }
      if (peerPort is! num || peerPort <= 0 || peerPort > 65535) return;

      notifyDiscoveredLanPeer(
        peerId: peerId,
        host: dg.address.address,
        port: peerPort.toInt(),
      );
    } catch (_) {}
  }

  /// 接收原生 Bonjour（iOS/macOS）、NSD（Android）或 UDP 探索到的區網夥伴，共用決定性撥號與防抖邏輯
  void notifyDiscoveredLanPeer({
    required String peerId,
    required String host,
    required int port,
  }) {
    if (!_running ||
        _disposed ||
        peerId.isEmpty ||
        peerId.length > 128 ||
        peerId == _deviceId ||
        host.trim().isEmpty ||
        port <= 0 ||
        port > 65535) {
      return;
    }
    if (_lanSockets.any((s) => s.deviceId == peerId && s.verified)) return;
    if (_discoveredFirstSeen.length >= 128 &&
        !_discoveredFirstSeen.containsKey(peerId)) {
      return;
    }
    final firstSeen = _discoveredFirstSeen.putIfAbsent(peerId, DateTime.now);
    final shouldInitiate =
        _deviceId.compareTo(peerId) < 0 ||
        DateTime.now().difference(firstSeen) >= const Duration(seconds: 6);
    if (shouldInitiate) {
      unawaited(_dialLanPeer(host.trim(), port));
    }
  }

  Future<void> _startNativeLanDiscovery() async {
    final wsPort = _wsServer?.port;
    if (!_running ||
        _disposed ||
        wsPort == null ||
        _roomDigest.isEmpty ||
        _powerProfile != SyncPowerProfile.foregroundActive) {
      return;
    }
    await _nativeLanDiscovery.start(
      deviceId: _deviceId,
      roomDigest: _roomDigest,
      port: wsPort,
      platform: _platform,
      onPeerDiscovered: ({required peerId, required host, required port}) {
        notifyDiscoveredLanPeer(peerId: peerId, host: host, port: port);
      },
    );
  }

  // ==================== 遠端中繼伺服器客戶端 ====================
  Future<void> _connectRelay() async {
    final epoch = _transportEpoch;
    if (!_isCurrentTransport(epoch) ||
        _relayUrl.isEmpty ||
        _relayConnectingEpoch == epoch ||
        _relaySocket != null) {
      return;
    }
    _relayConnectingEpoch = epoch;
    _relayReconnectTimer?.cancel();
    _relayState = RelayConnectionState.connecting;
    _relayError = null;
    _emitStatus();

    try {
      final ws = await _openSocket(_relayUrl, const Duration(seconds: 8));
      if (!_isCurrentTransport(epoch)) {
        unawaited(_closeSocket(ws));
        return;
      }
      ws.pingInterval = const Duration(seconds: 25);
      _relaySocket = ws;
      _relayLocalNonce = SyncGroupKey.generateNonceHex();
      _relaySessions.clear();
      _relayLastSeenAt = DateTime.now();
      _relayState = RelayConnectionState.connected;
      _relayError = null;
      _relayBackoffSec = 3;
      _emitStatus();

      _relaySub = ws.listen(
        (data) {
          if (data is String && identical(_relaySocket, ws)) {
            _handleRelayMessage(data);
          }
        },
        onDone: () => _handleRelayDropped(ws),
        onError: (_) => _handleRelayDropped(ws),
        cancelOnError: true,
      );

      _safeSendRaw(
        ws,
        jsonEncode({
          'type': 'relay_join',
          'room': _roomDigest,
          'deviceId': _deviceId,
          'deviceName': _deviceName,
          'platform': _platform,
        }),
      );
      _sendToSocket(
        ws,
        type: 'hello',
        payload: {
          'deviceId': _deviceId,
          'deviceName': _deviceName,
          'platform': _platform,
          'room': _roomDigest,
          'nonce': _relayLocalNonce,
        },
      );
      _relayPingTimer?.cancel();
      _relayPingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
        if (_relaySocket != null && _running) {
          _safeSendRaw(_relaySocket!, jsonEncode({'type': 'relay_ping'}));
        }
      });
    } catch (_) {
      if (!_isCurrentTransport(epoch)) return;
      _relayState = RelayConnectionState.error;
      _relayError = '無法連線中繼伺服器';
      _emitStatus();
      _scheduleRelayReconnect();
    } finally {
      if (_relayConnectingEpoch == epoch) _relayConnectingEpoch = null;
    }
  }

  void _sendRelayAuthAck(_RelayPeerSession session) {
    final groupKey = _groupKey;
    final relay = _relaySocket;
    if (groupKey == null ||
        relay == null ||
        _relayLocalNonce.isEmpty ||
        session.sentAuthAck) {
      return;
    }
    final mac = groupKey.computeAuthMac(
      originId: _deviceId,
      peerId: session.peerId,
      originNonce: _relayLocalNonce,
      peerNonce: session.peerNonce,
    );
    session.sentAuthAck = true;
    _sendToSocket(
      relay,
      type: 'auth_ack',
      targetDeviceId: session.peerId,
      payload: {
        'deviceId': _deviceId,
        'deviceName': _deviceName,
        'platform': _platform,
        'nonce': _relayLocalNonce,
        'peerNonce': session.peerNonce,
        'mac': mac,
      },
    );
  }

  void _handleRelayMessage(String raw) {
    if (!_running) return;
    _relayLastSeenAt = DateTime.now();
    final env = SyncEnvelope.tryParse(raw);
    if (env == null || env.originDeviceId == _deviceId) return;
    if (env.targetDeviceId != null && env.targetDeviceId != _deviceId) return;

    if (env.type == 'hello') {
      final groupKey = _groupKey;
      final peerNonce = env.payload['nonce'];
      if (groupKey == null ||
          env.payload['room'] != _roomDigest ||
          !SyncGroupKey.isValidNonceHex(peerNonce) ||
          _relayLocalNonce.isEmpty) {
        return;
      }
      final peerId = env.originDeviceId;
      if (_relaySessions.length >= 64 && !_relaySessions.containsKey(peerId)) {
        return;
      }
      final existing = _relaySessions[peerId];
      final deviceName = _peerLabel(env.payload['deviceName'], '遠端裝置');
      final platform = _peerLabel(env.payload['platform'], 'unknown');
      final session = (existing != null && existing.peerNonce == peerNonce)
          ? existing
          : (_relaySessions[peerId] = _RelayPeerSession(
              peerId: peerId,
              peerNonce: peerNonce as String,
              deviceName: deviceName,
              platform: platform,
            ));
      session.deviceName = deviceName;
      session.platform = platform;
      session.lastSeenAt = DateTime.now();

      if (env.payload['reply'] != true && _relaySocket != null) {
        _sendToSocket(
          _relaySocket!,
          type: 'hello',
          targetDeviceId: peerId,
          payload: {
            'deviceId': _deviceId,
            'deviceName': _deviceName,
            'platform': _platform,
            'room': _roomDigest,
            'nonce': _relayLocalNonce,
            'reply': true,
          },
        );
      }
      _sendRelayAuthAck(session);
      return;
    }

    if (env.type == 'auth_ack') {
      final groupKey = _groupKey;
      final originNonce = env.payload['nonce'];
      final echoedPeerNonce = env.payload['peerNonce'];
      final mac = env.payload['mac'];
      final peerId = env.originDeviceId;
      if (groupKey == null ||
          _relayLocalNonce.isEmpty ||
          echoedPeerNonce != _relayLocalNonce ||
          !SyncGroupKey.isValidNonceHex(originNonce) ||
          mac is! String) {
        return;
      }
      final ok = groupKey.verifyAuthMac(
        originId: peerId,
        peerId: _deviceId,
        originNonce: originNonce as String,
        peerNonce: _relayLocalNonce,
        receivedMac: mac,
      );
      if (!ok) return;

      if (_relaySessions.length >= 64 && !_relaySessions.containsKey(peerId)) {
        return;
      }
      final existing = _relaySessions[peerId];
      final deviceName = _peerLabel(
        env.payload['deviceName'],
        existing?.deviceName ?? '遠端裝置',
      );
      final platform = _peerLabel(
        env.payload['platform'],
        existing?.platform ?? 'unknown',
      );
      final isFreshSession =
          existing == null ||
          existing.peerNonce != originNonce ||
          !existing.verified;
      final session = (existing != null && existing.peerNonce == originNonce)
          ? existing
          : (_relaySessions[peerId] = _RelayPeerSession(
              peerId: peerId,
              peerNonce: originNonce,
              deviceName: deviceName,
              platform: platform,
            ));
      session.deviceName = deviceName;
      session.platform = platform;
      session.lastSeenAt = DateTime.now();

      // 確保在送出任何加密封包前，我方 auth_ack 已先排入中繼連線
      if (!session.sentAuthAck) {
        _sendRelayAuthAck(session);
      }

      if (isFreshSession) {
        session.verified = true;
        session.cipher = groupKey.deriveSessionCipher(
          localId: _deviceId,
          peerId: peerId,
          localNonce: _relayLocalNonce,
          peerNonce: originNonce,
        );
      }

      final alreadyLan = _lanSockets.any(
        (s) => s.deviceId == peerId && s.verified,
      );
      if (!alreadyLan) {
        _upsertBasicPeer(
          deviceId: peerId,
          deviceName: session.deviceName,
          platform: session.platform,
          transport: SyncTransportKind.relay,
          remoteAddress: _relayUrl,
        );
      }
      if (isFreshSession && !alreadyLan && _relaySocket != null) {
        if (_latestLocalSnapshot != null) {
          _sendEncryptedToRelaySession(
            _relaySocket!,
            session,
            type: 'state_snapshot',
            targetDeviceId: peerId,
            payload: _latestLocalSnapshot!.toPayloadJson(),
          );
        }
        _sendEncryptedToRelaySession(
          _relaySocket!,
          session,
          type: 'data_sync_request',
          targetDeviceId: peerId,
          payload: {'deviceId': _deviceId, 'deviceName': _deviceName},
        );
      }
      return;
    }

    // 中繼通道只接受已認證夥伴送出的 v2 端對端加密封包（中繼站無法解讀內容，亦拒收明文封包）
    final session = _relaySessions[env.originDeviceId];
    if (session == null ||
        !session.verified ||
        session.cipher == null ||
        env.type != 'enc') {
      return;
    }
    final innerEnv = _decryptAndParseEnvelope(
      cipher: session.cipher!,
      outerEnv: env,
    );
    if (innerEnv == null) return;
    session.lastSeenAt = DateTime.now();
    _receiveVerifiedEnvelope(
      innerEnv,
      transport: SyncTransportKind.relay,
      remoteAddress: _relayUrl,
    );
  }

  void _handleRelayDropped(WebSocket socket) {
    if (!identical(socket, _relaySocket)) return;
    unawaited(_closeRelaySocket());
    if (!_running || _relayUrl.isEmpty) return;
    _peers.removeWhere((_, p) => p.transport == SyncTransportKind.relay);
    _emitPeers();
    _relayState = RelayConnectionState.reconnecting;
    _emitStatus();
    _scheduleRelayReconnect();
  }

  void _scheduleRelayReconnect() {
    if (!_running || _relayUrl.isEmpty) return;
    _relayReconnectTimer?.cancel();
    final delay = Duration(seconds: _relayBackoffSec);
    _relayBackoffSec = (_relayBackoffSec * 2).clamp(3, 30);
    _relayReconnectTimer = Timer(delay, () => unawaited(_connectRelay()));
  }

  Future<void> _closeRelaySocket() async {
    _relayPingTimer?.cancel();
    _relayPingTimer = null;
    final subscription = _relaySub;
    final socket = _relaySocket;
    _relaySub = null;
    _relaySocket = null;
    _relayLastSeenAt = null;
    _relayLocalNonce = '';
    _relaySessions.clear();
    try {
      await subscription?.cancel();
    } catch (_) {}
    if (socket != null) await _closeSocket(socket);
  }

  // ==================== 封包收發與分派 ====================
  bool _markSeen(String msgId) {
    if (_seenMsgIdSet.contains(msgId)) return false;
    _seenMsgIdSet.add(msgId);
    _seenMsgIds.addLast(msgId);
    while (_seenMsgIds.length > 256) {
      final oldest = _seenMsgIds.removeFirst();
      _seenMsgIdSet.remove(oldest);
    }
    return true;
  }

  void _receiveVerifiedEnvelope(
    SyncEnvelope env, {
    required SyncTransportKind transport,
    String? remoteAddress,
  }) {
    try {
      _dispatchVerifiedEnvelope(
        env,
        transport: transport,
        remoteAddress: remoteAddress,
      );
    } on TypeError {
      // Invalid payload fields must not escape the socket subscription.
    } on FormatException {
      // Invalid nested JSON or timestamps.
    } on ArgumentError {
      // Fields outside the range supported by the model.
    }
  }

  String _peerLabel(Object? value, String fallback) =>
      value is String && value.trim().isNotEmpty
      ? (value.length <= 128 ? value : value.substring(0, 128))
      : fallback;

  void _dispatchVerifiedEnvelope(
    SyncEnvelope env, {
    required SyncTransportKind transport,
    String? remoteAddress,
  }) {
    if (env.targetDeviceId != null && env.targetDeviceId != _deviceId) return;
    if (!_markSeen('${env.originDeviceId}:${env.msgId}')) return;

    switch (env.type) {
      case 'state_snapshot':
        final existing = _peers[env.originDeviceId];
        final effectiveTransport =
            existing?.transport == SyncTransportKind.lanDirect
            ? SyncTransportKind.lanDirect
            : transport;
        final snap = SyncPeerSnapshot.fromPayloadJson(
          env.payload,
          transport: effectiveTransport,
          remoteAddress: effectiveTransport == SyncTransportKind.lanDirect
              ? (existing?.remoteAddress ?? remoteAddress)
              : remoteAddress,
        );
        if (snap.deviceId == env.originDeviceId) {
          _peers[snap.deviceId] = snap;
          _emitPeers();
        }
      case 'nav_handoff':
        final handoff = NavHandoffPayload.fromJson(env.payload);
        if (handoff.fromDeviceId == env.originDeviceId &&
            handoff.location.isValid) {
          _eventCtrl.add(SyncNavHandoffEvent(handoff));
        }
      case 'data_sync_request':
        _eventCtrl.add(SyncDataRequestedEvent(env.originDeviceId));
      case 'data_sync_bundle':
        final bundle = DataSyncBundle.fromJson(env.payload);
        final name =
            (env.payload['deviceName'] as String?) ??
            _peers[env.originDeviceId]?.deviceName ??
            '連動裝置';
        _eventCtrl.add(
          SyncDataBundleEvent(
            fromDeviceId: env.originDeviceId,
            fromDeviceName: name,
            bundle: bundle,
          ),
        );
      case 'remote_command':
        final cmd = SyncRemoteCommand.fromJson(env.payload);
        if (cmd.fromDeviceId == env.originDeviceId &&
            (cmd.targetDeviceId == null ||
                cmd.targetDeviceId == env.targetDeviceId) &&
            cmd.command.isNotEmpty) {
          _eventCtrl.add(SyncRemoteCommandEvent(cmd));
        }
    }
  }

  void _upsertBasicPeer({
    required String deviceId,
    required String deviceName,
    required String platform,
    required SyncTransportKind transport,
    String? remoteAddress,
  }) {
    final prev = _peers[deviceId];
    if (prev != null) {
      _peers[deviceId] = SyncPeerSnapshot(
        deviceId: prev.deviceId,
        deviceName: deviceName,
        platform: platform,
        transport: transport,
        remoteAddress: remoteAddress ?? prev.remoteAddress,
        lastSeenAt: DateTime.now(),
        isDemoMode: prev.isDemoMode,
        bleConnected: prev.bleConnected,
        connectedHelmetCount: prev.connectedHelmetCount,
        primaryHelmetName: prev.primaryHelmetName,
        speedKmh: prev.speedKmh,
        rollDeg: prev.rollDeg,
        pitchDeg: prev.pitchDeg,
        latitude: prev.latitude,
        longitude: prev.longitude,
        alarmState: prev.alarmState,
        alarmSecondsLeft: prev.alarmSecondsLeft,
        secondaryAlarmDevice: prev.secondaryAlarmDevice,
        isNavigating: prev.isNavigating,
        navDestinationName: prev.navDestinationName,
        navDestLat: prev.navDestLat,
        navDestLng: prev.navDestLng,
        navInstruction: prev.navInstruction,
        navDistanceMeters: prev.navDistanceMeters,
        isRecordingRide: prev.isRecordingRide,
        rideDistanceMeters: prev.rideDistanceMeters,
      );
    } else {
      _peers[deviceId] = SyncPeerSnapshot(
        deviceId: deviceId,
        deviceName: deviceName,
        platform: platform,
        transport: transport,
        remoteAddress: remoteAddress,
        lastSeenAt: DateTime.now(),
      );
    }
    _emitPeers();
  }

  SyncEnvelope? _decryptAndParseEnvelope({
    required SyncSessionCipher cipher,
    required SyncEnvelope outerEnv,
  }) {
    final innerJson = cipher.decryptPayload(
      originId: outerEnv.originDeviceId,
      targetId: outerEnv.targetDeviceId,
      encPayload: outerEnv.payload,
    );
    if (innerJson == null) return null;
    final innerEnv = SyncEnvelope.tryParseMap(innerJson);
    if (innerEnv == null ||
        innerEnv.originDeviceId != outerEnv.originDeviceId) {
      return null;
    }
    if (innerEnv.type == 'enc' ||
        innerEnv.type == 'hello' ||
        innerEnv.type == 'auth_ack') {
      return null;
    }
    return innerEnv;
  }

  bool _sendEncryptedEnvelopeToSocket({
    required WebSocket ws,
    required SyncSessionCipher cipher,
    required SyncEnvelope innerEnv,
    required String? outerTargetId,
  }) {
    final encPayload = cipher.encryptPayload(
      originId: _deviceId,
      targetId: outerTargetId,
      plaintextJson: innerEnv.toJson(),
    );
    final outerEnv = SyncEnvelope(
      type: 'enc',
      msgId: _nextMsgId(),
      originDeviceId: _deviceId,
      targetDeviceId: outerTargetId,
      sentAtMs: innerEnv.sentAtMs,
      payload: encPayload,
    );
    return _safeSendRaw(ws, jsonEncode(outerEnv.toJson()));
  }

  bool _sendEncryptedToLanEntry(
    _PeerSocketEntry entry, {
    required String type,
    required Map<String, dynamic> payload,
    String? targetDeviceId,
  }) {
    final cipher = entry.cipher;
    if (!entry.verified || cipher == null) return false;
    final innerEnv = SyncEnvelope(
      type: type,
      msgId: _nextMsgId(),
      originDeviceId: _deviceId,
      targetDeviceId: targetDeviceId,
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
      payload: payload,
    );
    return _sendEncryptedEnvelopeToSocket(
      ws: entry.socket,
      cipher: cipher,
      innerEnv: innerEnv,
      outerTargetId: targetDeviceId,
    );
  }

  bool _sendEncryptedToRelaySession(
    WebSocket relay,
    _RelayPeerSession session, {
    required String type,
    required Map<String, dynamic> payload,
    String? targetDeviceId,
  }) {
    final cipher = session.cipher;
    if (!session.verified || cipher == null) return false;
    final innerEnv = SyncEnvelope(
      type: type,
      msgId: _nextMsgId(),
      originDeviceId: _deviceId,
      targetDeviceId: targetDeviceId,
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
      payload: payload,
    );
    return _sendEncryptedEnvelopeToSocket(
      ws: relay,
      cipher: cipher,
      innerEnv: innerEnv,
      outerTargetId: session.peerId,
    );
  }

  void _sendEnvelope({
    required String type,
    required Map<String, dynamic> payload,
    String? targetDeviceId,
  }) {
    final innerEnv = SyncEnvelope(
      type: type,
      msgId: _nextMsgId(),
      originDeviceId: _deviceId,
      targetDeviceId: targetDeviceId,
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
      payload: payload,
    );
    final sentDirectly = <String>{};
    for (final entry in List<_PeerSocketEntry>.from(_lanSockets)) {
      final cipher = entry.cipher;
      if (!entry.verified ||
          cipher == null ||
          entry.socket.readyState != WebSocket.open) {
        continue;
      }
      if (targetDeviceId != null && entry.deviceId != targetDeviceId) continue;
      if (_sendEncryptedEnvelopeToSocket(
        ws: entry.socket,
        cipher: cipher,
        innerEnv: innerEnv,
        outerTargetId: targetDeviceId,
      )) {
        sentDirectly.add(entry.deviceId!);
      }
    }
    final relay = _relaySocket;
    if (relay == null || _relayState != RelayConnectionState.connected) return;
    for (final session in List<_RelayPeerSession>.from(_relaySessions.values)) {
      if (!session.verified || session.cipher == null) continue;
      final peerId = session.peerId;
      if (sentDirectly.contains(peerId)) continue;
      if (targetDeviceId != null && targetDeviceId != peerId) continue;
      _sendEncryptedEnvelopeToSocket(
        ws: relay,
        cipher: session.cipher!,
        innerEnv: innerEnv,
        outerTargetId: peerId,
      );
    }
  }

  void _sendToSocket(
    WebSocket ws, {
    required String type,
    required Map<String, dynamic> payload,
    String? targetDeviceId,
  }) {
    final env = SyncEnvelope(
      type: type,
      msgId: _nextMsgId(),
      originDeviceId: _deviceId,
      targetDeviceId: targetDeviceId,
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
      payload: payload,
    );
    _safeSendRaw(ws, jsonEncode(env.toJson()));
  }

  bool _safeSendRaw(WebSocket ws, String text) {
    try {
      if (ws.readyState == WebSocket.open) {
        ws.add(text);
        return true;
      }
    } catch (_) {}
    return false;
  }

  void _runHousekeeping() {
    if (!_running) return;
    final now = DateTime.now();
    _dialCooldown.removeWhere(
      (_, seen) => now.difference(seen) > const Duration(minutes: 1),
    );
    _discoveredFirstSeen.removeWhere(
      (_, seen) => now.difference(seen) > const Duration(minutes: 1),
    );
    var removed = false;
    _peers.removeWhere((id, peer) {
      final hasLan = _lanSockets.any((s) => s.deviceId == id && s.verified);
      final timeout = hasLan
          ? const Duration(seconds: 40)
          : const Duration(seconds: 35);
      final expired = now.difference(peer.lastSeenAt) > timeout;
      if (expired) removed = true;
      return expired;
    });
    if (removed) _emitPeers();

    // 僅前景模式才定期查詢網卡 IP（避免背景不必要系統呼叫）
    if (_powerProfile == SyncPowerProfile.foregroundActive) {
      unawaited(refreshNetwork());
    }
  }

  // 與停用、休眠及切換群組共用同一佇列。只採用當前工作階段的網卡結果。
  Future<void> refreshNetwork({
    Future<List<String>> Function()? readAddresses,
  }) async {
    final epoch = _transportEpoch;
    if (!_running || _powerProfile != SyncPowerProfile.foregroundActive) return;
    final addresses = await (readAddresses ?? _enumerateLocalIpv4Addresses)();
    await _changeTransports(() async {
      if (!_isCurrentTransport(epoch) ||
          _powerProfile != SyncPowerProfile.foregroundActive) {
        return;
      }
      await _applyNetworkChange(addresses);
    });
  }

  Future<bool> _applyNetworkChange(List<String> addresses) async {
    final next = addresses.toSet();
    if (next.length == _localAddresses.length &&
        next.containsAll(_localAddresses)) {
      return false;
    }
    if (next.isEmpty) {
      // 暫時斷網時不空轉重建，待新位址出現再恢復。
      _localAddresses = const [];
      _emitStatus();
      return false;
    }
    await _stopTransports(clearRememberedPeers: false);
    await _startTransports(addresses: next.toList());
    return true;
  }

  Future<List<String>> _enumerateLocalIpv4Addresses() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final out = <String>[];
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (!ip.startsWith('169.254.') && !out.contains(ip)) {
            out.add(ip);
          }
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  void _emitPeers() {
    if (_disposed) return;
    _eventCtrl.add(SyncPeerListChangedEvent(peers));
  }

  void _emitStatus() {
    if (_disposed) return;
    _eventCtrl.add(
      SyncStatusChangedEvent(
        running: _running,
        pausedForBackground: _pausedForBackground,
        wsPort: _wsServer?.port,
        localAddresses: List.unmodifiable(_localAddresses),
        relayState: _relayState,
        powerProfile: _powerProfile,
        relayError: _relayError,
      ),
    );
  }
}
