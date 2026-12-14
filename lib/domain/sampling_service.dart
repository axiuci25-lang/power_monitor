import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/config.dart';
import '../core/logger.dart';
import '../data/models/power_sample.dart';
import '../data/repositories/aggregate_repository.dart';
import '../data/repositories/sample_repository.dart';
import '../platform/power_channel.dart';
import 'power_allocator.dart';
import 'sample_scheduler.dart';

// 采样调度：并发正确性由 SampleScheduler 承担，这里只做数据搬运与通知。
final class SamplingService extends ChangeNotifier {
  SamplingService({
    required this.channel,
    required this.demo,
    required this.samples,
    required this.aggregates,
    required this.useDemo,
  }) {
    _scheduler = SampleScheduler<PowerSample>(
      collect: _collect,
      commit: _commit,
      onError: (e) {
        lastError = e.toString();
        logFailure('sampling.tick_failed', e);
      },
      onChanged: notifyListeners,
    );
  }

  final PowerChannel channel;
  final DemoCollector demo;
  final SampleRepository samples;
  final AggregateRepository aggregates;
  bool useDemo;

  static const maxRecent = 180;

  late final SampleScheduler<PowerSample> _scheduler;
  int _saveCounter = 0;
  AppConfig _config = AppConfig.defaults;

  final List<PowerSample> recent = [];
  PowerSample? current;
  String? lastError;
  CollectorCapabilities? capabilities;

  bool get running => _scheduler.running;

  Future<void> start(AppConfig config) async {
    _config = config;
    try {
      capabilities = useDemo
          ? const CollectorCapabilities(
              nvml: false,
              processCpu: true,
              processDisk: true,
              note: '演示数据',
            )
          : await channel.getCapabilities();
    } on Object catch (e) {
      logFailure('collector.capabilities_failed', e);
      capabilities = const CollectorCapabilities(note: '能力探测失败');
    }
    await _scheduler.start(Duration(seconds: config.sampleIntervalSeconds));
  }

  void stop() => _scheduler.stop();

  Future<void> flushAll() async {
    await _scheduler.flushInFlight();
    await samples.flush();
    await aggregates.save();
  }

  Future<PowerSample> _collect() => useDemo
      ? Future<PowerSample>.value(demo.getSample(_config))
      : channel.getSample(_config);

  void _commit(PowerSample raw) {
    // 唯一写入点：scheduler 保证 stop 之后不会进入此处。
    final sample = raw.withInterval(_config.sampleIntervalSeconds.toDouble());
    current = sample;
    recent.add(sample);
    if (recent.length > maxRecent) recent.removeAt(0);

    final allocations = PowerAllocator.allocate(sample);
    samples.append(sample);
    aggregates.foldMachine(sample.timestamp, sample.totalWatts,
        intervalSeconds: sample.intervalSeconds);
    for (final a in allocations) {
      aggregates.foldApp(sample.timestamp, a.name, a.watts,
          intervalSeconds: sample.intervalSeconds);
    }
    if (samples.needsFlush) {
      _background(samples.flush, 'sampling.flush_failed');
    }
    if (++_saveCounter >= 60) {
      _saveCounter = 0;
      _background(aggregates.save, 'sampling.aggregate_save_failed');
    }
    lastError = null;
  }

  // 落盘不阻塞采样周期；异常单独记录，不冒泡到 tick 状态机。
  void _background(Future<void> Function() task, String event) {
    unawaited(Future<void>(() async {
      try {
        await task();
      } on Object catch (e) {
        logFailure(event, e);
      }
    }));
  }
}
