// 采集数据模型：与 native MethodChannel 的字段约定一一对应。
enum PowerSource {
  hardware('EMI 硬件实测'),
  hybrid('混合读数'),
  estimate('估算值');

  const PowerSource(this.label);
  final String label;

  static PowerSource fromName(String? name) => switch (name) {
        'hardware' => PowerSource.hardware,
        'hybrid' => PowerSource.hybrid,
        _ => PowerSource.estimate,
      };
}

final class ProcessUsage {
  const ProcessUsage({
    required this.pid,
    required this.name,
    required this.exePath,
    required this.cpuPercent,
    required this.gpuPercent,
    required this.diskBytesPerSec,
  });

  final int pid;
  final String name;
  final String exePath;
  final double cpuPercent;
  final double gpuPercent;
  final double diskBytesPerSec;

  Map<String, dynamic> toJson() => {
        'pid': pid,
        'name': name,
        'exePath': exePath,
        'cpuPercent': cpuPercent,
        'gpuPercent': gpuPercent,
        'diskBytesPerSec': diskBytesPerSec,
      };

  factory ProcessUsage.fromJson(Map<String, dynamic> json) => ProcessUsage(
        pid: (json['pid'] as num?)?.toInt() ?? 0,
        name: json['name'] as String? ?? 'unknown',
        exePath: json['exePath'] as String? ?? '',
        cpuPercent: (json['cpuPercent'] as num?)?.toDouble() ?? 0,
        gpuPercent: (json['gpuPercent'] as num?)?.toDouble() ?? 0,
        diskBytesPerSec: (json['diskBytesPerSec'] as num?)?.toDouble() ?? 0,
      );
}

// 单次整机采样。为控制体积，原始日志只存整机分量，不存进程明细。
final class PowerSample {
  const PowerSample({
    required this.timestamp,
    required this.totalWatts,
    required this.cpuWatts,
    required this.gpuWatts,
    required this.diskWatts,
    required this.otherWatts,
    required this.cpuLoad,
    required this.gpuLoad,
    required this.source,
    required this.gpuAvailable,
    required this.diskAvailable,
    required this.processes,
    this.intervalSeconds = 1.0,
    this.emiAvailable = false,
    this.emiPackageWatts = 0,
    this.measuredWatts = 0,
    this.estimatedWatts = 0,
    this.batteryWatts = -1,
    this.gpuMeasured = false,
    this.gpuMethod = '',
    this.emiCoresWatts = 0,
    this.emiGraphicsWatts = 0,
    this.meteringVersion = 0,
  });

  final DateTime timestamp;
  final double totalWatts;
  final double cpuWatts;
  final double gpuWatts;
  final double diskWatts;
  final double otherWatts;
  final double cpuLoad;
  final double gpuLoad;
  final PowerSource source;
  final bool gpuAvailable;
  final bool diskAvailable;
  final List<ProcessUsage> processes;

  /// 该样本代表的时间跨度（秒），落盘后与配置变更解耦。
  final double intervalSeconds;

  /// 本次采样的 CPU 封装功率是否来自 Windows EMI 官方硬件计量。
  final bool emiAvailable;

  /// EMI 测得的 CPU Package 平均功率（W），用于审计与口径核对。
  final double emiPackageWatts;

  /// 硬件实测总功率（PKG + DRAM）；0 表示本样本无硬件计量。
  final double measuredWatts;

  /// 估算部分（固定基线 + 磁盘 I/O），与 measuredWatts 相加即总功率。
  final double estimatedWatts;

  /// 电池侧整机功率（W，仅放电时有效）；-1 表示接 AC 或不可用。
  /// 来自 IOCTL_BATTERY_QUERY_STATUS，可用于校准固定基线。
  final double batteryWatts;

  /// GPU 功率是否来自厂商硬件遥测（IGCL / NVML / ADL）。
  final bool gpuMeasured;

  /// 本次 GPU 功率来源，如 `igcl`、`nvml`、`adl`、`estimate(pdh)`。
  final String gpuMethod;

  /// EMI PP0 域（CPU 核心）实测功率（W）；EMI 不可用时为 0。
  final double emiCoresWatts;

  /// EMI PP1 域（GPU 子域）实测功率（W）；仅作审计，不参与分摊。
  /// Lunar Lake 及之后架构上该域只覆盖极小子域，不可代表核显总功耗。
  final double emiGraphicsWatts;

  /// 计量口径版本；0 表示历史数据（无该字段）。口径调整必须递增，
  /// 统计层据此隔离旧口径数据，避免不同口径的均值混在一起。
  final int meteringVersion;

  PowerSample withInterval(double seconds) => PowerSample(
        timestamp: timestamp,
        totalWatts: totalWatts,
        cpuWatts: cpuWatts,
        gpuWatts: gpuWatts,
        diskWatts: diskWatts,
        otherWatts: otherWatts,
        cpuLoad: cpuLoad,
        gpuLoad: gpuLoad,
        source: source,
        gpuAvailable: gpuAvailable,
        diskAvailable: diskAvailable,
        processes: processes,
        intervalSeconds: seconds,
        emiAvailable: emiAvailable,
        emiPackageWatts: emiPackageWatts,
        measuredWatts: measuredWatts,
        estimatedWatts: estimatedWatts,
        batteryWatts: batteryWatts,
        gpuMeasured: gpuMeasured,
        gpuMethod: gpuMethod,
        emiCoresWatts: emiCoresWatts,
        emiGraphicsWatts: emiGraphicsWatts,
        meteringVersion: meteringVersion,
      );

  Map<String, dynamic> toJson() => {
        'ts': timestamp.millisecondsSinceEpoch,
        'w': totalWatts,
        'cpuW': cpuWatts,
        'gpuW': gpuWatts,
        'diskW': diskWatts,
        'otherW': otherWatts,
        'cpuLoad': cpuLoad,
        'gpuLoad': gpuLoad,
        'src': source.name,
        'gpuOk': gpuAvailable,
        'diskOk': diskAvailable,
        'dt': intervalSeconds,
        'emi': emiAvailable,
        'emiPkg': emiPackageWatts,
        'hw': measuredWatts,
        'est': estimatedWatts,
        'bat': batteryWatts,
        'gm': gpuMeasured,
        'gmeth': gpuMethod,
        'pp0': emiCoresWatts,
        'pp1': emiGraphicsWatts,
        'mv': meteringVersion,
      };

  factory PowerSample.fromJson(Map<String, dynamic> json) => PowerSample(
        timestamp: DateTime.fromMillisecondsSinceEpoch(
            (json['ts'] as num?)?.toInt() ?? 0),
        totalWatts: (json['w'] as num?)?.toDouble() ?? 0,
        cpuWatts: (json['cpuW'] as num?)?.toDouble() ?? 0,
        gpuWatts: (json['gpuW'] as num?)?.toDouble() ?? 0,
        diskWatts: (json['diskW'] as num?)?.toDouble() ?? 0,
        otherWatts: (json['otherW'] as num?)?.toDouble() ?? 0,
        cpuLoad: (json['cpuLoad'] as num?)?.toDouble() ?? 0,
        gpuLoad: (json['gpuLoad'] as num?)?.toDouble() ?? 0,
        source: PowerSource.fromName(json['src'] as String?),
        gpuAvailable: json['gpuOk'] as bool? ?? false,
        diskAvailable: json['diskOk'] as bool? ?? false,
        processes: const [],
        intervalSeconds: (json['dt'] as num?)?.toDouble() ?? 1.0,
        emiAvailable: json['emi'] as bool? ?? false,
        emiPackageWatts: (json['emiPkg'] as num?)?.toDouble() ?? 0,
        measuredWatts: (json['hw'] as num?)?.toDouble() ?? 0,
        estimatedWatts: (json['est'] as num?)?.toDouble() ?? 0,
        batteryWatts: (json['bat'] as num?)?.toDouble() ?? -1,
        gpuMeasured: json['gm'] as bool? ?? false,
        gpuMethod: json['gmeth'] as String? ?? '',
        emiCoresWatts: (json['pp0'] as num?)?.toDouble() ?? 0,
        emiGraphicsWatts: (json['pp1'] as num?)?.toDouble() ?? 0,
        meteringVersion: (json['mv'] as num?)?.toInt() ?? 0,
      );

  // 来自 MethodChannel 的完整采样（含进程明细）。
  factory PowerSample.fromChannel(Map<String, dynamic> json) {
    final raw = json['processes'];
    final procs = raw is List
        ? raw
            .whereType<Map<Object?, Object?>>()
            .map((e) => ProcessUsage.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <ProcessUsage>[];
    return PowerSample(
      timestamp: DateTime.fromMillisecondsSinceEpoch(
          (json['timestampMs'] as num?)?.toInt() ??
              DateTime.now().millisecondsSinceEpoch),
      totalWatts: (json['totalWatts'] as num?)?.toDouble() ?? 0,
      cpuWatts: (json['cpuWatts'] as num?)?.toDouble() ?? 0,
      gpuWatts: (json['gpuWatts'] as num?)?.toDouble() ?? 0,
      diskWatts: (json['diskWatts'] as num?)?.toDouble() ?? 0,
      otherWatts: (json['otherWatts'] as num?)?.toDouble() ?? 0,
      cpuLoad: (json['cpuLoad'] as num?)?.toDouble() ?? 0,
      gpuLoad: (json['gpuLoad'] as num?)?.toDouble() ?? 0,
      source: PowerSource.fromName(json['source'] as String?),
      gpuAvailable: json['gpuAvailable'] as bool? ?? false,
      diskAvailable: json['diskAvailable'] as bool? ?? false,
      processes: procs,
      emiAvailable: json['emiAvailable'] as bool? ?? false,
      emiPackageWatts: (json['emiPackageWatts'] as num?)?.toDouble() ?? 0,
      measuredWatts: (json['measuredWatts'] as num?)?.toDouble() ?? 0,
      estimatedWatts: (json['estimatedWatts'] as num?)?.toDouble() ?? 0,
      batteryWatts: (json['batteryWatts'] as num?)?.toDouble() ?? -1,
      gpuMeasured: json['gpuMeasured'] as bool? ?? false,
      gpuMethod: json['gpuMethod'] as String? ?? '',
      emiCoresWatts: (json['emiCoresWatts'] as num?)?.toDouble() ?? 0,
      emiGraphicsWatts: (json['emiGraphicsWatts'] as num?)?.toDouble() ?? 0,
      meteringVersion: (json['meteringVersion'] as num?)?.toInt() ?? 0,
    );
  }
}

final class CollectorCapabilities {
  const CollectorCapabilities({
    this.nvml = false,
    this.processGpu = false,
    this.processCpu = false,
    this.processDisk = false,
    this.emi = false,
    this.emiModel = '',
    this.emiChannels = '',
    this.processGpuPdh = false,
    this.igcl = false,
    this.adl = false,
    this.gpuPowerMethods = '',
    this.note = '',
    this.meteringVersion = 0,
  });

  final bool nvml;
  final bool processGpu;
  final bool processCpu;
  final bool processDisk;
  final bool emi;
  final String emiModel;
  final String emiChannels;
  final bool processGpuPdh;
  final bool igcl;
  final bool adl;
  final String gpuPowerMethods;
  final String note;

  /// 原生侧计量口径版本；0 表示未知。
  final int meteringVersion;

  factory CollectorCapabilities.fromJson(Map<String, dynamic> json) =>
      CollectorCapabilities(
        nvml: json['nvml'] as bool? ?? false,
        processGpu: json['processGpu'] as bool? ?? false,
        processCpu: json['processCpu'] as bool? ?? false,
        processDisk: json['processDisk'] as bool? ?? false,
        emi: json['emi'] as bool? ?? false,
        emiModel: json['emiModel'] as String? ?? '',
        emiChannels: json['emiChannels'] as String? ?? '',
        processGpuPdh: json['processGpuPdh'] as bool? ?? false,
        igcl: json['igcl'] as bool? ?? false,
        adl: json['adl'] as bool? ?? false,
        gpuPowerMethods: json['gpuPowerMethods'] as String? ?? '',
        note: json['note'] as String? ?? '',
        meteringVersion: (json['meteringVersion'] as num?)?.toInt() ?? 0,
      );
}
