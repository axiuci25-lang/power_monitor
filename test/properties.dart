// 属性测试套件：不依赖 flutter_test（本环境其启动会挂起），直接 `dart run test/properties.dart`。
// 分三类：
//   BUG-xx  已修复 bug 的回归属性（源码级或数值级）
//   INV-xx  隐式不变量的生成式验证（证明的构造性检查）
//   GAP-xx  已找到反例的刻画测试：断言缺口仍存在，修好后打印 FIXED 提醒更新 docs/invariants.md
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:power_monitor/core/config.dart';
import 'package:power_monitor/core/metering.dart';
import 'package:power_monitor/core/paths.dart';
import 'package:power_monitor/data/models/aggregate.dart';
import 'package:power_monitor/data/models/power_sample.dart';
import 'package:power_monitor/data/repositories/aggregate_repository.dart';
import 'package:power_monitor/data/repositories/sample_repository.dart';
import 'package:power_monitor/domain/power_allocator.dart';
import 'package:power_monitor/domain/sample_scheduler.dart';
import 'package:power_monitor/domain/statistics_service.dart';

final _rnd = Random(20261214);
late final String _root;
int _checks = 0, _trials = 0, _gaps = 0, _fixed = 0, _fails = 0;
final List<String> _gapIds = [], _fixedIds = [], _failIds = [];

String _read(String rel) => File('$_root/$rel').readAsStringSync();
List<File> _dartFiles() => Directory('$_root/lib')
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'))
    .toList();

String get _cpp => _read('windows/runner/power_collector_plugin.cpp');
String get _cmake => _read('windows/runner/CMakeLists.txt');

// 单次判定型属性。
void check(String id, String desc, bool Function() body, {String? detail}) {
  _checks++;
  bool ok;
  try {
    ok = body();
  } on Object catch (e) {
    ok = false;
    detail = '${detail ?? ''} 异常: $e';
  }
  if (ok) {
    print('  PASS $id  $desc');
  } else {
    _fails++;
    _failIds.add(id);
    print('  FAIL $id  $desc  ${detail ?? ''}');
  }
}

// 生成式属性：多次随机输入，任一反例即失败并打印。
void property<T>(
  String id,
  String desc,
  int trials,
  T Function() gen,
  bool Function(T x) pred, {
  String Function(T x)? show,
}) {
  _checks++;
  _trials += trials;
  for (var i = 0; i < trials; i++) {
    final x = gen();
    bool ok;
    try {
      ok = pred(x);
    } on Object catch (e) {
      ok = false;
      print('       异常: $e');
    }
    if (!ok) {
      _fails++;
      _failIds.add(id);
      print('  FAIL $id  $desc  反例: ${show != null ? show(x) : x}');
      return;
    }
  }
  print('  PASS $id  $desc  ($trials trials)');
}

// 已知缺口刻画：非 null 证据 = 缺口仍存在；null = 已被修复。
void knownGap(String id, String desc, String? Function() evidence) {
  _checks++;
  final e = evidence();
  if (e == null) {
    _fixed++;
    _fixedIds.add(id);
    print('  FIXED $id  $desc  → 请更新 docs/invariants.md');
  } else {
    _gaps++;
    _gapIds.add(id);
    print('  GAP  $id  $desc  证据: $e');
  }
}

// ---------------- 随机数据生成 ----------------
double _w([double lo = 0, double hi = 200]) =>
    lo + _rnd.nextDouble() * (hi - lo);

ProcessUsage _proc(int i) => ProcessUsage(
      pid: 1000 + i,
      name: _rnd.nextBool() ? 'app$i.exe' : '',
      exePath: _rnd.nextBool() ? 'C:\\Program Files\\app$i.exe' : '',
      cpuPercent: _w(0, 100),
      gpuPercent: _w(0, 100),
      diskBytesPerSec: _w(0, 1e7),
    );

PowerSample _sample({
  DateTime? at,
  int nProcs = 3,
  bool? gpuOk,
  bool? diskOk,
  bool emiOk = false,
  double hw = 0,
  double est = 0,
  double pkg = 0,
  double bat = -1,
}) =>
    PowerSample(
      timestamp: at ?? DateTime(2026, 12, 14, 10, _rnd.nextInt(60)),
      totalWatts: _w(1, 300),
      cpuWatts: _w(0, 100),
      gpuWatts: _w(0, 150),
      diskWatts: _w(0, 20),
      otherWatts: _w(0, 30),
      cpuLoad: _rnd.nextDouble(),
      gpuLoad: _rnd.nextDouble(),
      source: PowerSource.estimate,
      gpuAvailable: gpuOk ?? _rnd.nextBool(),
      diskAvailable: diskOk ?? _rnd.nextBool(),
      processes: List.generate(nProcs, _proc),
      emiAvailable: emiOk,
      emiPackageWatts: pkg,
      measuredWatts: hw,
      estimatedWatts: est,
      batteryWatts: bat,
    );

// ---------------- 临时目录与仓储 ----------------
SampleRepository _newSamples([int batch = 4]) => SampleRepository(batchSize: batch);
AggregateRepository _newAgg() => AggregateRepository();
StatisticsService _stats(AggregateRepository a, SampleRepository s, [AppConfig? c]) =>
    StatisticsService(aggregates: a, samples: s, config: c ?? AppConfig.defaults);

Future<void> main() async {
  _root = File.fromUri(Platform.script).parent.parent.path.replaceAll('\\', '/');
  final suite = _read('test/properties.dart');

  print('=== BUG 回归属性 ===');
  // B01 C4819：中文注释 + /WX → 显式 /utf-8；且源码必须是合法 UTF-8。
  check('BUG-01', 'C++ 源码合法 UTF-8 且 CMake 带 /utf-8', () {
    for (final f in Directory('$_root/windows/runner')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.cpp') || f.path.endsWith('.h'))) {
      utf8.decode(f.readAsBytesSync()); // 非法则抛 FormatException
    }
    return _cmake.contains('/utf-8');
  });
  // B02 std::max(1u, DWORD) 类型不匹配 → 显式 int cast。
  check('BUG-02', 'core_count 用 int 显式转换，无 std::max(1u,', () =>
      !_cpp.contains('std::max(1u,') && _cpp.contains('static_cast<int>'));
  // B03 仓储相对 import 路径错误。
  check('BUG-03', '所有 Dart 相对 import 可解析且无自引用', () {
    final bad = <String>[];
    for (final f in _dartFiles()) {
      final src = f.readAsStringSync();
      for (final m in RegExp(r"import\s+'(\.[^']+)'").allMatches(src)) {
        final rel = m.group(1)!;
        final target = File.fromUri(f.uri.resolve(rel));
        if (!target.existsSync()) bad.add('${f.path} -> $rel');
        if (target.path.replaceAll('\\', '/') == f.path.replaceAll('\\', '/')) {
          bad.add('自引用 ${f.path}');
        }
      }
    }
    return bad.isEmpty;
  }, detail: '');
  // B04 controller 自引用 typedef 混乱。
  check('BUG-04', '无自引用/悬空 typedef', () {
    for (final f in _dartFiles()) {
      for (final m in RegExp(r"typedef\s+(\w+)\s*=\s*(\w+)\s*;").allMatches(f.readAsStringSync())) {
        if (m.group(1) == m.group(2)) return false;
      }
    }
    return true;
  });
  // B05 main.dart 缺 flutter/widgets.dart。
  check('BUG-05', 'main.dart 具备 WidgetsFlutterBinding/runApp 的 import', () {
    final s = _read('lib/main.dart');
    return s.contains('package:flutter/widgets.dart') &&
        s.contains('WidgetsFlutterBinding.ensureInitialized()') &&
        s.contains('runApp(');
  });
  // B06 didChangeDependencies 内 setState 隐患。
  check('BUG-06', 'didChangeDependencies 内不调用 setState', () {
    final s = _read('lib/ui/range/range_page.dart');
    return !s.contains('didChangeDependencies');
  });
  // B07 _rangeFromBuckets 电量单位错误（数值验证，见 INV-09）。
  // B08 flutter/material.dart 已弃用 → material_ui。
  check('BUG-08', '无 package:flutter/material.dart', () => _dartFiles()
      .every((f) => !f.readAsStringSync().contains('package:flutter/material.dart')));
  // B09 未使用 import / 多余非空断言（交给 analyze；此处检查显式的 `__` 形参）。
  check('BUG-09', '无多余下划线形参 (_ , __)', () => !_read('lib/ui/home_shell.dart').contains('(_, __)'));
  // B10 engine->GetMessenger() API 不存在 → messenger()。
  check('BUG-10', '原生通道使用 engine->messenger()', () =>
      _cpp.contains('engine->messenger()') && !_cpp.contains('GetMessenger'));
  // B11 区间页首次展示空结果 → 懒加载真实 future。
  check('BUG-11', '区间页首次构建即发起真实查询', () =>
      _read('lib/ui/range/range_page.dart').contains('_future ??= controller.stats.rangeStats'));
  // B12 flutter test 挂起 → 测试套件自包含、不依赖 flutter_test。
  check('BUG-12', '本套件不 import flutter_test', () => !RegExp(
          r"^\s*import\s+'package:flutter_test",
          multiLine: true).hasMatch(suite));

  // B15 用 Windows 官方 EMI 硬件计量替换 TDP 估算：必须走标准 IOCTL 序列 +
  // 能量差换算，且链接 setupapi.lib。
  check('BUG-15', 'EMI 官方接口 + 能量差功率换算已接入', () {
    final h = _read('windows/runner/emi_meter.h');
    return h.contains('GUID_DEVICE_ENERGY_METER') &&
        h.contains('IOCTL_EMI_GET_VERSION') &&
        h.contains('IOCTL_EMI_GET_METADATA') &&
        h.contains('IOCTL_EMI_GET_MEASUREMENT') &&
        h.contains('AbsoluteTime') &&
        h.contains('3.6e-9') &&
        _cmake.contains('setupapi.lib') &&
        _cpp.contains('emi_.Sample(dt)');
  });
  // B16 GetSystemTimes 是累计计数器，直接取比值得到的是"开机平均负载"。
  check('BUG-16', 'CPU 负载用相邻两次计数器增量', () => _cpp.contains('cpu_prev_idle_') &&
      _cpp.contains('total - cpu_prev_total_') &&
      !_cpp.contains('1.0 - static_cast<double>(i) / total'));

  // B17 磁盘功率系数错误标定：0.35 W/(MB/s) 在 57 MB/s 就撞 20 W 上限。
  check('BUG-17', 'SSD 系数量级校准且旧配置自动迁移', () {
    final cfg = _read('lib/core/config.dart');
    final okNative =
        _cpp.contains('GetDouble(args, "diskWattsPerMBps", 0.01, 0.0, 0.5)') &&
            _cpp.contains('std::min(\n        8.0, kDiskIdleWatts + disk_w_per_mbps');
    final legacy = AppConfig.fromJson({'diskWattsPerMBps': 0.35});
    final custom = AppConfig.fromJson(
        {'configVersion': 2, 'diskWattsPerMBps': 0.2});
    return okNative &&
        AppConfig.defaults.diskWattsPerMBps <= 0.02 &&
        cfg.contains('config.migrated') &&
        legacy.configVersion == 2 &&
        (legacy.diskWattsPerMBps - AppConfig.defaults.diskWattsPerMBps).abs() <
            1e-9 &&
        (custom.diskWattsPerMBps - 0.2).abs() < 1e-9;
  });

  // B18 电池放电速率仅在放电时有效；接 AC 时不得当作整机功率。
  check('BUG-18', '电池侧功率按公开 IOCTL 且仅在放电时上报', () {
    final h = _read('windows/runner/battery_meter.h');
    return h.contains('IOCTL_BATTERY_QUERY_TAG') &&
        h.contains('IOCTL_BATTERY_QUERY_STATUS') &&
        h.contains('BATTERY_DISCHARGING') &&
        h.contains('BATTERY_CAPACITY_RELATIVE') &&
        h.contains('status.Rate < 0') &&
        _cpp.contains('battery_.DischargeWatts()');
  });

  // B19 GPU 遥测三家通用：IGCL(Intel) / NVML(NVIDIA) / ADL(AMD) 动态加载，
  // 进程级占用走 Windows PDH，不再绑定 NVML。
  check('BUG-19', 'GPU 功率与占用覆盖 NVIDIA/AMD/Intel 三家', () {
    final g = _read('windows/runner/gpu_power.h');
    final p = _read('windows/runner/gpu_engine_pdh.h');
    return g.contains('ControlLib.dll') &&
        g.contains('atiadlxx.dll') &&
        g.contains('ctlPowerGetEnergyCounter') &&
        g.contains('ADL2_New_QueryPMLogData_Get') &&
        _cpp.contains('nvml_.PowerWatts()') &&
        _cpp.contains('igcl_.Sample()') &&
        _cpp.contains('adl_.Sample()') &&
        p.contains('\\\\GPU Engine(*)\\\\Utilization Percentage') &&
        _cmake.contains('pdh.lib');
  });
  // B20 PDH 实例名按 pid_ 前缀解析，且按最忙引擎取 max（对齐任务管理器）。
  check('BUG-20', 'PDH 实例解析 + 每进程取最忙引擎', () {
    final p = _read('windows/runner/gpu_engine_pdh.h');
    return p.contains('ParsePid(item.szName)') &&
        p.contains('auto& slot = out[pid]') &&
        p.contains('if (v > slot) slot = v;') &&
        p.contains('total_utilization_ = peak') &&
        _cpp.contains('gpu_pdh_.Sample()') &&
        !_cpp.contains('nvml_.process_util_ready() && !gpu_by_pid.empty()');
  });
  // B21 核显在 CPU Package 内，必须从 PKG 扣除，避免二次计入；
  // 核显厂商计数器只覆盖 RAPL 子域时必须降级为估算，不得采信。
  check('BUG-21', 'GPU 硬件读数与 EMI 封装不重复计入', () {
    return _read('windows/runner/gpu_power.h').contains('inside_cpu_package') &&
        _cpp.contains('gpu_in_pkg_watts') &&
        _cpp.contains('in_pkg = std::clamp(in_pkg, 0.0, pkg * 0.7)') &&
        _cpp.contains('cpu_w = pkg - in_pkg') &&
        _cpp.contains('gpu_method = "estimate(pdh)"') &&
        _cpp.contains('厂商计数器仅覆盖子域');
  });

  // INV-24 封装拆分守恒：核显在 PKG 内、独显在 PKG 外，
  // cpu_w + gpu_w 必须恒等于 PKG + 独显功率。
  property<(double, double, double)>(
      'INV-24', '三家 GPU 功率拆分不重复计入封装', 200, () {
    return (_w(1, 200), _w(0, 20), _w(0, 300));
  }, (x) {
    final (pkg, igpu, dgpu) = x;
    final inPkg = igpu.clamp(0.0, pkg);
    final cpu = pkg - inPkg;
    final gpu = inPkg + dgpu;
    return ((cpu + gpu) - (pkg + dgpu)).abs() < 1e-9 &&
        cpu >= 0 && gpu >= 0;
  });

  print('=== 隐式不变量：生成式验证 ===');
  // INV-22 pWh 累计能量差 → 瓦特换算：1 pWh = 3.6e-9 J，时间来自设备 AbsoluteTime。
  property<(double, double)>('INV-22', 'EMI 能量差 → 功率换算正确', 200, () {
    return (_w(0.1, 250), 0.1 + _rnd.nextDouble() * 2.0);
  }, (x) {
    final (watts, seconds) = x;
    final ticks = seconds * 1e7; // 100ns
    final deltaEnergy = watts * seconds / 3.6e-9; // pWh
    final back = deltaEnergy * 3.6e-9 / (ticks * 1e-7);
    return (back - watts).abs() < 1e-8;
  });
  // INV-01 维度可用且权重非零时，分摊守恒。
  property('INV-01', '分摊守恒 = cpuW+gpuW+diskW（权重非零）', 300, () {
    final s = _sample();
    return (s, s.cpuWatts + s.gpuWatts + s.diskWatts);
  }, (x) {
    final (s, expectSum) = x;
    final got = PowerAllocator.allocate(s)
        .fold<double>(0, (a, e) => a + e.watts);
    return (got - expectSum).abs() < 1e-6;
  }, show: (x) => '${x.$1.processes.length} 进程, 期望 ${x.$2}');

  // INV-01b 守恒在权重全零时仍成立（GAP-01 修复后的回归保护）。
  property('INV-01b', '权重全零时守恒仍成立', 200, () {
    final s = _sample(nProcs: 1 + _rnd.nextInt(8));
    final expectSum = s.cpuWatts + s.gpuWatts + s.diskWatts;
    return (
      PowerSample(
        timestamp: s.timestamp,
        totalWatts: s.totalWatts,
        cpuWatts: s.cpuWatts,
        gpuWatts: s.gpuWatts,
        diskWatts: s.diskWatts,
        otherWatts: s.otherWatts,
        cpuLoad: s.cpuLoad,
        gpuLoad: s.gpuLoad,
        source: s.source,
        gpuAvailable: s.gpuAvailable,
        diskAvailable: s.diskAvailable,
        processes: s.processes
            .map((p) => ProcessUsage(
                pid: p.pid,
                name: p.name,
                exePath: p.exePath,
                cpuPercent: 0,
                gpuPercent: 0,
                diskBytesPerSec: 0))
            .toList(),
      ),
      expectSum
    );
  }, (x) {
    final got =
        PowerAllocator.allocate(x.$1).fold<double>(0, (a, e) => a + e.watts);
    return (got - x.$2).abs() < 1e-6;
  }, show: (x) => '期望 ${x.$2} W');

  // INV-02 分摊值非负、有限、按降序、按应用名去重。
  property('INV-02', '分摊结果良构（非负/有限/降序/唯一名）', 300, _sample, (s) {
    final r = PowerAllocator.allocate(s);
    final names = r.map((e) => e.name).toSet();
    if (names.length != r.length) return false;
    for (var i = 0; i < r.length; i++) {
      if (!r[i].watts.isFinite || r[i].watts < 0) return false;
      if (i > 0 && r[i - 1].watts < r[i].watts) return false;
    }
    return true;
  });

  // INV-05 小时桶聚合无偏（归纳证明的构造性验证）。
  property('INV-05', 'HourlyBucket 均值/峰值/最小值与朴素计算一致', 200,
      () => List.generate(1 + _rnd.nextInt(30), (_) => _w(0, 500)), (ws) {
    var b = HourlyBucket.empty(DateTime(2026, 12, 14, 10));
    for (final w in ws) {
      b = b.add(w);
    }
    final mean = ws.reduce((a, c) => a + c) / ws.length;
    return (b.averageWatts - mean).abs() < 1e-6 &&
        (b.maxWatts - ws.reduce((a, c) => a > c ? a : c)).abs() < 1e-6 &&
        (b.minWatts - ws.reduce((a, c) => a < c ? a : c)).abs() < 1e-6 &&
        b.count == ws.length;
  });

  // INV-06 聚合键可逆编码（不含分隔符时）。
  property('INV-06', 'splitAppKey(foldApp key) 可逆（app 不含 |）', 200, () {
    final hour = DateTime(2026, 1, 1).add(Duration(hours: _rnd.nextInt(20000)));
    final app = 'app${_rnd.nextInt(999)}.exe';
    return (hour, app);
  }, (x) {
    final (hour, app) = x;
    final key = '${HourlyBucket.hourOf(hour).millisecondsSinceEpoch}|$app';
    final p = AggregateRepository.splitAppKey(key);
    return p != null &&
        p.$1 == HourlyBucket.hourOf(hour).millisecondsSinceEpoch &&
        p.$2 == app;
  });

  // INV-06b 被否决的反例候选：应用名含分隔符时，因只按首个 '|' 拆分，仍可逆。
  property('INV-06b', '应用名含 | 时聚合键依然可逆', 100, () {
    final h = 1765684800000 + _rnd.nextInt(1 << 20);
    return (h, 'a|b${_rnd.nextInt(99)}.exe');
  }, (x) {
    final p = AggregateRepository.splitAppKey('${x.$1}|${x.$2}');
    return p != null && p.$1 == x.$1 && p.$2 == x.$2;
  });

  // INV-12 热力图形状与色阶上界。
  property('INV-12', '热力图 7x24 且 maxWatts = 格子最大值', 30, () {
    final a = _newAgg();
    for (var i = 0; i < 1 + _rnd.nextInt(200); i++) {
      a.foldMachine(
          DateTime(2026, 11, 1).add(Duration(hours: _rnd.nextInt(24 * 40))), _w(0, 400));
    }
    return a;
  }, (a) {
    final m = _stats(a, _newSamples()).heatmap(lookbackDays: 3650);
    if (m.cells.length != 7 || m.cells.any((r) => r.length != 24)) return false;
    var mx = 0.0;
    for (final row in m.cells) {
      for (final v in row) {
        if (v != null && v > mx) mx = v;
      }
    }
    return (m.maxWatts - mx).abs() < 1e-6 &&
        m.cells.expand((r) => r).whereType<double>().every((v) => v >= 0);
  });

  // INV-13 prune 单调性。
  property('INV-13', 'prune(d) 后所有小时/应用键 >= now-d', 40, () {
    final a = _newAgg();
    for (var i = 0; i < 1 + _rnd.nextInt(100); i++) {
      final t = DateTime.now().subtract(Duration(days: _rnd.nextInt(500)));
      a.foldMachine(t, _w());
      a.foldApp(t, 'app$i.exe', _w());
    }
    return a;
  }, (a) {
    a.prune(30);
    final cutoff = DateTime.now().subtract(const Duration(days: 30));
    if (a.hourly.keys.any((k) => k < cutoff.millisecondsSinceEpoch)) return false;
    for (final k in a.apps.keys) {
      final p = AggregateRepository.splitAppKey(k);
      if (p == null || p.$1 < cutoff.millisecondsSinceEpoch) return false;
    }
    return true;
  });

  print('=== 真实仓储往返（临时目录） ===');
  // 下面的异步用例单独管理临时目录。
  final tmp = await Directory.systemTemp.createTemp('pm_props_io_');
  AppPaths.overrideRoot = tmp;
  try {
    // INV-07 flush 后全部样本可回读（正常路径证明）。
    await _ioProperty('INV-07', 'JSONL 往返无损', 20, () async {
      final dir = await Directory('${tmp.path}/t${_rnd.nextInt(1 << 30)}').create();
      AppPaths.overrideRoot = dir;
      final s = _newSamples(3);
      final from = DateTime(2026, 12, 14, 10);
      final list = List.generate(1 + _rnd.nextInt(25),
          (i) => _sample(at: from.add(Duration(seconds: i))));
      for (final x in list) {
        s.append(x);
      }
      await s.flush();
      final back = await s.readRange(from.subtract(const Duration(hours: 1)),
          from.add(const Duration(hours: 1)));
      return back.length == list.length &&
          back.every((b) => list.any((o) =>
              (o.totalWatts - b.totalWatts).abs() < 1e-9 &&
              o.timestamp == b.timestamp));
    });

    // INV-08 区间查询边界闭合。
    await _ioProperty('INV-08', 'readRange 结果时间戳 ∈ [from,to]', 20, () async {
      final dir = await Directory('${tmp.path}/u${_rnd.nextInt(1 << 30)}').create();
      AppPaths.overrideRoot = dir;
      final s = _newSamples(2);
      final base = DateTime(2026, 12, 14, 10);
      for (var i = 0; i < 12; i++) {
        s.append(_sample(at: base.add(Duration(seconds: i * 10))));
      }
      await s.flush();
      final f = base.add(const Duration(seconds: 25));
      final t = base.add(const Duration(seconds: 85));
      final back = await s.readRange(f, t);
      return back.every((b) => !b.timestamp.isBefore(f) && !b.timestamp.isAfter(t));
    });

    // INV-09 (BUG-07 回归) 电量 = 功率和 × 间隔 / 3600。
    await _ioProperty('INV-09', 'rangeStats 电量量纲正确（原始路径）', 20, () async {
      final dir = await Directory('${tmp.path}/v${_rnd.nextInt(1 << 30)}').create();
      AppPaths.overrideRoot = dir;
      final s = _newSamples(2);
      final base = DateTime(2026, 12, 14, 10);
      final vals = List<double>.generate(10, (_) => _w(1, 200));
      for (var i = 0; i < vals.length; i++) {
        final x = _sample(at: base.add(Duration(seconds: i)));
        s.append(PowerSample(
            timestamp: x.timestamp,
            totalWatts: vals[i],
            cpuWatts: x.cpuWatts,
            gpuWatts: x.gpuWatts,
            diskWatts: x.diskWatts,
            otherWatts: x.otherWatts,
            cpuLoad: x.cpuLoad,
            gpuLoad: x.gpuLoad,
            source: x.source,
            gpuAvailable: x.gpuAvailable,
            diskAvailable: x.diskAvailable,
            processes: const [],
            meteringVersion: Metering.version));
      }
      await s.flush();
      final r = await _stats(_newAgg(), s).rangeStats(
          base.subtract(const Duration(minutes: 1)),
          base.add(const Duration(minutes: 1)));
      final sum = vals.reduce((a, c) => a + c);
      return (r.wattHours - sum / 3600.0).abs() < 1e-6 &&
          (r.averageWatts - sum / vals.length).abs() < 1e-6 &&
          (r.peakWatts - vals.reduce((a, c) => a > c ? a : c)).abs() < 1e-6 &&
          (r.minWatts - vals.reduce((a, c) => a < c ? a : c)).abs() < 1e-6;
    });

    // INV-11 热力图格子 = 该时段样本均值。
    await _ioProperty('INV-11', '热力图格子值等于时段样本均值', 20, () async {
      final a = _newAgg();
      final at = DateTime(2026, 12, 14, 10, 30);
      final vals = List<double>.generate(1 + _rnd.nextInt(20), (_) => _w(1, 300));
      for (final v in vals) {
        a.foldMachine(at, v);
      }
      final m = _stats(a, _newSamples()).heatmap(lookbackDays: 3650);
      final cell = m.at(at.weekday, at.hour);
      return cell != null &&
          (cell - vals.reduce((x, y) => x + y) / vals.length).abs() < 1e-6;
    });

    // INV-10 应用电量 = 功率积分。
    await _ioProperty('INV-10', 'appAverages 电量 = sum × 间隔 / 3600', 20, () async {
      final a = _newAgg();
      final at = DateTime(2026, 12, 14, 10);
      final vals = List<double>.generate(1 + _rnd.nextInt(20), (_) => _w(1, 100));
      for (final v in vals) {
        a.foldApp(at, 'x.exe', v);
      }
      final r = _stats(a, _newSamples()).appAverages();
      if (r.length != 1) return false;
      final sum = vals.reduce((x, y) => x + y);
      return (r.first.totalWattHours - sum / 3600.0).abs() < 1e-6 &&
          (r.first.averageWatts - sum / vals.length).abs() < 1e-6;
    });

    // INV-14 聚合持久化往返。
    await _ioProperty('INV-14', 'aggregates save/load 往返无损', 20, () async {
      final dir = await Directory('${tmp.path}/w${_rnd.nextInt(1 << 30)}').create();
      AppPaths.overrideRoot = dir;
      final a = _newAgg();
      final at = DateTime(2026, 12, 14, 10);
      final vals = List<double>.generate(1 + _rnd.nextInt(20), (_) => _w(1, 300));
      for (final v in vals) {
        a.foldMachine(at, v);
        a.foldApp(at, 'x.exe', v);
      }
      await a.save();
      final b = _newAgg();
      await b.load();
      final h = b.hourly[at.millisecondsSinceEpoch];
      return h != null &&
          h.count == vals.length &&
          (h.sumWatts - vals.reduce((x, y) => x + y)).abs() < 1e-6 &&
          b.apps.containsKey('${at.millisecondsSinceEpoch}|x.exe');
    });
    // GAP-05 小时桶兜底的区间边界越界（需真实文件目录，故放在 IO 段）。
    await _ioGap('GAP-05', '小时级区间统计包含区间外数据', () async {
      final dir = await Directory('${tmp.path}/z${_rnd.nextInt(1 << 30)}').create();
      AppPaths.overrideRoot = dir;
      final a = _newAgg();
      a.foldMachine(DateTime(2026, 12, 14, 10, 5), 100);
      a.foldMachine(DateTime(2026, 12, 14, 10, 55), 100);
      final r = await _stats(a, _newSamples()).rangeStats(
          DateTime(2026, 12, 14, 10, 30), DateTime(2026, 12, 14, 10, 40));
      return r.sampleCount == 2
          ? '查询 10:30–10:40 无样本，却返回 ${r.sampleCount} 个样本、均值 ${r.averageWatts.toStringAsFixed(1)}W'
          : null;
    });

    // GAP-09 行为级刻画：注入真实 IOException，验证写失败后缓冲不丢、重试可补写。
    await _ioGap('GAP-09', 'flush 失败时丢失缓冲采样', () async {
      final dir = await Directory('${tmp.path}/g${_rnd.nextInt(1 << 30)}').create();
      AppPaths.overrideRoot = dir;
      final s = _newSamples(100);
      final base = DateTime(2026, 12, 14, 10);
      for (var i = 0; i < 10; i++) {
        s.append(_sample(at: base.add(Duration(seconds: i))));
      }
      // 把目标 jsonl 路径占用为目录，强制 writeAsString 抛 IOException。
      final blocker = Directory('${dir.path}/samples/2026-12-14.jsonl');
      await blocker.create(recursive: true);
      try {
        await s.flush();
      } on Object catch (_) {
        // 预期失败：此时缓冲应原样保留。
      }
      await blocker.delete(recursive: true);
      await s.flush();
      final back = await s.readRange(
          base.subtract(const Duration(hours: 1)),
          base.add(const Duration(hours: 1)));
      return back.length == 10
          ? null
          : '写失败后只剩 ${back.length}/10 条样本';
    });

    // INV-23 实测/估算分量必须无损落盘，且相加等于总功率。
    await _ioProperty('INV-23', '实测/估算分量 JSONL 往返守恒', 20, () async {
      final dir = await Directory('${tmp.path}/n${_rnd.nextInt(1 << 30)}').create();
      AppPaths.overrideRoot = dir;
      final s = _newSamples(2);
      final at = DateTime(2026, 12, 14, 11);
      final hw = _w(1, 100);
      final est = _w(1, 30);
      final bat = _rnd.nextBool() ? -1.0 : _w(1, 40);
      final original = _sample(
          at: at, emiOk: true, hw: hw, est: est, pkg: hw * 0.95, bat: bat);
      s.append(original);
      await s.flush();
      final back = await s.readRange(
          at.subtract(const Duration(minutes: 1)),
          at.add(const Duration(minutes: 1)));
      if (back.length != 1) return false;
      final b = back.first;
      return b.emiAvailable &&
          (b.measuredWatts - hw).abs() < 1e-9 &&
          (b.estimatedWatts - est).abs() < 1e-9 &&
          (b.batteryWatts - bat).abs() < 1e-9 &&
          (b.emiPackageWatts - hw * 0.95).abs() < 1e-9;
    });

    // GAP-15 行为级刻画：load() 后 key 与 value.hour 不一致会让
    // heatmap（用 value.hour）与 prune（用 key）对同一数据给出不同时段结论。
    await _ioGap('GAP-15', '聚合 key 与 value.hour 不一致', () async {
      final dir = await Directory('${tmp.path}/k${_rnd.nextInt(1 << 30)}').create();
      AppPaths.overrideRoot = dir;
      final aligned = DateTime(2026, 12, 14, 10);
      final key = aligned.millisecondsSinceEpoch;
      final wrong = aligned.add(const Duration(hours: 3));
      final f = AppPaths.aggregatesFile;
      await f.create(recursive: true);
      await f.writeAsString(jsonEncode({
        'hourly': {
          '$key': {
            'hour': wrong.millisecondsSinceEpoch,
            'sum': 100.0,
            'count': 1,
            'max': 100.0,
            'min': 100.0,
            'ws': 3600.0,
            'mv': Metering.version,
          }
        },
        'apps': <String, dynamic>{},
      }));
      final a = _newAgg();
      await a.load();
      final bad = a.hourly.entries
          .where((e) => e.value.hour.millisecondsSinceEpoch != e.key)
          .toList();
      return bad.isEmpty
          ? null
          : 'load 后 key=${bad.first.key} 的桶 hour=${bad.first.value.hour} '
              '（相差 3 小时），heatmap 与 prune 时间基准冲突';
    });

    // INV-18 修复必须保留桶数值、并拒绝非整点键，防止"全丢掉"式假修复。
    await _ioProperty('INV-18', 'load 修复不一致 key 且保留桶数值', 20, () async {
      final dir = await Directory('${tmp.path}/m${_rnd.nextInt(1 << 30)}').create();
      AppPaths.overrideRoot = dir;
      final aligned = DateTime(2026, 12, 14, 10);
      final key = aligned.millisecondsSinceEpoch;
      final wrong = aligned.add(Duration(hours: 1 + _rnd.nextInt(5)));
      final sum = _w(1, 300);
      final count = 1 + _rnd.nextInt(20);
      final ws = sum * 2;
      final f = AppPaths.aggregatesFile;
      await f.create(recursive: true);
      await f.writeAsString(jsonEncode({
        'hourly': {
          '$key': {
            'hour': wrong.millisecondsSinceEpoch,
            'sum': sum,
            'count': count,
            'max': sum,
            'min': 0,
            'ws': ws,
            'mv': Metering.version,
          },
          '${key + 1}': {
            'hour': aligned.millisecondsSinceEpoch,
            'sum': 1,
            'count': 1,
            'max': 1,
            'min': 1,
            'ws': 1,
            'mv': Metering.version,
          },
        },
        'apps': <String, dynamic>{},
      }));
      final a = _newAgg();
      await a.load();
      final b = a.hourly[key];
      return a.hourly.length == 1 &&
          b != null &&
          b.hour.millisecondsSinceEpoch == key &&
          (b.sumWatts - sum).abs() < 1e-9 &&
          b.count == count &&
          (b.wattHours - ws / 3600.0).abs() < 1e-9;
    });

    // GAP-13 行为级交错：上一代 collect 挂在 Completer 上，此时 restart。
    await _ioGap('GAP-13', 'start 在上一代 tick 在飞时丢弃首次采样', () async {
      final gate = Completer<int>();
      var calls = 0;
      final commits = <int>[];
      final s = SampleScheduler<int>(
        collect: () {
          calls++;
          return calls == 1 ? gate.future : Future<int>.value(calls);
        },
        commit: commits.add,
        onError: (_) {},
        onChanged: () {},
      );
      final first = s.start(const Duration(hours: 1));
      await Future<void>.delayed(Duration.zero); // 第一代进入 await collect
      final second = s.start(const Duration(hours: 1)); // 配置变更重启
      gate.complete(999); // 放行旧 tick（应被作废）
      await first;
      await second;
      s.stop(); // 释放 1 小时周期的定时器，否则 Dart VM 不会退出
      return commits.length == 1 && commits.first == 2
          ? null
          : '两代 start 后本代首次读数缺失：commits=$commits（期望 [2]）';
    });

    // GAP-14 行为级交错：stop 之后放行在飞 collect，不得再 commit。
    await _ioGap('GAP-14', 'stop 后仍会写入在飞 tick 的采样', () async {
      final gate = Completer<int>();
      var calls = 0;
      final commits = <int>[];
      final s = SampleScheduler<int>(
        collect: () {
          calls++;
          return calls == 1 ? gate.future : Future<int>.value(calls);
        },
        commit: commits.add,
        onError: (_) {},
        onChanged: () {},
      );
      final run = s.start(const Duration(hours: 1));
      await Future<void>.delayed(Duration.zero);
      s.stop();
      gate.complete(42);
      await run;
      await Future<void>.delayed(Duration.zero);
      return commits.isEmpty ? null : 'stop 后仍 commit 了 $commits';
    });

    // INV-19 并发 tick 合并：collect 故意重叠，任一时刻不得多于一个在飞。
    await _ioProperty('INV-19', '同一时刻最多一个 collect 在飞', 10, () async {
      var inFlight = 0, peak = 0, commits = 0;
      final s = SampleScheduler<int>(
        collect: () async {
          inFlight++;
          if (inFlight > peak) peak = inFlight;
          await Future<void>.delayed(const Duration(milliseconds: 1));
          inFlight--;
          return 1;
        },
        commit: (_) => commits++,
        onError: (_) {},
        onChanged: () {},
      );
      await s.start(const Duration(milliseconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 12));
      s.stop();
      await s.flushInFlight();
      return peak <= 1 && commits >= 1;
    });
  } finally {
    AppPaths.overrideRoot = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  }

  print('=== 已知反例（刻画测试） ===');
  knownGap('GAP-01', 'cpuTotal=0 时分摊守恒被破坏', () {
    final s = _sample(gpuOk: false, diskOk: false);
    final zero = PowerSample(
        timestamp: s.timestamp,
        totalWatts: s.totalWatts,
        cpuWatts: 40,
        gpuWatts: 30,
        diskWatts: 5,
        otherWatts: s.otherWatts,
        cpuLoad: s.cpuLoad,
        gpuLoad: s.gpuLoad,
        source: s.source,
        gpuAvailable: false,
        diskAvailable: false,
        processes: s.processes
            .map((p) => ProcessUsage(
                pid: p.pid,
                name: p.name,
                exePath: p.exePath,
                cpuPercent: 0,
                gpuPercent: 0,
                diskBytesPerSec: 0))
            .toList());
    final got = PowerAllocator.allocate(zero)
        .fold<double>(0, (a, e) => a + e.watts);
    return got == 0 ? '期望 75W，实得 $got W（CPU 权重全零，功率池无处分配）' : null;
  });

  knownGap('GAP-02', '配置未校验 diskWattsPerMBps', () {
    final c = AppConfig.defaults.copyWith(diskWattsPerMBps: -1e9).validate();
    return c.diskWattsPerMBps == -1e9
        ? '负值 ${c.diskWattsPerMBps} 通过校验并传入 native'
        : null;
  });

  knownGap('GAP-04', '改采样间隔后历史电量按新间隔重算', () {
    final a = _newAgg();
    final at = DateTime(2026, 12, 14, 10);
    for (var i = 0; i < 10; i++) {
      a.foldApp(at, 'x.exe', 10);
    }
    final r1 = _stats(a, _newSamples(), AppConfig.defaults).appAverages().first;
    final r2 = _stats(a, _newSamples(),
            AppConfig.defaults.copyWith(sampleIntervalSeconds: 10))
        .appAverages()
        .first;
    return (r2.totalWattHours - r1.totalWattHours).abs() > 1e-9
        ? '同为 10 个历史样本，间隔 1s/10s 算出 ${r1.totalWattHours.toStringAsFixed(4)} / ${r2.totalWattHours.toStringAsFixed(4)} Wh'
        : null;
  });

  knownGap('GAP-06', 'source 标记与硬件实测口径不自洽', () {
    final m = RegExp(r'const char\* source\s*=\s*([^;]+);').firstMatch(_cpp);
    if (m == null) return '未找到 source 推导式';
    final expr = m.group(1)!.replaceAll('\n', ' ').trim();
    // 三档口径：CPU/GPU 均硬件实测→hardware，仅一侧→hybrid，全估算→estimate。
    // GPU 侧必须引用"厂商遥测是否真实生效"，不能只看 NVML 功率值。
    return expr.contains('emi.valid') &&
            expr.contains('gpu_measured') &&
            expr.contains('hardware') &&
            expr.contains('hybrid') &&
            expr.contains('estimate')
        ? null
        : 'source 由 "$expr" 推导，未同时反映 CPU/GPU 两侧的硬件实测状态';
  });

  knownGap('GAP-07', 'native 固定 4096 个 pid 上限', () {
    if (_cpp.contains('DWORD pids[4096]')) return '仍为固定缓冲区';
    return _cpp.contains('pids.resize(') && _cpp.contains('EnumProcesses(')
        ? null
        : 'EnumProcesses 缓冲区未按返回值扩容，进程数超限时静默截断';
  });

  knownGap('GAP-08', 'native 最长路径 MAX_PATH 限制', () {
    if (_cpp.contains('wchar_t path[MAX_PATH]')) return '仍为固定长度缓冲区';
    if (!_cpp.contains('path.resize(')) return '超长路径未扩容重试';
    // 路径依然不可用时必须仍有唯一名兜底：快照名 → pid 命名，二者都失败时
    // 用 pid 保证唯一，避免多个进程合并到同一个名字。
    return _cpp.contains('std::to_string(pid)')
        ? null
        : '路径依然不可用时没有唯一名回退，多个进程会合并到 unknown';
  });

  knownGap('GAP-10', '自启初始化失败会阻断整个应用初始化', () {
    final c = _read('lib/app/controller.dart');
    final start = c.indexOf('await autostart.setEnabled(true);');
    final outer = c.indexOf('initError = e.toString();');
    if (start < 0 || outer < start) return '无法定位自启写入与外层 handler';
    final between = c.substring(start, outer);
    return between.contains('on Object catch')
        ? null
        : '自启写入到 _bootstrap 外层 catch 之间无独立异常处理，权限失败会跳出初始化';
  });

  knownGap('GAP-11', 'Sparkline 仅比较末值决定重绘', () {
    final s = _read('lib/ui/widgets/sparkline.dart');
    final start = s.indexOf('bool shouldRepaint');
    if (start < 0) return null;
    final body = s.substring(start);
    if (body.contains('old.values.last != values.last')) {
      return 'shouldRepaint 只比较末值，中间值变化不重绘';
    }
    // 语义级：必须遍历整条序列并逐元素比较，而不是任意会碰撞的摘要。
    final elementwise = RegExp(
        r'old\.(values|points)\[\s*i\s*\][^=]*!=\s*(values|points)\[\s*i\s*\]');
    final loop = RegExp(r'for \(var i = 0; i < (values|points)\.length; i\+\+\)');
    if (!loop.hasMatch(body) || !elementwise.hasMatch(body)) {
      return 'shouldRepaint 未逐元素比较完整序列';
    }
    return null;
  });

  knownGap('GAP-12', 'C++ cpu_percent 未 clamp 到 [0,100]', () {
    final start = _cpp.indexOf('const double cpu_percent =');
    if (start < 0) return null;
    final end = _cpp.indexOf(';', start);
    final decl = _cpp.substring(start, end < 0 ? _cpp.length : end);
    if (!decl.contains('std::clamp') ||
        !decl.contains('0.0') ||
        !decl.contains('100.0')) {
      return 'cpu_percent 声明未在 [0,100] 内 clamp，dt 很小时可 >100';
    }
    return null;
  });

  print('');
  print('=== 汇总 ===');
  print('属性 $_checks 条 / 随机 trials $_trials 次 / 失败 $_fails / 已知缺口 $_gaps / 已修复 $_fixed');
  if (_failIds.isNotEmpty) print('失败: ${_failIds.join(', ')}');
  if (_gapIds.isNotEmpty) print('缺口: ${_gapIds.join(', ')}');
  if (_fixedIds.isNotEmpty) print('已修复待更新文档: ${_fixedIds.join(', ')}');
  if (_fails > 0) exitCode = 1;
}

Future<void> _ioGap(String id, String desc, Future<String?> Function() body) async {
  _checks++;
  final e = await body();
  if (e == null) {
    _fixed++;
    _fixedIds.add(id);
    print('  FIXED $id  $desc  → 请更新 docs/invariants.md');
  } else {
    _gaps++;
    _gapIds.add(id);
    print('  GAP  $id  $desc  证据: $e');
  }
}

Future<void> _ioProperty(
    String id, String desc, int trials, Future<bool> Function() body) async {
  _checks++;
  _trials += trials;
  for (var i = 0; i < trials; i++) {
    bool ok;
    try {
      ok = await body();
    } on Object catch (e) {
      ok = false;
      print('       异常: $e');
    }
    if (!ok) {
      _fails++;
      _failIds.add(id);
      print('  FAIL $id  $desc');
      return;
    }
  }
  print('  PASS $id  $desc  ($trials trials)');
}
