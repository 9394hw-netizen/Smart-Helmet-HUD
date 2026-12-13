class DailyRideTotals {
  const DailyRideTotals({
    required this.day,
    required this.rideCount,
    required this.distanceMeters,
    required this.durationSeconds,
  });

  final DateTime day;
  final int rideCount;
  final double distanceMeters;
  final int durationSeconds;
}

class RideStatistics {
  RideStatistics(List<DailyRideTotals> activeDays)
    : activeDays = List.unmodifiable(activeDays);

  final List<DailyRideTotals> activeDays;

  int get rideCount =>
      activeDays.fold(0, (total, day) => total + day.rideCount);
  double get distanceMeters =>
      activeDays.fold(0, (total, day) => total + day.distanceMeters);
  int get durationSeconds =>
      activeDays.fold(0, (total, day) => total + day.durationSeconds);

  static (DateTime start, DateTime end) range(DateTime now, int days) {
    assert(days > 0);
    final local = now.toLocal();
    return (
      DateTime(local.year, local.month, local.day - days + 1),
      DateTime(local.year, local.month, local.day + 1),
    );
  }

  factory RideStatistics.fromRows(List<Map<String, Object?>> rows) {
    final daily = <DateTime, DailyRideTotals>{};
    for (final row in rows) {
      final started = DateTime.fromMillisecondsSinceEpoch(
        row['started_at'] as int,
      );
      final day = DateTime(started.year, started.month, started.day);
      final current = daily[day];
      daily[day] = DailyRideTotals(
        day: day,
        rideCount: (current?.rideCount ?? 0) + 1,
        distanceMeters:
            (current?.distanceMeters ?? 0) +
            (row['distance_meters'] as num).toDouble(),
        durationSeconds:
            (current?.durationSeconds ?? 0) +
            (row['duration_seconds'] as num).toInt(),
      );
    }
    return RideStatistics(
      daily.values.toList()..sort((a, b) => b.day.compareTo(a.day)),
    );
  }
}
