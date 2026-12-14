import 'package:material_ui/material_ui.dart';

import '../../app/scope.dart';
import '../../app/theme.dart';
import '../format.dart';
import '../widgets/heatmap_grid.dart';
import '../widgets/stat_card.dart';

// 热力图：星期 × 小时 平均功耗，数据来自长期小时级聚合。
final class HeatmapPage extends StatefulWidget {
  const HeatmapPage({super.key});

  @override
  State<HeatmapPage> createState() => _HeatmapPageState();
}

class _HeatmapPageState extends State<HeatmapPage> {
  int _lookback = 90;

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    final typo = AppTypography.of(context);
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: controller.sampling,
      builder: (context, _) {
        final matrix = controller.stats.heatmap(lookbackDays: _lookback);
        var filled = 0;
        var sum = 0.0;
        for (final row in matrix.cells) {
          for (final v in row) {
            if (v != null) {
              filled++;
              sum += v;
            }
          }
        }
        // 覆盖时段太少时，「最高时段均值」只是零星几个样本的偶然结果，
        // 必须明确告知用户结论尚不可靠。
        final sparse = filled < 14;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text('回溯范围', style: typo.metricLabel),
                  const SizedBox(width: 12),
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 7, label: Text('7 天')),
                      ButtonSegment(value: 30, label: Text('30 天')),
                      ButtonSegment(value: 90, label: Text('90 天')),
                      ButtonSegment(value: 365, label: Text('1 年')),
                    ],
                    selected: {_lookback},
                    onSelectionChanged: (v) => setState(() => _lookback = v.first),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              LayoutBuilder(builder: (context, c) {
                final w = c.maxWidth > 900 ? (c.maxWidth - 24) / 3 : c.maxWidth;
                return Wrap(spacing: 12, runSpacing: 12, children: [
                  SizedBox(
                      width: w,
                      child: StatCard(
                        label: '最高时段均值',
                        value: Fmt.watts(matrix.maxWatts),
                        unit: 'W',
                        icon: Icons.local_fire_department,
                        caption: sparse ? '样本不足，仅供参考' : null,
                      )),
                  SizedBox(
                      width: w,
                      child: StatCard(
                        label: '有数据格',
                        value: '$filled / 168',
                        icon: Icons.grid_on,
                        caption: '星期 × 小时共 168 格',
                      )),
                  SizedBox(
                      width: w,
                      child: StatCard(
                        label: '时段均值',
                        value: filled == 0 ? Fmt.watts(0) : Fmt.watts(sum / filled),
                        unit: 'W',
                        icon: Icons.show_chart,
                      )),
                ]);
              }),
              if (sparse) ...[
                const SizedBox(height: 12),
                Card(
                  color: theme.colorScheme.tertiaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Icon(Icons.info_outline,
                            size: 18,
                            color: theme.colorScheme.onTertiaryContainer),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '仅 $filled 个时段有数据，覆盖不足两周的同一时段，'
                            '结论尚不可靠；继续运行将自动补全。',
                            style: typo.body.copyWith(
                                color: theme.colorScheme.onTertiaryContainer),
                          ),
                        ),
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
                      Text('功耗热力图（星期 × 小时）', style: typo.cardTitle),
                      const SizedBox(height: 4),
                      Text(
                        '每格为该时段的历史平均整机功耗；悬停查看数值，空白为无数据',
                        style: typo.caption,
                      ),
                      const SizedBox(height: 16),
                      HeatmapGrid(matrix: matrix),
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
