import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/constants/ble_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../models/helmet_telemetry.dart';
import '../../providers/cross_device_sync_provider.dart';
import '../../providers/helmet_app_provider.dart';
import '../../providers/map_provider.dart';
import '../../providers/remote_update_provider.dart';
import '../../services/ble/ble_service.dart';
import '../../services/device/device_manager.dart';
import '../../widgets/desktop_layout.dart';
import '../../widgets/status_badges.dart';

import '../sync/device_sync_page.dart';
import 'system_diagnostics_page.dart';

/// 6. 裝置設定頁：BLE 裝置管理、OLED 模式/亮度、蜂鳴器與 LED 測試、Google API Key、深淺色與診斷資訊
class SettingsPage extends ConsumerStatefulWidget {
  final bool active;
  const SettingsPage({super.key, this.active = true});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _apiKeyCtrl = TextEditingController();
  bool _loadedKey = false;
  bool _obscureKey = true;
  double? _pendingContrast;

  @override
  void dispose() {
    _apiKeyCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return const SizedBox.shrink();
    final app = ref.watch(helmetAppProvider);
    final ctrl = ref.read(helmetAppProvider.notifier);
    final mapState = ref.watch(mapProvider);
    final mapCtrl = ref.read(mapProvider.notifier);
    final update = ref.watch(remoteUpdateProvider);
    final updateCtrl = ref.read(remoteUpdateProvider.notifier);
    final sync = ref.watch(crossDeviceSyncProvider);
    final syncCtrl = ref.read(crossDeviceSyncProvider.notifier);
    final t = app.telemetry;

    if (!_loadedKey && app.initialized) {
      _loadedKey = true;
      _apiKeyCtrl.text = app.settings.googleApiKey;
    }

    final oledContrast =
        (_pendingContrast ?? (t?.oledContrast ?? 207).toDouble()).clamp(
          10.0,
          255.0,
        );
    final demoLocked = app.savingRide || app.activeRide != null;
    final bleBusy =
        app.ble.state == BleLinkState.scanning ||
        app.ble.state == BleLinkState.connecting ||
        app.ble.state == BleLinkState.reconnecting;

    return Scaffold(
      appBar: AppBar(
        title: const Text('裝置與系統設定'),
        actions: [
          IconButton(
            tooltip: '系統效能與診斷',
            icon: const Icon(Icons.monitor_heart_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const SystemDiagnosticsPage(),
              ),
            ),
          ),
        ],
      ),
      body: DesktopPageContainer(
        maxWidth: 920,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pageHorizontal,
            8,
            AppSpacing.pageHorizontal,
            32,
          ),
          children: [
            // 外觀主題（深色 / 淺色 / 依系統）
            HudCard(
              title: '顯示外觀',
              icon: Icons.contrast_rounded,
              child: SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.light,
                    label: FittedBox(fit: BoxFit.scaleDown, child: Text('淺色')),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    label: FittedBox(fit: BoxFit.scaleDown, child: Text('深色')),
                  ),
                  ButtonSegment(
                    value: ThemeMode.system,
                    label: FittedBox(fit: BoxFit.scaleDown, child: Text('依系統')),
                  ),
                ],
                selected: {app.settings.themeMode},
                onSelectionChanged: (s) => ctrl.setThemeMode(s.first),
              ),
            ),
            const SizedBox(height: AppSpacing.cardGap),

          if (!(isMacOSPlatform && !update.isEngineAvailable)) ...[
            _buildRemoteUpdateCard(context, update, updateCtrl),
            const SizedBox(height: AppSpacing.cardGap),
          ],

          // 運行模式切換（實體 BLE vs Demo 模擬模式）
          HudCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            borderColor: app.isDemoMode
                ? context.hudColors.warning.withValues(alpha: 0.45)
                : null,
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color:
                      (app.isDemoMode
                              ? context.hudColors.warning
                              : context.hudColors.info)
                          .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  app.isDemoMode ? Icons.science_outlined : Icons.sensors,
                  size: 18,
                  color: app.isDemoMode
                      ? context.hudColors.warning
                      : context.hudColors.info,
                ),
              ),
              title: const Text('Demo 模擬模式'),
              subtitle: Text(
                demoLocked
                    ? '請先儲存進行中的騎乘紀錄後再切換。'
                    : '未連上安全帽時，可預覽儀表、導航與警報流程。',
              ),
              value: app.isDemoMode,
              onChanged: demoLocked ? null : ctrl.setDemoMode,
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          // BLE 裝置管理（支援最多同時連線 4 台設備）
          HudCard(
            title: '安全帽連線',
            icon: Icons.bluetooth_searching_rounded,
            iconColor: app.ble.isConnected
                ? context.hudColors.success
                : context.hudColors.info,
            trailing: StatusPill(
              icon: app.ble.isConnected
                  ? Icons.bluetooth_connected
                  : Icons.bluetooth,
              label: app.connectedHelmetCount >= 2
                  ? '已連 ${app.connectedHelmetCount} 台'
                  : app.ble.state.labelZh,
              color: app.ble.isConnected
                  ? context.hudColors.success
                  : context.hudColors.info,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  app.ble.statusDetail,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (bleBusy) ...[
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadii.pill),
                    child: const LinearProgressIndicator(minHeight: 4),
                  ),
                ],
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final textScale = MediaQuery.textScalerOf(
                      context,
                    ).scale(1.0);
                    final stack = constraints.maxWidth < 310 || textScale > 1.3;
                    final atCapacity =
                        app.connectedHelmetCount >=
                        BleConstants.maxConcurrentConnections;
                    final scanBtn = FilledButton.icon(
                      onPressed: atCapacity
                          ? null
                          : () => ctrl.startBleScan(autoConnect: false),
                      style: FilledButton.styleFrom(
                        backgroundColor: context.hudColors.info,
                        foregroundColor: context.hudColors.onInfo,
                      ),
                      icon: const Icon(Icons.search_rounded),
                      label: Text(
                        atCapacity
                            ? '已達上限 (${BleConstants.maxConcurrentConnections} 台)'
                            : (app.ble.isConnected ? '搜尋更多' : '搜尋安全帽'),
                      ),
                    );
                    final secondaryBtn = app.ble.isConnected
                        ? OutlinedButton.icon(
                            onPressed: ctrl.disconnectHelmet,
                            icon: const Icon(Icons.link_off_rounded, size: 18),
                            label: Text(
                              app.connectedHelmetCount >= 2 ? '全部中斷' : '中斷連線',
                            ),
                          )
                        : OutlinedButton.icon(
                            onPressed: ctrl.reconnectHelmet,
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: Text(
                              app.settings.savedDeviceIds.length >= 2
                                  ? '重連全部'
                                  : '快速重連',
                            ),
                          );
                    if (stack) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          scanBtn,
                          const SizedBox(height: 8),
                          secondaryBtn,
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(flex: 3, child: scanBtn),
                        const SizedBox(width: 8),
                        Expanded(flex: 2, child: secondaryBtn),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 4),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('自動重連'),
                  subtitle: const Text(
                    '自動連線至已記憶的安全帽（最多同時 ${BleConstants.maxConcurrentConnections} 台）。',
                  ),
                  value: app.settings.autoReconnect,
                  onChanged: ctrl.setAutoReconnect,
                ),
                if (app.connectedHelmets.isNotEmpty) ...[
                  const Divider(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '已管理設備（${app.connectedHelmetCount}/${BleConstants.maxConcurrentConnections} 台在線）',
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ...app.connectedHelmets.map(
                    (dev) => _buildConnectedDeviceTile(context, dev, ctrl),
                  ),
                  if (app.connectedHelmetCount >= 2)
                    Padding(
                      padding: const EdgeInsets.only(top: 2, bottom: 4),
                      child: Text(
                        '導航轉向、系統時間與解除警報會同步廣播至全部已連設備；主儀表與 OLED 鏡像聚焦於主設備。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
                if (app.discoveredHelmets.isNotEmpty) ...[
                  const Divider(height: 16),
                  Text(
                    app.ble.isConnected
                        ? '已搜尋到的安全帽裝置（可加入同時連線）'
                        : '已搜尋到的安全帽裝置（點擊連線）',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 8),
                  ...app.discoveredHelmets.map((d) {
                    BleConnectedDevice? existing;
                    for (final item in app.connectedHelmets) {
                      if (item.id == d.id) {
                        existing = item;
                        break;
                      }
                    }
                    final alreadyConnected = existing?.isConnected == true;
                    final alreadyConnecting =
                        existing?.state == BleLinkState.connecting;
                    final atCapacity =
                        app.connectedHelmetCount >=
                        BleConstants.maxConcurrentConnections;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(
                          context,
                        ).colorScheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(AppRadii.inner),
                        border: Border.all(
                          color: alreadyConnected
                              ? context.hudColors.success.withValues(alpha: 0.4)
                              : Theme.of(context).colorScheme.outlineVariant,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.sports_motorsports_outlined,
                            color: alreadyConnected
                                ? context.hudColors.success
                                : context.hudColors.info,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  d.name,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                                Text(
                                  '${d.id} · RSSI ${d.rssi} dBm',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (alreadyConnected)
                            StatusPill(
                              icon: Icons.check_circle_outline,
                              label: '已連線',
                              color: context.hudColors.success,
                            )
                          else
                            FilledButton.tonal(
                              onPressed: alreadyConnecting || atCapacity
                                  ? null
                                  : () => ctrl.connectHelmet(d),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 38),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                              ),
                              child: Text(
                                alreadyConnecting
                                    ? '連線中…'
                                    : (app.ble.isConnected ? '加入連線' : '連線'),
                              ),
                            ),
                        ],
                      ),
                    );
                  }),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          // 跨裝置即時連動（iOS / Android / macOS 全平台互連）
          HudCard(
            title: '跨裝置連動（iOS / Android / macOS）',
            subtitle: sync.enabled
                ? '配對碼 ${sync.groupCode} · 導航接力、遙測警報鏡像與資料雙向同步'
                : '同 Wi-Fi／熱點自動互連，亦可填寫遠端中繼跨網路即時同步。',
            icon: Icons.devices_rounded,
            iconColor: sync.hasPeers
                ? context.hudColors.success
                : context.hudColors.info,
            trailing: StatusPill(
              icon: sync.hasPeers ? Icons.link_rounded : Icons.hub_outlined,
              label: sync.statusLabelZh,
              color: sync.urgentAlarmPeer != null
                  ? context.hudColors.danger
                  : sync.hasPeers
                  ? context.hudColors.success
                  : context.hudColors.info,
            ),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const DeviceSyncPage(),
                      ),
                    ),
                    icon: const Icon(Icons.tune_rounded, size: 17),
                    label: const Text('開啟跨裝置連動中心'),
                  ),
                ),
                const SizedBox(width: 8),
                Switch(value: sync.enabled, onChanged: syncCtrl.setEnabled),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          if (mapState.availableEngines.length > 1) ...[
            HudCard(
              title: '內嵌地圖引擎',
              subtitle: isMacOSPlatform
                  ? '可在導航頁右上角或快捷鍵 ⌘M 自由切換；Apple 地圖與 OpenStreetMap 免金鑰運行。'
                  : '可在導航頁自由切換 Google Maps、免金鑰 OpenStreetMap${mapState.availableEngines.contains(NativeMapEngine.appleMapKit) ? " 或 Apple 地圖" : ""}。',
              icon: Icons.map_rounded,
              trailing: StatusPill(
                icon: switch (mapState.engine) {
                  NativeMapEngine.appleMapKit => Icons.explore_rounded,
                  NativeMapEngine.openStreetMap => Icons.map_outlined,
                  NativeMapEngine.googleMaps => Icons.public_rounded,
                },
                label: mapState.engine.labelZh,
                color: context.hudColors.info,
              ),
              child: SegmentedButton<NativeMapEngine>(
                showSelectedIcon: false,
                segments: mapState.availableEngines
                    .map(
                      (engine) => ButtonSegment<NativeMapEngine>(
                        value: engine,
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(engine.labelZh),
                        ),
                      ),
                    )
                    .toList(),
                selected: {mapState.engine},
                onSelectionChanged: (s) => mapCtrl.setEngine(s.first),
              ),
            ),
            const SizedBox(height: AppSpacing.cardGap),
          ],

          // OLED 顯示模式、亮度與更新頻率
          _settingsGroup(
            id: 'display',
            title: '安全帽顯示',
            detail: t != null
                ? '${t.oledMode.labelZh} · 亮度 ${((oledContrast / 255) * 100).round()}% · ${t.telemetryHz} Hz'
                : 'OLED 模式、亮度與遙測頻率',
            icon: Icons.monitor_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!app.isDemoMode && app.connectedHelmetCount >= 2) ...[
                  _buildBroadcastToggle(context, app, ctrl),
                  const Divider(height: 12),
                ],
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('OLED 智慧模式'),
                  subtitle: Text(!app.isLinkActive
                      ? '連線後可用'
                      : app.smartOled
                      ? '主帽限定 · 手動選模式會關閉'
                      : '騎乘放大速度，停等顯示時間或標準 HUD'),
                  value: app.smartOled,
                  onChanged: app.isLinkActive ? ctrl.setSmartOled : null,
                ),
                Text(
                  'OLED 顯示模式',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: HelmetOledMode.available(
                    extended: app.isDemoMode || t?.supportsExtendedOledModes == true,
                  ).map((m) {
                    final selected = t?.oledMode == m;
                    return ChoiceChip(
                      label: Text(m.labelZh),
                      selected: selected,
                      showCheckmark: false,
                      onSelected: app.isLinkActive
                          ? (_) => ctrl.sendHelmetCommand(
                              BleConstants.cmdSetOledMode,
                              m.code,
                            )
                          : null,
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Text(
                      'OLED 亮度（對比度）',
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    const Spacer(),
                    Text(
                      '${((oledContrast / 255) * 100).round()}% (${oledContrast.round()})',
                      style: TextStyle(
                        color: context.hudColors.info,
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: oledContrast,
                  min: 10,
                  max: 255,
                  divisions: 24,
                  onChanged: app.isLinkActive
                      ? (v) => setState(() => _pendingContrast = v)
                      : null,
                  onChangeEnd: app.isLinkActive
                      ? (v) {
                          setState(() => _pendingContrast = null);
                          ctrl.sendHelmetCommand(
                            BleConstants.cmdSetOledBrightness,
                            v.round(),
                          );
                        }
                      : null,
                ),
                const SizedBox(height: 6),
                Text(
                  'BLE 遙測同步頻率（目標 5~10 Hz）',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                const SizedBox(height: 8),
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: 5,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('5 Hz 省電'),
                      ),
                    ),
                    ButtonSegment(
                      value: 8,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('8 Hz 標準'),
                      ),
                    ),
                    ButtonSegment(
                      value: 10,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('10 Hz 極速'),
                      ),
                    ),
                  ],
                  selected: {
                    [5, 8, 10].contains(t?.telemetryHz) ? t!.telemetryHz : 8,
                  },
                  onSelectionChanged: app.isLinkActive
                      ? (s) => ctrl.sendHelmetCommand(
                          BleConstants.cmdSetTelemetryHz,
                          s.first,
                        )
                      : null,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          // 蜂鳴器與 LED 硬體測試
          _settingsGroup(
            id: 'hardware',
            title: '硬體測試',
            detail: t != null
                ? '${t.buzzerMuted ? "蜂鳴器靜音" : "蜂鳴器啟用"} · LED ${t.ledMode.labelZh}'
                : '蜂鳴器與 LED 測試',
            icon: Icons.campaign_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!app.isDemoMode && app.connectedHelmetCount >= 2) ...[
                  _buildBroadcastToggle(context, app, ctrl),
                  const Divider(height: 12),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('蜂鳴器靜音模式'),
                  subtitle: const Text('適合室內或夜間測試時使用。'),
                  value: t?.buzzerMuted ?? false,
                  onChanged: app.isLinkActive
                      ? (v) => ctrl.sendHelmetCommand(
                          BleConstants.cmdSetMute,
                          v ? 1 : 0,
                        )
                      : null,
                ),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final textScale = MediaQuery.textScalerOf(
                      context,
                    ).scale(1.0);
                    final stack = constraints.maxWidth < 310 || textScale > 1.3;
                    final beepBtn = FilledButton.tonalIcon(
                      onPressed: app.isLinkActive
                          ? () => ctrl.sendHelmetCommand(
                              BleConstants.cmdBeepTest,
                              25,
                            )
                          : null,
                      icon: const Icon(Icons.volume_up_rounded, size: 18),
                      label: const Text('蜂鳴器測試'),
                    );
                    final ledBtn = FilledButton.tonalIcon(
                      onPressed: app.isLinkActive
                          ? () => ctrl.sendHelmetCommand(
                              BleConstants.cmdLedTest,
                              10,
                            )
                          : null,
                      icon: const Icon(Icons.lightbulb_outline, size: 18),
                      label: const Text('LED 閃爍測試'),
                    );
                    if (stack) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [beepBtn, const SizedBox(height: 8), ledBtn],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: beepBtn),
                        const SizedBox(width: 8),
                        Expanded(child: ledBtn),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 12),
                Text(
                  'LED (GPIO21) 控制模式',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                const SizedBox(height: 8),
                SegmentedButton<HelmetLedMode>(
                  showSelectedIcon: false,
                  segments: HelmetLedMode.values
                      .map(
                        (m) => ButtonSegment(
                          value: m,
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(m.labelZh),
                          ),
                        ),
                      )
                      .toList(),
                  selected: {t?.ledMode ?? HelmetLedMode.auto},
                  onSelectionChanged: app.isLinkActive
                      ? (s) => ctrl.sendHelmetCommand(
                          BleConstants.cmdSetLedMode,
                          s.first.code,
                        )
                      : null,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          // Google Maps API Key 與導航設定
          _settingsGroup(
            id: 'navigation',
            title: '導航與騎乘',
            detail:
                '${app.settings.routeTravelMode == "TWO_WHEELER" ? "機車路線" : "汽車路線"} · 定位與停車記憶',
            icon: Icons.map_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _apiKeyCtrl,
                  obscureText: _obscureKey,
                  decoration: InputDecoration(
                    labelText: isMacOSPlatform
                        ? 'Google Maps / Places / Routes API 金鑰'
                        : 'Google Places / Routes API 金鑰',
                    hintText: '輸入本機 API 金鑰',
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: _obscureKey ? '顯示金鑰' : '隱藏金鑰',
                      icon: Icon(
                        _obscureKey
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      onPressed: () =>
                          setState(() => _obscureKey = !_obscureKey),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => ctrl.saveGoogleApiKey(_apiKeyCtrl.text),
                  icon: const Icon(Icons.key_rounded, size: 18),
                  label: const Text('儲存本機 API Key'),
                ),
                const SizedBox(height: 12),
                Text('路線類型', style: Theme.of(context).textTheme.labelMedium),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: 'TWO_WHEELER',
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('機車路線'),
                      ),
                    ),
                    ButtonSegment(
                      value: 'DRIVE',
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('汽車路線'),
                      ),
                    ),
                  ],
                  selected: {app.settings.routeTravelMode},
                  onSelectionChanged: (s) => ctrl.setTravelMode(s.first),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('機車路線避開高速公路與收費路段'),
                  subtitle: const Text('適用於 Google 機車路線。'),
                  value: app.settings.avoidHighwaysForTwoWheeler,
                  onChanged: ctrl.setAvoidHighways,
                ),
                const SizedBox(height: 6),
                Text('定位來源偏好', style: Theme.of(context).textTheme.labelMedium),
                const SizedBox(height: 8),
                SegmentedButton<GpsSourcePreference>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: GpsSourcePreference.auto,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('智慧品質'),
                      ),
                    ),
                    ButtonSegment(
                      value: GpsSourcePreference.preferHelmet,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('安全帽'),
                      ),
                    ),
                    ButtonSegment(
                      value: GpsSourcePreference.preferPhone,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('手機'),
                      ),
                    ),
                  ],
                  selected: {app.settings.gpsSourcePreference},
                  onSelectionChanged: (s) =>
                      ctrl.setGpsSourcePreference(s.first),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('手機 GPS 備援'),
                  subtitle: const Text('安全帽定位不足時，自動切用手機定位。'),
                  value: app.settings.usePhoneGpsFallback,
                  onChanged: ctrl.setUsePhoneGpsFallback,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('導航背景運作'),
                  subtitle: const Text('導航進行時維持背景定位與同步。'),
                  value: app.settings.backgroundSessionEnabled,
                  onChanged: ctrl.toggleBackgroundSession,
                ),
                if (!kIsWeb && Platform.isAndroid) ...[
                  const SizedBox(height: 4),
                  _buildAndroidBatteryTile(context, app, ctrl),
                  const SizedBox(height: 6),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('騎乘提醒'),
                  subtitle: const Text('依彎道、傾角與騎乘時間提供安全提醒。'),
                  value: app.settings.roadSafetyAdvisorEnabled,
                  onChanged: ctrl.setRoadSafetyAdvisorEnabled,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('自動記憶停車位置'),
                  subtitle: const Text('騎乘結束或安全帽靜止斷線時自動保存。'),
                  value: app.settings.autoSaveParkingSpot,
                  onChanged: ctrl.setAutoSaveParkingSpot,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          // 韌體版本與診斷資訊
          _settingsGroup(
            id: 'diagnostics',
            title: '裝置資訊',
            detail: 'App $kAppVersionLabel · 韌體與連線明細',
            icon: Icons.bug_report_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const HudKvRow(label: 'App 版本', value: kAppVersionLabel),
                const Divider(height: 1),
                HudKvRow(
                  label: '內嵌地圖引擎',
                  value: mapState.usesOpenStreetMap
                      ? 'OpenStreetMap（免金鑰備援）'
                      : mapState.engine.labelZh,
                ),
                const Divider(height: 1),
                const HudKvRow(label: '硬體主控板', value: 'GOOUUU ESP32-S3-CAM V1.5'),
                const Divider(height: 1),
                HudKvRow(
                  label: '安全帽韌體版本',
                  value: t?.firmwareVersionText ?? '未連線 (相容 v4 / v3 / v2)',
                ),
                const Divider(height: 1),
                HudKvRow(
                  label: '同時連線裝置',
                  value:
                      '${app.connectedHelmetCount} / ${BleConstants.maxConcurrentConnections} 台',
                ),
                const Divider(height: 1),
                HudKvRow(
                  label: 'BLE 通訊協定',
                  value:
                      'Protocol v${app.ble.protocolVersion} (CRC-16 / ACK / TTL / 防重放)',
                ),
                const Divider(height: 1),
                HudKvRow(
                  label: 'V4 裝置授權 / ACK',
                  value:
                      '${app.ble.authAuthorized ? "已授權" : "待授權"} · ACK ${app.ble.acksReceived} 成功 / ${app.ble.ackFailures} 失敗',
                ),
                const Divider(height: 1),
                HudKvRow(
                  label: '防重放 / 狀態恢復',
                  value:
                      '攔截 ${app.ble.replayPacketsDropped} 筆 · ${app.ble.singleCentralRestoreEnabled ? "單一 CentralManager" : "待機"}',
                ),
                if (app.ble.lastAckSummary != null) ...[
                  const Divider(height: 1),
                  HudKvRow(label: '最新 ACK 回執', value: app.ble.lastAckSummary!),
                ],
                const Divider(height: 1),
                HudKvRow(
                  label: 'Google Routes 診斷',
                  value:
                      ref
                          .read(googleMapsServiceProvider)
                          .lastGoogleRouteDiagnostic ??
                      '尚未發起路線請求',
                ),
                const Divider(height: 1),
                HudKvRow(
                  label: '背景保活 / 即時動態',
                  value:
                      '背景:${app.backgroundSessionActive ? "運作中" : "待機"} · LiveActivity:${app.liveActivityActive ? "啟用" : "未啟動"}',
                ),
                if (app.liveActivityError.isNotEmpty) ...[
                  const Divider(height: 1),
                  HudKvRow(
                    label: 'LiveActivity 診斷',
                    value: app.liveActivityError,
                    valueColor: context.hudColors.warning,
                  ),
                ],
                const Divider(height: 1),
                const HudKvRow(label: '電池電量硬體', value: '未配置分壓 ADC（不虛構電量）'),
                const Divider(height: 1),
                const HudKvRow(label: '硬體擴充模組', value: '相機 / Wi-Fi / 外接擴充預設停用'),
                const Divider(height: 1),
                HudKvRow(
                  label: '裝置資訊 JSON',
                  value: app.ble.deviceInfoJson ?? '--',
                ),
                if (app.settings.diagnosticLogs.isNotEmpty) ...[
                  const Divider(height: 20),
                  Text(
                    '近期連線診斷日誌',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(AppRadii.inner),
                    ),
                    child: Text(
                      app.settings.diagnosticLogs.take(12).join('\n'),
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 10.5,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildRemoteUpdateCard(
    BuildContext context,
    RemoteUpdateState update,
    RemoteUpdateController updateCtrl,
  ) {
    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    final (pillIcon, pillColor, pillFilled) = switch (update.phase) {
      RemoteUpdatePhase.restartRequired => (
        Icons.restart_alt_rounded,
        colors.success,
        true,
      ),
      RemoteUpdatePhase.available => (
        Icons.system_update_outlined,
        colors.info,
        true,
      ),
      RemoteUpdatePhase.upToDate => (
        Icons.check_circle_outline,
        colors.success,
        false,
      ),
      RemoteUpdatePhase.checking || RemoteUpdatePhase.downloading => (
        Icons.sync_rounded,
        colors.info,
        false,
      ),
      RemoteUpdatePhase.error => (
        Icons.error_outline_rounded,
        colors.danger,
        false,
      ),
      RemoteUpdatePhase.unavailable => (
        Icons.build_outlined,
        scheme.onSurfaceVariant,
        false,
      ),
      RemoteUpdatePhase.idle => (
        Icons.cloud_done_outlined,
        update.isEngineAvailable ? colors.info : scheme.onSurfaceVariant,
        false,
      ),
    };

    final versionSummary = [
      kAppVersionLabel,
      update.currentPatchLabel,
      update.statusLabelZh,
    ].join(' · ');

    return HudDisclosure(
      key: const PageStorageKey('settings-remote-update'),
      title: '遠端更新 (OTA)',
      summary: versionSummary,
      icon: Icons.system_update_outlined,
      iconColor: pillColor,
      initiallyExpanded: update.shouldShowDashboardBanner,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              StatusPill(
                icon: pillIcon,
                label: update.statusLabelZh,
                color: pillColor,
                filled: pillFilled,
              ),
              if (update.lastCheckedAt != null)
                Text(
                  '上次檢查 ${DateFormat('HH:mm').format(update.lastCheckedAt!)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            update.statusDetail,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (update.isBusy) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.pill),
              child: const LinearProgressIndicator(minHeight: 4),
            ),
          ],
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final textScale = MediaQuery.textScalerOf(context).scale(1.0);
              final stack = constraints.maxWidth < 310 || textScale > 1.3;
              final primaryBtn = update.phase == RemoteUpdatePhase.available
                  ? FilledButton.icon(
                      onPressed: update.isBusy
                          ? null
                          : updateCtrl.downloadUpdate,
                      style: FilledButton.styleFrom(
                        backgroundColor: colors.info,
                        foregroundColor: colors.onInfo,
                      ),
                      icon: const Icon(Icons.download_rounded, size: 19),
                      label: const Text('下載更新'),
                    )
                  : FilledButton.tonalIcon(
                      onPressed: !update.isEngineAvailable || update.isBusy
                          ? null
                          : updateCtrl.checkForUpdate,
                      style: FilledButton.styleFrom(
                        backgroundColor: scheme.primaryContainer,
                        foregroundColor: scheme.onPrimaryContainer,
                      ),
                      icon: const Icon(Icons.cloud_sync_outlined, size: 19),
                      label: const Text('檢查遠端更新'),
                    );
              final infoBtn = OutlinedButton.icon(
                onPressed: () => _showRemoteUpdateHelp(context),
                icon: const Icon(Icons.help_outline_rounded, size: 18),
                label: const Text('說明'),
              );
              if (stack) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [primaryBtn, const SizedBox(height: 8), infoBtn],
                );
              }
              return Row(
                children: [
                  Expanded(flex: 3, child: primaryBtn),
                  const SizedBox(width: 8),
                  Expanded(flex: 2, child: infoBtn),
                ],
              );
            },
          ),
          const SizedBox(height: 4),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('自動檢查並下載'),
            subtitle: const Text('下次開啟 App 時套用。'),
            value: update.autoCheckEnabled,
            onChanged: update.isEngineAvailable
                ? updateCtrl.setAutoCheckEnabled
                : null,
          ),
        ],
      ),
    );
  }

  void _showRemoteUpdateHelp(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('遠端更新說明'),
        scrollable: true,
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Flutter 更新下載後，關閉並重開 App 即可套用。'),
            SizedBox(height: 10),
            Text('原生程式和權限變更需安裝新版 App。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('關閉'),
          ),
        ],
      ),
    );
  }

  Widget _buildAndroidBatteryTile(
    BuildContext context,
    HelmetAppState app,
    HelmetAppController ctrl,
  ) {
    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    final unrestricted = app.androidBatteryUnrestricted == true;
    final tone = unrestricted ? colors.success : colors.warning;
    final subtitle = unrestricted
        ? '已設為不受限制，鎖屏與背景可穩定維持連線與定位。'
        : '建議於系統設定將電池改為「不受限制」，避免鎖屏後被省電中斷。';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.inner),
        border: Border.all(color: tone.withValues(alpha: 0.30)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final textScale = MediaQuery.textScalerOf(context).scale(1.0);
          final stack = constraints.maxWidth < 300 || textScale > 1.3;
          final header = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                unrestricted
                    ? Icons.battery_charging_full_rounded
                    : Icons.battery_alert_rounded,
                size: 20,
                color: tone,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      unrestricted
                          ? 'Android 背景電池：不受限制'
                          : 'Android 背景電池：受省電限制',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          );
          final actionBtn = FilledButton.tonalIcon(
            onPressed: ctrl.openAndroidBatterySettings,
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 38),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            icon: const Icon(Icons.tune_rounded, size: 17),
            label: Text(unrestricted ? '檢查設定' : '前往設定'),
          );
          if (stack) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [header, const SizedBox(height: 8), actionBtn],
            );
          }
          return Row(
            children: [
              Expanded(child: header),
              const SizedBox(width: 10),
              actionBtn,
            ],
          );
        },
      ),
    );
  }

  Widget _buildConnectedDeviceTile(
    BuildContext context,
    BleConnectedDevice dev,
    HelmetAppController ctrl,
  ) {
    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    final alarm = dev.lastTelemetry?.alarmState;
    final isUrgent =
        alarm == HelmetAlarmState.countdown || alarm == HelmetAlarmState.alarm;
    final accent = isUrgent
        ? colors.danger
        : (dev.isConnected
              ? (dev.isPrimary ? colors.info : colors.success)
              : colors.warning);
    final metaParts = <String>[
      if (dev.isConnected) 'v${dev.protocolVersion}',
      if (dev.rssi != null) '${dev.rssi} dBm',
      if (dev.isConnected && dev.isDataStale) '資料逾時',
      if (!dev.isConnected) dev.state.labelZh,
      if (isUrgent) alarm!.labelZh,
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.inner),
        border: Border.all(
          color: dev.isPrimary || isUrgent
              ? accent.withValues(alpha: 0.48)
              : scheme.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                dev.isConnected
                    ? Icons.bluetooth_connected
                    : Icons.bluetooth_searching_rounded,
                size: 18,
                color: accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  dev.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              StatusPill(
                icon: dev.isPrimary
                    ? Icons.verified_user_outlined
                    : (isUrgent
                          ? Icons.warning_amber_rounded
                          : Icons.bluetooth_connected),
                label: isUrgent
                    ? '警報中'
                    : (dev.isPrimary
                          ? '主設備'
                          : (dev.isConnected ? '副設備' : dev.state.labelZh)),
                color: accent,
                filled: isUrgent,
              ),
            ],
          ),
          if (metaParts.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '${dev.id} · ${metaParts.join(' · ')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (dev.isConnected && !dev.isPrimary)
                OutlinedButton.icon(
                  onPressed: () => ctrl.setPrimaryHelmet(dev.id),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  icon: const Icon(Icons.check_circle_outline, size: 16),
                  label: const Text('設為主設備'),
                ),
              OutlinedButton.icon(
                onPressed: () => ctrl.disconnectHelmetById(dev.id),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                icon: const Icon(Icons.link_off_rounded, size: 16),
                label: const Text('中斷'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBroadcastToggle(
    BuildContext context,
    HelmetAppState app,
    HelmetAppController ctrl,
  ) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text('同步套用至全部已連線設備（${app.connectedHelmetCount} 台）'),
      subtitle: Text(
        '關閉時僅套用至主設備（${app.ble.deviceName ?? "主安全帽"}）。',
      ),
      value: app.broadcastCommandsToAll,
      onChanged: ctrl.setBroadcastCommandsToAll,
    );
  }

  Widget _settingsGroup({
    required String id,
    required String title,
    required String detail,
    required IconData icon,
    required Widget child,
  }) => HudDisclosure(
    key: PageStorageKey('settings-$id'),
    title: title,
    summary: detail,
    icon: icon,
    child: child,
  );
}
