import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/theme/app_theme.dart';

/// MPU6050 機車傾斜水平儀（Roll / Pitch 即時視覺化）
class AttitudeHorizonWidget extends StatelessWidget {
  final double? rollDeg;
  final double? pitchDeg;
  final int thresholdDeg;
  final bool imuValid;

  const AttitudeHorizonWidget({
    super.key,
    required this.rollDeg,
    required this.pitchDeg,
    required this.thresholdDeg,
    required this.imuValid,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final roll = imuValid ? (rollDeg ?? 0.0) : 0.0;
    final pitch = imuValid ? (pitchDeg ?? 0.0) : 0.0;
    final danger =
        imuValid && (roll.abs() >= thresholdDeg || pitch.abs() >= thresholdDeg);
    final accent = !imuValid
        ? scheme.onSurfaceVariant
        : (danger ? context.hudColors.danger : context.hudColors.info);

    return Row(
      children: [
        SizedBox(
          width: 78,
          height: 78,
          child: CustomPaint(
            painter: _HorizonPainter(
              rollDeg: roll,
              pitchDeg: pitch,
              accent: accent,
              background: scheme.surfaceContainerHighest,
              reticle: scheme.onSurface,
              imuValid: imuValid,
            ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                imuValid ? 'MPU6050 姿態監控' : 'MPU6050 未偵測',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  _angleBox(
                    context,
                    'Roll 側傾',
                    imuValid ? '${roll.toStringAsFixed(1)}°' : '--',
                    danger,
                  ),
                  const SizedBox(width: 10),
                  _angleBox(
                    context,
                    'Pitch 俯仰',
                    imuValid ? '${pitch.toStringAsFixed(1)}°' : '--',
                    danger,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '傾倒門檻 ±$thresholdDeg°',
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).hintColor,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _angleBox(
    BuildContext context,
    String label,
    String value,
    bool danger,
  ) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: (danger ? context.hudColors.danger : context.hudColors.info)
              .withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                color: Theme.of(context).hintColor,
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: danger
                      ? context.hudColors.danger
                      : Theme.of(context).colorScheme.onSurface,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HorizonPainter extends CustomPainter {
  final double rollDeg;
  final double pitchDeg;
  final Color accent;
  final Color background;
  final Color reticle;
  final bool imuValid;

  _HorizonPainter({
    required this.rollDeg,
    required this.pitchDeg,
    required this.accent,
    required this.background,
    required this.reticle,
    required this.imuValid,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide / 2 - 2;

    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(center: center, radius: radius)),
    );

    canvas.drawCircle(center, radius, Paint()..color = background);

    if (imuValid) {
      canvas.translate(center.dx, center.dy);
      canvas.rotate(-rollDeg * math.pi / 180.0);
      final pitchShift = (pitchDeg.clamp(-45.0, 45.0) / 45.0) * (radius * 0.5);
      canvas.drawRect(
        Rect.fromLTRB(-radius * 1.5, pitchShift, radius * 1.5, radius * 1.5),
        Paint()..color = accent.withValues(alpha: 0.24),
      );
      canvas.drawLine(
        Offset(-radius, pitchShift),
        Offset(radius, pitchShift),
        Paint()
          ..color = accent
          ..strokeWidth = 2.0,
      );
    }
    canvas.restore();

    // 外環與中心準星
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = accent.withValues(alpha: 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    canvas.drawLine(
      Offset(center.dx - 10, center.dy),
      Offset(center.dx + 10, center.dy),
      Paint()
        ..color = reticle
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _HorizonPainter oldDelegate) =>
      oldDelegate.rollDeg != rollDeg ||
      oldDelegate.pitchDeg != pitchDeg ||
      oldDelegate.accent != accent ||
      oldDelegate.background != background ||
      oldDelegate.reticle != reticle ||
      oldDelegate.imuValid != imuValid;
}
