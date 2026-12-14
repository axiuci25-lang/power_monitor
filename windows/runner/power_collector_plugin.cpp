#include "power_collector_plugin.h"

#include "battery_meter.h"
#include "emi_meter.h"
#include "gpu_engine_pdh.h"
#include "gpu_power.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>
#include <psapi.h>
#include <tlhelp32.h>
#include <windows.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace power_monitor {
namespace {

// 计量口径版本：任何会改变功率语义的口径调整都必须递增。
// Dart 侧据此给样本打标，历史旧口径数据可被识别并隔离。
constexpr int kMeteringVersion = 3;


using EncodableValue = flutter::EncodableValue;
using EncodableMap = flutter::EncodableMap;
using EncodableList = flutter::EncodableList;
using MethodChannel = flutter::MethodChannel<EncodableValue>;
using MethodCall = flutter::MethodCall<EncodableValue>;
using MethodResult = flutter::MethodResult<EncodableValue>;

constexpr char kChannelName[] = "com.pcxx.power_monitor/collector";

// ---------- NVML 动态加载：驱动未安装时自动降级 ----------
struct NvmlUtilization {
  unsigned int gpu;
  unsigned int memory;
};
struct NvmlProcessUtilizationSample {
  unsigned int pid;
  unsigned long long timeStamp;
  unsigned int smUtil;
  unsigned int memUtil;
  unsigned int encUtil;
  unsigned int decUtil;
};
using NvmlInit = int (*)();
using NvmlShutdown = int (*)();
using NvmlGetHandle = int (*)(unsigned int, void**);
using NvmlGetPower = int (*)(void*, unsigned int*);
using NvmlGetUtil = int (*)(void*, NvmlUtilization*);
using NvmlGetProcUtil =
    int (*)(void*, NvmlProcessUtilizationSample*, unsigned int*);

class Nvml {
 public:
  Nvml() {
    dll_ = ::LoadLibraryW(L"nvml.dll");
    if (!dll_) return;
    init_ = reinterpret_cast<NvmlInit>(::GetProcAddress(dll_, "nvmlInit_v2"));
    if (!init_) {
      init_ = reinterpret_cast<NvmlInit>(::GetProcAddress(dll_, "nvmlInit"));
    }
    shutdown_ =
        reinterpret_cast<NvmlShutdown>(::GetProcAddress(dll_, "nvmlShutdown"));
    get_handle_ = reinterpret_cast<NvmlGetHandle>(
        ::GetProcAddress(dll_, "nvmlDeviceGetHandleByIndex_v2"));
    if (!get_handle_) {
      get_handle_ = reinterpret_cast<NvmlGetHandle>(
          ::GetProcAddress(dll_, "nvmlDeviceGetHandleByIndex"));
    }
    get_power_ = reinterpret_cast<NvmlGetPower>(
        ::GetProcAddress(dll_, "nvmlDeviceGetPowerUsage"));
    get_util_ = reinterpret_cast<NvmlGetUtil>(
        ::GetProcAddress(dll_, "nvmlDeviceGetUtilizationRates"));
    get_proc_util_ = reinterpret_cast<NvmlGetProcUtil>(
        ::GetProcAddress(dll_, "nvmlDeviceGetProcessUtilization"));
    if (!init_ || !get_handle_ || !get_power_) return;
    if (init_() != 0) return;
    if (get_handle_(0, &device_) != 0) return;
    ready_ = true;
    process_util_ready_ = get_proc_util_ != nullptr;
  }

  ~Nvml() {
    if (ready_ && shutdown_) shutdown_();
    if (dll_) ::FreeLibrary(dll_);
  }

  bool ready() const { return ready_; }
  bool process_util_ready() const { return process_util_ready_; }

  // 返回瓦特；失败返回 -1。
  double PowerWatts() const {
    if (!ready_ || !get_power_) return -1;
    unsigned int mw = 0;
    if (get_power_(device_, &mw) != 0) return -1;
    return static_cast<double>(mw) / 1000.0;
  }

  // 返回 0..1；失败返回 -1。
  double GpuLoad() const {
    if (!ready_ || !get_util_) return -1;
    NvmlUtilization u{0, 0};
    if (get_util_(device_, &u) != 0) return -1;
    return std::min(1.0, static_cast<double>(u.gpu) / 100.0);
  }

  std::unordered_map<DWORD, double> ProcessGpuPercent() const {
    std::unordered_map<DWORD, double> out;
    if (!ready_ || !get_proc_util_) return out;
    std::vector<NvmlProcessUtilizationSample> buf(256);
    unsigned int count = static_cast<unsigned int>(buf.size());
    if (get_proc_util_(device_, buf.data(), &count) != 0) return out;
    count = std::min(count, static_cast<unsigned int>(buf.size()));
    for (unsigned int i = 0; i < count; ++i) {
      out[static_cast<DWORD>(buf[i].pid)] =
          static_cast<double>(buf[i].smUtil);
    }
    return out;
  }

 private:
  HMODULE dll_ = nullptr;
  void* device_ = nullptr;
  bool ready_ = false;
  bool process_util_ready_ = false;
  NvmlInit init_ = nullptr;
  NvmlShutdown shutdown_ = nullptr;
  NvmlGetHandle get_handle_ = nullptr;
  NvmlGetPower get_power_ = nullptr;
  NvmlGetUtil get_util_ = nullptr;
  NvmlGetProcUtil get_proc_util_ = nullptr;
};

// ---------- 进程快照 ----------
struct Snapshot {
  unsigned long long cpu_time = 0;  // 100ns 单位
  unsigned long long io_bytes = 0;
};

ULONGLONG FileTimeTo100ns(const FILETIME& ft) {
  return (static_cast<ULONGLONG>(ft.dwHighDateTime) << 32) |
         static_cast<ULONGLONG>(ft.dwLowDateTime);
}

std::string Utf8(const std::wstring& wide) {
  if (wide.empty()) return {};
  const int size = ::WideCharToMultiByte(
      CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()), nullptr, 0,
      nullptr, nullptr);
  std::string out(size, '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()),
                        &out[0], size, nullptr, nullptr);
  return out;
}

std::string BaseName(const std::string& path) {
  const auto pos = path.find_last_of("\\/");
  return pos == std::string::npos ? path : path.substr(pos + 1);
}

// ---------- 采集器 ----------
class Collector {
 public:
  Collector() : nvml_() { last_tick_ = ::GetTickCount64(); }

  EncodableMap Capabilities() const {
    EncodableMap m;
    m[EncodableValue("nvml")] = EncodableValue(nvml_.ready());
    m[EncodableValue("emi")] = EncodableValue(emi_.ready());
    m[EncodableValue("emiModel")] = EncodableValue(emi_.hardware_model());
    m[EncodableValue("emiChannels")] = EncodableValue(emi_.channels());
    m[EncodableValue("processGpu")] = EncodableValue(gpu_pdh_.ready());
    m[EncodableValue("processGpuPdh")] = EncodableValue(gpu_pdh_.ready());
    m[EncodableValue("igcl")] = EncodableValue(igcl_.ready());
    m[EncodableValue("adl")] = EncodableValue(adl_.ready());
    m[EncodableValue("gpuPowerMethods")] = EncodableValue(GpuPowerMethods());
    m[EncodableValue("meteringVersion")] = EncodableValue(kMeteringVersion);
    m[EncodableValue("processCpu")] = EncodableValue(true);
    m[EncodableValue("processDisk")] = EncodableValue(true);
    const std::string note = emi_.ready()
        ? "CPU 封装/内存功耗来自 Windows EMI 官方 RAPL 计量（" +
              emi_.hardware_model() + "）；核显功耗在 EMI 中只覆盖子域"
              "（RAPL PP1，实测远低于真实值），故按 GPU 利用率 × TDP 估算"
              "并如实标注；独显若存在则取 " + GpuPowerMethods() + " 整卡遥测；"
              "进程 GPU 占用来自 Windows PDH（N/A/I 三家通用）；"
              "屏幕/风扇/SSD 等非 RAPL 域为固定基线估算；拔电时可用电池放电速率交叉校验"
        : std::string("EMI 不可用：CPU 为 TDP 估算；GPU 功耗来自 ") +
              GpuPowerMethods() + "；进程 GPU 占用来自 Windows PDH（三家通用）";
    m[EncodableValue("note")] = EncodableValue(note);
    return m;
  }

  EncodableMap Sample(const EncodableMap& args) {
    const double cpu_tdp = GetDouble(args, "cpuTdpWatts", 65.0, 0.1, 500.0);
    const double gpu_tdp = GetDouble(args, "gpuTdpWatts", 120.0, 0.0, 1000.0);
    const double base = GetDouble(args, "baseWatts", 8.0, 0.0, 500.0);
    const double disk_w_per_mbps =
        GetDouble(args, "diskWattsPerMBps", 0.01, 0.0, 0.5);

    const ULONGLONG now_tick = ::GetTickCount64();
    const double dt = std::max(
        0.001,
        static_cast<double>(now_tick - last_tick_) / 1000.0);
    last_tick_ = now_tick;

    const double cpu_load = SystemCpuLoad();
    // Vendor-neutral process GPU utilization (PDH), works on N/A/I.
    const auto gpu_by_pid_pdh = gpu_pdh_.Sample();
    const double gpu_utilization = gpu_pdh_.total_utilization();
    // Hardware GPU power: try every vendor that is actually present.
    // 封装内（核显）与封装外（独显）分开累计：两者的可信度与扣减规则不同。
    double gpu_in_pkg_watts = 0;
    double gpu_out_pkg_watts = 0;
    bool gpu_in_pkg_vendor = false;
    std::string gpu_method;
    if (igcl_.ready()) {
      const auto r = igcl_.Sample();
      if (r.valid) {
        if (r.inside_cpu_package) {
          gpu_in_pkg_watts += r.watts;
          gpu_in_pkg_vendor = true;
        } else {
          gpu_out_pkg_watts += r.watts;
        }
        gpu_method += "igcl ";
      }
    }
    if (nvml_.ready()) {
      const double w = nvml_.PowerWatts();
      if (w >= 0) {
        gpu_out_pkg_watts += w;
        gpu_method += "nvml ";
      }
    }
    if (adl_.ready()) {
      const auto r = adl_.Sample();
      if (r.valid) {
        if (r.inside_cpu_package) {
          gpu_in_pkg_watts += r.watts;
          gpu_in_pkg_vendor = true;
        } else {
          gpu_out_pkg_watts += r.watts;
        }
        gpu_method += "adl ";
      }
    }
    const bool gpu_vendor_telemetry = !gpu_method.empty();
    // Windows EMI: differential RAPL energy counters, hardware measured.
    const auto emi = emi_.Sample(dt);
    // Independent whole-system cross-check, valid only while on battery.
    const double battery_w = battery_.DischargeWatts();

    EncodableList processes;
    std::unordered_map<DWORD, Snapshot> current;
    // PDH replaces NVML's NVIDIA-only process utilization; NVIDIA readings,
    // when available, are merged by taking the larger of the two.
    auto gpu_by_pid = gpu_by_pid_pdh;
    if (nvml_.process_util_ready()) {
      for (const auto& [pid, value] : nvml_.ProcessGpuPercent()) {
        auto& slot = gpu_by_pid[pid];
        if (value > slot) slot = value;
      }
    }

    // 路径查询被拒的进程（多为系统进程）用工具快照补名，避免界面出现
    // "pid:1234" 这类用户无法识别的条目。快照一次，整轮复用。
    std::unordered_map<DWORD, std::string> fallback_names;
    {
      const HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
      if (snap != INVALID_HANDLE_VALUE) {
        PROCESSENTRY32W pe{};
        pe.dwSize = sizeof(pe);
        if (::Process32FirstW(snap, &pe)) {
          do {
            fallback_names[pe.th32ProcessID] = Utf8(pe.szExeFile);
          } while (::Process32NextW(snap, &pe));
        }
        ::CloseHandle(snap);
      }
    }

    // Grow the PID buffer until EnumProcesses returns less than capacity,
    // so a busy machine is never silently truncated.
    std::vector<DWORD> pids(1024);
    DWORD bytes_needed = 0;
    DWORD count = 0;
    for (int attempt = 0; attempt < 10; ++attempt) {
      const DWORD capacity = static_cast<DWORD>(pids.size());
      if (!::EnumProcesses(pids.data(), capacity * sizeof(DWORD),
                           &bytes_needed)) {
        break;
      }
      if (bytes_needed < capacity * sizeof(DWORD)) {
        count = bytes_needed / sizeof(DWORD);
        break;
      }
      pids.resize(pids.size() * 2);
    }

    for (DWORD i = 0; i < count; ++i) {
      const DWORD pid = pids[i];
      if (pid == 0) continue;
      HANDLE h = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
      if (!h) continue;

      FILETIME creation, exit, kernel, user;
      IO_COUNTERS io{};
      const bool has_time =
          ::GetProcessTimes(h, &creation, &exit, &kernel, &user) != 0;
      const bool has_io = ::GetProcessIoCounters(h, &io) != 0;

      // Long paths: on ERROR_INSUFFICIENT_BUFFER, lpdwSize carries the
      // required length, so grow and retry once.
      std::vector<wchar_t> path(MAX_PATH);
      DWORD path_size = static_cast<DWORD>(path.size());
      bool has_path =
          ::QueryFullProcessImageNameW(h, 0, path.data(), &path_size) != 0;
      if (!has_path && path_size > path.size()) {
        path.resize(path_size + 1);
        path_size = static_cast<DWORD>(path.size());
        has_path =
            ::QueryFullProcessImageNameW(h, 0, path.data(), &path_size) != 0;
      }
      ::CloseHandle(h);

      Snapshot snap;
      if (has_time) {
        snap.cpu_time = FileTimeTo100ns(kernel) + FileTimeTo100ns(user);
      }
      if (has_io) {
        snap.io_bytes = static_cast<unsigned long long>(
            io.ReadTransferCount + io.WriteTransferCount);
      }
      current[pid] = snap;

      const auto prev = previous_.find(pid);
      if (prev == previous_.end()) continue;
      const double cpu_delta =
          snap.cpu_time > prev->second.cpu_time
              ? static_cast<double>(snap.cpu_time - prev->second.cpu_time)
              : 0.0;
      const double io_delta =
          snap.io_bytes > prev->second.io_bytes
              ? static_cast<double>(snap.io_bytes - prev->second.io_bytes)
              : 0.0;
      // 100ns -> 秒；按逻辑核数归一化为百分比，并钳制到 [0,100]：
      // 时钟漂移/采样抖动会让 dt 远小于进程 CPU 时间增量，此时原始值可 >100。
      const double cpu_percent = std::clamp(
          (cpu_delta / 1e7) / (dt * static_cast<double>(core_count_)) * 100.0,
          0.0, 100.0);
      const double disk_bps = io_delta / dt;
      double gpu_percent = 0;
      const auto g = gpu_by_pid.find(pid);
      if (g != gpu_by_pid.end()) gpu_percent = g->second;

      if (cpu_percent <= 0 && gpu_percent <= 0 && disk_bps <= 0) continue;
      const std::string full =
          has_path ? Utf8(std::wstring(path.data(), path_size)) : std::string();
      // 优先用镜像路径的真实文件名；路径不可用时退到快照名，最后才用 pid。
      std::string name;
      if (has_path) {
        name = BaseName(full);
      } else {
        const auto it = fallback_names.find(pid);
        name = it != fallback_names.end() && !it->second.empty()
                   ? it->second
                   : ("进程 #" + std::to_string(pid));
      }
      EncodableMap p;
      p[EncodableValue("pid")] = EncodableValue(static_cast<int32_t>(pid));
      p[EncodableValue("name")] = EncodableValue(name);
      p[EncodableValue("exePath")] = EncodableValue(full);
      p[EncodableValue("cpuPercent")] = EncodableValue(cpu_percent);
      p[EncodableValue("gpuPercent")] = EncodableValue(gpu_percent);
      p[EncodableValue("diskBytesPerSec")] = EncodableValue(disk_bps);
      processes.push_back(EncodableValue(std::move(p)));
    }
    previous_ = std::move(current);

    // 核显功耗口径（本机实测结论）：
    //   EMI 只暴露 PKG / DRAM / PP0 / PP1 四个域，其中 PP1 与 IGCL 读的是
    //   同一个 RAPL 域，在 Lunar Lake 及之后的架构上仅统计极小子域——
    //   GPU 占用 8.5% 时 PP1 仅 0.22 W，而封装整体 5.1 W。
    //   因此核显不能采信厂商计数器读数，必须用「利用率 × TDP」估算并如实标注；
    //   采信它会让 GPU 恒显 0 W，并把全部封装功率错误地算进 CPU。
    //   独显（NVML / 封装外 ADL）读数覆盖整卡，不受此限，直接采用。
    //   降级判据带 0.5 W 绝对下限：用户把 GPU TDP 配得很低时估算值本身就很小，
    //   只用「低于估算的 15%」会永远不触发，标签于是继续谎称实测。
    const double gpu_estimate =
        gpu_tdp * std::clamp(gpu_utilization / 100.0, 0.0, 1.0) * 0.35;
    bool gpu_measured = gpu_vendor_telemetry;
    double in_pkg = gpu_in_pkg_watts;
    if (!gpu_vendor_telemetry) {
      in_pkg = gpu_estimate;
      gpu_method = "estimate(pdh)";
    } else if (gpu_in_pkg_vendor &&
               gpu_in_pkg_watts < std::max(gpu_estimate * 0.15, 0.5)) {
      in_pkg = gpu_estimate;
      gpu_measured = false;
      gpu_method = "estimate(pdh)：厂商计数器仅覆盖子域";
    }
    double gpu_w = gpu_out_pkg_watts + in_pkg;
    double cpu_w;
    if (emi.valid) {
      // 核显功耗位于封装内，必须从 PKG 扣掉才能避免与 CPU 重复计数；
      // 上限取 PKG 的 70%：核显不可能吃掉封装的绝大部分。
      const double pkg = emi.package_watts;
      in_pkg = std::clamp(in_pkg, 0.0, pkg * 0.7);
      gpu_w = gpu_out_pkg_watts + in_pkg;
      cpu_w = pkg - in_pkg;
    } else {
      cpu_w = std::clamp(cpu_tdp * cpu_load, 0.0, cpu_tdp * 2.0);
    }
    double total_disk_bytes = 0;
    for (const auto& p : processes) {
      const auto& m = std::get<EncodableMap>(p);
      const auto it = m.find(EncodableValue("diskBytesPerSec"));
      if (it != m.end()) {
        if (const auto* v = std::get_if<double>(&it->second)) total_disk_bytes += *v;
      }
    }
    // SSD 空闲也有约 0.4 W 静态功耗；此前无 I/O 时恒为 0 属低估。
    constexpr double kDiskIdleWatts = 0.4;
    const double disk_w = std::min(
        8.0, kDiskIdleWatts + disk_w_per_mbps * total_disk_bytes / 1000000.0);
    // DRAM energy is a separate measured RAPL domain, folded into "other".
    const double other_w = base + (emi.valid ? emi.dram_watts : 0.0);
    const double total_w = cpu_w + gpu_w + disk_w + other_w;

    const bool gpu_available = !gpu_by_pid.empty();
    const bool disk_available = true;
    // source 描述用户看到的分摊结果可信度：CPU 与 GPU 都是硬件实测才标
    // hardware；只有一侧硬件读数标 hybrid；两侧均为估算标 estimate。
    // 磁盘分量与固定基线本身是估算（不来自硬件计量），故不参与此判断。
    const char* source = (emi.valid && gpu_measured)
                             ? "hardware"
                             : ((emi.valid || gpu_measured) ? "hybrid"
                                                            : "estimate");

    const auto now_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                            std::chrono::system_clock::now().time_since_epoch())
                            .count();

    EncodableMap out;
    out[EncodableValue("timestampMs")] = EncodableValue(static_cast<int64_t>(now_ms));
    out[EncodableValue("totalWatts")] = EncodableValue(total_w);
    out[EncodableValue("cpuWatts")] = EncodableValue(cpu_w);
    out[EncodableValue("gpuWatts")] = EncodableValue(gpu_w);
    out[EncodableValue("diskWatts")] = EncodableValue(disk_w);
    out[EncodableValue("otherWatts")] = EncodableValue(other_w);
    out[EncodableValue("cpuLoad")] = EncodableValue(cpu_load);
    out[EncodableValue("gpuLoad")] =
        EncodableValue(std::clamp(gpu_utilization / 100.0, 0.0, 1.0));
    out[EncodableValue("source")] = EncodableValue(std::string(source));
    out[EncodableValue("gpuAvailable")] = EncodableValue(gpu_available);
    out[EncodableValue("diskAvailable")] = EncodableValue(disk_available);
    out[EncodableValue("emiAvailable")] = EncodableValue(emi.valid);
    out[EncodableValue("emiSuspect")] = EncodableValue(emi.suspect);
    out[EncodableValue("emiPackageWatts")] = EncodableValue(emi.package_watts);
    out[EncodableValue("emiCoresWatts")] = EncodableValue(emi.cores_watts);
    out[EncodableValue("emiGraphicsWatts")] = EncodableValue(emi.graphics_watts);
    out[EncodableValue("meteringVersion")] = EncodableValue(kMeteringVersion);
    out[EncodableValue("measuredWatts")] = EncodableValue(
        emi.valid ? emi.package_watts + emi.dram_watts : 0.0);
    out[EncodableValue("estimatedWatts")] =
        EncodableValue(emi.valid ? base + disk_w : total_w);
    out[EncodableValue("batteryWatts")] = EncodableValue(battery_w);
    out[EncodableValue("gpuMeasured")] = EncodableValue(gpu_measured);
    out[EncodableValue("gpuMethod")] = EncodableValue(gpu_method);
    out[EncodableValue("processes")] = EncodableValue(std::move(processes));
    return out;
  }

 private:
  std::string GpuPowerMethods() const {
    std::string s;
    if (igcl_.ready()) s += "IGCL(Intel) ";
    if (nvml_.ready()) s += "NVML(NVIDIA) ";
    if (adl_.ready()) s += "ADL(AMD) ";
    return s.empty() ? "无（按 GPU 利用率估算）" : s;
  }

  // Trust boundary: even if Dart-side validation is bypassed, clamp here too.
  static double GetDouble(const EncodableMap& args, const char* key,
                          double fallback, double lo, double hi) {
    const auto it = args.find(EncodableValue(key));
    if (it == args.end()) return fallback;
    double v = fallback;
    if (const auto* d = std::get_if<double>(&it->second)) {
      v = *d;
    } else if (const auto* i32 = std::get_if<int32_t>(&it->second)) {
      v = *i32;
    } else if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
      v = static_cast<double>(*i64);
    }
    if (!std::isfinite(v)) return fallback;
    return std::clamp(v, lo, hi);
  }

  // Instantaneous CPU load = 1 - dIdle / dTotal, where GetSystemTimes
  // returns cumulative 100ns counters. Using the cumulative ratio would
  // report the uptime average (nearly constant), not the current load.
  double SystemCpuLoad() {
    FILETIME idle, kernel, user;
    if (!::GetSystemTimes(&idle, &kernel, &user)) return 0;
    const ULONGLONG i = FileTimeTo100ns(idle);
    const ULONGLONG k = FileTimeTo100ns(kernel);
    const ULONGLONG u = FileTimeTo100ns(user);
    const ULONGLONG total = k + u;
    double load = 0;
    if (have_cpu_prev_ && total > cpu_prev_total_ && i >= cpu_prev_idle_ &&
        (i - cpu_prev_idle_) <= (total - cpu_prev_total_)) {
      const double dt = static_cast<double>(total - cpu_prev_total_);
      const double di = static_cast<double>(i - cpu_prev_idle_);
      load = 1.0 - di / dt;
    }
    cpu_prev_idle_ = i;
    cpu_prev_total_ = total;
    have_cpu_prev_ = true;
    return std::clamp(load, 0.0, 1.0);
  }

  Nvml nvml_;
  EmiMeter emi_;
  BatteryMeter battery_;
  IgclPower igcl_;
  AdlPower adl_;
  GpuEnginePdh gpu_pdh_;
  std::unordered_map<DWORD, Snapshot> previous_;
  ULONGLONG cpu_prev_idle_ = 0;
  ULONGLONG cpu_prev_total_ = 0;
  bool have_cpu_prev_ = false;
  ULONGLONG last_tick_ = 0;
  const int core_count_ = [] {
    SYSTEM_INFO si{};
    ::GetSystemInfo(&si);
    return std::max(1, static_cast<int>(si.dwNumberOfProcessors));
  }();
};

// 通道需与引擎同生命周期，使用静态持有避免析构早于引擎。
std::unique_ptr<MethodChannel> g_channel;
std::shared_ptr<Collector> g_collector;

}  // namespace

void RegisterPowerCollector(flutter::FlutterEngine* engine) {
  g_collector = std::make_shared<Collector>();
  g_channel = std::make_unique<MethodChannel>(
      engine->messenger(), kChannelName,
      &flutter::StandardMethodCodec::GetInstance());
  g_channel->SetMethodCallHandler(
      [collector = g_collector](const MethodCall& call,
                                std::unique_ptr<MethodResult> result) {
        const auto* args = std::get_if<EncodableMap>(call.arguments());
        const EncodableMap empty;
        const EncodableMap& a = args ? *args : empty;
        if (call.method_name() == "getSample") {
          result->Success(EncodableValue(collector->Sample(a)));
        } else if (call.method_name() == "getCapabilities") {
          result->Success(EncodableValue(collector->Capabilities()));
        } else {
          result->NotImplemented();
        }
      });
}

}  // namespace power_monitor
