import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/ble_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/ride_models.dart';
import '../../providers/helmet_app_provider.dart';
import '../../widgets/desktop_layout.dart';
import '../../widgets/status_badges.dart';

/// 5. 安全與警報頁
/// 嚴守合規原則：不將未驗證傾角感測逕行判定為交通事故，且絕不未經確認自動撥打緊急電話。
class SafetyPage extends ConsumerStatefulWidget {
  final bool active;
  const SafetyPage({super.key, this.active = true});

  @override
  ConsumerState<SafetyPage> createState() => _SafetyPageState();
}

class _SafetyPageState extends ConsumerState<SafetyPage> {
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _relationCtrl = TextEditingController();
  bool _loadedContact = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _relationCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return const SizedBox.shrink();
    final app = ref.watch(helmetAppProvider);
    final ctrl = ref.read(helmetAppProvider.notifier);
    final t = app.telemetry;

    if (!_loadedContact && app.initialized) {
      _loadedContact = true;
      _nameCtrl.text = app.settings.emergencyContact.name;
      _phoneCtrl.text = app.settings.emergencyContact.phone;
      _relationCtrl.text = app.settings.emergencyContact.relation;
    }

    final alarmState = t?.alarmState ?? HelmetAlarmState.armed;
    final isUrgent =
        alarmState == HelmetAlarmState.countdown ||
        alarmState == HelmetAlarmState.alarm;
    final stateColor = t == null || (!t.detectEnabled && !isUrgent)
        ? Theme.of(context).hintColor
        : isUrgent
        ? context.hudColors.danger
        : (alarmState == HelmetAlarmState.waitRecovery
              ? context.hudColors.warning
              : context.hudColors.success);

    final contact = app.settings.emergencyContact;
    final hasContact =
        contact.name.trim().isNotEmpty || contact.phone.trim().isNotEmpty;
    final contactSummary = hasContact
        ? [
            if (contact.name.trim().isNotEmpty) contact.name.trim(),
            if (contact.phone.trim().isNotEmpty) contact.phone.trim(),
          ].join(' · ')
        : '尚未設定';
    final detectSummary = t == null
        ? '等待安全帽連線'
        : t.detectEnabled
        ? '已啟用 · ±${t.tiltThresholdDeg}°'
        : '已暫停';

    return Scaffold(
      appBar: AppBar(
        title: const Text('安全與警報'),
        actions: [
          IconButton(
            tooltip: '安全說明',
            icon: const Icon(Icons.info_outline_rounded),
            onPressed: () => showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('安全說明'),
                content: const Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('傾倒警報是輔助提醒。'),
                    SizedBox(height: 8),
                    Text('位置分享由你確認。'),
                    SizedBox(height: 8),
                    Text('App 不會自動撥打緊急電話。'),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('關閉'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      body: DesktopPageContainer(
        maxWidth: 1080,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pageHorizontal,
            8,
            AppSpacing.pageHorizontal,
            28,
          ),
          children: [
            if (app.isDemoMode)
              DemoModeBanner(onSwitchToLive: () => ctrl.setDemoMode(false)),
            DesktopTwoColumn(
              breakpoint: 840,
              leftFlex: 11,
              rightFlex: 10,
              gap: AppSpacing.cardGap,
              left: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 傾倒狀態與 15 秒倒數主卡
                  HudCard(
            borderColor: isUrgent ? context.hudColors.danger : null,
            backgroundColor: isUrgent
                ? context.hudColors.danger.withValues(alpha: 0.08)
                : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: isUrgent
                            ? context.hudColors.danger
                            : stateColor.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(
                        isUrgent
                            ? Icons.warning_amber_rounded
                            : t == null
                            ? Icons.bluetooth_disabled_rounded
                            : Icons.verified_user_outlined,
                        color: isUrgent
                            ? context.hudColors.onDanger
                            : stateColor,
                        size: 26,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t == null
                                ? '未連接安全帽'
                                : alarmState == HelmetAlarmState.armed &&
                                      !t.detectEnabled
                                ? '偵測已暫停'
                                : alarmState.labelZh,
                            style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w900,
                              color: stateColor,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _stateDescription(alarmState, t),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    if (alarmState == HelmetAlarmState.countdown) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: context.hudColors.danger,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          '${t?.secondsLeft ?? 0}s',
                          style: TextStyle(
                            color: context.hudColors.onDanger,
                            fontSize: 24,
                            fontWeight: FontWeight.w900,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (isUrgent) ...[
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: app.isLinkActive && isUrgent
                        ? () => ctrl.sendHelmetCommand(
                            BleConstants.cmdDismiss,
                            0,
                          )
                        : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: context.hudColors.danger,
                      foregroundColor: context.hudColors.onDanger,
                      minimumSize: const Size.fromHeight(
                        AppSpacing.heroControlHeight,
                      ),
                    ),
                    icon: const Icon(Icons.notifications_off_rounded, size: 22),
                    label: const Text(
                      '解除警報',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          // 主要快捷操作：確認後分享位置
          HudCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton.icon(
                  onPressed: () => _showConfirmShareDialog(context, app, ctrl),
                  style: FilledButton.styleFrom(
                    backgroundColor: context.hudColors.info,
                    foregroundColor: context.hudColors.onInfo,
                    minimumSize: const Size.fromHeight(50),
                  ),
                  icon: const Icon(Icons.share_location_rounded),
                  label: const Text('分享位置'),
                ),
                const SizedBox(height: 8),
                Text(
                  hasContact
                      ? '可先預覽內容再決定傳送 · 聯絡人：$contactSummary'
                      : '需經手動確認後才會開啟系統分享，不會自動外傳。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
                ],
              ),
              right: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
          HudDisclosure(
            title: '測試警報',
            summary: app.isDemoMode ? '倒數演練、重置與模擬取消鍵' : '倒數演練與狀態重置',
            icon: Icons.timer_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    final textScale = MediaQuery.textScalerOf(
                      context,
                    ).scale(1.0);
                    final stack = constraints.maxWidth < 300 || textScale > 1.3;
                    final testBtn = OutlinedButton.icon(
                      onPressed: app.isLinkActive
                          ? () => ctrl.sendHelmetCommand(
                              BleConstants.cmdStartTest,
                              0,
                            )
                          : null,
                      icon: const Icon(Icons.timer_outlined, size: 18),
                      label: const Text('測試倒數'),
                    );
                    final resetBtn = OutlinedButton.icon(
                      onPressed: app.isLinkActive
                          ? () => ctrl.sendHelmetCommand(
                              BleConstants.cmdResetArmed,
                              0,
                            )
                          : null,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('重置待命'),
                    );
                    if (stack) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [testBtn, const SizedBox(height: 8), resetBtn],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: testBtn),
                        const SizedBox(width: 8),
                        Expanded(child: resetBtn),
                      ],
                    );
                  },
                ),
                if (app.isDemoMode) ...[
                  const SizedBox(height: 10),
                  GestureDetector(
                    onTapDown: (_) => ctrl.setDemoButtonPressed(true),
                    onTapUp: (_) => ctrl.setDemoButtonPressed(false),
                    onTapCancel: () => ctrl.setDemoButtonPressed(false),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        vertical: 12,
                        horizontal: 14,
                      ),
                      decoration: BoxDecoration(
                        color: context.hudColors.warning.withValues(
                          alpha: 0.12,
                        ),
                        borderRadius: BorderRadius.circular(AppRadii.control),
                        border: Border.all(
                          color: context.hudColors.warning.withValues(
                            alpha: 0.45,
                          ),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.touch_app_rounded,
                            size: 18,
                            color: context.hudColors.warning,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              '按住模擬取消鍵',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: context.hudColors.warning,
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          // 傾斜偵測門檻設定
          HudDisclosure(
            title: '傾倒偵測設定',
            summary: detectSummary,
            icon: Icons.tune_rounded,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('啟用傾倒偵測'),
                  subtitle: const Text('未連線時，安全帽仍依本機設定監控。'),
                  value: t?.detectEnabled ?? true,
                  onChanged: app.isLinkActive
                      ? (v) => ctrl.sendHelmetCommand(
                          BleConstants.cmdSetDetect,
                          v ? 1 : 0,
                        )
                      : null,
                ),
                const SizedBox(height: 6),
                Text(
                  '傾斜警示門檻角度',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                const SizedBox(height: 8),
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: 45,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('45° 靈敏'),
                      ),
                    ),
                    ButtonSegment(
                      value: 60,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('60° 標準'),
                      ),
                    ),
                    ButtonSegment(
                      value: 75,
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('75° 寬鬆'),
                      ),
                    ),
                  ],
                  selected: {t?.tiltThresholdDeg ?? 60},
                  onSelectionChanged: app.isLinkActive
                      ? (s) => ctrl.sendHelmetCommand(
                          BleConstants.cmdSetTiltDeg,
                          s.first,
                        )
                      : null,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          // 緊急聯絡人與經確認後位置分享
          HudDisclosure(
            title: '緊急聯絡人',
            summary: contactSummary,
            icon: Icons.contact_phone_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _nameCtrl,
                  decoration: const InputDecoration(
                    labelText: '緊急聯絡人姓名',
                    hintText: '例如：王小明',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: '聯絡電話',
                    hintText: '例如：0912-345-678',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _relationCtrl,
                  decoration: const InputDecoration(
                    labelText: '關係備註（選填）',
                    hintText: '例如：家人 / 同學',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: () {
                    FocusScope.of(context).unfocus();
                    ctrl.saveEmergencyContact(
                      EmergencyContact(
                        name: _nameCtrl.text.trim(),
                        phone: _phoneCtrl.text.trim(),
                        relation: _relationCtrl.text.trim(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('儲存聯絡人'),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),

          // V4 MPU6050 姿態零點校正與多條件異常環形緩衝區
          HudDisclosure(
            title: '姿態校正',
            summary: t == null
                ? '等待連線'
                : t.imuCalibrated
                ? '已校正'
                : '待校正',
            icon: Icons.screen_rotation_alt_rounded,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t == null
                      ? '連線後可執行水平靜止零點校正。'
                      : '目前零點偏移：Roll ${t.calRollOffsetDeg.toStringAsFixed(1)}° / Pitch ${t.calPitchOffsetDeg.toStringAsFixed(1)}°',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final textScale = MediaQuery.textScalerOf(
                      context,
                    ).scale(1.0);
                    final stack = constraints.maxWidth < 300 || textScale > 1.3;
                    final calBtn = FilledButton.tonalIcon(
                      onPressed: app.isLinkActive
                          ? () => ctrl.sendHelmetCommand(
                              BleConstants.cmdCalibrateImu,
                              0,
                            )
                          : null,
                      icon: const Icon(Icons.center_focus_strong, size: 17),
                      label: const Text('水平靜止校正'),
                    );
                    final clearBtn = OutlinedButton.icon(
                      onPressed: app.isLinkActive
                          ? () => ctrl.sendHelmetCommand(
                              BleConstants.cmdClearCalibration,
                              0,
                            )
                          : null,
                      icon: const Icon(Icons.restart_alt_rounded, size: 17),
                      label: const Text('重設'),
                    );
                    if (stack) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [calBtn, const SizedBox(height: 8), clearBtn],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(flex: 3, child: calBtn),
                        const SizedBox(width: 8),
                        Expanded(flex: 2, child: clearBtn),
                      ],
                    );
                  },
                ),
                const Divider(height: 22),
                Row(
                  children: [
                    Icon(
                      Icons.history_toggle_off_rounded,
                      size: 18,
                      color: context.hudColors.info,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '事件取樣 ${app.ringBufferSampleCount}/150 · ${app.ringBufferFrozen ? "已留存" : "記錄中"}',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontSize: 12.5,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    StatusPill(
                      icon: Icons.bolt_rounded,
                      label: t?.impactDetected == true ? '偵測衝擊峰值' : '衝擊正常',
                      color: t?.impactDetected == true
                          ? context.hudColors.danger
                          : context.hudColors.success,
                    ),
                    StatusPill(
                      icon: Icons.pause_circle_outline,
                      label: t?.stationary == true ? '低動態靜止' : '移動動態中',
                      color: context.hudColors.info,
                    ),
                    if (t != null && t.activeEventId > 0)
                      StatusPill(
                        icon: Icons.tag,
                        label: '事件 #${t.activeEventId}',
                        color: context.hudColors.warning,
                      ),
                  ],
                ),
              ],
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

  Future<void> _showConfirmShareDialog(
    BuildContext context,
    HelmetAppState app,
    HelmetAppController ctrl,
  ) async {
    var preview = ctrl.buildEmergencySharePreview();
    var fetchingLoc = false;
    final hasPhone = app.settings.emergencyContact.phone.trim().isNotEmpty;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('確認分享目前位置'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('確認後即可選擇分享方式。'),
              if (hasPhone) ...[
                const SizedBox(height: 6),
                Text(
                  '簡訊聯絡人 · ${app.settings.emergencyContact.name}',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
              ],
              if (!app.isDemoMode &&
                  ref.read(helmetAppProvider).gpsState.location == null) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: fetchingLoc
                      ? null
                      : () async {
                          setDialogState(() => fetchingLoc = true);
                          await ctrl.requestImmediatePhoneLocation();
                          if (ctx.mounted) {
                            setDialogState(() {
                              fetchingLoc = false;
                              preview = ctrl.buildEmergencySharePreview();
                            });
                          }
                        },
                  icon: fetchingLoc
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.my_location_rounded, size: 16),
                  label: Text(fetchingLoc ? '取得定位中…' : '先取得目前手機定位'),
                ),
              ],
              const SizedBox(height: 8),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: const Text('查看分享內容'),
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: SelectableText(
                      preview,
                      style: const TextStyle(fontSize: 12, height: 1.45),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            if (hasPhone)
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  ctrl.shareLocationConfirmed(viaSms: true);
                },
                icon: const Icon(Icons.sms_outlined, size: 16),
                label: const Text('開啟簡訊草稿'),
              ),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(ctx).pop();
                ctrl.shareLocationConfirmed(viaSms: false);
              },
              icon: const Icon(Icons.share, size: 16),
              label: const Text('繼續分享'),
            ),
          ],
        ),
      ),
    );
  }

  String _stateDescription(HelmetAlarmState state, HelmetTelemetry? telemetry) {
    if (telemetry == null) return '安全帽可獨立監控，連線後可遠端解除與測試';
    return switch (state) {
      HelmetAlarmState.armed =>
        telemetry.detectEnabled
            ? '傾角門檻 ±${telemetry.tiltThresholdDeg}° · 運作正常'
            : '可在傾倒偵測設定重新開啟',
      HelmetAlarmState.preTrigger => '正在確認傾倒狀況',
      HelmetAlarmState.countdown => '倒數結束前可按安全帽實體鍵或下方按鈕解除',
      HelmetAlarmState.alarm =>
        telemetry.buzzerMuted ? '蜂鳴器已靜音 · 請確認騎士狀況' : '警報鳴響中 · 請確認騎士狀況',
      HelmetAlarmState.waitRecovery => '請扶正安全帽並放開實體取消鍵',
    };
  }
}
