#pragma once
#include <stdint.h>
#include <math.h>

// ==================== MPU6050 六軸姿態濾波與零點校正模組 (V4) ====================
// 1. 同時整合三軸加速度計 (±4g) 與三軸陀螺儀 (±500 deg/s)，以一階互補濾波抑制加減速與車身震動雜訊。
// 2. 支援靜止姿態零點校正（Roll / Pitch Offset），消除安全帽配戴傾角或感測器貼裝歪斜誤差。
// 3. 輸出合加速度衝擊峰值 (peakImpactG)、自由落體偵測 (freefall) 與低動態靜止判定 (stationary)。

struct ImuSample {
  float axG = 0.0f;
  float ayG = 0.0f;
  float azG = 1.0f;
  float gxDps = 0.0f;
  float gyDps = 0.0f;
  float gzDps = 0.0f;
  float accMagG = 1.0f;
  float gyroMagDps = 0.0f;
  float rawRollDeg = 0.0f;
  float rawPitchDeg = 0.0f;
  float rollDeg = 0.0f;   // 扣除零點校正偏移後之相對 Roll
  float pitchDeg = 0.0f;  // 扣除零點校正偏移後之相對 Pitch
  bool impactDetected = false;
  bool freefallDetected = false;
  bool stationary = true;
};

class ImuProcessor {
 public:
  static constexpr float COMPLEMENTARY_ALPHA = 0.92f;
  static constexpr float IMPACT_THRESHOLD_G = 2.6f;     // 合加速度超過 2.6g 標記為顯著衝擊峰值
  static constexpr float FREEFALL_THRESHOLD_G = 0.45f;  // 合加速度低於 0.45g 標記為短暫失重
  static constexpr float STATIONARY_GYRO_DPS = 12.0f;   // 低動態角速度門檻
  static constexpr float STATIONARY_ACC_DEV_G = 0.18f;  // 低動態加速度偏差門檻
  static constexpr uint16_t CALIBRATION_SAMPLES = 30;   // 20Hz 下約 1.5 秒靜止取樣校正

  void setCalibrationOffsets(float rollOff, float pitchOff, bool calibratedFlag) {
    rollOffsetDeg = clampAngle(rollOff, -45.0f, 45.0f);
    pitchOffsetDeg = clampAngle(pitchOff, -45.0f, 45.0f);
    calibrated = calibratedFlag;
  }

  void clearCalibration() {
    rollOffsetDeg = 0.0f;
    pitchOffsetDeg = 0.0f;
    calibrated = false;
    calibrating = false;
    calCount = 0;
  }

  void startCalibration() {
    calibrating = true;
    calCount = 0;
    calRollSum = 0.0f;
    calPitchSum = 0.0f;
  }

  bool isCalibrating() const { return calibrating; }
  bool isCalibrated() const { return calibrated; }
  uint8_t calibrationProgressPercent() const {
    if (!calibrating) return calibrated ? 100 : 0;
    return (uint8_t)((calCount * 100u) / CALIBRATION_SAMPLES);
  }
  float getRollOffsetDeg() const { return rollOffsetDeg; }
  float getPitchOffsetDeg() const { return pitchOffsetDeg; }
  float getRecentPeakImpactG() const { return recentPeakImpactG; }

  void resetPeakImpact() { recentPeakImpactG = 1.0f; }

  // 餵入一筆原始加速度 (g) 與角速度 (deg/s)，dtSec 為取樣間隔（秒）
  // 若本筆剛好完成靜止校正，justFinishedCalibration 會設為 true
  ImuSample update(float axG, float ayG, float azG,
                   float gxDps, float gyDps, float gzDps,
                   float dtSec, bool &justFinishedCalibration) {
    justFinishedCalibration = false;
    ImuSample s;
    s.axG = axG;
    s.ayG = ayG;
    s.azG = azG;
    s.gxDps = gxDps;
    s.gyDps = gyDps;
    s.gzDps = gzDps;

    const float radToDeg = 57.2957795f;
    float accRoll = atan2f(ayG, azG) * radToDeg;
    float accPitch = atan2f(-axG, sqrtf(ayG * ayG + azG * azG)) * radToDeg;

    s.accMagG = sqrtf(axG * axG + ayG * ayG + azG * azG);
    s.gyroMagDps = sqrtf(gxDps * gxDps + gyDps * gyDps + gzDps * gzDps);

    // 過濾異常 dt，並於首筆樣本直接以加速度角初始化濾波器
    if (!initialized || dtSec <= 0.0f || dtSec > 0.5f) {
      filteredRollDeg = accRoll;
      filteredPitchDeg = accPitch;
      initialized = true;
    } else {
      // 當接近 1g 靜態重力時信任加速度計修正漂移；劇烈加減速或衝擊時提高陀螺儀權重
      float accDev = fabsf(s.accMagG - 1.0f);
      float alpha = (accDev > 0.35f) ? 0.98f : COMPLEMENTARY_ALPHA;
      filteredRollDeg = alpha * (filteredRollDeg + gxDps * dtSec) + (1.0f - alpha) * accRoll;
      filteredPitchDeg = alpha * (filteredPitchDeg + gyDps * dtSec) + (1.0f - alpha) * accPitch;
    }

    s.rawRollDeg = filteredRollDeg;
    s.rawPitchDeg = filteredPitchDeg;

    // 靜止姿態零點校正累積（僅在安全帽大致靜止時取樣）
    bool nearStill = (s.gyroMagDps < 20.0f) && (fabsf(s.accMagG - 1.0f) < 0.25f);
    if (calibrating && nearStill) {
      calRollSum += filteredRollDeg;
      calPitchSum += filteredPitchDeg;
      ++calCount;
      if (calCount >= CALIBRATION_SAMPLES) {
        rollOffsetDeg = clampAngle(calRollSum / (float)calCount, -45.0f, 45.0f);
        pitchOffsetDeg = clampAngle(calPitchSum / (float)calCount, -45.0f, 45.0f);
        calibrated = true;
        calibrating = false;
        justFinishedCalibration = true;
      }
    }

    s.rollDeg = wrap180(filteredRollDeg - rollOffsetDeg);
    s.pitchDeg = clampAngle(filteredPitchDeg - pitchOffsetDeg, -90.0f, 90.0f);

    s.impactDetected = (s.accMagG >= IMPACT_THRESHOLD_G);
    s.freefallDetected = (s.accMagG <= FREEFALL_THRESHOLD_G);
    s.stationary = (s.gyroMagDps <= STATIONARY_GYRO_DPS) &&
                   (fabsf(s.accMagG - 1.0f) <= STATIONARY_ACC_DEV_G);

    if (s.accMagG > recentPeakImpactG) {
      recentPeakImpactG = s.accMagG;
    } else {
      // 緩慢指數衰減，方便遙測與安全頁觀察近期峰值
      recentPeakImpactG = recentPeakImpactG * 0.992f + s.accMagG * 0.008f;
    }

    return s;
  }

 private:
  bool initialized = false;
  bool calibrated = false;
  bool calibrating = false;
  uint16_t calCount = 0;
  float calRollSum = 0.0f;
  float calPitchSum = 0.0f;
  float filteredRollDeg = 0.0f;
  float filteredPitchDeg = 0.0f;
  float rollOffsetDeg = 0.0f;
  float pitchOffsetDeg = 0.0f;
  float recentPeakImpactG = 1.0f;

  static float clampAngle(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
  }

  static float wrap180(float deg) {
    while (deg > 180.0f) deg -= 360.0f;
    while (deg < -180.0f) deg += 360.0f;
    return deg;
  }
};
