import 'package:flutter_test/flutter_test.dart';

import 'package:power_monitor/data/models/aggregate.dart';
import 'package:power_monitor/data/models/power_sample.dart';
import 'package:power_monitor/data/repositories/aggregate_repository.dart';
import 'package:power_monitor/domain/power_allocator.dart';

PowerSample _sample({
  double cpuW = 40,
  double gpuW = 30,
  double diskW = 5,
  bool gpuAvailable = true,
  bool diskAvailable = true,
  List<ProcessUsage>? processes,
}) =>
    PowerSample(
      timestamp: DateTime(2026, 12, 14, 10),
      totalWatts: cpuW + gpuW + diskW + 15,
      cpuWatts: cpuW,
      gpuWatts: gpuW,
      diskWatts: diskW,
      otherWatts: 15,
      cpuLoad: 0.6,
      gpuLoad: 0.3,
      source: PowerSource.hybrid,
      gpuAvailable: gpuAvailable,
      diskAvailable: diskAvailable,
      processes: processes ??
          [
            const ProcessUsage(
                pid: 1,
                name: 'a.exe',
                exePath: r'C:\a.exe',
                cpuPercent: 75,
                gpuPercent: 100,
                diskBytesPerSec: 100),
            const ProcessUsage(
                pid: 2,
                name: 'b.exe',
                exePath: r'C:\b.exe',
                cpuPercent: 25,
                gpuPercent: 0,
                diskBytesPerSec: 300),
          ],
    );

void main() {
  group('PowerAllocator 多维度分摊', () {
    test('各分量按对应进程占用比例分配且总量守恒', () {
      final result = PowerAllocator.allocate(_sample());
      final byName = {for (final e in result) e.name: e.watts};
      expect(byName.length, 2);
      // a: 0.75*40 + 1.0*30 + 0.25*5 = 61.25
      expect(byName['a.exe'], closeTo(61.25, 1e-6));
      // b: 0.25*40 + 0*30 + 0.75*5 = 13.75
      expect(byName['b.exe'], closeTo(13.75, 1e-6));
      expect(result.fold<double>(0, (s, e) => s + e.watts), closeTo(75, 1e-6));
    });

    test('GPU/磁盘维度不可用时按 CPU 权重二次分摊', () {
      final result = PowerAllocator.allocate(
          _sample(gpuAvailable: false, diskAvailable: false));
      final byName = {for (final e in result) e.name: e.watts};
      expect(byName['a.exe'], closeTo(0.75 * 75, 1e-6));
      expect(byName['b.exe'], closeTo(0.25 * 75, 1e-6));
    });

    test('同名多进程按应用合并', () {
      final result = PowerAllocator.allocate(_sample(processes: [
        const ProcessUsage(
            pid: 1,
            name: 'a.exe',
            exePath: '',
            cpuPercent: 50,
            gpuPercent: 50,
            diskBytesPerSec: 50),
        const ProcessUsage(
            pid: 2,
            name: 'a.exe',
            exePath: '',
            cpuPercent: 50,
            gpuPercent: 50,
            diskBytesPerSec: 50),
      ]));
      expect(result.length, 1);
      expect(result.first.watts, closeTo(75, 1e-6));
    });

    test('无进程时返回空列表', () {
      expect(PowerAllocator.allocate(_sample(processes: [])), isEmpty);
    });
  });

  group('聚合仓储', () {
    test('小时桶均值/峰值/最小值正确', () {
      var b = HourlyBucket.empty(DateTime(2026, 12, 14, 10));
      b = b.add(10).add(20).add(30);
      expect(b.count, 3);
      expect(b.averageWatts, closeTo(20, 1e-6));
      expect(b.maxWatts, 30);
      expect(b.minWatts, 10);
    });

    test('应用聚合键可正确拆分', () {
      final parsed = AggregateRepository.splitAppKey('1765684800000|chrome.exe');
      expect(parsed, isNotNull);
      expect(parsed!.$2, 'chrome.exe');
    });
  });
}
