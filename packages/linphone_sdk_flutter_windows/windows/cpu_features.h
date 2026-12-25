#ifndef LINPHONE_SDK_FLUTTER_CPU_FEATURES_H_
#define LINPHONE_SDK_FLUTTER_CPU_FEATURES_H_

#include <cstdint>
#ifdef _WIN32
#include <immintrin.h>
#include <intrin.h>
#endif

namespace linphone_sdk_flutter {

constexpr uint32_t kOsXsaveBit = 1u << 27;  // Leaf 1, ECX.

// The SDK's WebRTC plugin is compiled for AVX2, which includes FMA. The
// processor must have both, and Windows must save the YMM registers.
constexpr bool SupportsAvx2(uint32_t leaf1_ecx, uint32_t leaf7_ebx, uint64_t xcr0) {
  constexpr uint32_t kLeaf1 = (1u << 12) | kOsXsaveBit | (1u << 28);  // FMA, OSXSAVE, AVX.
  constexpr uint64_t kXmmYmm = 0x6;
  return (leaf1_ecx & kLeaf1) == kLeaf1 && (leaf7_ebx & (1u << 5)) != 0 &&
         (xcr0 & kXmmYmm) == kXmmYmm;
}

#ifdef _WIN32
inline bool CpuRunsAvx2() {
  int leaf[4] = {};
  __cpuid(leaf, 0);
  if (leaf[0] < 7) return false;
  __cpuid(leaf, 1);
  const auto leaf1_ecx = static_cast<uint32_t>(leaf[2]);
  // XGETBV is an illegal instruction without OSXSAVE.
  if (!(leaf1_ecx & kOsXsaveBit)) return false;
  __cpuidex(leaf, 7, 0);
  return SupportsAvx2(leaf1_ecx, static_cast<uint32_t>(leaf[1]), _xgetbv(0));
}
#endif

}  // namespace linphone_sdk_flutter

#endif  // LINPHONE_SDK_FLUTTER_CPU_FEATURES_H_
