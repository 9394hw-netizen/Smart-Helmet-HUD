import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../providers/helmet_app_provider.dart';
import '../../widgets/desktop_layout.dart';
import '../../widgets/status_badges.dart';
import 'preflight_report.dart';

class PreflightPage extends ConsumerStatefulWidget {
  const PreflightPage({
    super.key,
    required this.onOpenSettings,
    required this.onOpenSafety,
  });

  final VoidCallback onOpenSettings;
  final VoidCallback onOpenSafety;

  @override
  ConsumerState<PreflightPage> createState() => _PreflightPageState();
}

class _PreflightPageState extends ConsumerState<PreflightPage> {
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
      if (ref.read(helmetAppProvider).appInForeground) setState(() {});
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (isDemo, connected) = ref.watch(
      helmetAppProvider.select((s) => (s.isDemoMode, s.isLiveConnected)),
    );
    final checks = inspectHelmet(ref.read(helmetAppProvider), DateTime.now());
    final colors = context.hudColors;

    final okCount = checks.where((c) => c.status == CheckStatus.observed).length;
    final attentionCount =
        checks.where((c) => c.status == CheckStatus.attention).length;
    final urgentCount =
        checks.where((c) => c.status == CheckStatus.urgent).length;
    final unavailableCount =
        checks.where((c) => c.status == CheckStatus.unavailable).length;

    return Scaffold(
      appBar: AppBar(title: const Text('出發前檢查')),
      body: DesktopPageContainer(
        maxWidth: 920,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pageHorizontal,
            8,
            AppSpacing.pageHorizontal,
            28,
          ),
          children: [
          HudCard(
            icon: isDemo ? Icons.science_outlined : Icons.fact_check_outlined,
            iconColor: urgentCount > 0
                ? colors.danger
                : (isDemo ? colors.warning : colors.info),
            borderColor: urgentCount > 0 ? colors.danger : null,
            title: isDemo ? 'Demo 模擬檢查' : '安全帽狀態',
            subtitle: isDemo ? '以下為 App 模擬讀值。' : '也請確認實體顯示、蜂鳴器和按鈕。',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    StatusPill(
                      icon: Icons.check_circle_outline,
                      label: '$okCount 項已回報',
                      color: colors.success,
                    ),
                    if (urgentCount > 0)
                      StatusPill(
                        icon: Icons.warning_amber_rounded,
                        label: '$urgentCount 項警報中',
                        color: colors.danger,
                        filled: true,
                      ),
                    if (attentionCount > 0)
                      StatusPill(
                        icon: Icons.info_outline,
                        label: '$attentionCount 項需檢查',
                        color: colors.warning,
                      ),
                    if (unavailableCount > 0)
                      StatusPill(
                        icon: Icons.schedule,
                        label: '$unavailableCount 項待確認',
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                  ],
                ),
                if (!connected) ...[
                  const SizedBox(height: 12),
                  FilledButton.tonalIcon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onOpenSettings();
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: Theme.of(
                        context,
                      ).colorScheme.primaryContainer,
                      foregroundColor: Theme.of(
                        context,
                      ).colorScheme.onPrimaryContainer,
                    ),
                    icon: const Icon(Icons.settings_bluetooth, size: 18),
                    label: const Text('前往裝置設定'),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),
          HudCard(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              children: [
                for (int i = 0; i < checks.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: 56, endIndent: 16),
                  _CheckRow(check: checks[i]),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.cardGap),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.of(context).pop();
              widget.onOpenSafety();
            },
            icon: const Icon(Icons.shield_outlined, size: 18),
            label: const Text('查看警報中心'),
          ),
        ],
      ),
      ),
    );
  }
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({required this.check});

  final HelmetCheck check;

  @override
  Widget build(BuildContext context) {
    final colors = context.hudColors;
    final (icon, color) = switch (check.status) {
      CheckStatus.observed => (Icons.check_circle_outline, colors.success),
      CheckStatus.attention => (Icons.info_outline, colors.warning),
      CheckStatus.unavailable => (
        Icons.schedule,
        Theme.of(context).colorScheme.onSurfaceVariant,
      ),
      CheckStatus.urgent => (Icons.warning_amber_rounded, colors.danger),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.11),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  check.title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  check.detail,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          StatusPill(
            icon: icon,
            label: check.status.label,
            color: color,
            filled: check.status == CheckStatus.urgent,
          ),
        ],
      ),
    );
  }
}
