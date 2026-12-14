#ifndef POWER_COLLECTOR_PLUGIN_H_
#define POWER_COLLECTOR_PLUGIN_H_

#include <flutter/flutter_engine.h>

namespace power_monitor {
// 注册采集 MethodChannel，需在 RegisterPlugins 之后调用。
void RegisterPowerCollector(flutter::FlutterEngine* engine);
}  // namespace power_monitor

#endif  // POWER_COLLECTOR_PLUGIN_H_
