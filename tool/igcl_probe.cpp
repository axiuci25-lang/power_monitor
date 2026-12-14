// Minimal-ABI probe for Intel Graphics Control Library (IGCL) energy counters.
// Uses only ctlInit / ctlEnumerateDevices / ctlEnumPowerDomains /
// ctlPowerGetEnergyCounter, whose layouts are simple and version-stable.
#include <windows.h>
#include <cstdint>
#include <cstdio>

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
  uint64_t energy;     // microjoules
  uint64_t timestamp;  // microseconds
};

using FnInit = uint32_t (*)(CtlInitArgs*, void**);
using FnClose = uint32_t (*)(void*);
using FnEnumDevices = uint32_t (*)(void*, uint32_t*, void**);
using FnEnumPowerDomains = uint32_t (*)(void*, uint32_t*, void**);
using FnGetEnergyCounter = uint32_t (*)(void*, CtlEnergyCounter*);

int main() {
  HMODULE dll = LoadLibraryW(L"ControlLib.dll");
  if (!dll) { printf("LoadLibrary failed %lu\n", GetLastError()); return 1; }
  auto init = reinterpret_cast<FnInit>(GetProcAddress(dll, "ctlInit"));
  auto close = reinterpret_cast<FnClose>(GetProcAddress(dll, "ctlClose"));
  auto enum_dev = reinterpret_cast<FnEnumDevices>(GetProcAddress(dll, "ctlEnumerateDevices"));
  auto enum_pwr = reinterpret_cast<FnEnumPowerDomains>(GetProcAddress(dll, "ctlEnumPowerDomains"));
  auto get_energy = reinterpret_cast<FnGetEnergyCounter>(GetProcAddress(dll, "ctlPowerGetEnergyCounter"));
  printf("exports: init=%p close=%p enumDev=%p enumPwr=%p energy=%p\n",
         (void*)init, (void*)close, (void*)enum_dev, (void*)enum_pwr, (void*)get_energy);
  if (!init || !enum_dev) return 1;

  CtlInitArgs args{};
  args.size = sizeof(args);
  args.version = 0;
  args.app_version = (1u << 16) | 1u;
  args.flags = 1;  // CTL_INIT_FLAG_USE_LEVEL_ZERO
  void* api = nullptr;
  const uint32_t r = init(&args, &api);
  printf("ctlInit=0x%08x supported=0x%08x api=%p sizeof(args)=%zu\n",
         r, args.supported_version, api, sizeof(args));
  if (r != 0) return 1;

  uint32_t n = 0;
  uint32_t r1 = enum_dev(api, &n, nullptr);
  printf("enumDev(count)=0x%08x count=%u\n", r1, n);
  if (r1 != 0 || n == 0) return 1;
  void** devs = new void*[n]();
  uint32_t r2 = enum_dev(api, &n, devs);
  printf("enumDev(list)=0x%08x count=%u\n", r2, n);

  for (uint32_t i = 0; i < n; ++i) {
    uint32_t pc = 0;
    uint32_t rp = enum_pwr ? enum_pwr(devs[i], &pc, nullptr) : 0xffffffff;
    printf("device[%u]=%p enumPwr=0x%08x domains=%u\n", i, devs[i], rp, pc);
    if (rp != 0 || pc == 0 || !enum_pwr || !get_energy) continue;
    void** doms = new void*[pc]();
    uint32_t rp2 = enum_pwr(devs[i], &pc, doms);
    printf("  enumPwr(list)=0x%08x domains=%u\n", rp2, pc);
    for (uint32_t d = 0; d < pc; ++d) {
      CtlEnergyCounter a{}, b{};
      a.size = b.size = sizeof(CtlEnergyCounter);
      a.version = b.version = 0;
      const uint32_t e1 = get_energy(doms[d], &a);
      Sleep(1000);
      const uint32_t e2 = get_energy(doms[d], &b);
      double watts = -1;
      if (e1 == 0 && e2 == 0 && b.timestamp > a.timestamp && b.energy >= a.energy) {
        watts = static_cast<double>(b.energy - a.energy) /
                static_cast<double>(b.timestamp - a.timestamp);
      }
      printf("  domain[%u]=%p e1=0x%08x e2=0x%08x E=%llu->%llu dt=%llu us W=%.4f\n",
             d, doms[d], e1, e2,
             (unsigned long long)a.energy, (unsigned long long)b.energy,
             (unsigned long long)(b.timestamp - a.timestamp), watts);
    }
    delete[] doms;
  }
  delete[] devs;
  if (close) close(api);
  FreeLibrary(dll);
  return 0;
}
