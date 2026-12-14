import 'dart:math' as math;

// 小时级预聚合：既控制文件体积，又支撑长期热力图与区间统计。
final class HourlyBucket {
  const HourlyBucket({
    required this.hour,
    required this.sumWatts,
    required this.count,
    required this.maxWatts,
    required this.minWatts,
    this.wattSeconds = 0,
    this.meteringVersion = 0,
  });

  /// 该小时起点（本地时间，整点）。
  final DateTime hour;
  final double sumWatts;
  final int count;
  final double maxWatts;
  final double minWatts;

  /// 功率对时间的积分（W·s）；由采样当时的真实间隔累加，与查询时配置无关。
  final double wattSeconds;

  /// 本桶数据的计量口径版本；0 表示历史数据。口径变更时桶整体重置，
  /// 绝不把两种口径的读数混进同一个均值。
  final int meteringVersion;

  double get averageWatts => count == 0 ? 0 : sumWatts / count;
  double get wattHours => wattSeconds / 3600.0;

  HourlyBucket add(double watts, {double intervalSeconds = 1.0}) =>
      HourlyBucket(
        hour: hour,
        sumWatts: sumWatts + watts,
        count: count + 1,
        maxWatts: math.max(maxWatts, watts),
        minWatts: count == 0 ? watts : math.min(minWatts, watts),
        wattSeconds: wattSeconds + watts * intervalSeconds,
        meteringVersion: meteringVersion,
      );

  static HourlyBucket empty(DateTime hour, {int meteringVersion = 0}) =>
      HourlyBucket(
        hour: hour,
        sumWatts: 0,
        count: 0,
        maxWatts: 0,
        minWatts: 0,
        meteringVersion: meteringVersion,
      );

  static DateTime hourOf(DateTime t) =>
      DateTime(t.year, t.month, t.day, t.hour);

  Map<String, dynamic> toJson() => {
        'hour': hour.millisecondsSinceEpoch,
        'sum': sumWatts,
        'count': count,
        'max': maxWatts,
        'min': minWatts,
        'ws': wattSeconds,
        'mv': meteringVersion,
      };

  factory HourlyBucket.fromJson(Map<String, dynamic> json) {
    final sum = (json['sum'] as num?)?.toDouble() ?? 0;
    return HourlyBucket(
      hour: DateTime.fromMillisecondsSinceEpoch(
          (json['hour'] as num?)?.toInt() ?? 0),
      sumWatts: sum,
      count: (json['count'] as num?)?.toInt() ?? 0,
      maxWatts: (json['max'] as num?)?.toDouble() ?? 0,
      minWatts: (json['min'] as num?)?.toDouble() ?? 0,
      // 兼容旧文件：无能量字段时按 1 秒/条回退。
      wattSeconds: (json['ws'] as num?)?.toDouble() ?? sum,
      meteringVersion: (json['mv'] as num?)?.toInt() ?? 0,
    );
  }
}

// 应用维度小时级聚合：key = 小时时间戳|应用名。
final class AppPowerAccumulator {
  const AppPowerAccumulator({
    required this.sumWatts,
    required this.count,
    this.wattSeconds = 0,
    this.meteringVersion = 0,
  });

  final double sumWatts;
  final int count;
  final double wattSeconds;
  final int meteringVersion;

  double get averageWatts => count == 0 ? 0 : sumWatts / count;
  double get wattHours => wattSeconds / 3600.0;

  AppPowerAccumulator add(double watts, {double intervalSeconds = 1.0}) =>
      AppPowerAccumulator(
        sumWatts: sumWatts + watts,
        count: count + 1,
        wattSeconds: wattSeconds + watts * intervalSeconds,
        meteringVersion: meteringVersion,
      );

  Map<String, dynamic> toJson() => {
        'sum': sumWatts,
        'count': count,
        'ws': wattSeconds,
        'mv': meteringVersion,
      };

  factory AppPowerAccumulator.fromJson(Map<String, dynamic> json) {
    final sum = (json['sum'] as num?)?.toDouble() ?? 0;
    return AppPowerAccumulator(
      sumWatts: sum,
      count: (json['count'] as num?)?.toInt() ?? 0,
      wattSeconds: (json['ws'] as num?)?.toDouble() ?? sum,
      meteringVersion: (json['mv'] as num?)?.toInt() ?? 0,
    );
  }
}

final class AppPowerStat {
  const AppPowerStat({
    required this.appName,
    required this.averageWatts,
    required this.totalWattHours,
    required this.samples,
  });

  final String appName;
  final double averageWatts;
  final double totalWattHours;
  final int samples;
}

// 趋势图上的一个点：时间 + 该时刻的整机功率。
final class TrendPoint {
  const TrendPoint({required this.time, required this.watts});

  final DateTime time;
  final double watts;
}

final class RangeStats {
  const RangeStats({
    required this.averageWatts,
    required this.peakWatts,
    required this.minWatts,
    required this.wattHours,
    required this.sampleCount,
    required this.from,
    required this.to,
    this.aggregated = false,
    this.trend = const [],
  });

  final double averageWatts;
  final double peakWatts;
  final double minWatts;
  final double wattHours;
  final int sampleCount;
  final DateTime from;
  final DateTime to;

  /// true 表示结果来自小时级聚合（仅完整覆盖的小时），非逐样本精确值。
  final bool aggregated;

  /// 区间内真实的功率序列，趋势图直接消费；聚合口径下为逐小时均值。
  final List<TrendPoint> trend;

  bool get isEmpty => sampleCount == 0;
}

// 星期(1=周一..7=周日) × 小时(0..23) 的平均功耗矩阵。
final class HeatmapMatrix {
  const HeatmapMatrix({required this.cells, required this.maxWatts});

  final List<List<double?>> cells;
  final double maxWatts;

  double? at(int weekday, int hour) => cells[weekday - 1][hour];
}
