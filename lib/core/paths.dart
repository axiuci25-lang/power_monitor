import 'dart:io';

// 数据目录：%APPDATA%/power_monitor，避免引入原生路径插件。
abstract final class AppPaths {
  // 仅供属性测试注入临时目录；生产环境恒为 null。
  static Directory? _overrideRoot;
  static set overrideRoot(Directory? dir) => _overrideRoot = dir;

  static Directory get root {
    if (_overrideRoot != null) return _overrideRoot!;
    final appData = Platform.environment['APPDATA'];
    final base = appData == null || appData.isEmpty
        ? Directory.current.path
        : appData;
    return Directory('$base/power_monitor');
  }

  static Directory get samplesDir => Directory('${root.path}/samples');
  static File get aggregatesFile => File('${root.path}/aggregates.json');
  static File get configFile => File('${root.path}/config.json');

  static Future<void> ensure() async {
    if (!await root.exists()) await root.create(recursive: true);
    if (!await samplesDir.exists()) await samplesDir.create(recursive: true);
  }

  static File sampleFile(DateTime day) {
    final y = day.year.toString().padLeft(4, '0');
    final m = day.month.toString().padLeft(2, '0');
    final d = day.day.toString().padLeft(2, '0');
    return File('${samplesDir.path}/$y-$m-$d.jsonl');
  }

  static List<File> sampleFiles() {
    if (!samplesDir.existsSync()) return const [];
    return samplesDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.jsonl'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
  }
}
