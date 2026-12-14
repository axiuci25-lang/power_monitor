# 实时功耗监控（power_monitor）

Windows 桌面端的实时功耗监控工具：显示整机与各分量（CPU / GPU / 磁盘 / 其他）的实时功率，
并提供**应用平均功耗**、**功耗热力图**、**区间平均功耗**三类统计。默认开机自启，可在设置页关闭。

技术栈：Flutter 3.50（Windows 桌面）+ 原生 C++ 采集插件（MethodChannel `com.pcxx.power_monitor/collector`），
纯 Dart JSONL + JSON 存储，无 SQLite、无第三方驱动、无管理员权限依赖（安装本身需要管理员，见安装一节）。

## 功能

| 页面 | 内容 |
|---|---|
| 实时 | 整机功率、四个分量、趋势折线（带坐标轴刻度，鼠标悬停显示时间与功耗）、当前应用分摊、「测量口径」卡片 |
| 应用 | 按应用统计平均功率与累计电量，支持时间窗口筛选 |
| 热力图 | 星期 × 小时（7×24）平均功耗矩阵，样本不足时给出稀疏警告 |
| 区间 | 自选起止时间的均值 / 峰值 / 最小值 / 累计电量 |
| 设置 | 采样间隔、TDP、基础功耗、磁盘系数、自启开关、EMI 能力标记、「用电池读数校准基线」 |

关闭窗口后程序常驻系统托盘（托盘菜单：显示窗口 / 退出）。

## 测量口径（请先读这一节）

当前计量口径版本 `Metering.version = 3`。任何改变功率语义的调整都会升版，
历史数据按口径隔离——不同口径的读数不会混进同一个均值。

```
PKG      = Windows EMI 的 RAPL_Package0_PKG 能量计数器差分（硬件实测）
GPU_IN   = 封装内 GPU 功率（核显；口径 v3 默认按 PDH 利用率估算，见下）
GPU_OUT  = 独显实测（NVIDIA NVML / AMD ADL）
cpuW     = PKG − GPU_IN
gpuW     = GPU_IN + GPU_OUT            ⇒ cpuW + gpuW = PKG + GPU_OUT
otherW   = baseWatts + EMI DRAM 实测
diskW    = min(8 W, 0.4 W 静态 + diskWattsPerMBps × 磁盘吞吐)
totalW   = cpuW + gpuW + diskW + otherW
```

**必须知道的边界：**

1. **EMI/RAPL 只覆盖 CPU 封装域与 DRAM 域。** 屏幕、风扇、SSD、无线、VRM 损耗都不在其中，
   仍用固定基线 `baseWatts` 估算——这是总功率的主要不确定度。仪表盘把「硬件实测」与「估算」分列显示。
2. **核显功率是估算，不是实测。** EMI 的 `PP1` 图形域与 Intel IGCL 能量计数器在本机逐秒读数完全一致
   （同源 RAPL 域），两者都严重低估 Lunar Lake 核显功耗。因此封装内 GPU 默认按
   `gpuTdp × PDH 实测 GPU 利用率 × 0.35` 估算；厂商计数器低于 `max(估算 × 15%, 0.5 W)` 时弃用，
   标签显示「按占用率估算」而不是「厂商实测」。
3. **Windows 没有公开接口给出墙插侧整机真实功率。** 接 AC 时电池 `Rate` 无效（数据里 `bat:-1` 是正确行为）；
   拔电时可用「电池侧整机实测」与「硬件实测」的差值校准 `baseWatts`。
4. **进程级能耗永远是归因估计**（设备实测功率 × 进程占用份额），不存在「每进程真实焦耳」的公开 API。
   应用页的 GPU 分量同理：设备级功率 × 进程 GPU 引擎占用份额。

## 环境与构建

| 项 | 值 |
|---|---|
| Flutter | 3.50.3 stable |
| 工具链 | VS 2022 BuildTools（MSVC + Windows SDK 10.0.26100.0） |
| 产物 | `build/windows/x64/runner/Release/power_monitor.exe` |

```bash
flutter pub get
flutter analyze
flutter build windows --release
dart run test/properties.dart      # 属性测试套件（flutter test 在本机会挂起，故绕开）
```

## 安装（MSI）

```bash
dotnet tool install --tool-path ./.wixtool wix --version 5.0.2
./.wixtool/wix build -arch x64 -o power_monitor.msi installer/power_monitor.wxs
```

`installer/power_monitor.wxs` 由 `installer/gen_wxs.mjs` 按 `build/windows/x64/runner/Release` 的实际文件生成。
安装为每机安装（需要管理员），默认目录 `C:\Program Files\power_monitor`，并创建开始菜单快捷方式。
首次启动时程序会把自启注册表项（`HKCU\...\CurrentVersion\Run`）指向安装目录下的 exe。

## 数据文件

位于 `%APPDATA%\power_monitor`：

- `config.json`：采样间隔、TDP、基础功耗、磁盘系数、`configVersion`
- `samples/YYYY-MM-DD.jsonl`：一行一条采样，保留 7 天
- `aggregates.json`：小时桶 + 应用桶，保留 365 天

JSONL 字段：`ts` 时间戳、`w` 总功率、`cpuW/gpuW/diskW/otherW` 分量、`cpuLoad/gpuLoad` 占用、
`src`（`hardware` / `hybrid` / `estimate`）、`dt` 该样本代表的秒数、`emi/emiPkg` 封装实测、
`pp0/pp1` 核心域/图形域实测（仅审计，不参与分摊）、`hw/est` 实测与估算合计、
`bat` 电池侧整机实测、`gm/gmeth` GPU 是否厂商实测及方法、`mv` 计量口径版本。

## 目录结构

```
lib/
  app/        主题（AppTypography 字阶 token）、controller 初始化编排
  core/       配置、计量口径版本、路径、日志
  platform/   MethodChannel 桥接、自启注册表
  data/       采样/聚合模型与仓储
  domain/     采样调度（代际令牌并发状态机）、多维分摊、统计
  ui/         5 个页面 + 通用组件 + Fmt 数值格式
windows/runner/
  power_collector_plugin.cpp   采集与功率模型
  emi_meter.h                  Windows EMI 能量计数器
  battery_meter.h              电池放电速率
  gpu_power.h                  IGCL / ADL / NVML 三家动态加载
  gpu_engine_pdh.h             PDH 跨厂商进程 GPU 占用
test/properties.dart           属性测试套件（BUG / INV / GAP 三类）
tool/*_probe.cpp               可复现的硬件诊断探针
docs/                          进度、不变量证明、计量方案、性能调研
installer/                     MSI 打包清单与生成脚本
```

## 文档

- `docs/progress.md`：十轮开发进度与每轮验证数据
- `docs/invariants.md`：I01–I24 形式化不变量与反例修复证据
- `docs/metering.md`：测量根因、EMI 方案、三家 GPU ABI、精度边界
- `docs/optimization.md`：性能 / 体积 / 内存基线与优化路线
- `docs/HANDOFF.md`：面向零记忆接手者的交接文档

## 贡献者

- [@axiuci](https://github.com/axiuci)
