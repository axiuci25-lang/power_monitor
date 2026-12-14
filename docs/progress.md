# 实时功耗监控（Windows + Flutter）— 进度

## 目标
Windows 桌面端实时功耗监控：实时整机功耗、应用平均功耗、功耗热力图、区间平均功耗。
Flutter 默认 Material 3 主题（跟随系统深浅色）。默认开机自启，界面内提供开关按钮可关闭。

## 技术决策（已确认）

| 项 | 决策 | 说明 |
|---|---|---|
| 功耗数据来源 | 混合：优先 NVML 硬件读数，不支持则回退 TDP 估算 | UI 标注「硬件读数/混合读数/估算值」 |
| 应用功耗分摊 | CPU + GPU + 磁盘 多维度分摊后求和 | 维度不可用时按 CPU 权重二次分摊 |
| 采集层实现 | 原生 C++ 插件 + MethodChannel | 通道 `com.pcxx.power_monitor/collector` |
| 开机自启 | 注册表 `HKCU\...\CurrentVersion\Run`，首启写入，按钮可关 | 以真实注册表值为唯一事实来源 |
| 存储 | 纯 Dart：按天 JSONL 原始采样 + JSON 小时级/应用级聚合 | 零原生依赖，避免额外 DLL 与编译风险（原计划 SQLite 已替换） |
| UI 库 | `package:material_ui/material_ui.dart`（Flutter 3.50 起为推荐库） | `package:flutter/material.dart` 已弃用 |
| 采样间隔 | 1 秒（默认，可在设置中改） | 批量 10 条落盘 |
| 数据保留 | 原始采样 7 天；小时级聚合 365 天 | 控制体积同时保留长期趋势 |
| 热力图 | 星期 × 小时（7×24）平均功耗矩阵 | 来自小时级聚合 |
| 区间平均 | 自选起止时间，给出均值 / 峰值 / 最小值 / 累计电量 | 原始过期时用小时桶兜底 |

## 目录结构

```
power_monitor/
  lib/
    main.dart
    app/          app.dart / scope.dart / theme.dart / controller.dart
    core/         config.dart / errors.dart / logger.dart / paths.dart
    platform/     power_channel.dart / autostart.dart
    data/
      models/     power_sample.dart / aggregate.dart
      repositories/ sample_repository.dart / aggregate_repository.dart
    domain/       sampling_service.dart / power_allocator.dart / statistics_service.dart
    ui/
      home_shell.dart
      widgets/    stat_card.dart / sparkline.dart / heatmap_grid.dart
      dashboard/ apps/ heatmap/ range/ settings/   各页面
  windows/runner/
    flutter_window.cpp           注册插件
    power_collector_plugin.h/.cpp  原生采集
    CMakeLists.txt              新增源文件、psapi.lib、/utf-8
  test/widget_test.dart         分摊与聚合单元测试
  docs/progress.md
```

## 模块清单与状态

| # | 模块 | 状态 |
|---|---|---|
| 1 | 环境校验与脚手架 | ✅ Flutter 3.50.3（本机已有）+ VS BuildTools 17.14.46 |
| 2 | 主题与基础框架 | ✅ Material 3 seed 0xFF6750A4、深浅色跟随系统、NavigationRail 5 页 |
| 3 | 原生采集插件 | ✅ Win32 进程 CPU 时间 / IO 计数器 / GetSystemTimes / NVML 动态加载 |
| 4 | 存储与迁移 | ✅ JSONL + 小时/应用聚合，批量写入与过期清理 |
| 5 | 采样调度服务 | ✅ 定时、防重入、异常不中断、能力探测与演示数据降级 |
| 6 | 实时仪表盘 | ✅ 当前功耗、分量、趋势折线、当前应用分摊 |
| 7 | 应用平均功耗 | ✅ 窗口筛选、排行、平均 W 与累计 Wh |
| 8 | 热力图 | ✅ 7×24 矩阵、回溯范围、色阶图例、悬停数值 |
| 9 | 区间平均功耗 | ✅ 起止时间选择 + 均值/峰值/最小值/累计电量 |
| 10 | 开机自启 | ✅ 首启写注册表、开关按钮、状态回读 |
| 11 | 编译与冒烟验证 | ✅ `flutter analyze` 0 issue；`flutter build windows` 成功；exe 启动并产出真实采样 |

## 环境

- Flutter 3.50.3 stable，位于 `C:\Users\MECHREVO\flutter_sdk\flutter`
- 已安装 VS 2022 BuildTools 17.14.46（MSVC 14.44.35207 + Windows SDK 10.0.26100.0）
- 构建命令：`flutter build windows`
- 产物：`build/windows/x64/runner/Release/power_monitor.exe`
- 数据目录：`%APPDATA%\power_monitor`

## 验证结果（已实测）

1. `flutter analyze` → No issues found
2. `flutter build windows` → `√ Built ... power_monitor.exe`
3. 启动 exe 后：
   - `config.json` 生成，`autostartInitialized: true`
   - `samples/2026-12-14.jsonl` 持续写入真实采样（1 秒/条，含 CPU/磁盘分量）
   - 注册表 `PowerMonitor` 值写入成功，指向 release exe
   - 本机无 NVML 可用，`src` 正确降级为 `estimate`、`gpuOk:false`
   - 运行 10 分钟后：580 条原始采样、`aggregates.json` 已持久化小时桶与真实应用名（DoubaoWork.exe / WorkBuddy-app.exe 等）
4. 领域逻辑等价断言（纯 Dart 直跑）全部 PASS：多维分摊守恒、维度降级、同名合并、空进程、小时桶统计、聚合键拆分

编译过程中修掉的两个真实问题：C++ 中文注释在 936 代码页下触发 C4819（加 `/utf-8`），以及 `std::max` 的 `DWORD`/`unsigned int` 类型不匹配。

## 已知边界与待办

- **Intel RAPL / Power Gadget 未实现**：需签名驱动或 Intel 官方 DLL；当前"硬件读数"路径仅覆盖 NVIDIA NVML，CPU 与整机始终是 TDP 估算。要更准的 CPU 实测需另接 RAPL。
- **电池放电速率未实现**：WMI 方案仅笔记本有效，未纳入首版。
- **进程级 GPU 占用仅 NVIDIA 可用**；无 NVML 时 GPU 分量按 CPU 权重二次分摊。
- **托盘常驻未实现**：首版关闭窗口即退出；如需后台常驻需加托盘插件。
- **自启指向当前 exe 路径**：调试/移动目录后需在设置里重新开关一次刷新路径。
- 估算模式误差可达 ±20~40%，UI 已标注来源；TDP 参数可在设置中调整。

## 测试

`test/widget_test.dart` 覆盖：多维度分摊守恒、维度降级二次分摊、同名进程合并、空进程、小时桶统计、聚合键拆分。

注意：本环境下 `flutter test` 会卡住（Flutter 工具启动时做网络检查，两次分别挂起 15 分钟和 8 分钟后被终止），因此改用了不依赖测试引擎的纯 Dart 断言完成同等验证。要跑 `flutter test` 需先解决工具链的网络访问。

## 第二轮：不变量审计、属性测试与极限优化调研

- `test/properties.dart`：自包含属性测试套件，`dart run test/properties.dart`，35 条属性 / 1290 次随机试验 / 0 失败 / 11 个已确认缺口。
  - `BUG-01..12` 把本轮之前修过的每个 bug 变成回归属性（`/utf-8`、`std::max` 类型、相对 import、自引用 typedef、缺 import、`didChangeDependencies`、`material.dart` 弃用、`engine->messenger()`、首屏空结果等）。
  - `INV-*` 对隐式不变量做生成式验证，覆盖真实临时目录下的 JSONL/聚合往返。
  - `GAP-*` 是刻画测试：断言反例当前确实存在，修好后打印 `FIXED` 提醒更新文档。
- `docs/invariants.md`：14 条已证明不变量（含等式/归纳证明）、11 个可执行反例、1 个被形式化检验否决的反例候选、修复优先级表。
- `docs/optimization.md`：实测基线（安装包 28 MB 拆解、内存 258.87 MB、CPU 2.656%，含 60 秒采样对照实验）、不改架构的 7 项优化、三个 100 倍的可行性判定、BibaYanji 与 Windows EMI/RAPL/ETW/E3 调研、演进路线。
- 为让属性测试覆盖真实仓储，`lib/core/paths.dart` 增加仅供测试注入的 `AppPaths.overrideRoot`（生产恒为 null）。
- 本轮未改业务逻辑；发现的 11 个缺口已全部记录，按 P0/P1/P2 排期，未擅自修复。
- `flutter analyze` 仍为 No issues found。

## 第三轮：修复 P0 三个缺口（FIXED 验证通过）

- `lib/domain/power_allocator.dart`：CPU 权重全零时按进程均分 CPU 池，守恒由条件成立升级为无条件成立。
- `lib/data/repositories/sample_repository.dart`：新增 `_DayBatch`，`flush()` 先快照不清空，按日文件写成功后逐个移除样本；失败保留未写部分且不重复已写部分。
- `lib/app/controller.dart`：首启自启写入独立 try/catch，权限失败只记日志，不阻断 `sampling.start`。
- `test/properties.dart`：新增 `INV-01b`（权重全零守恒，200 trials）；`GAP-09` 升级为行为级刻画（把 `.jsonl` 路径占用为目录注入真实 `PathAccessException`，重试后读回 10/10 条）；`GAP-10` 改为精确检测独立异常处理。
- `docs/invariants.md`：I01 证明升级、反例表移除已修三项、新增「已修复的 P0 缺口」章节。
- 验证：`dart run test/properties.dart` → 36 条属性 / 1490 trials / 0 失败 / **3 个 FIXED**（GAP-01、GAP-09、GAP-10）/ 8 个剩余缺口；`flutter analyze` No issues found；`flutter build windows` 重编译成功。

## 第四轮：修复 P1 三个缺口

- `core/config.dart`：`validate()` 补 `diskWattsPerMBps ∈ [0,10]`；`windows/runner/power_collector_plugin.cpp` 的 `GetDouble` 加 `isfinite` 过滤与参数级 clamp（Dart/native 双边界）。
- `data/models/power_sample.dart`：新增 `intervalSeconds` + `withInterval`，JSONL 存 `dt`，采样当时固化真实间隔。
- `data/models/aggregate.dart`：`HourlyBucket`/`AppPowerAccumulator` 新增 `wattSeconds`（`ws`），`add(w, Δ)` 直接累加能量；`RangeStats` 新增 `aggregated` 标记。
- `data/repositories/aggregate_repository.dart`、`domain/sampling_service.dart`：fold 传递真实 Δ。
- `domain/statistics_service.dart`：能量一律取数据自带 `wattSeconds`，不再用当前配置解释历史；`_rangeFromBuckets`/`appAverages` 只纳入完整覆盖 `[from,to]` 的小时桶。
- `ui/range/range_page.dart`：聚合结果显示"小时级聚合（仅完整覆盖的小时）"提示。
- `docs/invariants.md`：I09/I10 证明更新、新增 I15、反例表移除已修三项、新增「已修复的 P1 缺口」章节。
- 编译期修掉一个 C4456（变量名遮蔽，/WX 视为错误）。
- 验证：`dart run test/properties.dart` → 36 条属性 / 1490 trials / 0 失败 / **6 个 FIXED**（P0 三项 + P1 三项）/ 5 个剩余 P2 缺口；`flutter analyze` No issues found；`flutter build windows` 成功；启动新 exe 冒烟确认 `dt:1.0` 落盘、`aggregates.json` 含 148 个 `ws` 字段。

## 第五轮：修复 P2 的 GAP-06 / GAP-07 / GAP-08

- `windows/runner/power_collector_plugin.cpp`：
  - `source` 改由 `(gpu_power >= 0 && gpu_available)` 推导，与分摊降级模式自洽；磁盘分量为估算不参与判断。
  - `EnumProcesses` 缓冲区改 `std::vector<DWORD>` 并按需 `resize`（最多 10 次，上限 524288 PID），不再静默截断。
  - 进程映像路径改 `std::vector<wchar_t>`，长路径按 `path_size` 扩容重试；仍失败时用 `pid:<n>` 唯一名，杜绝合并到 `unknown`。
- `test/properties.dart`：三处刻画测试升级为语义级（正则提取 source 推导式、检查动态扩容与唯一名回退），而非脆弱的精确字符串匹配。
- `docs/invariants.md`：反例表移除已修三项、修复优先级更新、新增「已修复的 P2 缺口」章节。
- 验证：`dart run test/properties.dart` → **9 个 FIXED / 0 失败 / 2 个剩余缺口（GAP-11、GAP-12）**；`flutter analyze` No issues found；`flutter build windows` 成功；启动新 exe 冒烟 12 秒确认采集链路正常。

## 第六轮：收掉最后两个 P2，全部反例归零

- `lib/ui/widgets/sparkline.dart`：`shouldRepaint` 由只比 `values.last` 改为先判颜色/长度、再逐元素遍历比较，中间值变化不再漏绘（O(n)，n 上限为 maxRecent）。
- `windows/runner/power_collector_plugin.cpp`：`cpu_percent` 外包 `std::clamp(..., 0.0, 100.0)`，钳住 dt 抖动或计数溢出导致的 >100；`dt ≥ 0.001`、`cores ≥ 1` 已由上游保证。
- `test/properties.dart`：GAP-11/12 升级为语义级刻画（提取 `shouldRepaint` 方法体要求完整遍历与逐元素比较；截取 `cpu_percent` 声明体要求 `std::clamp` 与双边界），不再是精确字符串匹配。
- `docs/invariants.md`：新增 I16（cpuPercent 上界证明）、I17（重绘判定等价于序列逐元素相等证明）；反例表清零，优先级表全部标记已修复，第六节补两条 FIXED 证据。
- 验证：`dart run test/properties.dart` → **36 条属性 / 1490 trials / 0 失败 / 0 已知缺口 / 11 个 FIXED**；`flutter analyze` No issues found；`flutter build windows` 成功；启动新 exe 冒烟，JSONL 持续写入含 `dt:1.0` 的真实采样（2890 行），确认 clamp 未破坏采集链路。
- 剩余：3 个并发交错反例（`start` 丢首次采样、`stop` 后仍写入、聚合 key 与 `value.hour` 不一致）仍为源码级记录，尚未写成 GAP 测试 → 第七轮已收口。

## 第七轮：3 个并发交错反例（先刻画、后修复、再升级为行为级）

- 先加 GAP-13/14/15 并实测到 3 个 GAP 证据（源码级两条 + `aggregates.json` 损坏文件行为级一条）。
- 新增 `lib/domain/sample_scheduler.dart`（纯 Dart，不依赖 Flutter 引擎）：代际令牌、在飞 tick 合并、start 排空上一代再强制本代首次读数、唯一写入点前做 `_isCurrent` 校验且校验与 commit 间无 await。
- `lib/domain/sampling_service.dart` 重写为数据搬运层：委托 scheduler，`commit` 同步，落盘改 `_background` fire-and-forget 并单独记录异常；`flushAll` 先 `flushInFlight()`。
- `lib/data/repositories/aggregate_repository.dart` 的 `load()`：非整点键丢弃、整点键但 `value.hour` 不符时以键为准重建桶并保留全部数值，`apps` 键同样校验整点前缀；修复/拒绝均打结构化日志。
- `test/properties.dart`：GAP-13/14 升级为 `Completer` 驱动的确定性行为级交错；新增 `INV-18`（修复保留数值、拒绝非整点键，20 trials）、`INV-19`（1 ms 周期 + 1 ms collect 故意重叠，peak ≤ 1，10 trials）。修掉一处测试自身缺陷：未 `stop()` 的 1 小时定时器会让 Dart VM 不退出。
- `docs/invariants.md`：新增 I18~I21 形式化证明、第二节记录三条刻画前证据、第三节优先级表补齐、新增第七节。
- 验证：`dart run test/properties.dart` → **41 条属性 / 1520 trials / 0 失败 / 0 已知缺口 / 14 个 FIXED**（含新增 3 个）；`flutter analyze` No issues found；`flutter build windows` 成功；启动新 exe 冒烟约 2 分钟，JSONL 由 2890 增至 2990 行、`aggregates.json` 在 17:20 正常写入且 `key` 与 `hour` 一致，确认调度器重写未破坏真实采集链路。

## 第八轮：测量不准 → 改用公开稳定的 Windows EMI 硬件计量

- 用户反馈"测量还是不准确，选公开稳定方案，像笔吧验机那样"。调研确认笔吧验机 `SensorMonitorService.cs` 走 LibreHardwareMonitor + PawnIO Ring0 驱动读 Intel RAPL MSR；Win11 上 Windows 自带 PPM 驱动已通过官方 EMI 设备接口公开**同一组计数器**，无需驱动/管理员/.NET。
- 本机实测：Intel Core Ultra 7 256V + Intel Arc 140V 核显（无 NVIDIA，NVML 永久不可用）+ 电池 + 非管理员；EMI V2 `Microsoft/PPM` 设备，4 通道 `RAPL_Package0_PKG/DRAM/PP0/PP1`。双句柄实验证明 `AbsoluteEnergy` 是全局累计计数器，多客户端不分摊；独立探针与应用同期读数一致。
- 新增 `windows/runner/emi_meter.h`（枚举/元数据/通道定位/能量差换算/首次基线/Lunar Lake S0ix 异常丢弃）与 `windows/runner/battery_meter.h`（电池放电速率交叉校验，仅放电时有效）。
- `power_collector_plugin.cpp` 功率模型改为 `cpuW = PKG − PP1`、`gpuW = PP1 + NVML 独显`、`otherW = 基线 + DRAM 实测`，杜绝核显重复计入；`source` 新增 `hardware`；能力探测新增 `emi/emiModel/emiChannels`。CMake 链接 `setupapi.lib`。
- 顺带修掉 3 个真实精度 bug：`SystemCpuLoad()` 用累计比值（cpuLoad 恒定 0.1603）→ 改相邻增量；磁盘系数 `0.35 W/(MB/s)`/20 W 上限（普通 I/O 把总功率虚增到 56 W）→ 改 `0.01` / 8 W，并在 `core/config.dart` 加 `configVersion=2` 自动迁移旧 `0.35`；GPU 估算对核显重复计入 → 由 EMI 拆分。
- Dart 侧：`PowerSample` 增 `emiAvailable/emiPackageWatts/measuredWatts/estimatedWatts/batteryWatts` 及 JSONL `emi/emiPkg/hw/est/bat`；`CollectorCapabilities` 增 EMI 字段；仪表盘新增「测量口径」卡片分列实测与估算；设置页显示 EMI 能力与通道名。
- `test/properties.dart` 新增 `BUG-15/16/17/18`、`INV-22`（pWh→W 换算 200 trials）、`INV-23`（新字段 JSONL 往返守恒 20 trials）。
- 新增 `docs/metering.md`：根因清单、方案对比、实测证据、精度边界与后续升级路径；`tool/emi_probe.cpp` / `emi_probe2.cpp` 保留为可复现诊断源码（编译产物已清理）。
- 验证：`dart run test/properties.dart` → **47 条属性 / 1740 trials / 0 失败 / 0 缺口 / 14 FIXED**；`flutter analyze` No issues found；`flutter build windows` 成功；真实运行 JSONL 出现 `src:"hardware"`、`emi:true`、`emiPkg` 与探针一致、`cpuLoad` 0.14–0.63 正常波动、`diskW` 0.06–0.12 W、`bat:-1`（接 AC 正确不可用）、`config.json` 自动迁移 `diskWattsPerMBps:0.01` + `configVersion:2`。
- 剩余精度边界：EMI 只覆盖 RAPL 域，屏幕/风扇/SSD 等仍需固定基线估算；墙插侧整机真值与"每进程真实焦耳"无 Windows 公开接口。已提供电池侧读数作为拔电时的独立校准依据。

## 第九轮：GPU 测不出来 → 做成 NVIDIA/AMD/Intel 三家通用

- 用户反馈 `gpuW` 显示 0、要求"无论如何搞出来"，并追加"换成通用型，nai 三家卡都行"。
- 根因：`gpuW` 取 EMI 的 `RAPL_Package0_PP1`，Intel 上游 patch 证实 Meteor/Lunar Lake 上 PP1 在 GPU 电源门控时恒 0（LNL 失败率 8/20）；`gpuAvailable`（进程级 GPU 占用）绑死 NVML，本机是 Intel Arc 140V 核显故恒 false。
- 新增 `windows/runner/gpu_power.h`：
  - `IgclPower`（Intel）：动态加载 `ControlLib.dll`，`ctlInit(USE_LEVEL_ZERO) → ctlEnumerateDevices → ctlEnumPowerDomains → ctlPowerGetEnergyCounter`，µJ/µs 差分直接得 W，首次建基线、丢弃 0→非 0 跳变与 >500 W 异常。
  - `AdlPower`（AMD）：`atiadlxx.dll` 的 `ADL2_New_QueryPMLogData_Get`，`ADLPMLogDataOutput.sensors[id].value` 为整瓦，按 `ASIC_POWER(23) → GFX_POWER(30) → BOARD_POWER(73) → SOC_POWER(17)` 取有效值；`iBusNumber<0` 判 APU 核显。
  - NVIDIA 沿用 `nvml_.PowerWatts()`。三者可同时生效、逐路求和。
- 新增 `windows/runner/gpu_engine_pdh.h`：PDH `\GPU Engine(*)\Utilization Percentage`（Win10 1709+ 公开接口、无需管理员），从实例名 `pid_<PID>_luid_...` 解析 pid，按最忙引擎取 max（对齐任务管理器），整卡取全局 max。**跨厂商通用**，取代 NVML 独占的进程级 GPU 占用；CMake 加 `pdh.lib`。
- `power_collector_plugin.cpp`：按 `inside_cpu_package` 区分核显/独显，`cpuW = PKG − Σ(封装内 GPU 实测)`、`gpuW = Σ(封装内) + Σ(独显)`，严格守恒；无厂商遥测时用**真实 PDH GPU 利用率** × `gpuTdp` × 0.35 估算并钳在 PKG 一半内，保证卡片不为 0 且标 `estimate(pdh)`；`source` 升级为 CPU/GPU 两侧硬件状态的三档判定。
- Dart 侧：`PowerSample` 增 `gpuMeasured/gpuMethod`（JSONL `gm/gmeth`），`CollectorCapabilities` 增 `igcl/adl/processGpuPdh/gpuPowerMethods`；仪表盘 GPU 卡片与「测量口径」显示来源，设置页显示三家能力标记。
- `test/properties.dart` 新增 `BUG-19/20/21`、`INV-24`（三家拆分守恒 200 trials），并把 `GAP-06` 刻画从旧 NVML 变量名升级为三档 source 语义。
- `docs/metering.md` 新增第六节「GPU 通用型」：三家 ABI、单位、不重复计入证明、实测证据、仍无解的每进程 GPU 焦耳边界；`tool/igcl_probe.cpp` 保留为可复现诊断源码。
- 验证：`dart run test/properties.dart` → **51 条属性 / 1940 trials / 0 失败 / 0 缺口 / 14 FIXED**；`flutter analyze` No issues found；`flutter build windows` 成功（修掉 `PDH_MORE_DATA` 需 `pdhmsg.h`、`std::min` 类型不匹配两处编译错误）。
- 实测：IGCL 探针 `ctlInit=0`、1 设备 1 电源域、1 秒差分得 **0.2636 W**；应用 `gpuOk:true / gm:true / gmeth:"igcl "` / `src:"hardware"`，`gpuW` 0.0638–0.3640 W 与 `gpuLoad` 相关系数 0.362（随负载变化），`cpuW + gpuW − emiPkg` 最大误差 0.000000000 W。AMD/NVIDIA 路径本机休眠但 ABI 已按 LHM/PresentMon/ADL SDK 对齐并编译通过，换机自动启用。

## 第十轮：按交接文档落实用户点名的四项 + 换图标

用户要求「按交付文档做，并把图标改得更契合」。本轮逐条处理 6.1~6.4，并全部实跑验证。

- **计量口径升到 v3**（`windows/runner/power_collector_plugin.cpp` 的 `kMeteringVersion` 与 `lib/core/metering.dart` 的 `Metering.version` 同步为 3）：
  - 核显不再采信 EMI `PP1`。实测证据：PP1 与 IGCL 逐秒读数**完全一致**（同源 RAPL 域），说明 PP1 在 Lunar Lake 上并未独立反映核显功耗，继续采信会让 GPU 恒显 0 W 并把全部封装功率错算进 CPU。
  - 降级判据改为 `in_pkg < max(估算 × 0.15, 0.5 W)`：只比「估算的 15%」在用户把 `gpuTdpWatts` 配得很低时永不触发，标签会继续谎称实测。
  - 磁盘加入 `kDiskIdleWatts = 0.4` 静态功耗；此前无 I/O 时恒为 0 属低估。
  - 历史数据按口径隔离：`rangeStats` 过滤 `meteringVersion != 当前` 的原始样本，`AggregateRepository.load()` 直接丢弃口径不符的小时桶；清洗前已生成 `aggregates.json.bak`。
- **字体统一**：`lib/app/theme.dart` 新增 `AppTypography` ThemeExtension（pageTitle / cardTitle / metricLabel / metricValue / metricUnit / rowLabel / rowValue / caption / body 九个语义角色），数值角色挂 `FontFeature.tabularFigures()` 防止实时刷新时读数左右抖动；`lib/ui/format.dart` 的 `Fmt` 统一功率 1 位、电量 2 位、百分比取整，各页面不再自行 `toStringAsFixed`。
- **实时坐标与悬停读数**：`lib/ui/widgets/sparkline.dart` 补 Y 轴刻度与 X 轴首尾时间，`MouseRegion` 驱动十字线 + 圆点 + tooltip（实测显示 `19:35:46 / 12.3 W`）；Y 轴下限夹到 0，避免刻出 `-1` 这种不可能的功耗。
- **窗口与常驻**：`windows/runner/main.cpp` 修正**双重 DPI 缩放**（`SPI_GETWORKAREA` 在 DPI 感知进程返回物理像素，`Win32Window::Create` 又乘 `dpi/96`，150% 缩放下窗口放大一倍溢出屏幕），改为先除以 scale 再传入，实测物理窗口 1440×900 居中于 1920×1128 工作区；标题改为「实时功耗监控」；新增 Win32 托盘常驻（`Shell_NotifyIcon` + WndProc 子类化），关窗口只隐藏不退出，实测 `WM_CLOSE` 后 `IsWindowVisible=false` 且进程存活。
- **图标**：ImageGen 生成 1024×1024 母版（紫色闪电 + 功率表盘）→ 纯 ASCII 的 C# 脚本抠图裁边 → 重新封装 256/128/64/48/32/16 六尺寸 PNG 载荷的 `windows/runner/resources/app_icon.ico`（132,163 bytes），标题栏与任务栏均已生效。
- **实跑发现并修掉的三处缺陷**：GPU 卡片标签从「厂商实测」改回「按占用率估算」（顶部徽标随之从「EMI 硬件实测」变「混合读数」）；应用页从「应用数 0」恢复为「78 个应用 / 10.2 W」；Sparkline Y 轴不再出现负刻度。
- **应用页桶纳入规则**：`appAverages` / `appTotalAverageWatts` 改为纳入与区间**有重叠**的小时桶（含进行中的当前小时），只收完整桶会让应用页在口径清洗后或刚启动时最长空一小时；卡片 caption 已注明「统计含进行中的当前小时」。区间页 `_rangeFromBuckets` 维持只收完整桶不变。
- 验证：`dart run test/properties.dart` → **51 条属性 / 1940 trials / 0 失败 / 0 缺口 / 14 FIXED**（无回退）；`flutter build windows --release` 成功。
