import '../core/config.dart';
import '../core/metering.dart';
import '../data/models/aggregate.dart';
import '../data/repositories/aggregate_repository.dart';
import '../data/repositories/sample_repository.dart';

// 统计服务：应用平均功耗 / 热力图 / 区间平均，均为纯查询与聚合，不写业务状态。
final class StatisticsService {
  const StatisticsService({
    required this.aggregates,
    required this.samples,
    required this.config,
  });

  final AggregateRepository aggregates;
  final SampleRepository samples;
  // 仅保留构造兼容：能量一律取数据自带的 wattSeconds，不再用当前配置解释历史。
  final AppConfig config;

  // 应用平均功耗：按区间过滤应用小时桶，能量取桶内累计的 W·s。
  List<AppPowerStat> appAverages({DateTime? from, DateTime? to}) {
    final fromMs = (from ?? DateTime(2000)).millisecondsSinceEpoch;
    final toMs = (to ?? DateTime.now()).millisecondsSinceEpoch;
    const hourMs = 3600000;
    final sums = <String, double>{};
    final counts = <String, int>{};
    final energies = <String, double>{};

    for (final entry in aggregates.apps.entries) {
      final parsed = AggregateRepository.splitAppKey(entry.key);
      if (parsed == null) continue;
      final (bucketMs, app) = parsed;
      // 纳入与区间有重叠的小时桶。进行中的当前小时必须算进来：只收完整桶会让
      // 应用页在口径升级清洗后、或刚启动时最长空一小时，看着像坏了。
      if (bucketMs + hourMs <= fromMs || bucketMs >= toMs) continue;
      sums[app] = (sums[app] ?? 0) + entry.value.sumWatts;
      counts[app] = (counts[app] ?? 0) + entry.value.count;
      energies[app] = (energies[app] ?? 0) + entry.value.wattSeconds;
    }
    final out = <AppPowerStat>[];
    for (final app in sums.keys) {
      final n = counts[app] ?? 0;
      if (n == 0) continue;
      out.add(AppPowerStat(
        appName: app,
        averageWatts: sums[app]! / n,
        totalWattHours: (energies[app] ?? 0) / 3600.0,
        samples: n,
      ));
    }
    // 按累计电量排序而非平均功率：只有一两个采样点的应用平均功率可能很高
    // （瞬时峰值），按它排会把真正耗电的应用挤下去。
    out.sort((a, b) => b.totalWattHours.compareTo(a.totalWattHours));
    return out;
  }

  // 区间内各应用分摊功率的平均合计。
  // 分母必须是采样总数（机器桶的 count），不能用各应用样本数之和：
  // 只在少数采样里出现的应用与每次都出现的应用分母不同，
  // 各自求平均再相加在数学上不成立。
  double appTotalAverageWatts({DateTime? from, DateTime? to}) {
    final fromMs = (from ?? DateTime(2000)).millisecondsSinceEpoch;
    final toMs = (to ?? DateTime.now()).millisecondsSinceEpoch;
    const hourMs = 3600000;
    var sum = 0.0;
    var count = 0;
    for (final entry in aggregates.apps.entries) {
      final parsed = AggregateRepository.splitAppKey(entry.key);
      if (parsed == null) continue;
      if (parsed.$1 + hourMs <= fromMs || parsed.$1 >= toMs) continue;
      sum += entry.value.sumWatts;
    }
    for (final b in aggregates.hourly.values) {
      final ms = b.hour.millisecondsSinceEpoch;
      if (ms + hourMs <= fromMs || ms >= toMs) continue;
      count += b.count;
    }
    return count == 0 ? 0 : sum / count;
  }

  // 热力图：星期 × 小时的平均功耗（来自小时级桶，长期保留）。
  HeatmapMatrix heatmap({int lookbackDays = 90}) {
    final cells = List.generate(7, (_) => List<double?>.filled(24, null));
    final sums = List.generate(7, (_) => List<double>.filled(24, 0));
    final counts = List.generate(7, (_) => List<int>.filled(24, 0));
    final cutoff = DateTime.now()
        .subtract(Duration(days: lookbackDays))
        .millisecondsSinceEpoch;

    for (final bucket in aggregates.hourly.values) {
      final ms = bucket.hour.millisecondsSinceEpoch;
      if (ms < cutoff || bucket.count == 0) continue;
      final wd = bucket.hour.weekday - 1;
      final h = bucket.hour.hour;
      sums[wd][h] += bucket.sumWatts;
      counts[wd][h] += bucket.count;
    }
    var max = 0.0;
    for (var d = 0; d < 7; d++) {
      for (var h = 0; h < 24; h++) {
        if (counts[d][h] == 0) continue;
        final v = sums[d][h] / counts[d][h];
        cells[d][h] = v;
        if (v > max) max = v;
      }
    }
    return HeatmapMatrix(cells: cells, maxWatts: max);
  }

  // 区间平均：优先用原始采样；原始已过期则用小时桶兜底。
  // 原始采样必须按计量口径过滤：历史旧口径的读数与当前口径不可比。
  Future<RangeStats> rangeStats(DateTime from, DateTime to) async {
    final raw = (await samples.readRange(from, to))
        .where((s) => s.meteringVersion == Metering.version)
        .toList();
    if (raw.isNotEmpty) {
      var sum = 0.0;
      var energy = 0.0;
      var peak = 0.0;
      var min = double.infinity;
      for (final s in raw) {
        sum += s.totalWatts;
        energy += s.totalWatts * s.intervalSeconds;
        if (s.totalWatts > peak) peak = s.totalWatts;
        if (s.totalWatts < min) min = s.totalWatts;
      }
      return RangeStats(
        averageWatts: sum / raw.length,
        peakWatts: peak,
        minWatts: min,
        wattHours: energy / 3600.0,
        sampleCount: raw.length,
        from: from,
        to: to,
        trend: [
          for (final s in raw)
            TrendPoint(time: s.timestamp, watts: s.totalWatts),
        ],
      );
    }
    return _rangeFromBuckets(from, to);
  }

  RangeStats _rangeFromBuckets(DateTime from, DateTime to) {
    double sum = 0;
    double energy = 0;
    int count = 0;
    double peak = 0;
    double min = double.infinity;
    final trend = <TrendPoint>[];
    for (final b in aggregates.hourly.values) {
      // 完整覆盖条件：桶起点 >= from 且桶终点 <= to。
      // 边界上部分重叠的小时桶宁可不计，也绝不把区间外样本纳入。
      if (b.hour.isBefore(from) ||
          b.hour.add(const Duration(hours: 1)).isAfter(to)) {
        continue;
      }
      sum += b.sumWatts;
      energy += b.wattSeconds;
      count += b.count;
      if (b.maxWatts > peak) peak = b.maxWatts;
      if (b.count > 0 && b.minWatts < min) min = b.minWatts;
      if (b.count > 0) {
        trend.add(TrendPoint(time: b.hour, watts: b.averageWatts));
      }
    }
    trend.sort((a, b) => a.time.compareTo(b.time));
    if (count == 0) {
      return RangeStats(
        averageWatts: 0,
        peakWatts: 0,
        minWatts: 0,
        wattHours: 0,
        sampleCount: 0,
        from: from,
        to: to,
        aggregated: true,
      );
    }
    return RangeStats(
      averageWatts: sum / count,
      peakWatts: peak,
      minWatts: min,
      wattHours: energy / 3600.0,
      sampleCount: count,
      from: from,
      to: to,
      aggregated: true,
      trend: trend,
    );
  }
}
