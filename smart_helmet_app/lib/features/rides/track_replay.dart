import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/utils/geo_utils.dart';

import '../../models/ride_fix.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/oled_frame.dart';
import 'replay_sample_panel.dart';

/// 新紀錄依經過時間重播，缺少時間戳的紀錄沿用點序。

class ReplayTrack {
  final List<GeoPoint> points;
  final Set<int> breaks;
  final List<double> meters = [];
  final List<int> segments = [];
  final List<Offset> offsets = [];
  late final Rect bounds;
  late final List<int> times;
  bool get timed => times.isNotEmpty;
  double progress(int i) => timed
      ? (times[i] - times.first) / (times.last - times.first)
      : i / (points.length - 1);
  int index(double value) {
    if (!timed) return (value * (points.length - 1)).round();
    final target = times.first + (value * (times.last - times.first)).round();
    var lo = 0, hi = times.length;
    while (lo + 1 < hi) {
      final mid = (lo + hi) ~/ 2;
      if (times[mid] <= target) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  bool inGap(double value, int i) =>
      timed &&
      breaks.contains(i + 1) &&
      (value - progress(i)) * (times.last - times.first) > 1000;

  Duration duration(int rate) => timed
      ? Duration(milliseconds: ((times.last - times.first) / rate).ceil())
      : Duration(seconds: points.length.clamp(6, 45));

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
    final stamps = points.whereType<RideFix>().map((e) => e.elapsedMs).toList();
    times =
        stamps.length == points.length &&
            !stamps.indexed.any((e) => e.$1 > 0 && e.$2 <= stamps[e.$1 - 1])
        ? stamps
        : const [];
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
  final bool _example;
  const TrackReplayPage({
    super.key,
    required this.points,
    required this.breaks,
    required this.demo,
  }) : _example = false;

  // 純記憶體的示範軌跡，不啟動定位、藍牙、同步或寫入資料庫。
  const TrackReplayPage.example({super.key})
    : _example = true,
      demo = true,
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
  List<GeoPoint> _demoFixes() => [
    for (final (i, p) in widget.points.indexed)
      RideFix(
        p.lat,
        p.lng,
        elapsedMs: i * 1000,
        source: 'demoSimulated',
        speed: 24 + i * 2.0,
        roll: (i - 5) * 2.0,
        pitch: i / 5,
        ax: (i - 5) / 50,
        ay: 0.02,
        az: 1,
        alarm: HelmetAlarmState.armed,
        frame: OledMirrorFrame(
          seq: i,
          mode: OledFrameMode.bigSpeed,
          navIcon: NavManeuver.none,
          invertedHeader: false,
          blanked: false,
          bigHero: true,
          navSplit: false,
          bleConnected: false,
          contrast: 200,
          heroText: '${24 + i * 2}',
          heroUnit: 'km/h',
          lines: const ['DEMO', '', '', '', '', 'SIMULATED'],
          receivedAt: DateTime.fromMillisecondsSinceEpoch(0),
          isDemo: true,
        ),
      ),
  ];
  // 只有切到另一個定位點才重建資料卡和歷史 OLED。
  RideFix? _shownFix;
  Widget? _shownPanel;
  Widget _sample(RideFix fix) {
    if (!identical(_shownFix, fix)) {
      _shownFix = fix;
      _shownPanel = RepaintBoundary(child: ReplaySamplePanel(fix));
    }
    return _shownPanel!;
  }

  int rate = 1;
  late final track = ReplayTrack(
    widget._example ? _demoFixes() : widget.points,
    widget.breaks,
  );
  late final player = AnimationController(
    vsync: this,
    duration: track.duration(rate),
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
      appBar: AppBar(
        title: Text(widget.demo ? 'Demo · 軌跡回放' : '軌跡回放'),
        actions: [
          if (track.timed)
            PopupMenuButton<int>(
              tooltip: '播放速度',
              initialValue: rate,
              onSelected: (r) {
                final running = player.isAnimating;
                setState(() {
                  rate = r;
                  player.duration = track.duration(r);
                  if (running) player.forward(from: player.value);
                });
              },
              itemBuilder: (_) => [
                for (final r in [1, 4, 16, 60])
                  PopupMenuItem(value: r, child: Text('$r×')),
              ],
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text('$rate×'),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(16),
              children: [
                SizedBox(
                  height:
                      (MediaQuery.sizeOf(context).height *
                              (track.timed ? 0.30 : 0.45))
                          .clamp(180, 500),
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
                    final i = track.index(player.value);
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
                              '第 ${track.index(v) + 1} 點',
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
                                  : () => player.value = track.progress(i - 1),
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
                                  : () => player.value = track.progress(i + 1),
                              icon: const Icon(Icons.skip_next_rounded),
                            ),
                          ],
                        ),
                        if (track.inGap(player.value, i))
                          const Text('定位中斷，等待下一段')
                        else if (track.points[i] case final RideFix fix)
                          _sample(fix),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 12),
                Text(
                  track.timed ? '依實際時間間隔播放，分段間不計距離。' : '依定位點順序播放，分段間不計距離。',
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
    final index = track.index(player.value);
    if (track.inGap(player.value, index)) return;
    final p = track.project(index, size);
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
