import 'dart:io';

import 'package:flutter/services.dart';

/// Owns ActivityKit calls for the current in-memory navigation session.
class LiveActivityManager {
  LiveActivityManager(this._channel);
  final MethodChannel _channel;
  bool active = false;
  bool supported = false;
  String error = '';
  int _generation = 0;

  bool get _available =>
      Platform.isIOS && !Platform.environment.containsKey('FLUTTER_TEST');

  void readCapabilities(Map<String, dynamic> capabilities) {
    supported = capabilities['liveActivitiesSupported'] == true;
  }

  Future<void> start(Map<String, dynamic> payload) async {
    if (!_available || payload['isNavigating'] != true) return;
    final generation = ++_generation;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'startLiveActivity',
        payload,
      );
      if (generation != _generation) return;
      active = result?['ok'] == true;
      error = result?['error'] as String? ?? '';
    } catch (_) {
      if (generation != _generation) return;
      active = false;
      error = '無法啟動即時動態';
    }
  }

  Future<void> update(Map<String, dynamic> payload) async {
    if (!_available || !active || payload['isNavigating'] != true) return;
    final generation = _generation;
    try {
      final result = await _channel.invokeMethod<bool>(
        'updateLiveActivity',
        payload,
      );
      if (generation == _generation && result == false) active = false;
    } catch (_) {
      if (generation == _generation) error = '無法更新即時動態';
    }
  }

  Future<void> end() async {
    ++_generation;
    active = false;
    error = '';
    if (!_available) return;
    try {
      await _channel.invokeMethod<bool>('endLiveActivity');
    } catch (_) {
      error = '無法確認即時動態已結束';
    }
  }
}
