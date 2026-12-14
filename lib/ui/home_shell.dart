import 'package:material_ui/material_ui.dart';

import '../app/scope.dart';
import '../app/theme.dart';
import 'apps/apps_page.dart';
import 'dashboard/dashboard_page.dart';
import 'heatmap/heatmap_page.dart';
import 'range/range_page.dart';
import 'settings/settings_page.dart';

final class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  static const _destinations = [
    NavigationRailDestination(
      icon: Icon(Icons.speed_outlined),
      selectedIcon: Icon(Icons.speed),
      label: Text('实时'),
    ),
    NavigationRailDestination(
      icon: Icon(Icons.apps_outlined),
      selectedIcon: Icon(Icons.apps),
      label: Text('应用'),
    ),
    NavigationRailDestination(
      icon: Icon(Icons.grid_on_outlined),
      selectedIcon: Icon(Icons.grid_on),
      label: Text('热力图'),
    ),
    NavigationRailDestination(
      icon: Icon(Icons.date_range_outlined),
      selectedIcon: Icon(Icons.date_range),
      label: Text('区间'),
    ),
    NavigationRailDestination(
      icon: Icon(Icons.settings_outlined),
      selectedIcon: Icon(Icons.settings),
      label: Text('设置'),
    ),
  ];

  static const _pages = [
    DashboardPage(),
    AppsPage(),
    HeatmapPage(),
    RangePage(),
    SettingsPage(),
  ];

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    final theme = Theme.of(context);
    final typo = AppTypography.of(context);
    return Scaffold(
      body: Row(
        children: [
          SafeArea(
            child: NavigationRail(
              selectedIndex: _index,
              onDestinationSelected: (i) => setState(() => _index = i),
              labelType: NavigationRailLabelType.all,
              destinations: _destinations,
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                  child: Row(
                    children: [
                      Text('实时功耗监控', style: typo.pageTitle),
                      const Spacer(),
                      AnimatedBuilder(
                        animation: controller.sampling,
                        builder: (_, _) {
                          final s = controller.sampling;
                          return Row(
                            children: [
                              if (controller.demoMode)
                                _Badge(
                                  text: '演示数据',
                                  color: theme.colorScheme.tertiary,
                                ),
                              if (s.current != null)
                                _Badge(
                                  text: s.current!.source.label,
                                  color: theme.colorScheme.secondary,
                                ),
                              const SizedBox(width: 8),
                              Icon(
                                s.running ? Icons.circle : Icons.error_outline,
                                size: 10,
                                color: s.running
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.error,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                s.running
                                    ? '采样中 · ${controller.config.sampleIntervalSeconds}s'
                                    : '已停止',
                                style: typo.rowValue,
                              ),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
                Expanded(child: IndexedStack(index: _index, children: _pages)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

final class _Badge extends StatelessWidget {
  const _Badge({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Chip(
          label: Text(text),
          backgroundColor: color.withValues(alpha: 0.14),
          side: BorderSide.none,
          visualDensity: VisualDensity.compact,
          labelStyle: AppTypography.of(context).caption.copyWith(color: color),
        ),
      );
}
