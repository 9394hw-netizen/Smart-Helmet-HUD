import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/ble_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import '../../providers/helmet_app_provider.dart';
import '../../providers/routing_provider.dart';
import '../../services/safety/road_safety_advisor.dart';
import '../../widgets/status_badges.dart';

/// 全螢幕專注騎乘模式（Focus Riding Mode）
/// 專為戶外車架強光與戴手套操作設計：超高對比大字時速、顯眼轉向導引、
/// 真實道路安全提醒與特大單手解除警報區，完整適配小螢幕與大字體設定。
class FocusRidingPage extends ConsumerStatefulWidget {
  const FocusRidingPage({super.key});

  @override
  ConsumerState<FocusRidingPage> createState() => _FocusRidingPageState();
}

class _FocusRidingPageState extends ConsumerState<FocusRidingPage> {
  Timer? _rideClock;
  late final HelmetAppController _appCtrl;

  void _syncRideClock(bool active) {
    if (active) {
      _rideClock ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _rideClock?.cancel();
      _rideClock = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _appCtrl = ref.read(helmetAppProvider.notifier);
    _appCtrl.setFocusRidingActive(true);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void dispose() {
    _rideClock?.cancel();
    _appCtrl.setFocusRidingActive(false);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = context.hudColors;
    final app = ref.watch(helmetAppProvider);
    final ctrl = ref.read(helmetAppProvider.notifier);
    _syncRideClock(app.activeRide != null);
    final t = app.telemetry;
    final nav = app.navigation;
    final gps = app.gpsState;

    final isUrgent =
        t != null &&
        (t.alarmState == HelmetAlarmState.countdown ||
            t.alarmState == HelmetAlarmState.alarm);

    final phoneSpeed = gps.source == ActiveGpsSource.phoneFallback;
    final speed =
        gps.speedKmh ??
        (!phoneSpeed && t?.gpsSpeedValid == true ? t?.speedKmh : null);
    final showSpeed =
        !gps.isStale &&
        !gps.rejectedJump &&
        (phoneSpeed || (app.isLinkActive && !app.ble.isDataStale));
    final speedText = showSpeed && speed != null
        ? speed.toStringAsFixed(0)
        : '--';
    final speedRatio = showSpeed && speed != null
        ? (speed / 120.0).clamp(0.0, 1.0)
        : 0.0;

    final topAdvisory = app.safetyAdvisories.isNotEmpty
        ? app.safetyAdvisories.first
        : null;

    final alarmColor = t == null
        ? scheme.onSurfaceVariant
        : isUrgent
        ? colors.danger
        : !t.detectEnabled || t.alarmState == HelmetAlarmState.waitRecovery
        ? colors.warning
        : colors.success;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (Navigator.of(context).canPop()) Navigator.of(context).pop();
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                  child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. 頂部狀態與退出列（改為彈性佈局，小螢幕與大字體絕不溢位）
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        StatusPill(
                          icon: app.isDemoMode
                              ? Icons.science_outlined
                              : (app.ble.isConnected
                                    ? Icons.bluetooth_connected
                                    : Icons.bluetooth_disabled),
                          label: app.isDemoMode
                              ? 'DEMO 模擬'
                              : (app.ble.isConnected
                                    ? 'BLE v${app.ble.protocolVersion}'
                                    : '未連線'),
                          color: app.isDemoMode
                              ? colors.warning
                              : (app.ble.isConnected
                                    ? colors.success
                                    : colors.danger),
                        ),
                        StatusPill(
                          icon: Icons.gps_fixed,
                          label: 'GPS ${gps.quality.labelZh}',
                          color: gps.quality.score >= 3
                              ? colors.success
                              : (gps.quality.score >= 1
                                    ? colors.warning
                                    : colors.danger),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    onPressed: () => Navigator.of(context).pop(),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      backgroundColor: scheme.surface,
                      foregroundColor: scheme.onSurface,
                      side: BorderSide(color: scheme.outlineVariant),
                    ),
                    icon: const Icon(Icons.close_fullscreen, size: 17),
                    label: const Text('退出專注'),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // 2. 異常倒數／警報全幅警示卡（最高優先權）
              if (isUrgent) ...[
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: colors.danger,
                    borderRadius: BorderRadius.circular(22),
                    boxShadow: [
                      BoxShadow(
                        color: colors.danger.withValues(alpha: 0.30),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          t.alarmState == HelmetAlarmState.countdown
                              ? '異常傾倒倒數 ${t.secondsLeft} 秒'
                              : '安全帽警報鳴響中！',
                          maxLines: 1,
                          style: TextStyle(
                            color: colors.onDanger,
                            fontSize: 26,
                            fontWeight: FontWeight.w900,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        height: 60,
                        child: FilledButton.icon(
                          onPressed: () => ctrl.sendHelmetCommand(
                            BleConstants.cmdDismiss,
                            0,
                          ),
                          style: FilledButton.styleFrom(
                            backgroundColor: scheme.surface,
                            foregroundColor: colors.danger,
                          ),
                          icon: const Icon(
                            Icons.notifications_off_rounded,
                            size: 26,
                          ),
                          label: const Text(
                            '解除警報',
                            style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // 3. 高對比導航轉向大卡（導航中或已抵達尚未關閉時顯示）
              if (!isUrgent && (nav.isNavigating || nav.activeRoute != null)) ...[
                _buildFocusNavCard(context, nav),
                const SizedBox(height: 12),
              ],

              // 4. 即時道路安全提醒橫條
              if (!isUrgent && topAdvisory != null) ...[
                _buildFocusAdvisoryBar(context, topAdvisory),
                const SizedBox(height: 12),
              ],

              // 5. 中央車載超大時速顯示區（高質感層次 + 矮螢幕自適應零溢位）
              Expanded(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                  decoration: BoxDecoration(
                    color: theme.brightness == Brightness.dark
                        ? AppColors.darkSurface
                        : AppColors.lightSurface,
                    borderRadius: BorderRadius.circular(AppRadii.card),
                    border: Border.all(
                      color: theme.brightness == Brightness.dark
                          ? AppColors.darkBorder
                          : AppColors.lightBorder,
                    ),
                    boxShadow: theme.brightness == Brightness.dark
                        ? null
                        : const [
                            BoxShadow(
                              color: Color(0x0A0F2238),
                              blurRadius: 16,
                              offset: Offset(0, 4),
                            ),
                          ],
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final compact = constraints.maxHeight < 280;
                      return Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // 頂部定位來源膠囊
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(
                                AppRadii.pill,
                              ),
                            ),
                            child: Text(
                              '${gps.source.labelZh} · ${gps.quality.labelZh}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),

                          // 中央超大速度與水平進度條
                          Expanded(
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        speedText,
                                        maxLines: 1,
                                        style: TextStyle(
                                          color: showSpeed && speed != null
                                              ? scheme.onSurface
                                              : scheme.onSurfaceVariant,
                                          fontSize: compact ? 84 : 118,
                                          height: 0.96,
                                          letterSpacing: -3.0,
                                          fontWeight: FontWeight.w900,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'km/h',
                                    style: TextStyle(
                                      color: colors.info,
                                      fontSize: compact ? 16 : 20,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 2.0,
                                    ),
                                  ),
                                  if (!compact) ...[
                                    const SizedBox(height: 16),
                                    SizedBox(
                                      width: 210,
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(
                                          AppRadii.pill,
                                        ),
                                        child: LinearProgressIndicator(
                                          value: speedRatio,
                                          minHeight: 7,
                                          backgroundColor:
                                              scheme.surfaceContainerHighest,
                                          color:
                                              showSpeed &&
                                                  speed != null &&
                                                  speed > 90
                                              ? colors.warning
                                              : colors.info,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),

                          // 底部三欄安全與姿態指標卡
                          Row(
                            children: [
                              Expanded(
                                child: HudMetricTile(
                                  label: '左右傾角',
                                  value: t?.imuValid == true && t?.rollDeg != null
                                      ? '${t!.rollDeg!.toStringAsFixed(0)}°'
                                      : '--',
                                  accent: colors.info,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: HudMetricTile(
                                  label: '俯仰角',
                                  value:
                                      t?.imuValid == true && t?.pitchDeg != null
                                      ? '${t!.pitchDeg!.toStringAsFixed(0)}°'
                                      : '--',
                                  accent: colors.infoMuted,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: HudMetricTile(
                                  label: '安全監控',
                                  value: t == null
                                      ? '未連線'
                                      : !t.detectEnabled && !isUrgent
                                      ? '已暫停'
                                      : t.alarmState.labelZh,
                                  accent: alarmColor,
                                  valueColor: alarmColor,
                                ),
                              ),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // 6. 底部手套友善大尺寸控制列（錄製騎乘 + 標記停車）
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: SizedBox(
                      height: AppSpacing.heroControlHeight,
                      child: FilledButton.icon(
                        onPressed: !app.initialized || app.savingRide
                            ? null
                            : app.activeRide == null
                            ? ctrl.startRideRecording
                            : ctrl.stopAndSaveRideRecording,
                        style: FilledButton.styleFrom(
                          backgroundColor: app.activeRide == null
                              ? colors.info
                              : colors.danger,
                          foregroundColor: app.activeRide == null
                              ? colors.onInfo
                              : colors.onDanger,
                        ),
                        icon: Icon(
                          app.activeRide == null
                              ? Icons.play_arrow_rounded
                              : Icons.stop_rounded,
                          size: 22,
                        ),
                        label: Text(
                          app.activeRide == null
                              ? '開始錄製騎乘'
                              : '結束 · ${GeoUtils.formatDurationShort(DateTime.now().difference(app.activeRide!.startedAt))} · ${GeoUtils.formatDistance(app.activeRide!.distanceMeters)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: SizedBox(
                      height: AppSpacing.heroControlHeight,
                      child: OutlinedButton.icon(
                        onPressed: () => ctrl.saveParkingSpot(
                          note: '專注模式手動標記停車',
                          isAutoSaved: false,
                        ),
                        style: OutlinedButton.styleFrom(
                          backgroundColor: scheme.surface,
                          foregroundColor: scheme.onSurface,
                        ),
                        icon: const Icon(Icons.local_parking, size: 20),
                        label: const Text(
                          '記停車',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
    ),
    ),
    ),
    );
  }

  Widget _buildFocusNavCard(BuildContext context, NavigationSnapshot nav) {
    final colors = context.hudColors;
    final isArrived = nav.navState == HelmetNavState.arrived;
    final (accent, gradStart, gradEnd) = isArrived
        ? (colors.success, colors.successStart, colors.successEnd)
        : nav.guidancePaused || nav.sharpCurveAhead
        ? (colors.warning, colors.warningStart, colors.warningEnd)
        : (colors.info, colors.heroStart, colors.heroEnd);
    final fg = colors.onInfo;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [gradStart, gradEnd],
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.28),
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
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  isArrived
                      ? Icons.flag_rounded
                      : nav.guidancePaused
                      ? Icons.pause_rounded
                      : _maneuverIcon(nav.nextManeuver),
                  color: fg,
                  size: 40,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              isArrived
                                  ? '已抵達目的地'
                                  : nav.guidancePaused
                                  ? '導航暫停'
                                  : GeoUtils.formatDistance(
                                      nav.distanceToNextTurnMeters,
                                    ),
                              maxLines: 1,
                              style: TextStyle(
                                color: fg,
                                fontSize: isArrived ? 24 : 32,
                                fontWeight: FontWeight.w900,
                                height: 1.0,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (!isArrived && !nav.guidancePaused) ...[
                          const SizedBox(width: 8),
                          Text(
                            nav.nextManeuver.labelZh,
                            style: TextStyle(
                              color: fg.withValues(alpha: 0.92),
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      nav.nextInstructionText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.90),
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              if (nav.activeRoute != null)
                Expanded(
                  child: Text(
                    nav.activeRoute!.complianceMode.shortLabelZh,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg.withValues(alpha: 0.85),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              TextButton.icon(
                onPressed: () =>
                    ref.read(routingProvider.notifier).stopInAppNavigation(),
                style: TextButton.styleFrom(
                  foregroundColor: fg,
                  backgroundColor: Colors.white.withValues(alpha: 0.16),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.close_rounded, size: 15),
                label: const Text('結束導航', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFocusAdvisoryBar(BuildContext context, RoadSafetyAdvisory adv) {
    final colors = context.hudColors;
    final tone = adv.severity == RoadSafetySeverity.warning
        ? colors.danger
        : colors.warning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tone.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: tone, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              adv.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: tone,
                fontWeight: FontWeight.w800,
                fontSize: 13.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  IconData _maneuverIcon(NavManeuver m) {
    switch (m) {
      case NavManeuver.left:
        return Icons.turn_left_rounded;
      case NavManeuver.right:
        return Icons.turn_right_rounded;
      case NavManeuver.slightLeft:
        return Icons.turn_slight_left_rounded;
      case NavManeuver.slightRight:
        return Icons.turn_slight_right_rounded;
      case NavManeuver.uTurn:
        return Icons.u_turn_left_rounded;
      case NavManeuver.arrive:
        return Icons.flag_rounded;
      case NavManeuver.straight:
      case NavManeuver.none:
        return Icons.straight_rounded;
    }
  }
}
