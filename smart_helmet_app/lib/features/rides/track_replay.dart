import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/utils/geo_utils.dart';

/// 原始紀錄未保存逐點時間。依點序重播，不推算時速或跨越斷訊區段。
class ReplayTrack {
  final List<GeoPoint> points;
  final Set<int> breaks;
  final List<double> meters = [];
  final List<int> segments = [];
  final List<Offset> offsets = [];
  late final Rect bounds;

  ReplayTrack(this.points, this.breaks) : assert(points.length >= 2) {
    final scale = math.cos(points.first.lat * math.pi / 180);
    var distance = 0.0;
    var segment = 1;
    var x = 0.0;
    var box = Rect.zero;
    for (var i = 0; i < points.length; i++) {
      if (i > 0) {
        if (breaks.contains(i)) {
          segment++;
        } else {
          distance += GeoUtils.distanceMeters(points[i - 1], points[i]);
        }
        x += ((points[i].lng - points[i - 1].lng + 180) % 360 - 180) * scale;
      }
      final offset = Offset(x, points.first.lat - points[i].lat);
      offsets.add(offset);
      box = box.expandToInclude(Rect.fromPoints(offset, offset));
      meters.add(distance);
      segments.add(segment);
    }
    bounds = box;
  }

  Offset project(int i, Size size) {
    final factor = math.min(
      (size.width - 40) / math.max(1e-9, bounds.width),
      (size.height - 40) / math.max(1e-9, bounds.height),
    );
    return size.center(Offset.zero) + (offsets[i] - bounds.center) * factor;
  }
}

class TrackReplayPage extends StatefulWidget {
  final List<GeoPoint> points;
  final Set<int> breaks;
  final bool demo;
  const TrackReplayPage({
    super.key,
    required this.points,
    required this.breaks,
    required this.demo,
  });

  // 純記憶體的示範軌跡，不啟動定位、藍牙、同步或寫入資料庫。
  const TrackReplayPage.example({super.key})
    : demo = true,
      breaks = const {6},
      points = const [
        GeoPoint(0, 0),
        GeoPoint(.001, 0),
        GeoPoint(.002, .001),
        GeoPoint(.002, .002),
        GeoPoint(.003, .003),
        GeoPoint(.004, .003),
        GeoPoint(.005, .004),
        GeoPoint(.005, .005),
        GeoPoint(.004, .006),
        GeoPoint(.003, .006),
        GeoPoint(.002, .005),
        GeoPoint(.001, .005),
      ];

  @override
  State<TrackReplayPage> createState() => _TrackReplayPageState();
}

class _TrackReplayPageState extends State<TrackReplayPage>
    with SingleTickerProviderStateMixin {
  late final track = ReplayTrack(widget.points, widget.breaks);
  late final player = AnimationController(
    vsync: this,
    duration: Duration(seconds: widget.points.length.clamp(6, 45)),
  );
  late final AppLifecycleListener lifecycle;
  void _pause() {
    if (player.isAnimating) setState(player.stop);
  }

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(onInactive: _pause, onPause: _pause);
  }

  @override
  void dispose() {
    lifecycle.dispose();
    player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final last = track.points.length - 1;
    return Scaffold(
      appBar: AppBar(title: Text(widget.demo ? 'Demo · 軌跡回放' : '軌跡回放')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(16),
              children: [
                SizedBox(
                  height: (MediaQuery.sizeOf(context).height * .45).clamp(
                    180,
                    500,
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        RepaintBoundary(
                          child: CustomPaint(
                            painter: _RoutePainter(track, scheme),
                          ),
                        ),
                        CustomPaint(painter: _Cursor(track, scheme, player)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                AnimatedBuilder(
                  animation: player,
                  builder: (context, _) {
                    final i = (player.value * last).round();
                    return Column(
                      children: [
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 16,
                          runSpacing: 6,
                          children: [
                            Text(
                              GeoUtils.formatDistance(track.meters[i]),
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            Text(
                              '第 ${track.segments[i]} / ${track.segments.last} 段',
                            ),
                            Text('定位點 ${i + 1} / ${last + 1}'),
                          ],
                        ),
                        Slider(
                          value: player.value,
                          semanticFormatterCallback: (v) =>
                              '第 ${(v * last).round() + 1} 點',
                          onChangeStart: (_) => _pause(),
                          onChanged: (v) => player.value = v,
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              tooltip: '上一點',
                              onPressed: i == 0
                                  ? null
                                  : () => player.value = (i - 1) / last,
                              icon: const Icon(Icons.skip_previous_rounded),
                            ),
                            FilledButton.icon(
                              onPressed: () {
                                if (player.isAnimating) {
                                  _pause();
                                  return;
                                }
                                setState(() {
                                  player.forward(
                                    from: player.isCompleted ? 0 : player.value,
                                  );
                                });
                              },
                              icon: Icon(
                                player.isAnimating
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                              ),
                              label: Text(
                                player.isAnimating
                                    ? '暫停'
                                    : player.isCompleted
                                    ? '重播'
                                    : '播放',
                              ),
                            ),
                            IconButton(
                              tooltip: '下一點',
                              onPressed: i == last
                                  ? null
                                  : () => player.value = (i + 1) / last,
                              icon: const Icon(Icons.skip_next_rounded),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 12),
                Text(
                  '依定位點順序播放，分段間不計距離。',
                  textAlign: TextAlign.center,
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

class _RoutePainter extends CustomPainter {
  final ReplayTrack track;
  final ColorScheme scheme;
  _RoutePainter(this.track, this.scheme);
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    for (var i = 0; i < track.points.length; i++) {
      final p = track.project(i, size);
      if (i == 0 || track.breaks.contains(i)) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..color = scheme.primary.withValues(alpha: .55),
    );
    canvas.drawCircle(
      track.project(0, size),
      5,
      Paint()..color = scheme.primary,
    );
    canvas.drawCircle(
      track.project(track.points.length - 1, size),
      5,
      Paint()..color = scheme.error,
    );
  }

  @override
  bool shouldRepaint(_RoutePainter old) =>
      track != old.track || scheme != old.scheme;
}

class _Cursor extends CustomPainter {
  final ReplayTrack track;
  final ColorScheme scheme;
  final Animation<double> player;
  _Cursor(this.track, this.scheme, this.player) : super(repaint: player);
  @override
  void paint(Canvas canvas, Size size) {
    final p = track.project(
      (player.value * (track.points.length - 1)).round(),
      size,
    );
    canvas.drawCircle(
      p,
      16,
      Paint()..color = scheme.primary.withValues(alpha: .16),
    );
    canvas.drawCircle(p, 9, Paint()..color = scheme.surface);
    canvas.drawCircle(p, 6, Paint()..color = scheme.primary);
  }

  @override
  bool shouldRepaint(_Cursor old) =>
      track != old.track || scheme != old.scheme || player != old.player;
}
