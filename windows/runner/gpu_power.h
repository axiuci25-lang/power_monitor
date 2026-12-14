#ifndef POWER_MONITOR_GPU_POWER_H_
#define POWER_MONITOR_GPU_POWER_H_

// Vendor-neutral GPU power readers, all loaded dynamically (no static deps).
//   Intel  -> IGCL ControlLib.dll : ctlPowerGetEnergyCounter (uJ / us -> W)
//   AMD    -> ADL   atiadlxx.dll  : ADL2_New_QueryPMLogData_Get (integer W)
//   NVIDIA -> NVML  nvml.dll      : nvmlDeviceGetPowerUsage (mW, in plugin)
// These are the same public APIs used by PresentMon / LibreHardwareMonitor /
// BibaYanji's telemetry stack. Absence of a vendor DLL is a normal condition.

#include <windows.h>

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <vector>

namespace power_monitor {

struct GpuPowerReading {
  bool valid = false;
  double watts = 0;
  // Integrated GPUs sit inside the CPU RAPL package; their watts must be
  // subtracted from the package before reporting to avoid double counting.
  bool inside_cpu_package = false;
  std::string method;
  std::string device;
};

// ---------------- Intel IGCL ----------------
class IgclPower {
 public:
  IgclPower() { Open(); }
  ~IgclPower() {
    if (api_ && close_) close_(api_);
    if (dll_) ::FreeLibrary(dll_);
  }
  IgclPower(const IgclPower&) = delete;
  IgclPower& operator=(const IgclPower&) = delete;

  bool ready() const { return api_ != nullptr && !domains_.empty(); }
  const std::string& note() const { return note_; }

  GpuPowerReading Sample() {
    GpuPowerReading r;
    if (!ready()) return r;
    for (size_t i = 0; i < domains_.size(); ++i) {
      CtlEnergyCounter cur{};
      cur.size = sizeof(CtlEnergyCounter);
      cur.version = 0;
      if (get_energy_(domains_[i], &cur) != 0) continue;
      const bool have = has_previous_[i];
      has_previous_[i] = true;
      if (!have) {
        previous_energy_[i] = cur.energy;
        previous_timestamp_[i] = cur.timestamp;
        continue;  // energy counters need two snapshots
      }
      // Energy in microjoules, timestamp in microseconds: dE/dt == watts.
      if (cur.timestamp <= previous_timestamp_[i] ||
          cur.energy < previous_energy_[i]) {
        previous_timestamp_[i] = cur.timestamp;
        previous_energy_[i] = cur.energy;
        continue;
      }
      const double dt = static_cast<double>(cur.timestamp - previous_timestamp_[i]);
      const double de = static_cast<double>(cur.energy - previous_energy_[i]);
      previous_timestamp_[i] = cur.timestamp;
      previous_energy_[i] = cur.energy;
      const double w = de / dt;
      if (w < 0 || w > 500) continue;  // reject 0->nonzero jumps / D3 wakeups
      r.watts += w;
      r.valid = true;
    }
    r.inside_cpu_package = true;
    r.method = "igcl";
    r.device = "Intel integrated GPU";
    return r;
  }

 private:
  struct CtlApplicationId {
    uint32_t data1;
    uint16_t data2;
    uint16_t data3;
    uint8_t data4[8];
  };
  struct CtlInitArgs {
    uint32_t size;
    uint8_t version;
    uint32_t app_version;
    uint32_t flags;
    uint32_t supported_version;
    CtlApplicationId uid;
  };
  struct CtlEnergyCounter {
    uint32_t size;
    uint8_t version;
    uint64_t energy;
    uint64_t timestamp;
  };
  using FnInit = uint32_t (*)(CtlInitArgs*, void**);
  using FnClose = uint32_t (*)(void*);
  using FnEnumDevices = uint32_t (*)(void*, uint32_t*, void**);
  using FnEnumPowerDomains = uint32_t (*)(void*, uint32_t*, void**);
  using FnGetEnergyCounter = uint32_t (*)(void*, CtlEnergyCounter*);

  void Open() {
    dll_ = ::LoadLibraryW(L"ControlLib.dll");
    if (!dll_) return;
    init_ = reinterpret_cast<FnInit>(::GetProcAddress(dll_, "ctlInit"));
    close_ = reinterpret_cast<FnClose>(::GetProcAddress(dll_, "ctlClose"));
    auto enum_dev = reinterpret_cast<FnEnumDevices>(
        ::GetProcAddress(dll_, "ctlEnumerateDevices"));
    auto enum_pwr = reinterpret_cast<FnEnumPowerDomains>(
        ::GetProcAddress(dll_, "ctlEnumPowerDomains"));
    get_energy_ = reinterpret_cast<FnGetEnergyCounter>(
        ::GetProcAddress(dll_, "ctlPowerGetEnergyCounter"));
    if (!init_ || !enum_dev || !enum_pwr || !get_energy_) return;

    CtlInitArgs args{};
    args.size = sizeof(args);
    args.version = 0;
    args.app_version = (1u << 16) | 1u;  // CTL_MAKE_VERSION(1,1)
    args.flags = 1;                      // CTL_INIT_FLAG_USE_LEVEL_ZERO
    if (init_(&args, &api_) != 0 || api_ == nullptr) {
      api_ = nullptr;
      return;
    }
    uint32_t count = 0;
    if (enum_dev(api_, &count, nullptr) != 0 || count == 0 || count > 64) return;
    std::vector<void*> devices(count, nullptr);
    if (enum_dev(api_, &count, devices.data()) != 0) return;
    for (void* dev : devices) {
      uint32_t n = 0;
      if (enum_pwr(dev, &n, nullptr) != 0 || n == 0 || n > 64) continue;
      std::vector<void*> doms(n, nullptr);
      if (enum_pwr(dev, &n, doms.data()) != 0) continue;
      for (void* d : doms) {
        if (d != nullptr) domains_.push_back(d);
      }
    }
    has_previous_.assign(domains_.size(), false);
    previous_energy_.assign(domains_.size(), 0);
    previous_timestamp_.assign(domains_.size(), 0);
    note_ = "IGCL ControlLib (energy counter uJ/us)";
  }

  HMODULE dll_ = nullptr;
  void* api_ = nullptr;
  FnInit init_ = nullptr;
  FnClose close_ = nullptr;
  FnGetEnergyCounter get_energy_ = nullptr;
  std::vector<void*> domains_;
  std::vector<bool> has_previous_;
  std::vector<uint64_t> previous_energy_;
  std::vector<uint64_t> previous_timestamp_;
  std::string note_;
};

// ---------------- AMD ADL ----------------
class AdlPower {
 public:
  AdlPower() { Open(); }
  ~AdlPower() {
    if (context_ && destroy_) destroy_(context_);
    if (dll_) ::FreeLibrary(dll_);
  }
  AdlPower(const AdlPower&) = delete;
  AdlPower& operator=(const AdlPower&) = delete;

  bool ready() const { return context_ != nullptr && !adapters_.empty(); }
  const std::string& note() const { return note_; }

  GpuPowerReading Sample() {
    GpuPowerReading r;
    if (!ready()) return r;
    for (size_t i = 0; i < adapters_.size(); ++i) {
      AdlPmLogDataOutput out{};
      out.size = sizeof(out);
      if (query_(context_, adapters_[i].index, &out) != 0) continue;
      // Prefer ASIC_POWER (PresentMon's choice); fall back to pure GFX domain
      // on APUs, then board / SoC rails. Values are integer watts.
      const int order[] = {23, 30, 73, 17};
      double watts = -1;
      int used = 0;
      for (int id : order) {
        if (id >= 256 || !out.sensors[id].supported) continue;
        if (out.sensors[id].value > 0 && out.sensors[id].value < 1000) {
          watts = static_cast<double>(out.sensors[id].value);
          used = id;
          break;
        }
      }
      if (watts < 0) continue;
      r.watts += watts;
      r.valid = true;
      // APU integrated: GFX_POWER is a domain inside the CPU package.
      r.inside_cpu_package = adapters_[i].integrated && used == 30;
      r.method = "adl";
      r.device = adapters_[i].name;
      note_ = "ADL PMLog sensor #" + std::to_string(used) + " (W)";
    }
    return r;
  }

 private:
  static constexpr int kMaxPath = 256;
  static constexpr int kMaxSensors = 256;
  struct AdapterInfo {
    int size;
    int adapter_index;
    char udid[kMaxPath];
    int bus_number, device_number, function_number;
    int vendor_id;
    char adapter_name[kMaxPath];
    char display_name[kMaxPath];
    int present;
    int exist;
    char driver_path[kMaxPath];
    char driver_path_ext[kMaxPath];
    char pnp_string[kMaxPath];
    int os_display_index;
  };
  struct AdlSingleSensorData {
    int supported;
    int value;
  };
  struct AdlPmLogDataOutput {
    int size;
    AdlSingleSensorData sensors[kMaxSensors];
  };
  struct Entry {
    int index;
    bool integrated;
    std::string name;
  };
  using FnMalloc = void* (*)(int);
  using FnCreate = int (*)(FnMalloc, int, void**);
  using FnDestroy = int (*)(void*);
  using FnNumAdapters = int (*)(void*, int*);
  using FnAdapterInfo = int (*)(void*, AdapterInfo*, int);
  using FnQueryPmLog = int (*)(void*, int, AdlPmLogDataOutput*);

  static void* Alloc(int size) { return std::malloc(size > 0 ? size : 1); }

  void Open() {
    dll_ = ::LoadLibraryW(L"atiadlxx.dll");
    if (!dll_) return;
    auto create = reinterpret_cast<FnCreate>(
        ::GetProcAddress(dll_, "ADL2_Main_Control_Create"));
    destroy_ = reinterpret_cast<FnDestroy>(
        ::GetProcAddress(dll_, "ADL2_Main_Control_Destroy"));
    auto num = reinterpret_cast<FnNumAdapters>(
        ::GetProcAddress(dll_, "ADL2_Adapter_NumberOfAdapters_Get"));
    auto info = reinterpret_cast<FnAdapterInfo>(
        ::GetProcAddress(dll_, "ADL2_Adapter_AdapterInfo_Get"));
    query_ = reinterpret_cast<FnQueryPmLog>(
        ::GetProcAddress(dll_, "ADL2_New_QueryPMLogData_Get"));
    if (!create || !num || !info || !query_) return;
    if (create(&Alloc, 1, &context_) != 0 || context_ == nullptr) {
      context_ = nullptr;
      return;
    }
    int count = 0;
    if (num(context_, &count) != 0 || count <= 0 || count > 64) return;
    std::vector<AdapterInfo> infos(static_cast<size_t>(count));
    for (auto& a : infos) a.size = sizeof(AdapterInfo);
    if (info(context_, infos.data(), count * static_cast<int>(sizeof(AdapterInfo))) != 0) return;
    for (const auto& a : infos) {
      // Windows drivers report vendor id as signed -1002 as well.
      if (a.vendor_id != 0x1002 && a.vendor_id != -1002) continue;
      Entry e;
      e.index = a.adapter_index;
      e.integrated = a.bus_number < 0;  // APU / fused graphics
      e.name = std::string(a.adapter_name);
      adapters_.push_back(e);
    }
    note_ = "ADL2 PMLog (integer W)";
  }

  HMODULE dll_ = nullptr;
  void* context_ = nullptr;
  FnDestroy destroy_ = nullptr;
  FnQueryPmLog query_ = nullptr;
  std::vector<Entry> adapters_;
  std::string note_;
};

}  // namespace power_monitor

#endif  // POWER_MONITOR_GPU_POWER_H_
