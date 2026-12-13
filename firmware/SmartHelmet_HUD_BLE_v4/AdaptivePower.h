#pragma once

#include <stdint.h>

namespace HelmetPower {
constexpr uint8_t kMirror = 0x80;
constexpr uint8_t kRateMask = 0x07;
constexpr uint8_t kDefaultHz = 8;

inline uint32_t interval(uint8_t mode) {
  switch (mode) {
    case 0: return 2000;
    case 1: return 500;
    case 2: return 200;
    case 3:
    case 4: return 100;
    default: return 0;
  }
}

struct LinkPolicy {
  uint32_t intervalMs = 1000 / kDefaultHz;
  bool mirrorEnabled = true;
  bool adaptive = false;

  bool apply(uint8_t value) {
    const uint32_t period = interval(value & kRateMask);
    if (period == 0 || (value & ~(kRateMask | kMirror)) != 0) return false;
    intervalMs = period;
    mirrorEnabled = (value & kMirror) != 0;
    adaptive = true;
    return true;
  }

  void setLegacyRate(uint8_t hz) {
    intervalMs = 1000 / (hz < 1 ? 1 : (hz > 10 ? 10 : hz));
  }

  bool shouldMirror(bool changed, bool sync, uint32_t elapsed) const {
    return mirrorEnabled && (changed || sync || (!adaptive && elapsed >= 1000));
  }
};
} // namespace HelmetPower
