#pragma once
#include <stdint.h>

// ==================== 多條件異常事件安全狀態機 (V4) ====================
// 合規聲明：
// 1. 本狀態機整合「零點校正後持續異常傾角」、「顯著衝擊／失重事件記錄」、
//    「異常傾角後低動態靜止確認」與「GPS 速度驟降輔助訊號」提供輔助安全提醒；
//    未經正式道路與碰撞標準驗證前，絕不宣稱可可靠辨識交通事故。
// 2. 實體取消按鈕（GPIO41）於任何倒數或鳴響狀態永遠擁有最高優先權，
//    即使手機未連線，安全帽仍 100% 獨立完成偵測、倒數、警報與手動解除。

struct FallAlarm {
  enum State : uint8_t {
    ARMED = 0,
    COUNTDOWN = 1,
    ALARM = 2,
    WAIT_RECOVERY = 3,
    PRE_TRIGGER = 4 // V4 新增：多條件異常預觀察期（防止短暫顛簸或彎道壓車誤觸）
  };

  // 多條件觸發因子位元遮罩（用於事件記錄、ACK 與 App 安全審查）
  enum TriggerReasonBit : uint8_t {
    REASON_NONE           = 0,
    REASON_SUSTAINED_TILT = 1 << 0, // 持續異常大傾角
    REASON_IMPACT_PEAK    = 1 << 1, // 偵測到顯著衝擊峰值 (>=2.6g)
    REASON_FREEFALL       = 1 << 2, // 偵測到短暫失重 (<=0.45g)
    REASON_STATIONARY     = 1 << 3, // 異常傾倒後呈低動態靜止
    REASON_SPEED_DROP     = 1 << 4, // 有效 GPS 速度驟降或歸零
    REASON_MANUAL_TEST    = 1 << 5  // 手動測試倒數
  };

  struct MultiConditionInput {
    bool imuValid = false;
    bool tilted = false;
    bool upright = false;
    bool impactDetected = false;
    bool freefallDetected = false;
    bool stationary = true;
    bool speedValid = false;
    float speedKmh = 0.0f;
    bool pressEdge = false;
    bool released = true;
    bool detectEnabled = true;
  };

  State state = ARMED;
  uint32_t stateAt = 0;
  uint32_t tiltAt = 0;
  uint32_t recoveryAt = 0;
  uint32_t lastImpactAt = 0;
  uint32_t lastFreefallAt = 0;
  uint32_t lastMovingSpeedAt = 0;
  float recentMaxSpeedKmh = 0.0f;

  bool tiltTiming = false;
  bool recoveryTiming = false;
  uint32_t eventCounter = 0;
  uint32_t activeEventId = 0;
  uint8_t activeReasonMask = REASON_NONE;

  // 時間門檻設定
  static constexpr uint32_t PRE_TRIGGER_MS = 600;       // 連續傾角 0.6s 進入預觀察
  static constexpr uint32_t HOLD_FAST_MS = 1400;        // 若合併衝擊＋靜止／驟降，1.4s 進入倒數
  static constexpr uint32_t HOLD_STANDARD_MS = 2200;    // 純持續靜止傾角，維持 2.2s（抗壓車誤觸）
  static constexpr uint32_t IMPACT_WINDOW_MS = 4000;    // 衝擊記憶視窗 4 秒
  static constexpr uint32_t SPEED_DROP_WINDOW_MS = 6000;// 6 秒內由 >=15km/h 驟降至 <=3km/h
  static constexpr uint32_t CANCEL_MS = 15000;          // 15 秒靜音倒數取消期
  static constexpr uint32_t RECOVER_MS = 3000;          // 扶正直立 3 秒復歸

  // V4 多條件更新函式
  void updateMulti(uint32_t now, const MultiConditionInput &in) {
    // 1. 記錄近期衝擊／失重／行駛速度脈絡（即使在 ARMED 也持續觀測）
    if (in.imuValid) {
      if (in.impactDetected) lastImpactAt = now;
      if (in.freefallDetected) lastFreefallAt = now;
    }
    if (in.speedValid) {
      if (in.speedKmh >= 15.0f) {
        if (in.speedKmh > recentMaxSpeedKmh) recentMaxSpeedKmh = in.speedKmh;
        lastMovingSpeedAt = now;
      } else if ((uint32_t)(now - lastMovingSpeedAt) > SPEED_DROP_WINDOW_MS) {
        recentMaxSpeedKmh = in.speedKmh;
      }
    }

    bool recentImpact = (lastImpactAt != 0) && ((uint32_t)(now - lastImpactAt) <= IMPACT_WINDOW_MS);
    bool recentFreefall = (lastFreefallAt != 0) && ((uint32_t)(now - lastFreefallAt) <= IMPACT_WINDOW_MS);
    bool speedDropped = in.speedValid &&
                        (recentMaxSpeedKmh >= 15.0f) &&
                        (in.speedKmh <= 3.0f) &&
                        ((uint32_t)(now - lastMovingSpeedAt) <= SPEED_DROP_WINDOW_MS);

    // 2. 狀態機轉換
    if (state == ARMED || state == PRE_TRIGGER) {
      if (in.detectEnabled && in.imuValid && in.tilted) {
        if (!tiltTiming) {
          tiltTiming = true;
          tiltAt = now;
        }
        uint32_t elapsedTilt = (uint32_t)(now - tiltAt);

        if (state == ARMED && elapsedTilt >= PRE_TRIGGER_MS) {
          state = PRE_TRIGGER;
          stateAt = now;
        }

        // 多條件決策：
        // - 若有衝擊/失重 且 已靜止（或速度驟降），以較短門檻 HOLD_FAST_MS 進入倒數
        // - 若僅為純大傾角，必須處於低動態靜止或速度極低，持續滿 HOLD_STANDARD_MS 才進入倒數
        //   （騎乘中高速過彎時通常有顯著角速度或高車速，可大幅抑制壓車誤報）
        bool highConfidenceMulti = (recentImpact || recentFreefall) && (in.stationary || speedDropped);
        bool sustainedTiltStatic = in.stationary || (!in.speedValid) || (in.speedKmh <= 8.0f);
        uint32_t requiredHold = highConfidenceMulti ? HOLD_FAST_MS : HOLD_STANDARD_MS;

        if ((highConfidenceMulti || sustainedTiltStatic) && elapsedTilt >= requiredHold) {
          uint8_t reasons = REASON_SUSTAINED_TILT;
          if (recentImpact) reasons |= REASON_IMPACT_PEAK;
          if (recentFreefall) reasons |= REASON_FREEFALL;
          if (in.stationary) reasons |= REASON_STATIONARY;
          if (speedDropped) reasons |= REASON_SPEED_DROP;
          enterCountdown(now, reasons);
        }
      } else {
        tiltTiming = false;
        if (state == PRE_TRIGGER) {
          state = ARMED;
          stateAt = now;
        }
      }
    } else if (state == COUNTDOWN || state == ALARM) {
      if (in.pressEdge) {
        state = WAIT_RECOVERY;
        stateAt = now;
        recoveryTiming = false;
      } else if (state == COUNTDOWN && (uint32_t)(now - stateAt) >= CANCEL_MS) {
        state = ALARM;
        stateAt = now;
      }
    } else if (state == WAIT_RECOVERY) {
      if (in.imuValid && in.upright && in.released) {
        if (!recoveryTiming) {
          recoveryTiming = true;
          recoveryAt = now;
        }
        if ((uint32_t)(now - recoveryAt) >= RECOVER_MS) {
          state = ARMED;
          stateAt = now;
          tiltTiming = false;
          activeReasonMask = REASON_NONE;
        }
      } else {
        recoveryTiming = false;
      }
    }
  }

  // 向下相容舊版單條件測試介面（保留既有單元測試與 v3 呼叫相容性）
  void update(uint32_t now, bool valid, bool tilted, bool upright,
              bool pressEdge, bool released, bool detectEnabled = true) {
    MultiConditionInput in;
    in.imuValid = valid;
    in.tilted = tilted;
    in.upright = upright;
    in.stationary = true;
    in.pressEdge = pressEdge;
    in.released = released;
    in.detectEnabled = detectEnabled;
    updateMulti(now, in);
  }

  bool triggerCountdown(uint32_t now) {
    if (state == COUNTDOWN || state == ALARM) return false;
    enterCountdown(now, REASON_MANUAL_TEST);
    return true;
  }

  bool dismiss(uint32_t now) {
    if (state != COUNTDOWN && state != ALARM) return false;
    state = WAIT_RECOVERY;
    stateAt = now;
    tiltTiming = false;
    recoveryTiming = false;
    return true;
  }

  void resetArmed(uint32_t now) {
    state = ARMED;
    stateAt = now;
    tiltTiming = false;
    recoveryTiming = false;
    activeReasonMask = REASON_NONE;
  }

  uint32_t secondsLeft(uint32_t now) const {
    if (state != COUNTDOWN) return 0;
    uint32_t elapsed = (uint32_t)(now - stateAt);
    return elapsed >= CANCEL_MS ? 0 : (CANCEL_MS - elapsed + 999) / 1000;
  }

  static const char *nameOf(State s) {
    switch (s) {
      case ARMED:         return "ARMED";
      case COUNTDOWN:     return "COUNTDOWN";
      case ALARM:         return "ALARM";
      case WAIT_RECOVERY: return "WAIT_RECOVERY";
      case PRE_TRIGGER:   return "PRE_TRIGGER";
      default:            return "UNKNOWN";
    }
  }

  const char *name() const { return nameOf(state); }

 private:
  void enterCountdown(uint32_t now, uint8_t reasons) {
    state = COUNTDOWN;
    stateAt = now;
    tiltTiming = false;
    recoveryTiming = false;
    activeEventId = ++eventCounter;
    activeReasonMask = reasons;
  }
};
