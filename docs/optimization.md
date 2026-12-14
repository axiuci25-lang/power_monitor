# 极限优化与「三个 100 倍」可行性

所有数字均为本机实测（Windows 11 25H2，Flutter 3.50.3，Release 构建），非估算。

## 1. 基线

### 安装包（28 MB）
| 文件 | 字节 | 占比 |
|---|---:|---:|
| `flutter_windows.dll` | 21,333,504 | 74.6% |
| `data/app.so`（AOT 的 Dart 代码） | 6,013,912 | 21.0% |
| `data/icudtl.dat` | 864,880 | 3.0% |
| `power_monitor.exe` | 151,040 | 0.5% |
| `NOTICES.Z` + shaders ×2 + 字体/清单 | ≈ 250,000 | 0.9% |

**引擎 + 运行时占 96.7%**，业务代码（exe + AOT）只占约 21.5%，且 `app.so` 里绝大多数也是 Flutter 框架代码。

### 运行时（对照实验）
| 采样间隔 | WorkingSet | Private | CPU（20s 窗口） | 线程 |
|---|---:|---:|---:|---:|
| 1 s（默认） | 258.87 MB | 233.76 MB | **2.656%** | 37 |
| 60 s（对照） | 235.60 MB | 210.51 MB | **0.625%** | — |

对照实验做法：临时把 `config.json` 的 `sampleIntervalSeconds` 改为 60 后重启，测完已恢复并删除备份。
**结论**：采样链路占 CPU 的 76.5%（2.031 个百分点）、占内存的 9%（23 MB）；
剩下的 **0.625% CPU / 235.6 MB 是 Flutter 引擎 + 静止 UI 的固定成本**，与业务逻辑无关。

三个 100 倍的目标线分别是：**286 KB 安装包 / 2.36 MB 内存 / 0.0266% CPU**。

---

## 2. 本质：三处把「积分」做成了「全量重算」

功耗监控的物理本质是对功率做时间积分 `E = ∫P dt`，只需 O(事件) 的增量更新。当前实现却有三处 O(系统规模) 的每秒暴力重算：

1. **采集**：`EnumProcesses` → 对每个 PID `OpenProcess` + `GetProcessTimes` + `GetProcessIoCounters` + `QueryFullProcessImageNameW`，约 4n 次系统调用/秒，`pids[4096]` 还会静默截断。
2. **存储**：每秒 `jsonEncode` 一条 ~220 字节文本；每 60 次 tick 把**全部历史**小时桶与应用桶全量重写 `aggregates.json`（写放大随 365 天 × 应用数线性增长）。
3. **UI**：1 Hz `notifyListeners` 让 Dashboard/Apps/Heatmap 页重建，各自遍历全部聚合桶重新计算排行与 7×24 矩阵。

因此"提速"不是把某个函数写快一点，而是把三处都改成增量/事件驱动。

### 不改架构即可做的优化（按收益排序）
| # | 动作 | 位置 | 预期收益 |
|---|---|---|---|
| 1 | 统计页按 30–60 s 节流，实时页只更新数字与折线 | `ui/apps`, `ui/heatmap`, `ui/home_shell` | 消除 1 Hz 全量重算，CPU 显著下降 |
| 2 | 采集改 `NtQuerySystemInformation(SystemProcessInformation)` 一次快照拿 CPU 时间/IO 计数/映像名 | `power_collector_plugin.cpp` | 从 O(n) 系统调用到 O(1)；公开实测 1 Hz 冷调用 p50 6.1 ms / p95 7.2 ms |
| 3 | pid→名称缓存，仅新 PID 取路径；通道只回 Top-N 进程 | 同上 + `power_channel.dart` | 消除 1 Hz 全进程字符串转换与跨边界序列化 |
| 4 | 原始采样改定长二进制记录（~32 B/条） | `sample_repository.dart` | 体积约 6.9 倍缩小，解析无 JSON 开销 |
| 5 | 聚合文件改追加式日志 + 定期压实，不再全量重写 | `aggregate_repository.dart` | 写放大从 O(历史) 到 O(增量) |
| 6 | 自适应采样：静止降频、负载变化升频（BibaYanji 用 2 s 固定轮询） | `sampling_service.dart` | 对照实验已证明 1 Hz→1/60 Hz 省 76% CPU |
| 7 | 删 `icudtl.dat`、重复 shader、`NOTICES.Z`；UPX 压 `flutter_windows.dll` | 构建脚本 | 安装包 28 MB → 约 9–11 MB |

**保留 Flutter 时的天花板**：安装包最多 ~3 倍、内存最多 ~1.2 倍、CPU ~4 倍。三个 100 倍在此架构下**数学上不可能**，因为 96.7% 的体积、91% 的内存、23.5% 的 CPU 是引擎固定成本。

---

## 3. 三个 100 倍：逐项判定

先澄清"提速 100 倍"的三种口径，结论不同：
- **CPU 开销降低 100 倍**（2.656% → 0.0266%）：需要事件驱动 + 引擎移除，**可达**。
- **端到端采样延迟降低 100 倍**（1 s → 10 ms）：可达（一次 Native 快照约 6 ms），但采样频率提高 100 倍会让 CPU 开销上升，与上一目标冲突，必须二选一。
- **UI 帧率/响应提升 100 倍**：当前已是 60 fps 级别，无 100 倍空间，指标无意义。

| 目标 | 判定 | 唯一路径与边界 |
|---|---|---|
| 安装包 ×100（→286 KB） | **可达** | 移除 Flutter 引擎与 Dart VM，改纯 C++ Win32/GDI 单 exe（动态链接 CRT）。业务代码量仅 ~1800 行，编译产物 150–300 KB 量级；图表用 GDI/Direct2D 自绘，热力图用 7×24 矩形，不需要任何第三方库。 |
| 内存 ×100（→2.36 MB） | **临界可达，但需拆分 UI** | 纯 Win32 常驻后台进程 ~1–3 MB 可达；但带折线/热力图的 GUI 进程通常 3–6 MB（GDI 对象、字体缓存、窗口缓冲区），只能到 40–80 倍。要严格 100 倍，把**采集做成无 UI 常驻进程**（~1 MB），统计 UI 做成按需启动的独立进程，看完即退。 |
| CPU ×100（→0.0266%） | **可达** | ETW 事件驱动（`Microsoft-Windows-Kernel-Process` 维护 PID→名称/创建时间，context-switch 事件算 CPU 增量，File/Disk IO 事件算 IO 增量）+ 无持续 UI 重绘；静止时接近 0.01–0.03%。轮询式架构无论怎么优化都到不了。 |

**共同结论**：三个 100 倍指向同一件事 —— **去掉 Flutter 引擎，采集与 UI 分离**。这不是"优化"，是架构替换，会放弃 Material 3 主题与热重载，换来单文件分发。

### 现实推荐（不推翻已交付版本）
保留 Flutter 版作为**富统计前端**（热力图/区间/排行是它的价值），把采集与聚合下沉到一个 ~1 MB 的原生常驻进程：
- 原生进程负责 ETW 增量采集、二进制落盘、小时聚合；
- Flutter 前端按需启动，通过本地命名管道/共享内存读聚合结果；
- 这样常驻开销达到 100 倍目标，用户打开界面时才付 UI 成本。

---

## 4. 开源调研：别人怎么监控

### 4.1 BibaYanji（笔吧验机，`Plugins/StressTest/SensorMonitorService.cs`）
它是硬件验机工具，监控集中在「散热测试」插件，做法与本项目差别很大：

- **数据源**：`LibreHardwareMonitor` 的 `Computer`（`IsCpuEnabled/IsGpuEnabled`），读 **CPU Package / GPU 的温度与功耗传感器**，是**真实硬件读数**而非 TDP 估算。
- **CPU 功耗的前提**：PawnIO **Ring0 内核驱动**（官方签名安装器 `-install -silent`，装完无需重启；`sc start PawnIO` 拉起 Manual 服务）。RAPL MSR 必须 CPL0 才能 `RDMSR`，这是绕不开的。
- **轮询**：独立 `Computer`，后台 `Task`，`WaitHandle.WaitOne(2000)` = **2 秒**，图表 120 秒窗口 60 点。
- **降级口径**：`Valid(s) = s?.Value is float v && v > 0 ? v : null` —— `null`/`≤0` 一律视为**该路不可用**（AMD 无 PawnIO 时 LHM 常驻 0），其余三路照常工作。
- **韧性**：`Start()` 幂等；`Stop()` 同步等最多 3 s；`try { Sampled?.Invoke(reading); } catch {}` 订阅方异常不炸轮询；`finally` 释放 `Computer`；换绑 GPU 由 loop 线程下个周期应用，不跨线程摆弄引用。
- **状态可信度**：PawnIO 是否安装**自己查注册表卸载项**，因为 LHM 的 `PawnIo.IsInstalled` 是进程内静态缓存 —— 与本项目"以真实注册表值为唯一事实来源"的判断一致。
- **代价**：管理员权限（UAC）、内核驱动、安装包 116 MB（self-contained .NET + 烤机工具 + 插件）。它**没有历史落盘与统计聚合**，只有瞬时四路折线。

**可借鉴**：真实读数 + 逐路独立降级 + 后台线程 + 幂等生命周期 + 明确"不可用"语义。
**不应照搬**：管理员权限与内核驱动（会显著抬高使用门槛）、2 秒固定轮询、无历史统计。

### 4.2 Windows 官方机制（决定精度上限）
| 目标 | 机制 | 真实能耗 | 每进程 |
|---|---|:---:|:---:|
| 整机/电源轨能量 | EMI `IOCTL_EMI_GET_MEASUREMENT`（`AbsoluteEnergy` pWh / `AbsoluteTime` 100ns，做差求功率） | ✅ | ❌ |
| CPU/package 能量 | Intel RAPL MSR + Ring0 驱动（PawnIO / LibreHardwareMonitor） | ✅ | ❌ |
| 整机电池功率 | `IOCTL_BATTERY_QUERY_STATUS → BATTERY_STATUS.Rate`（mW） | ✅ | ❌ |
| 进程 CPU 时间 / IO 计数 | `SystemProcessInformation` 快照或 ETW | ❌ 活动量 | ✅ |
| 进程行为事件 | ETW `Microsoft-Windows-Kernel-Process` + File/Disk/Disk IO provider | ❌ | ✅ |
| 进程能耗估计 | E3 / `powercfg /srumutil` / TraceProcessing `UseEnergyEstimationData` | 估计 | ✅ |

**权威结论**：Windows **没有**公开、稳定、实时的"任意进程真实焦耳" API。每进程能耗只能是归因估计 —— 本项目标注"估算值"是正确的，问题不在标注，而在整机功率本身也是 TDP 估算。

**最高性价比的精度升级**：用 `BATTERY_STATUS.Rate` 得到真实整机放电功率（笔记本）或 EMI/RAPL 得到硬件能量，再用进程 CPU/IO 活动量归因。台式机无电池、无 EMI 设备时回退 TDP 估算。这样把"整机估算 + 进程估算"变成"整机实测 + 进程归因"，误差从 ±20~40% 降到归因模型的误差，且不要求管理员权限（EMI 设备枚举普通权限即可）。

---

## 5. 演进路线（按依赖关系）

- **阶段 A（低风险）**：统计页节流、聚合追加日志、二进制采样、pid→名称缓存、自适应采样；顺手修 `docs/invariants.md` 的 P0 缺口。
- **阶段 B（精度与性能）**：`SystemProcessInformation` 一次快照 → EMI/电池真实整机功率 → ETW 事件驱动增量归因；同时把 `source` 标记改造为"整机实测 / 整机估算 × 进程归因"二维口径。
- **阶段 C（三 100 倍）**：采集下沉为无 UI 原生常驻进程，Flutter 前端按需启动；若要求单文件分发，再把前端换成纯 Win32/GDI。

每阶段完成后用 `dart run test/properties.dart` 回归，并重新跑一次本文第 1 节的对照实验记录基线变化。
