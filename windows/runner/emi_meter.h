#ifndef POWER_MONITOR_EMI_METER_H_
#define POWER_MONITOR_EMI_METER_H_

// Windows Energy Metering Interface (EMI) reader.
//
// This is the same RAPL counter source that LibreHardwareMonitor + PawnIO uses
// (BibaYanji style), exposed by Windows' own signed PPM driver through the
// documented GUID_DEVICE_ENERGY_METER device interface. No third-party kernel
// driver, no elevation, no .NET runtime required.
//
// EMI reports accumulated energy in picowatt-hours plus AbsoluteTime in 100ns
// ticks. Average power over an interval is dE / dT; clients must subtract two
// measurements (Windows docs: "Energy Metering Interface").

#include <initguid.h>
#include <windows.h>
#include <devioctl.h>
#include <emi.h>
#include <setupapi.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <string>
#include <vector>

namespace power_monitor {

class EmiMeter {
 public:
  struct Reading {
    bool valid = false;
    bool suspect = false;  // S0ix / counter discontinuity, do not trust.
    double package_watts = 0;
    double dram_watts = 0;
    double cores_watts = 0;
    double graphics_watts = 0;
    double time_delta_s = 0;
  };

  EmiMeter() { Open(); }

  ~EmiMeter() {
    if (device_ != INVALID_HANDLE_VALUE) ::CloseHandle(device_);
  }

  EmiMeter(const EmiMeter&) = delete;
  EmiMeter& operator=(const EmiMeter&) = delete;

  bool ready() const { return device_ != INVALID_HANDLE_VALUE; }
  const std::string& hardware_model() const { return model_; }
  const std::string& channels() const { return channels_; }

  // Returns hardware-measured average power since the previous call.
  // The first call only establishes a baseline and returns invalid.
  Reading Sample(double wall_dt_s) {
    Reading r;
    if (!ready() || channel_count_ == 0) return r;

    const size_t bytes = measurement_bytes_;
    std::vector<uint8_t> buf(bytes, 0);
    DWORD got = 0;
    if (!::DeviceIoControl(device_, IOCTL_EMI_GET_MEASUREMENT, nullptr, 0,
                           buf.data(), static_cast<DWORD>(bytes), &got,
                           nullptr)) {
      return r;
    }
    const auto* d =
        reinterpret_cast<const EMI_CHANNEL_MEASUREMENT_DATA*>(buf.data());
    if (!have_previous_) {
      previous_.assign(d, d + channel_count_);
      have_previous_ = true;
      return r;  // Need two samples for a differential measurement.
    }

    // Use AbsoluteTime from the device (same clock as the energy counter),
    // never QueryPerformanceCounter, per Microsoft's EMI guidance.
    const uint64_t dt100 = d[pkg_index_].AbsoluteTime >=
                                   previous_[pkg_index_].AbsoluteTime
                               ? d[pkg_index_].AbsoluteTime -
                                     previous_[pkg_index_].AbsoluteTime
                               : 0;
    r.time_delta_s = static_cast<double>(dt100) * 1e-7;
    if (dt100 == 0 || !std::isfinite(r.time_delta_s) ||
        r.time_delta_s <= 0.0) {
      previous_.assign(d, d + channel_count_);
      return r;
    }

    auto watts = [&](size_t i) {
      if (i >= channel_count_) return 0.0;
      const uint64_t de = d[i].AbsoluteEnergy >= previous_[i].AbsoluteEnergy
                              ? d[i].AbsoluteEnergy - previous_[i].AbsoluteEnergy
                              : 0;
      // 1 pWh = 1e-12 Wh = 3.6e-9 J; divide by seconds to get watts.
      return static_cast<double>(de) * 3.6e-9 / r.time_delta_s;
    };
    r.package_watts = watts(pkg_index_);
    r.dram_watts = watts(dram_index_);
    r.cores_watts = watts(cores_index_);
    r.graphics_watts = watts(graphics_index_);
    previous_.assign(d, d + channel_count_);

    // Lunar Lake特定: PKG_ENERGY_STATUS does not advance during S0ix and
    // dumps the whole sleep energy within ~10ms after resume. Detect such
    // discontinuities (wall clock vs device clock, or implausible power)
    // and reject the sample instead of poisoning the statistics.
    const double ratio = wall_dt_s > 0 ? r.time_delta_s / wall_dt_s : 0.0;
    if (ratio < 0.5 || ratio > 2.0 || r.package_watts < 0.0 ||
        r.package_watts > kMaxPackageWatts) {
      r.suspect = true;
      return r;
    }
    r.valid = true;
    return r;
  }

 private:
  static constexpr size_t kNoChannel = static_cast<size_t>(-1);
  static constexpr double kMaxPackageWatts = 300.0;

  static std::string Narrow(const wchar_t* s, size_t max_chars) {
    if (!s) return {};
    size_t len = 0;
    while (len < max_chars && s[len] != L'\0') ++len;
    const int n = ::WideCharToMultiByte(
        CP_UTF8, 0, s, static_cast<int>(len), nullptr, 0, nullptr, nullptr);
    std::string out(std::max(0, n), '\0');
    if (!out.empty()) {
      ::WideCharToMultiByte(CP_UTF8, 0, s, static_cast<int>(len), &out[0], n,
                            nullptr, nullptr);
    }
    return out;
  }

  template <typename T>
  bool Ioctl(DWORD code, T* out, DWORD size) const {
    DWORD got = 0;
    return ::DeviceIoControl(device_, code, nullptr, 0, out, size, &got,
                             nullptr) != 0;
  }

  void Open() {
    HDEVINFO set = ::SetupDiGetClassDevsW(
        &GUID_DEVICE_ENERGY_METER, nullptr, nullptr,
        DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
    if (set == INVALID_HANDLE_VALUE) return;

    for (DWORD i = 0; device_ == INVALID_HANDLE_VALUE; ++i) {
      SP_DEVICE_INTERFACE_DATA iface{};
      iface.cbSize = sizeof(iface);
      if (!::SetupDiEnumDeviceInterfaces(
              set, nullptr, &GUID_DEVICE_ENERGY_METER, i, &iface)) {
        break;
      }
      DWORD need = 0;
      ::SetupDiGetDeviceInterfaceDetailW(set, &iface, nullptr, 0, &need,
                                         nullptr);
      if (need == 0) continue;
      std::vector<uint8_t> raw(need, 0);
      auto* detail =
          reinterpret_cast<SP_DEVICE_INTERFACE_DETAIL_DATA_W*>(raw.data());
      detail->cbSize = sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W);
      if (!::SetupDiGetDeviceInterfaceDetailW(set, &iface, detail, need,
                                              nullptr, nullptr)) {
        continue;
      }
      HANDLE h = ::CreateFileW(detail->DevicePath, GENERIC_READ,
                               FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                               OPEN_EXISTING, 0, nullptr);
      if (h == INVALID_HANDLE_VALUE) continue;

      EMI_VERSION version{};
      if (!::DeviceIoControl(h, IOCTL_EMI_GET_VERSION, nullptr, 0, &version,
                             sizeof(version), &need, nullptr) ||
          version.EmiVersion != EMI_VERSION_V2) {
        ::CloseHandle(h);
        continue;
      }
      EMI_METADATA_SIZE metadata_size{};
      if (!::DeviceIoControl(h, IOCTL_EMI_GET_METADATA_SIZE, nullptr, 0,
                             &metadata_size, sizeof(metadata_size), &need,
                             nullptr) ||
          metadata_size.MetadataSize == 0 ||
          metadata_size.MetadataSize > 65536) {
        ::CloseHandle(h);
        continue;
      }
      std::vector<uint8_t> meta(metadata_size.MetadataSize, 0);
      if (!::DeviceIoControl(h, IOCTL_EMI_GET_METADATA, nullptr, 0, meta.data(),
                             static_cast<DWORD>(meta.size()), &need,
                             nullptr)) {
        ::CloseHandle(h);
        continue;
      }
      const auto* m =
          reinterpret_cast<const EMI_METADATA_V2*>(meta.data());
      model_ = Narrow(m->HardwareOEM, EMI_NAME_MAX) + " " +
               Narrow(m->HardwareModel, EMI_NAME_MAX);

      std::vector<std::string> names;
      const auto* ch = m->Channels;
      const uint8_t* meta_end = meta.data() + meta.size();
      for (USHORT c = 0; c < m->ChannelCount; ++c) {
        const auto* next = EMI_CHANNEL_V2_NEXT_CHANNEL(ch);
        if (reinterpret_cast<const uint8_t*>(next) > meta_end) break;
        std::string name = Narrow(ch->ChannelName,
                                  ch->ChannelNameSize / sizeof(WCHAR));
        names.push_back(name);
        if (!channels_.empty()) channels_ += ", ";
        channels_ += name;
        if (EndsWith(name, "_PKG") && pkg_index_ == kNoChannel) {
          pkg_index_ = names.size() - 1;
        } else if (EndsWith(name, "_DRAM")) {
          dram_index_ = names.size() - 1;
        } else if (EndsWith(name, "_PP0")) {
          cores_index_ = names.size() - 1;
        } else if (EndsWith(name, "_PP1")) {
          graphics_index_ = names.size() - 1;
        }
        ch = next;
      }
      if (pkg_index_ == kNoChannel) {
        ::CloseHandle(h);
        model_.clear();
        channels_.clear();
        continue;
      }
      channel_count_ = names.size();
      measurement_bytes_ = channel_count_ * sizeof(EMI_CHANNEL_MEASUREMENT_DATA);
      device_ = h;
    }
    ::SetupDiDestroyDeviceInfoList(set);
  }

  static bool EndsWith(const std::string& s, const char* suffix) {
    const size_t n = std::char_traits<char>::length(suffix);
    return s.size() >= n && s.compare(s.size() - n, n, suffix) == 0;
  }

  HANDLE device_ = INVALID_HANDLE_VALUE;
  size_t channel_count_ = 0;
  size_t measurement_bytes_ = 0;
  size_t pkg_index_ = kNoChannel;
  size_t dram_index_ = kNoChannel;
  size_t cores_index_ = kNoChannel;
  size_t graphics_index_ = kNoChannel;
  std::vector<EMI_CHANNEL_MEASUREMENT_DATA> previous_;
  bool have_previous_ = false;
  std::string model_;
  std::string channels_;
};

}  // namespace power_monitor

#endif  // POWER_MONITOR_EMI_METER_H_
