import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import '../../providers/cross_device_sync_provider.dart';
import '../../providers/helmet_app_provider.dart';
import '../../providers/routing_provider.dart';
import '../../services/sync/cross_device_sync_service.dart';
import '../../services/sync/sync_protocol.dart';
import '../../widgets/desktop_layout.dart';
import '../../widgets/status_badges.dart';

/// 跨裝置即時連動中心（iOS ↔ Android ↔ macOS）
/// 支援同 Wi-Fi／熱點自動探索直連、手動 IP 直連與選填遠端中繼伺服器，
/// 提供導航接力、即時安全帽遙測與警報連動、以及騎乘紀錄／停車位／設定雙向增量同步。
class DeviceSyncPage extends ConsumerStatefulWidget {
  const DeviceSyncPage({super.key});

  @override
  ConsumerState<DeviceSyncPage> createState() => _DeviceSyncPageState();
}

class _DeviceSyncPageState extends ConsumerState<DeviceSyncPage> {
  final _nameCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  final _relayCtrl = TextEditingController();
  final _manualPeerCtrl = TextEditingController();
  bool _loadedFields = false;
  bool _connectingManual = false;
  bool _syncingNow = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _codeCtrl.dispose();
    _relayCtrl.dispose();
    _manualPeerCtrl.dispose();
    super.dispose();
  }

  void _syncControllersIfNeeded(CrossDeviceSyncState sync) {
    if (_loadedFields || !sync.initialized) return;
    _loadedFields = true;
    _nameCtrl.text = sync.deviceName;
    _codeCtrl.text = sync.groupCode;
    _relayCtrl.text = sync.relayUrl;
    _manualPeerCtrl.text = sync.lastManualPeer;
  }

  IconData _platformIcon(String platform) => switch (platform) {
    'ios' => Icons.phone_iphone_rounded,
    'android' => Icons.phone_android_rounded,
    'macos' => Icons.laptop_mac_rounded,
    _ => Icons.devices_other_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(crossDeviceSyncProvider);
    final syncCtrl = ref.read(crossDeviceSyncProvider.notifier);
    final hasActiveRoute = ref.watch(
      helmetAppProvider.select((state) => state.navigation.activeRoute != null),
    );
    final hasSelectedPlace = ref.watch(
      routingProvider.select((state) => state.selectedPlace != null),
    );
    _syncControllersIfNeeded(sync);

    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    final hasLocalNavTarget = hasActiveRoute || hasSelectedPlace;

    final statusColor = !sync.enabled
        ? scheme.onSurfaceVariant
        : sync.urgentAlarmPeer != null
        ? colors.danger
        : sync.hasPeers
        ? colors.success
        : colors.info;

    final leftColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. 總開關與配對碼卡
        HudCard(
          title: '跨裝置即時連動',
          subtitle: 'iOS、Android、macOS 輸入相同配對碼即可自動互連。',
          icon: Icons.devices_rounded,
          iconColor: statusColor,
          trailing: StatusPill(
            icon: sync.hasPeers
                ? Icons.link_rounded
                : sync.enabled
                ? Icons.wifi_tethering_rounded
                : Icons.link_off_rounded,
            label: sync.statusLabelZh,
            color: statusColor,
            filled: sync.urgentAlarmPeer != null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('啟用跨裝置連動'),
                subtitle: const Text('同 Wi-Fi 或手機熱點下自動互連；填入中繼網址後可跨 4G/5G 同步。'),
                value: sync.enabled,
                onChanged: (v) => unawaited(syncCtrl.setEnabled(v)),
              ),
              const Divider(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: colors.info.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(AppRadii.inner),
                  border: Border.all(
                    color: colors.info.withValues(alpha: 0.28),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          '群組配對碼',
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: sync.groupCode.isEmpty
                              ? null
                              : () async {
                                  await Clipboard.setData(
                                    ClipboardData(text: sync.groupCode),
                                  );
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          '已複製配對碼 ${sync.groupCode}',
                                        ),
                                      ),
                                    );
                                  }
                                },
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          icon: const Icon(Icons.copy_rounded, size: 15),
                          label: const Text('複製'),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            await syncCtrl.regenerateGroupCode();
                            if (mounted) {
                              _codeCtrl.text = ref
                                  .read(crossDeviceSyncProvider)
                                  .groupCode;
                            }
                          },
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          icon: const Icon(Icons.refresh_rounded, size: 15),
                          label: const Text('換一組'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      sync.groupCode.isEmpty ? '------' : sync.groupCode,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 6,
                        color: colors.info,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: '本機裝置名稱',
                  hintText: '例如：MacBook Pro / 我的 iPhone',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _codeCtrl,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: '加入或變更群組配對碼（至少 4 碼英數）',
                  hintText: '在 iOS / Android / macOS 輸入相同配對碼',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () async {
                  FocusScope.of(context).unfocus();
                  final normalized = SyncProtocol.normalizeGroupCode(
                    _codeCtrl.text,
                  );
                  if (normalized.length < 4) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('配對碼至少需 4 碼英數')),
                    );
                    return;
                  }
                  _codeCtrl.text = normalized;
                  await syncCtrl.updateConfig(
                    deviceName: _nameCtrl.text,
                    groupCode: normalized,
                    relayUrl: _relayCtrl.text,
                  );
                  if (!sync.enabled) {
                    await syncCtrl.setEnabled(true);
                  }
                  if (context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(const SnackBar(content: Text('已套用跨裝置連動設定')));
                  }
                },
                style: FilledButton.styleFrom(
                  backgroundColor: colors.info,
                  foregroundColor: colors.onInfo,
                ),
                icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
                label: const Text('套用設定並重新配對'),
              ),
              if (sync.running && sync.wsPort != null) ...[
                const SizedBox(height: 12),
                Text(
                  sync.localAddresses.isEmpty
                      ? '本機區網服務埠：${sync.wsPort}'
                      : '本機區網位址（點擊複製）：',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
                if (sync.localAddresses.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: sync.localAddresses.map((ip) {
                      final endpoint = '$ip:${sync.wsPort}';
                      return ActionChip(
                        avatar: const Icon(Icons.lan_outlined, size: 15),
                        label: Text(
                          endpoint,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: endpoint),
                          );
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('已複製區網位址 $endpoint')),
                            );
                          }
                        },
                      );
                    }).toList(),
                  ),
                ],
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.cardGap),

        // 2. 手動直連與遠端中繼設定
        HudDisclosure(
          title: '手動直連與遠端中繼（跨網路）',
          summary: sync.relayUrl.isEmpty
              ? '目前純區網直連（未設定外部中繼）'
              : sync.relayState.labelZh,
          icon: Icons.cloud_sync_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '若公司 Wi-Fi 或熱點封鎖自動探索，可直接輸入另一台裝置的區網位址直連：',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _manualPeerCtrl,
                      decoration: const InputDecoration(
                        labelText: '對方區網位址 (IP:Port)',
                        hintText: '例如：192.168.1.25:45821',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: _connectingManual
                        ? null
                        : () async {
                            FocusScope.of(context).unfocus();
                            setState(() => _connectingManual = true);
                            try {
                              await syncCtrl.connectManualPeer(
                                _manualPeerCtrl.text,
                              );
                            } finally {
                              if (mounted) {
                                setState(() => _connectingManual = false);
                              }
                            }
                          },
                    child: Text(_connectingManual ? '連線中…' : '直連'),
                  ),
                ],
              ),
              const Divider(height: 22),
              Text(
                '遠端中繼伺服器（選填，出門 4G/5G 與家中 Mac 跨網路即時連動）：',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _relayCtrl,
                decoration: const InputDecoration(
                  labelText: '中繼 WebSocket 網址 (ws:// 或 wss://)',
                  hintText: '留空則僅使用區網直連；可自架 relay_server.dart',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      sync.relayError ?? '中繼狀態：${sync.relayState.labelZh}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: sync.relayState == RelayConnectionState.connected
                            ? colors.success
                            : sync.relayState == RelayConnectionState.error
                            ? colors.danger
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () async {
                      FocusScope.of(context).unfocus();
                      await syncCtrl.updateConfig(
                        deviceName: _nameCtrl.text,
                        groupCode: _codeCtrl.text,
                        relayUrl: _relayCtrl.text,
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已更新遠端中繼設定')),
                        );
                      }
                    },
                    child: const Text('儲存中繼'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );

    final rightColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 3. 連動快捷操作列
        HudCard(
          title: '即時連動與資料同步',
          subtitle: sync.lastSyncSummary ?? '自動雙向合併騎乘紀錄、停車位置、警報歷史、緊急聯絡人與偏好設定。',
          icon: Icons.sync_rounded,
          trailing: sync.lastSyncedAt != null
              ? Text(
                  DateFormat('HH:mm:ss').format(sync.lastSyncedAt!),
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                )
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: sync.hasPeers && !_syncingNow
                        ? () async {
                            setState(() => _syncingNow = true);
                            try {
                              await syncCtrl.triggerDataSyncNow();
                            } finally {
                              if (mounted) setState(() => _syncingNow = false);
                            }
                          }
                        : null,
                    icon: const Icon(Icons.sync_rounded, size: 17),
                    label: Text(_syncingNow ? '同步中…' : '立即雙向同步資料'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: sync.hasPeers && hasLocalNavTarget
                        ? () => syncCtrl.pushNavigationToPeers()
                        : null,
                    icon: const Icon(Icons.near_me_rounded, size: 17),
                    label: const Text('推送目前導航至全部裝置'),
                  ),
                  OutlinedButton.icon(
                    onPressed: sync.enabled
                        ? () => unawaited(syncCtrl.refreshDiscoveryNow())
                        : null,
                    icon: const Icon(Icons.radar_rounded, size: 17),
                    label: const Text('重新搜尋區網'),
                  ),
                  OutlinedButton.icon(
                    onPressed: sync.hasPeers
                        ? () => syncCtrl.sendRemotePing()
                        : null,
                    icon: const Icon(
                      Icons.notifications_active_outlined,
                      size: 17,
                    ),
                    label: const Text('連線測試'),
                  ),
                ],
              ),
              if (sync.enabled) ...[
                const SizedBox(height: 10),
                Text(
                  '省電策略：${sync.powerProfile.labelZh}（狀態有變化才推送，手機閒置退至背景自動暫停省電）',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.cardGap),

        // 4. 在線夥伴裝置清單
        HudCard(
          title: '已連動裝置（${sync.peerCount} 台在線）',
          icon: Icons.hub_outlined,
          child: sync.peers.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Column(
                    children: [
                      Icon(
                        sync.enabled
                            ? Icons.radar_rounded
                            : Icons.devices_other_rounded,
                        size: 36,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        sync.enabled
                            ? '正在尋找相同配對碼「${sync.groupCode}」的 iOS / Android / macOS 裝置…'
                            : '開啟上方「啟用跨裝置連動」並在其他裝置輸入相同配對碼即可自動互連。',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                )
              : Column(
                  children: [
                    for (int i = 0; i < sync.peers.length; i++) ...[
                      if (i > 0) const Divider(height: 20),
                      _buildPeerTile(
                        context,
                        sync.peers[i],
                        syncCtrl,
                        hasLocalNavTarget: hasLocalNavTarget,
                      ),
                    ],
                  ],
                ),
        ),
      ],
    );

    return Scaffold(
      appBar: AppBar(title: const Text('跨裝置連動')),
      body: DesktopPageContainer(
        maxWidth: 1080,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pageHorizontal,
            10,
            AppSpacing.pageHorizontal,
            32,
          ),
          children: [
            DesktopTwoColumn(
              breakpoint: 860,
              leftFlex: 10,
              rightFlex: 11,
              gap: AppSpacing.cardGap,
              left: leftColumn,
              right: rightColumn,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPeerTile(
    BuildContext context,
    SyncPeerSnapshot peer,
    CrossDeviceSyncController syncCtrl, {
    required bool hasLocalNavTarget,
  }) {
    final colors = context.hudColors;
    final scheme = Theme.of(context).colorScheme;
    final routingCtrl = ref.read(routingProvider.notifier);

    final bleSummary = peer.isDemoMode
        ? 'Demo 模式'
        : peer.bleConnected
        ? (peer.connectedHelmetCount >= 2
              ? '已連 ${peer.connectedHelmetCount} 台安全帽'
              : '${peer.primaryHelmetName ?? "安全帽"} 已連線')
        : '未連安全帽';

    final speedText = peer.speedKmh != null
        ? '${peer.speedKmh!.toStringAsFixed(0)} km/h'
        : '-- km/h';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: peer.isUrgentAlarm
            ? colors.danger.withValues(alpha: 0.08)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.inner),
        border: Border.all(
          color: peer.isUrgentAlarm ? colors.danger : scheme.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor:
                    (peer.isUrgentAlarm ? colors.danger : colors.info)
                        .withValues(alpha: 0.14),
                child: Icon(
                  _platformIcon(peer.platform),
                  size: 20,
                  color: peer.isUrgentAlarm ? colors.danger : colors.info,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      peer.deviceName,
                      style: Theme.of(context).textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    Text(
                      '${peer.platformLabel} · ${peer.transport.labelZh} · $bleSummary',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              StatusPill(
                icon: peer.isUrgentAlarm
                    ? Icons.warning_amber_rounded
                    : Icons.speed_rounded,
                label: peer.isUrgentAlarm
                    ? (peer.alarmState == HelmetAlarmState.countdown
                          ? '倒數 ${peer.alarmSecondsLeft}s'
                          : '警報中')
                    : speedText,
                color: peer.isUrgentAlarm ? colors.danger : colors.info,
                filled: peer.isUrgentAlarm,
              ),
            ],
          ),
          if (peer.isNavigating && peer.navDestinationName != null) ...[
            const SizedBox(height: 8),
            Text(
              '導航中：${peer.navDestinationName}'
              '${peer.navInstruction != null ? " · ${peer.navInstruction}" : ""}'
              '${peer.navDistanceMeters != null ? " (${GeoUtils.formatDistance(peer.navDistanceMeters!)})" : ""}',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colors.info, fontWeight: FontWeight.w700),
            ),
          ],
          if (peer.isRecordingRide) ...[
            const SizedBox(height: 4),
            Text(
              '騎乘錄製中 · ${GeoUtils.formatDistance(peer.rideDistanceMeters ?? 0)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (peer.isUrgentAlarm)
                FilledButton.icon(
                  onPressed: () => syncCtrl.sendRemoteDismissAlarm(
                    targetDeviceId: peer.deviceId,
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.danger,
                    foregroundColor: colors.onDanger,
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.notifications_off_rounded, size: 16),
                  label: const Text('遠端解除警報'),
                ),
              if (hasLocalNavTarget)
                OutlinedButton.icon(
                  onPressed: () => syncCtrl.pushNavigationToPeers(
                    targetDeviceId: peer.deviceId,
                  ),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.near_me_outlined, size: 15),
                  label: const Text('推送導航給它'),
                ),
              if (peer.isNavigating && peer.navDestination != null)
                OutlinedButton.icon(
                  onPressed: () {
                    final dest = peer.navDestination!;
                    unawaited(
                      routingCtrl.startInAppNavigation(
                        PlaceSearchResult(
                          placeId: 'peer_${peer.deviceId}_${dest.lat}',
                          name: peer.navDestinationName ?? '夥伴目的地',
                          address: '接手自 ${peer.deviceName}',
                          location: dest,
                          isDemo:
                              peer.isDemoMode &&
                              ref.read(helmetAppProvider).isDemoMode,
                          sourceLabel: '連動接手',
                        ),
                      ),
                    );
                    if (context.mounted) {
                      Navigator.of(context).pop();
                    }
                  },
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.call_received_rounded, size: 15),
                  label: const Text('本機接手導航'),
                ),
              TextButton.icon(
                onPressed: () => unawaited(
                  syncCtrl.triggerDataSyncNow(targetDeviceId: peer.deviceId),
                ),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.sync_rounded, size: 15),
                label: const Text('同步資料'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
