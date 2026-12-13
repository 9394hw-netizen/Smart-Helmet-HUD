import 'gps_diagnostics.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/theme/app_theme.dart';
import '../../models/helmet_telemetry.dart';
import '../../providers/helmet_app_provider.dart';
import '../../widgets/desktop_layout.dart';
import '../../widgets/status_badges.dart';

/// 3. 感測器監控頁：優先展示加速度與傾角即時波形，GPS 與藍牙技術明細按需展開
class SensorsPage extends ConsumerWidget {
  const SensorsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final app = ref.watch(helmetAppProvider);
    final ctrl = ref.read(helmetAppProvider.notifier);
    final t = app.telemetry;
    final samples = app.sensorHistory;
    final colors = context.hudColors;

    return Scaffold(
      appBar: AppBar(
        title: const Text('即時感測'),
        actions: [
          IconButton(
            tooltip: 'GPS 即時診斷',
            onPressed: () => GpsDiagnostics.open(context),
            icon: const Icon(Icons.satellite_alt_rounded),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: StatusPill(
              icon: Icons.show_chart,
              label: '${app.measuredHz.toStringAsFixed(1)} Hz',
              color: app.measuredHz >= 4
                  ? colors.info
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      body: DesktopPageContainer(
        maxWidth: 1120,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pageHorizontal,
            8,
            AppSpacing.pageHorizontal,
            28,
          ),
          children: [
            if (app.isDemoMode)
              DemoModeBanner(onSwitchToLive: () => ctrl.setDemoMode(false))
            else if (!app.isLiveConnected) ...[
              HudEmptyState(
                icon: Icons.bluetooth_searching,
                title: '尚未連接安全帽',
                detail: '連線後可即時查看 MPU6050 加速度與姿態波形。',
                action: FilledButton.icon(
                  onPressed: () => ctrl.startBleScan(autoConnect: true),
                  icon: const Icon(Icons.search, size: 18),
                  label: const Text('搜尋安全帽'),
                ),
              ),
              const SizedBox(height: AppSpacing.cardGap),
            ],

            // 桌面寬視窗並排顯示「加速度」與「傾角」即時折線圖，窄螢幕自動折為單欄
            DesktopTwoColumn(
              breakpoint: 840,
              gap: AppSpacing.cardGap,
              left: HudCard(
                title: '加速度 (g)',
                icon: Icons.multiline_chart,
                trailing: _legendRow([
                  ('X', colors.info),
                  ('Y', colors.success),
                  ('Z', colors.accent),
                ]),
                child: Column(
                  children: [
                    SizedBox(
                      height: 168,
                      child: samples.length < 2
                          ? _emptyChartPlaceholder(context, '等待加速度資料')
                          : LineChart(
                              _buildAccelChart(context, samples),
                              duration: Duration.zero,
                            ),
                    ),
                    const SizedBox(height: 12),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final scale = MediaQuery.textScalerOf(
                          context,
                        ).scale(1.0);
                        final useTwoRows =
                            constraints.maxWidth < 340 || scale > 1.15;
                        final cards = [
                          HudMetricTile(
                            label: 'X 軸',
                            value: _fmtG(t?.accelX),
                            accent: colors.info,
                            valueColor: colors.info,
                          ),
                          HudMetricTile(
                            label: 'Y 軸',
                            value: _fmtG(t?.accelY),
                            accent: colors.success,
                            valueColor: colors.success,
                          ),
                          HudMetricTile(
                            label: 'Z 軸',
                            value: _fmtG(t?.accelZ),
                            accent: colors.accent,
                            valueColor: colors.accent,
                          ),
                          HudMetricTile(
                            label: '合加速度',
                            value: _fmtG(t?.totalG),
                            accent: colors.warning,
                            valueColor: colors.warning,
                          ),
                        ];
                        if (useTwoRows) {
                          return Column(
                            children: [
                              Row(
                                children: [
                                  Expanded(child: cards[0]),
                                  const SizedBox(width: 8),
                                  Expanded(child: cards[1]),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(child: cards[2]),
                                  const SizedBox(width: 8),
                                  Expanded(child: cards[3]),
                                ],
                              ),
                            ],
                          );
                        }
                        return Row(
                          children: [
                            for (int i = 0; i < cards.length; i++) ...[
                              if (i > 0) const SizedBox(width: 8),
                              Expanded(child: cards[i]),
                            ],
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 10),
                    HudKvRow(
                      label: '衝擊峰值 / 校正',
                      value:
                          '${_fmtG(t?.peakImpactG)} · '
                          '${t?.imuCalibrated == true ? "已校正 (${t!.calRollOffsetDeg.toStringAsFixed(1)}° / ${t.calPitchOffsetDeg.toStringAsFixed(1)}°)" : "尚未校正"}',
                    ),
                  ],
                ),
              ),
              right: HudCard(
                title: '傾角 (°)',
                icon: Icons.screen_rotation_alt,
                trailing: _legendRow([
                  ('Roll', colors.info),
                  ('Pitch', colors.warning),
                ]),
                child: Column(
                  children: [
                    SizedBox(
                      height: 168,
                      child: samples.length < 2
                          ? _emptyChartPlaceholder(context, '等待傾角資料')
                          : LineChart(
                              _buildAngleChart(context, samples),
                              duration: Duration.zero,
                            ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: HudMetricTile(
                            label: 'Roll 側傾',
                            value: t?.imuValid == true && t?.rollDeg != null
                                ? '${t!.rollDeg!.toStringAsFixed(1)}°'
                                : '--',
                            accent: colors.info,
                            valueColor: colors.info,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: HudMetricTile(
                            label: 'Pitch 俯仰',
                            value: t?.imuValid == true && t?.pitchDeg != null
                                ? '${t!.pitchDeg!.toStringAsFixed(1)}°'
                                : '--',
                            accent: colors.warning,
                            valueColor: colors.warning,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: HudMetricTile(
                            label: '警示門檻',
                            value: '±${t?.tiltThresholdDeg ?? 60}°',
                            accent: colors.danger,
                            valueColor: colors.danger,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.cardGap),

          // GPS 原始資訊（展開查看技術明細：同步呈現目前生效定位來源與安全帽 NEO-6M 原始硬體數據）
          HudDisclosure(
            title: 'GPS 資料',
            summary: '${app.gpsState.source.labelZh} · ${app.gpsState.quality.labelZh}',
            icon: Icons.satellite_alt,
            child: Column(
              children: [
                HudKvRow(
                  label: '目前生效來源',
                  value: '${app.gpsState.source.labelZh} (${app.gpsState.qualityDetail})',
                ),
                HudKvRow(
                  label: '緯度',
                  value: app.gpsState.location != null
                      ? app.gpsState.location!.lat.toStringAsFixed(6)
                      : '尚未定位 (--)',
                ),
                HudKvRow(
                  label: '經度',
                  value: app.gpsState.location != null
                      ? app.gpsState.location!.lng.toStringAsFixed(6)
                      : '尚未定位 (--)',
                ),
                HudKvRow(
                  label: '即時速度',
                  value: app.gpsState.speedKmh != null
                      ? '${app.gpsState.speedKmh!.toStringAsFixed(1)} km/h'
                      : (t?.gpsSpeedValid == true && t?.speedKmh != null
                            ? '${t!.speedKmh!.toStringAsFixed(1)} km/h'
                            : '--'),
                ),
                HudKvRow(
                  label: '航向 / 海拔',
                  value:
                      '${app.gpsState.headingDeg != null ? "${app.gpsState.headingDeg!.toStringAsFixed(0)}°" : (t?.gpsCourseValid == true ? "${t!.courseDeg!.toStringAsFixed(0)}°" : "--")} / '
                      '${t?.gpsAltValid == true ? "${t!.altitudeMeters!.toStringAsFixed(1)} m" : "--"}',
                ),
                const Divider(height: 14),
                HudKvRow(label: '安全帽 NEO-6M', value: t?.gpsStatusLabel ?? '未連線'),
                HudKvRow(
                  label: '衛星 / 可見 / SNR',
                  value: t != null
                      ? '${t.satsUsed} / ${t.satsView} / ${t.firstSnr ?? "--"} dB'
                      : '--',
                ),
                HudKvRow(
                  label: 'HDOP / 品質',
                  value:
                      '${t?.gpsHdop != null ? t!.gpsHdop!.toStringAsFixed(1) : "--"} · ${app.gpsState.quality.labelZh}',
                ),
                HudKvRow(
                  label: 'UART / 校驗',
                  value: t != null
                      ? '${t.gpsBytes} B (OK:${t.gpsChecksumOk}, Fail:${t.gpsChecksumFail})'
                      : '--',
                ),
                HudKvRow(label: '衛星時間 (UTC+8)', value: t?.twTimeText ?? '尚未同步'),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          // BLE 通訊狀態與封包品質（展開查看技術明細）
          HudDisclosure(
            title: '藍牙資料',
            summary: app.isDemoMode
                ? 'Demo 模擬 · ${app.measuredHz.toStringAsFixed(1)} Hz'
                : app.ble.state.labelZh,
            icon: Icons.bluetooth_connected,
            child: Column(
              children: [
                HudKvRow(
                  label: '模式',
                  value: app.isDemoMode ? 'Demo 模擬資料源' : '實體 BLE GATT',
                ),
                HudKvRow(
                  label: '連線狀態',
                  value: app.isDemoMode ? '虛擬安全帽運作中' : app.ble.state.labelZh,
                ),
                HudKvRow(
                  label: '裝置名稱 / ID',
                  value:
                      '${app.ble.deviceName ?? "Helmet-S3"} (${app.ble.deviceId ?? "--"})',
                ),
                HudKvRow(
                  label: 'RSSI / MTU',
                  value: app.isDemoMode
                      ? '模擬 (-52 dBm) / MTU 247'
                      : '${app.ble.rssi != null ? "${app.ble.rssi} dBm" : "--"} / MTU ${app.ble.negotiatedMtu}',
                ),
                HudKvRow(
                  label: '協定 / 韌體',
                  value: t != null
                      ? 'v${t.protocolVersion} / ${t.firmwareVersionText}'
                      : '--',
                ),
                HudKvRow(
                  label: '實際頻率',
                  value:
                      '${app.measuredHz.toStringAsFixed(1)} Hz（設定 ${t?.telemetryHz ?? 8} Hz）',
                ),
                HudKvRow(
                  label: '封包與防重放',
                  value:
                      '遙測 ${app.ble.packetsReceived} · OLED ${app.ble.oledFramesReceived} · CRC錯 ${app.ble.packetErrors} · 攔截 ${app.ble.replayPacketsDropped}',
                ),
                HudKvRow(
                  label: 'V4 ACK 統計',
                  value:
                      '送出 ${app.ble.commandsSent} · 確認 ${app.ble.acksReceived} · 失敗 ${app.ble.ackFailures}',
                ),
                HudKvRow(
                  label: '最後接收時間',
                  value: t != null
                      ? DateFormat('HH:mm:ss.SSS').format(t.receivedAt)
                      : '--',
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  LineChartData _buildAccelChart(
    BuildContext context,
    List<SensorSamplePoint> pts,
  ) {
    List<FlSpot> spots(double Function(SensorSamplePoint) sel) => [
      for (int i = 0; i < pts.length; i++) FlSpot(i.toDouble(), sel(pts[i])),
    ];

    return LineChartData(
      minY: -4.0,
      maxY: 4.0,
      gridData: FlGridData(
        show: true,
        drawVerticalLine: false,
        horizontalInterval: 2.0,
        getDrawingHorizontalLine: (_) => FlLine(
          color: Theme.of(context).dividerColor.withValues(alpha: 0.6),
          strokeWidth: 0.8,
        ),
      ),
      titlesData: FlTitlesData(
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        rightTitles: const AxisTitles(
          sideTitles: SideTitles(showTitles: false),
        ),
        bottomTitles: const AxisTitles(
          sideTitles: SideTitles(showTitles: false),
        ),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 28,
            interval: 2.0,
            getTitlesWidget: (v, _) => Text(
              v.toStringAsFixed(0),
              style: TextStyle(
                fontSize: 10.5,
                color: Theme.of(context).hintColor,
              ),
            ),
          ),
        ),
      ),
      borderData: FlBorderData(show: false),
      lineTouchData: const LineTouchData(enabled: false),
      lineBarsData: [
        _lineBar(spots((p) => p.ax), context.hudColors.info),
        _lineBar(spots((p) => p.ay), context.hudColors.success),
        _lineBar(spots((p) => p.az), context.hudColors.accent),
      ],
    );
  }

  LineChartData _buildAngleChart(
    BuildContext context,
    List<SensorSamplePoint> pts,
  ) {
    List<FlSpot> spots(double Function(SensorSamplePoint) sel) => [
      for (int i = 0; i < pts.length; i++) FlSpot(i.toDouble(), sel(pts[i])),
    ];

    return LineChartData(
      minY: -90,
      maxY: 90,
      gridData: FlGridData(
        show: true,
        drawVerticalLine: false,
        horizontalInterval: 45,
        getDrawingHorizontalLine: (_) => FlLine(
          color: Theme.of(context).dividerColor.withValues(alpha: 0.6),
          strokeWidth: 0.8,
        ),
      ),
      titlesData: FlTitlesData(
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        rightTitles: const AxisTitles(
          sideTitles: SideTitles(showTitles: false),
        ),
        bottomTitles: const AxisTitles(
          sideTitles: SideTitles(showTitles: false),
        ),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 34,
            interval: 45,
            getTitlesWidget: (v, _) => Text(
              '${v.toInt()}°',
              style: TextStyle(
                fontSize: 10.5,
                color: Theme.of(context).hintColor,
              ),
            ),
          ),
        ),
      ),
      borderData: FlBorderData(show: false),
      lineTouchData: const LineTouchData(enabled: false),
      lineBarsData: [
        _lineBar(spots((p) => p.roll), context.hudColors.info),
        _lineBar(spots((p) => p.pitch), context.hudColors.warning),
      ],
    );
  }

  LineChartBarData _lineBar(List<FlSpot> spots, Color color) {
    return LineChartBarData(
      spots: spots,
      isCurved: true,
      curveSmoothness: 0.18,
      color: color,
      barWidth: 2.2,
      isStrokeCapRound: true,
      dotData: const FlDotData(show: false),
    );
  }

  Widget _emptyChartPlaceholder(BuildContext context, String msg) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.inner),
      ),
      alignment: Alignment.center,
      child: Text(msg, style: Theme.of(context).textTheme.bodySmall),
    );
  }

  Widget _legendRow(List<(String, Color)> items) {
    return Wrap(
      spacing: 8,
      children: items.map((e) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: e.$2, shape: BoxShape.circle),
            ),
            const SizedBox(width: 4),
            Text(
              e.$1,
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
            ),
          ],
        );
      }).toList(),
    );
  }

  String _fmtG(double? v) => v == null ? '--' : '${v.toStringAsFixed(2)}g';
}
