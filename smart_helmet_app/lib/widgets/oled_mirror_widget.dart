import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../core/theme/app_theme.dart';
import '../models/helmet_telemetry.dart';
import '../models/oled_frame.dart';

/// 128×64 實體 SSD1306 OLED 即時鏡像元件
/// 直接渲染 ESP32-S3 透過 BLE f65015a4 傳來的單一資料來源 `OledMirrorFrame`，
/// 包含 2:1 實體比例、點陣發光質感、反白警示列、大字速度與完全一致的導航向量箭頭。
class OledMirrorWidget extends StatefulWidget {
  final OledMirrorFrame? frame;
  final bool isConnected;
  final bool isDataStale;
  final bool isDemo;

  const OledMirrorWidget({
    super.key,
    required this.frame,
    required this.isConnected,
    required this.isDataStale,
    required this.isDemo,
  });

  @override
  State<OledMirrorWidget> createState() => _OledMirrorWidgetState();
}

class _OledMirrorWidgetState extends State<OledMirrorWidget> {
  Timer? _expiry;
  bool _expired = false;
  OledMirrorFrame? get frame => widget.frame;
  bool get isDemo => widget.isDemo;
  bool get isConnected => widget.isConnected;
  bool get isDataStale => !isDemo && (widget.isDataStale || _expired);

  @override
  void initState() {
    super.initState();
    _armExpiry();
  }

  @override
  void didUpdateWidget(OledMirrorWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.frame != frame ||
        oldWidget.isDemo != isDemo ||
        oldWidget.isConnected != isConnected) {
      _armExpiry();
    }
  }

  void _armExpiry() {
    _expiry?.cancel();
    _expired = false;
    final f = frame;
    if (f == null || isDemo || !isConnected) return;
    final remaining = f.receivedAt
        .add(Duration(milliseconds: f.ttlMs + 1))
        .difference(DateTime.now());
    _expired = remaining <= Duration.zero;
    if (!_expired) {
      _expiry = Timer(remaining, () => setState(() => _expired = true));
    }
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.hudColors;
    final tsText = frame != null
        ? DateFormat('HH:mm:ss.S').format(frame!.receivedAt)
        : '--:--:--';

    return Container(
      decoration: BoxDecoration(
        color: theme.brightness == Brightness.dark
            ? AppColors.oledBezel
            : theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDataStale
              ? colors.danger.withValues(alpha: 0.7)
              : colors.info.withValues(alpha: 0.35),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: colors.info.withValues(alpha: 0.08),
            blurRadius: 18,
            spreadRadius: 1,
          ),
        ],
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.monitor, size: 15, color: colors.info),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'OLED 128×64 即時鏡像',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.colorScheme.onSurface,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              if (isDemo)
                Flexible(flex: 0, child: _miniTag('DEMO 模擬', colors.warning))
              else if (!isConnected)
                Flexible(flex: 0, child: _miniTag('未連線', colors.danger))
              else if (isDataStale)
                Flexible(flex: 0, child: _miniTag('訊號逾時', colors.danger))
              else if (frame != null)
                Flexible(
                  flex: 0,
                  child: _miniTag(frame!.mode.labelZh, colors.success),
                ),
            ],
          ),
          const SizedBox(height: 10),
          AspectRatio(
            aspectRatio: 2.0, // 實體 128 x 64 精確 2:1 比例
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Container(
                color: AppColors.oledScreenBg,
                child: _buildScreenContent(),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  frame != null
                      ? 'v${frame!.protocolVersion} · 亮度 ${((frame!.contrast / 255) * 100).round()}% · #${frame!.seq}'
                      : '等待實體 OLED 同步幀',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                flex: 0,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 112),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      '更新 $tsText',
                      maxLines: 1,
                      style: TextStyle(
                        color: isDataStale
                            ? colors.danger
                            : theme.colorScheme.onSurfaceVariant,
                        fontSize: 11,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildScreenContent() {
    if (!isConnected && !isDemo) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bluetooth_disabled, color: Colors.white38, size: 28),
            SizedBox(height: 6),
            Text(
              '等待 OLED 同步',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white54,
                fontSize: 11,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
      );
    }

    if (frame == null || isDataStale) {
      return Center(
        child: Text(
          isDataStale ? '等待新畫面' : '等待 OLED 同步',
          style: const TextStyle(
            color: AppColors.oledPixelCyan,
            fontSize: 12,
            fontFamily: 'monospace',
            letterSpacing: 1.0,
          ),
        ),
      );
    }

    final f = frame!;
    if (f.blanked || f.mode == OledFrameMode.sleep) {
      return Center(
        child: Text(
          'OLED 省電中',
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.28),
            fontSize: 11,
            fontFamily: 'monospace',
          ),
        ),
      );
    }

    // 依 SSD1306 對比度設定模擬視覺亮度（最低維持 0.35 確保可讀）
    final brightnessOpacity = (0.35 + (f.contrast / 255.0) * 0.65).clamp(
      0.35,
      1.0,
    );

    return Opacity(
      opacity: brightnessOpacity,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return CustomPaint(
            size: Size(constraints.maxWidth, constraints.maxHeight),
            painter: _Oled128x64Painter(frame: f),
          );
        },
      ),
    );
  }

  Widget _miniTag(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.6), width: 0.8),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// 精確對照 ESP32 `drawOledFrame()` 與 `drawNavArrowIcon()` 的 128×64 座標系繪製器
class _Oled128x64Painter extends CustomPainter {
  final OledMirrorFrame frame;

  _Oled128x64Painter({required this.frame});

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 128.0;
    final sy = size.height / 64.0;

    // 細微 OLED 掃描線網格質感
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.035)
      ..strokeWidth = 0.5;
    for (double y = 0; y < size.height; y += sy * 2) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final fgColor =
        (frame.mode == OledFrameMode.alarm ||
            frame.mode == OledFrameMode.countdown ||
            frame.mode == OledFrameMode.navExpired)
        ? AppColors.oledPixelYellow
        : AppColors.oledPixelCyan;
    final fillPaint = Paint()..color = fgColor;

    void drawText(
      String text,
      double x,
      double y, {
      double textSize = 1.0,
      Color? color,
      bool bold = false,
    }) {
      if (text.isEmpty) return;
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: color ?? fgColor,
            fontFamily: 'monospace',
            fontSize: 7.4 * textSize * sy,
            height: 1.0,
            fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
            letterSpacing: 0.2 * sx,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      tp.paint(canvas, Offset(x * sx, y * sy));
    }

    if (frame.mode == OledFrameMode.countdown ||
        frame.mode == OledFrameMode.alarm ||
        frame.mode == OledFrameMode.calibrating) {
      canvas.drawRect(Rect.fromLTWH(0, 0, 128 * sx, 11 * sy), fillPaint);
      drawText(frame.lines[0], 4, 2, color: AppColors.oledScreenBg, bold: true);
      drawText(frame.heroText, 4, 14, textSize: 2.0, bold: true);
      if (frame.heroUnit.isNotEmpty) {
        drawText(frame.heroUnit, 82, 20);
      }
      drawText(frame.lines[2], 0, 33);
      drawText(frame.lines[3], 0, 44);
      drawText(frame.lines[5], 0, 55);
      return;
    }

    if (frame.mode == OledFrameMode.navExpired) {
      canvas.drawRect(Rect.fromLTWH(0, 0, 128 * sx, 11 * sy), fillPaint);
      drawText(frame.lines[0], 4, 2, color: AppColors.oledScreenBg, bold: true);
      drawText(frame.lines[1], 0, 15, bold: true);
      drawText(frame.lines[2], 0, 28);
      drawText(frame.lines[3], 0, 40);
      canvas.drawLine(
        Offset(0, 51 * sy),
        Offset(128 * sx, 51 * sy),
        Paint()
          ..color = fgColor.withValues(alpha: 0.7)
          ..strokeWidth = 1.0 * sy,
      );
      drawText(frame.lines[5], 0, 55);
      return;
    }

    if (frame.mode == OledFrameMode.navigation) {
      _drawNavArrow(canvas, sx, sy, 2, 4, frame.navIcon, fgColor);
      canvas.drawLine(
        Offset(40 * sx, 0),
        Offset(40 * sx, 50 * sy),
        Paint()
          ..color = fgColor.withValues(alpha: 0.7)
          ..strokeWidth = 1.0 * sx,
      );
      drawText(frame.lines[0], 44, 0, bold: true);
      drawText(frame.heroText, 44, 13, textSize: 1.85, bold: true);
      drawText(
        frame.lines[2].length > 14
            ? frame.lines[2].substring(0, 14)
            : frame.lines[2],
        44,
        30,
      );
      drawText(
        frame.lines[3].length > 14
            ? frame.lines[3].substring(0, 14)
            : frame.lines[3],
        44,
        41,
      );
      canvas.drawLine(
        Offset(0, 52 * sy),
        Offset(128 * sx, 52 * sy),
        Paint()
          ..color = fgColor.withValues(alpha: 0.7)
          ..strokeWidth = 1.0 * sy,
      );
      drawText(frame.lines[5], 0, 55);
      return;
    }

    if (frame.mode.usesLargeText) {
      drawText(frame.lines[0], 0, 0);
      drawText(frame.heroText, 0, 14, textSize: 3.0, bold: true);
      drawText(frame.heroUnit, 92, 27);
      drawText(frame.lines[4], 0, 44);
      drawText(frame.lines[5], 0, 55);
      return;
    }

    // 標準 6 行 HUD 或 WAIT_RECOVERY
    const yPos = [0.0, 11.0, 22.0, 33.0, 44.0, 55.0];
    for (int i = 0; i < frame.lines.length && i < 6; i++) {
      drawText(frame.lines[i], 0, yPos[i]);
    }
  }

  void _drawNavArrow(
    Canvas canvas,
    double sx,
    double sy,
    double x0,
    double y0,
    NavManeuver maneuver,
    Color color,
  ) {
    final p = Paint()..color = color;
    final bgP = Paint()..color = AppColors.oledScreenBg;
    final cx = x0 + 17;
    final cy = y0 + 17;

    Rect r(double x, double y, double w, double h) =>
        Rect.fromLTWH(x * sx, y * sy, w * sx, h * sy);

    Path tri(double x1, double y1, double x2, double y2, double x3, double y3) {
      return Path()
        ..moveTo(x1 * sx, y1 * sy)
        ..lineTo(x2 * sx, y2 * sy)
        ..lineTo(x3 * sx, y3 * sy)
        ..close();
    }

    switch (maneuver) {
      case NavManeuver.left:
        canvas.drawRect(r(cx + 3, y0 + 12, 5, 20), p);
        canvas.drawRect(r(x0 + 10, y0 + 12, cx - x0 - 2, 5), p);
        canvas.drawPath(
          tri(x0 + 2, y0 + 14, x0 + 12, y0 + 5, x0 + 12, y0 + 23),
          p,
        );
        break;
      case NavManeuver.right:
        canvas.drawRect(r(cx - 8, y0 + 12, 5, 20), p);
        canvas.drawRect(r(cx - 8, y0 + 12, (x0 + 24) - (cx - 8), 5), p);
        canvas.drawPath(
          tri(x0 + 32, y0 + 14, x0 + 22, y0 + 5, x0 + 22, y0 + 23),
          p,
        );
        break;
      case NavManeuver.slightLeft:
        canvas.drawRect(r(cx + 2, cy, 5, 14), p);
        canvas.drawLine(
          Offset((cx + 4) * sx, (cy + 1) * sy),
          Offset((x0 + 11) * sx, (y0 + 10) * sy),
          Paint()
            ..color = color
            ..strokeWidth = 5 * sx
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawPath(
          tri(x0 + 5, y0 + 4, x0 + 18, y0 + 6, x0 + 8, y0 + 17),
          p,
        );
        break;
      case NavManeuver.slightRight:
        canvas.drawRect(r(cx - 7, cy, 5, 14), p);
        canvas.drawLine(
          Offset((cx - 4) * sx, (cy + 1) * sy),
          Offset((x0 + 23) * sx, (y0 + 10) * sy),
          Paint()
            ..color = color
            ..strokeWidth = 5 * sx
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawPath(
          tri(x0 + 29, y0 + 4, x0 + 16, y0 + 6, x0 + 26, y0 + 17),
          p,
        );
        break;
      case NavManeuver.uTurn:
        canvas.drawRect(r(x0 + 23, y0 + 8, 5, 24), p);
        canvas.drawRect(r(x0 + 8, y0 + 5, 20, 5), p);
        canvas.drawRect(r(x0 + 8, y0 + 8, 5, 13), p);
        canvas.drawPath(
          tri(x0 + 10, y0 + 29, x0 + 2, y0 + 19, x0 + 18, y0 + 19),
          p,
        );
        break;
      case NavManeuver.arrive:
        canvas.drawCircle(Offset(cx * sx, (y0 + 12) * sy), 9 * sx, p);
        canvas.drawCircle(Offset(cx * sx, (y0 + 12) * sy), 4 * sx, bgP);
        canvas.drawPath(tri(cx - 8, y0 + 16, cx + 8, y0 + 16, cx, y0 + 31), p);
        break;
      case NavManeuver.straight:
      case NavManeuver.none:
        canvas.drawRect(r(cx - 3, y0 + 12, 6, 20), p);
        canvas.drawPath(tri(cx, y0 + 2, cx - 10, y0 + 14, cx + 10, y0 + 14), p);
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _Oled128x64Painter oldDelegate) =>
      oldDelegate.frame != frame;
}

/// 歷史畫面不訂閱 BLE、不觸發即時畫面的逾時計時器。
class RecordedOled extends StatelessWidget {
  const RecordedOled(this.frame,{super.key});
  final OledMirrorFrame frame;
  @override
  Widget build(BuildContext context)=>ClipRRect(
    borderRadius:BorderRadius.circular(10),
    child:ColoredBox(color:Colors.black,child:AspectRatio(
      aspectRatio:2,child:frame.blanked?const Center(child:Text('當時已熄屏',style:TextStyle(color:Colors.white70))):CustomPaint(painter:_Oled128x64Painter(frame:frame)),
    )),
  );
}
