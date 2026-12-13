import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/ride_statistics.dart';
import '../../providers/helmet_app_provider.dart';
import '../../widgets/desktop_layout.dart';
import '../../widgets/status_badges.dart';

final _rideStatisticsProvider = FutureProvider.autoDispose
    .family<RideStatistics, ({int days, bool isDemo})>((ref, query) {
      final (start, end) = RideStatistics.range(DateTime.now(), query.days);
      return ref
          .watch(localDbServiceProvider)
          .getRideStatistics(start: start, end: end, isDemo: query.isDemo);
    });

class RideStatisticsPage extends ConsumerStatefulWidget {
  const RideStatisticsPage({super.key, required this.initialDemo});

  final bool initialDemo;

  @override
  ConsumerState<RideStatisticsPage> createState() => _RideStatisticsPageState();
}

class _RideStatisticsPageState extends ConsumerState<RideStatisticsPage> {
  int _days = 7;
  late bool _demo = widget.initialDemo;

  @override
  Widget build(BuildContext context) {
    final query = _rideStatisticsProvider((days: _days, isDemo: _demo));
    final stats = ref.watch(query);

    return Scaffold(
      appBar: AppBar(title: const Text('騎乘統計')),
      body: DesktopPageContainer(
        maxWidth: 920,
        child: RefreshIndicator(
        onRefresh: () => ref
            .refresh(query.future)
            .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pageHorizontal,
            10,
            AppSpacing.pageHorizontal,
            28,
          ),
          children: [
            HudCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: 7,
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('最近 7 天'),
                        ),
                      ),
                      ButtonSegment(
                        value: 30,
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('最近 30 天'),
                        ),
                      ),
                    ],
                    selected: {_days},
                    onSelectionChanged: (selection) =>
                        setState(() => _days = selection.first),
                  ),
                  const SizedBox(height: 10),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: false,
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('實體騎乘'),
                        ),
                      ),
                      ButtonSegment(
                        value: true,
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('模擬騎乘'),
                        ),
                      ),
                    ],
                    selected: {_demo},
                    onSelectionChanged: (selection) =>
                        setState(() => _demo = selection.first),
                  ),
                  const SizedBox(height: 8),
                  Text('依出發日期統計。', style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.cardGap),
            ...stats.when(
              data: (result) => _statisticsCards(result),
              loading: () => const [
                HudCard(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text('正在整理騎乘統計…'),
                      ],
                    ),
                  ),
                ),
              ],
              error: (_, _) => [
                HudEmptyState(
                  icon: Icons.error_outline_rounded,
                  iconColor: context.hudColors.danger,
                  title: '目前無法讀取騎乘紀錄',
                  detail: '請稍後再試一次，或返回紀錄頁重新整理。',
                  action: OutlinedButton.icon(
                    onPressed: () => ref.invalidate(query),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('重試'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      ),
    );
  }

  List<Widget> _statisticsCards(RideStatistics stats) {
    if (stats.rideCount == 0) {
      final emptyMessage = _demo ? '這段期間沒有已完成的模擬騎乘。' : '這段期間沒有已完成的實體騎乘。';
      return [
        HudEmptyState(
          icon: Icons.bar_chart_rounded,
          iconColor: _demo ? context.hudColors.warning : context.hudColors.info,
          title: emptyMessage,
          detail: '完成並儲存騎乘紀錄後，這裡會自動彙整里程與每日趨勢。',
        ),
      ];
    }

    final maxDistance = stats.activeDays.fold(
      0.0,
      (max, day) => math.max(max, day.distanceMeters),
    );
    final dateFormat = DateFormat('M/d');
    final accent = _demo ? context.hudColors.warning : context.hudColors.info;
    final totalTime = Duration(seconds: stats.durationSeconds);

    return [
      HudCard(
        icon: _demo ? Icons.science_outlined : Icons.route_outlined,
        iconColor: accent,
        title: _demo ? '模擬騎乘總覽' : '實體騎乘總覽',
        trailing: StatusPill(
          icon: _demo ? Icons.science_outlined : Icons.sensors,
          label: _demo ? '模擬' : '實體',
          color: accent,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('總里程', style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                GeoUtils.formatDistance(stats.distanceMeters),
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontSize: 32,
                  fontWeight: FontWeight.w900,
                  color: accent,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: HudMetricTile(
                    label: '完成趟數',
                    value: '${stats.rideCount} 趟',
                    accent: accent,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: HudMetricTile(
                    label: '累積時間',
                    value: GeoUtils.formatDuration(totalTime),
                    accent: accent,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${stats.rideCount} 趟 · ${GeoUtils.formatDuration(totalTime)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      const SizedBox(height: AppSpacing.cardGap),
      HudCard(
        icon: Icons.bar_chart_rounded,
        iconColor: accent,
        title: '每日里程',
        child: Column(
          children: [
            for (int i = 0; i < stats.activeDays.length; i++) ...[
              if (i > 0) const Divider(height: 16),
              _buildDayRow(
                context,
                dateText: dateFormat.format(stats.activeDays[i].day),
                distanceMeters: stats.activeDays[i].distanceMeters,
                maxDistance: maxDistance,
                rideCount: stats.activeDays[i].rideCount,
                durationSeconds: stats.activeDays[i].durationSeconds,
                accent: accent,
              ),
            ],
          ],
        ),
      ),
    ];
  }

  Widget _buildDayRow(
    BuildContext context, {
    required String dateText,
    required double distanceMeters,
    required double maxDistance,
    required int rideCount,
    required int durationSeconds,
    required Color accent,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                dateText,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const Spacer(),
              Text(
                GeoUtils.formatDistance(distanceMeters),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: accent,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ExcludeSemantics(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.pill),
              child: LinearProgressIndicator(
                value: maxDistance > 0 ? distanceMeters / maxDistance : 0,
                minHeight: 8,
                color: accent,
                backgroundColor: accent.withValues(alpha: 0.14),
              ),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '$rideCount 趟 · ${GeoUtils.formatDuration(Duration(seconds: durationSeconds))}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
