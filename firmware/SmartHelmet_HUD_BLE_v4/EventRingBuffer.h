#pragma once
#include <stdint.h>
#include <stddef.h>
#include <string.h>

// ==================== 事件前後感測環形緩衝區 (V4) ====================
// 固定靜態記憶體（零 heap 配置），於 10Hz 下保留 15 秒（150 筆）感測快照：
// - 平常持續循環寫入（保留異常發生前 10 秒歷史）
// - 當異常事件進入 COUNTDOWN/ALARM 時啟動「事件後錄製 50 筆（5 秒）」並自動凍結快照，
//   供事後診斷與 App 本機留存查閱（解除恢復後再重新解凍持續錄製）。

struct EventBufferSample {
  uint32_t uptimeMs = 0;
  int16_t axMilliG = 0;
  int16_t ayMilliG = 0;
  int16_t azMilliG = 0;
  int16_t rollTenths = 0;
  int16_t pitchTenths = 0;
  uint16_t speedTenths = 0;
  uint8_t alarmState = 0;
  uint8_t flags = 0; // bit0=imuValid, bit1=gpsSpeedValid, bit2=impact, bit3=stationary
};

template <size_t CAPACITY = 150>
class EventRingBuffer {
 public:
  static constexpr size_t POST_EVENT_SAMPLES = 50; // 10Hz × 5 秒

  void reset() {
    head = 0;
    count = 0;
    capturingPost = false;
    frozen = false;
    postRemaining = 0;
    capturedEventId = 0;
  }

  void push(const EventBufferSample &sample) {
    if (frozen) return;

    ring[head] = sample;
    head = (head + 1) % CAPACITY;
    if (count < CAPACITY) ++count;

    if (capturingPost) {
      if (postRemaining > 0) --postRemaining;
      if (postRemaining == 0) {
        capturingPost = false;
        frozen = true;
      }
    }
  }

  // 當異常事件觸發時呼叫：保留既有事件前樣本，並再多錄 POST_EVENT_SAMPLES 筆後凍結
  void triggerEventCapture(uint32_t eventId) {
    if (eventId == 0) return;
    if (capturedEventId == eventId && (capturingPost || frozen)) return;
    capturedEventId = eventId;
    frozen = false;
    capturingPost = true;
    postRemaining = POST_EVENT_SAMPLES;
  }

  // 當警報解除並恢復待命時解凍，繼續記錄日常環形資料
  void releaseFreeze() {
    capturingPost = false;
    frozen = false;
    postRemaining = 0;
  }

  bool isFrozen() const { return frozen; }
  bool isCapturingPost() const { return capturingPost; }
  uint32_t getCapturedEventId() const { return capturedEventId; }
  size_t size() const { return count; }

  // 依時間由舊到新讀取第 i 筆（0 <= i < size()）
  bool readChronological(size_t index, EventBufferSample &out) const {
    if (index >= count) return false;
    size_t start = (count < CAPACITY) ? 0 : head;
    size_t pos = (start + index) % CAPACITY;
    out = ring[pos];
    return true;
  }

  // 計算目前緩衝區內最大合加速度 (g) 與最大傾角 (deg) 摘要
  void computeSummary(float &maxImpactG, float &maxAbsTiltDeg) const {
    maxImpactG = 0.0f;
    maxAbsTiltDeg = 0.0f;
    EventBufferSample s;
    for (size_t i = 0; i < count; ++i) {
      if (!readChronological(i, s)) continue;
      float ax = s.axMilliG / 1000.0f;
      float ay = s.ayMilliG / 1000.0f;
      float az = s.azMilliG / 1000.0f;
      float mag = sqrtf(ax * ax + ay * ay + az * az);
      if (mag > maxImpactG) maxImpactG = mag;
      float absR = fabsf(s.rollTenths / 10.0f);
      float absP = fabsf(s.pitchTenths / 10.0f);
      if (absR > maxAbsTiltDeg) maxAbsTiltDeg = absR;
      if (absP > maxAbsTiltDeg) maxAbsTiltDeg = absP;
    }
  }

 private:
  EventBufferSample ring[CAPACITY];
  size_t head = 0;
  size_t count = 0;
  bool capturingPost = false;
  bool frozen = false;
  size_t postRemaining = 0;
  uint32_t capturedEventId = 0;
};
