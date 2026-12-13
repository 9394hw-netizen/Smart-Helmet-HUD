#include <BLESecurity.h>
#include <esp_system.h>
#include "AdaptivePower.h"
/*
 * Smart Helmet with HUD — GOOUUU ESP32-S3-CAM V1.5 跨平台雙向 BLE v4 韌體
 *
 * 完整保留原有硬體功能與既有 GPIO 配置（嚴禁任意更動腳位）：
 * - SSD1306 OLED 128x64 (0x3C) : SDA = GPIO1,  SCL = GPIO42 (100kHz I2C)
 * - MPU6050 六軸感測器 (0x68)   : SDA = GPIO1,  SCL = GPIO42 (與 OLED 共用 I2C，同時讀 Accel + Gyro)
 * - NEO-6M GPS 模組 (9600 UART) : GPS TX -> GPIO14 (UART1 RX-only)
 * - 警示 LED                    : GPIO21 (330Ω 限流電阻至 GND，Active HIGH)
 * - 5V 有源蜂鳴器               : GPIO47 (MOSFET 低側驅動，BUZZER_ACTIVE = true)
 * - 實體取消按鈕                : GPIO41 (INPUT_PULLUP，按下接地 LOW，30ms 去彈跳)
 *
 * V4 升級重點 (v4.0.0)：
 * 1. BLE v4 雙向協定（保留 f65015a0..a5，新增 f65015a6 Command ACK & Event；100% 向下相容 v2/v3）。
 * 2. 封包序號、時間戳、資料 TTL 有效期、32-bit 裝置授權 Token、指令執行 ACK 與唯一事件識別碼。
 * 3. BLE 斷線或導航 TTL 過期立即清除殘留導航並顯示明確失效提示，4 秒後自動退回獨立安全 HUD。
 * 4. MPU6050 加速度＋陀螺儀互補濾波、靜止零點校正（持久化至 NVS）、多條件異常事件狀態機與 15 秒事件環形緩衝區。
 * 5. 手機未連線時，安全帽 100% 獨立維持 GPS、姿態監控、多條件異常倒數警報與實體按鈕解除功能。
 */

#include "config.h"
#include "ImuProcessor.h"
#include "EventRingBuffer.h"
#include "FallAlarm.h"
#include "HelmetProtocol.h"
#include "OledModes.h"

#include <Wire.h>
#include <Preferences.h>
#include <TinyGPSPlus.h>
#include <Adafruit_GFX.h>
#include <Adafruit_SSD1306.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>
#include <atomic>
#include <math.h>
#include <stdlib.h>

using namespace HelmetProto;

// ==================== 固定硬體腳位配置（嚴禁更動） ====================
constexpr int SDA_PIN    = 1;
constexpr int SCL_PIN    = 42;
constexpr int GPS_RX     = 14;
constexpr int LED_PIN    = 21;
constexpr int BUZZER_PIN = 47;
constexpr int BUTTON_PIN = 41;

constexpr bool ENABLE_ALERT_OUTPUTS = true;
constexpr uint8_t OLED_ADDR = 0x3C;
constexpr uint8_t MPU_ADDR  = 0x68;
constexpr float RECOVERY_TILT_DEG = 25.0f;
constexpr uint32_t FRESH_MS = 3000;
constexpr uint32_t NAV_EXPIRED_BANNER_MS = 4000; // BLE 斷線或導航過期提示持續 4 秒後退回一般 HUD

// BLE UUIDs（完整保留 v2/v3 UUID，新增 V4 Command ACK & Event Characteristic）
constexpr char BLE_SERVICE_UUID[]     = "f65015a0-7ee0-4c0d-ae35-c9d7149b1500";
constexpr char BLE_TELEMETRY_UUID[]   = "f65015a1-7ee0-4c0d-ae35-c9d7149b1500";
constexpr char BLE_COMMAND_UUID[]     = "f65015a2-7ee0-4c0d-ae35-c9d7149b1500";
constexpr char BLE_NAVIGATION_UUID[]  = "f65015a3-7ee0-4c0d-ae35-c9d7149b1500";
constexpr char BLE_OLED_MIRROR_UUID[] = "f65015a4-7ee0-4c0d-ae35-c9d7149b1500";
constexpr char BLE_DEVICE_INFO_UUID[] = "f65015a5-7ee0-4c0d-ae35-c9d7149b1500";
constexpr char BLE_ACK_EVENT_UUID[]   = "f65015a6-7ee0-4c0d-ae35-c9d7149b1500";

enum GpsState : uint8_t { GPS_NO_DATA = 0, GPS_NO_FIX = 1, GPS_FIX = 2 };

struct ControlSettings {
  bool detectEnabled = true;
  uint8_t ledMode = LED_AUTO;
  bool buzzerMuted = false;
  uint8_t oledMode = OLED_HUD;
  uint8_t oledContrast = 207;
  uint8_t tiltLevel = 1;      // 0=45°, 1=60°, 2=75°
  uint32_t beepUntil = 0;
  uint32_t ledTestUntil = 0;

  float tiltThresholdDeg() const {
    return tiltLevel == 0 ? 45.0f : (tiltLevel == 2 ? 75.0f : 60.0f);
  }


};

#include "HelmetBleServer.h"

// ==================== 全域硬體與狀態物件 ====================
Preferences prefs;
HardwareSerial gpsSerial(1);
TinyGPSPlus gps;
TinyGPSCustom gpGsvInView(gps, "GPGSV", 3);
TinyGPSCustom gnGsvInView(gps, "GNGSV", 3);
TinyGPSCustom gpGsvSnr(gps, "GPGSV", 7);
TinyGPSCustom gnGsvSnr(gps, "GNGSV", 7);

Adafruit_SSD1306 display(128, OLED_HEIGHT, &Wire, -1, 400000UL, 100000UL);
ImuProcessor imuProc;
EventRingBuffer<150> eventRing;
FallAlarm fallAlarm;
ControlSettings ctrl;
HelmetBleServer helmetBLE;
HudCompanionSample companionHud;

NavigationOwner navOwner;

bool oledOK = false, imuOK = false, haveImu = false;
bool oledBlanked = false;
float imuAccLsbPerG = 8192.0f;
float imuGyroLsbPerDps = 65.5f;
ImuSample lastImuSample;
ImuSample windowPeakSample;
bool hasWindowPeak = false;

uint32_t lastImuOK = 0, lastImuTry = 0, lastOledTry = 0, lastDisplay = 0, lastLog = 0;
uint32_t lastRingSampleAt = 0;
uint32_t gpsBytes = 0, lastGpsByteAt = 0;

bool hasLastFix = false;
double lastLat = 0.0, lastLon = 0.0;
uint32_t lastFixAt = 0;

char nmeaBuf[112];
size_t nmeaLen = 0;
uint8_t nmeaDumpRemaining = 6;
bool nmeaStreamOn = false;

bool buzzerOn = false, ledOnState = false;
bool buttonRaw = HIGH, buttonStable = HIGH;
uint32_t buttonChangedAt = 0;

NavInstruction activeNav;
uint32_t navExpiredBannerUntil = 0;
OledFrame currentOledFrame;
OledFrame lastLocalFrame;
bool hasLocalFrame = false;

// ==================== NVS 持久化（姿態校正 + 裝置授權 Token） ====================
void loadPersistentSettings() {
  prefs.begin("helmet_v4", false);
  bool calOk = prefs.getBool("imu_cal_ok", false);
  float rOff = prefs.getFloat("imu_r_off", 0.0f);
  float pOff = prefs.getFloat("imu_p_off", 0.0f);
  if (calOk) {
    imuProc.setCalibrationOffsets(rOff, pOff, true);
  }
}

void saveCalibrationToNvs() {
  prefs.putBool("imu_cal_ok", imuProc.isCalibrated());
  prefs.putFloat("imu_r_off", imuProc.getRollOffsetDeg());
  prefs.putFloat("imu_p_off", imuProc.getPitchOffsetDeg());
}

// ==================== MPU6050 I2C 六軸驅動（加速度 + 陀螺儀） ====================
bool writeReg(uint8_t reg, uint8_t value) {
  Wire.beginTransmission(MPU_ADDR);
  Wire.write(reg);
  Wire.write(value);
  return Wire.endTransmission() == 0;
}

bool readRegs(uint8_t reg, uint8_t *data, size_t n) {
  Wire.beginTransmission(MPU_ADDR);
  Wire.write(reg);
  if (Wire.endTransmission(false) != 0) return false;
  if (Wire.requestFrom(MPU_ADDR, (uint8_t)n) != n) return false;
  for (size_t i = 0; i < n; ++i) data[i] = Wire.read();
  return true;
}

bool initImu() {
  uint8_t id = 0;
  if (!readRegs(0x75, &id, 1) || (id & 0x7E) != 0x68) return false;
  if (!writeReg(0x6B, 0x00)) return false; // 喚醒 MPU6050
  writeReg(0x1A, 0x03);                    // DLPF ~44Hz 抑制機車引擎高頻震動
  // 陀螺儀 ±500 deg/s (65.5 LSB/(deg/s))
  if (writeReg(0x1B, 0x08)) imuGyroLsbPerDps = 65.5f;
  else imuGyroLsbPerDps = 131.0f;
  // 加速度計 ±4g (8192 LSB/g)
  if (writeReg(0x1C, 0x08)) imuAccLsbPerG = 8192.0f;
  else imuAccLsbPerG = 16384.0f;
  return true;
}

bool readImu6Axis(uint32_t now, float dtSec, bool &justCalibrated) {
  uint8_t b[14];
  if (!readRegs(0x3B, b, sizeof(b))) return false;
  int16_t ax = (int16_t)((uint16_t)b[0] << 8 | b[1]);
  int16_t ay = (int16_t)((uint16_t)b[2] << 8 | b[3]);
  int16_t az = (int16_t)((uint16_t)b[4] << 8 | b[5]);
  int16_t gx = (int16_t)((uint16_t)b[8] << 8 | b[9]);
  int16_t gy = (int16_t)((uint16_t)b[10] << 8 | b[11]);
  int16_t gz = (int16_t)((uint16_t)b[12] << 8 | b[13]);
  if (ax == 0 && ay == 0 && az == 0) return false;

  lastImuSample = imuProc.update(
      (float)ax / imuAccLsbPerG,
      (float)ay / imuAccLsbPerG,
      (float)az / imuAccLsbPerG,
      (float)gx / imuGyroLsbPerDps,
      (float)gy / imuGyroLsbPerDps,
      (float)gz / imuGyroLsbPerDps,
      dtSec,
      justCalibrated);
  (void)now;
  return true;
}

// ==================== GPS 狀態輔助函式 ====================
bool gpsReceiving(uint32_t now) { return gpsBytes > 0 && (uint32_t)(now - lastGpsByteAt) < FRESH_MS; }
bool positionFresh() { return gps.location.isValid() && gps.location.age() < FRESH_MS; }
bool speedFresh() { return positionFresh() && gps.speed.isValid() && gps.speed.age() < FRESH_MS; }
bool altitudeFresh() { return positionFresh() && gps.altitude.isValid() && gps.altitude.age() < FRESH_MS; }
bool courseFresh() { return positionFresh() && gps.course.isValid() && gps.course.age() < FRESH_MS; }
bool hdopFresh() { return gps.hdop.isValid() && gps.hdop.age() < FRESH_MS; }
bool timeFresh() {
  return gps.date.isValid() && gps.date.year() >= 2024 &&
         gps.time.isValid() && gps.time.age() < FRESH_MS;
}
bool imuFresh(uint32_t now) { return imuOK && haveImu && (uint32_t)(now - lastImuOK) < FRESH_MS; }

int gpsSatsUsed() {
  return (gps.satellites.isValid() && gps.satellites.age() < FRESH_MS) ? (int)gps.satellites.value() : 0;
}
int gpsSatsInView() {
  if (gpGsvInView.isValid() && gpGsvInView.age() < FRESH_MS && gpGsvInView.value()[0] != '\0') return atoi(gpGsvInView.value());
  if (gnGsvInView.isValid() && gnGsvInView.age() < FRESH_MS && gnGsvInView.value()[0] != '\0') return atoi(gnGsvInView.value());
  return 0;
}
int gpsFirstSnr(int satsView) {
  if (satsView <= 0) return -1;
  if (gpGsvSnr.isValid() && gpGsvSnr.age() < FRESH_MS && gpGsvSnr.value()[0] != '\0') return atoi(gpGsvSnr.value());
  if (gnGsvSnr.isValid() && gnGsvSnr.age() < FRESH_MS && gnGsvSnr.value()[0] != '\0') return atoi(gnGsvSnr.value());
  return -1;
}
GpsState currentGpsState(uint32_t now) {
  if (!gpsReceiving(now)) return GPS_NO_DATA;
  return positionFresh() ? GPS_FIX : GPS_NO_FIX;
}
const char *gpsStateName(GpsState st) {
  return st == GPS_FIX ? "FIX" : (st == GPS_NO_FIX ? "NO_FIX" : "NO_DATA");
}
const char *ledModeName(uint8_t mode) {
  return mode == LED_FORCE_ON ? "ON" : (mode == LED_FORCE_OFF ? "OFF" : "AUTO");
}
const char *oledModeName(uint8_t mode) {
  switch (mode) {
    case OLED_BIG_SPEED: return "BIG_SPEED";
    case OLED_NAV:       return "NAV";
    case OLED_SLEEP:     return "SLEEP";
    case OLED_CLOCK:     return "CLOCK";
    case OLED_COURSE:    return "COURSE";
    case OLED_STATUS:    return "STATUS";
    default:             return "HUD";
  }
}
const char *maneuverShortLabel(uint8_t m) {
  switch (m) {
    case MANEUVER_STRAIGHT:     return "STRAIGHT";
    case MANEUVER_LEFT:         return "TURN LEFT";
    case MANEUVER_RIGHT:        return "TURN RIGHT";
    case MANEUVER_SLIGHT_LEFT:  return "KEEP LEFT";
    case MANEUVER_SLIGHT_RIGHT: return "KEEP RIGHT";
    case MANEUVER_UTURN:        return "U-TURN";
    case MANEUVER_ARRIVE:       return "ARRIVED";
    default:                    return "NAVIGATE";
  }
}
void formatDistanceCompact(uint32_t meters, char *out, size_t n) {
  if (meters >= 10000) snprintf(out, n, "%lukm", (unsigned long)(meters / 1000));
  else if (meters >= 1000) snprintf(out, n, "%.1fkm", meters / 1000.0f);
  else snprintf(out, n, "%lum", (unsigned long)meters);
}
void formatTwTime(char *out, size_t n) {
  int h = (gps.time.hour() + 8) % 24;
  snprintf(out, n, "%02d:%02d:%02d", h, gps.time.minute(), gps.time.second());
}

bool isNavFresh(uint32_t now) {
  if (!navOwner.link.present() || !helmetBLE.remote(navOwner.link)) return false;
  if (activeNav.navState == NAV_IDLE || activeNav.navState == NAV_LINK_LOST_EXPIRED) return false;
  uint32_t ttl = activeNav.ttlMs < 2000 ? 2000UL : (uint32_t)activeNav.ttlMs;
  return (uint32_t)(now - activeNav.receivedAtMs) < ttl;
}

bool isNavExpiredBannerActive(uint32_t now) {
  return navExpiredBannerUntil != 0 && (int32_t)(navExpiredBannerUntil - now) > 0;
}

void triggerNavInvalidation(uint32_t now, const char *reason) {
  if (activeNav.navState != NAV_IDLE && activeNav.navState != NAV_LINK_LOST_EXPIRED) {
    Serial.printf("NAV INVALIDATED (%s) at %lu ms\n", reason, (unsigned long)now);
    activeNav = NavInstruction{};
    navOwner.link = {};
    activeNav.navState = NAV_LINK_LOST_EXPIRED;
    navExpiredBannerUntil = now + NAV_EXPIRED_BANNER_MS;
    helmetBLE.requestImmediateSync();
  }
}

void applyOledContrast(uint8_t contrast) {
  if (!oledOK) return;
  display.ssd1306_command(SSD1306_SETCONTRAST);
  display.ssd1306_command(contrast);
}

void refreshDeviceInfoJson() {
  char json[256];
  snprintf(json, sizeof(json),
           "{\"fw\":\"%u.%u.%u\",\"proto\":%u,\"protoCompat\":\"2,3,4\","
           "\"board\":\"GOOUUU-ESP32-S3-CAM-V1.5\",\"oled\":\"128x%d\","
           "\"oledOk\":%d,\"imuOk\":%d,\"imuCal\":%d,\"batAdc\":%d,"
           "\"hwExp\":0,\"auth\":1,\"adaptive\":1,\"secure\":1,\"hudSample\":1,\"maxPeers\":2}",
           FW_VERSION_MAJOR, FW_VERSION_MINOR, FW_VERSION_PATCH,
           PROTO_VERSION_V4, OLED_HEIGHT,
           oledOK ? 1 : 0, imuOK ? 1 : 0, imuProc.isCalibrated() ? 1 : 0,
           HAS_BATTERY_ADC ? 1 : 0);
  helmetBLE.updateDeviceInfo(json);
}

// ==================== 裝置授權檢查與指令執行 (附 ACK) ====================
bool isCommandAuthorized(const DecodedCommand &c, const RemoteLinkState *remote) {
  // v2/v3 向下相容封包一律放行（確保舊版 App 不被破壞）
  if (c.protoVersion < PROTO_VERSION_V4) return true;
  // 安全白名單：解除警報、配對握手、請求同步永不被授權卡住
  if (c.cmd == CMD_DISMISS || c.cmd == CMD_AUTH_HANDSHAKE || c.cmd == CMD_REQUEST_SYNC) {
    return true;
  }
  return remote && remote->authorized(c.authToken);
}

bool applyControlCommand(const DecodedCommand &dc, uint32_t now, const char *source,
                         AckPayload &ackOut, RemoteLinkState *remote) {
  ackOut = AckPayload{};
  ackOut.ackSeq = dc.cmdSeq;
  ackOut.refPktType = PKT_COMMAND;
  ackOut.cmdCode = dc.cmd;
  ackOut.ackStatus = ACK_OK;
  ackOut.deviceUptimeMs = now;
  ackOut.eventId = fallAlarm.activeEventId;
  ackOut.ringSampleCount = (uint16_t)eventRing.size();

  if (!isCommandAuthorized(dc, remote)) {
    ackOut.ackStatus = ACK_REJECTED_UNAUTHORIZED;
    Serial.printf("CMD[%s] REJECTED_UNAUTHORIZED cmd=0x%02X\n", source, dc.cmd);
    return false;
  }

  // V4.1 指令 TTL 過期檢查與單調序號防重放保護（緊急解除與配對握手永不阻擋）
  if (dc.protoVersion >= PROTO_VERSION_V4) {
    if (isCommandExpired(dc, now)) {
      ackOut.ackStatus = ACK_REJECTED_EXPIRED;
      Serial.printf("CMD[%s] REJECTED_EXPIRED seq=%u cmd=0x%02X\n",
                    source, (unsigned)dc.cmdSeq, dc.cmd);
      return false;
    }
    bool replayExempt = (dc.cmd == CMD_DISMISS || dc.cmd == CMD_AUTH_HANDSHAKE);
    if (!replayExempt && (!remote || !remote->commands.checkAndAccept(dc.cmdSeq))) {
      ackOut.ackStatus = ACK_REJECTED_EXPIRED;
      Serial.printf("CMD[%s] REJECTED_REPLAY seq=%u (last=%u)\n",
                    source, (unsigned)dc.cmdSeq,
                    remote ? (unsigned)remote->commands.getLastSeq() : 0);
      return false;
    }
  }

  FallAlarm::State before = fallAlarm.state;
  bool changed = false;

  switch (dc.cmd) {
    case CMD_SYNC_HUD:
      if (dc.protoVersion != PROTO_VERSION_V4 || !dc.hasHudSample) {
        ackOut.ackStatus = ACK_REJECTED_INVALID_ARG;
      } else {
        companionHud.sync(dc, now);
        remote->hud.sync(dc, now);
      }
      break;

    case CMD_AUTH_HANDSHAKE:
      if (!remote) {
        ackOut.ackStatus = ACK_REJECTED_INVALID_ARG;
        break;
      }
      if (remote->authToken == 0) {
        do { remote->authToken = esp_random(); } while (remote->authToken == 0);
      }
      ackOut.grantedToken = remote->authToken;
      changed = true;
      Serial.printf("CMD[%s] AUTH_HANDSHAKE complete\n", source);
      break;

    case CMD_DISMISS:
      changed = fallAlarm.dismiss(now);
      if (changed) eventRing.releaseFreeze();
      Serial.printf("CMD[%s] DISMISS -> %s\n", source, fallAlarm.name());
      break;

    case CMD_START_TEST:
      changed = fallAlarm.triggerCountdown(now);
      if (changed) {
        eventRing.triggerEventCapture(fallAlarm.activeEventId);
        ackOut.eventId = fallAlarm.activeEventId;
      }
      Serial.printf("CMD[%s] START_TEST -> %s (evt=%lu)\n",
                    source, fallAlarm.name(), (unsigned long)fallAlarm.activeEventId);
      break;

    case CMD_RESET_ARMED:
      fallAlarm.resetArmed(now);
      eventRing.releaseFreeze();
      imuProc.resetPeakImpact();
      ctrl.beepUntil = 0;
      ctrl.ledTestUntil = 0;
      changed = true;
      Serial.printf("CMD[%s] RESET_ARMED -> ARMED\n", source);
      break;

    case CMD_SET_DETECT:
      ctrl.detectEnabled = (dc.arg != 0);
      changed = true;
      Serial.printf("CMD[%s] DETECT=%s\n", source, ctrl.detectEnabled ? "ON" : "PAUSED");
      break;

    case CMD_SET_LED_MODE:
      if (dc.arg <= LED_FORCE_OFF) {
        ctrl.ledMode = dc.arg;
        changed = true;
      } else {
        ackOut.ackStatus = ACK_REJECTED_INVALID_ARG;
      }
      break;

    case CMD_SET_MUTE:
      ctrl.buzzerMuted = (dc.arg != 0);
      if (ctrl.buzzerMuted) ctrl.beepUntil = 0;
      changed = true;
      break;

    case CMD_BEEP_TEST:
      if (!ctrl.buzzerMuted) {
        uint32_t ms = (dc.arg == 0) ? 250UL : (uint32_t)dc.arg * 10UL;
        if (ms > 2000UL) ms = 2000UL;
        ctrl.beepUntil = now + ms;
        changed = true;
      } else {
        ackOut.ackStatus = ACK_BUSY_OR_MUTED;
      }
      break;

    case CMD_SET_OLED_MODE:
      if (dc.arg <= OLED_STATUS) {
        ctrl.oledMode = dc.arg;
        oledBlanked = false;
        changed = true;
      } else {
        ackOut.ackStatus = ACK_REJECTED_INVALID_ARG;
      }
      break;

    case CMD_SET_TILT_DEG:
      if (dc.arg == 45 || dc.arg == 0) ctrl.tiltLevel = 0;
      else if (dc.arg == 75 || dc.arg == 2) ctrl.tiltLevel = 2;
      else ctrl.tiltLevel = 1;
      changed = true;
      break;

    case CMD_SET_OLED_BRIGHTNESS:
      ctrl.oledContrast = dc.arg;
      applyOledContrast(ctrl.oledContrast);
      changed = true;
      break;

    case CMD_LED_TEST: {
      uint32_t ms = (dc.arg == 0) ? 1000UL : (uint32_t)dc.arg * 100UL;
      if (ms > 5000UL) ms = 5000UL;
      ctrl.ledTestUntil = now + ms;
      changed = true;
      break;
    }

    case CMD_SET_TELEMETRY_HZ:
      if (remote) remote->policy.setLegacyRate(dc.arg);
      changed = true;
      break;

    case CMD_SET_LINK_POLICY: {
      if (!remote || dc.protoVersion != PROTO_VERSION_V4 || !remote->policy.apply(dc.arg)) {
        ackOut.ackStatus = ACK_REJECTED_INVALID_ARG;
        break;
      }
      ackOut.reasonCode = dc.arg;
      break;
    }

    case CMD_NAV_CLEAR:
      if (remote && !navOwner.apply(remote->identity, NAV_IDLE)) {
        ackOut.ackStatus = ACK_BUSY_OR_MUTED;
        break;
      }
      if (remote) helmetBLE.discardPendingNavigation(remote->identity);
      navOwner.link = {};
      activeNav = NavInstruction{};
      navExpiredBannerUntil = 0;
      changed = true;
      break;

    case CMD_REQUEST_SYNC:
      helmetBLE.requestImmediateSync();
      refreshDeviceInfoJson();
      changed = true;
      break;

    case CMD_CALIBRATE_IMU:
      if (imuFresh(now)) {
        imuProc.startCalibration();
        changed = true;
        Serial.printf("CMD[%s] CALIBRATE_IMU started\n", source);
      } else {
        ackOut.ackStatus = ACK_BUSY_OR_MUTED;
      }
      break;

    case CMD_CLEAR_CALIBRATION:
      imuProc.clearCalibration();
      saveCalibrationToNvs();
      refreshDeviceInfoJson();
      changed = true;
      Serial.printf("CMD[%s] CLEAR_CALIBRATION\n", source);
      break;

    case CMD_QUERY_EVENT_BUF:
      ackOut.eventId = eventRing.getCapturedEventId();
      ackOut.ringSampleCount = (uint16_t)eventRing.size();
      ackOut.reasonCode = fallAlarm.activeReasonMask;
      break;

    default:
      ackOut.ackStatus = ACK_REJECTED_INVALID_ARG;
      break;
  }

  if (before != fallAlarm.state) {
    Serial.printf("EVENT %s -> %s at %lu ms (%s, id=%lu)\n",
                  FallAlarm::nameOf(before), fallAlarm.name(),
                  (unsigned long)now, source, (unsigned long)fallAlarm.activeEventId);
  }
  return changed;
}

// ==================== 優化 OLED 128×64 繪圖與單一資料來源建構 ====================
void drawNavArrowIcon(int x0, int y0, uint8_t maneuver) {
  const int cx = x0 + 17;
  const int cy = y0 + 17;

  switch (maneuver) {
    case MANEUVER_LEFT:
      display.fillRect(cx + 3, y0 + 12, 5, 20, SSD1306_WHITE);
      display.fillRect(x0 + 10, y0 + 12, cx - x0 - 2, 5, SSD1306_WHITE);
      display.fillTriangle(x0 + 2, y0 + 14, x0 + 12, y0 + 5, x0 + 12, y0 + 23, SSD1306_WHITE);
      break;

    case MANEUVER_RIGHT:
      display.fillRect(cx - 8, y0 + 12, 5, 20, SSD1306_WHITE);
      display.fillRect(cx - 8, y0 + 12, (x0 + 24) - (cx - 8), 5, SSD1306_WHITE);
      display.fillTriangle(x0 + 32, y0 + 14, x0 + 22, y0 + 5, x0 + 22, y0 + 23, SSD1306_WHITE);
      break;

    case MANEUVER_SLIGHT_LEFT:
      display.fillRect(cx + 2, cy, 5, 14, SSD1306_WHITE);
      for (int t = -2; t <= 2; ++t) display.drawLine(cx + 4 + t, cy + 1, x0 + 11 + t, y0 + 10, SSD1306_WHITE);
      display.fillTriangle(x0 + 5, y0 + 4, x0 + 18, y0 + 6, x0 + 8, y0 + 17, SSD1306_WHITE);
      break;

    case MANEUVER_SLIGHT_RIGHT:
      display.fillRect(cx - 7, cy, 5, 14, SSD1306_WHITE);
      for (int t = -2; t <= 2; ++t) display.drawLine(cx - 4 + t, cy + 1, x0 + 23 + t, y0 + 10, SSD1306_WHITE);
      display.fillTriangle(x0 + 29, y0 + 4, x0 + 16, y0 + 6, x0 + 26, y0 + 17, SSD1306_WHITE);
      break;

    case MANEUVER_UTURN:
      display.fillRect(x0 + 23, y0 + 8, 5, 24, SSD1306_WHITE);
      display.fillRect(x0 + 8, y0 + 5, 20, 5, SSD1306_WHITE);
      display.fillRect(x0 + 8, y0 + 8, 5, 13, SSD1306_WHITE);
      display.fillTriangle(x0 + 10, y0 + 29, x0 + 2, y0 + 19, x0 + 18, y0 + 19, SSD1306_WHITE);
      break;

    case MANEUVER_ARRIVE:
      display.fillCircle(cx, y0 + 12, 9, SSD1306_WHITE);
      display.fillCircle(cx, y0 + 12, 4, SSD1306_BLACK);
      display.fillTriangle(cx - 8, y0 + 16, cx + 8, y0 + 16, cx, y0 + 31, SSD1306_WHITE);
      break;

    case MANEUVER_STRAIGHT:
    default:
      display.fillRect(cx - 3, y0 + 12, 6, 20, SSD1306_WHITE);
      display.fillTriangle(cx, y0 + 2, cx - 10, y0 + 14, cx + 10, y0 + 14, SSD1306_WHITE);
      break;
  }
}

void buildOledFrame(uint32_t now, bool validImu, GpsState gpsSt, int satsUsed, int satsView, OledFrame &frame) {
  frame.clear();
  frame.contrast = ctrl.oledContrast;
  frame.uptimeMs = now;
  frame.ttlMs = 3000;
  frame.eventIdLow = (uint16_t)(fallAlarm.activeEventId & 0xFFFF);
  if (helmetBLE.isConnected()) frame.flags |= (1u << 4);
  if (imuProc.isCalibrated()) frame.flags |= (1u << 5);
  if (helmetBLE.anyAuthorized()) frame.flags |= (1u << 6);

  bool urgent = (fallAlarm.state == FallAlarm::COUNTDOWN ||
                 fallAlarm.state == FallAlarm::ALARM ||
                 fallAlarm.state == FallAlarm::WAIT_RECOVERY);
  bool navFresh = isNavFresh(now);
  bool navExpiredBanner = isNavExpiredBannerActive(now);

  // 熄屏模式：遇警報、校正、有效導航或導航失效提示自動喚醒
  if (ctrl.oledMode == OLED_SLEEP && !urgent && !navFresh && !navExpiredBanner && !imuProc.isCalibrating()) {
    frame.mode = FRAME_SLEEP;
    frame.flags |= (1u << 1);
    frame.setLine(0, "OLED SLEEP MODE");
    return;
  }

  char buf[32];
  const bool helmetSpeedValid = speedFresh();
  const auto *phoneSpeed = helmetBLE.freshCompanionSpeed(now);
  const bool appSpeedValid = !helmetSpeedValid && phoneSpeed;
  const bool displaySpeedValid = helmetSpeedValid || appSpeedValid;
  const double hudSpeed = helmetSpeedValid ? gps.speed.kmph() :
                          (phoneSpeed ? phoneSpeed->speedTenths / 10.0 : 0);
  const char *speedSource = appSpeedValid ? "APP" : (helmetSpeedValid ? "GPS" : "WAIT");

  // 1. 警報與倒數狀態最高優先
  if (fallAlarm.state == FallAlarm::COUNTDOWN) {
    frame.mode = FRAME_COUNTDOWN;
    frame.flags |= (1u << 0) | (1u << 2);
    snprintf(buf, sizeof(buf), "ALERT #%lu (SILENT)", (unsigned long)fallAlarm.activeEventId);
    frame.setLine(0, buf);
    snprintf(buf, sizeof(buf), "%lus", (unsigned long)fallAlarm.secondsLeft(now));
    frame.setHero(buf, "CANCEL");
    frame.setLine(2, "PRESS BTN OR APP");
    snprintf(buf, sizeof(buf), "TILT%s%s",
             (fallAlarm.activeReasonMask & FallAlarm::REASON_IMPACT_PEAK) ? "+IMP" : "",
             (fallAlarm.activeReasonMask & FallAlarm::REASON_STATIONARY) ? "+STILL" : "");
    frame.setLine(3, buf);
    if (positionFresh()) snprintf(buf, sizeof(buf), "%.4f,%.4f", gps.location.lat(), gps.location.lng());
    else if (hasLastFix) snprintf(buf, sizeof(buf), "L:%.4f,%.4f", lastLat, lastLon);
    else snprintf(buf, sizeof(buf), "GPS %s V:%d", gpsStateName(gpsSt), satsView);
    frame.setLine(5, buf);
    return;
  }

  if (fallAlarm.state == FallAlarm::ALARM) {
    frame.mode = FRAME_ALARM;
    frame.flags |= (1u << 0) | (1u << 2);
    snprintf(buf, sizeof(buf), "!! ALARM #%lu !!", (unsigned long)fallAlarm.activeEventId);
    frame.setLine(0, buf);
    frame.setHero("ALARM!", "ACTIVE");
    frame.setLine(2, ctrl.buzzerMuted ? "BUZZER MUTED BY APP" : "BUZZER ACTIVE");
    frame.setLine(3, "BTN(G41) TO SILENCE");
    if (positionFresh()) snprintf(buf, sizeof(buf), "%.4f,%.4f", gps.location.lat(), gps.location.lng());
    else if (hasLastFix) snprintf(buf, sizeof(buf), "L:%.4f,%.4f", lastLat, lastLon);
    else snprintf(buf, sizeof(buf), "GPS %s", gpsStateName(gpsSt));
    frame.setLine(5, buf);
    return;
  }

  if (fallAlarm.state == FallAlarm::WAIT_RECOVERY) {
    frame.mode = FRAME_WAIT_RECOVERY;
    frame.setLine(0, "WAIT_RECOVERY");
    frame.setLine(1, "ALARM CANCELLED");
    frame.setLine(2, "HOLD UPRIGHT 3s");
    frame.setLine(3, "RELEASE BUTTON");
    if (validImu) snprintf(buf, sizeof(buf), "R %.0f  P %.0f", lastImuSample.rollDeg, lastImuSample.pitchDeg);
    else snprintf(buf, sizeof(buf), "IMU LOST");
    frame.setLine(5, buf);
    return;
  }

  // 2. MPU6050 靜止姿態校正畫面
  if (imuProc.isCalibrating()) {
    frame.mode = FRAME_CALIBRATING;
    frame.flags |= (1u << 0) | (1u << 2);
    frame.setLine(0, "IMU CALIBRATING");
    snprintf(buf, sizeof(buf), "%u%%", (unsigned)imuProc.calibrationProgressPercent());
    frame.setHero(buf, "STILL");
    frame.setLine(2, "KEEP HELMET LEVEL");
    frame.setLine(3, "DO NOT MOVE 1.5s");
    snprintf(buf, sizeof(buf), "RAW R%.0f P%.0f", lastImuSample.rawRollDeg, lastImuSample.rawPitchDeg);
    frame.setLine(5, buf);
    return;
  }

  // 3. BLE 斷線或導航資料 TTL 過期警示（4 秒後自動清回安全 HUD）
  if (navExpiredBanner) {
    frame.mode = FRAME_NAV_EXPIRED;
    frame.flags |= (1u << 0);
    frame.setLine(0, helmetBLE.isConnected() ? "NAV DATA EXPIRED" : "BLE DISCONNECTED");
    frame.setLine(1, "NAV HUD PAUSED");
    frame.setLine(2, "SAFETY MONITOR: ON");
    frame.setLine(3, "FALL ALARM ACTIVE");
    if (speedFresh()) snprintf(buf, sizeof(buf), "SPD %4.1f km/h", gps.speed.kmph());
    else snprintf(buf, sizeof(buf), "GPS %s S:%d", gpsStateName(gpsSt), satsUsed);
    frame.setLine(5, buf);
    return;
  }

  // 4. 導航 HUD 模式
  if (navFresh || ctrl.oledMode == OLED_NAV) {
    frame.mode = FRAME_NAV;
    frame.flags |= (1u << 3);
    frame.navIcon = navFresh ? activeNav.maneuver : MANEUVER_STRAIGHT;

    if (!navFresh) {
      frame.setLine(0, helmetBLE.isConnected() ? "NAV READY BT" : "NAV WAIT BLE");
      frame.setHero("--", "");
      frame.setLine(2, "START ROUTE IN APP");
      frame.setLine(3, "SAFE MONITOR: ON");
      if (displaySpeedValid) snprintf(buf, sizeof(buf), "%4.1fkm/h %s", hudSpeed, speedSource);
      else snprintf(buf, sizeof(buf), "SPD -- %s", gpsStateName(gpsSt));
      frame.setLine(5, buf);
      return;
    }

    if (activeNav.navState == NAV_ARRIVED) {
      frame.navIcon = MANEUVER_ARRIVE;
      frame.setLine(0, "ARRIVED!");
      frame.setHero("DONE", "");
      frame.setLine(2, activeNav.roadHint[0] ? activeNav.roadHint : "DESTINATION");
      frame.setLine(3, "ROUTE COMPLETE");
    } else if (activeNav.navState == NAV_OFF_ROUTE) {
      frame.setLine(0, "REROUTING...");
      frame.setHero("OFF-RT", "");
      frame.setLine(2, "RECALCULATING");
      frame.setLine(3, "CHECK ROAD");
    } else {
      bool autoWarn = (activeNav.routeFlags & NAV_FLAG_AUTO_WARNING) != 0;
      bool sharpCurve = (activeNav.routeFlags & NAV_FLAG_SHARP_CURVE) != 0;
      if (sharpCurve) frame.setLine(0, "CURVE! SLOW");
      else if (autoWarn) frame.setLine(0, "CAR-RT CHECK");
      else frame.setLine(0, maneuverShortLabel(activeNav.maneuver));

      char turnBuf[12];
      formatDistanceCompact(activeNav.turnDistanceM, turnBuf, sizeof(turnBuf));
      frame.setHero(turnBuf, "");
      frame.setLine(2, activeNav.roadHint[0] ? activeNav.roadHint : "FOLLOW ROUTE");

      char remBuf[12];
      formatDistanceCompact(activeNav.remainingDistanceM, remBuf, sizeof(remBuf));
      snprintf(buf, sizeof(buf), "REM %s %um", remBuf, (unsigned)activeNav.etaMinutes);
      frame.setLine(3, buf);
    }

    if (displaySpeedValid) {
      snprintf(buf, sizeof(buf), "%4.1fkm/h %s S:%d",
               hudSpeed, speedSource, satsUsed);
    } else {
      snprintf(buf, sizeof(buf), "SPD -- %s %s",
               gpsStateName(gpsSt), helmetBLE.isConnected() ? "BT4" : "---");
    }
    frame.setLine(5, buf);
    return;
  }

  if (ctrl.oledMode == OLED_CLOCK) {
    uint32_t localSeconds = 0;
    const bool fromGps = timeFresh();
    if (fromGps) {
      localSeconds = ((gps.time.hour() + 8) % 24) * 3600UL +
                     gps.time.minute() * 60UL + gps.time.second();
    }
    const bool fromApp = !fromGps && companionHud.timeAt(now, localSeconds);
    buildClockFrame(frame, fromGps || fromApp, (uint8_t)(localSeconds / 3600),
                    (uint8_t)((localSeconds / 60) % 60), fromApp);
    if (displaySpeedValid) {
      snprintf(buf, sizeof(buf), "%4.1f km/h %s", hudSpeed, speedSource);
      frame.setLine(5, buf);
    } else frame.setLine(5, "SPD -- km/h");
    return;
  }
  if (ctrl.oledMode == OLED_COURSE) {
    buildCourseFrame(frame, positionFresh() && courseFresh(), gps.course.deg(),
                     speedFresh(), gps.speed.kmph());
    return;
  }
  if (ctrl.oledMode == OLED_STATUS) {
    buildStatusFrame(frame, gpsStateName(gpsSt), satsUsed, validImu,
                     imuProc.isCalibrated(), ctrl.detectEnabled, ctrl.buzzerMuted, ledOnState);
    return;
  }

  // 5. 大字速度模式
  if (ctrl.oledMode == OLED_BIG_SPEED) {
    frame.mode = FRAME_BIG_SPEED;
    frame.flags |= (1u << 2);
    snprintf(buf, sizeof(buf), "%s SPD %s S:%d",
             ctrl.detectEnabled ? "ARM" : "PAU",
             speedSource, satsUsed);
    frame.setLine(0, buf);

    if (displaySpeedValid) snprintf(buf, sizeof(buf), "%4.1f", hudSpeed);
    else snprintf(buf, sizeof(buf), "--.-");
    frame.setHero(buf, "km/h");

    if (validImu) {
      snprintf(buf, sizeof(buf), "R%3.0f P%3.0f %s",
               lastImuSample.rollDeg, lastImuSample.pitchDeg,
               imuProc.isCalibrated() ? "CAL" : "RAW");
    } else {
      snprintf(buf, sizeof(buf), "IMU LOST");
    }
    frame.setLine(4, buf);

    snprintf(buf, sizeof(buf), "LED:%s %s T:%.0f",
             ledModeName(ctrl.ledMode), ctrl.buzzerMuted ? "MUTE" : "SND",
             ctrl.tiltThresholdDeg());
    frame.setLine(5, buf);
    return;
  }

  // 6. 標準 128x64 HUD 單頁（優化可讀性與獨立運作狀態提示）
  frame.mode = FRAME_HUD;
  const char *stTag = (fallAlarm.state == FallAlarm::PRE_TRIGGER)
                          ? "TILT!"
                          : (ctrl.detectEnabled ? "ARMED" : "PAUSE");
  const char *btTag = helmetBLE.isConnected() ? "BT4" : "IND";
  if (gpsSt == GPS_FIX) snprintf(buf, sizeof(buf), "%s %s FIX S:%d", stTag, btTag, satsUsed);
  else if (gpsSt == GPS_NO_FIX) snprintf(buf, sizeof(buf), "%s %s NOFIX V:%d", stTag, btTag, satsView);
  else snprintf(buf, sizeof(buf), "%s %s NO GPS", stTag, btTag);
  frame.setLine(0, buf);

  int snr = gpsFirstSnr(satsView);
  if (appSpeedValid) {
    snprintf(buf, sizeof(buf), "SPD %4.1f km/h APP", hudSpeed);
  } else if (helmetSpeedValid) {
    if (courseFresh()) snprintf(buf, sizeof(buf), "SPD %4.1fkm/h H:%03.0f", gps.speed.kmph(), gps.course.deg());
    else snprintf(buf, sizeof(buf), "SPD %4.1f km/h", gps.speed.kmph());
  } else if (gpsSt == GPS_NO_FIX) {
    if (snr >= 0) snprintf(buf, sizeof(buf), "RX OK U:%d V:%d S:%d", satsUsed, satsView, snr);
    else snprintf(buf, sizeof(buf), "GPS RX OK U:%d V:%d", satsUsed, satsView);
  } else {
    snprintf(buf, sizeof(buf), "GPS NO DATA (G14)");
  }
  frame.setLine(1, buf);

  if (positionFresh()) snprintf(buf, sizeof(buf), "LAT %.5f", gps.location.lat());
  else snprintf(buf, sizeof(buf), "LAT --");
  frame.setLine(2, buf);

  if (positionFresh()) snprintf(buf, sizeof(buf), "LON %.5f", gps.location.lng());
  else snprintf(buf, sizeof(buf), "LON --");
  frame.setLine(3, buf);

  if (validImu) {
    snprintf(buf, sizeof(buf), "R%3.0f P%3.0f %s T:%.0f",
             lastImuSample.rollDeg, lastImuSample.pitchDeg,
             imuProc.isCalibrated() ? "C" : "R",
             ctrl.tiltThresholdDeg());
  } else {
    snprintf(buf, sizeof(buf), "IMU LOST");
  }
  frame.setLine(4, buf);

  if (timeFresh()) {
    char tbuf[12];
    formatTwTime(tbuf, sizeof(tbuf));
    snprintf(buf, sizeof(buf), "TW %s %s", tbuf, ctrl.buzzerMuted ? "MUTE" : "V4");
  } else {
    uint32_t localSeconds = 0;
    if (companionHud.timeAt(now, localSeconds)) {
      snprintf(buf, sizeof(buf), "TW %02u:%02u APP",
               (unsigned)(localSeconds / 3600), (unsigned)((localSeconds / 60) % 60));
    } else {
      snprintf(buf, sizeof(buf), "LED:%s %s V4",
               ledModeName(ctrl.ledMode), ctrl.buzzerMuted ? "MUTE" : "SND");
    }
  }
  frame.setLine(5, buf);
}

void drawOledFrame(const OledFrame &frame) {
  if (!oledOK) return;

  if (frame.mode == FRAME_SLEEP) {
    if (!oledBlanked) {
      display.clearDisplay();
      display.display();
      oledBlanked = true;
    }
    return;
  }
  oledBlanked = false;

  display.clearDisplay();
  display.setTextWrap(false);
  display.setTextColor(SSD1306_WHITE);
  display.setTextSize(1);

  if (frame.mode == FRAME_COUNTDOWN || frame.mode == FRAME_ALARM || frame.mode == FRAME_CALIBRATING) {
    display.fillRect(0, 0, 128, 11, SSD1306_WHITE);
    display.setTextColor(SSD1306_BLACK);
    display.setCursor(4, 2);
    display.print(frame.lines[0]);

    display.setTextColor(SSD1306_WHITE);
    display.setCursor(4, 14);
    display.setTextSize(2);
    display.print(frame.heroText);
    if (frame.heroUnit[0]) {
      display.setTextSize(1);
      display.setCursor(82, 20);
      display.print(frame.heroUnit);
    }

    display.setTextSize(1);
    display.setCursor(0, 33); display.print(frame.lines[2]);
    display.setCursor(0, 44); display.print(frame.lines[3]);
    display.setCursor(0, 55); display.print(frame.lines[5]);
  } else if (frame.mode == FRAME_NAV_EXPIRED) {
    display.fillRect(0, 0, 128, 11, SSD1306_WHITE);
    display.setTextColor(SSD1306_BLACK);
    display.setCursor(4, 2);
    display.print(frame.lines[0]);

    display.setTextColor(SSD1306_WHITE);
    display.setCursor(0, 15); display.print(frame.lines[1]);
    display.setCursor(0, 28); display.print(frame.lines[2]);
    display.setCursor(0, 40); display.print(frame.lines[3]);
    display.drawFastHLine(0, 51, 128, SSD1306_WHITE);
    display.setCursor(0, 55); display.print(frame.lines[5]);
  } else if (frame.mode == FRAME_NAV) {
    drawNavArrowIcon(2, 4, frame.navIcon);
    display.drawFastVLine(40, 0, 50, SSD1306_WHITE);

    display.setCursor(44, 0);
    display.print(frame.lines[0]);

    display.setCursor(44, 12);
    display.setTextSize(2);
    display.print(frame.heroText);

    display.setTextSize(1);
    display.setCursor(44, 30);
    char shortRoad[15];
    strncpy(shortRoad, frame.lines[2], 14);
    shortRoad[14] = '\0';
    display.print(shortRoad);

    display.setCursor(44, 41);
    char shortRem[15];
    strncpy(shortRem, frame.lines[3], 14);
    shortRem[14] = '\0';
    display.print(shortRem);

    display.drawFastHLine(0, 52, 128, SSD1306_WHITE);
    display.setCursor(0, 55);
    display.print(frame.lines[5]);
  } else if (frame.mode == FRAME_BIG_SPEED ||
             frame.mode == FRAME_CLOCK || frame.mode == FRAME_COURSE) {
    display.setCursor(0, 0);
    display.print(frame.lines[0]);

    display.setCursor(0, 14);
    display.setTextSize(3);
    display.print(frame.heroText);

    display.setTextSize(1);
    display.setCursor(92, 27);
    display.print(frame.heroUnit);

    display.setCursor(0, 44);
    display.print(frame.lines[4]);
    display.setCursor(0, 55);
    display.print(frame.lines[5]);
  } else {
    const int yPos[6] = {0, 11, 22, 33, 44, 55};
    for (int i = 0; i < 6; ++i) {
      if (frame.lines[i][0] != '\0') {
        display.setCursor(0, yPos[i]);
        display.print(frame.lines[i]);
      }
    }
  }

  display.display();
}

// ==================== Arduino Setup & Loop ====================
void setup() {
  if (ENABLE_ALERT_OUTPUTS) {
    pinMode(LED_PIN, OUTPUT);
    pinMode(BUZZER_PIN, OUTPUT);
    digitalWrite(LED_PIN, LOW);
    digitalWrite(BUZZER_PIN, LOW);
  }
  pinMode(BUTTON_PIN, INPUT_PULLUP);
  buttonRaw = buttonStable = digitalRead(BUTTON_PIN);
  buttonChangedAt = millis();

  Serial.begin(115200);
  loadPersistentSettings();

  Wire.begin(SDA_PIN, SCL_PIN, 100000);
  Wire.setTimeOut(50);

  // 僅單向接收 NEO-6M GPS TX -> GPIO14
  gpsSerial.setRxBufferSize(512);
  gpsSerial.begin(9600, SERIAL_8N1, GPS_RX, -1);

  Wire.beginTransmission(OLED_ADDR);
  bool oledPresent = (Wire.endTransmission() == 0);
  oledOK = oledPresent && display.begin(SSD1306_SWITCHCAPVCC, OLED_ADDR, true, false);
  if (oledOK) applyOledContrast(ctrl.oledContrast);
  imuOK = initImu();

  char infoJson[256];
  snprintf(infoJson, sizeof(infoJson),
           "{\"fw\":\"%u.%u.%u\",\"proto\":%u,\"protoCompat\":\"2,3,4\","
           "\"board\":\"GOOUUU-ESP32-S3-CAM-V1.5\",\"oled\":\"128x%d\","
           "\"oledOk\":%d,\"imuOk\":%d,\"imuCal\":%d,\"batAdc\":%d,"
           "\"hwExp\":0,\"auth\":1,\"adaptive\":1,\"secure\":1,\"hudSample\":1,\"maxPeers\":2}",
           FW_VERSION_MAJOR, FW_VERSION_MINOR, FW_VERSION_PATCH,
           PROTO_VERSION_V4, OLED_HEIGHT,
           oledOK ? 1 : 0, imuOK ? 1 : 0, imuProc.isCalibrated() ? 1 : 0,
           HAS_BATTERY_ADC ? 1 : 0);
  helmetBLE.begin(infoJson);

  Serial.printf("Smart Helmet HUD BLE v%u.%u.%u ready (GOOUUU ESP32-S3-CAM V1.5)\n",
                FW_VERSION_MAJOR, FW_VERSION_MINOR, FW_VERSION_PATCH);
  Serial.println("Note: multi-condition anomaly assist only; NOT certified accident detection.");
  Serial.printf("OLED=%s | MPU6050=%s (cal=%d) | BLE=%s (%s) | HwExp=OFF\n",
                oledOK ? "OK" : "MISSING",
                imuOK ? "OK" : "MISSING",
                imuProc.isCalibrated() ? 1 : 0,
                helmetBLE.isReady() ? "OK" : "FAIL",
                BLE_DEVICE_NAME);
}

void loop() {
  uint32_t now = millis();

  // 1. 維護 BLE 連線與自動重啟廣播；斷線時立即作廢過期導航、重置防重放視窗並維持獨立安全監控
  helmetBLE.serviceConnection(now);
  bool navUpdated = false;
  if (navOwner.link.present() && !helmetBLE.remote(navOwner.link)) {
    triggerNavInvalidation(now, "BLE_DISCONNECTED");
    navUpdated = true;
  }

  // 2. 序列埠偵錯指令（保留原有指令 + V4 姿態校正指令 'c'）
  while (Serial.available()) {
    char c = (char)Serial.read();
    DecodedCommand sc;
    sc.protoVersion = PROTO_VERSION_V3;
    AckPayload dummyAck;
    if (c == 'n' || c == 'N') {
      nmeaStreamOn = !nmeaStreamOn;
      Serial.printf("RAW NMEA dump %s\n", nmeaStreamOn ? "ON" : "OFF");
    } else if (c == 't' || c == 'T') {
      sc.cmd = CMD_START_TEST;
      applyControlCommand(sc, now, "SERIAL", dummyAck, nullptr);
    } else if (c == 'x' || c == 'X') {
      sc.cmd = CMD_DISMISS;
      applyControlCommand(sc, now, "SERIAL", dummyAck, nullptr);
    } else if (c == 'r' || c == 'R') {
      sc.cmd = CMD_RESET_ARMED;
      applyControlCommand(sc, now, "SERIAL", dummyAck, nullptr);
    } else if (c == 'l' || c == 'L') {
      sc.cmd = CMD_SET_LED_MODE; sc.arg = (ctrl.ledMode + 1) % 3;
      applyControlCommand(sc, now, "SERIAL", dummyAck, nullptr);
    } else if (c == 'm' || c == 'M') {
      sc.cmd = CMD_SET_MUTE; sc.arg = ctrl.buzzerMuted ? 0 : 1;
      applyControlCommand(sc, now, "SERIAL", dummyAck, nullptr);
    } else if (c == 'o' || c == 'O') {
      sc.cmd = CMD_SET_OLED_MODE; sc.arg = nextOledMode(ctrl.oledMode);
      applyControlCommand(sc, now, "SERIAL", dummyAck, nullptr);
    } else if (c == 'c' || c == 'C') {
      sc.cmd = CMD_CALIBRATE_IMU;
      applyControlCommand(sc, now, "SERIAL", dummyAck, nullptr);
    }
  }

  // 3. 處理來自手機 App 的 BLE 控制指令並回傳 ACK
  QueuedCommand qCmd;
  bool anyCmdApplied = false;
  for (unsigned count = 0; count < 4 && helmetBLE.popCommand(qCmd); ++count) {
    RemoteLinkState *remote = helmetBLE.remote(qCmd.sender);
    if (!remote) continue;
    AckPayload ack;
    if (qCmd.decodeStatus != ACK_OK) {
      ack.ackSeq = qCmd.cmd.cmdSeq;
      ack.refPktType = PKT_COMMAND;
      ack.cmdCode = qCmd.cmd.cmd;
      ack.ackStatus = qCmd.decodeStatus;
      ack.deviceUptimeMs = now;
      helmetBLE.publishAck(ack, qCmd.sender);
      continue;
    }
    const uint32_t commandNow = millis();
    if (qCmd.cmd.protoVersion == PROTO_VERSION_V4 &&
        remote->receipts.find(qCmd.cmd, commandNow, ack)) {
      helmetBLE.publishAck(ack, qCmd.sender);
      continue;
    }
    if (applyControlCommand(qCmd.cmd, commandNow, "BLE", ack, remote)) {
      anyCmdApplied = true;
    }
    if (qCmd.cmd.protoVersion >= PROTO_VERSION_V4) {
      if (ack.ackStatus == ACK_OK) remote->receipts.record(qCmd.cmd, commandNow, ack);
      helmetBLE.publishAck(ack, qCmd.sender);
    }
  }

  // 4. 處理導航更新（含授權驗證、TTL 檢查與 ACK 回覆）
  QueuedNav qNav;
  for (size_t count = 0; count < HelmetBleServer::maxPeers && helmetBLE.popNavUpdate(qNav); ++count) {
    RemoteLinkState *remote = helmetBLE.remote(qNav.sender);
    if (!remote) continue;
    AckPayload navAck;
    navAck.ackSeq = qNav.nav.seq;
    navAck.refPktType = PKT_NAV;
    navAck.deviceUptimeMs = now;
    navAck.eventId = fallAlarm.activeEventId;
    navAck.ringSampleCount = (uint16_t)eventRing.size();

    if (qNav.decodeStatus != ACK_OK) {
      navAck.ackStatus = qNav.decodeStatus;
    } else if (qNav.nav.protoVersion >= PROTO_VERSION_V4 &&
               !remote->authorized(qNav.nav.authToken)) {
      navAck.ackStatus = ACK_REJECTED_UNAUTHORIZED;
    } else if (qNav.nav.protoVersion >= PROTO_VERSION_V4 &&
               ((uint32_t)(millis() - qNav.nav.receivedAtMs) > (uint32_t)qNav.nav.ttlMs ||
                !remote->navigation.checkAndAccept(qNav.nav.seq))) {
      navAck.ackStatus = ACK_REJECTED_EXPIRED;
    } else if (!navOwner.apply(qNav.sender, qNav.nav.navState)) {
      navAck.ackStatus = ACK_BUSY_OR_MUTED;
    } else {
      activeNav = qNav.nav;
      navExpiredBannerUntil = 0;
      navUpdated = true;
      navAck.ackStatus = ACK_OK;
    }

    if (qNav.nav.protoVersion >= PROTO_VERSION_V4) {
      helmetBLE.publishAck(navAck, qNav.sender);
    }
  }

  // 若導航 TTL 到期，立即轉入失效提示並清除殘留箭頭
  if (activeNav.navState != NAV_IDLE &&
      activeNav.navState != NAV_LINK_LOST_EXPIRED &&
      !isNavFresh(now)) {
    triggerNavInvalidation(now, "NAV_TTL_EXPIRED");
    navUpdated = true;
  }
  if (activeNav.navState == NAV_LINK_LOST_EXPIRED && !isNavExpiredBannerActive(now)) {
    activeNav = NavInstruction{};
    navExpiredBannerUntil = 0;
    navUpdated = true;
  }

  // 5. 實體按鈕 30ms 去彈跳（GPIO41 永遠維持獨立最高優先解除警報）
  bool sample = digitalRead(BUTTON_PIN), pressEdge = false;
  if (sample != buttonRaw) {
    buttonRaw = sample;
    buttonChangedAt = now;
  }
  if ((uint32_t)(now - buttonChangedAt) >= 30 && buttonStable != buttonRaw) {
    buttonStable = buttonRaw;
    pressEdge = (buttonStable == LOW);
    anyCmdApplied = true;
  }

  // 6. 非阻塞持續讀取 NEO-6M GPS UART
  while (gpsSerial.available()) {
    char c = (char)gpsSerial.read();
    gps.encode(c);
    ++gpsBytes;
    lastGpsByteAt = now;
    if (c == '\n') {
      nmeaBuf[nmeaLen] = '\0';
      if (nmeaLen > 0 && (nmeaStreamOn || nmeaDumpRemaining > 0)) {
        Serial.printf("NMEA: %s\n", nmeaBuf);
        if (nmeaDumpRemaining > 0) --nmeaDumpRemaining;
      }
      nmeaLen = 0;
    } else if (c != '\r' && nmeaLen + 1 < sizeof(nmeaBuf)) {
      nmeaBuf[nmeaLen++] = c;
    }
  }
  if (positionFresh()) {
    hasLastFix = true;
    lastLat = gps.location.lat();
    lastLon = gps.location.lng();
    lastFixAt = now;
  }

  // 7. 以 20Hz (50ms) 更新 MPU6050 六軸互補濾波（離線每 1.5s 自動重試）
  bool justCalibrated = false;
  if ((uint32_t)(now - lastImuTry) >= (imuOK ? 50 : 1500)) {
    uint32_t dtMs = (lastImuTry == 0) ? 50 : (uint32_t)(now - lastImuTry);
    lastImuTry = now;
    if (!imuOK) imuOK = initImu();
    if (imuOK && readImu6Axis(now, dtMs / 1000.0f, justCalibrated)) {
      lastImuOK = now;
      haveImu = true;
      // 在 100ms 環形緩衝視窗內保留合加速度峰值樣本，避免 20Hz -> 10Hz 漏記短暫衝擊
      if (!hasWindowPeak || lastImuSample.accMagG >= windowPeakSample.accMagG) {
        windowPeakSample = lastImuSample;
        hasWindowPeak = true;
      }
      if (justCalibrated) {
        saveCalibrationToNvs();
        refreshDeviceInfoJson();
        anyCmdApplied = true;
        Serial.printf("IMU calibrated: rollOff=%.1f pitchOff=%.1f\n",
                      imuProc.getRollOffsetDeg(), imuProc.getPitchOffsetDeg());
      }
    } else {
      imuOK = false;
      haveImu = false;
    }
  }

  // 熱復原 OLED
  if (!oledOK && (uint32_t)(now - lastOledTry) >= 2000) {
    lastOledTry = now;
    Wire.beginTransmission(OLED_ADDR);
    if (Wire.endTransmission() == 0) {
      oledOK = display.begin(SSD1306_SWITCHCAPVCC, OLED_ADDR, true, false);
      if (oledOK) {
        hasLocalFrame = false;
        applyOledContrast(ctrl.oledContrast);
        refreshDeviceInfoJson();
      }
    }
  }

  // 8. 多條件異常事件安全狀態機（完全獨立於手機連線運作）
  bool validImu = imuFresh(now);
  float threshold = ctrl.tiltThresholdDeg();
  bool tilted = validImu &&
                (fabsf(lastImuSample.rollDeg) >= threshold ||
                 fabsf(lastImuSample.pitchDeg) >= threshold);
  bool upright = validImu &&
                 fabsf(lastImuSample.rollDeg) < RECOVERY_TILT_DEG &&
                 fabsf(lastImuSample.pitchDeg) < RECOVERY_TILT_DEG;

  FallAlarm::MultiConditionInput mIn;
  mIn.imuValid = validImu;
  mIn.tilted = tilted;
  mIn.upright = upright;
  mIn.impactDetected = validImu && lastImuSample.impactDetected;
  mIn.freefallDetected = validImu && lastImuSample.freefallDetected;
  mIn.stationary = validImu && lastImuSample.stationary;
  mIn.speedValid = speedFresh();
  mIn.speedKmh = mIn.speedValid ? (float)gps.speed.kmph() : 0.0f;
  mIn.pressEdge = pressEdge;
  mIn.released = (buttonStable == HIGH);
  mIn.detectEnabled = ctrl.detectEnabled && !imuProc.isCalibrating();

  FallAlarm::State previous = fallAlarm.state;
  fallAlarm.updateMulti(now, mIn);
  bool stateChanged = (previous != fallAlarm.state);
  if (pressEdge && canCycleOledOnPress(previous, fallAlarm.state,
                                      imuProc.isCalibrating(),
                                      isNavFresh(now) || isNavExpiredBannerActive(now))) {
    ctrl.oledMode = nextOledMode(ctrl.oledMode);
  }

  if (stateChanged) {
    Serial.printf("EVENT %s -> %s at %lu ms (id=%lu, reasons=0x%02X)\n",
                  FallAlarm::nameOf(previous), fallAlarm.name(),
                  (unsigned long)now, (unsigned long)fallAlarm.activeEventId,
                  (unsigned)fallAlarm.activeReasonMask);

    if (fallAlarm.state == FallAlarm::COUNTDOWN) {
      eventRing.triggerEventCapture(fallAlarm.activeEventId);
    } else if (fallAlarm.state == FallAlarm::ARMED) {
      eventRing.releaseFreeze();
    }

  }

  // 9. 以 10Hz 寫入事件前後環形緩衝區（15 秒歷史快照，採用 100ms 視窗峰值樣本）
  if ((uint32_t)(now - lastRingSampleAt) >= 100) {
    lastRingSampleAt = now;
    const ImuSample &recSample = hasWindowPeak ? windowPeakSample : lastImuSample;
    EventBufferSample bs;
    bs.uptimeMs = now;
    bs.axMilliG = (int16_t)lroundf(recSample.axG * 1000.0f);
    bs.ayMilliG = (int16_t)lroundf(recSample.ayG * 1000.0f);
    bs.azMilliG = (int16_t)lroundf(recSample.azG * 1000.0f);
    bs.rollTenths = (int16_t)lroundf(recSample.rollDeg * 10.0f);
    bs.pitchTenths = (int16_t)lroundf(recSample.pitchDeg * 10.0f);
    bs.speedTenths = speedFresh() ? (uint16_t)lround(gps.speed.kmph() * 10.0) : 0;
    bs.alarmState = (uint8_t)fallAlarm.state;
    bs.flags = (validImu ? 1 : 0) |
               (speedFresh() ? 2 : 0) |
               (recSample.impactDetected ? 4 : 0) |
               (recSample.stationary ? 8 : 0);
    eventRing.push(bs);
    hasWindowPeak = false;
  }

  // 10. 驅動實體 LED (GPIO21) 與有源蜂鳴器 (GPIO47)
  uint32_t stateElapsed = (uint32_t)(now - fallAlarm.stateAt);
  bool autoLed = (fallAlarm.state == FallAlarm::COUNTDOWN) ? ((stateElapsed % 1000) < 500)
               : (fallAlarm.state == FallAlarm::ALARM && (stateElapsed % 250) < 125);
  bool ledTestActive = (ctrl.ledTestUntil != 0) && ((int32_t)(ctrl.ledTestUntil - now) > 0);
  if (!ledTestActive) ctrl.ledTestUntil = 0;

  bool led = ledTestActive ? ((now % 200) < 100)
           : (ctrl.ledMode == LED_FORCE_ON) ? true
           : (ctrl.ledMode == LED_FORCE_OFF) ? false
           : autoLed;

  bool beepActive = (ctrl.beepUntil != 0) && ((int32_t)(ctrl.beepUntil - now) > 0);
  if (!beepActive) ctrl.beepUntil = 0;
  bool sound = !ctrl.buzzerMuted && (fallAlarm.state == FallAlarm::ALARM || beepActive);

  if (ENABLE_ALERT_OUTPUTS) {
    digitalWrite(LED_PIN, led ? HIGH : LOW);
    if (BUZZER_ACTIVE) {
      digitalWrite(BUZZER_PIN, sound ? HIGH : LOW);
    } else if (sound != buzzerOn) {
      if (sound) tone(BUZZER_PIN, 2000);
      else noTone(BUZZER_PIN);
    }
    buzzerOn = sound;
    ledOnState = led;
  }

  if (stateChanged) {
    // 狀態變更事件透過 ACK/Event Characteristic 主動推送（附事件 ID）
    AckPayload evtNotify;
    evtNotify.ackSeq = 0;
    evtNotify.refPktType = PKT_ACK;
    evtNotify.cmdCode = (uint8_t)fallAlarm.state;
    evtNotify.ackStatus = ACK_EVENT_RECORDED;
    evtNotify.reasonCode = fallAlarm.activeReasonMask;
    evtNotify.deviceUptimeMs = now;
    evtNotify.eventId = fallAlarm.activeEventId;
    evtNotify.ringSampleCount = (uint16_t)eventRing.size();
    helmetBLE.publishAck(evtNotify);
  }

  // 11. 單一資料來源 OLED 更新 + BLE OLED Mirror v4 同步
  GpsState gpsSt = currentGpsState(now);
  int satsUsed = gpsSatsUsed();
  int satsView = gpsSatsInView();
  int snr = gpsFirstSnr(satsView);

  if ((uint32_t)(now - lastDisplay) >= 150 || stateChanged || anyCmdApplied || navUpdated) {
    lastDisplay = now;
    buildOledFrame(now, validImu, gpsSt, satsUsed, satsView, currentOledFrame);
    if (oledOK && (!hasLocalFrame || !currentOledFrame.contentEquals(lastLocalFrame))) {
      drawOledFrame(currentOledFrame);
      lastLocalFrame = currentOledFrame;
      hasLocalFrame = true;
    }
  }

  // 12. 5~10 Hz BLE Telemetry v4 推送（含 TTL、事件 ID、授權旗標、HDOP、校正偏移與衝擊峰值）
  TelemetryInput tIn;
  tIn.uptimeMs = now;
  tIn.gpsFix = positionFresh();
  tIn.gpsSpeedValid = speedFresh();
  tIn.imuValid = validImu;
  tIn.gpsReceiving = gpsReceiving(now);
  tIn.detectEnabled = ctrl.detectEnabled;
  tIn.buzzerMuted = ctrl.buzzerMuted;
  tIn.ledOn = ledOnState;
  tIn.buzzerOn = buzzerOn;
  tIn.buttonPressed = (buttonStable == LOW);
  tIn.oledOk = oledOK;
  tIn.navActive = isNavFresh(now);
  tIn.batterySensorPresent = HAS_BATTERY_ADC;
  tIn.gpsAltValid = altitudeFresh();
  tIn.gpsCourseValid = courseFresh();
  tIn.gpsTimeValid = timeFresh();
  tIn.hasLastFix = hasLastFix;

  tIn.alarmState = (uint8_t)fallAlarm.state;
  tIn.secondsLeft = (uint8_t)fallAlarm.secondsLeft(now);
  tIn.speedKmh = tIn.gpsSpeedValid ? gps.speed.kmph() : 0.0;
  tIn.lat = tIn.gpsFix ? gps.location.lat() : (hasLastFix ? lastLat : 0.0);
  tIn.lon = tIn.gpsFix ? gps.location.lng() : (hasLastFix ? lastLon : 0.0);
  tIn.altMeters = tIn.gpsAltValid ? gps.altitude.meters() : 0.0;
  tIn.courseDeg = tIn.gpsCourseValid ? gps.course.deg() : 0.0;
  tIn.axG = lastImuSample.axG;
  tIn.ayG = lastImuSample.ayG;
  tIn.azG = lastImuSample.azG;
  tIn.rollDeg = lastImuSample.rollDeg;
  tIn.pitchDeg = lastImuSample.pitchDeg;
  tIn.satsUsed = (uint8_t)(satsUsed < 0 ? 0 : (satsUsed > 255 ? 255 : satsUsed));
  tIn.satsView = (uint8_t)(satsView < 0 ? 0 : (satsView > 255 ? 255 : satsView));
  tIn.firstSnr = (snr >= 0 && snr <= 99) ? (uint8_t)snr : 255;
  tIn.ledMode = ctrl.ledMode;
  tIn.oledMode = ctrl.oledMode;
  tIn.tiltLevel = ctrl.tiltLevel;
  tIn.oledContrast = ctrl.oledContrast;
  tIn.batteryPercent = 255;
  tIn.gpsBytes = gpsBytes;
  tIn.gpsChecksumOk = (uint16_t)(gps.passedChecksum() & 0xFFFF);
  tIn.gpsChecksumFail = (uint16_t)(gps.failedChecksum() & 0xFFFF);
  if (tIn.gpsTimeValid) {
    tIn.twHour = (uint8_t)((gps.time.hour() + 8) % 24);
    tIn.twMin = (uint8_t)gps.time.minute();
    tIn.twSec = (uint8_t)gps.time.second();
  }
  tIn.navState = isNavExpiredBannerActive(now)
                     ? NAV_LINK_LOST_EXPIRED
                     : (tIn.navActive ? activeNav.navState : NAV_IDLE);
  tIn.navManeuver = tIn.navActive ? activeNav.maneuver : MANEUVER_NONE;
  tIn.fwMajor = FW_VERSION_MAJOR;
  tIn.fwMinor = FW_VERSION_MINOR;

  // V4 擴充欄位
  tIn.activeEventId = fallAlarm.activeEventId;
  uint16_t v4f = V4_FLAG_EXTENDED_OLED;
  if (imuProc.isCalibrated()) v4f |= V4_FLAG_IMU_CALIBRATED;
  if (validImu && lastImuSample.impactDetected) v4f |= V4_FLAG_IMPACT_DETECTED;
  if (validImu && lastImuSample.freefallDetected) v4f |= V4_FLAG_FREEFALL;
  if (validImu && lastImuSample.stationary) v4f |= V4_FLAG_STATIONARY;
  if ((fallAlarm.activeReasonMask & FallAlarm::REASON_SPEED_DROP) != 0) v4f |= V4_FLAG_SPEED_DROP;
  if (isNavExpiredBannerActive(now)) v4f |= V4_FLAG_NAV_EXPIRED;
  if (eventRing.isFrozen()) v4f |= V4_FLAG_RING_FROZEN;
  tIn.v4Flags = v4f;
  tIn.peakImpactG = imuProc.getRecentPeakImpactG();
  tIn.gpsHdopValid = hdopFresh();
  tIn.gpsHdop = tIn.gpsHdopValid ? (float)gps.hdop.hdop() : 99.9f;
  tIn.calRollOffsetDeg = imuProc.getRollOffsetDeg();
  tIn.calPitchOffsetDeg = imuProc.getPitchOffsetDeg();

  helmetBLE.publishTelemetry(now, tIn,
                             stateChanged || anyCmdApplied || navUpdated);
  helmetBLE.publishOledFrame(now, currentOledFrame, false);
  helmetBLE.serviceTransfers(now);

  // 13. 每秒序列埠診斷紀錄
  if ((uint32_t)(now - lastLog) >= 1000) {
    lastLog = now;
    Serial.printf("V4 GPS=%s U=%d V=%d HDOP=%.1f ",
                  gpsStateName(gpsSt), satsUsed, satsView,
                  tIn.gpsHdopValid ? tIn.gpsHdop : -1.0f);
    if (tIn.gpsFix) Serial.printf("spd=%.1f ", tIn.speedKmh);
    if (validImu) {
      Serial.printf("R=%.1f P=%.1f pk=%.2fg cal=%d ",
                    lastImuSample.rollDeg, lastImuSample.pitchDeg,
                    tIn.peakImpactG, imuProc.isCalibrated() ? 1 : 0);
    }
    Serial.printf("ble=%s auth=%d st=%s(%us,id=%lu) ring=%u(frz=%d)\n",
                  helmetBLE.isConnected() ? "CONN" : "ADV",
                  helmetBLE.anyAuthorized() ? 1 : 0,
                  fallAlarm.name(), (unsigned)tIn.secondsLeft,
                  (unsigned long)fallAlarm.activeEventId,
                  (unsigned)eventRing.size(),
                  eventRing.isFrozen() ? 1 : 0);
  }
}
