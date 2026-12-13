import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/constants/ble_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import '../../providers/cross_device_sync_provider.dart';
import '../../providers/helmet_app_provider.dart';
import '../../providers/remote_update_provider.dart';
import '../../providers/routing_provider.dart';
import '../../services/ble/ble_service.dart';
import '../../services/device/device_manager.dart';
import '../../services/safety/road_safety_advisor.dart';
import '../../services/sync/sync_protocol.dart';
import '../../widgets/attitude_horizon_widget.dart';
import '../../widgets/desktop_layout.dart';
import '../../widgets/oled_mirror_widget.dart';
import '../../widgets/speed_gauge_widget.dart';
import '../../widgets/status_badges.dart';
import '../preflight/preflight_page.dart';
import '../riding/focus_riding_page.dart';
import '../sync/device_sync_page.dart';

/// 1. 首頁儀表板：優先呈現速度、連線與警報，其次為主要騎乘行動與停車記憶，技術明細按需展開
class DashboardPage extends ConsumerStatefulWidget {
  final VoidCallback onOpenNavigation;
  final VoidCallback onOpenSafety;
  final VoidCallback onOpenSettings;

  const DashboardPage({
    super.key,
    required this.onOpenNavigation,
    required this.onOpenSafety,
    required this.onOpenSettings,
  });

  @override
  ConsumerState<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends ConsumerState<DashboardPage> {
  final _mirrorKey = GlobalKey();
  final _viewportKey = GlobalKey();
  bool _visibilityCheckQueued = false;
  bool _detailsExpanded = false;

  void _checkMirrorVisibility() {
    if (_visibilityCheckQueued) return;
    _visibilityCheckQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _visibilityCheckQueued = false;
      final mirror =
          _mirrorKey.currentContext?.findRenderObject() as RenderBox?;
      final viewport =
          _viewportKey.currentContext?.findRenderObject() as RenderBox?;
      final visible =
          ModalRoute.isCurrentOf(context) != false &&
          mirror != null &&
          mirror.hasSize &&
          viewport != null &&
          viewport.hasSize &&
          (mirror.localToGlobal(Offset.zero) & mirror.size).overlaps(
            viewport.localToGlobal(Offset.zero) & viewport.size,
          );
      ref.read(helmetAppProvider.notifier).setDashboardMirrorVisible(visible);
    });
  }

  void _openFocusMode() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const FocusRidingPage()),
    );
  }

  void _openPreflight() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PreflightPage(
          onOpenSettings: widget.onOpenSettings,
          onOpenSafety: widget.onOpenSafety,
        ),
      ),
    );
  }

  void _openDeviceSync() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const DeviceSyncPage()));
  }

  @override
  Widget build(BuildContext context) {
    ModalRoute.isCurrentOf(context);
    _checkMirrorVisibility();
    ref.watch(
      helmetAppProvider.select(
        (s) => (
          live: s.isLiveConnected,
          demo: s.isDemoMode,
          stale: s.ble.isDataStale,
          state: s.ble.state,
          connectedCount: s.connectedHelmetCount,
          primaryName: s.ble.deviceName,
          secondaryAlarm: s.secondaryUrgentAlarm,
          details: _detailsExpanded
              ? (
                  s.telemetry,
                  s.measuredHz,
                  s.ble.protocolVersion,
                  s.ble.rssi,
                  s.ble.authAuthorized,
                  s.settings.gpsSourcePreference,
                  s.ringBufferSampleCount,
                  s.ringBufferFrozen,
                )
              : null,
          gps: (
            s.gpsState.source,
            s.gpsState.quality,
            s.gpsState.location != null,
            s.gpsState.speedKmh,
            s.gpsState.rejectedJump,
            s.gpsState.isStale,
          ),
          helmetSpeed: (s.telemetry?.speedKmh, s.telemetry?.gpsSpeedValid),
          alarm: (
            s.telemetry?.alarmState,
            s.telemetry?.secondsLeft,
            s.telemetry?.detectEnabled,
          ),
          advising: s.safetyAdvisories.isEmpty
              ? null
              : (
                  s.safetyAdvisories.first.title,
                  s.safetyAdvisories.first.detail,
                ),
          ride: (
            s.activeRide?.distanceMeters,
            s.activeRide?.isDemo,
            s.savingRide,
            s.initialized,
          ),
          nav: (
            s.navigation.isNavigating,
            s.navigation.guidancePaused,
            s.navigation.nextManeuver,
            s.navigation.distanceToNextTurnMeters,
          ),
          parking: s.latestParkingSpot,
        ),
      ),
    );
    final desktopMonitor = isMacOSPlatform && MediaQuery.sizeOf(context).width >= 1100;
    final app = ref.read(helmetAppProvider);
    final ctrl = ref.read(helmetAppProvider.notifier);
    final t = app.telemetry;
    final gps = app.gpsState;
    final phoneSpeed = gps.source == ActiveGpsSource.phoneFallback;
    final speedStale =
        gps.isStale ||
        gps.rejectedJump ||
        (!phoneSpeed && (!app.isLinkActive || app.ble.isDataStale));

    final isAlarmUrgent =
        t != null &&
        (t.alarmState == HelmetAlarmState.countdown ||
            t.alarmState == HelmetAlarmState.alarm);
    final secondaryAlarm = app.isDemoMode ? null : app.secondaryUrgentAlarm;
    final hasAnyUrgentAlarm = isAlarmUrgent || secondaryAlarm != null;

    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    final multiCount = app.connectedHelmetCount;
    final primaryShortName = (app.ble.deviceName ?? 'Helmet-S3').trim();
    final (linkLabel, linkIcon, linkColor) = switch ((
      app.isDemoMode,
      app.isLiveConnected,
      app.ble.isDataStale,
      multiCount >= 2,
    )) {
      (true, _, _, _) => ('Demo 模擬', Icons.science_outlined, colors.warning),
      (false, true, true, true) => (
        '已連 $multiCount 台 · 訊號逾時',
        Icons.bluetooth_disabled,
        colors.danger,
      ),
      (false, true, true, false) => (
        '訊號逾時',
        Icons.bluetooth_disabled,
        colors.danger,
      ),
      (false, true, false, true) => (
        '已連 $multiCount 台 · $primaryShortName',
        Icons.bluetooth_connected,
        colors.success,
      ),
      (false, true, false, false) => (
        '安全帽已連線',
        Icons.bluetooth_connected,
        colors.success,
      ),
      _ => (
        app.ble.state.labelZh,
        Icons.bluetooth_searching,
        scheme.onSurfaceVariant,
      ),
    };

    final (safetyLabel, safetyIcon, safetyColor) = switch ((
      t,
      isAlarmUrgent,
      secondaryAlarm != null,
    )) {
      (_, true, _) => ('警報中', Icons.warning_amber_rounded, colors.danger),
      (_, false, true) => ('副帽警報', Icons.warning_amber_rounded, colors.danger),
      _ when !app.isLinkActive =>
        ('尚未連線', Icons.shield_outlined, scheme.onSurfaceVariant),
      _ when app.isLiveConnected && app.ble.isDataStale =>
        ('資料逾時', Icons.sync_problem_rounded, colors.warning),
      (null, _, _) => ('等待資料', Icons.shield_outlined, scheme.onSurfaceVariant),
      (final tele?, false, false) when !tele.detectEnabled => (
        '偵測已暫停',
        Icons.shield_outlined,
        colors.warning,
      ),
      (final tele?, false, false)
          when tele.alarmState == HelmetAlarmState.waitRecovery =>
        ('等待扶正', Icons.shield_outlined, colors.warning),
      _ => ('待命監控', Icons.verified_user_outlined, colors.success),
    };

    final gpsColor = switch (gps.quality.score) {
      >= 3 => colors.success,
      >= 1 => colors.warning,
      _ => scheme.onSurfaceVariant,
    };
    final ride = app.activeRide;
    final updateState = ref.watch(remoteUpdateProvider);
    final syncState = ref.watch(
      crossDeviceSyncProvider.select(
        (state) => (
          statusLabelZh: state.statusLabelZh,
          count: state.peerCount,
          urgent: state.urgentAlarmPeer != null,
        ),
      ),
    );
    final scanning =
        app.ble.state == BleLinkState.scanning ||
        app.ble.state == BleLinkState.connecting ||
        app.ble.state == BleLinkState.reconnecting;

    return Scaffold(
      appBar: AppBar(
        title: const Text('智慧安全帽 HUD'),
        actions: [
          IconButton(
            tooltip: '跨裝置連動（${syncState.statusLabelZh}）',
            onPressed: _openDeviceSync,
            icon: Badge(
              isLabelVisible:
                  syncState.count > 0 || syncState.urgent,
              backgroundColor: syncState.urgent
                  ? colors.danger
                  : colors.success,
              label: syncState.count > 0
                  ? Text('${syncState.count}')
                  : null,
              child: Icon(
                Icons.devices_rounded,
                color: syncState.urgent
                    ? colors.danger
                    : syncState.count > 0
                    ? colors.success
                    : colors.info,
              ),
            ),
          ),
          IconButton(
            tooltip: '全螢幕專注騎乘模式',
            icon: Icon(Icons.fullscreen_rounded, color: colors.info),
            onPressed: _openFocusMode,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: NotificationListener<ScrollNotification>(
        onNotification: (_) {
          _checkMirrorVisibility();
          return false;
        },
        child: DesktopPageContainer(
          maxWidth: 1120,
          child: ListView(
            key: _viewportKey,
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.pageHorizontal,
              6,
              AppSpacing.pageHorizontal,
              28,
            ),
            children: [
              // 1. 最高優先權：緊急警報卡片（寬窄螢幕皆全幅置頂，涵蓋主設備與所有副設備）
              if (isAlarmUrgent)
                _buildUrgentAlarmCard(
                  context,
                  t,
                  ctrl,
                  multiConnected: multiCount >= 2,
                ),
              if (secondaryAlarm != null)
                _buildSecondaryUrgentAlarmCard(context, secondaryAlarm, ctrl),
              if (syncState.count > 0)
                Consumer(
                  builder: (context, ref, _) {
                    final peers = ref.watch(
                      crossDeviceSyncProvider.select(
                        (state) => (
                          urgent: state.urgentAlarmPeer,
                          mirror: state.activeHelmetMirrorPeer ?? state.peers.firstOrNull,
                          count: state.peerCount,
                        ),
                      ),
                    );
                    final urgent = peers.urgent;
                    if (urgent != null) return _buildSyncUrgentAlarmCard(context, urgent);
                    final mirror = peers.mirror;
                    if (mirror == null) return const SizedBox.shrink();
                    return _buildSyncActiveBanner(context, mirror, peers.count);
                  },
                ),


              // 3b. 遠端熱更新提示卡（僅於有新更新或待重啟套用時顯示，平常不佔版面）
              if (!hasAnyUrgentAlarm &&
                  !app.navigation.isNavigating &&
                  ride == null &&
                  updateState.shouldShowDashboardBanner)
                _buildRemoteUpdateBanner(context, updateState),

              // 桌面寬螢幕改為左右雙欄座艙：左欄為時速與主操作、右欄為導航／提醒／停車記憶／安全帽明細
              DesktopTwoColumn(
                breakpoint: 840,
                leftFlex: 11,
                rightFlex: 10,
                gap: AppSpacing.cardGap,
                left: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 4. 主視覺儀表卡：連線＋安全狀態、速度圓環、主要操作
                    HudCard(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color.alphaBlend(
                            colors.info.withValues(alpha: 0.075),
                            scheme.surface,
                          ),
                          scheme.surface,
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              InkWell(
                                borderRadius: BorderRadius.circular(
                                  AppRadii.pill,
                                ),
                                onTap: !app.isDemoMode && multiCount >= 2
                                    ? () => _showConnectedDevicesSheet(context)
                                    : widget.onOpenSettings,
                                child: StatusPill(
                                  icon: linkIcon,
                                  label: linkLabel,
                                  color: linkColor,
                                ),
                              ),
                              if (!app.isLinkActive)
                                FilledButton.tonalIcon(
                                  onPressed: !app.initialized || scanning
                                      ? null
                                      : () => ctrl.startBleScan(
                                          autoConnect: true,
                                        ),
                                  style: FilledButton.styleFrom(
                                    minimumSize: const Size(0, 34),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    backgroundColor: scheme.primaryContainer,
                                    foregroundColor: scheme.onPrimaryContainer,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        AppRadii.pill,
                                      ),
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.bluetooth_searching,
                                    size: 15,
                                  ),
                                  label: Text(
                                    scanning ? '連線處理中…' : '搜尋安全帽',
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                )
                              else
                                InkWell(
                                  borderRadius: BorderRadius.circular(
                                    AppRadii.pill,
                                  ),
                                  onTap: widget.onOpenSafety,
                                  child: StatusPill(
                                    icon: safetyIcon,
                                    label: safetyLabel,
                                    color: safetyColor,
                                    filled: hasAnyUrgentAlarm,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          SpeedGaugeWidget(
                            speedKmh:
                                gps.speedKmh ??
                                (!phoneSpeed && t?.gpsSpeedValid == true
                                    ? t?.speedKmh
                                    : null),
                            gpsFix: gps.location != null,
                            isStale: speedStale,
                            subtitle: gps.rejectedJump ? '定位跳動，重新確認中' : gps.location == null
                                ? '等待 GPS 定位'
                                : '${gps.source.labelZh} · ${gps.quality.labelZh}',
                          ),
                          if (!app.isLinkActive && !app.isDemoMode) ...[
                            const SizedBox(height: 10),
                            Text(
                              '安全帽離線時仍可獨立監控。',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                          if (ride != null) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: colors.danger.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(
                                  AppRadii.inner,
                                ),
                                border: Border.all(
                                  color: colors.danger.withValues(alpha: 0.22),
                                ),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.fiber_manual_record,
                                    size: 11,
                                    color: colors.danger,
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      '${ride.isDemo ? "模擬錄製中" : "騎乘錄製中"} · ${GeoUtils.formatDistance(ride.distanceMeters)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: colors.danger,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          // 主要操作鈕：記錄騎乘 / 儲存騎乘
                          SizedBox(
                            height: 50,
                            child: FilledButton.icon(
                              onPressed: !app.initialized || app.savingRide
                                  ? null
                                  : ride == null
                                  ? ctrl.startRideRecording
                                  : ctrl.stopAndSaveRideRecording,
                              style: FilledButton.styleFrom(
                                backgroundColor: ride == null
                                    ? colors.info
                                    : colors.danger,
                                foregroundColor: ride == null
                                    ? colors.onInfo
                                    : colors.onDanger,
                              ),
                              icon: Icon(
                                ride == null
                                    ? Icons.fiber_manual_record
                                    : Icons.stop_rounded,
                                size: 20,
                              ),
                              label: Text(
                                app.savingRide
                                    ? '儲存中…'
                                    : ride == null
                                    ? '記錄騎乘'
                                    : '儲存騎乘',
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          // 次要快捷雙鈕：專注騎乘 + 出發前檢查（寬鬆好按）
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  onPressed: _openFocusMode,
                                  style: FilledButton.styleFrom(
                                    minimumSize: const Size(0, 44),
                                    backgroundColor:
                                        scheme.surfaceContainerHigh,
                                    foregroundColor: scheme.onSurface,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                  ),
                                  icon: Icon(
                                    Icons.fullscreen_rounded,
                                    size: 18,
                                    color: colors.info,
                                  ),
                                  label: const Text(
                                    '專注騎乘',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  onPressed: _openPreflight,
                                  style: FilledButton.styleFrom(
                                    minimumSize: const Size(0, 44),
                                    backgroundColor:
                                        scheme.surfaceContainerHigh,
                                    foregroundColor: scheme.onSurface,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                  ),
                                  icon: Icon(
                                    Icons.fact_check_outlined,
                                    size: 18,
                                    color: colors.info,
                                  ),
                                  label: const Text(
                                    '出發前檢查',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                right: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 2. 進行中導航快捷卡（點擊返回導航頁）
                    if (app.navigation.isNavigating)
                      _buildActiveNavCard(context, app.navigation),

                    // 3. 道路安全提醒（非緊急）
                    if (!hasAnyUrgentAlarm && app.safetyAdvisories.isNotEmpty)
                      _buildAdvisoryCard(context, app.safetyAdvisories.first),

                    if (desktopMonitor) ...[
                      const DesktopTelemetryPanel(),
                      const SizedBox(height: 12),
                      _mirror(),
                      const SizedBox(height: AppSpacing.cardGap),
                    ],
                    // 5. 停車位置記憶卡
                    _buildParkingMemoryCard(context, ref, app, ctrl),
                    const SizedBox(height: AppSpacing.cardGap),

                    // 6. 可展開技術明細（OLED 鏡像、姿態儀、硬體狀態）
                    HudDisclosure(
                      title: '安全帽詳細資訊',
                      summary: desktopMonitor ? '顯示模式、校正與硬體狀態' : 'OLED 鏡像、姿態與硬體狀態',
                      icon: Icons.tune_rounded,
                      initiallyExpanded: _detailsExpanded,
                      onExpansionChanged: (expanded) {
                        setState(() => _detailsExpanded = expanded);
                        _checkMirrorVisibility();
                      },
                      child: _detailsExpanded
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: _buildHelmetDetails(
                                context,
                                app,
                                ctrl,
                                gpsColor,
                                desktopMonitor,
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRemoteUpdateBanner(
    BuildContext context,
    RemoteUpdateState update,
  ) {
    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    final restartReady = update.phase == RemoteUpdatePhase.restartRequired;
    final accent = restartReady ? colors.success : colors.info;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.cardGap),
      child: HudCard(
        padding: const EdgeInsets.all(14),
        borderColor: accent.withValues(alpha: 0.45),
        backgroundColor: Color.alphaBlend(
          accent.withValues(alpha: 0.08),
          scheme.surface,
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                restartReady
                    ? Icons.restart_alt_rounded
                    : Icons.system_update_outlined,
                color: accent,
                size: 22,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    restartReady ? '遠端新版已就緒' : '發現新的遠端更新',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: accent,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    restartReady ? '關閉並重開 App 即可套用。' : '下載後於下次開啟套用。',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (!restartReady)
              FilledButton.tonal(
                onPressed: update.isBusy
                    ? null
                    : () => ref
                          .read(remoteUpdateProvider.notifier)
                          .downloadUpdate(),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 38),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  backgroundColor: scheme.primaryContainer,
                  foregroundColor: scheme.onPrimaryContainer,
                ),
                child: const Text('下載'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveNavCard(BuildContext context, NavigationSnapshot nav) {
    final colors = context.hudColors;
    final accent = nav.guidancePaused ? colors.warning : colors.info;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.cardGap),
      child: HudCard(
        padding: const EdgeInsets.all(14),
        borderColor: accent.withValues(alpha: 0.55),
        backgroundColor: Color.alphaBlend(
          accent.withValues(alpha: 0.08),
          Theme.of(context).colorScheme.surface,
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(
                nav.guidancePaused ? Icons.pause_rounded : Icons.navigation,
                color: colors.onInfo,
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    nav.guidancePaused
                        ? '導航暫停'
                        : '${nav.nextManeuver.labelZh} · ${GeoUtils.formatDistance(nav.distanceToNextTurnMeters)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '點擊返回即時導航畫面',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              onPressed: widget.onOpenNavigation,
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 38),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                backgroundColor: accent.withValues(alpha: 0.14),
                foregroundColor: accent,
              ),
              child: const Text('返回導航'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mirror() => RepaintBoundary(
    key: _mirrorKey,
    child: Consumer(
      builder: (context, ref, child) {
        final (frame, connected, stale, demo) = ref.watch(
          helmetAppProvider.select(
            (s) => (
              s.oledFrame,
              s.ble.isConnected,
              s.ble.isDataStale,
              s.isDemoMode,
            ),
          ),
        );
        return OledMirrorWidget(
          frame: frame,
          isConnected: connected,
          isDataStale: stale,
          isDemo: demo,
        );
      },
    ),
  );

  List<Widget> _buildHelmetDetails(
    BuildContext context,
    HelmetAppState app,
    HelmetAppController ctrl,
    Color gpsColor,
    bool desktopMonitor,
  ) {
    final t = app.telemetry;
    final hint = Theme.of(context).hintColor;
    final scheme = Theme.of(context).colorScheme;
    return [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppRadii.inner),
        ),
        child: Text(
          [
            '${app.measuredHz.toStringAsFixed(1)} Hz',
            if (t != null) '更新 ${DateFormat('HH:mm:ss').format(t.receivedAt)}',
            if (app.isLiveConnected)
              'BLE v${app.ble.protocolVersion} · ${app.ble.rssi ?? "–"} dBm',
            if (app.isLiveConnected && app.ble.protocolVersion >= 4)
              app.ble.authAuthorized ? '已授權' : '待授權',
          ].join('  ·  '),
          style: TextStyle(
            fontSize: 12,
            color: hint,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: PopupMenuButton<GpsSourcePreference>(
          initialValue: app.settings.gpsSourcePreference,
          onSelected: ctrl.setGpsSourcePreference,
          tooltip: '選擇定位來源',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(AppRadii.inner),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.my_location, size: 15, color: context.hudColors.info),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '定位偏好 · ${app.settings.gpsSourcePreference.labelZh}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(Icons.expand_more, size: 17, color: hint),
              ],
            ),
          ),
          itemBuilder: (_) => [
            for (final preference in GpsSourcePreference.values)
              PopupMenuItem(value: preference, child: Text(preference.labelZh)),
          ],
        ),
      ),
      const SizedBox(height: 12),
      // OLED 128x64 即時鏡像卡片（單一資料來源）
      if (!desktopMonitor) _mirror(),
      const SizedBox(height: 10),
      _buildOledQuickModeBar(context, t, ctrl, app),
      const SizedBox(height: 14),

      // MPU6050 傾斜角度水平儀
      HudCard(
        title: '安全帽姿態與傾斜角度',
        icon: Icons.explore_outlined,
        trailing: TextButton(
          onPressed: widget.onOpenSafety,
          child: const Text('安全中心'),
        ),
        child: AttitudeHorizonWidget(
          rollDeg: t?.rollDeg,
          pitchDeg: t?.pitchDeg,
          thresholdDeg: t?.tiltThresholdDeg ?? 60,
          imuValid: t?.imuValid ?? false,
        ),
      ),
      const SizedBox(height: 14),

      // 硬體感測器與 I/O 即時狀態
      HudCard(
        title: '硬體感測器與輸出狀態',
        icon: Icons.memory_rounded,
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _hwStatusChip(
              '電量',
              t?.batterySensorPresent == true && t?.batteryPercent != null
                  ? '${t!.batteryPercent}%'
                  : t == null
                  ? '待連線'
                  : '無電量讀值',
              hint,
            ),
            _hwStatusChip(
              'OLED 0x3C',
              t == null ? '未連線' : (t.oledOk ? '正常' : '未偵測'),
              t?.oledOk == true ? context.hudColors.success : hint,
            ),
            _hwStatusChip(
              'MPU6050',
              t == null
                  ? '未連線'
                  : (t.imuValid ? (t.imuCalibrated ? '已校準' : '正常') : '中斷'),
              t?.imuValid == true
                  ? context.hudColors.success
                  : context.hudColors.danger,
            ),
            _hwStatusChip(
              'NEO-6M GPS',
              t == null
                  ? '未連線'
                  : (t.gpsFix ? '已鎖定' : (t.gpsReceiving ? '收訊中' : '無資料')),
              gpsColor,
            ),
            _hwStatusChip(
              'LED (G21)',
              t == null ? '--' : (t.ledOn ? '亮起' : '熄滅'),
              t?.ledOn == true ? context.hudColors.warning : hint,
            ),
            _hwStatusChip(
              '蜂鳴器 (G47)',
              t == null
                  ? '--'
                  : (t.buzzerMuted ? '已靜音' : (t.buzzerOn ? '鳴響中' : '靜音')),
              t?.buzzerOn == true ? context.hudColors.danger : hint,
            ),
            _hwStatusChip(
              '按鈕 (G41)',
              t == null ? '--' : (t.buttonPressed ? '按下' : '未按'),
              t?.buttonPressed == true ? context.hudColors.info : hint,
            ),
            _hwStatusChip(
              '事件緩衝',
              '${app.ringBufferSampleCount}/150${app.ringBufferFrozen ? " (已凍結)" : ""}',
              app.ringBufferFrozen
                  ? context.hudColors.warning
                  : context.hudColors.info,
            ),
          ],
        ),
      ),
    ];
  }

  Widget _buildAdvisoryCard(BuildContext context, RoadSafetyAdvisory adv) {
    final color = adv.severity == RoadSafetySeverity.warning
        ? context.hudColors.danger
        : (adv.severity == RoadSafetySeverity.caution
              ? context.hudColors.warning
              : context.hudColors.info);
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.cardGap),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.36)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(Icons.shield_outlined, color: color, size: 17),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  adv.title,
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  adv.detail,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildParkingMemoryCard(
    BuildContext context,
    WidgetRef ref,
    HelmetAppState app,
    HelmetAppController ctrl,
  ) {
    final latest = app.latestParkingSpot;
    final fmt = DateFormat('MM/dd HH:mm');
    final scheme = Theme.of(context).colorScheme;
    return HudCard(
      title: '停車位置記憶',
      icon: Icons.local_parking_rounded,
      trailing: TextButton.icon(
        onPressed: () =>
            ctrl.saveParkingSpot(note: '手動記錄停車位置', isAutoSaved: false),
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: const Icon(Icons.add_location_alt_outlined, size: 16),
        label: const Text('標記'),
      ),
      child: latest == null
          ? Text(
              '尚未儲存停車位置，點右上角「標記」記錄目前位置。',
              style: Theme.of(context).textTheme.bodySmall,
            )
          : Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${fmt.format(latest.savedAt)} · ${latest.isAutoSaved ? "自動記錄" : "手動標記"}',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      latest.sourceLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
                FilledButton.tonalIcon(
                  onPressed: () async {
                    final place = PlaceSearchResult(
                      placeId: 'parking_${latest.id ?? 0}',
                      name: '上次停車位置',
                      address: latest.note ?? '本機記憶停車點',
                      location: latest.location,
                      isDemo: latest.isDemo,
                      sourceLabel: '停車記憶',
                    );
                    await ref
                        .read(routingProvider.notifier)
                        .startInAppNavigation(place);
                    widget.onOpenNavigation();
                  },
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    backgroundColor: scheme.primaryContainer,
                    foregroundColor: scheme.onPrimaryContainer,
                  ),
                  icon: const Icon(Icons.directions_walk, size: 17),
                  label: const Text('尋車導航'),
                ),
              ],
            ),
    );
  }

  Widget _buildUrgentAlarmCard(
    BuildContext context,
    HelmetTelemetry t,
    HelmetAppController ctrl, {
    bool multiConnected = false,
  }) {
    final isAlarm = t.alarmState == HelmetAlarmState.alarm;
    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.cardGap),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [colors.dangerStart, colors.dangerEnd],
        ),
        borderRadius: BorderRadius.circular(AppRadii.card),
        boxShadow: [
          BoxShadow(
            color: colors.danger.withValues(alpha: 0.30),
            blurRadius: 20,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.warning_amber_rounded,
                  color: colors.onDanger,
                  size: 26,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isAlarm ? '安全帽警報鳴響中' : '傾倒警報 · 剩餘 ${t.secondsLeft} 秒',
                      style: TextStyle(
                        color: colors.onDanger,
                        fontWeight: FontWeight.w900,
                        fontSize: 17,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '請確認騎士狀況，或按下方立即解除。',
                      style: TextStyle(
                        color: colors.onDanger.withValues(alpha: 0.9),
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () =>
                      ctrl.sendHelmetCommand(BleConstants.cmdDismiss, 0),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    backgroundColor: scheme.surface,
                    foregroundColor: colors.danger,
                  ),
                  icon: const Icon(Icons.notifications_off_rounded, size: 20),
                  label: Text(
                    multiConnected ? '解除全部警報 / 靜音' : '立即解除 / 靜音',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: widget.onOpenSafety,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  foregroundColor: colors.onDanger,
                  side: BorderSide(
                    color: colors.onDanger.withValues(alpha: 0.65),
                  ),
                ),
                child: const Text('安全頁'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSecondaryUrgentAlarmCard(
    BuildContext context,
    SecondaryHelmetAlarm sec,
    HelmetAppController ctrl,
  ) {
    final isAlarm = sec.state == HelmetAlarmState.alarm;
    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.cardGap),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [colors.dangerStart, colors.dangerEnd],
        ),
        borderRadius: BorderRadius.circular(AppRadii.card),
        boxShadow: [
          BoxShadow(
            color: colors.danger.withValues(alpha: 0.30),
            blurRadius: 20,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.warning_amber_rounded,
                  color: colors.onDanger,
                  size: 26,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isAlarm
                          ? '${sec.deviceName} 安全帽警報鳴響中'
                          : '${sec.deviceName} 傾倒倒數 · ${sec.secondsLeft} 秒',
                      style: TextStyle(
                        color: colors.onDanger,
                        fontWeight: FontWeight.w900,
                        fontSize: 16.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '副設備觸發緊急警報，請立即確認或一鍵解除全部警報。',
                      style: TextStyle(
                        color: colors.onDanger.withValues(alpha: 0.9),
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () =>
                    ctrl.sendHelmetCommand(BleConstants.cmdDismiss, 0),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 46),
                  backgroundColor: scheme.surface,
                  foregroundColor: colors.danger,
                ),
                icon: const Icon(Icons.notifications_off_rounded, size: 19),
                label: const Text(
                  '解除全部警報',
                  style: TextStyle(fontWeight: FontWeight.w900),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () => ctrl.setPrimaryHelmet(sec.deviceId),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 46),
                  foregroundColor: colors.onDanger,
                  side: BorderSide(
                    color: colors.onDanger.withValues(alpha: 0.65),
                  ),
                ),
                icon: const Icon(Icons.visibility_outlined, size: 18),
                label: const Text('切換檢視'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _showConnectedDevicesSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetCtx) => Consumer(
        builder: (ctx, ref, _) {
          final (devices, count) = ref.watch(
            helmetAppProvider.select(
              (s) => (s.connectedHelmets, s.connectedHelmetCount),
            ),
          );
          final ctrl = ref.read(helmetAppProvider.notifier);
          final colors = ctx.hudColors;
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '已連線安全帽（$count/${BleConstants.maxConcurrentConnections}）',
                          style: Theme.of(ctx).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          widget.onOpenSettings();
                        },
                        child: const Text('管理連線'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '點選任意設備可切換為主儀表焦點；導航轉向與解除警報會同步廣播全部設備。',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  for (final dev in devices)
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                      leading: Icon(
                        dev.isPrimary
                            ? Icons.verified_user_outlined
                            : Icons.bluetooth_connected,
                        color: dev.isPrimary ? colors.info : colors.success,
                      ),
                      title: Text(
                        dev.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [
                          dev.isPrimary ? '主設備' : '副設備',
                          if (dev.isConnected) 'v${dev.protocolVersion}',
                          if (dev.rssi != null) '${dev.rssi} dBm',
                          if (!dev.isConnected) dev.state.labelZh,
                        ].join(' · '),
                      ),
                      trailing: dev.isConnected && !dev.isPrimary
                          ? FilledButton.tonal(
                              onPressed: () {
                                ctrl.setPrimaryHelmet(dev.id);
                                Navigator.of(ctx).pop();
                              },
                              child: const Text('設為主'),
                            )
                          : StatusPill(
                              icon: Icons.check_circle_outline,
                              label: dev.isPrimary
                                  ? '目前主設備'
                                  : dev.state.labelZh,
                              color: dev.isPrimary
                                  ? colors.info
                                  : colors.warning,
                            ),
                      onTap: dev.isConnected && !dev.isPrimary
                          ? () {
                              ctrl.setPrimaryHelmet(dev.id);
                              Navigator.of(ctx).pop();
                            }
                          : null,
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildOledQuickModeBar(
    BuildContext context,
    HelmetTelemetry? t,
    HelmetAppController ctrl,
    HelmetAppState app,
  ) {
    final current = t?.oledMode;
    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: HelmetOledMode.available(
        extended: app.isDemoMode || t?.supportsExtendedOledModes == true,
      ).map((m) {
        final selected = current == m;
        return ChoiceChip(
          label: Text(m.labelZh),
          selected: selected,
          showCheckmark: false,
          selectedColor: scheme.primaryContainer,
          labelStyle: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
            color: selected ? colors.info : scheme.onSurfaceVariant,
          ),
          onSelected: app.isLinkActive
              ? (_) =>
                    ctrl.sendHelmetCommand(BleConstants.cmdSetOledMode, m.code)
              : null,
        );
      }).toList(),
    );
  }

  Widget _buildSyncUrgentAlarmCard(
    BuildContext context,
    SyncPeerSnapshot peer,
  ) {
    final colors = context.hudColors;
    final syncCtrl = ref.read(crossDeviceSyncProvider.notifier);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.cardGap),
      child: HudCard(
        borderColor: colors.danger,
        backgroundColor: colors.danger.withValues(alpha: 0.10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: colors.danger),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '連動裝置「${peer.deviceName}」緊急警報',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: colors.danger,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                StatusPill(
                  icon: Icons.devices_rounded,
                  label: peer.platformLabel,
                  color: colors.danger,
                  filled: true,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              peer.alarmState == HelmetAlarmState.countdown
                  ? '安全帽傾倒倒數剩餘 ${peer.alarmSecondsLeft} 秒，可由本機遠端協助解除。'
                  : '安全帽警報鳴響中，請確認騎士狀況或遠端解除警報。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => syncCtrl.sendRemoteDismissAlarm(
                    targetDeviceId: peer.deviceId,
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.danger,
                    foregroundColor: colors.onDanger,
                  ),
                  icon: const Icon(Icons.notifications_off_rounded, size: 18),
                  label: const Text('遠端解除警報'),
                ),
                OutlinedButton.icon(
                  onPressed: _openDeviceSync,
                  icon: const Icon(Icons.devices_rounded, size: 17),
                  label: const Text('檢視連動詳情'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSyncActiveBanner(
    BuildContext context,
    SyncPeerSnapshot mirror,
    int peerCount,
  ) {
    final colors = context.hudColors;
    final summaryParts = <String>[
      '${mirror.deviceName} (${mirror.platformLabel})',
      if (mirror.bleConnected && !mirror.isDemoMode)
        '已連安全帽${mirror.speedKmh != null ? " · ${mirror.speedKmh!.toStringAsFixed(0)} km/h" : ""}',
      if (mirror.isNavigating && mirror.navDestinationName != null)
        '導航至 ${mirror.navDestinationName}',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.cardGap),
      child: HudCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        borderColor: colors.success.withValues(alpha: 0.4),
        child: Row(
          children: [
            Icon(Icons.hub_rounded, size: 19, color: colors.success),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '跨裝置即時連動中（$peerCount 台在線）',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: colors.success,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    summaryParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: _openDeviceSync,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('管理'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _hwStatusChip(String name, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            '$name: ',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// 桌面常用數據以顯示精度訂閱，避免姿態更新重建整個首頁。
class DesktopTelemetryPanel extends ConsumerWidget {
  const DesktopTelemetryPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(
      helmetAppProvider.select((s) {
        final fresh = s.isDemoMode || (s.isLiveConnected && !s.ble.isDataStale);
        final t = fresh ? s.telemetry : null;
        final gps = s.gpsState;
        String angle(double? n) =>
            t?.imuValid == true && n != null && n.isFinite
            ? '${n.toStringAsFixed(1)}°'
            : '—';
        return (
          roll: angle(t?.rollDeg),
          pitch: angle(t?.pitchDeg),
          hz: t != null && s.measuredHz > 0
              ? '${s.measuredHz.toStringAsFixed(1)} Hz'
              : '—',
          gps: gps.rejectedJump
              ? '定位確認中'
              : gps.isStale || gps.location == null
              ? '等待定位'
              : '${gps.source.labelZh} · ${gps.quality.labelZh}',
          demo: s.isDemoMode,
        );
      }),
    );
    final theme = Theme.of(context);
    return HudCard(
      title: '即時監控',
      icon: Icons.monitor_heart_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            data.demo ? 'Demo · 模擬資料' : data.gps,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              for (final item in [
                ('左右傾角', data.roll),
                ('俯仰角', data.pitch),
                ('更新頻率', data.hz),
              ])
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.$1,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          item.$2,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
