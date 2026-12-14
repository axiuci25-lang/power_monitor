import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/config.dart';
import '../core/logger.dart';
import '../core/metering.dart';
import '../core/paths.dart';
import '../data/repositories/aggregate_repository.dart';
import '../data/repositories/sample_repository.dart';
import '../domain/sampling_service.dart';
import '../domain/statistics_service.dart';
import '../platform/autostart.dart';
import '../platform/power_channel.dart';

// 应用级编排：初始化依赖、集中配置、自启状态同步。
final class AppController extends ChangeNotifier {
  AppController._();

  late final ConfigStore _configStore;
  late final SamplingService sampling;
  late final StatisticsService stats;
  late final AutostartService autostart;
  late final AggregateRepository aggregates;
  late AppConfig config;

  bool autostartEnabled = false;
  bool demoMode = false;
  String? initError;

  static Future<AppController> init() async {
    final c = AppController._();
    await c._bootstrap();
    return c;
  }

  Future<void> _bootstrap() async {
    try {
      await AppPaths.ensure();
      _configStore = const ConfigStore();
      config = await _configStore.load();
      // 落盘一次，把配置迁移（configVersion / 标定系数）写回文件。
      await _configStore.save(config);
      aggregates = AggregateRepository();
      await _backupAggregates();
      await aggregates.load();
      aggregates.prune(365);

      final samples = SampleRepository(batchSize: config.batchSize);
      final channel = const PowerChannel();
      // 原生插件缺失时降级为演示数据，保证 UI 与统计链路可运行。
      try {
        await channel.getCapabilities();
      } on MissingPluginException {
        demoMode = true;
        logEvent('collector.demo_fallback');
      } on Object catch (e) {
        logFailure('collector.probe_failed', e);
      }

      sampling = SamplingService(
        channel: channel,
        demo: const DemoCollector(),
        samples: samples,
        aggregates: aggregates,
        useDemo: demoMode,
      );
      stats = StatisticsService(
        aggregates: aggregates,
        samples: samples,
        config: config,
      );
      autostart = const AutostartService();
      autostartEnabled = await autostart.isEnabled();

      // 默认开机自启：仅首次运行时写入，之后完全由用户按钮控制。
      // 自启是可选能力，权限失败只记录日志，绝不阻断采样主流程。
      if (!config.autostartInitialized) {
        try {
          await autostart.setEnabled(true);
          autostartEnabled = await autostart.isEnabled();
          config = config.copyWith(autostartInitialized: true);
          await _configStore.save(config);
        } on Object catch (e) {
          logFailure('autostart.init_failed', e);
        }
      }

      await samples.prune(config.rawRetentionDays);
      await aggregates.save();
      await sampling.start(config);
      _verifyMeteringVersion();
    } on Object catch (e) {
      initError = e.toString();
      logFailure('app.init_failed', e);
    }
  }

  // 载入前备份：聚合桶会按计量口径丢弃旧数据，备份保证仍可回溯。
  // 固定文件名且已存在时不覆盖，避免冲掉最早那份原始备份。
  Future<void> _backupAggregates() async {
    try {
      final src = AppPaths.aggregatesFile;
      if (!await src.exists()) return;
      final dst = File('${src.path}.bak');
      if (await dst.exists()) return;
      await src.copy(dst.path);
      logEvent('aggregates.backed_up', {'path': dst.path});
    } on IOException catch (e) {
      logFailure('aggregates.backup_failed', e);
    }
  }

  // 原生与 Dart 的口径版本不一致时，新样本会被打错标，统计随之失真。
  void _verifyMeteringVersion() {
    if (demoMode) return;
    final native = sampling.capabilities?.meteringVersion ?? 0;
    if (native != Metering.version) {
      logFailure('metering.version_mismatch',
          'native=$native dart=${Metering.version}');
    }
  }

  Future<void> setConfig(AppConfig next) async {
    final validated = next.validate();
    config = validated;
    await _configStore.save(validated);
    await sampling.start(validated);
    notifyListeners();
  }

  Future<String?> setAutostart(bool enabled) async {
    try {
      await autostart.setEnabled(enabled);
      autostartEnabled = await autostart.isEnabled();
      notifyListeners();
      return null;
    } on Object catch (e) {
      logFailure('autostart.toggle_failed', e);
      return e.toString();
    }
  }

  Future<void> flush() async => sampling.flushAll();
}
