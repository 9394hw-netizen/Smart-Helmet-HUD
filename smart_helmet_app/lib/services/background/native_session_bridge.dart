import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../device/device_manager.dart';
import 'live_activity_manager.dart';

class NativeSessionBridge {
  static const _channel = MethodChannel('tw.smarthelmet.hud/native_session');
  final _liveActivity = LiveActivityManager(_channel);
  bool _foregroundRunning = false;
  bool _iosSession = false;
  bool _keepScreenOn = false;
  bool _macKeepScreenOnSupported = false;
  bool _macMenuBarExtraEnabled = false;
  bool _macSavePanelSupported = false;
  String? _lastMacStatusSignature;
  void Function(String action)? _macMenuActionHandler;
  bool _macMethodHandlerBound = false;
  int? _androidSdkInt;
  bool? _ignoringBatteryOptimizations;
  final _overlay = SessionOverlayThrottle(ios: Platform.isIOS);
  int _sessionGeneration = 0;
  void Function(bool sleeping)? onMacSleepChanged;
  List<String> restoredCentralIds = const [];

  bool get isForegroundRunning => _foregroundRunning || _iosSession;
  bool get isLiveActivitySupported => _liveActivity.supported;
  bool get isLiveActivityActive => _liveActivity.active;
  String get lastLiveActivityError => _liveActivity.error;
  bool get isKeepScreenOn => _keepScreenOn;
  bool get macKeepScreenOnSupported => _macKeepScreenOnSupported;
  bool get macMenuBarExtraEnabled => _macMenuBarExtraEnabled;
  bool get macSavePanelSupported => _macSavePanelSupported;
  int? get androidSdkInt => _androidSdkInt;
  bool? get ignoringBatteryOptimizations => _ignoringBatteryOptimizations;

  bool get _isMobileRuntime =>
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      (Platform.isAndroid || Platform.isIOS);

  bool get isMacDesktopRuntime =>
      !Platform.environment.containsKey('FLUTTER_TEST') && Platform.isMacOS;

  bool get _supportsNativeCapabilities =>
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

  Future<void> init() async {
    if (!_supportsNativeCapabilities) return;
    if (isMacDesktopRuntime && !_macMethodHandlerBound) {
      _macMethodHandlerBound = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onMacSleepChanged' && call.arguments is bool) {
          onMacSleepChanged?.call(call.arguments as bool);
        }
        if (call.method == 'onMacMenuAction' && call.arguments is String) {
          _macMenuActionHandler?.call(call.arguments as String);
        }
        return null;
      });
    }
    try {
      final info = await _channel.invokeMapMethod<String, dynamic>(
        'getCapabilities',
      );
      if (info != null) {
        _liveActivity.readCapabilities(info);
        if (info['nativeMapsConfigured'] == true) {
          DeviceManager.setRuntimeNativeMapsSdkConfigured(true);
        }
        if (info['keepScreenOnSupported'] == true) {
          _macKeepScreenOnSupported = true;
        }
        if (info['menuBarExtraEnabled'] == true) {
          _macMenuBarExtraEnabled = true;
        }
        if (info['savePanelSupported'] == true) {
          _macSavePanelSupported = true;
        }
        final sdk = info['sdkInt'];
        if (sdk is num) {
          _androidSdkInt = sdk.toInt();
        }
        final batteryOpt = info['ignoringBatteryOptimizations'];
        if (batteryOpt is bool) {
          _ignoringBatteryOptimizations = batteryOpt;
        }
        restoredCentralIds =
            (info['restoredCentralIds'] as List?)?.whereType<String>().toList(
              growable: false,
            ) ??
            const [];
      }
    } catch (_) {}
  }

  /// 註冊 macOS 系統選單列（NSStatusItem）動作回呼
  void setMacMenuActionHandler(void Function(String action)? handler) {
    _macMenuActionHandler = handler;
  }

  Map<String, dynamic> _payload({
    required String title,
    required String subtitle,
    required double? speedKmh,
    required String bleStatus,
    required String navInstruction,
    required String turnDistance,
    required String alarmState,
    required bool isNavigating,
  }) => {
    'title': title,
    'subtitle': subtitle,
    'speedText': speedKmh?.toStringAsFixed(0) ?? '--',
    'bleStatus': bleStatus,
    'navInstruction': navInstruction,
    'turnDistance': turnDistance,
    'alarmState': alarmState,
    'isNavigating': isNavigating,
  };

  Future<bool> startBackgroundSession({
    required String title,
    required String subtitle,
    required double? speedKmh,
    required String bleStatus,
    required String navInstruction,
    required String turnDistance,
    required String alarmState,
    required bool isNavigating,
    required bool locationRequired,
    required bool bluetoothRequired,
  }) async {
    if (!_isMobileRuntime) return false;
    final generation = ++_sessionGeneration;
    _overlay.reset();
    final payload = _payload(
      title: title,
      subtitle: subtitle,
      speedKmh: speedKmh,
      bleStatus: bleStatus,
      navInstruction: navInstruction,
      turnDistance: turnDistance,
      alarmState: alarmState,
      isNavigating: isNavigating,
    );
    try {
      if (Platform.isIOS) {
        _iosSession = isNavigating;
        if (isNavigating) {
          _overlay.markStarted(payload);
          await _liveActivity.start(payload);
        }
        return generation == _sessionGeneration && _iosSession;
      }
      final started =
          await _channel.invokeMethod<bool>('startSession', {
            ...payload,
            'locationRequired': locationRequired,
            'bluetoothRequired': bluetoothRequired,
          }) ??
          false;
      if (generation != _sessionGeneration) return false;
      _foregroundRunning = started;
      if (started) _overlay.markStarted(payload);
      return started;
    } catch (_) {
      return false;
    }
  }

  Future<void> updateSession({
    required String title,
    required String subtitle,
    required double? speedKmh,
    required String bleStatus,
    required String navInstruction,
    required String turnDistance,
    required String alarmState,
    required bool isNavigating,
    bool force = false,
  }) async {
    if (!_isMobileRuntime || !isForegroundRunning) return;
    final payload = _payload(
      title: title,
      subtitle: subtitle,
      speedKmh: speedKmh,
      bleStatus: bleStatus,
      navInstruction: navInstruction,
      turnDistance: turnDistance,
      alarmState: alarmState,
      isNavigating: isNavigating,
    );
    final generation = _sessionGeneration;
    await _overlay.submit(
      payload,
      force: force,
      send: (latest) async {
        if (generation != _sessionGeneration || !isForegroundRunning) return;
        if (Platform.isIOS) {
          await _liveActivity.update(latest);
        } else {
          try {
            final running = await _channel.invokeMethod<bool>(
              'updateSession',
              latest,
            );
            if (generation == _sessionGeneration && running != true) {
              _foregroundRunning = false;
              _overlay.reset();
            }
          } catch (_) {
            if (generation == _sessionGeneration) _overlay.reset();
          }
        }
      },
    );
  }

  Future<void> stopBackgroundSession() async {
    ++_sessionGeneration;
    _foregroundRunning = false;
    _iosSession = false;
    _overlay.reset();
    if (!_isMobileRuntime) return;
    if (Platform.isIOS) await _liveActivity.end();
    try {
      await _channel.invokeMethod<bool>('stopSession');
    } catch (_) {}
  }

  Future<void> requestShortBackgroundWindow() async {
    if (!_isMobileRuntime || !Platform.isIOS) return;
    try {
      await _channel.invokeMethod<bool>('beginBackgroundWindow');
    } catch (_) {}
  }

  Future<({String? liveActivity, bool? backgroundWindow, bool? keepScreenOn})?>
  iosRuntimeStatus() async {
    if (!_isMobileRuntime || !Platform.isIOS) return null;
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>(
        'getIosRuntimeStatus',
      );
      if (status == null) return null;
      return (
        liveActivity: status['liveActivity'] as String?,
        backgroundWindow: status['backgroundWindow'] as bool?,
        keepScreenOn: status['keepScreenOn'] as bool?,
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool?> androidServiceRunning() async {
    if (!_isMobileRuntime || !Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<bool>('getServiceRunning');
    } catch (_) {
      return null;
    }
  }

  /// 控制 Android / iOS / macOS 螢幕常亮（專注騎乘或導航進行中防止休眠，結束時立即釋放）
  Future<void> setKeepScreenOn(bool enabled) async {
    if (_keepScreenOn == enabled) return;
    _keepScreenOn = enabled;
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) return;
    try {
      await _channel.invokeMethod<bool>('setKeepScreenOn', enabled);
    } catch (_) {}
  }

  /// 同步 macOS 原生視窗與標題列淺色／深色／依系統外觀
  Future<void> setMacWindowAppearance(String mode) async {
    if (!isMacDesktopRuntime) return;
    try {
      await _channel.invokeMethod<bool>('setMacWindowAppearance', mode);
    } catch (_) {}
  }

  /// 更新 macOS 視窗副標題、系統選單列摘要、Dock 警報徽章與防 App Nap 狀態（內建去重）
  Future<void> updateMacDesktopStatus({
    required String subtitle,
    required String bleSummary,
    required String navSummary,
    required bool isUrgentAlarm,
    required bool isLiveSessionActive,
  }) async {
    if (!isMacDesktopRuntime) return;
    final signature =
        '$subtitle|$bleSummary|$navSummary|$isUrgentAlarm|$isLiveSessionActive';
    if (_lastMacStatusSignature == signature) return;
    _lastMacStatusSignature = signature;
    try {
      await _channel.invokeMethod<bool>('updateMacDesktopStatus', {
        'subtitle': subtitle,
        'bleSummary': bleSummary,
        'navSummary': navSummary,
        'isUrgentAlarm': isUrgentAlarm,
        'isLiveSessionActive': isLiveSessionActive,
      });
    } catch (_) {}
  }

  /// 透過 macOS 原生 NSSavePanel 將文字檔案直接另存並於 Finder 顯示
  Future<String?> saveTextFileOnMac({
    required String suggestedName,
    required String content,
    required String allowedExtension,
    bool revealInFinder = true,
  }) async {
    if (!isMacDesktopRuntime) return null;
    try {
      return await _channel.invokeMethod<String>('saveTextFile', {
        'suggestedName': suggestedName,
        'content': content,
        'allowedExtension': allowedExtension,
        'revealInFinder': revealInFinder,
      });
    } catch (_) {
      return null;
    }
  }

  /// 查詢 macOS 防螢幕休眠、防 App Nap 與系統選單列即時狀態
  Future<({bool keepScreenOn, bool antiAppNap, bool menuBarExtra})?>
  macRuntimeStatus() async {
    if (!isMacDesktopRuntime) return null;
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>(
        'getMacRuntimeStatus',
      );
      if (status == null) return null;
      return (
        keepScreenOn: status['keepScreenOn'] == true,
        antiAppNap: status['antiAppNap'] == true,
        menuBarExtra: status['menuBarExtra'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// 將 Android 任務縮至背景（騎乘／導航中按返回鍵維持背景服務不中斷）
  Future<bool> moveToBackground() async {
    if (!_isMobileRuntime || !Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('moveToBackground') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 重新查詢 Android 是否已列入電池最佳化白名單（「不受限制」）
  Future<bool?> refreshBatteryOptimizationStatus() async {
    if (!_isMobileRuntime || !Platform.isAndroid) return null;
    try {
      final result = await _channel.invokeMethod<bool>(
        'isIgnoringBatteryOptimizations',
      );
      _ignoringBatteryOptimizations = result;
      return result;
    } catch (_) {
      return _ignoringBatteryOptimizations;
    }
  }

  /// 引導使用者開啟本 App 系統設定／電池不受限制頁面
  Future<bool> openBatteryOptimizationSettings() async {
    if (!_isMobileRuntime || !Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'openBatteryOptimizationSettings',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> dispose() async {
    if (_macMethodHandlerBound) {
      _macMethodHandlerBound = false;
      onMacSleepChanged = null;
      _macMenuActionHandler = null;
      _channel.setMethodCallHandler(null);
    }
    unawaited(setKeepScreenOn(false));
    await stopBackgroundSession();
  }
}

/// 相同內容不重送，節流期間只保留最後一筆。動態島需在 45 秒過期前以新資料續期。
class SessionOverlayThrottle {
  SessionOverlayThrottle({required this.ios, Duration Function()? clock})
    : _clock = clock ?? _elapsed;

  static final _watch = Stopwatch()..start();
  static Duration _elapsed() => _watch.elapsed;
  final Duration Function() _clock;
  final bool ios;
  Map<String, dynamic>? _last;
  Duration? _sent;
  Timer? _pending;
  void Function()? _flush;

  void markStarted(Map<String, dynamic> payload) {
    _last = payload;
    _sent = _clock();
  }

  void reset() {
    _pending?.cancel();
    _pending = null;
    _flush = null;
    _last = null;
    _sent = null;
  }

  Future<void> submit(
    Map<String, dynamic> payload, {
    required bool force,
    required Future<void> Function(Map<String, dynamic>) send,
  }) async {
    final previous = _last;
    final age = _sent == null ? null : _clock() - _sent!;
    final same =
        previous != null &&
        payload.entries.every(
          (e) =>
              (ios && (e.key == 'title' || e.key == 'subtitle')) ||
              previous[e.key] == e.value,
        );
    if (same && (!ios || age! < const Duration(seconds: 30))) {
      _pending?.cancel();
      _pending = null;
      _flush = null;
      return;
    }
    final limit = Duration(milliseconds: ios ? 4000 : 1500);
    final alarmChanged = previous?['alarmState'] != payload['alarmState'];
    if (!force && !alarmChanged && age != null && age < limit) {
      _flush = () => unawaited(submit(payload, force: true, send: send));
      _pending ??= Timer(limit - age, () {
        _pending = null;
        _flush?.call();
      });
      return;
    }
    _pending?.cancel();
    _pending = null;
    _flush = null;
    markStarted(payload);
    await send(payload);
  }
}
