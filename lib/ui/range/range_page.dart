import 'package:material_ui/material_ui.dart';

import '../../app/scope.dart';
import '../../app/theme.dart';
import '../../data/models/aggregate.dart';
import '../format.dart';
import '../widgets/sparkline.dart';
import '../widgets/stat_card.dart';

// 区间平均功耗：自选起止时间，给出均值 / 峰值 / 最小值 / 累计电量。
final class RangePage extends StatefulWidget {
  const RangePage({super.key});

  @override
  State<RangePage> createState() => _RangePageState();
}

class _RangePageState extends State<RangePage> {
  late DateTime _from;
  late DateTime _to;
  Future<RangeStats>? _future;

  @override
  void initState() {
    super.initState();
    _to = DateTime.now();
    _from = _to.subtract(const Duration(hours: 1));
  }

  RangeStats _empty() => RangeStats(
        averageWatts: 0,
        peakWatts: 0,
        minWatts: 0,
        wattHours: 0,
        sampleCount: 0,
        from: _from,
        to: _to,
      );

  void _query() {
    final c = AppScope.of(context);
    setState(() {
      _future = c.stats.rangeStats(_from, _to);
    });
  }

  Future<void> _pick(bool isFrom) async {
    final initial = isFrom ? _from : _to;
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null) return;
    final picked =
        DateTime(date.year, date.month, date.day, time.hour, time.minute);
    setState(() {
      if (isFrom) {
        _from = picked;
      } else {
        _to = picked;
      }
    });
    _query();
  }

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    final typo = AppTypography.of(context);
    _future ??= controller.stats.rangeStats(_from, _to);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: () => _pick(true),
                icon: const Icon(Icons.event),
                label: Text('起始 ${_fmt(_from)}'),
              ),
              const Icon(Icons.arrow_forward),
              OutlinedButton.icon(
                onPressed: () => _pick(false),
                icon: const Icon(Icons.event),
                label: Text('结束 ${_fmt(_to)}'),
              ),
              const SizedBox(width: 8),
              ...[
                ('最近 1 小时', 1),
                ('最近 6 小时', 6),
                ('最近 24 小时', 24),
              ].map((e) => OutlinedButton(
                    onPressed: () {
                      setState(() {
                        _to = DateTime.now();
                        _from = _to.subtract(Duration(hours: e.$2));
                      });
                      _query();
                    },
                    child: Text(e.$1),
                  )),
              FilledButton.icon(
                onPressed: _query,
                icon: const Icon(Icons.refresh),
                label: const Text('刷新'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          FutureBuilder<RangeStats>(
            future: _future,
            builder: (context, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (snap.hasError) {
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('查询失败：${snap.error}', style: typo.body),
                  ),
                );
              }
              return _Result(stats: snap.data ?? _empty());
            },
          ),
        ],
      ),
    );
  }

  static String _fmt(DateTime d) =>
      '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

final class _Result extends StatelessWidget {
  const _Result({required this.stats});

  final RangeStats stats;

  @override
  Widget build(BuildContext context) {
    final typo = AppTypography.of(context);
    if (stats.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Center(
              child: Text('所选区间内暂无当前口径的采样数据', style: typo.body)),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(builder: (context, c) {
          final n = c.maxWidth > 900 ? 4 : 2;
          final w = (c.maxWidth - (n - 1) * 12) / n;
          return Wrap(spacing: 12, runSpacing: 12, children: [
            SizedBox(
                width: w,
                child: StatCard(
                    label: '区间平均功耗',
                    value: Fmt.watts(stats.averageWatts),
                    unit: 'W',
                    icon: Icons.show_chart)),
            SizedBox(
                width: w,
                child: StatCard(
                    label: '峰值',
                    value: Fmt.watts(stats.peakWatts),
                    unit: 'W',
                    icon: Icons.arrow_upward)),
            SizedBox(
                width: w,
                child: StatCard(
                    label: '最小值',
                    value: Fmt.watts(stats.minWatts),
                    unit: 'W',
                    icon: Icons.arrow_downward)),
            SizedBox(
                width: w,
                child: StatCard(
                    label: '累计电量',
                    value: Fmt.wattHours(stats.wattHours),
                    unit: 'Wh',
                    icon: Icons.battery_charging_full,
                    caption: stats.aggregated
                        ? '小时级聚合（仅完整覆盖的小时）'
                        : '${stats.sampleCount} 个采样点')),
          ]);
        }),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('区间趋势（悬停查看读数）', style: typo.cardTitle),
                const SizedBox(height: 12),
                Sparkline(
                  points: stats.trend,
                  emptyHint: '该区间不足两个数据点',
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
