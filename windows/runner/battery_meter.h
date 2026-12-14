#ifndef POWER_MONITOR_BATTERY_METER_H_
#define POWER_MONITOR_BATTERY_METER_H_

// Battery-side whole-system power via the documented Win32 battery IOCTLs.
// Only meaningful while discharging (BATTERY_DISCHARGING, Rate < 0 in mW).
// On AC, Rate describes charging/float current and is NOT system power.
// Used as an independent public-API cross-check for the EMI-based total.

#include <initguid.h>
#include <windows.h>
#include <devguid.h>
#include <devioctl.h>
#include <poclass.h>
#include <setupapi.h>

#include <cstdint>
#include <vector>

namespace power_monitor {

class BatteryMeter {
 public:
  // Returns watts, or -1 when AC-powered / not discharging / unavailable.
  double DischargeWatts() const {
    HDEVINFO set = ::SetupDiGetClassDevsW(
        &GUID_DEVCLASS_BATTERY, nullptr, nullptr,
        DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
    if (set == INVALID_HANDLE_VALUE) return -1;

    double total = -1;
    for (DWORD i = 0;; ++i) {
      SP_DEVICE_INTERFACE_DATA iface{};
      iface.cbSize = sizeof(iface);
      if (!::SetupDiEnumDeviceInterfaces(
              set, nullptr, &GUID_DEVCLASS_BATTERY, i, &iface)) {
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
      HANDLE h = ::CreateFileW(detail->DevicePath, GENERIC_READ | GENERIC_WRITE,
                               FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                               OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
      if (h == INVALID_HANDLE_VALUE) continue;

      DWORD got = 0;
      ULONG wait = 0;
      ULONG tag = 0;
      if (!::DeviceIoControl(h, IOCTL_BATTERY_QUERY_TAG, &wait, sizeof(wait),
                             &tag, sizeof(tag), &got, nullptr) ||
          tag == BATTERY_TAG_INVALID) {
        ::CloseHandle(h);
        continue;
      }
      // Relative-capacity batteries report Rate in arbitrary units/hour.
      BATTERY_QUERY_INFORMATION query{};
      query.BatteryTag = tag;
      query.InformationLevel = BatteryInformation;
      BATTERY_INFORMATION info{};
      const bool known_units =
          ::DeviceIoControl(h, IOCTL_BATTERY_QUERY_INFORMATION, &query,
                            sizeof(query), &info, sizeof(info), &got,
                            nullptr) != 0 &&
          (info.Capabilities & BATTERY_CAPACITY_RELATIVE) == 0;

      BATTERY_WAIT_STATUS wait_status{};
      wait_status.BatteryTag = tag;
      BATTERY_STATUS status{};
      if (known_units &&
          ::DeviceIoControl(h, IOCTL_BATTERY_QUERY_STATUS, &wait_status,
                            sizeof(wait_status), &status, sizeof(status), &got,
                            nullptr) &&
          (status.PowerState & BATTERY_DISCHARGING) != 0 &&
          status.Rate < 0 &&
          status.Rate != static_cast<LONG>(BATTERY_UNKNOWN_RATE)) {
        const double w = -static_cast<double>(status.Rate) / 1000.0;
        total = total < 0 ? w : total + w;
      }
      ::CloseHandle(h);
    }
    ::SetupDiDestroyDeviceInfoList(set);
    return total;
  }
};

}  // namespace power_monitor

#endif  // POWER_MONITOR_BATTERY_METER_H_
