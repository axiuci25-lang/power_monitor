// Temporary capability probe for Windows Energy Metering Interface (EMI).
#define _WIN32_WINNT 0x0A00
#include <initguid.h>
#include <windows.h>
#include <setupapi.h>
#include <devioctl.h>
#include <emi.h>
#include <cstdio>
#include <vector>
#include <string>

#pragma comment(lib, "setupapi.lib")

static std::string Narrow(const wchar_t* s) {
  if (!s) return {};
  int n = WideCharToMultiByte(CP_UTF8, 0, s, -1, nullptr, 0, nullptr, nullptr);
  std::string out(n > 0 ? n - 1 : 0, '\0');
  if (n > 0 && !out.empty()) WideCharToMultiByte(CP_UTF8, 0, s, -1, &out[0], n, nullptr, nullptr);
  return out;
}

static bool Ioctl(HANDLE h, DWORD code, void* out, DWORD size) {
  DWORD got = 0;
  return DeviceIoControl(h, code, nullptr, 0, out, size, &got, nullptr) != 0;
}

int main() {
  HDEVINFO set = SetupDiGetClassDevsW(&GUID_DEVICE_ENERGY_METER, nullptr, nullptr,
                                      DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
  if (set == INVALID_HANDLE_VALUE) {
    printf("SetupDiGetClassDevs failed: %lu\n", GetLastError());
    return 1;
  }
  int found = 0;
  for (DWORD i = 0;; ++i) {
    SP_DEVICE_INTERFACE_DATA iface{};
    iface.cbSize = sizeof(iface);
    if (!SetupDiEnumDeviceInterfaces(set, nullptr, &GUID_DEVICE_ENERGY_METER, i, &iface)) break;
    DWORD need = 0;
    SetupDiGetDeviceInterfaceDetailW(set, &iface, nullptr, 0, &need, nullptr);
    std::vector<BYTE> buf(need);
    auto* detail = reinterpret_cast<SP_DEVICE_INTERFACE_DETAIL_DATA_W*>(buf.data());
    detail->cbSize = sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W);
    if (!SetupDiGetDeviceInterfaceDetailW(set, &iface, detail, need, nullptr, nullptr)) continue;
    ++found;
    printf("\n=== device %d ===\n%s\n", found, Narrow(detail->DevicePath).c_str());

    HANDLE h = CreateFileW(detail->DevicePath, GENERIC_READ,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_EXISTING, 0, nullptr);
    if (h == INVALID_HANDLE_VALUE) {
      printf("CreateFile failed: %lu\n", GetLastError());
      continue;
    }
    EMI_VERSION ver{};
    if (!Ioctl(h, IOCTL_EMI_GET_VERSION, &ver, sizeof(ver))) {
      printf("GET_VERSION failed: %lu\n", GetLastError());
      CloseHandle(h);
      continue;
    }
    printf("EMI version: %u\n", ver.EmiVersion);
    EMI_METADATA_SIZE ms{};
    if (!Ioctl(h, IOCTL_EMI_GET_METADATA_SIZE, &ms, sizeof(ms)) || ms.MetadataSize == 0 ||
        ms.MetadataSize > 65536) {
      printf("GET_METADATA_SIZE failed/invalid: %lu size=%lu\n", GetLastError(), ms.MetadataSize);
      CloseHandle(h);
      continue;
    }
    std::vector<BYTE> meta(ms.MetadataSize);
    if (!Ioctl(h, IOCTL_EMI_GET_METADATA, meta.data(), ms.MetadataSize)) {
      printf("GET_METADATA failed: %lu\n", GetLastError());
      CloseHandle(h);
      continue;
    }
    std::vector<std::string> names;
    if (ver.EmiVersion == EMI_VERSION_V2) {
      auto* m = reinterpret_cast<EMI_METADATA_V2*>(meta.data());
      printf("OEM=%s Model=%s rev=%u channels=%u\n", Narrow(m->HardwareOEM).c_str(),
             Narrow(m->HardwareModel).c_str(), m->HardwareRevision, m->ChannelCount);
      auto* ch = m->Channels;
      for (USHORT c = 0; c < m->ChannelCount; ++c) {
        printf("  ch%u: unit=%u name=%s\n", c, ch->MeasurementUnit,
               Narrow(ch->ChannelName).c_str());
        names.push_back(Narrow(ch->ChannelName));
        ch = EMI_CHANNEL_V2_NEXT_CHANNEL(ch);
      }
    } else {
      auto* m = reinterpret_cast<EMI_METADATA_V1*>(meta.data());
      printf("V1 OEM=%s Model=%s metered=%s\n", Narrow(m->HardwareOEM).c_str(),
             Narrow(m->HardwareModel).c_str(), Narrow(m->MeteredHardwareName).c_str());
      names.push_back("V1_SINGLE");
    }
    const DWORD msz = (DWORD)(names.size() * sizeof(EMI_CHANNEL_MEASUREMENT_DATA));
    std::vector<BYTE> a(msz), b(msz);
    if (!Ioctl(h, IOCTL_EMI_GET_MEASUREMENT, a.data(), msz)) {
      printf("GET_MEASUREMENT#1 failed: %lu\n", GetLastError());
      CloseHandle(h);
      continue;
    }
    Sleep(2000);
    if (!Ioctl(h, IOCTL_EMI_GET_MEASUREMENT, b.data(), msz)) {
      printf("GET_MEASUREMENT#2 failed: %lu\n", GetLastError());
      CloseHandle(h);
      continue;
    }
    auto* pa = reinterpret_cast<EMI_CHANNEL_MEASUREMENT_DATA*>(a.data());
    auto* pb = reinterpret_cast<EMI_CHANNEL_MEASUREMENT_DATA*>(b.data());
    for (size_t c = 0; c < names.size(); ++c) {
      const double dE = pb[c].AbsoluteEnergy >= pa[c].AbsoluteEnergy
          ? (double)(pb[c].AbsoluteEnergy - pa[c].AbsoluteEnergy) : 0.0;
      const double dt100 = pb[c].AbsoluteTime >= pa[c].AbsoluteTime
          ? (double)(pb[c].AbsoluteTime - pa[c].AbsoluteTime) : 0.0;
      const double dt = dt100 * 1e-7;
      const double watts = dt > 0 ? dE * 3.6e-9 / dt : 0.0;
      printf("  %-32s E=%llu->%llu  dt100=%llu  W=%.3f\n", names[c].c_str(),
             (unsigned long long)pa[c].AbsoluteEnergy,
             (unsigned long long)pb[c].AbsoluteEnergy,
             (unsigned long long)(pb[c].AbsoluteTime - pa[c].AbsoluteTime), watts);
    }
    CloseHandle(h);
  }
  SetupDiDestroyDeviceInfoList(set);
  printf("\nTOTAL EMI DEVICES = %d\n", found);
  return 0;
}
