import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import '../../models/ride_models.dart';
import '../../providers/helmet_app_provider.dart';
import '../../providers/routing_provider.dart';
import '../../widgets/desktop_layout.dart';
import '../../widgets/status_badges.dart';

import 'ride_export.dart';
import 'track_replay.dart';
import 'ride_statistics_page.dart';

/// 4. 騎乘紀錄、騎乘分析、停車位置記憶與事件緩衝頁 (V4.1)
class RidesPage extends ConsumerStatefulWidget {
  final VoidCallback? onOpenNavigation;
  final bool active;
  const RidesPage({super.key, this.onOpenNavigation, this.active = true});

  @override
  ConsumerState<RidesPage> createState() => _RidesPageState();
}

enum _RideFilter { all, live, demo }

enum _RideAction { summary, gpx, delete }

class _RidesPageState extends ConsumerState<RidesPage> {
  _RideFilter _rideFilter = _RideFilter.all;
  int _tabIndex = 0; // 0=歷史騎乘與分析, 1=警報與環形緩衝, 2=停車位置記憶
  Timer? _clockTimer;

  void _syncClockTimer(bool running) {
    if (running) {
      _clockTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _clockTimer?.cancel();
      _clockTimer = null;
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) {
      _syncClockTimer(false);
      return const SizedBox.shrink();
    }
    final app = ref.watch(
      helmetAppProvider.select(
        (s) => (
          activeRide: s.activeRide,
          initialized: s.initialized,
          savingRide: s.savingRide,
          demo: s.isDemoMode,
          rideHistory: s.rideHistory,
          alertHistory: s.alertHistory,
          parkingSpots: s.parkingSpots,
        ),
      ),
    );
    _syncClockTimer(app.activeRide != null);
    final ctrl = ref.read(helmetAppProvider.notifier);
    final active = app.activeRide;
    final sourceMismatch = active != null && active.isDemo != app.demo;
    final visibleRides = switch (_rideFilter) {
      _RideFilter.all => app.rideHistory,
      _RideFilter.live =>
        app.rideHistory.where((ride) => !ride.isDemo).toList(),
      _RideFilter.demo => app.rideHistory.where((ride) => ride.isDemo).toList(),
    };

    return Scaffold(
      appBar: AppBar(
        title: const Text('騎乘紀錄'),
        actions: [
          if (app.demo)
            IconButton(tooltip:'示範軌跡回放',icon:const Icon(Icons.play_circle_outline_rounded),
              onPressed:()=>Navigator.of(context).push(MaterialPageRoute<void>(
                builder:(_)=>const TrackReplayPage.example()))),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => RideStatisticsPage(initialDemo: app.demo),
                ),
              ),
              style: TextButton.styleFrom(
                backgroundColor: Theme.of(
                  context,
                ).colorScheme.primaryContainer.withValues(alpha: 0.65),
                foregroundColor: Theme.of(
                  context,
                ).colorScheme.onPrimaryContainer,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
              ),
              icon: const Icon(Icons.bar_chart_rounded, size: 18),
              label: const Text('騎乘統計'),
            ),
          ),
        ],
      ),
      body: DesktopPageContainer(
        maxWidth: 960,
        child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.pageHorizontal,
              8,
              AppSpacing.pageHorizontal,
              28,
            ),
            sliver: SliverMainAxisGroup(
              slivers: [
                SliverList.list(
                  children: [
                    if (app.demo)
                      DemoModeBanner(
                        onSwitchToLive: () => ctrl.setDemoMode(false),
                      ),

                    // 即時騎乘錄製面板（含 V4 中斷自動恢復提示與即時騎乘分析）
                    HudCard(
                      title: active != null
                          ? (app.savingRide
                                ? '儲存中'
                                : sourceMismatch
                                ? '騎乘已暫停'
                                : active.recoveredFromCrash
                                ? '已恢復錄製'
                                : '錄製中')
                          : '記錄騎乘',
                      subtitle: active == null
                          ? '記錄里程、速度與傾角，隨時標記停車。'
                          : sourceMismatch
                          ? '目前模式與錄製來源不同，已暫停寫入。'
                          : null,
                      icon: active != null
                          ? Icons.fiber_manual_record
                          : Icons.route_rounded,
                      iconColor: active != null
                          ? context.hudColors.danger
                          : context.hudColors.info,
                      borderColor: active != null
                          ? context.hudColors.info
                          : null,
                      trailing: active != null
                          ? StatusPill(
                              icon: active.isDemo
                                  ? Icons.science_outlined
                                  : Icons.sensors,
                              label: active.isDemo ? '模擬' : '實體',
                              color: active.isDemo
                                  ? context.hudColors.warning
                                  : context.hudColors.info,
                            )
                          : null,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (active != null) ...[
                            Row(
                              children: [
                                Expanded(
                                  child: HudMetricTile(
                                    label: '騎乘時間',
                                    value: GeoUtils.formatDurationShort(
                                      DateTime.now().difference(
                                        active.startedAt,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: HudMetricTile(
                                    label: '行駛距離',
                                    value: GeoUtils.formatDistance(
                                      active.distanceMeters,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            HudDisclosure(
                              title: '即時數據',
                              summary:
                                  '均速 ${active.avgSpeedKmh.toStringAsFixed(1)} · 最高 ${active.maxSpeedKmh.toStringAsFixed(1)} km/h',
                              icon: Icons.insights_outlined,
                              child: Column(
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: HudMetricTile(
                                          label: '平均速度',
                                          value:
                                              '${active.avgSpeedKmh.toStringAsFixed(1)} km/h',
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: HudMetricTile(
                                          label: '最高速度',
                                          value:
                                              '${active.maxSpeedKmh.toStringAsFixed(1)} km/h',
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: HudMetricTile(
                                          label: '急加 / 急煞',
                                          value:
                                              '${active.harshAccelCount} / ${active.harshBrakeCount}',
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: HudMetricTile(
                                          label: '最大左 / 右傾角',
                                          value:
                                              '${active.maxLeftLeanDeg.toStringAsFixed(0)}° / ${active.maxRightLeanDeg.toStringAsFixed(0)}°',
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 10),
                            if (sourceMismatch)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: OutlinedButton(
                                  onPressed: app.savingRide
                                      ? null
                                      : () => ctrl.setDemoMode(active.isDemo),
                                  child: Text(
                                    active.isDemo ? '切回 Demo' : '切回實體',
                                  ),
                                ),
                              ),
                            FilledButton.icon(
                              onPressed: app.savingRide
                                  ? null
                                  : ctrl.stopAndSaveRideRecording,
                              style: FilledButton.styleFrom(
                                backgroundColor: context.hudColors.danger,
                                foregroundColor: context.hudColors.onDanger,
                                minimumSize: const Size.fromHeight(
                                  AppSpacing.controlHeight,
                                ),
                              ),
                              icon: const Icon(Icons.save_rounded),
                              label: Text(app.savingRide ? '儲存中…' : '儲存騎乘'),
                            ),
                          ] else ...[
                            LayoutBuilder(
                              builder: (context, constraints) {
                                final textScale = MediaQuery.textScalerOf(
                                  context,
                                ).scale(1.0);
                                final stackActions =
                                    constraints.maxWidth < 310 ||
                                    textScale > 1.3;
                                final startBtn = FilledButton.icon(
                                  onPressed: app.initialized
                                      ? ctrl.startRideRecording
                                      : null,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: context.hudColors.info,
                                    foregroundColor: context.hudColors.onInfo,
                                    minimumSize: const Size.fromHeight(
                                      AppSpacing.controlHeight,
                                    ),
                                  ),
                                  icon: const Icon(Icons.play_arrow_rounded),
                                  label: const Text('開始記錄'),
                                );
                                final parkBtn = OutlinedButton.icon(
                                  onPressed: () => ctrl.saveParkingSpot(
                                    note: '紀錄頁手動標記停車',
                                    isAutoSaved: false,
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(
                                      0,
                                      AppSpacing.controlHeight,
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.local_parking_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('記停車'),
                                );
                                if (stackActions) {
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      startBtn,
                                      const SizedBox(height: 8),
                                      parkBtn,
                                    ],
                                  );
                                }
                                return Row(
                                  children: [
                                    Expanded(flex: 3, child: startBtn),
                                    const SizedBox(width: 8),
                                    Expanded(flex: 2, child: parkBtn),
                                  ],
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.cardGap),

                    // 分頁切換：歷史騎乘 / 警報與緩衝 / 停車位置
                    SegmentedButton<int>(
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(
                          value: 0,
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text('騎乘 (${app.rideHistory.length})'),
                          ),
                        ),
                        ButtonSegment(
                          value: 1,
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text('警報 (${app.alertHistory.length})'),
                          ),
                        ),
                        ButtonSegment(
                          value: 2,
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text('停車 (${app.parkingSpots.length})'),
                          ),
                        ),
                      ],
                      selected: {_tabIndex},
                      onSelectionChanged: (s) =>
                          setState(() => _tabIndex = s.first),
                    ),
                    const SizedBox(height: AppSpacing.cardGap),

                    if (_tabIndex == 0) ...[
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final option in const [
                            (_RideFilter.all, '全部騎乘'),
                            (_RideFilter.live, '實體騎乘'),
                            (_RideFilter.demo, '模擬騎乘'),
                          ])
                            ChoiceChip(
                              label: Text(option.$2),
                              selected: _rideFilter == option.$1,
                              showCheckmark: false,
                              onSelected: (_) =>
                                  setState(() => _rideFilter = option.$1),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                    ],
                  ],
                ),
                switch (_tabIndex) {
                  0 when visibleRides.isEmpty => SliverToBoxAdapter(
                    child: _buildEmptyRideList(context),
                  ),
                  0 => SliverList.builder(
                    itemCount: visibleRides.length,
                    itemBuilder: (context, index) =>
                        _buildRideCard(context, visibleRides[index], ctrl),
                  ),
                  1 => SliverList.list(
                    children: _buildAlertList(context, app.alertHistory),
                  ),
                  _ => SliverList.list(
                    children: _buildParkingList(
                      context,
                      app.parkingSpots,
                      ctrl,
                    ),
                  ),
                },
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildEmptyRideList(BuildContext context) {
    final isAll = _rideFilter == _RideFilter.all;
    return HudEmptyState(
      icon: Icons.route_outlined,
      title: isAll ? '尚無騎乘紀錄' : '沒有符合篩選的騎乘紀錄',
      detail: isAll ? '開始錄製後，系統會保存軌跡、速度與傾角統計。' : '切換為「全部騎乘」可查看其他來源的紀錄。',
      action: isAll
          ? null
          : OutlinedButton(
              onPressed: () => setState(() => _rideFilter = _RideFilter.all),
              child: const Text('顯示全部騎乘'),
            ),
    );
  }

  Widget _buildRideCard(
    BuildContext context,
    RideRecord r,
    HelmetAppController ctrl,
  ) {
    final date = DateFormat('M/d HH:mm').format(r.startedAt);
    final accent = r.isDemo
        ? context.hudColors.warning
        : context.hudColors.info;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: HudCard(
        padding: EdgeInsets.zero,
        child: InkWell(
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (context) => Scaffold(
                appBar: AppBar(title: const Text('騎乘詳情')),
                body: DesktopPageContainer(
                  maxWidth: 880,
                  child: ListView(
                    padding: const EdgeInsets.all(AppSpacing.pageHorizontal),
                    children: [_buildRideDetails(context, r, ctrl)],
                  ),
                ),
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    r.isDemo
                        ? Icons.science_outlined
                        : Icons.two_wheeler_rounded,
                    color: accent,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            date,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          if (r.isDemo)
                            StatusPill(
                              icon: Icons.science_outlined,
                              label: '模擬',
                              color: context.hudColors.warning,
                            ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${GeoUtils.formatDuration(Duration(seconds: r.durationSeconds))} · 均速 ${r.avgSpeedKmh.toStringAsFixed(1)} km/h',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  GeoUtils.formatDistance(r.distanceMeters),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: accent,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  color: Theme.of(context).hintColor,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRideDetails(
    BuildContext context,
    RideRecord r,
    HelmetAppController ctrl,
  ) {
    final fmt = DateFormat('yyyy/MM/dd HH:mm');
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: HudCard(
        title: fmt.format(r.startedAt),
        subtitle: r.isDemo ? '模擬騎乘紀錄' : '實體騎乘紀錄',
        icon: r.isDemo ? Icons.science_outlined : Icons.two_wheeler_rounded,
        iconColor: r.isDemo
            ? context.hudColors.warning
            : context.hudColors.info,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (r.isDemo)
              StatusPill(
                icon: Icons.science_outlined,
                label: '模擬',
                color: context.hudColors.warning,
              ),
            Builder(
              builder: (menuContext) => PopupMenuButton<_RideAction>(
                tooltip: '騎乘紀錄操作',
                onSelected: (action) =>
                    _handleRideAction(menuContext, r, action, ctrl),
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: _RideAction.summary,
                    child: Text('分享騎乘摘要'),
                  ),
                  PopupMenuItem(
                    value: _RideAction.gpx,
                    enabled: r.routePoints.isNotEmpty,
                    child: Text(
                      r.routePoints.isEmpty ? 'GPX（無定位軌跡）' : '匯出 GPX 軌跡',
                    ),
                  ),
                  if (r.id != null)
                    const PopupMenuItem(
                      value: _RideAction.delete,
                      child: Text('刪除騎乘紀錄'),
                    ),
                ],
              ),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: HudMetricTile(
                    label: '騎乘時間',
                    value: GeoUtils.formatDuration(
                      Duration(seconds: r.durationSeconds),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: HudMetricTile(
                    label: '行駛距離',
                    value: GeoUtils.formatDistance(r.distanceMeters),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: HudMetricTile(
                    label: '平均速度',
                    value: '${r.avgSpeedKmh.toStringAsFixed(1)} km/h',
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: HudMetricTile(
                    label: '最高速度',
                    value: '${r.maxSpeedKmh.toStringAsFixed(1)} km/h',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: HudMetricTile(
                    label: '急加 / 急煞',
                    value: '${r.harshAccelCount} / ${r.harshBrakeCount} 次',
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: HudMetricTile(
                    label: '警報次數',
                    value: '${r.alertCount} 次',
                    accent: r.alertCount > 0
                        ? context.hudColors.danger
                        : context.hudColors.success,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            HudMetricTile(
              label: '最大左 / 右傾角',
              value:
                  '${r.maxLeftLeanDeg.toStringAsFixed(0)}° / ${r.maxRightLeanDeg.toStringAsFixed(0)}°',
            ),
            if (r.routePoints.length >= 2) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(child:Align(alignment:Alignment.centerLeft,child:TextButton.icon(
                    onPressed:()=>Navigator.of(context).push(MaterialPageRoute<void>(
                      builder:(_)=>TrackReplayPage(points:r.routePoints,breaks:r.routeSegmentStarts,demo:r.isDemo))),
                    icon:const Icon(Icons.play_circle_outline_rounded),
                    label:const Text('回放'),
                  ))),
                  _legendDot(context.hudColors.success, '起點'),
                  const SizedBox(width: 10),
                  _legendDot(context.hudColors.danger, '終點'),
                ],
              ),
              const SizedBox(height: 6),
              Container(
                height: 124,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(AppRadii.inner),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                child: CustomPaint(
                  painter: _RideTrackPreviewPainter(
                    points: r.routePoints,
                    segmentStarts: r.routeSegmentStarts,
                    colors: context.hudColors,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _legendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 11)),
      ],
    );
  }

  Future<void> _handleRideAction(
    BuildContext context,
    RideRecord ride,
    _RideAction action,
    HelmetAppController ctrl,
  ) async {
    final box = context.findRenderObject();
    final origin = box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    if (action == _RideAction.delete) {
      final confirmed = await _confirmRideAction(
        context,
        title: '刪除這筆騎乘？',
        message: '這筆紀錄將從手機移除。',
        confirm: '刪除',
      );
      if (context.mounted && confirmed && ride.id != null) {
        final deleted = await ctrl.deleteRideRecord(ride.id!);
        if (deleted && context.mounted) Navigator.of(context).pop();
      }
      return;
    }
    if (action == _RideAction.gpx) {
      final useNativeSavePanel =
          !kIsWeb &&
          Platform.isMacOS &&
          !Platform.environment.containsKey('FLUTTER_TEST');
      final confirmed = await _confirmRideAction(
        context,
        title: '匯出 GPX 軌跡',
        message: ride.isDemo
            ? 'GPX 含模擬路線座標。'
            : useNativeSavePanel
            ? '將以標準 GPX 1.1 格式另存至本機資料夾。'
            : 'GPX 含騎乘座標，請確認分享對象。',
        confirm: useNativeSavePanel ? '另存 GPX 檔案…' : '開啟分享選單',
      );
      if (!confirmed || !context.mounted) return;
      if (useNativeSavePanel) {
        final savedPath = await ref
            .read(nativeSessionBridgeProvider)
            .saveTextFileOnMac(
              suggestedName: rideGpxFileName(ride),
              content: encodeRideGpx(ride),
              allowedExtension: 'gpx',
            );
        if (savedPath != null && savedPath.isNotEmpty && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已儲存 GPX 軌跡並在 Finder 顯示')),
          );
        }
        return;
      }
    }
    try {
      await SharePlus.instance.share(
        action == _RideAction.summary
            ? ShareParams(
                text: formatRideSummary(ride),
                sharePositionOrigin: origin,
              )
            : ShareParams(
                files: [
                  XFile.fromData(
                    utf8.encode(encodeRideGpx(ride)),
                    mimeType: 'application/gpx+xml',
                  ),
                ],
                fileNameOverrides: [rideGpxFileName(ride)],
                sharePositionOrigin: origin,
              ),
      );
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('無法開啟分享選單，請重試')));
      }
    }
  }

  Future<bool> _confirmRideAction(
    BuildContext context, {
    required String title,
    required String message,
    required String confirm,
  }) async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(confirm),
              ),
            ],
          ),
        ) ??
        false;
  }

  String _alertTypeLabel(String eventType) {
    return switch (eventType) {
      'ALARM_TRIGGERED' => '警報鳴響',
      'TILT_COUNTDOWN' => '傾倒倒數',
      'EVENT_BUFFER_FROZEN' => '事件快照',
      'CANCELLED' || 'ALARM_DISMISSED' => '已解除警報',
      'RECOVERED' || 'ALARM_RECOVERED' => '已復歸待命',
      'STATE_CHANGE' => '狀態變更',
      'LOCATION_SHARED' => '已分享位置',
      _ => eventType,
    };
  }

  List<Widget> _buildAlertList(
    BuildContext context,
    List<AlertEventRecord> events,
  ) {
    if (events.isEmpty) {
      return [
        HudEmptyState(
          icon: Icons.verified_user_outlined,
          iconColor: context.hudColors.success,
          title: '尚無警報',
          detail: '異常傾倒倒數、解除紀錄與事件快照會自動保存於此。',
        ),
      ];
    }

    final fmt = DateFormat('M/d HH:mm:ss');
    return events.map((e) {
      final isDanger =
          e.eventType == 'ALARM_TRIGGERED' || e.eventType == 'TILT_COUNTDOWN';
      final color = isDanger
          ? context.hudColors.danger
          : (e.eventType == 'EVENT_BUFFER_FROZEN'
                ? context.hudColors.warning
                : (e.eventType == 'LOCATION_SHARED'
                      ? context.hudColors.info
                      : context.hudColors.success));
      final snapCount = e.snapshotSampleCount;
      final labelBase = _alertTypeLabel(e.eventType);
      final pillLabel = e.eventId > 0 ? '$labelBase #${e.eventId}' : labelBase;

      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: HudCard(
          borderColor: color.withValues(alpha: 0.4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  StatusPill(
                    icon: isDanger
                        ? Icons.warning_amber_rounded
                        : Icons.info_outline,
                    label: pillLabel,
                    color: color,
                  ),
                  if (e.isDemo)
                    StatusPill(
                      icon: Icons.science_outlined,
                      label: '模擬',
                      color: context.hudColors.warning,
                    ),
                  Text(
                    fmt.format(e.timestamp),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('警報詳情'),
                    content: SelectableText(e.detail),
                    scrollable: true,
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('關閉'),
                      ),
                    ],
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          e.detail,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: Theme.of(context).hintColor,
                      ),
                    ],
                  ),
                ),
              ),
              if (snapCount > 0) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () => _showRingSnapshotDialog(context, e),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: context.hudColors.info,
                    side: BorderSide(
                      color: context.hudColors.info.withValues(alpha: 0.45),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.data_array_rounded, size: 16),
                  label: Text('感測快照 · $snapCount 筆'),
                ),
              ],
              if (e.latitude != null && e.longitude != null) ...[
                const SizedBox(height: 8),
                Text(
                  '${e.latitude!.toStringAsFixed(5)}, ${e.longitude!.toStringAsFixed(5)}'
                  '${e.rollDeg != null ? " · Roll ${e.rollDeg!.toStringAsFixed(0)}° / Pitch ${e.pitchDeg?.toStringAsFixed(0)}°" : ""}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }).toList();
  }

  List<Widget> _buildParkingList(
    BuildContext context,
    List<ParkingSpot> spots,
    HelmetAppController ctrl,
  ) {
    if (spots.isEmpty) {
      return [
        const HudEmptyState(
          icon: Icons.local_parking_rounded,
          title: '尚無停車位置',
          detail: '結束騎乘時會自動記憶，或點上方「記停車」手動標記。',
        ),
      ];
    }

    final fmt = DateFormat('M/d HH:mm');
    return spots.map((s) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: HudCard(
          title: fmt.format(s.savedAt),
          subtitle: s.note != null && s.note!.isNotEmpty
              ? s.note!
              : s.sourceLabel,
          icon: Icons.local_parking_rounded,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusPill(
                icon: s.isAutoSaved
                    ? Icons.auto_awesome_outlined
                    : Icons.push_pin_outlined,
                label: s.isAutoSaved ? '自動' : '手動',
                color: context.hudColors.info,
              ),
              if (s.id != null)
                IconButton(
                  tooltip: '刪除停車位置',
                  icon: const Icon(Icons.delete_outline_rounded, size: 20),
                  onPressed: () => ctrl.deleteParkingSpot(s.id!),
                ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${s.latitude.toStringAsFixed(6)}, ${s.longitude.toStringAsFixed(6)} · ${s.sourceLabel}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () async {
                  final started = await ref
                      .read(routingProvider.notifier)
                      .startInAppNavigation(
                        PlaceSearchResult(
                          placeId: 'parking_${s.id ?? 0}',
                          name: '停車位置 (${fmt.format(s.savedAt)})',
                          address: s.note ?? '本機記憶停車點',
                          location: s.location,
                          isDemo: s.isDemo,
                          sourceLabel: '停車記憶',
                        ),
                      );
                  if (started) {
                    widget.onOpenNavigation?.call();
                  }
                },
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(
                    context,
                  ).colorScheme.primaryContainer,
                  foregroundColor: Theme.of(
                    context,
                  ).colorScheme.onPrimaryContainer,
                  minimumSize: const Size.fromHeight(46),
                ),
                icon: const Icon(Icons.navigation_rounded, size: 18),
                label: const Text('開始 App 內尋車導航'),
              ),
            ],
          ),
        ),
      );
    }).toList();
  }

  void _showRingSnapshotDialog(BuildContext context, AlertEventRecord event) {
    final raw = event.telemetrySnapshotJson;
    if (raw == null || raw.isEmpty) return;
    List<Map<String, dynamic>> samples = const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        samples = decoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {}

    double maxG = 0;
    double maxRoll = 0;
    double maxPitch = 0;
    double? maxSpd;
    int impactCount = 0;
    for (final m in samples) {
      final ax = ((m['ax'] as num?) ?? 0).toDouble();
      final ay = ((m['ay'] as num?) ?? 0).toDouble();
      final az = ((m['az'] as num?) ?? 0).toDouble();
      final g = math.sqrt(ax * ax + ay * ay + az * az);
      if (g > maxG) maxG = g;
      final r = (((m['r'] as num?) ?? 0).toDouble()).abs();
      final p = (((m['p'] as num?) ?? 0).toDouble()).abs();
      if (r > maxRoll) maxRoll = r;
      if (p > maxPitch) maxPitch = p;
      final spd = (m['spd'] as num?)?.toDouble();
      if (spd != null && (maxSpd == null || spd > maxSpd)) maxSpd = spd;
      if (((m['imp'] as num?) ?? 0) != 0) impactCount++;
    }

    final timeFmt = DateFormat('HH:mm:ss.S');
    showDialog<void>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Text(
            event.eventId > 0 ? '事件前後緩衝快照 #${event.eventId}' : '事件前後環形緩衝快照',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
          content: SizedBox(
            width: double.maxFinite,
            height: 360,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '共 ${samples.length} 筆感測樣本 · 峰值 ${maxG.toStringAsFixed(2)}g · '
                  '最大傾角 R ${maxRoll.toStringAsFixed(1)}° / P ${maxPitch.toStringAsFixed(1)}°'
                  '${maxSpd != null ? " · 最高車速 ${maxSpd.toStringAsFixed(1)} km/h" : ""}'
                  '${impactCount > 0 ? " · 衝擊標記 $impactCount 筆" : ""}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: Theme.of(ctx).hintColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: samples.isEmpty
                      ? const Center(child: Text('快照無可解析的感測樣本'))
                      : ListView.separated(
                          itemCount: samples.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, idx) {
                            final m = samples[idx];
                            final tsMs = ((m['ts'] as num?) ?? 0).toInt();
                            final tsText = tsMs > 0
                                ? timeFmt.format(
                                    DateTime.fromMillisecondsSinceEpoch(tsMs),
                                  )
                                : '#${idx + 1}';
                            final ax = ((m['ax'] as num?) ?? 0).toDouble();
                            final ay = ((m['ay'] as num?) ?? 0).toDouble();
                            final az = ((m['az'] as num?) ?? 0).toDouble();
                            final g = math.sqrt(ax * ax + ay * ay + az * az);
                            final roll = ((m['r'] as num?) ?? 0).toDouble();
                            final pitch = ((m['p'] as num?) ?? 0).toDouble();
                            final spd = (m['spd'] as num?)?.toDouble();
                            final st = HelmetAlarmState.fromCode(
                              ((m['st'] as num?) ?? 0).toInt(),
                            );
                            final isImp = ((m['imp'] as num?) ?? 0) != 0;

                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 68,
                                    child: Text(
                                      tsText,
                                      style: const TextStyle(
                                        fontSize: 10.5,
                                        fontFamily: 'monospace',
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    child: Text(
                                      '${g.toStringAsFixed(2)}g · '
                                      'R ${roll.toStringAsFixed(0)}° P ${pitch.toStringAsFixed(0)}°'
                                      '${spd != null ? " · ${spd.toStringAsFixed(0)}km/h" : ""}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: isImp
                                            ? FontWeight.w800
                                            : FontWeight.w500,
                                        color: isImp
                                            ? context.hudColors.danger
                                            : null,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    isImp ? '衝擊' : st.codeName,
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: isImp
                                          ? context.hudColors.danger
                                          : context.hudColors.info,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('關閉'),
            ),
          ],
        );
      },
    );
  }
}

/// 單筆騎乘歷史路線軌跡視覺化繪製器
class _RideTrackPreviewPainter extends CustomPainter {
  final List<GeoPoint> points;
  final Set<int> segmentStarts;
  final HudPalette colors;
  _RideTrackPreviewPainter({
    required this.points,
    required this.segmentStarts,
    required this.colors,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    double minLat = points.first.lat, maxLat = points.first.lat;
    double minLng = points.first.lng, maxLng = points.first.lng;
    for (final p in points) {
      minLat = math.min(minLat, p.lat);
      maxLat = math.max(maxLat, p.lat);
      minLng = math.min(minLng, p.lng);
      maxLng = math.max(maxLng, p.lng);
    }
    final latSpan = math.max(0.0005, maxLat - minLat);
    final lngSpan = math.max(0.0005, maxLng - minLng);
    const pad = 16.0;

    Offset project(GeoPoint p) {
      final x = pad + ((p.lng - minLng) / lngSpan) * (size.width - pad * 2);
      final y =
          pad + (1 - (p.lat - minLat) / latSpan) * (size.height - pad * 2);
      return Offset(x, y);
    }

    final path = Path();
    final start = project(points.first);
    path.moveTo(start.dx, start.dy);
    for (int i = 1; i < points.length; i++) {
      final pt = project(points[i]);
      if (segmentStarts.contains(i)) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = colors.info
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(start, 5, Paint()..color = colors.success);
    canvas.drawCircle(project(points.last), 5, Paint()..color = colors.danger);
  }

  @override
  bool shouldRepaint(covariant _RideTrackPreviewPainter oldDelegate) =>
      oldDelegate.points != points ||
      oldDelegate.segmentStarts != segmentStarts ||
      oldDelegate.colors != colors;
}
