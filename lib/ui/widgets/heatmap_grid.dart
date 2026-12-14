import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';
import '../../data/models/aggregate.dart';
import '../format.dart';

const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

// 星期 × 小时 热力图：色阶由主题色派生，不硬编码主题相关颜色。
final class HeatmapGrid extends StatelessWidget {
  const HeatmapGrid({super.key, required this.matrix});

  final HeatmapMatrix matrix;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final typo = AppTypography.of(context);
    final base = theme.colorScheme.surfaceContainerHighest;
    final high = theme.colorScheme.primary;
    final max = matrix.maxWatts <= 0 ? 1.0 : matrix.maxWatts;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const SizedBox(width: 44),
            ...List.generate(24, (h) => Expanded(
                  child: Text(
                    h % 3 == 0 ? '$h' : '',
                    textAlign: TextAlign.center,
                    style: typo.caption,
                  ),
                )),
          ],
        ),
        const SizedBox(height: 6),
        ...List.generate(7, (d) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                SizedBox(
                  width: 44,
                  child: Text(_weekdays[d], style: typo.caption),
                ),
                ...List.generate(24, (h) {
                  final v = matrix.cells[d][h];
                  final t = v == null ? 0.0 : (v / max).clamp(0.0, 1.0);
                  final color = v == null
                      ? base.withValues(alpha: 0.35)
                      : Color.lerp(base, high, 0.15 + 0.85 * t)!;
                  return Expanded(
                    child: Tooltip(
                      message: v == null
                          ? '${_weekdays[d]} ${h.toString().padLeft(2, '0')}:00 · 无数据'
                          : '${_weekdays[d]} ${h.toString().padLeft(2, '0')}:00 · ${Fmt.watts(v)} W',
                      child: Container(
                        height: 26,
                        margin: const EdgeInsets.symmetric(horizontal: 1),
                        decoration: BoxDecoration(
                          color: color,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  );
                }),
              ],
            ),
          );
        }),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Text('低', style: typo.caption),
            const SizedBox(width: 6),
            ...List.generate(6, (i) => Container(
                  width: 22,
                  height: 12,
                  decoration: BoxDecoration(
                    color: Color.lerp(base, high, 0.15 + 0.85 * i / 5)!,
                    borderRadius: i == 0
                        ? const BorderRadius.horizontal(left: Radius.circular(3))
                        : i == 5
                            ? const BorderRadius.horizontal(
                                right: Radius.circular(3))
                            : BorderRadius.zero,
                  ),
                )),
            const SizedBox(width: 6),
            Text('高 · ${Fmt.watts(max)} W', style: typo.caption),
          ],
        ),
      ],
    );
  }
}
