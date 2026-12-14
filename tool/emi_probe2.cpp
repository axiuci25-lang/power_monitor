// Determine whether EMI AbsoluteEnergy is global or per-handle/per-client.
#define _WIN32_WINNT 0x0A00
#include <initguid.h>
#include <windows.h>
#include <setupapi.h>
#include <devioctl.h>
#include <emi.h>
#include <cstdio>
#include <vector>

#pragma comment(lib, "setupapi.lib")

struct Dev { HANDLE h = INVALID_HANDLE_VALUE; };

static bool Ioctl(HANDLE h, DWORD code, void* out, DWORD size) {
  DWORD got = 0;
  return DeviceIoControl(h, code, nullptr, 0, out, size, &got, nullptr) != 0;
}

static HANDLE OpenFirst() {
  HDEVINFO set = SetupDiGetClassDevsW(&GUID_DEVICE_ENERGY_METER, nullptr, nullptr,
                                      DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
  if (set == INVALID_HANDLE_VALUE) return INVALID_HANDLE_VALUE;
  SP_DEVICE_INTERFACE_DATA iface{};
  iface.cbSize = sizeof(iface);
  DWORD need = 0;
  if (!SetupDiEnumDeviceInterfaces(set, nullptr, &GUID_DEVICE_ENERGY_METER, 0, &iface)) return INVALID_HANDLE_VALUE;
  SetupDiGetDeviceInterfaceDetailW(set, &iface, nullptr, 0, &need, nullptr);
  std::vector<BYTE> buf(need);
  auto* d = reinterpret_cast<SP_DEVICE_INTERFACE_DETAIL_DATA_W*>(buf.data());
  d->cbSize = sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W);
  if (!SetupDiGetDeviceInterfaceDetailW(set, &iface, d, need, nullptr, nullptr)) return INVALID_HANDLE_VALUE;
  HANDLE h = CreateFileW(d->DevicePath, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                         nullptr, OPEN_EXISTING, 0, nullptr);
  SetupDiDestroyDeviceInfoList(set);
  if (h == INVALID_HANDLE_VALUE) return h;
  EMI_VERSION ver{};
  EMI_METADATA_SIZE ms{};
  if (!Ioctl(h, IOCTL_EMI_GET_VERSION, &ver, sizeof(ver)) ||
      !Ioctl(h, IOCTL_EMI_GET_METADATA_SIZE, &ms, sizeof(ms))) { CloseHandle(h); return INVALID_HANDLE_VALUE; }
  std::vector<BYTE> meta(ms.MetadataSize);
  if (!Ioctl(h, IOCTL_EMI_GET_METADATA, meta.data(), (DWORD)meta.size())) { CloseHandle(h); return INVALID_HANDLE_VALUE; }
  return h;
}

static void Read(const char* tag, HANDLE a, HANDLE b) {
  EMI_CHANNEL_MEASUREMENT_DATA x[4] = {}, y[4] = {};
  const bool oka = Ioctl(a, IOCTL_EMI_GET_MEASUREMENT, x, sizeof(x));
  const bool okb = Ioctl(b, IOCTL_EMI_GET_MEASUREMENT, y, sizeof(y));
  printf("%s  ok=%d/%d  A(E=%llu T=%llu)  B(E=%llu T=%llu)  dE=%lld\n", tag, oka, okb,
         (unsigned long long)x[0].AbsoluteEnergy, (unsigned long long)x[0].AbsoluteTime,
         (unsigned long long)y[0].AbsoluteEnergy, (unsigned long long)y[0].AbsoluteTime,
         (long long)(x[0].AbsoluteEnergy - y[0].AbsoluteEnergy));
}

int main() {
  HANDLE a = OpenFirst(), b = OpenFirst();
  if (a == INVALID_HANDLE_VALUE || b == INVALID_HANDLE_VALUE) { printf("open failed\n"); return 1; }
  printf("handles: %p %p\n", a, b);
  Read("t0", a, b);
  Sleep(1000);
  Read("t1", a, b);
  Sleep(1000);
  Read("t2 (A only between)", b, a);
  CloseHandle(a); CloseHandle(b);
  return 0;
}
