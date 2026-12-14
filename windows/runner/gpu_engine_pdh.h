#ifndef POWER_MONITOR_GPU_ENGINE_PDH_H_
#define POWER_MONITOR_GPU_ENGINE_PDH_H_

// Vendor-neutral, per-process GPU utilization via the Windows PDH counter
// "\GPU Engine(*)\Utilization Percentage". Works for NVIDIA, AMD and Intel,
// because the counter is produced by the OS graphics kernel, not the vendor.
// Instance format (Win10 1709+):
//   pid_<PID>_luid_0x<HI>_0x<LO>_phys_<N>_eng_<M>_engtype_<TYPE>
// Like Task Manager we take the busiest engine per process (max, never sum).

#include <windows.h>
#include <pdh.h>
#include <pdhmsg.h>

#include <algorithm>
#include <cstdint>
#include <cwctype>
#include <string>
#include <unordered_map>
#include <vector>

namespace power_monitor {

class GpuEnginePdh {
 public:
  GpuEnginePdh() { Open(); }
  ~GpuEnginePdh() {
    if (query_) ::PdhCloseQuery(query_);
  }
  GpuEnginePdh(const GpuEnginePdh&) = delete;
  GpuEnginePdh& operator=(const GpuEnginePdh&) = delete;

  bool ready() const { return query_ != nullptr && counter_ != nullptr; }
  double total_utilization() const { return total_utilization_; }

  // Returns pid -> utilization percentage (0..100).
  std::unordered_map<DWORD, double> Sample() {
    std::unordered_map<DWORD, double> out;
    if (!ready()) return out;
    if (::PdhCollectQueryData(query_) != ERROR_SUCCESS) return out;
    // Rate counters need at least two collections to produce a value.
    if (++collects_ < 2) return out;

    DWORD bytes = 0;
    DWORD items = 0;
    PDH_STATUS st = ::PdhGetFormattedCounterArrayW(
        counter_, PDH_FMT_DOUBLE, &bytes, &items, nullptr);
    if (st != PDH_MORE_DATA && st != ERROR_SUCCESS) return out;
    if (bytes == 0) return out;
    std::vector<uint8_t> buf(bytes, 0);
    st = ::PdhGetFormattedCounterArrayW(
        counter_, PDH_FMT_DOUBLE, &bytes, &items,
        reinterpret_cast<PDH_FMT_COUNTERVALUE_ITEM_W*>(buf.data()));
    if (st != ERROR_SUCCESS) return out;
    const auto* arr =
        reinterpret_cast<const PDH_FMT_COUNTERVALUE_ITEM_W*>(buf.data());
    items = std::min<DWORD>(items,
        static_cast<DWORD>(bytes / sizeof(PDH_FMT_COUNTERVALUE_ITEM_W)));

    double peak = 0;
    for (DWORD i = 0; i < items; ++i) {
      const auto& item = arr[i];
      if (item.szName == nullptr || item.FmtValue.CStatus != ERROR_SUCCESS) continue;
      const DWORD pid = ParsePid(item.szName);
      if (pid == 0) continue;
      const double v = std::clamp(item.FmtValue.doubleValue, 0.0, 100.0);
      auto& slot = out[pid];
      if (v > slot) slot = v;  // busiest engine per process
      if (v > peak) peak = v;
    }
    total_utilization_ = peak;
    return out;
  }

 private:
  static DWORD ParsePid(const wchar_t* name) {
    const wchar_t* p = name;
    // Instance names start with "pid_".
    if (!(p[0] == L'p' && p[1] == L'i' && p[2] == L'd' && p[3] == L'_')) return 0;
    p += 4;
    uint64_t pid = 0;
    int digits = 0;
    while (*p >= L'0' && *p <= L'9' && digits < 10) {
      pid = pid * 10 + static_cast<uint64_t>(*p - L'0');
      ++p;
      ++digits;
    }
    if (digits == 0 || pid == 0 || pid > 0xffffffffULL) return 0;
    return static_cast<DWORD>(pid);
  }

  void Open() {
    if (::PdhOpenQueryW(nullptr, 0, &query_) != ERROR_SUCCESS) {
      query_ = nullptr;
      return;
    }
    if (::PdhAddEnglishCounterW(query_,
                                L"\\GPU Engine(*)\\Utilization Percentage", 0,
                                &counter_) != ERROR_SUCCESS) {
      counter_ = nullptr;
    }
  }

  PDH_HQUERY query_ = nullptr;
  PDH_HCOUNTER counter_ = nullptr;
  unsigned collects_ = 0;
  double total_utilization_ = 0;
};

}  // namespace power_monitor

#endif  // POWER_MONITOR_GPU_ENGINE_PDH_H_
