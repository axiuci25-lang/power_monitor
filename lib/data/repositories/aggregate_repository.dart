import 'dart:convert';
import 'dart:io';

import '../../core/errors.dart';
import '../../core/logger.dart';
import '../../core/metering.dart';
import '../../core/paths.dart';
import '../models/aggregate.dart';

// 聚合仓储：内存索引 + 小体积 JSON 持久化，支撑长期趋势。
final class AggregateRepository {
  AggregateRepository({this.meteringVersion = Metering.version});

  /// 当前计量口径；口径不符的桶在载入时直接丢弃，绝不混入统计。
  final int meteringVersion;

  final Map<int, HourlyBucket> _hourly = {};
  final Map<String, AppPowerAccumulator> _apps = {};
  bool _dirty = false;

  Map<int, HourlyBucket> get hourly => Map.unmodifiable(_hourly);
  Map<String, AppPowerAccumulator> get apps => Map.unmodifiable(_apps);
  bool get isDirty => _dirty;

  Future<void> load() async {
    try {
      final file = AppPaths.aggregatesFile;
      if (!await file.exists()) return;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      var dropped = 0;
      final hourly = decoded['hourly'];
      if (hourly is Map) {
        for (final e in hourly.entries) {
          final key = int.tryParse(e.key.toString());
          if (key == null || e.value is! Map) continue;
          final hour = DateTime.fromMillisecondsSinceEpoch(key);
          // 键必须是整点：prune 用键、heatmap 用 value.hour，两者基准必须一致。
          if (HourlyBucket.hourOf(hour) != hour) {
            logEvent('aggregates.load_key_rejected', {'key': key});
            continue;
          }
          final bucket = HourlyBucket.fromJson(
              Map<String, dynamic>.from(e.value as Map));
          if (bucket.meteringVersion != meteringVersion) {
            dropped++;
            continue;
          }
          if (bucket.hour.millisecondsSinceEpoch == key) {
            _hourly[key] = bucket;
            continue;
          }
          // 以键为准修复 value.hour，保留数值；避免"丢掉整桶"造成数据损失。
          logEvent('aggregates.load_key_repaired', {'key': key});
          _hourly[key] = HourlyBucket(
            hour: hour,
            sumWatts: bucket.sumWatts,
            count: bucket.count,
            maxWatts: bucket.maxWatts,
            minWatts: bucket.minWatts,
            wattSeconds: bucket.wattSeconds,
            meteringVersion: bucket.meteringVersion,
          );
        }
      }
      final apps = decoded['apps'];
      if (apps is Map) {
        for (final e in apps.entries) {
          if (e.value is! Map) continue;
          final parsed = splitAppKey(e.key.toString());
          if (parsed == null) continue;
          final hour = DateTime.fromMillisecondsSinceEpoch(parsed.$1);
          if (HourlyBucket.hourOf(hour) != hour) {
            logEvent('aggregates.load_app_key_rejected',
                {'key': e.key.toString()});
            continue;
          }
          final acc = AppPowerAccumulator.fromJson(
              Map<String, dynamic>.from(e.value as Map));
          if (acc.meteringVersion != meteringVersion) {
            dropped++;
            continue;
          }
          _apps[e.key.toString()] = acc;
        }
      }
      if (dropped > 0) {
        _dirty = true;
        logEvent('aggregates.stale_metering_dropped', {
          'buckets': dropped,
          'current': meteringVersion,
        });
      }
    } on IOException catch (e) {
      logFailure('aggregates.load_failed', e);
    } on FormatException catch (e) {
      logFailure('aggregates.load_failed', e);
    }
  }

  void foldMachine(DateTime timestamp, double watts,
      {double intervalSeconds = 1.0}) {
    final hour = HourlyBucket.hourOf(timestamp);
    final hourMs = hour.millisecondsSinceEpoch;
    final prev = _hourly[hourMs] ??
        HourlyBucket.empty(hour, meteringVersion: meteringVersion);
    _hourly[hourMs] = prev.add(watts, intervalSeconds: intervalSeconds);
    _dirty = true;
  }

  void foldApp(DateTime timestamp, String appName, double watts,
      {double intervalSeconds = 1.0}) {
    final hourMs = HourlyBucket.hourOf(timestamp).millisecondsSinceEpoch;
    final key = '$hourMs|$appName';
    final prev = _apps[key] ??
        AppPowerAccumulator(
            sumWatts: 0, count: 0, meteringVersion: meteringVersion);
    _apps[key] = prev.add(watts, intervalSeconds: intervalSeconds);
    _dirty = true;
  }

  Future<void> save() async {
    if (!_dirty) return;
    try {
      await AppPaths.ensure();
      final payload = <String, dynamic>{
        'hourly': _hourly.map((k, v) => MapEntry(k.toString(), v.toJson())),
        'apps': _apps.map((k, v) => MapEntry(k, v.toJson())),
      };
      await AppPaths.aggregatesFile.writeAsString(jsonEncode(payload));
      _dirty = false;
    } on IOException catch (e) {
      logFailure('aggregates.save_failed', e);
      throw const StorageError('统计数据保存失败');
    }
  }

  void prune(int keepDays) {
    final cutoff = DateTime.now()
        .subtract(Duration(days: keepDays))
        .millisecondsSinceEpoch;
    _hourly.removeWhere((k, _) => k < cutoff);
    _apps.removeWhere((k, _) {
      final sep = k.indexOf('|');
      if (sep < 0) return true;
      return (int.tryParse(k.substring(0, sep)) ?? 0) < cutoff;
    });
    _dirty = true;
  }

  // 拆分 "小时时间戳|应用名"。
  static (int, String)? splitAppKey(String key) {
    final sep = key.indexOf('|');
    if (sep < 0) return null;
    final hour = int.tryParse(key.substring(0, sep));
    if (hour == null) return null;
    return (hour, key.substring(sep + 1));
  }
}
