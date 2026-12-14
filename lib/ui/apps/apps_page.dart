import 'package:material_ui/material_ui.dart';

import '../../app/scope.dart';
import '../../app/theme.dart';
import '../../data/models/aggregate.dart';
import '../format.dart';
import '../widgets/stat_card.dart';

// 应用功耗：按选定窗口查询应用小时级聚合，按累计电量排序。
final class AppsPage extends StatefulWidget {
  const AppsPage({super.key});

  @override
  State<AppsPage> createState() => _AppsPageState();
}

class _AppsPageState extends State<AppsPage> {
  int _days = 7;

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    final typo = AppTypography.of(context);
    return AnimatedBuilder(
      animation: controller.sampling,
      builder: (context, _) {
        final now = DateTime.now();
        final from = _days == 0
            ? DateTime(now.year, now.month, now.day)
            : now.subtract(Duration(days: _days));
        final stats = controller.stats.appAverages(from: from, to: now);
        final total =
            controller.stats.appTotalAverageWatts(from: from, to: now);
        final max = stats.isEmpty ? 1.0 : stats.first.totalWattHours;

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text('统计窗口', style: typo.metricLabel),
                  const SizedBox(width: 12),
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 0, label: Text('今天')),
                      ButtonSegment(value: 7, label: Text('7 天')),
                      ButtonSegment(value: 30, label: Text('30 天')),
                      ButtonSegment(value: 3650, label: Text('全部')),
                    ],
                    selected: {_days},
                    onSelectionChanged: (v) => setState(() => _days = v.first),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              LayoutBuilder(builder: (context, c) {
                final w = c.maxWidth > 700 ? (c.maxWidth - 12) / 2 : c.maxWidth;
                return Wrap(spacing: 12, children: [
                  SizedBox(
                      width: w,
                      child: StatCard(
                        label: '应用数',
                        value: '${stats.length}',
                        icon: Icons.apps,
                      )),
                  SizedBox(
                      width: w,
                      child: StatCard(
                        label: '可分摊功率均值',
                        value: Fmt.watts(total),
                        unit: 'W',
                        icon: Icons.summarize,
                        caption: '各应用分摊之和，不含基础功耗',
                      )),
                ]);
              }),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('应用功耗排行（按累计电量）', style: typo.cardTitle),
                      const SizedBox(height: 4),
                      Text(
                        'CPU / GPU / 磁盘 多维度分摊，按进程占用比例分配对应分量功率；'
                        '条形长度表示累计电量，样本数过少的应用仅供参考；'
                        '统计含进行中的当前小时',
                        style: typo.caption,
                      ),
                      const SizedBox(height: 16),
                      if (stats.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(24),
                          child: Center(
                              child: Text('该窗口内暂无应用数据', style: typo.body)),
                        )
                      else
                        ...stats.take(30).map((e) => _Row(
                            stat: e,
                            fraction:
                                max <= 0 ? 0 : e.totalWattHours / max)),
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

final class _Row extends StatelessWidget {
  const _Row({required this.stat, required this.fraction});

  final AppPowerStat stat;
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
            child: Text(stat.appName,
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
            child: Text('${Fmt.watts(stat.averageWatts)} W',
                textAlign: TextAlign.right, style: typo.rowValue),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 90,
            child: Text('${Fmt.wattHours(stat.totalWattHours)} Wh',
                textAlign: TextAlign.right, style: typo.rowValue),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 80,
            child: Text('${stat.samples} 次',
                textAlign: TextAlign.right, style: typo.caption),
          ),
        ],
      ),
    );
  }
}
