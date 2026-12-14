import 'package:flutter/widgets.dart';

import 'app/app.dart';
import 'app/controller.dart';
import 'app/scope.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = await AppController.init();
  runApp(AppScope(controller: controller, child: const PowerMonitorApp()));
}
