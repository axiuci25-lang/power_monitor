import 'package:material_ui/material_ui.dart';

import 'controller.dart';

// 通过 InheritedNotifier 暴露控制器：只在配置/自启状态变化时重建依赖者。
final class AppScope extends InheritedNotifier<AppController> {
  const AppScope({
    super.key,
    required AppController controller,
    required super.child,
  }) : super(notifier: controller);

  static AppController of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
