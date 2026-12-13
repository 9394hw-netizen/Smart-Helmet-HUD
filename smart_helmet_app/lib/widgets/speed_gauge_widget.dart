import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/theme/app_theme.dart';

/// 高質感車載數位速度圓環儀表（已優化弧底開口間距與大字體縮放防重疊）
class SpeedGaugeWidget extends StatelessWidget {
  final double? speedKmh;
  final bool gpsFix;
  final bool isStale;
  final String subtitle;
  final double maxScaleKmh;

  const SpeedGaugeWidget({
    super.key,
    required this.speedKmh,
    required this.gpsFix,
    required this.isStale,
    required this.subtitle,
    this.maxScaleKmh = 120.0,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = context.hudColors;
    final hasSpeed =
        speedKmh != null &&
        speedKmh!.isFinite &&
        speedKmh! >= 0 &&
        gpsFix &&
        !isStale;
    final ratio = hasSpeed ? (speedKmh! / maxScaleKmh).clamp(0.0, 1.0) : 0.0;
    final accent = isStale
        ? colors.danger
        : hasSpeed
        ? colors.info
        : scheme.onSurfaceVariant;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 212,
          height: 192,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned(
                top: 2,
                child: CustomPaint(
                  size: const Size(204, 204),
                  painter: _SpeedArcPainter(
                    progress: ratio,
                    activeColor: accent,
                    trackColor: scheme.outlineVariant.withValues(alpha: 0.72),
                    colors: colors,
                    surfaceColor: scheme.surface,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: SizedBox(
                  width: 144,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          hasSpeed ? speedKmh!.toStringAsFixed(1) : '--.-',
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 54,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -1.8,
                            height: 1.0,
                            color: hasSpeed
                                ? scheme.onSurface
                                : scheme.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'km/h',
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: accent,
                          letterSpacing: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        // 將定位與品質副標移至弧底外緣，徹底避免壓到圓環兩端或在大字體下重疊
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(AppRadii.pill),
            border: Border.all(color: accent.withValues(alpha: 0.24)),
          ),
          child: Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: hasSpeed ? accent : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class _SpeedArcPainter extends CustomPainter {
  final double progress;
  final Color activeColor;
  final Color trackColor;
  final HudPalette colors;
  final Color surfaceColor;

  _SpeedArcPainter({
    required this.progress,
    required this.activeColor,
    required this.trackColor,
    required this.colors,
    required this.surfaceColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.shortestSide / 2) - 14;
    const startAngle = 140 * math.pi / 180;
    const sweepTotal = 260 * math.pi / 180;

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      startAngle,
      sweepTotal,
      false,
      trackPaint,
    );

    // 繪製內側細緻刻度線
    for (int i = 0; i <= 12; i++) {
      final major = i % 3 == 0;
      final ang = startAngle + (sweepTotal * i / 12);
      final tickPaint = Paint()
        ..color = trackColor.withValues(alpha: major ? 1.0 : 0.65)
        ..strokeWidth = major ? 1.8 : 1.2
        ..strokeCap = StrokeCap.round;
      final outer =
          center + Offset(math.cos(ang), math.sin(ang)) * (radius - 11);
      final inner =
          center +
          Offset(math.cos(ang), math.sin(ang)) * (radius - (major ? 19 : 15));
      canvas.drawLine(inner, outer, tickPaint);
    }

    if (progress > 0.005) {
      final sweep = sweepTotal * progress;
      final gradientColors = [colors.heroStart, colors.heroEnd];

      // 柔和流光外暈
      final glowPaint = Paint()
        ..shader = SweepGradient(
          startAngle: startAngle,
          endAngle: startAngle + sweepTotal,
          colors: gradientColors
              .map((c) => c.withValues(alpha: 0.24))
              .toList(),
        ).createShader(Rect.fromCircle(center: center, radius: radius))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 20
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweep,
        false,
        glowPaint,
      );

      final activePaint = Paint()
        ..shader = SweepGradient(
          startAngle: startAngle,
          endAngle: startAngle + sweepTotal,
          colors: gradientColors,
        ).createShader(Rect.fromCircle(center: center, radius: radius))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 12.5
        ..strokeCap = StrokeCap.round;

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweep,
        false,
        activePaint,
      );

      // 進度前端精緻雙層指示點
      final endAngle = startAngle + sweep;
      final dotCenter =
          center + Offset(math.cos(endAngle), math.sin(endAngle)) * radius;
      canvas.drawCircle(dotCenter, 5.2, Paint()..color = surfaceColor);
      canvas.drawCircle(dotCenter, 2.8, Paint()..color = activeColor);
    }
  }

  @override
  bool shouldRepaint(covariant _SpeedArcPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.colors != colors ||
      oldDelegate.surfaceColor != surfaceColor;
}
