#pragma once
#include <stdio.h>
#include "FallAlarm.h"
#include "HelmetProtocol.h"

namespace HelmetProto {

struct HudCompanionSample {
  uint32_t secondsOfDay = 0;
  uint32_t syncedAt = 0;
  uint16_t speedTenths = HUD_SPEED_UNAVAILABLE;
  bool hasTime = false;

  void sync(const DecodedCommand &sample, uint32_t now) {
    secondsOfDay = sample.hudTaipeiSeconds;
    syncedAt = now;
    speedTenths = sample.hudSpeedTenths;
    hasTime = true;
  }

  bool timeAt(uint32_t now, uint32_t &seconds) const {
    const uint32_t age = now - syncedAt;
    if (!hasTime || age >= 86400000UL) return false;
    seconds = (secondsOfDay + age / 1000) % 86400;
    return true;
  }

  bool speedAt(uint32_t now) const {
    return speedTenths != HUD_SPEED_UNAVAILABLE && now - syncedAt < 3500;
  }
};

inline bool canCycleOledOnPress(FallAlarm::State before, FallAlarm::State after,
                              bool calibrating, bool navigationVisible) {
  return before == FallAlarm::ARMED && after == FallAlarm::ARMED &&
         !calibrating && !navigationVisible;
}

inline void buildClockFrame(OledFrame &frame, bool timeValid, uint8_t hour, uint8_t minute,
                            bool companion = false) {
  frame.mode = FRAME_CLOCK;
  frame.flags |= (1u << 2);
  const bool valid = timeValid && hour < 24 && minute < 60;
  char time[8];
  if (valid) snprintf(time, sizeof(time), "%02u:%02u", (unsigned)hour, (unsigned)minute);
  frame.setLine(0, "TAIWAN TIME");
  frame.setHero(valid ? time : "--:--", "");
  frame.setLine(1, frame.heroText);
  frame.setLine(4, valid ? (companion ? "APP TIME" : "GPS TIME") : "WAITING FOR TIME");
  frame.setLine(5, "UTC+8");
}

inline void buildCourseFrame(OledFrame &frame, bool courseValid, double course,
                             bool speedValid, double speed) {
  frame.mode = FRAME_COURSE;
  frame.flags |= (1u << 2);
  frame.setLine(0, "GPS COURSE");
  if (!courseValid || !speedValid || !isfinite(speed) || speed < 5 ||
      !isfinite(course) || course < 0 || course > 360) {
    frame.setHero("---", "");
    frame.setLine(4, "NEEDS GPS + MOVEMENT");
    return;
  }
  static const char *directions[] = {"N", "NE", "E", "SE", "S", "SW", "W", "NW"};
  char degrees[8];
  const unsigned heading = (unsigned)lround(course) % 360;
  snprintf(degrees, sizeof(degrees), "%03u", heading);
  const unsigned sector = (unsigned)((course + 22.5) / 45.0) % 8;
  frame.setHero(degrees, directions[sector]);
  char line[16];
  snprintf(line, sizeof(line), "%s DEG %s", degrees, directions[sector]);
  frame.setLine(1, line);
  frame.setLine(4, "DIRECTION OF TRAVEL");
}

inline void buildStatusFrame(OledFrame &frame, const char *gpsStatus, int satsUsed,
                             bool imuValid, bool calibrated, bool detectEnabled,
                             bool buzzerMuted, bool ledOn) {
  frame.mode = FRAME_STATUS;
  char line[32];
  frame.setLine(0, "HELMET STATUS");
  snprintf(line, sizeof(line), "GPS %s  SAT %d", gpsStatus, satsUsed);
  frame.setLine(1, line);
  frame.setLine(2, !imuValid ? "IMU LOST" : (calibrated ? "IMU CALIBRATED" : "IMU RAW"));
  frame.setLine(3, (frame.flags & (1u << 4)) ? "BLE CONNECTED" : "BLE OFFLINE");
  frame.setLine(4, !detectEnabled ? "FALL MONITOR PAUSED" :
                       (imuValid ? "FALL MONITOR ON" : "FALL MONITOR WAIT"));
  snprintf(line, sizeof(line), "LED %s  SOUND %s", ledOn ? "ON" : "OFF",
           buzzerMuted ? "MUTE" : "READY");
  frame.setLine(5, line);
}

}  // namespace HelmetProto
