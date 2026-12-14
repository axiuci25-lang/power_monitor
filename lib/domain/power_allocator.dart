import '../data/models/power_sample.dart';

// 单次采样中某个应用被分摊到的功耗。
final class AppPower {
  const AppPower({required this.name, required this.watts});

  final String name;
  final double watts;
}

// 多维度分摊：CPU / GPU / 磁盘 各自按进程占用比例分配对应分量功率。
// 纯函数，便于单元测试；维度不可用时按 CPU 权重二次分摊并保留降级标记在采样中。
abstract final class PowerAllocator {
  static List<AppPower> allocate(PowerSample sample) {
    final procs = sample.processes;
    if (procs.isEmpty) return const [];

    final cpuTotal = procs.fold<double>(0, (s, p) => s + _pos(p.cpuPercent));
    final gpuTotal = procs.fold<double>(0, (s, p) => s + _pos(p.gpuPercent));
    final diskTotal =
        procs.fold<double>(0, (s, p) => s + _pos(p.diskBytesPerSec));

    // 无 GPU 进程级数据时，GPU 分量按 CPU 权重二次分摊。
    final gpuWatts = sample.gpuWatts;
    final useGpuWeights = sample.gpuAvailable && gpuTotal > 0;
    final useDiskWeights = sample.diskAvailable && diskTotal > 0;
    // 降级：不可用的分量并入 CPU 权重池。
    final cpuPool = sample.cpuWatts +
        (useGpuWeights ? 0 : gpuWatts) +
        (useDiskWeights ? 0 : sample.diskWatts);

    // 权重全零时（典型为首次采样尚无 CPU 时间增量），CPU 池按进程均分，
    // 避免功率凭空消失、破坏守恒；同名多进程合并后仍等于池总量。
    final uniformCpuShare = cpuTotal > 0 ? 0.0 : 1.0 / procs.length;

    final byName = <String, double>{};
    for (final p in procs) {
      final cpuShare = cpuTotal > 0
          ? _pos(p.cpuPercent) / cpuTotal
          : uniformCpuShare;
      final gpuShare = gpuTotal > 0 ? _pos(p.gpuPercent) / gpuTotal : 0;
      final diskShare = diskTotal > 0 ? _pos(p.diskBytesPerSec) / diskTotal : 0;
      final w = cpuPool * cpuShare +
          (useGpuWeights ? gpuWatts * gpuShare : 0) +
          (useDiskWeights ? sample.diskWatts * diskShare : 0);
      if (w <= 0) continue;
      final name = _appName(p);
      byName[name] = (byName[name] ?? 0) + w;
    }
    final out = byName.entries
        .map((e) => AppPower(name: e.key, watts: e.value))
        .toList()
      ..sort((a, b) => b.watts.compareTo(a.watts));
    return out;
  }

  static String _appName(ProcessUsage p) {
    if (p.name.isNotEmpty) return p.name;
    final path = p.exePath.replaceAll('\\', '/');
    return path.isEmpty ? 'unknown' : path.split('/').last;
  }

  static double _pos(double v) => v.isFinite && v > 0 ? v : 0;
}
