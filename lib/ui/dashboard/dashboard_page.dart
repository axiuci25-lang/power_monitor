import 'package:material_ui/material_ui.dart';

import '../../app/scope.dart';
import '../../app/theme.dart';
import '../../data/models/aggregate.dart';
import '../../domain/power_allocator.dart';
import '../format.dart';
import '../widgets/sparkline.dart';
import '../widgets/stat_card.dart';

final class DashboardPage extends StatelessWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    return AnimatedBuilder(
      animation: controller.sampling,
      builder: (context, _) {
        final s = controller.sampling;
        final cur = s.current;
        final watts = cur?.totalWatts ?? 0;
        final trend = [
          for (final e in s.recent)
            TrendPoint(time: e.timestamp, watts: e.totalWatts),
        ];
        final allocations =
            cur == null ? <AppPower>[] : PowerAllocator.allocate(cur);
        final err = s.lastError;
        final theme = Theme.of(context);
        final typo = AppTypography.of(context);

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (err != null)
                Card(
                  color: theme.colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text('采集异常：$err',
                        style: typo.body
                            .copyWith(color: theme.colorScheme.onErrorContainer)),
                  ),
                ),
              LayoutBuilder(builder: (context, constraints) {
                final count = constraints.maxWidth > 1000
                    ? 5
                    : (constraints.maxWidth > 600 ? 3 : 2);
                final width = (constraints.maxWidth - (count - 1) * 12) / count;
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    SizedBox(
                      width: width,
                      child: StatCard(
                        label: '当前整机功耗',
                        value: Fmt.watts(watts),
                        unit: 'W',
                        icon: Icons.bolt,
                        caption: cur == null ? '等待首次采样' : cur.source.label,
                      ),
                    ),
                    SizedBox(
                        width: width,
                        child: StatCard(
                          label: 'CPU',
                          value: Fmt.watts(cur?.cpuWatts ?? 0),
                          unit: 'W',
                          icon: Icons.memory,
                          caption: '负载 ${Fmt.percent(cur?.cpuLoad ?? 0)}',
                        )),
                    SizedBox(
                        width: width,
                        child: StatCard(
                          label: 'GPU',
                          value: Fmt.watts(cur?.gpuWatts ?? 0),
                          unit: 'W',
                          icon: Icons.videogame_asset,
                          caption: cur == null
                              ? '等待首次采样'
                              : '负载 ${Fmt.percent(cur.gpuLoad)} · '
                                  '${cur.gpuMeasured ? "厂商实测" : "按占用率估算"}',
                        )),
                    SizedBox(
                        width: width,
                        child: StatCard(
                          label: '磁盘',
                          value: Fmt.watts(cur?.diskWatts ?? 0),
                          unit: 'W',
                          icon: Icons.storage,
                          caption: '含约 0.4 W 静态功耗',
                        )),
                    SizedBox(
                        width: width,
                        child: StatCard(
                          label: '基础 + 内存',
                          value: Fmt.watts(cur?.otherWatts ?? 0),
                          unit: 'W',
                          icon: Icons.power,
                          caption: '屏幕、风扇、主板等，不分摊给应用',
                        )),
                  ],
                );
              }),
              if (cur?.emiAvailable == true) ...[
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('测量口径', style: typo.cardTitle),
                        const SizedBox(height: 8),
                        Text(
                            '硬件实测（Windows EMI：封装 + 内存）：'
                            '${Fmt.watts(cur!.measuredWatts)} W',
                            style: typo.caption),
                        Text('估算（固定基线 + 磁盘）：'
                            '${Fmt.watts(cur.estimatedWatts)} W',
                            style: typo.caption),
                        Text('CPU 封装实测 ${Fmt.watts(cur.emiPackageWatts)} W，'
                            '其中核心域实测 ${Fmt.watts(cur.emiCoresWatts)} W；'
                            '屏幕、风扇、主板等非 RAPL 域无 Windows 公开计量接口，按基线估算。',
                            style: typo.caption),
                        Text('GPU 功率：${cur.gpuMethod.isEmpty ? "按占用率估算" : cur.gpuMethod}'
                            '（${cur.gpuMeasured ? "厂商硬件遥测" : "估算"}）。'
                            'EMI 的 GPU 域实测仅 ${Fmt.watts(cur.emiGraphicsWatts)} W，'
                            '它只覆盖子域，不能代表核显总功耗，故未采用。',
                            style: typo.caption),
                        Text('进程 GPU 占用来自 Windows PDH，NVIDIA / AMD / Intel 通用。',
                            style: typo.caption),
                        if (cur.batteryWatts >= 0)
                          Text('电池侧整机实测 ${Fmt.watts(cur.batteryWatts)} W'
                              '（仅放电时可用，可据此在设置中校准基线）',
                              style: typo.caption),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('实时趋势（最近 ${trend.length} 次采样，悬停查看读数）',
                          style: typo.cardTitle),
                      const SizedBox(height: 12),
                      Sparkline(
                        points: trend,
                        emptyHint: '采样不足两点，稍候即出图',
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('当前应用功耗分摊', style: typo.cardTitle),
                      const SizedBox(height: 12),
                      if (allocations.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text('暂无进程数据', style: typo.body),
                        )
                      else
                        ...allocations.take(8).map((a) => _AppRow(
                              name: a.name,
                              watts: a.watts,
                              fraction: watts <= 0 ? 0 : a.watts / watts,
                            )),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

final class _AppRow extends StatelessWidget {
  const _AppRow(
      {required this.name, required this.watts, required this.fraction});

  final String name;
  final double watts;
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final typo = AppTypography.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 180,
            child: Text(name,
                style: typo.rowLabel, overflow: TextOverflow.ellipsis),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: fraction.clamp(0.0, 1.0),
                minHeight: 8,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
              ),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 80,
            child: Text('${Fmt.watts(watts)} W',
                textAlign: TextAlign.right, style: typo.rowValue),
          ),
        ],
      ),
    );
  }
}
