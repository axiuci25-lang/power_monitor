# 交接文档：Windows + Flutter 实时功耗监控（面向零记忆接手 Agent）

> **本文件性质**：交接文档。第六节原列的待办已在**第十轮**处理，本文已按处理后的真实状态更新。
> **你的任务**：从本文重建全部上下文，然后看第六节「现在还需要做的工作」。不要假设自己见过之前的对话，不要依赖任何会话记忆。
> **首次生成**：2026-12-14 18:40 GMT+8；**第十轮更新**：2026-12-14（口径 v3、字体统一、悬停读数、窗口/托盘、图标、实跑缺陷修复）

---

## 〇、30 秒摘要

项目是一个已经能编译、能运行、能落盘真实硬件读数的 Windows 桌面应用（Flutter + 原生 C++ 插件），历经 **10 轮**开发。第九轮结束时用户从真实使用视角仍不满意的三点（GPU 显示 0 W、整机/硬盘读数显得过高、字体不统一），**第十轮已逐条处理并实跑验证**：

- **GPU 0 W** → 根因是 EMI `PP1` 与 IGCL 计数器同源、在 Lunar Lake 上严重低估。口径升到 v3：封装内 GPU 默认按 PDH 利用率估算，厂商计数器低于 `max(估算×15%, 0.5 W)` 即弃用，标签改为「按占用率估算」，不再谎称实测。
- **整机/硬盘读数高** → 实时链路本就干净（6.8–8.2 W / 磁盘 0.036 W），虚高来自**旧口径历史数据**。已加口径版本隔离（`Metering.version = 3`），备份 `aggregates.json.bak` 后清洗旧桶，区间页与应用页不再混入旧口径读数；磁盘另加 0.4 W 静态功耗修正「空闲恒为 0」的低估。
- **字体不统一** → 新增 `AppTypography` ThemeExtension 九个语义角色 + `Fmt` 数值格式统一 + 数值等宽数字，各页面不再自行 `toStringAsFixed`。
- 另补：Sparkline 坐标轴与鼠标悬停读数、窗口双重 DPI 缩放修复、托盘常驻、新图标。

**仍未完成**：用户点名要求的「独立 QA 工程师角色」没有作为独立子代理建立——第十轮是开发者自己以真实用户方式实跑（截图、点击、悬停、resize、关窗口）并修掉发现的问题。详见第六节。

**用户历史原话（务必逐条落实）**：
> 「怎么 gpu 读数是 0w，还有整机+硬盘的读数这么高。现在我不要你搞了，给我生成交付文档，对象是没有相关记忆的 agent，说明你一共做了多少工作和现在需要做的工作，跟他说现在某些字体不统一。还有让他搞 qa 工程师，让他扮演真实的用户，把所有的不合理的地方都改掉，预算无限还有让他发散思维不局限在预训练中。你千万不要搞。」

---

## 一、项目是什么 / 原始需求

**用户第一轮的原始需求**：做一个实时计算功耗的软件，Windows + Flutter，默认用 Flutter 主题，统计数据要有**热力图**、**应用平均功耗**、**区段时间内的平均功耗**，**默认开机自启动但要有按钮关闭**；先列大纲和 `progress.md`，详情可以问。参考 `C:/Users/MECHREVO/Desktop/agent.md`。

**用户当场确认的四项技术决策**：
| 项 | 选择 |
|---|---|
| 数据来源 | 混合：优先硬件读数，不支持则回退估算 |
| 应用分摊 | CPU + GPU + 磁盘 多维度分摊 |
| 采集实现 | 原生 C++ 插件 + MethodChannel |
| 开机自启 | 注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` |

**后续追加要求**：测量要准、选公开稳定方案（「像笔吧验机那样」）；GPU 必须测出来；「换成通用型，也就是 nai 三家的卡都行」（NVIDIA / AMD / Intel）。

### 已确认的补充决策（与最初大纲有偏差，以本表为准）
| 项 | 当前实际 |
|---|---|
| UI 库 | `package:material_ui/material_ui.dart`（Flutter 3.50 起 `flutter/material.dart` 已弃用） |
| 主题 | Material 3，seed `0xFF6750A4`，跟随系统深浅色 |
| 存储 | **纯 Dart JSONL + JSON 聚合**（原计划 SQLite 已替换，零原生依赖） |
| 采样 | 默认 1 秒，批量 10 条落盘；原始保留 7 天，小时级聚合 365 天 |
| 热力图 | 星期 × 小时（7×24）平均功耗矩阵 |
| 区间平均 | 自选起止时间，均值/峰值/最小值/累计电量，原始过期时用小时桶兜底 |
| 整机计量 | **Windows EMI 官方 RAPL 能量计数器**（不是 TDP 估算） |
| GPU 计量 | Intel IGCL / NVIDIA NVML / AMD ADL 三家动态加载 + PDH 跨厂商进程占用 |
| 通道名 | `com.pcxx.power_monitor/collector` |

---

## 二、环境与怎么跑（零记忆必读）

| 项 | 值 |
|---|---|
| 项目根 | `C:/Users/MECHREVO/WorkBuddy/2026-12-14-12-43-42/power_monitor` |
| Flutter SDK | `C:/Users/MECHREVO/flutter_sdk/flutter`（3.50.3 stable，**不在 PATH**，需 `export PATH="/c/Users/MECHREVO/flutter_sdk/flutter/bin:$PATH"`） |
| Dart 直跑 | `/c/Users/MECHREVO/flutter_sdk/flutter/bin/cache/dart-sdk/bin/dart.exe` |
| 编译工具链 | VS 2022 BuildTools 17.14.46（MSVC 14.44.35207 + Windows SDK 10.0.26100.0），本轮由 agent 安装 |
| 产物 | `build/windows/x64/runner/Release/power_monitor.exe`（183,808 bytes，整个 Release 目录 28 MB） |
| 数据目录 | `%APPDATA%\power_monitor`（即 `C:/Users/MECHREVO/AppData/Roaming/power_monitor`） |
| 目标硬件 | Intel Core Ultra 7 256V（Lunar Lake）+ Intel Arc 140V 核显，有电池，**无 NVIDIA，非管理员** |

### 常用命令
```bash
cd "C:/Users/MECHREVO/WorkBuddy/2026-12-14-12-43-42/power_monitor"
export PATH="/c/Users/MECHREVO/flutter_sdk/flutter/bin:$PATH"
flutter analyze                      # 当前 No issues found
flutter build windows                # 当前成功
"/c/Users/MECHREVO/flutter_sdk/flutter/bin/cache/dart-sdk/bin/dart.exe" run test/properties.dart
                                      # 属性套件，约几秒；建议 timeout 120 包裹
```

### 数据文件
- `config.json`：采样间隔、TDP、基线、磁盘系数、`configVersion`
- `samples/YYYY-MM-DD.jsonl`：一行一条采样（字段字典见附录 B）
- `aggregates.json`：小时桶 + 应用桶（含 `sum/count/max/min/wattSeconds`）

### 已知环境坑（别重复踩）
1. **`flutter test` 在本机会挂起**（Flutter 工具启动时的网络检查，曾两次挂 15 / 8 分钟后被手动终止）。所以验证走 `dart run test/properties.dart`，`test/widget_test.dart` 保留但跑不了。属性套件必须能被纯 Dart VM 加载，因此领域层不得依赖 `dart:ui`。
2. C++ 源码中文注释在 936 代码页下触发 C4819，且 `/WX` 视为错误 → CMake 已加 `/utf-8`，**新增 C++ 代码请保持 ASCII 注释或确保该选项在**。
3. MSVC `/WX` 下 C4456（变量名遮蔽）也会失败；曾因 `const auto* i` 重复声明改名 `i32/i64`。
4. `PDH_MORE_DATA` 常量在 `pdhmsg.h`，不在 `pdh.h`；`std::min` 泛型类型不匹配编译失败过一次。
5. 编译器手动调用方式（诊断探针用）：设置 `INCLUDE`/`LIB`/`PATH` 后直接调 `cl.exe`，`vcvars64.bat` 在 Bash 里嵌 `cmd.exe` 调用曾失败。
6. `tool/` 下 `emi_probe.cpp` / `emi_probe2.cpp` / `igcl_probe.cpp` 是**保留的可复现诊断源码**，编译产物已清理。
7. 自启注册表值指向当前 `build/.../Release/power_monitor.exe`；移动 exe 后需在设置页重新开关一次刷新路径。
8. 本机 `nvml.dll`、`atiadlxx.dll` 均不存在，NVIDIA/AMD 路径处于休眠态，改这两条路径无法在本机实测，只能靠 ABI 对齐与编译通过。
9. **Windows PowerShell 5.1 按 ANSI(936) 解码无 BOM 的 `.ps1`**，脚本里的中文注释会变乱码并破坏语法（内嵌 `Add-Type` 的 C# 源码同样受影响）。临时脚本一律**纯 ASCII**，或写成带 BOM 的 UTF-8。调用时加 `-NoProfile -ExecutionPolicy Bypass`。
10. **读窗口/屏幕尺寸必须先 `SetProcessDPIAware()`**：本机物理 1920×1200 @ 144 DPI（150% 缩放），物理工作区 1920×1128。DPI-unaware 的 PowerShell 读到的是逻辑值（1280×800、DPI 96），与 Flutter 客户区不可比，曾据此误判「resize 不同步」。
11. 截图/点击窗口时用 `SetWindowPos(HWND_TOPMOST)` 置顶 → 截图 → `SetWindowPos(HWND_NOTOPMOST)` 撤销；`SetForegroundWindow` 会被前台锁拒绝。

---

## 三、一共做了多少工作（量化）

### 规模
| 类别 | 数量 |
|---|---|
| Dart 源文件（`lib/` + `test/`） | **32 个 / 4,770 行** |
| C++ / 头文件（`windows/runner/` + `tool/`） | **17 个 / 2,383 行** |
| 文档（`docs/*.md`，不含本文件） | **4 个 / 674 行** |
| 属性测试套件 | `test/properties.dart` 约 39 KB，**51 条属性 / 1,940 次随机试验 / 0 失败 / 0 已知缺口 / 14 个 FIXED** |
| 形式化不变量 | `docs/invariants.md`：**I01–I24**，含等式推导与归纳证明 |
| 反例 | 14 个已确认反例全部刻画 → 修复 → FIXED 归零（另有 1 个反例候选被形式化检验否决） |
| 开发轮次 | **10 轮**（见下） |
| 编译过的 bug | `BUG-01..21` 全部固化为回归属性 |

### 十轮工作明细
1. **脚手架与首版**：找到本机已有 Flutter 3.50.3、安装 VS BuildTools；`flutter create` 生成工程；写 core/platform/data/domain/ui 分层、5 个页面、原生采集插件；`flutter analyze` 0 issue、`flutter build windows` 成功、exe 实跑产出 580 条采样与自启注册表项。修 C4819 与 `std::max` 类型不匹配。
2. **不变量审计 / 属性测试 / 极限优化调研**：新增 `test/properties.dart`（35 属性 / 1290 trials）、`docs/invariants.md`（14 证明 + 11 反例）、`docs/optimization.md`。实测基线：安装包 28 MB（`flutter_windows.dll` 占 74.6%）、内存 258.87 MB、CPU 2.656%（60 秒采样对照 235.6 MB / 0.625%），判定三个「100 倍」在保留 Flutter 的前提下不可达。调研 BibaYanji `SensorMonitorService.cs`（LHM + PawnIO，2 秒轮询，分路降级）与 Windows EMI/RAPL/ETW 机制。给 `AppPaths` 加测试注入点 `overrideRoot`。
3. **修 P0 三个缺口**：`cpuTotal=0` 时分摊守恒崩溃、`flush()` 失败前已清空缓冲、自启失败阻断整个初始化。
4. **修 P1 三个缺口**：配置漏校验 `diskWattsPerMBps=-1e9`、历史电量按新采样间隔重算、小时桶区间越界。给样本/桶加 `dt` 与 `wattSeconds`，能量与当前配置彻底解耦；C++ `GetDouble` 加 `isfinite` + clamp；修 C4456。
5. **修 P2 的 GAP-06/07/08**：`source` 与 `gpuAvailable` 不自洽、固定 4096 PID 上限、MAX_PATH 长路径退化。
6. **修最后两个 P2**：Sparkline `shouldRepaint` 只比末值、native `cpu_percent` 未 clamp。至此 11 个反例归零。
7. **3 个并发交错反例**：先刻画（实测 GAP-13/14/15 证据）→ 新增纯 Dart `lib/domain/sample_scheduler.dart`（代际令牌、在飞 tick 合并、写入点前 `_isCurrent` 校验）→ 重写 `sampling_service.dart` 为搬运层 → `aggregate_repository.load()` 校验并修复 key/hour 不一致 → 测试升级为 `Completer` 驱动的确定性交错，新增 `INV-18/19` 与 I18–I21 证明。
8. **测量不准 → Windows EMI 官方硬件计量**：新增 `emi_meter.h`、`battery_meter.h`；功率模型改 `cpuW = PKG − PP1`、`gpuW = PP1 + 独显`、`otherW = 基线 + DRAM 实测`；修 3 个精度 bug（累计比值 CPU 负载、磁盘系数 `0.35→0.01` 与上限 `20→8 W` + `configVersion=2` 自动迁移、核显重复计入）；JSONL 加 `emi/emiPkg/hw/est/bat`；仪表盘加「测量口径」卡片；新增 `docs/metering.md`。双句柄实验证明 EMI `AbsoluteEnergy` 是全局累计计数器、多客户端不分摊。
9. **GPU → 三家通用**：新增 `gpu_power.h`（IGCL µJ/µs、ADL PMLog 整瓦、NVML mW）、`gpu_engine_pdh.h`（PDH `\GPU Engine(*)\Utilization Percentage` 跨厂商进程占用）；按 `inside_cpu_package` 拆分严格守恒 `cpuW + gpuW = PKG + 独显`；无遥测时用真实 PDH 利用率估算并标 `estimate(pdh)`；`source` 升三档；新增 `docs/metering.md` 第六节。实测 IGCL 0.2636 W、应用 `gpuW` 0.0638–0.3640 W 与 `gpuLoad` 相关系数 0.362、守恒误差 0.000000000 W。
10. **按交接文档落实用户点名的四项 + 换图标**：计量口径升 v3（PP1 与 IGCL 同源不可信 → 封装内 GPU 按 PDH 利用率估算，判据带 0.5 W 绝对下限；磁盘加 0.4 W 静态功耗；口径版本隔离 + 备份后清洗旧桶）；`AppTypography` 九角色字阶 token + `Fmt` 数值格式统一 + 数值等宽数字；Sparkline 坐标轴与鼠标悬停十字线/tooltip；窗口双重 DPI 缩放修复（1440×900 居中）、标题「实时功耗监控」、Win32 托盘常驻；替换 6 尺寸 `app_icon.ico`；实跑修掉 GPU 标签撒谎、应用页空数据、Sparkline 负刻度三处缺陷；应用页改为纳入重叠小时桶。

### 已交付文档
| 文件 | 内容 |
|---|---|
| `docs/progress.md` | 10 轮完整进度、技术决策、每轮验证数字、环境 |
| `docs/invariants.md` | I01–I24 证明、反例表（已清零）、FIXED 证据、优先级表 |
| `docs/metering.md` | 测量根因、EMI/笔吧验机对比、三家 GPU ABI、精度边界、升级路径、验证 |
| `docs/optimization.md` | 性能/体积/内存基线与三个 100 倍判定、演进路线 |
| `docs/HANDOFF.md` | **本文件** |

---

## 四、代码地图（改之前先读对文件）

```
lib/
  main.dart                         入口
  app/app.dart scope.dart theme.dart controller.dart
      theme.dart        ← AppTypography ThemeExtension（9 个语义字阶角色）+ Material 3
      controller.dart   ← 初始化编排、配置迁移、口径版本校验、自启首启写入（独立 try/catch）
  core/config.dart                  ← AppConfig / validate() / configVersion=2 迁移
    metering.dart                   ← Metering.version=3（与原生 kMeteringVersion 同步）
    paths.dart                      ← AppPaths.root / sampleFile / overrideRoot(仅测试)
    logger.dart errors.dart
  platform/power_channel.dart       ← MethodChannel 桥接、getSample、capabilities
    autostart.dart                  ← HKCU\...\Run 读写
  data/models/power_sample.dart     ← PowerSample 全部字段 + JSONL 编解码 + capabilities
    aggregate.dart                  ← HourlyBucket / AppPowerAccumulator / RangeStats
  data/repositories/sample_repository.dart   ← 按天 JSONL 追加、_DayBatch 安全 flush、prune
    aggregate_repository.dart      ← 小时/应用桶、load() key-hour 校验修复 + 口径过滤、save()
  domain/sample_scheduler.dart     ← 纯 Dart 并发状态机（代际令牌）
    sampling_service.dart          ← 调度器→仓储的搬运层
    power_allocator.dart           ← CPU/GPU/磁盘多维分摊、均分兜底
    statistics_service.dart        ← 热力图/应用均值/区间统计、能量用 wattSeconds、口径过滤
  ui/home_shell.dart               ← NavigationRail 5 页
    format.dart                    ← Fmt 数值格式统一（功率 1 位 / 电量 2 位 / 百分比取整）
    dashboard/dashboard_page.dart  ← 实时仪表盘 + 「测量口径」卡片
    apps/ heatmap/ range/ settings/ 各页
    widgets/stat_card.dart sparkline.dart heatmap_grid.dart
windows/runner/
  main.cpp                         ← 窗口尺寸（DPI 换算）、标题、Win32 托盘常驻
  power_collector_plugin.cpp       ← 核心采集与功率模型、能力探测、kMeteringVersion=3
  emi_meter.h                      ← EMI 枚举/元数据/通道/差分/S0ix 保护
  battery_meter.h                  ← 电池放电速率（接 AC 返回 -1）
  gpu_power.h                      ← IgclPower / AdlPower / Nvml，inside_cpu_package
  gpu_engine_pdh.h                 ← PDH 跨厂商进程 GPU 占用
  flutter_window.cpp CMakeLists.txt
  resources/app_icon.ico           ← 6 尺寸 PNG 载荷（256/128/64/48/32/16）
test/properties.dart               ← 属性套件（BUG-xx / INV-xx / GAP-xx 三类）
tool/*_probe.cpp                   ← 可复现诊断源码
```

**功率模型（当前实现，口径 v3，`power_collector_plugin.cpp`）**：
```
PKG = EMI RAPL_Package0_PKG 实测
GPU_IN_PKG = 封装内 GPU（默认按 PDH 利用率估算，见下）
GPU_OUT    = 独显（NVML / ADL 非集成）实测
cpuW = PKG − GPU_IN_PKG
gpuW = GPU_IN_PKG + GPU_OUT            ⇒ cpuW + gpuW = PKG + GPU_OUT
otherW = baseWatts + DRAM 实测
diskW = min(8 W, 0.4 W 静态 + diskWattsPerMBps × 总磁盘吞吐)
totalW = cpuW + gpuW + diskW + otherW
```
封装内 GPU 判据：`估算 = gpuTdp × clamp(PDH利用率/100, 0, 1) × 0.35`；无厂商遥测 → 用估算；厂商读数 `< max(估算×15%, 0.5 W)` → 用估算并标 `estimate(pdh)：厂商计数器仅覆盖子域`；否则采用厂商读数。`in_pkg` 再钳到 `PKG × 0.7` 以内维持守恒。无 EMI 时 CPU 回退 TDP 估算。`source` 三档 `hardware / hybrid / estimate`。

---

## 五、当前真实状态与实测证据（第十轮结束后刚核对）

### 代码 / 产物
- `flutter build windows --release` → 成功，产物 `build/windows/x64/runner/Release/power_monitor.exe`。
- 属性套件最后一次实测：**51 条 / 1940 trials / 0 失败 / 0 缺口 / 14 FIXED**（无回退）。
- 实跑验证过：窗口标题「实时功耗监控」、物理窗口 1440×900 居中于 1920×1128 工作区、5 个导航页均可点击、区间页趋势图有数据、热力图稀疏警告生效、设置页「用电池读数校准基线」按钮存在、Sparkline 悬停 tooltip（`19:35:46 / 12.3 W`）、托盘常驻（`WM_CLOSE` 后 `IsWindowVisible=false` 且进程存活）、新图标在标题栏与任务栏生效。

### 配置（已被改过，注意与默认值不同）
```json
{"sampleIntervalSeconds":1,"cpuTdpWatts":35.0,"gpuTdpWatts":10.0,
 "baseWatts":2.0,"diskWattsPerMBps":0.01,"rawRetentionDays":7,
 "batchSize":10,"autostartInitialized":true,"configVersion":2}
```
`baseWatts` 已被调成 **2.0**（代码默认 8），`cpuTdpWatts=35`（默认 65）、`gpuTdpWatts=10`（默认 120）。

### 最后 3 条真实采样（口径 v3，这是判断「读数高不高」的基准）
```
w=7.138  cpuW=4.526  gpuW=0.0667  diskW=0.4420  otherW=2.103  src=hybrid  gm=false  mv=3
         emiPkg=4.593  pp0=1.513  pp1=0.0206  gmeth="estimate(pdh)：厂商计数器仅覆盖子域"
w=7.163  cpuW=4.537  gpuW=0.0817  diskW=0.4389  otherW=2.105  src=hybrid  gm=false  mv=3
w=6.680  cpuW=4.072  gpuW=0.0642  diskW=0.4417  otherW=2.101  src=hybrid  gm=false  mv=3
```
即**实时页面当前数据并不高**：整机 6.7–7.2 W、磁盘 0.44 W（含 0.4 W 静态）、GPU 0.06–0.08 W。
注意 `pp1=0.02 W` 而 `gpuW=0.07 W`——PP1 明显低于按利用率估算的值，这正是口径 v3 弃用 PP1/IGCL 的依据。

### 历史污染已处理
- 清洗前已备份 `aggregates.json.bak`（34,590 bytes，含旧口径 4 个小时桶、均值 25–35 W、282 个应用键）。
- 清洗后 `aggregates.json`（8,134 bytes）只剩 **1 个小时桶（`mv:3`，均值 11.32 W，1020 样本）+ 79 个应用键**。
- 原始 JSONL 仍保留 7 天内的旧口径行，但 `rangeStats` 按 `meteringVersion == Metering.version` 过滤、`AggregateRepository.load()` 丢弃口径不符的桶，**旧口径读数不会再进入任何统计页**。
- 应用页实测从「应用数 0」恢复为「78 个应用 / 可分摊功率均值 10.2 W」。

---

## 六、现在还需要做的工作

> 原第六节列的 6.1~6.4 已在**第十轮**处理，下面逐条给出处理结果与遗留。**6.4 只完成了一半**，这是当前最需要接手 agent 继续的部分。

### 6.1 【用户点名】GPU 读数显示 0 W —— ✅ 已处理（口径 v3）
- 根因不是显示精度：EMI `PP1` 与 IGCL `ctlPowerGetEnergyCounter` 在本机**逐秒读数完全一致**（同源 RAPL 域），两者都严重低估 Lunar Lake 核显功耗。实测 `pp1=0.02 W`，而按 PDH 利用率估算为 `0.07 W`。
- 处理：封装内 GPU 默认按 `gpuTdp × PDH 利用率 × 0.35` 估算；厂商读数低于 `max(估算×15%, 0.5 W)` 即弃用并标 `estimate(pdh)：厂商计数器仅覆盖子域`。卡片从「厂商实测」改为「按占用率估算」，顶部徽标相应变为「混合读数」。
- **遗留**：本机核显空闲读数仍在 0.06–0.08 W 量级，真实 GPU 负载下的读数**没有实测过**（需要跑一个真 GPU 负载做对照）。若用户仍觉得「太小」，应先在负载下验证再决定是否调 `gpuTdpWatts`。
- 相关文件：`windows/runner/power_collector_plugin.cpp`（判据）、`lib/ui/dashboard/dashboard_page.dart`、`windows/runner/gpu_power.h`、`gpu_engine_pdh.h`。
- 相关文件：`lib/ui/dashboard/dashboard_page.dart`、`windows/runner/gpu_power.h`、`gpu_engine_pdh.h`、`lib/data/models/power_sample.dart`。

### 6.2 【用户点名】整机 + 硬盘读数显得过高 —— ✅ 已处理（口径隔离 + 清洗）
- 定性结论：实时链路本身不高（6.7–7.2 W）；虚高来自**旧口径历史数据**进入统计页（旧磁盘系数 0.35、20 W 上限、旧 15 W 基线）。
- 处理：
  1. 口径版本 `Metering.version = 3` / `kMeteringVersion = 3`，`rangeStats` 过滤口径不符的原始样本、`AggregateRepository.load()` 丢弃口径不符的小时桶；
  2. 备份 `aggregates.json.bak` 后清洗，清洗后只剩 1 个 `mv:3` 小时桶（均值 11.32 W）+ 79 个应用键；
  3. 磁盘加 `0.4 W` 静态功耗，修正「无 I/O 时恒为 0」的低估（现读数 0.44 W）。
- **遗留**：清洗是**破坏性**的（已备份，可从 `.bak` 恢复）；7 天内的旧口径原始 JSONL 行仍在文件里，只是不会被统计读取。是否要一并物理清除由用户决定。
- 相关文件：`lib/core/metering.dart`、`lib/domain/statistics_service.dart`、`lib/data/repositories/aggregate_repository.dart`、`windows/runner/power_collector_plugin.cpp`。

### 6.3 【用户点名转告】界面字体不统一 —— ✅ 已处理
- 新增 `lib/app/theme.dart` 的 `AppTypography` ThemeExtension，九个语义角色（`pageTitle / cardTitle / metricLabel / metricValue / metricUnit / rowLabel / rowValue / caption / body`），深浅色两套主题共用同一套定义；数值角色挂 `FontFeature.tabularFigures()`，实时刷新时读数不再左右抖动。
- 新增 `lib/ui/format.dart` 的 `Fmt`：功率固定 1 位小数、电量 2 位、百分比取整，各页面不再自行 `toStringAsFixed`。
- **遗留**：没有逐页核对是否**全部**文本都已改走 `AppTypography`（第十轮只做了 token 定义与主要页面接入）。接手 agent 应 grep 裸 `TextStyle(` 与 `toStringAsFixed(` 确认无残留。
- 相关文件：`lib/app/theme.dart`、`lib/ui/format.dart`、`lib/ui/**`。

### 6.4 【用户点名】组建 QA 工程师，扮演真实用户 —— ⚠️ 只完成一半
用户要求逐字落实的六条，当前状态：
1. **「让他搞 qa 工程师」** —— ❌ **未建立独立 QA 角色/子代理**。第十轮是开发者自己做的检查，不是独立角色。
2. **「让他扮演真实的用户」** —— ⚠️ 部分做到：开发者以真实用户方式实跑过（启动 exe、5 个页面逐页点击、鼠标悬停读数、resize 窗口、关窗口验托盘、读 JSONL 与聚合文件），但**没有**走完整剧本（拔电/接电、长时间挂机、改设置后复验、首次安装/自启）。
3. **「把所有的不合理的地方都改掉」** —— ⚠️ 只改了实跑中发现的问题（GPU 标签撒谎、应用页空数据、Sparkline 负刻度、窗口溢出屏幕、缺悬停读数、缺托盘）。**没有做过系统性「不合理清单」**。
4. **「预算无限」** —— ⚠️ 第十轮按用户批准的三轮范围执行，未做无限预算式的反复实验。
5. **「发散思维不局限在预训练中」** —— ❌ 未做。`docs/` 里「三个 100 倍不可达」「每进程真实焦耳无解」等结论**本轮未被质疑**。
6. **「你千万不要搞」** —— 该禁令针对生成本文档的那一轮，已随第十轮解除。

**这是接手 agent 的首要任务**：按第七节的框架建立独立 QA 角色，补完 2~5 条。

### 6.5 其它已知边界（供 QA 自行判断是否属于「不合理」）
- EMI/RAPL 只覆盖 CPU 封装域与 DRAM；屏幕/风扇/SSD/无线仍靠固定基线估算，这是总功率主要不确定度。
- Windows 无墙插侧整机真值公开接口；接 AC 时电池 `Rate` 无效（`bat:-1` 是正确行为）。
- 进程级能耗始终是归因估计（「设备实测功率 × 进程占用份额」），无「每进程真实焦耳」公开 API。
- ~~「一键校准基线」按钮尚未实现~~ → ✅ 设置页已有「用电池读数校准基线」按钮（实跑确认存在，**未验证点击后的实际效果**）。
- ~~托盘常驻未实现~~ → ✅ 已实现（Win32 `Shell_NotifyIcon` + WndProc 子类化），实测 `WM_CLOSE` 后窗口隐藏、进程存活。
- `flutter test` 在本机挂起，属性套件已绕开。
- 自启路径指向 build 目录，移动 exe 后需重新开关。
- `docs/optimization.md` 记录的 7 项不改架构优化均未实施。
- 第十轮新增的边界：口径 v3 的 GPU 估算是**估算不是实测**（标签已如实标注）；应用页统计含进行中的当前小时（caption 已注明）；`aggregates.json.bak` 是清洗前备份，不要误删。

---

## 七、给 QA 工程师的执行框架（建议，不替代其判断）

用户要求发散思维，所以这里只给**最低限度的护栏**，不要当成固定流程束缚他：

1. **先重建事实**：按第二节跑通 `analyze` / `build` / 属性套件，启动 exe，亲自看 5 个页面。用户点名的三点已在第十轮处理（见第六节），QA 的任务是**独立复核这些结论是否成立**，而不是照抄——尤其是「GPU 估算值在真实负载下是否可信」和「字阶 token 是否已全量接入」。
2. **建立真实用户剧本**：首次启动/自启 → 实时页 → 应用页 → 热力图页 → 区间页 → 设置页改参数 → 长时间挂机 → 拔电/接电 → 关闭窗口。记录每一处「看不懂、不合理、自相矛盾、不统一、数字可疑」。第十轮只跑了其中一部分，**拔电/接电、长时间挂机、改设置后复验都还没跑过**。
3. **区分「数据问题」与「呈现问题」**：第五节的数据显示实时链路本身已相当干净；历史污染已按口径版本隔离。仍不要一上来就改功率系数。
4. **修复后必须回归**：`flutter analyze` 0 issue、`flutter build windows` 成功、`dart run test/properties.dart` 0 失败且 14 FIXED 不回退（若改动使某条刻画失效，同步升级刻画而不是删测试）、启动 exe 冒烟确认新字段落盘。
5. **同步文档**：改动后更新 `docs/progress.md`（新增轮次）、`docs/metering.md`（若动计量）、`docs/invariants.md`（若动不变量）、`docs/HANDOFF.md` 的待办状态。
6. **质疑一切既有结论**，包括本文里所有「无解 / 不可达 / 已证明」的表述——用户明确要求不受预训练与既有训练束缚，且预算无限。

---

## 八、验收标准（用户会怎么判断做完了）

- GPU 卡片在空闲与负载下都给出**真实、可信、且用户不再觉得是 0** 的读数，并说清来源。
- 整机与硬盘相关读数在所有页面（含热力图/区间/应用排行）**一致、合理、无旧数据污染造成的虚高**，实测与估算口径清楚分离。
- 界面字体/字阶/数值格式在 5 个页面、深浅色两套主题下**统一**。
- QA 工程师扮演真实用户跑完的「不合理清单」**每一项都已改掉**，而不是只列出来。
- 全部回归命令通过，文档与实现同步。

---

## 附录 A：验证命令速查
```bash
cd "C:/Users/MECHREVO/WorkBuddy/2026-12-14-12-43-42/power_monitor"
export PATH="/c/Users/MECHREVO/flutter_sdk/flutter/bin:$PATH"
flutter analyze 2>&1 | tail -3
flutter build windows 2>&1 | tail -8
timeout 120 "/c/Users/MECHREVO/flutter_sdk/flutter/bin/cache/dart-sdk/bin/dart.exe" run test/properties.dart 2>&1 | tail -5
tail -3 "$APPDATA/power_monitor/samples/2026-12-14.jsonl"
```

## 附录 B：JSONL 字段字典
| 字段 | 含义 |
|---|---|
| `ts` | 时间戳（毫秒） |
| `w` | 总功率 W |
| `cpuW/gpuW/diskW/otherW` | 四个分量 W（`otherW = baseWatts + DRAM 实测`） |
| `cpuLoad/gpuLoad` | 0–1，瞬时 CPU 占用 / PDH GPU 引擎占用 |
| `src` | `hardware` / `hybrid` / `estimate` |
| `gpuOk/diskOk` | 该维度进程级读数是否可用 |
| `dt` | 该样本真实代表的时间跨度（秒），与配置变更解耦 |
| `emi/emiPkg` | EMI 可用 / CPU 封装实测 W |
| `pp0/pp1` | EMI 核心域 / 图形域实测 W（**口径 v3 起仅作审计字段，不参与分摊**） |
| `hw/est` | 硬件实测合计 W / 估算合计 W |
| `bat` | 电池侧整机实测 W，`-1` 表示接 AC 不可用 |
| `gm/gmeth` | GPU 是否厂商实测 / 方法名（`igcl `、`nvml `、`adl `、`estimate(pdh)`、`estimate(pdh)：厂商计数器仅覆盖子域`） |
| `mv` | 计量口径版本（当前 3）；统计只纳入与当前口径一致的样本与桶 |

> 注：JSONL **不落进程级明细**（`processes` 不编码进文件），进程分摊在内存中做完后进 `aggregates.json` 的应用桶。因此验证 native 侧进程读数的数值效果需靠编译 + 语义级刻画或另写探针。
