import 'dart:io';

import 'package:flutter/services.dart';

/// 透過原生 Bonjour（iOS / macOS）與 NsdManager（Android）進行免 Multicast Entitlement 的區網自動探索
class NativeLanDiscoveryBridge {
  static const MethodChannel _channel = MethodChannel(
    'tw.smarthelmet.hud/lan_discovery',
  );

  bool _active = false;
  String _activeRoomDigest = '';
  String _activeDeviceId = '';
  void Function({
    required String peerId,
    required String host,
    required int port,
  })?
  _onPeerDiscovered;

  bool get _isSupportedPlatform {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return false;
    return Platform.isIOS || Platform.isMacOS || Platform.isAndroid;
  }

  /// 啟動原生服務廣播與探索（_smarthelmet._tcp.）
  Future<void> start({
    required String deviceId,
    required String roomDigest,
    required int port,
    required String platform,
    required void Function({
      required String peerId,
      required String host,
      required int port,
    })
    onPeerDiscovered,
  }) async {
    _activeDeviceId = deviceId;
    _activeRoomDigest = roomDigest;
    _onPeerDiscovered = onPeerDiscovered;
    if (!_isSupportedPlatform || roomDigest.isEmpty || port <= 0) return;

    _channel.setMethodCallHandler(_handleNativeCall);
    _active = true;
    try {
      await _channel.invokeMethod<void>('startDiscovery', {
        'deviceId': deviceId,
        'room': roomDigest,
        'port': port,
        'platform': platform,
      });
    } catch (_) {
      // 若裝置未支援或尚未完成權限核准，靜默退回 UDP 廣播與手動直連
    }
  }

  /// 停止原生服務廣播與探索（背景休眠或停用連動時呼叫以節省電力）
  Future<void> stop() async {
    _onPeerDiscovered = null;
    if (!_active) return;
    _active = false;
    _channel.setMethodCallHandler(null);
    if (!_isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('stopDiscovery');
    } catch (_) {}
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method != 'onPeerDiscovered' || !_active) return null;
    final args = call.arguments;
    if (args is! Map) return null;
    final peerId = args['deviceId'];
    final host = args['host'];
    final port = args['port'];
    final room = args['room'];
    if (peerId is! String ||
        peerId.isEmpty ||
        peerId.length > 128 ||
        peerId == _activeDeviceId) {
      return null;
    }
    if (room != _activeRoomDigest) return null;
    if (host is! String || host.trim().isEmpty) return null;
    final parsedPort = port is int ? port : int.tryParse('$port');
    if (parsedPort == null || parsedPort <= 0 || parsedPort > 65535) {
      return null;
    }
    _onPeerDiscovered?.call(
      peerId: peerId,
      host: host.trim(),
      port: parsedPort,
    );
    return null;
  }
}
