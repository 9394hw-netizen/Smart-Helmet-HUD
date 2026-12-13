import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/constants/ble_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/cross_device_sync_provider.dart';
import '../../providers/helmet_app_provider.dart';
import '../../providers/map_provider.dart';
import '../../providers/remote_update_provider.dart';
import '../../services/location/location_session_manager.dart';
import '../../widgets/desktop_layout.dart';
import '../../widgets/status_badges.dart';

/// 遮蔽診斷資料，避免將金鑰前綴常值帶入公開版。
String redactDiagnosticLog(String log) => log
    .replaceAll(RegExp(r'https?://\S+'), '[URL]')
    .replaceAll(RegExp(r'AI[z]a[A-Za-z0-9_-]{35}'), '[API 金鑰]')
    .replaceAll(
      RegExp(r'\b[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\b'),
      '[裝置 ID]',
    )
    .replaceAll(
      RegExp(r'(?:token|auth)\s*[=:]\s*\S+', caseSensitive: false),
      '[授權資訊]',
    );

class SystemDiagnosticsPage extends ConsumerStatefulWidget {
  const SystemDiagnosticsPage({super.key});

  @override
  ConsumerState<SystemDiagnosticsPage> createState() =>
      _SystemDiagnosticsPageState();
}

class _SystemDiagnosticsPageState extends ConsumerState<SystemDiagnosticsPage>
    with WidgetsBindingObserver {
  static const _unavailable = '無法取得';
  Timer? _timer;
  final _clock = Stopwatch()..start();
  (int, int, int, int, int)? _previous;
  int _previousAt = 0;
  Map<String, String> _values = const {};
  List<String> _errors = const [];
  bool _sampling = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startSampling();
  }

  void _startSampling() {
    _timer?.cancel();
    _previous = null;
    unawaited(_sample());
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _sample());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startSampling();
    } else {
      _timer?.cancel();
      _previous = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _sample() async {
    if (_sampling) return;
    _sampling = true;
    try {
      final app = ref.read(helmetAppProvider);
      final mapState = ref.read(mapProvider);
      final update = ref.read(remoteUpdateProvider);
      final sync = ref.read(crossDeviceSyncProvider);
      final service = ref.read(bleServiceProvider);
      final native = ref.read(nativeSessionBridgeProvider);
      final radio = service.traffic;
      final ble = app.ble;
      final connected = app.isLiveConnected;
      final now = _clock.elapsedMilliseconds;
      final previous = _previous;
      final seconds = (now - _previousAt) / 1000;
      _previous = connected
          ? (
              radio.rx,
              radio.tx,
              radio.rxBytes,
              radio.txBytes,
              ble.oledFramesReceived,
            )
          : null;
      _previousAt = now;
      final ready = connected && previous != null && seconds > 0;
      String rate(int count, int prior, String unit) =>
          '${((count - prior) / seconds).toStringAsFixed(1)} $unit';
      int? rss;
      try {
        rss = ProcessInfo.currentRss;
      } catch (_) {}
      final androidRunning = Platform.isAndroid
          ? await native.androidServiceRunning()
          : null;
      final androidBattery = Platform.isAndroid
          ? await native.refreshBatteryOptimizationStatus()
          : null;
      final iosStatus = Platform.isIOS ? await native.iosRuntimeStatus() : null;
      final macStatus = Platform.isMacOS
          ? await native.macRuntimeStatus()
          : null;
      if (!mounted) return;
      final connectedList = app.connectedHelmets
          .where((d) => d.isConnected)
          .toList(growable: false);
      final multiLabel = connectedList.isEmpty
          ? '${app.connectedHelmetCount} / ${BleConstants.maxConcurrentConnections} 台'
          : '${connectedList.length} / ${BleConstants.maxConcurrentConnections} 台（${connectedList.map((d) => d.isPrimary ? '${d.name}[主]' : d.name).join('、')}）';
      final fw = connected ? _firmwareVersion(ble.deviceInfoJson) : null;
      setState(() {
        _values = {
          'App 版本': kAppVersionLabel,
          '內嵌地圖引擎': mapState.usesOpenStreetMap
              ? 'OpenStreetMap（免金鑰備援）'
              : mapState.engine.labelZh,
          if (Platform.isAndroid)
            'Android API 等級': app.androidSdkInt != null
                ? 'API ${app.androidSdkInt}'
                : _unavailable,
          if (Platform.isAndroid)
            'Android 背景電池': switch (androidBattery ??
                app.androidBatteryUnrestricted) {
              true => '不受限制（最佳）',
              false => '受系統省電限制（建議放行）',
              null => _unavailable,
            },
          '省電模式': '${app.powerMode.label} · ${app.powerMode.hz} Hz',
          '韌體確認頻率': connected && service.negotiatedHz != null
              ? '${service.negotiatedHz} Hz'
              : _unavailable,
          'App 生命週期': app.lifecycle.name,
          'BLE 連線': app.isDemoMode
              ? 'Demo（BLE 硬體停用）'
              : (app.connectedHelmetCount >= 2
                    ? '已同時連線 ${app.connectedHelmetCount} 台'
                    : ble.state.labelZh),
          '同時連線設備': app.isDemoMode ? _unavailable : multiLabel,
          'BLE RSSI': connected && ble.rssi != null
              ? '${ble.rssi} dBm'
              : _unavailable,
          'BLE 接收': ready
              ? '${rate(radio.rx, previous.$1, "幀/s")} · ${rate(radio.rxBytes, previous.$3, "B/s")}'
              : _unavailable,
          'BLE 傳送': ready
              ? '${rate(radio.tx, previous.$2, "幀/s")} · ${rate(radio.txBytes, previous.$4, "B/s")}'
              : _unavailable,
          '遙測序號缺口': connected && ble.protocolVersion >= 3
              ? '${radio.lost}'
              : _unavailable,
          'CRC 錯誤': connected && ble.protocolVersion >= 3
              ? '${radio.crc}'
              : _unavailable,
          '指令重試': connected && ble.protocolVersion >= 4
              ? '${radio.retries}'
              : _unavailable,
          'GPS 來源': app.isDemoMode ? 'Demo' : app.gpsState.source.labelZh,
          '定位品質': app.isDemoMode ? _unavailable : app.gpsState.quality.labelZh,
          '手機定位': switch (app.locationSession) {
            LocationSession.off => '已停止',
            LocationSession.map => '地圖前景',
            LocationSession.rideBackup => '騎乘備援',
            LocationSession.navigation => '導航',
          },
          if (Platform.isIOS)
            '即時動態': switch (iosStatus?.liveActivity) {
              'active' => '運作中',
              'stale' => '資料已逾時',
              'off' => '未啟動',
              _ => _unavailable,
            },
          if (Platform.isIOS)
            'iOS 背景工作視窗': switch (iosStatus?.backgroundWindow) {
              true => '運作中',
              false => '未啟動',
              null => _unavailable,
            },
          if (Platform.isIOS)
            'iOS 螢幕防休眠': switch (iosStatus?.keepScreenOn) {
              true => '啟用中（防止休眠）',
              false => '待機',
              null => _unavailable,
            },
          '跨裝置連動': sync.enabled
              ? '${sync.statusLabelZh} · ${sync.powerProfile.labelZh}（群組 ${sync.groupCode} · ${sync.relayState.labelZh}）'
              : '未啟用',
          'OLED Mirror 接收': ready && ble.protocolVersion >= 3
              ? rate(ble.oledFramesReceived, previous.$5, '幀/s')
              : _unavailable,
          'App 常駐記憶體': rss != null && rss > 0
              ? '${(rss / 1048576).toStringAsFixed(1)} MiB'
              : _unavailable,
          if (Platform.isAndroid)
            'Android 前景服務': androidRunning == null
                ? _unavailable
                : (androidRunning ? '運作中' : '已停止'),
          if (Platform.isMacOS)
            'macOS 防螢幕休眠': macStatus == null
                ? _unavailable
                : (macStatus.keepScreenOn ? '啟用中（防止休眠）' : '待機'),
          if (Platform.isMacOS)
            'macOS 防 App Nap': macStatus == null
                ? _unavailable
                : (macStatus.antiAppNap ? '運作中（低延遲保活）' : '待機'),
          if (Platform.isMacOS)
            'macOS 系統選單列': macStatus == null
                ? _unavailable
                : (macStatus.menuBarExtra ? '已啟用' : '未啟用'),
          if (!Platform.isMacOS || update.isEngineAvailable)
            '遠端熱更新引擎': update.isEngineAvailable
                ? 'Shorebird 已啟用（${update.currentPatchLabel}）'
                : '一般建置（未啟用熱更新）',
          'ESP32 韌體':
              fw ??
              (connected &&
                      !ble.isDataStale &&
                      ble.protocolVersion >= 3 &&
                      (app.telemetry?.fwMajor ?? 0) > 0
                  ? app.telemetry?.firmwareVersionText
                  : null) ??
              _unavailable,
        };
        _errors = [
          if (app.liveActivityError.isNotEmpty) redactDiagnosticLog(app.liveActivityError),
          ...app.settings.diagnosticLogs
              .where((log) => RegExp(r'失敗|逾時|遭拒|中斷|錯誤').hasMatch(log))
              .map(redactDiagnosticLog)
              .take(12),
        ];
      });
    } finally {
      _sampling = false;
    }
  }

  String? _firmwareVersion(String? info) {
    try {
      final fw = (jsonDecode(info ?? '{}') as Map)['fw'];
      return fw is String && RegExp(r'^\d+\.\d+\.\d+$').hasMatch(fw)
          ? fw
          : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _export(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox?;
    final position = box == null
        ? null
        : box.localToGlobal(Offset.zero) & box.size;
    final report = [
      'Smart Helmet HUD $kAppVersionLabel',
      DateTime.now().toIso8601String(),
      '',
      for (final line in _values.entries) '${line.key}  ${line.value}',
      '',
      '近期錯誤',
      ..._errors,
    ].join('\n');
    final useNativeSavePanel =
        !kIsWeb &&
        Platform.isMacOS &&
        !Platform.environment.containsKey('FLUTTER_TEST');
    if (useNativeSavePanel) {
      final savedPath = await ref
          .read(nativeSessionBridgeProvider)
          .saveTextFileOnMac(
            suggestedName: 'smart-helmet-diagnostics.txt',
            content: report,
            allowedExtension: 'txt',
          );
      if (savedPath != null && savedPath.isNotEmpty && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已儲存診斷報告並在 Finder 顯示')),
        );
      }
      return;
    }
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              Uint8List.fromList(utf8.encode(report)),
              mimeType: 'text/plain',
            ),
          ],
          fileNameOverrides: ['smart-helmet-diagnostics.txt'],
          sharePositionOrigin: position,
        ),
      );
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('無法匯出診斷報告')));
      }
    }
  }

  static const _overviewKeys = ['省電模式', 'BLE 連線', 'GPS 來源', 'App 版本'];

  @override
  Widget build(BuildContext context) {
    final detailItems = _values.entries
        .where((item) => !_overviewKeys.contains(item.key))
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('系統診斷'),
        actions: [
          Builder(
            builder: (context) => IconButton(
              icon: Icon(
                isMacOSPlatform
                    ? Icons.save_alt_rounded
                    : Icons.ios_share_rounded,
              ),
              tooltip: isMacOSPlatform ? '另存診斷報告' : '匯出診斷報告',
              onPressed: _values.isEmpty ? null : () => _export(context),
            ),
          ),
        ],
      ),
      body: DesktopPageContainer(
        maxWidth: 920,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pageHorizontal,
            10,
            AppSpacing.pageHorizontal,
            28,
          ),
          children: [
          if (_values.isEmpty)
            const HudCard(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('正在採樣系統診斷資訊…'),
                  ],
                ),
              ),
            )
          else
            HudCard(
              title: '即時摘要',
              subtitle: '每秒自動更新一次',
              icon: Icons.monitor_heart_outlined,
              child: Column(
                children: [
                  for (int i = 0; i < _overviewKeys.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    HudKvRow(
                      label: _overviewKeys[i],
                      value: _values[_overviewKeys[i]] ?? _unavailable,
                    ),
                  ],
                ],
              ),
            ),
          const SizedBox(height: AppSpacing.cardGap),
          HudDisclosure(
            title: '詳細數據',
            summary: detailItems.isEmpty
                ? '等待採樣'
                : '共 ${detailItems.length} 項系統與通訊指標',
            icon: Icons.analytics_outlined,
            child: Column(
              children: [
                for (int i = 0; i < detailItems.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  HudKvRow(
                    label: detailItems[i].key,
                    value: detailItems[i].value,
                    valueColor: detailItems[i].value == _unavailable
                        ? Theme.of(context).hintColor
                        : null,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),
          HudDisclosure(
            title: '近期錯誤',
            summary: _errors.isEmpty ? '無錯誤紀錄' : '${_errors.length} 筆',
            icon: Icons.warning_amber_rounded,
            iconColor: _errors.isEmpty
                ? context.hudColors.success
                : context.hudColors.danger,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_errors.isEmpty)
                  Row(
                    children: [
                      Icon(
                        Icons.check_circle_outline_rounded,
                        size: 18,
                        color: context.hudColors.success,
                      ),
                      const SizedBox(width: 8),
                      const Text('無錯誤紀錄'),
                    ],
                  ),
                for (final error in _errors)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: context.hudColors.danger.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(AppRadii.inner),
                      border: Border.all(
                        color: context.hudColors.danger.withValues(alpha: 0.25),
                      ),
                    ),
                    child: SelectableText(
                      error,
                      style: const TextStyle(fontSize: 12, height: 1.4),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}
