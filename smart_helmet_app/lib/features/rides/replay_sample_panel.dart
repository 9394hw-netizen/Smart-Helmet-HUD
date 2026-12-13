import 'package:material_ui/material_ui.dart';

import '../../models/ride_fix.dart';
import '../../widgets/oled_mirror_widget.dart';

String elapsedLabel(int ms) {
  final parts = Duration(milliseconds: ms).toString().split('.');
  return parts.first;
}

class ReplaySamplePanel extends StatelessWidget {
  final RideFix fix;
  const ReplaySamplePanel(this.fix, {super.key});
  @override
  Widget build(BuildContext context) {
    final f = fix.frame;
    final theme = Theme.of(context);
    String fmt(double? v, String unit, [int decimals = 1]) =>
        v == null ? '—' : '${v.toStringAsFixed(decimals)}$unit';
    final source = switch (fix.source) {
      'phoneFallback' => '裝置定位',
      'helmetNeo6m' => '安全帽 GPS',
      'demoSimulated' => 'Demo',
      _ => '來源未知',
    };
    return Column(
      children: [
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 6,
          children: [
            Text('騎乘 ${elapsedLabel(fix.elapsedMs)}'),
            Text(source),
            if (fix.alarm != null) Text(fix.alarm!.labelZh),
          ],
        ),
        const SizedBox(height: 10),
        DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  children: [
                    for (final entry in [
                      ('速度', fmt(fix.speed, ' km/h')),
                      ('左右傾角', fmt(fix.roll, '°')),
                      ('俯仰角', fmt(fix.pitch, '°')),
                    ])
                      Expanded(
                        child: Column(
                          children: [
                            Text(entry.$1, style: theme.textTheme.labelMedium),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                entry.$2,
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const Divider(),
                Wrap(
                  spacing: 12,
                  children: [
                    Text('X ${fmt(fix.ax, " g", 2)}'),
                    Text('Y ${fmt(fix.ay, " g", 2)}'),
                    Text('Z ${fmt(fix.az, " g", 2)}'),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        if (f == null)
          const Text('此點無 OLED 畫面')
        else ...[
          Text(
            'OLED ${f.synthesizedFromV2 ? "遙測重建" : "畫面紀錄"} · ${f.mode.labelZh}',
            style: theme.textTheme.labelMedium,
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 328),
            child: RecordedOled(f),
          ),
        ],
      ],
    );
  }
}
