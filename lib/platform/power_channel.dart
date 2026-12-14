import 'dart:math' as math;

import 'package:flutter/services.dart';

import '../core/config.dart';
import '../core/errors.dart';
import '../data/models/power_sample.dart';

// 采集通道：Dart 侧唯一的数据入口，负责边界解析与错误规范化。
final class PowerChannel {
  static const _channel = MethodChannel('com.pcxx.power_monitor/collector');

  const PowerChannel();

  Future<PowerSample> getSample(AppConfig config) async {
    try {
      final raw = await _channel.invokeMethod('getSample', {
        'cpuTdpWatts': config.cpuTdpWatts,
        'gpuTdpWatts': config.gpuTdpWatts,
        'baseWatts': config.baseWatts,
        'diskWattsPerMBps': config.diskWattsPerMBps,
      });
      if (raw is! Map) throw const CollectorError('采集通道未返回数据');
      return PowerSample.fromChannel(Map<String, dynamic>.from(raw));
    } on PlatformException catch (e) {
      throw CollectorError('采集失败：${e.message ?? e.code}');
    } on MissingPluginException {
      throw const CollectorError('原生采集插件未注册');
    }
  }

  Future<CollectorCapabilities> getCapabilities() async {
    try {
      final raw = await _channel.invokeMethod('getCapabilities');
      if (raw is! Map) return const CollectorCapabilities();
      return CollectorCapabilities.fromJson(Map<String, dynamic>.from(raw));
    } on PlatformException catch (e) {
      throw CollectorError('能力探测失败：${e.message ?? e.code}');
    } on MissingPluginException {
      throw const CollectorError('原生采集插件未注册');
    }
  }
}

// 演示数据源：原生插件不可用（如单元测试 / 未编译原生层）时提供可重复的模拟数据。
final class DemoCollector {
  const DemoCollector();

  static const _apps = ['chrome.exe', 'code.exe', 'flutter.exe', 'explorer.exe'];

  PowerSample getSample(AppConfig config) {
    final now = DateTime.now();
    final t = now.millisecondsSinceEpoch / 1000.0;
    final cpuLoad =
        (0.25 + 0.22 * math.sin(t / 17) + 0.12 * math.sin(t / 3.7))
            .clamp(0.02, 0.95);
    final gpuLoad =
        (0.15 + 0.15 * math.sin(t / 29 + 1)).clamp(0.0, 0.8);
    final cpuWatts = config.cpuTdpWatts * cpuLoad;
    final gpuWatts = config.gpuTdpWatts * gpuLoad;
    final diskWatts = 0.8 + 1.6 * (0.5 + 0.5 * math.sin(t / 11));
    final total = cpuWatts + gpuWatts + diskWatts + config.baseWatts;

    var cpuLeft = 100.0;
    final procs = <ProcessUsage>[];
    for (var i = 0; i < _apps.length; i++) {
      final share = i == _apps.length - 1
          ? cpuLeft
          : cpuLeft * (0.45 - 0.08 * i + 0.05 * math.sin(t / 7 + i));
      cpuLeft -= share;
      procs.add(ProcessUsage(
        pid: 1000 + i,
        name: _apps[i],
        exePath: r'C:\Program Files\' + _apps[i],
        cpuPercent: share.clamp(0, 100),
        gpuPercent: i == 0 ? gpuLoad * 100 : 0,
        diskBytesPerSec: 1.2e6 * (0.3 + 0.2 * i + 0.2 * math.sin(t / 5 + i)),
      ));
    }
    return PowerSample(
      timestamp: now,
      totalWatts: total,
      cpuWatts: cpuWatts,
      gpuWatts: gpuWatts,
      diskWatts: diskWatts,
      otherWatts: config.baseWatts,
      cpuLoad: cpuLoad,
      gpuLoad: gpuLoad,
      source: PowerSource.estimate,
      gpuAvailable: true,
      diskAvailable: true,
      processes: procs,
    );
  }
}
