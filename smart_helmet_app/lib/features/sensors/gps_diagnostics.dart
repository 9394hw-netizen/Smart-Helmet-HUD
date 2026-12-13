import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/helmet_app_provider.dart';
import '../../services/navigation/gps_quality_manager.dart';
import '../../services/device/device_manager.dart';
import '../../widgets/status_badges.dart';
import '../../widgets/desktop_layout.dart';
import '../../core/utils/geo_utils.dart';

/// 只讀既有定位，每秒取樣，診斷頁本身不建立定位工作階段。
class GpsDiagnostics extends ConsumerStatefulWidget {
  const GpsDiagnostics({super.key});
  static void open(BuildContext context) {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const GpsDiagnostics()));
  }

  @override
  ConsumerState<GpsDiagnostics> createState() => _GpsDiagnosticsState();
}

class _GpsDiagnosticsState extends ConsumerState<GpsDiagnostics> {
  Timer? _timer;
  late final AppLifecycleListener _lifecycle;
  void _start() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (ModalRoute.isCurrentOf(context) == true) setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();
    _start();
    _lifecycle = AppLifecycleListener(
      onInactive: () => _timer?.cancel(),
      onResume: _start,
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = ref.read(helmetAppProvider);
    final ctrl = ref.read(helmetAppProvider.notifier);
    final now = DateTime.now();
    final gps = app.gpsState;
    final t = app.isLinkActive ? app.telemetry : null;
    final phone = app.isDemoMode ? null : app.phoneFix;
    final (hq, hd) = GpsQualityManager.evaluateHelmetQuality(t, now);
    final (pq, pd) = GpsQualityManager.evaluatePhoneQuality(
      phone,
      now,
      maxAge: ctrl.diagnosticFixAge,
    );
    final helmetOk =
        t != null &&
        (app.isDemoMode || !app.ble.isDataStale) &&
        hq != GpsQualityGrade.invalid;
    // 導航可以持續，但上次位置不能一直視為即時讀值。
    final oldPhone =
        phone != null &&
        now.difference(phone.timestamp).abs() >
            (isMacOSPlatform
                ? const Duration(minutes: 10)
                : const Duration(seconds: 60));
    final phoneOk = phone != null && !oldPhone && pq != GpsQualityGrade.invalid;
    String age(DateTime? at) {
      if (at == null) return '—';
      final delta = now.difference(at);
      return delta.isNegative ? '時間待確認' : '${delta.inSeconds} 秒前';
    }

    String speed(double? v) => v == null || !v.isFinite || v < 0
        ? '—'
        : '${v.toStringAsFixed(1)} km/h';
    final sourceOk = switch (gps.source) {
      ActiveGpsSource.phoneFallback => phoneOk,
      ActiveGpsSource.helmetNeo6m => helmetOk,
      ActiveGpsSource.demoSimulated => app.isDemoMode,
      _ => false,
    };
    final valid =
        sourceOk && !gps.isStale && !gps.rejectedJump && gps.location != null;
    return Scaffold(
      appBar: AppBar(title: const Text('GPS 即時診斷')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                HudCard(
                  title: app.isDemoMode
                      ? 'Demo 模擬定位'
                      : gps.rejectedJump
                      ? '跳點確認中'
                      : valid
                      ? gps.source.labelZh
                      : '等待有效定位',
                  icon: Icons.my_location_rounded,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        gps.rejectedJump
                            ? gps.qualityDetail
                            : valid
                            ? gps.switchReason
                            : '目前沒有可採用的定位',
                      ),
                      HudKvRow(
                        label: '採用速度',
                        value: valid ? speed(gps.speedKmh) : '—',
                      ),
                      if (helmetOk && phoneOk && !gps.rejectedJump)
                        HudKvRow(
                          label: '兩來源相距',
                          value: GeoUtils.formatDistance(
                            GeoUtils.distanceMeters(
                              GeoPoint(t.latitude!, t.longitude!),
                              phone.location,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                HudCard(
                  title: app.isDemoMode ? '模擬安全帽' : '安全帽 NEO-6M',
                  icon: Icons.satellite_alt,
                  child: Column(
                    children: [
                      HudKvRow(
                        label: '訊號',
                        value: t == null
                            ? '未收到資料'
                            : !app.isDemoMode && app.ble.isDataStale
                            ? '遙測逾時'
                            : hd,
                      ),
                      if (helmetOk)
                        HudKvRow(label: '定位衛星', value: '${t.satsUsed} 顆'),
                      HudKvRow(label: '遙測更新', value: age(t?.receivedAt)),
                      HudKvRow(
                        label: '速度',
                        value: helmetOk && t.gpsSpeedValid
                            ? speed(t.speedKmh)
                            : '—',
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                HudCard(
                  title: isMacOSPlatform ? 'Mac 定位' : '手機定位',
                  icon: Icons.location_on_outlined,
                  child: Column(
                    children: [
                      HudKvRow(
                        label: '訊號',
                        value: phone == null
                            ? '未收到資料'
                            : oldPhone
                            ? '定位已過期'
                            : pd,
                      ),
                      if (phone != null &&
                          phone.accuracyMeters.isFinite &&
                          phone.accuracyMeters >= 0)
                        HudKvRow(
                          label: '水平精度',
                          value:
                              '±${phone.accuracyMeters.toStringAsFixed(1)} m',
                        ),
                      HudKvRow(label: '定位時間', value: age(phone?.timestamp)),
                      HudKvRow(
                        label: '速度',
                        value: phoneOk ? speed(phone.speedKmh) : '—',
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (!app.isDemoMode)
                  DropdownButtonFormField<GpsSourcePreference>(
                    key: ValueKey(app.settings.gpsSourcePreference),
                    initialValue: app.settings.gpsSourcePreference,
                    decoration: const InputDecoration(labelText: '定位偏好'),
                    isExpanded: true,
                    items: [
                      for (final pref in GpsSourcePreference.values)
                        DropdownMenuItem(
                          value: pref,
                          child: Text(pref.labelZh),
                        ),
                    ],
                    onChanged: (v) async {
                      if (v == null) return;
                      await ctrl.setGpsSourcePreference(v);
                      if (mounted) setState(() {});
                    },
                  ),
                const SizedBox(height: 12),
                Text(
                  '只讀取現有資料，不額外啟動定位。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
