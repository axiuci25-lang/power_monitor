# 功耗测量方案：从 TDP 估算切换到 Windows EMI 官方硬件计量

> 目标：把"测不准"的估算模型换成**公开、稳定、经过业界验证**的真实硬件读数，口径与「笔吧验机」（BibaYanji）一致，但不引入它的内核驱动 / 管理员 / .NET 代价。

## 一、之前为什么不准（根因清单）

| # | 根因 | 后果 |
|---|---|---|
| 1 | CPU 功率用 `cpuTdp × cpuLoad` 估算 | TDP 是散热设计上限，不是实时功率；负载与功率非线性（频率、电压、C-state、核显在封装内） |
| 2 | `SystemCpuLoad()` 用 `GetSystemTimes` 的**累计比值** | 得到的是"开机以来平均负载"，实测连续 5 次恒为 `0.160319`，瞬时波动完全丢失，估算退化为常数 |
| 3 | GPU 功率用 `gpuTdp × cpuLoad × 0.35` | 本机是 Intel Arc 140V **核显**，其功耗本来就在 CPU Package 里，等于凭空多算一份 |
| 4 | NVML 动态加载 | 本机无 NVIDIA GPU、`nvml.dll` 不存在 → 永远降级，`gpuOk` 恒 false |
| 5 | 磁盘系数 `0.35 W/(MB/s)` + 20 W 上限 | 57 MB/s 就撞上限；实测在普通 I/O 下把 `diskW` 顶到 20 W，总功率虚增到 56 W，而 NVMe SSD 满载实际约 3–5 W |
| 6 | 固定 15 W 基线无来源 | 屏幕/风扇/SSD/无线等非 RAPL 域没有 Windows 公开计量接口，只能估算，但此前与实测值混在一起展示，用户无法分辨 |

**实测对比**（`%APPDATA%\power_monitor\samples\2026-12-14.jsonl`）：

| 口径 | 样本数 | 总功耗均值 | CPU 分量 | GPU 分量 |
|---|---|---|---|---|
| 旧估算（无 `emi` 字段，最后 300 条） | 300 | 34.07 W | 10.25 W（估算） | 6.63 W（估算） |
| 新 EMI（`emi:true`，混合负载 268 条） | 268 | 30.82 W | 12.23 W（**实测封装**） | ≈0.02 W（PP1，后证实不可靠，见第六节） |

更关键的是**可信度**：新的 CPU/内存两项来自硬件能量计数器，旧值全部来自猜测公式。GPU 则改用厂商遥测（第六节）。

## 二、选定方案：Windows Energy Metering Interface (EMI)

### 与笔吧验机的关系

笔吧验机 `Plugins/StressTest/SensorMonitorService.cs` 的做法：
`LibreHardwareMonitor` 的 `Computer { IsCpuEnabled=true, IsGpuEnabled=true }` → 找 `SensorType.Power` 且名含 `"Package"` 的传感器 → **PawnIO 签名 Ring0 驱动**执行 `RDMSR` 读 Intel RAPL MSR（`0x606` 单位、`0x611` PKG、`0x619` DRAM、`0x639` PP0、`0x641` PP1）→ LHM 换算成瓦特。2 秒轮询，`null / ≤0` 视为该路不可用、其余路照常工作，订阅方异常不炸轮询，注册表查 PawnIO 而不信 LHM 静态缓存。

**本机 Win11 上，Windows 自己的 PPM 驱动已经把这组 RAPL 计数器通过标准设备接口公开了**，即 EMI：
`GUID_DEVICE_ENERGY_METER = {45BD8344-7ED6-49CF-A440-C276C933B053}`，
IOCTL 序列 `GET_VERSION → GET_METADATA_SIZE → GET_METADATA → GET_MEASUREMENT`，
`EMI_CHANNEL_MEASUREMENT_DATA { AbsoluteEnergy (pWh), AbsoluteTime (100ns) }`，
功率 `P(W) = ΔAbsoluteEnergy × 3.6e-9 / (ΔAbsoluteTime × 1e-7)`。

| | 笔吧验机：LHM + PawnIO | 本方案：Windows EMI |
|---|---|---|
| 底层计数源 | Intel RAPL MSR | **同一组** Intel RAPL MSR（经微软 PPM 驱动暴露） |
| 内核驱动 | 需安装第三方签名驱动 | 系统自带，零驱动 |
| 权限 | 安装 + 运行时都要管理员 | 普通用户（`FILE_READ_ACCESS`） |
| 运行时依赖 | .NET / LibreHardwareMonitorLib | 无（Win32 `setupapi.lib` + `DeviceIoControl`） |
| 数据形态 | 已换算的瞬时 W | 累计能量（pWh）+ 设备时间戳，客户端差分 |
| 消费方 | 验机工具自用 | Firefox power profiler、Chromium、Zeus、CodeCarbon 等公开项目 |

即：**保留笔吧验机的"读真实 RAPL 计数器 + 分路独立降级"内核，换用更稳定公开的官方通道**。EMI 也是微软文档明确支持多客户端共享的公开接口，不是逆向或未文档化技巧。

### 本机实测证据

设备路径（Win11 + Intel Core Ultra 7 256V / Lunar Lake）：
```
\\?\acpi#genuineintel_-_intel64_family_6_model_189_-_intel(r)_core(tm)_ultra_7_256v#0#{45bd8344-7ed6-49cf-a440-c276c933b053}
EMI version 2, OEM=Microsoft, Model=PPM, rev=1, channels=4
  ch0 RAPL_Package0_PKG   ch1 RAPL_Package0_DRAM
  ch2 RAPL_Package0_PP0   ch3 RAPL_Package0_PP1
```
编译负载时 2 秒均值：`PKG 18.630 W / DRAM 0.243 W / PP0 13.604 W / PP1 0.075 W`；
空闲时：`PKG 12.689 W / DRAM 0.167 W`；应用同期 1 秒读数 `14.5 / 14.0 / 12.8 W` —— **独立探针与应用一致**。

双句柄对照实验（`tool/emi_probe2.cpp`）证明 `AbsoluteEnergy` 是**全局累计计数器**（两个句柄同一时刻读数完全相同，`AbsoluteTime` 仅差 ~7.5 µs），因此多客户端共享不会导致读数被分摊；早先观察到的差异是编译活动造成的真实负载变化。

## 三、实现要点

- `windows/runner/emi_meter.h`：枚举 EMI 设备、按 `_PKG/_DRAM/_PP0/_PP1` 后缀定位通道、每次采样读测量并与上次差分。**首次调用只建基线**（能量计数器必须两次读数相减）。
- `windows/runner/battery_meter.h`：`IOCTL_BATTERY_QUERY_TAG → QUERY_INFORMATION → QUERY_STATUS`，仅当 `BATTERY_DISCHARGING && Rate<0` 且容量非相对单位时，用 `-Rate/1000` 得到电池侧整机功率；接 AC 时返回 -1（此时 `Rate` 是充电/浮充电流，**不是**整机功率）。
- `power_collector_plugin.cpp` 功率模型（不重复计入核显，详见第六节）：
  ```
  PKG = RAPL_Package0_PKG 实测
  GPU_IN_PKG = 封装内 GPU 功率（口径 v3：默认按 PDH 利用率估算，见第六节）
  GPU_OUT    = 独显（NVML / ADL 非集成）实测功率
  gpuW = GPU_IN_PKG + GPU_OUT
  cpuW = PKG − GPU_IN_PKG                    ⇒ cpuW + gpuW = PKG + GPU_OUT
  otherW = 固定基线 + DRAM 实测
  diskW = min(8 W, 0.4 W 静态 + 0.01 W/(MB/s) × 总磁盘吞吐)
  totalW = cpuW + gpuW + diskW + otherW
  ```
  EMI 不可用时 CPU 回退 TDP 估算；核显无可靠厂商计数器时用 `gpuTdp × PDH 实测 GPU 利用率 × 0.35` 估算并钳在 PKG 的 70% 内以维持守恒。`source` 按 CPU/GPU 两侧是否硬件实测分 `hardware / hybrid / estimate` 三档。
- 口径版本 `kMeteringVersion = 3`（原生）与 `Metering.version = 3`（Dart）必须同步递增：任何改变功率语义的调整都要升版，历史数据据此隔离——`rangeStats` 过滤掉口径不符的原始样本，`AggregateRepository.load()` 直接丢弃口径不符的小时桶，不让不同口径的读数混进同一个均值。
- 降级口径借鉴笔吧验机：`null / 非有限 / ≤0 / 越界` 一律视为该路不可用，其余路照常；`source` 反映用户看到的**分摊结果可信度**。
- **Lunar Lake S0ix 保护**：`MSR_PKG_ENERGY_STATUS` 在 S0ix 不递增，唤醒后 ~10 ms 内一次性补记整段睡眠能量，会把功率放大几十倍。`EmiMeter` 比较设备 `AbsoluteTime` 差与墙钟差（比值不在 [0.5,2.0] 即判可疑）并限制 PKG ≤ 300 W，可疑样本标记 `emiSuspect` 并丢弃本次读数、不写进统计。
- `SystemCpuLoad()` 改为相邻两次 `GetSystemTimes` 增量：`1 - Δidle / Δ(kernel+user)`。实测 `cpuLoad` 从恒定 0.1603 变为 0.14–0.63 正常波动。
- 磁盘系数改为 `0.01 W/(MB/s)`、上限 8 W；`core/config.dart` 增加 `configVersion=2`，对 v1 恰好为旧默认值 `0.35` 的配置自动迁移并打 `config.migrated` 日志，用户自定义值予以保留。
- 口径透明化：仪表盘新增「测量口径」卡片，分别显示**硬件实测** `measuredWatts`、`估算` `estimatedWatts`、CPU 封装实测 `emiPackageWatts`，并在放电时显示电池侧整机实测 `batteryWatts`；设置页新增「Windows EMI 硬件计量」能力标记与通道名列表。
- 审计字段落盘：JSONL 新增 `emi / emiPkg / hw / est / bat`，历史数据缺字段时按 0 / -1 兼容。

## 四、精度边界（必须诚实说明）

1. **EMI/RAPL 只覆盖 CPU 封装域**（含核显、uncore）与 DRAM 域。屏幕、风扇、SSD、无线、VRM 损耗都不在其中，仍用固定基线估算——这是当前总功率的主要不确定度。仪表盘把两者分列，不再伪装成一个"精确整机读数"。
2. **Windows 没有任何公开接口给出墙插侧整机真实功率**。`BATTERY_POWER_ON_LINE` 时电池 `Rate` 无效；`\Power Meter(_Total)\Power` 依赖 OEM 驱动，消费级机器通常恒 0。要真·墙插功率只能外接功率计或 OEM 的 ACPI 4.0 `ACPI000D` 电力计量设备。
3. **进程级能耗永远是归因估计**：没有任何 Windows API 提供"每进程真实焦耳"。本应用用进程 CPU/GPU/磁盘占用把**已测得的**封装功率分摊到应用，比过去把估算总量再分摊要准得多，但仍是归因而非计量。
4. 采样间隔 1 秒，EMI 给的是区间平均功率，天然平滑掉毫秒级尖峰；这是能量积分的物理特性，不是误差。
5. 固定基线可在设置页手动校准。**推荐校准方法**：拔掉 AC，用仪表盘显示的"电池侧整机实测"减去"硬件实测"，把差值填进「基础功耗」——这是用公开 Win32 电池 API 做的独立交叉校验。

## 五、后续升级路径（按性价比排序）

| 优先级 | 做法 | 收益 / 代价 |
|---|---|---|
| 1 | 拔电时用电池 `Rate` 自动校准 `baseWatts`（已有 `batteryWatts` 数据，缺一个"一键校准"按钮） | 消除最大不确定度；零新依赖 |
| 2 | 把 `baseWatts` 从常数改为随屏幕亮度/风扇档位变化的轻量模型 | 需 PDH / WMI 亮度接口，收益中等 |
| 3 | PDH `\Energy Meter(_Total)\Power`（若 OEM 提供） | 可能直接拿到整机功率；多数消费机为 0 |
| 4 | PawnIO + `IntelMSR.bin` 直接读 `0x606/0x611` | 仅当 EMI 缺失（Win10 / OEM 阉割）时才有意义；要签名驱动 + 管理员 + LGPL 模块分发义务 |
| 5 | LibreHardwareMonitor `/metrics` HTTP 端点 | WMI provider 已在 0.9.5 移除，HTTP 格式有变动，不如直接用 EMI |
| 6 | 外接 USB-C 功率计 | 唯一能拿到墙插侧真值的方式，需硬件 |

## 六、GPU 通用型：NVIDIA / AMD / Intel 三家都能测

### 为什么之前 GPU 显示 0
- `gpuWatts` 取自 EMI 的 `RAPL_Package0_PP1`（Intel 传统图形域）。Intel 上游 patch 「perf/x86/rapl: Fix PP1 event for Intel Meteor/Lunar Lake」明确记录：GPU 未上电（RC6 电源门控）时 `MSR_PP1_ENERGY_STATUS` 返回 0，且部分启动会永久读 0（Lunar Lake 实测失败率 8/20）。本机 PP1 长期 0.015–0.075 W，卡片四舍五入成 0.0 W。
- `gpuAvailable`（进程级 GPU 占用）由 `nvmlDeviceGetProcessUtilization` 决定，只对 NVIDIA 有效；本机是 Intel Arc 140V 核显，因此永远 false，GPU 维度分摊也一直降级为 CPU 二次分摊。

### 通用方案：厂商遥测 + OS 级进程占用
| 厂商 | 功率来源（公开 ABI） | 单位/换算 | 实现 |
|---|---|---|---|
| **Intel** | IGCL `ControlLib.dll` → `ctlInit` → `ctlEnumerateDevices` → `ctlEnumPowerDomains` → `ctlPowerGetEnergyCounter` | `energy` µJ、`timestamp` µs，`ΔE/Δt` 直接得 W | `gpu_power.h` 的 `IgclPower`，首次建基线、丢弃 0→非 0 跳变与 >500 W 异常 |
| **NVIDIA** | NVML `nvmlDeviceGetPowerUsage` | mW → /1000 W，瞬时读数 | 原有 `Nvml` 类 |
| **AMD** | ADL `atiadlxx.dll` → `ADL2_Main_Control_Create` → `ADL2_Adapter_AdapterInfo_Get` → `ADL2_New_QueryPMLogData_Get` | `ADLPMLogDataOutput.sensors[id].value` **就是整瓦**（LHM 与 PresentMon 均为 factor=1.0） | `gpu_power.h` 的 `AdlPower`，按 `ASIC_POWER(23) → GFX_POWER(30) → BOARD_POWER(73) → SOC_POWER(17)` 依次取有效值 |
| **进程级占用（三家通用）** | Windows PDH `\GPU Engine(*)\Utilization Percentage` | 实例名 `pid_<PID>_luid_..._eng_<M>_engtype_<TYPE>`，按 pid 取最忙引擎的 max（对齐任务管理器），整卡取全局 max | `gpu_engine_pdh.h`，`PdhGetFormattedCounterArrayW`，无需管理员 |

三者都是**动态加载**，DLL 不存在是正常降级，不引入静态依赖；CMake 仅新增 `pdh.lib`。同一台机器可同时有多个 provider（如 Intel 核显 + NVIDIA 独显），功率逐路求和。

### 不重复计入的关键
核显位于 CPU RAPL Package 内，独显在其外。因此按 provider 标记 `inside_cpu_package`：
```
cpu_w = PKG − Σ(封装内 GPU)
gpu_w = Σ(封装内 GPU) + Σ(独显实测)
     ⇒ cpu_w + gpu_w = PKG + Σ(独显实测)
```
`source` 也从单一 NVML 判断升级为「CPU/GPU 两侧硬件实测状态」三档判定。

### 口径 v3：封装内 GPU 默认按利用率估算，不采信厂商计数器
第九轮曾把 IGCL 计数器当作封装内 GPU 的实测值。第十轮实跑发现它不可信：
- **PP1 与 IGCL 逐秒读数完全一致**（同源 RAPL 域），说明 IGCL 的 `ctlPowerGetEnergyCounter` 在本机并未给出独立于 PP1 的核显功耗，两者都严重低估 Lunar Lake 的核显实际功耗。
- 采信它的后果是 GPU 恒显 0 W，并把全部封装功率错误地算进 CPU。

因此口径 v3 的判据为：
```
估算 = gpuTdp × clamp(PDH 利用率 / 100, 0, 1) × 0.35
if 无厂商遥测                          → 用估算，gmeth = "estimate(pdh)"
else if 封装内厂商读数 < max(估算×0.15, 0.5 W) → 用估算，gm=false，gmeth = "estimate(pdh)：厂商计数器仅覆盖子域"
else                                   → 采用厂商读数，gm=true
```
**0.5 W 绝对下限不可省**：只用「低于估算的 15%」时，若用户把 `gpuTdpWatts` 配得很低，估算值本身极小，判据永不触发，标签会继续谎称「厂商实测」。独显（NVML / 封装外 ADL）读数覆盖整卡，不受此限，直接采用。

同时磁盘分量加入 `0.4 W` 静态功耗：SSD 空闲并非零功耗，此前无 I/O 时恒为 0 属低估。

### 本机实测证据
- `ControlLib.dll` 版本 1.3.306，导出齐全；`tool/igcl_probe.cpp` 最小 ABI 探针：`ctlInit=0`、1 个设备、1 个电源域，1 秒差分 `E=524624194529→524624460703 µJ`、`dt=1009788 µs` → **0.2636 W**（口径 v2 时期的读数）。
- 口径 v2 时期应用内 IGCL 读数 `gpuW` 0.0638–0.3640 W（29 样本，均值 0.1019 W），与 PDH `gpuLoad` 相关系数 **0.362**；`cpuW + gpuW − emiPkg` 最大误差 **0.000000000 W**（严格守恒）。
- **口径 v3 之后**：PP1 与 IGCL 逐秒读数完全一致，故两者均被判定为「仅覆盖子域」而弃用；GPU 卡片显示「负载 x% · 按占用率估算」，顶部徽标从「EMI 硬件实测」变为「混合读数」，`gm:false`。守恒关系不变。
- AMD/NVIDIA 路径在本机为休眠状态（无对应 DLL），但 ABI 与换算已按 LHM / PresentMon / ADL SDK 对齐并编译通过；换机即自动启用。

### 仍无解的部分
**没有任何 Windows 公开 API 给出「每进程真实 GPU 焦耳」**：D3DKMT 只给 `RunningTime`（且标注 Reserved for system use），IGCL/ADL/NVML 的功率都是设备级。因此「应用功耗」里的 GPU 部分始终是「设备实测功率 × 进程 GPU 引擎占用份额」的线性归因，属于估算；UI 已明确标注，不伪装成计量值。

## 七、验证

- `flutter analyze` → No issues found；`flutter build windows` → 成功
- `dart run test/properties.dart` → **51 条属性 / 1940 trials / 0 失败 / 0 缺口 / 14 FIXED**
  新增 `BUG-15`（EMI 官方 IOCTL 序列）、`BUG-16`（CPU 负载增量）、`BUG-17`（SSD 系数与迁移）、`BUG-18`（电池仅放电时上报）、`BUG-19`（三家 provider + PDH）、`BUG-20`（PDH pid 解析与 max 聚合）、`BUG-21`（封装内不重复计入）、`INV-22`（pWh→W 换算）、`INV-23`（审计字段往返）、`INV-24`（三家拆分守恒 200 trials）；`GAP-06` 刻画更新为三档 source 语义。
- 真实运行：JSONL 出现 `src:"hardware"`、`emi:true`、`emiPkg` 与独立探针一致；`cpuLoad` 正常波动；`diskW` 从 20 W 峰值降到 0.06–0.12 W；`config.json` 自动迁移为 `diskWattsPerMBps: 0.01`、`configVersion: 2`；GPU 侧 `gpuOk:true / gm:true / gmeth:"igcl "` 且读数随 `gpuLoad` 变化、与封装守恒。
- 口径 v3 回归（第十轮）：`dart run test/properties.dart` → **51 条属性 / 1940 trials / 0 失败 / 0 缺口 / 14 FIXED**；`flutter build windows --release` 成功；实跑确认 GPU 标签不再谎称实测、磁盘空闲读数不再为 0、旧口径小时桶在清洗后不再进入统计。
