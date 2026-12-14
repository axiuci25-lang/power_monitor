import 'dart:convert';
import 'dart:io';

import 'errors.dart';
import 'logger.dart';
import 'paths.dart';

// 集中配置：启动时读取并校验，越界值直接回退默认值并记日志。
final class AppConfig {
  const AppConfig({
    this.sampleIntervalSeconds = 1,
    this.cpuTdpWatts = 65,
    this.gpuTdpWatts = 120,
    // 屏幕 + 风扇 + 主板等非 RAPL 域：笔记本内屏约 3~5 W，风扇 0~2 W，
    // 主板杂项 1~2 W。旧默认 15 W 会把整机功率系统性虚增约 7 W。
    this.baseWatts = 8,
    // NVMe SSD 满载约 3~5 W；0.01 W/(MB/s) 使 500 MB/s ≈ 5 W，
    // 避免旧值 0.35 在 57 MB/s 就撞 20 W 上限、把整机功率虚增三倍。
    this.diskWattsPerMBps = 0.01,
    this.rawRetentionDays = 7,
    this.batchSize = 10,
    this.autostartInitialized = false,
    this.configVersion = 2,
  });

  final int sampleIntervalSeconds;
  final double cpuTdpWatts;
  final double gpuTdpWatts;
  final double baseWatts;
  final double diskWattsPerMBps;
  final int rawRetentionDays;
  final int batchSize;
  final bool autostartInitialized;
  final int configVersion;

  static const defaults = AppConfig();

  AppConfig copyWith({
    int? sampleIntervalSeconds,
    double? cpuTdpWatts,
    double? gpuTdpWatts,
    double? baseWatts,
    double? diskWattsPerMBps,
    int? rawRetentionDays,
    int? batchSize,
    bool? autostartInitialized,
    int? configVersion,
  }) =>
      AppConfig(
        sampleIntervalSeconds:
            sampleIntervalSeconds ?? this.sampleIntervalSeconds,
        cpuTdpWatts: cpuTdpWatts ?? this.cpuTdpWatts,
        gpuTdpWatts: gpuTdpWatts ?? this.gpuTdpWatts,
        baseWatts: baseWatts ?? this.baseWatts,
        diskWattsPerMBps: diskWattsPerMBps ?? this.diskWattsPerMBps,
        rawRetentionDays: rawRetentionDays ?? this.rawRetentionDays,
        batchSize: batchSize ?? this.batchSize,
        autostartInitialized:
            autostartInitialized ?? this.autostartInitialized,
        configVersion: configVersion ?? this.configVersion,
      );

  Map<String, dynamic> toJson() => {
        'sampleIntervalSeconds': sampleIntervalSeconds,
        'cpuTdpWatts': cpuTdpWatts,
        'gpuTdpWatts': gpuTdpWatts,
        'baseWatts': baseWatts,
        'diskWattsPerMBps': diskWattsPerMBps,
        'rawRetentionDays': rawRetentionDays,
        'batchSize': batchSize,
        'autostartInitialized': autostartInitialized,
        'configVersion': configVersion,
      };

  factory AppConfig.fromJson(Map<String, dynamic> json) {
    int intOr(String key, int fallback) {
      final v = json[key];
      return v is num ? v.toInt() : fallback;
    }

    double doubleOr(String key, double fallback) {
      final v = json[key];
      return v is num ? v.toDouble() : fallback;
    }

    bool boolOr(String key, bool fallback) {
      final v = json[key];
      return v is bool ? v : fallback;
    }

    final version = intOr('configVersion', 1);
    final diskCoef = doubleOr('diskWattsPerMBps', defaults.diskWattsPerMBps);
    // v1 的 0.35 W/(MB/s) 是错误标定（SSD 满载仅 3~5 W），升级为物理解。
    // 只迁移恰好等于旧默认值的情况，用户自定义值予以保留。
    final migrated = version < 2 && (diskCoef - 0.35).abs() < 1e-9;
    if (migrated) {
      logEvent('config.migrated', {
        'field': 'diskWattsPerMBps',
        'from': diskCoef,
        'to': defaults.diskWattsPerMBps,
      });
    }
    final c = AppConfig(
      sampleIntervalSeconds:
          intOr('sampleIntervalSeconds', defaults.sampleIntervalSeconds),
      cpuTdpWatts: doubleOr('cpuTdpWatts', defaults.cpuTdpWatts),
      gpuTdpWatts: doubleOr('gpuTdpWatts', defaults.gpuTdpWatts),
      baseWatts: doubleOr('baseWatts', defaults.baseWatts),
      diskWattsPerMBps:
          migrated ? defaults.diskWattsPerMBps : diskCoef,
      rawRetentionDays:
          intOr('rawRetentionDays', defaults.rawRetentionDays),
      batchSize: intOr('batchSize', defaults.batchSize),
      autostartInitialized:
          boolOr('autostartInitialized', defaults.autostartInitialized),
      configVersion: 2,
    );
    return c.validate();
  }

  // 边界校验：非法值快速回退，绝不让坏配置进入采集循环。
  AppConfig validate() {
    AppConfig c = this;
    if (c.sampleIntervalSeconds < 1 || c.sampleIntervalSeconds > 60) {
      logEvent('config.invalid', {'field': 'sampleIntervalSeconds'});
      c = c.copyWith(sampleIntervalSeconds: defaults.sampleIntervalSeconds);
    }
    if (c.cpuTdpWatts <= 0 || c.cpuTdpWatts > 500) {
      logEvent('config.invalid', {'field': 'cpuTdpWatts'});
      c = c.copyWith(cpuTdpWatts: defaults.cpuTdpWatts);
    }
    if (c.gpuTdpWatts < 0 || c.gpuTdpWatts > 1000) {
      logEvent('config.invalid', {'field': 'gpuTdpWatts'});
      c = c.copyWith(gpuTdpWatts: defaults.gpuTdpWatts);
    }
    if (c.baseWatts < 0 || c.baseWatts > 500) {
      logEvent('config.invalid', {'field': 'baseWatts'});
      c = c.copyWith(baseWatts: defaults.baseWatts);
    }
    if (c.diskWattsPerMBps < 0 || c.diskWattsPerMBps > 0.5) {
      logEvent('config.invalid', {'field': 'diskWattsPerMBps'});
      c = c.copyWith(diskWattsPerMBps: defaults.diskWattsPerMBps);
    }
    if (c.rawRetentionDays < 1 || c.rawRetentionDays > 365) {
      logEvent('config.invalid', {'field': 'rawRetentionDays'});
      c = c.copyWith(rawRetentionDays: defaults.rawRetentionDays);
    }
    if (c.batchSize < 1 || c.batchSize > 1000) {
      logEvent('config.invalid', {'field': 'batchSize'});
      c = c.copyWith(batchSize: defaults.batchSize);
    }
    return c;
  }
}

// 仓储：只负责文件读写，不含业务规则。
final class ConfigStore {
  const ConfigStore();

  Future<AppConfig> load() async {
    try {
      final file = AppPaths.configFile;
      if (!await file.exists()) return AppConfig.defaults;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return AppConfig.defaults;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw const ConfigError('配置文件格式不正确');
      }
      return AppConfig.fromJson(decoded);
    } on IOException catch (e) {
      logFailure('config.load_failed', e);
      return AppConfig.defaults;
    } on FormatException catch (e) {
      logFailure('config.load_failed', e);
      return AppConfig.defaults;
    }
  }

  Future<void> save(AppConfig config) async {
    try {
      await AppPaths.ensure();
      await AppPaths.configFile
          .writeAsString(const JsonEncoder.withIndent('  ').convert(config.toJson()));
    } on IOException catch (e) {
      logFailure('config.save_failed', e);
      throw const ConfigError('配置保存失败');
    }
  }
}
