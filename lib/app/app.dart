import 'package:material_ui/material_ui.dart';

import 'scope.dart';
import 'theme.dart';
import '../ui/home_shell.dart';

final class PowerMonitorApp extends StatelessWidget {
  const PowerMonitorApp({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    return MaterialApp(
      title: '实时功耗监控',
      debugShowCheckedModeBanner: false,
      theme: AppThemes.light,
      darkTheme: AppThemes.dark,
      themeMode: ThemeMode.system,
      home: controller.initError != null
          ? _FatalScreen(message: controller.initError!)
          : const HomeShell(),
    );
  }
}

final class _FatalScreen extends StatelessWidget {
  const _FatalScreen({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 48),
                const SizedBox(height: 16),
                const Text('初始化失败'),
                const SizedBox(height: 8),
                Text(message, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      );
}
