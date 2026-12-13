#pragma once
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <math.h>

// ==================== 智慧安全帽 BLE v4 雙向通訊協定 ====================
// 設計原則：
// 1. 保留現有 v2/v3 Service 與 Characteristics UUID (f65015a0..a5)，新增 Command ACK & Event (f65015a6)。
// 2. 100% 向下相容 v2 (2B 指令) 與 v3 (6B 指令 / 38B 導航 / 60B 遙測 / 156B OLED) 裝置與舊版 App。
// 3. V4 全面強化可靠性與安全性：
//    - 封包序號 (seq / cmdSeq)
//    - 裝置與手機時間戳 (uptimeMs / issuedAtMs)
//    - 資料有效期限 (ttlMs) 與過期自動拒收
//    - 32-bit 裝置授權 Token (authToken) 與配對握手
//    - 指令與導航執行回饋 (PKT_ACK, 24B + CRC-16)
//    - 唯一事件識別碼 (eventId) 供斷線重連事件去重與環形緩衝區關聯

namespace HelmetProto {

constexpr uint8_t PROTO_VERSION_V2 = 2;
constexpr uint8_t PROTO_VERSION_V3 = 3;
constexpr uint8_t PROTO_VERSION_V4 = 4;
constexpr uint8_t PROTO_VERSION    = PROTO_VERSION_V4;
constexpr uint8_t CHUNK_MAGIC      = 0xF3;

constexpr uint8_t PKT_TELEMETRY = 0x01;
constexpr uint8_t PKT_COMMAND   = 0x02;
constexpr uint8_t PKT_NAV       = 0x03;
constexpr uint8_t PKT_OLED      = 0x04;
constexpr uint8_t PKT_ACK       = 0x05;
constexpr uint8_t PKT_HUD_SAMPLE = 0x06;
constexpr size_t HUD_SAMPLE_SIZE = 20; // ATT MTU 23 的單次寫入上限
constexpr uint16_t HUD_SPEED_UNAVAILABLE = 0x7FFF;
constexpr uint16_t HUD_MAX_SPEED_TENTHS = 2600;

constexpr size_t TELEMETRY_V3_SIZE = 60;
constexpr size_t TELEMETRY_V4_SIZE = 76;
constexpr size_t COMMAND_V3_SIZE   = 6;
constexpr size_t COMMAND_V4_SIZE   = 18;
constexpr size_t NAV_V3_SIZE       = 38;
constexpr size_t NAV_V4_SIZE       = 50;
constexpr size_t OLED_V3_SIZE      = 156;
constexpr size_t OLED_V4_SIZE      = 164;
constexpr size_t ACK_V4_SIZE       = 24;

constexpr size_t OLED_LINE_COUNT   = 6;
constexpr size_t OLED_LINE_COLS    = 21;

enum LedMode : uint8_t {
  LED_AUTO      = 0,
  LED_FORCE_ON  = 1,
  LED_FORCE_OFF = 2
};

enum OledMode : uint8_t {
  OLED_HUD       = 0,
  OLED_BIG_SPEED = 1,
  OLED_NAV       = 2,
  OLED_SLEEP     = 3,
  OLED_CLOCK     = 4,
  OLED_COURSE    = 5,
  OLED_STATUS    = 6
};

inline uint8_t nextOledMode(uint8_t mode) {
  switch (mode) {
    case OLED_HUD: return OLED_BIG_SPEED;
    case OLED_BIG_SPEED: return OLED_NAV;
    case OLED_NAV: return OLED_CLOCK;
    case OLED_CLOCK: return OLED_COURSE;
    case OLED_COURSE: return OLED_STATUS;
    case OLED_STATUS: return OLED_SLEEP;
    default: return OLED_HUD;
  }
}

enum OledFrameMode : uint8_t {
  FRAME_HUD           = 0,
  FRAME_BIG_SPEED     = 1,
  FRAME_NAV           = 2,
  FRAME_SLEEP         = 3,
  FRAME_COUNTDOWN     = 4,
  FRAME_ALARM         = 5,
  FRAME_WAIT_RECOVERY = 6,
  FRAME_CALIBRATING   = 7, // V4：MPU6050 姿態零點校正畫面
  FRAME_NAV_EXPIRED   = 8, // V4：BLE 斷線或導航 TTL 過期提示畫面
  FRAME_CLOCK         = 9,
  FRAME_COURSE        = 10,
  FRAME_STATUS        = 11
};

enum NavState : uint8_t {
  NAV_IDLE              = 0,
  NAV_NAVIGATING        = 1,
  NAV_OFF_ROUTE         = 2,
  NAV_ARRIVED           = 3,
  NAV_LINK_LOST_EXPIRED = 4 // V4：BLE 斷線或導航資料逾時失效
};

enum NavManeuver : uint8_t {
  MANEUVER_NONE         = 0,
  MANEUVER_STRAIGHT     = 1,
  MANEUVER_LEFT         = 2,
  MANEUVER_RIGHT        = 3,
  MANEUVER_SLIGHT_LEFT  = 4,
  MANEUVER_SLIGHT_RIGHT = 5,
  MANEUVER_UTURN        = 6,
  MANEUVER_ARRIVE       = 7
};

enum BleCmdCode : uint8_t {
  CMD_DISMISS             = 0x01, // 解除／靜音倒數或警報（緊急安全指令，無需等待授權即可執行）
  CMD_START_TEST          = 0x02, // 啟動 15 秒測試倒數
  CMD_RESET_ARMED         = 0x03, // 強制重置回待命
  CMD_SET_DETECT          = 0x04, // arg: 0=暫停偵測, 1=啟用
  CMD_SET_LED_MODE        = 0x05, // arg: 0=自動, 1=常亮, 2=關閉
  CMD_SET_MUTE            = 0x06, // arg: 0=正常, 1=靜音
  CMD_BEEP_TEST           = 0x07, // arg: 持續時間 (10ms 單位，0 預設 25 = 250ms)
  CMD_SET_OLED_MODE       = 0x08, // arg: OledMode
  CMD_SET_TILT_DEG        = 0x09, // arg: 45/60/75 或 0/1/2
  CMD_SET_OLED_BRIGHTNESS = 0x0A, // arg: 0..255 SSD1306 對比度亮度
  CMD_LED_TEST            = 0x0B, // arg: 持續時間 (100ms 單位，0 預設 10 = 1s)
  CMD_SET_TELEMETRY_HZ    = 0x0C, // arg: 1..10 Hz（預設 8 Hz）
  CMD_NAV_CLEAR           = 0x0D, // 清除導航顯示
  CMD_REQUEST_SYNC        = 0x0E, // 立即強制推送遙測與 OLED 鏡像
  // V4 新增控制指令
  CMD_CALIBRATE_IMU       = 0x0F, // 啟動 MPU6050 靜止零點校正
  CMD_AUTH_HANDSHAKE      = 0x10, // 裝置授權配對握手（arg=0 請求核發/確認 Token）
  CMD_CLEAR_CALIBRATION   = 0x11, // 清除 MPU6050 校正偏移
  CMD_QUERY_EVENT_BUF     = 0x12, // 查詢事件環形緩衝區摘要並回報 ACK
  CMD_SET_LINK_POLICY     = 0x13,
  CMD_SYNC_HUD            = 0x14
};

enum AckStatus : uint8_t {
  ACK_OK                    = 0,
  ACK_REJECTED_BAD_CRC      = 1,
  ACK_REJECTED_EXPIRED      = 2,
  ACK_REJECTED_UNAUTHORIZED = 3,
  ACK_REJECTED_INVALID_ARG  = 4,
  ACK_BUSY_OR_MUTED         = 5,
  ACK_EVENT_RECORDED        = 6
};

// V4 遙測延伸旗標位元（v4Flags）
constexpr uint16_t V4_FLAG_AUTH_VALID       = 1u << 0;
constexpr uint16_t V4_FLAG_IMU_CALIBRATED   = 1u << 1;
constexpr uint16_t V4_FLAG_IMPACT_DETECTED  = 1u << 2;
constexpr uint16_t V4_FLAG_FREEFALL         = 1u << 3;
constexpr uint16_t V4_FLAG_STATIONARY       = 1u << 4;
constexpr uint16_t V4_FLAG_SPEED_DROP       = 1u << 5;
constexpr uint16_t V4_FLAG_NAV_EXPIRED      = 1u << 6;
constexpr uint16_t V4_FLAG_RING_FROZEN      = 1u << 7;
constexpr uint16_t V4_FLAG_HW_EXPANSION_ON  = 1u << 8;
constexpr uint16_t V4_FLAG_EXTENDED_OLED    = 1u << 9;
constexpr uint8_t V4_OLED_MODE_SHIFT = 10;
constexpr uint16_t V4_OLED_MODE_MASK = 0x07u << V4_OLED_MODE_SHIFT;

// V4 導航旗標位元（routeFlags）
constexpr uint16_t NAV_FLAG_TWO_WHEELER     = 1u << 0;
constexpr uint16_t NAV_FLAG_AUTO_WARNING    = 1u << 1;
constexpr uint16_t NAV_FLAG_OFFLINE_DEGRADE = 1u << 2;
constexpr uint16_t NAV_FLAG_SHARP_CURVE     = 1u << 3;
constexpr uint16_t NAV_FLAG_DEMO            = 1u << 4;

// CRC-16/CCITT-FALSE (多項式 0x1021，初值 0xFFFF)
inline uint16_t crc16Ccitt(const uint8_t *data, size_t len) {
  uint16_t crc = 0xFFFF;
  for (size_t i = 0; i < len; ++i) {
    crc ^= (uint16_t)data[i] << 8;
    for (int b = 0; b < 8; ++b) {
      if (crc & 0x8000) crc = (uint16_t)((crc << 1) ^ 0x1021);
      else crc <<= 1;
    }
  }
  return crc;
}

inline void writeU16LE(uint8_t *dst, uint16_t v) {
  dst[0] = (uint8_t)(v & 0xFF);
  dst[1] = (uint8_t)((v >> 8) & 0xFF);
}

inline void writeU32LE(uint8_t *dst, uint32_t v) {
  dst[0] = (uint8_t)(v & 0xFF);
  dst[1] = (uint8_t)((v >> 8) & 0xFF);
  dst[2] = (uint8_t)((v >> 16) & 0xFF);
  dst[3] = (uint8_t)((v >> 24) & 0xFF);
}

inline uint16_t readU16LE(const uint8_t *src) {
  return (uint16_t)src[0] | ((uint16_t)src[1] << 8);
}

inline uint32_t readU32LE(const uint8_t *src) {
  return (uint32_t)src[0]
       | ((uint32_t)src[1] << 8)
       | ((uint32_t)src[2] << 16)
       | ((uint32_t)src[3] << 24);
}

// ==================== 遙測輸入與編碼 (V4 + V3 相容) ====================
struct TelemetryInput {
  uint16_t seq = 0;
  uint32_t uptimeMs = 0;
  bool gpsFix = false;
  bool gpsSpeedValid = false;
  bool imuValid = false;
  bool gpsReceiving = false;
  bool detectEnabled = true;
  bool buzzerMuted = false;
  bool ledOn = false;
  bool buzzerOn = false;
  bool buttonPressed = false;
  bool oledOk = false;
  bool navActive = false;
  bool batterySensorPresent = false;
  bool gpsAltValid = false;
  bool gpsCourseValid = false;
  bool gpsTimeValid = false;
  bool hasLastFix = false;

  uint8_t alarmState = 0;
  uint8_t secondsLeft = 0;
  double speedKmh = 0.0;
  double lat = 0.0;
  double lon = 0.0;
  double altMeters = 0.0;
  double courseDeg = 0.0;
  float axG = 0.0f;
  float ayG = 0.0f;
  float azG = 0.0f;
  float rollDeg = 0.0f;
  float pitchDeg = 0.0f;
  uint8_t satsUsed = 0;
  uint8_t satsView = 0;
  uint8_t firstSnr = 255;
  uint8_t ledMode = LED_AUTO;
  uint8_t oledMode = OLED_HUD;
  uint8_t tiltLevel = 1;
  uint8_t telemetryHz = 8;
  uint8_t oledContrast = 207;
  uint8_t batteryPercent = 255; // 255 表示無電量感測硬體
  uint32_t gpsBytes = 0;
  uint16_t gpsChecksumOk = 0;
  uint16_t gpsChecksumFail = 0;
  uint8_t twHour = 255;
  uint8_t twMin = 255;
  uint8_t twSec = 255;
  uint8_t navState = NAV_IDLE;
  uint8_t navManeuver = MANEUVER_NONE;
  uint8_t fwMajor = 4;
  uint8_t fwMinor = 0;

  // V4 擴充欄位
  uint16_t ttlMs = 2500;
  uint32_t activeEventId = 0;
  uint16_t v4Flags = 0;
  float peakImpactG = 1.0f;
  bool gpsHdopValid = false;
  float gpsHdop = 99.9f;
  float calRollOffsetDeg = 0.0f;
  float calPitchOffsetDeg = 0.0f;
};

inline void fillTelemetryCommonBody(const TelemetryInput &in, uint8_t protoVer, uint8_t *out) {
  out[0] = protoVer;
  out[1] = PKT_TELEMETRY;
  writeU16LE(out + 2, in.seq);
  writeU32LE(out + 4, in.uptimeMs);

  uint16_t flags = 0;
  if (in.gpsFix)               flags |= (1u << 0);
  if (in.gpsSpeedValid)        flags |= (1u << 1);
  if (in.imuValid)             flags |= (1u << 2);
  if (in.gpsReceiving)         flags |= (1u << 3);
  if (in.detectEnabled)        flags |= (1u << 4);
  if (in.buzzerMuted)          flags |= (1u << 5);
  if (in.ledOn)                flags |= (1u << 6);
  if (in.buzzerOn)             flags |= (1u << 7);
  if (in.buttonPressed)        flags |= (1u << 8);
  if (in.oledOk)               flags |= (1u << 9);
  if (in.navActive)            flags |= (1u << 10);
  if (in.batterySensorPresent) flags |= (1u << 11);
  if (in.gpsAltValid)          flags |= (1u << 12);
  if (in.gpsCourseValid)       flags |= (1u << 13);
  if (in.gpsTimeValid)         flags |= (1u << 14);
  if (in.hasLastFix)           flags |= (1u << 15);
  writeU16LE(out + 8, flags);

  out[10] = in.alarmState;
  out[11] = in.secondsLeft;

  if (in.gpsSpeedValid) {
    double clamped = in.speedKmh < 0.0 ? 0.0 : (in.speedKmh > 6553.5 ? 6553.5 : in.speedKmh);
    writeU16LE(out + 12, (uint16_t)lround(clamped * 10.0));
  }
  if (in.gpsFix || in.hasLastFix) {
    writeU32LE(out + 14, (uint32_t)(int32_t)lround(in.lat * 1000000.0));
    writeU32LE(out + 18, (uint32_t)(int32_t)lround(in.lon * 1000000.0));
  }
  if (in.gpsAltValid) {
    double clampedAlt = in.altMeters < -3276.0 ? -3276.0 : (in.altMeters > 3276.0 ? 3276.0 : in.altMeters);
    writeU16LE(out + 22, (uint16_t)(int16_t)lround(clampedAlt * 10.0));
  }
  if (in.gpsCourseValid) {
    double clampedC = in.courseDeg < 0.0 ? 0.0 : (in.courseDeg > 360.0 ? 360.0 : in.courseDeg);
    writeU16LE(out + 24, (uint16_t)lround(clampedC * 10.0));
  }
  if (in.imuValid) {
    auto clampG = [](float g) -> int16_t {
      float c = g < -16.0f ? -16.0f : (g > 16.0f ? 16.0f : g);
      return (int16_t)lroundf(c * 1000.0f);
    };
    writeU16LE(out + 26, (uint16_t)clampG(in.axG));
    writeU16LE(out + 28, (uint16_t)clampG(in.ayG));
    writeU16LE(out + 30, (uint16_t)clampG(in.azG));
    float cRoll = in.rollDeg < -180.0f ? -180.0f : (in.rollDeg > 180.0f ? 180.0f : in.rollDeg);
    float cPitch = in.pitchDeg < -90.0f ? -90.0f : (in.pitchDeg > 90.0f ? 90.0f : in.pitchDeg);
    writeU16LE(out + 32, (uint16_t)(int16_t)lroundf(cRoll * 10.0f));
    writeU16LE(out + 34, (uint16_t)(int16_t)lroundf(cPitch * 10.0f));
  }

  out[36] = in.satsUsed;
  out[37] = in.satsView;
  out[38] = in.firstSnr;
  uint8_t hzPreset = in.telemetryHz <= 5 ? 0 : (in.telemetryHz <= 8 ? 1 : 2);
  // 舊版 App 僅讀取兩位元，新模式以通用 HUD 表示。
  uint8_t legacyOledMode = in.oledMode <= OLED_SLEEP ? in.oledMode : (uint8_t)OLED_HUD;
  out[39] = (uint8_t)((in.ledMode & 0x03)
                    | (legacyOledMode << 2)
                    | ((in.tiltLevel & 0x03) << 4)
                    | ((hzPreset & 0x03) << 6));
  out[40] = in.oledContrast;
  out[41] = in.batterySensorPresent ? in.batteryPercent : 255;
  writeU32LE(out + 42, in.gpsBytes);
  writeU16LE(out + 46, in.gpsChecksumOk);
  writeU16LE(out + 48, in.gpsChecksumFail);
  out[50] = in.gpsTimeValid ? in.twHour : 255;
  out[51] = in.gpsTimeValid ? in.twMin  : 255;
  out[52] = in.gpsTimeValid ? in.twSec  : 255;
  out[53] = in.navState;
  out[54] = in.navManeuver;
  out[55] = in.telemetryHz;
  out[56] = in.fwMajor;
  out[57] = in.fwMinor;
}

inline void encodeTelemetryV3(const TelemetryInput &in, uint8_t out[TELEMETRY_V3_SIZE]) {
  memset(out, 0, TELEMETRY_V3_SIZE);
  fillTelemetryCommonBody(in, PROTO_VERSION_V3, out);
  uint16_t crc = crc16Ccitt(out, TELEMETRY_V3_SIZE - 2);
  writeU16LE(out + 58, crc);
}

inline void encodeTelemetryV4(const TelemetryInput &in, uint8_t out[TELEMETRY_V4_SIZE]) {
  memset(out, 0, TELEMETRY_V4_SIZE);
  fillTelemetryCommonBody(in, PROTO_VERSION_V4, out);
  writeU16LE(out + 58, in.ttlMs);
  writeU32LE(out + 60, in.activeEventId);
  uint16_t v4Flags = in.v4Flags;
  if (v4Flags & V4_FLAG_EXTENDED_OLED) {
    const uint8_t mode = in.oledMode <= OLED_STATUS ? in.oledMode : (uint8_t)OLED_HUD;
    v4Flags = (v4Flags & ~V4_OLED_MODE_MASK) | ((uint16_t)mode << V4_OLED_MODE_SHIFT);
  }
  writeU16LE(out + 64, v4Flags);

  float clampedPeak = in.peakImpactG < 0.0f ? 0.0f : (in.peakImpactG > 65.0f ? 65.0f : in.peakImpactG);
  writeU16LE(out + 66, (uint16_t)lroundf(clampedPeak * 1000.0f));

  uint16_t hdopTenths = 0xFFFF;
  if (in.gpsHdopValid && in.gpsHdop >= 0.0f && in.gpsHdop < 500.0f) {
    hdopTenths = (uint16_t)lroundf(in.gpsHdop * 10.0f);
  }
  writeU16LE(out + 68, hdopTenths);

  float cRollOff = in.calRollOffsetDeg < -90.0f ? -90.0f : (in.calRollOffsetDeg > 90.0f ? 90.0f : in.calRollOffsetDeg);
  float cPitchOff = in.calPitchOffsetDeg < -90.0f ? -90.0f : (in.calPitchOffsetDeg > 90.0f ? 90.0f : in.calPitchOffsetDeg);
  writeU16LE(out + 70, (uint16_t)(int16_t)lroundf(cRollOff * 10.0f));
  writeU16LE(out + 72, (uint16_t)(int16_t)lroundf(cPitchOff * 10.0f));

  uint16_t crc = crc16Ccitt(out, TELEMETRY_V4_SIZE - 2);
  writeU16LE(out + 74, crc);
}

// ==================== 指令解析 (相容 v4 / v3 / v2) ====================
struct DecodedCommand {
  uint8_t protoVersion = PROTO_VERSION_V2;
  uint16_t cmdSeq = 0;
  uint32_t issuedAtMs = 0;
  uint16_t ttlMs = 5000;
  uint32_t authToken = 0;
  uint8_t cmd = 0;
  uint8_t arg = 0;
  bool hasHudSample = false;
  uint32_t hudTaipeiSeconds = 0;
  uint16_t hudSpeedTenths = HUD_SPEED_UNAVAILABLE;
  uint32_t receivedAtMs = 0;
};

// V4.1 單調序號防重放保護器（16-bit 有號差值滑動視窗，支援自然溢位與重連重置）
class ReplayGuard {
 public:
  void reset() {
    hasBaseline = false;
    lastSeq = 0;
  }

  // 回傳 true 代表序號嚴格遞增可接受；false 代表重複或過時重放封包
  bool checkAndAccept(uint16_t seq) {
    if (!hasBaseline) {
      hasBaseline = true;
      lastSeq = seq;
      return true;
    }
    int16_t delta = (int16_t)(seq - lastSeq);
    if (delta <= 0) {
      return false;
    }
    lastSeq = seq;
    return true;
  }

  uint16_t getLastSeq() const { return lastSeq; }
  bool isInitialized() const { return hasBaseline; }

 private:
  bool hasBaseline = false;
  uint16_t lastSeq = 0;
};

// V4.1 封包 TTL 過期檢查（檢查駐留佇列延遲與手機時間戳回退是否超過 ttlMs）
inline bool isCommandExpired(const DecodedCommand &dc, uint32_t nowMs) {
  if (dc.protoVersion < PROTO_VERSION_V4) return false;
  uint32_t effectiveTtl = dc.ttlMs < 500 ? 500UL : (uint32_t)dc.ttlMs;
  if (dc.receivedAtMs != 0 && (uint32_t)(nowMs - dc.receivedAtMs) > effectiveTtl) {
    return true;
  }
  return false;
}

inline AckStatus decodeCommandAny(const uint8_t *data, size_t len, DecodedCommand &out) {
  if (!data || len == 0) return ACK_REJECTED_INVALID_ARG;
  out = DecodedCommand{};

  if (len >= 2 && data[0] == PROTO_VERSION_V4 && data[1] == PKT_HUD_SAMPLE) {
    out.protoVersion = PROTO_VERSION_V4;
    out.cmd = CMD_SYNC_HUD;
    if (len != HUD_SAMPLE_SIZE) return ACK_REJECTED_INVALID_ARG;
    out.cmdSeq = readU16LE(data + 2);
    if (readU16LE(data + 18) != crc16Ccitt(data, 18)) return ACK_REJECTED_BAD_CRC;
    const uint32_t value = readU32LE(data + 14);
    out.hudTaipeiSeconds = value & 0x1FFFFu;
    out.hudSpeedTenths = (uint16_t)(value >> 17);
    if (out.hudTaipeiSeconds >= 86400 ||
        (out.hudSpeedTenths != HUD_SPEED_UNAVAILABLE &&
         out.hudSpeedTenths > HUD_MAX_SPEED_TENTHS)) return ACK_REJECTED_INVALID_ARG;
    out.issuedAtMs = readU32LE(data + 4);
    out.ttlMs = readU16LE(data + 8);
    out.authToken = readU32LE(data + 10);
    out.hasHudSample = true;
    return ACK_OK;
  }

  // V4 完整指令（18 bytes，含序號、時間戳、TTL、授權 Token 與 CRC-16）
  if (len == COMMAND_V4_SIZE && data[0] == PROTO_VERSION_V4 && data[1] == PKT_COMMAND) {
    uint16_t expected = readU16LE(data + 16);
    out.protoVersion = PROTO_VERSION_V4;
    out.cmdSeq = readU16LE(data + 2);
    out.cmd = data[14];
    if (expected != crc16Ccitt(data, 16)) return ACK_REJECTED_BAD_CRC;
    out.issuedAtMs = readU32LE(data + 4);
    out.ttlMs = readU16LE(data + 8);
    out.authToken = readU32LE(data + 10);
    out.arg = data[15];
    return ACK_OK;
  }

  // V3 相容指令（6 bytes + CRC-16）
  if (len >= COMMAND_V3_SIZE && data[0] == PROTO_VERSION_V3) {
    uint16_t expected = readU16LE(data + 4);
    if (expected != crc16Ccitt(data, 4)) return ACK_REJECTED_BAD_CRC;
    out.protoVersion = PROTO_VERSION_V3;
    out.cmd = data[1];
    out.arg = data[2];
    return ACK_OK;
  }

  // V2 舊版相容指令（2 bytes: [cmd, arg]）
  out.protoVersion = PROTO_VERSION_V2;
  out.cmd = data[0];
  out.arg = (len >= 2) ? data[1] : 0;
  return ACK_OK;
}

// ==================== 單一資料來源 OLED Frame (V4 + V3) ====================
struct OledFrame {
  uint8_t mode = FRAME_HUD;
  uint8_t navIcon = MANEUVER_NONE;
  uint8_t flags = 0; // bit0=invertedHeader, bit1=blanked, bit2=bigHero, bit3=navSplit, bit4=bleConnected, bit5=calibrated, bit6=authOk
  uint8_t contrast = 207;
  uint32_t uptimeMs = 0;
  uint16_t ttlMs = 3000;
  uint16_t eventIdLow = 0;
  char heroText[12] = {};
  char heroUnit[8] = {};
  char lines[OLED_LINE_COUNT][OLED_LINE_COLS + 1] = {};

  void clear() {
    mode = FRAME_HUD;
    navIcon = MANEUVER_NONE;
    flags = 0;
    eventIdLow = 0;
    memset(heroText, 0, sizeof(heroText));
    memset(heroUnit, 0, sizeof(heroUnit));
    memset(lines, 0, sizeof(lines));
  }

  void setLine(size_t idx, const char *text) {
    if (idx >= OLED_LINE_COUNT) return;
    memset(lines[idx], 0, OLED_LINE_COLS + 1);
    if (!text) return;
    size_t i = 0;
    for (; i < OLED_LINE_COLS && text[i] != '\0'; ++i) {
      char c = text[i];
      lines[idx][i] = (c >= 32 && c <= 126) ? c : ' ';
    }
    lines[idx][i] = '\0';
  }

  void setHero(const char *text, const char *unit) {
    memset(heroText, 0, sizeof(heroText));
    memset(heroUnit, 0, sizeof(heroUnit));
    if (text) strncpy(heroText, text, sizeof(heroText) - 1);
    if (unit) strncpy(heroUnit, unit, sizeof(heroUnit) - 1);
  }

  bool contentEquals(const OledFrame &other) const {
    return mode == other.mode
        && navIcon == other.navIcon
        && flags == other.flags
        && contrast == other.contrast
        && eventIdLow == other.eventIdLow
        && memcmp(heroText, other.heroText, sizeof(heroText)) == 0
        && memcmp(heroUnit, other.heroUnit, sizeof(heroUnit)) == 0
        && memcmp(lines, other.lines, sizeof(lines)) == 0;
  }
};

inline void encodeOledFrameV3(const OledFrame &frame, uint16_t seq, uint8_t out[OLED_V3_SIZE]) {
  memset(out, 0, OLED_V3_SIZE);
  out[0] = PROTO_VERSION_V3;
  out[1] = PKT_OLED;
  writeU16LE(out + 2, seq);
  out[4] = frame.mode >= FRAME_CLOCK ? (uint8_t)FRAME_HUD : frame.mode;
  out[5] = frame.navIcon;
  out[6] = frame.flags;
  out[7] = frame.contrast;
  memcpy(out + 8, frame.heroText, 12);
  memcpy(out + 20, frame.heroUnit, 8);
  for (size_t r = 0; r < OLED_LINE_COUNT; ++r) {
    memcpy(out + 28 + r * OLED_LINE_COLS, frame.lines[r], OLED_LINE_COLS);
  }
  uint16_t crc = crc16Ccitt(out, OLED_V3_SIZE - 2);
  writeU16LE(out + 154, crc);
}

inline void encodeOledFrameV4(const OledFrame &frame, uint16_t seq, uint8_t out[OLED_V4_SIZE]) {
  memset(out, 0, OLED_V4_SIZE);
  out[0] = PROTO_VERSION_V4;
  out[1] = PKT_OLED;
  writeU16LE(out + 2, seq);
  out[4] = frame.mode;
  out[5] = frame.navIcon;
  out[6] = frame.flags;
  out[7] = frame.contrast;
  memcpy(out + 8, frame.heroText, 12);
  memcpy(out + 20, frame.heroUnit, 8);
  for (size_t r = 0; r < OLED_LINE_COUNT; ++r) {
    memcpy(out + 28 + r * OLED_LINE_COLS, frame.lines[r], OLED_LINE_COLS);
  }
  writeU32LE(out + 154, frame.uptimeMs);
  writeU16LE(out + 158, frame.ttlMs);
  writeU16LE(out + 160, frame.eventIdLow);
  uint16_t crc = crc16Ccitt(out, OLED_V4_SIZE - 2);
  writeU16LE(out + 162, crc);
}

// ==================== 導航指令 (相容 v4 / v3) ====================
struct NavInstruction {
  uint8_t protoVersion = PROTO_VERSION_V3;
  uint8_t navState = NAV_IDLE;
  uint8_t maneuver = MANEUVER_NONE;
  uint32_t turnDistanceM = 0;
  uint32_t remainingDistanceM = 0;
  uint16_t etaMinutes = 0;
  uint16_t seq = 0;
  char roadHint[21] = {};
  uint32_t issuedAtMs = 0;
  uint16_t ttlMs = 12000;
  uint32_t authToken = 0;
  uint16_t routeFlags = 0;
  uint32_t receivedAtMs = 0;
};

inline AckStatus decodeNavAny(const uint8_t *data, size_t len, NavInstruction &out) {
  if (!data || len < NAV_V3_SIZE) return ACK_REJECTED_INVALID_ARG;
  out = NavInstruction{};

  // V4 導航封包（50 bytes）
  if (len == NAV_V4_SIZE && data[0] == PROTO_VERSION_V4 && data[1] == PKT_NAV) {
    uint16_t expectedCrc = readU16LE(data + 48);
    if (expectedCrc != crc16Ccitt(data, 48)) return ACK_REJECTED_BAD_CRC;
    out.protoVersion = PROTO_VERSION_V4;
    out.navState = data[2] <= NAV_LINK_LOST_EXPIRED ? data[2] : NAV_IDLE;
    out.maneuver = data[3] <= MANEUVER_ARRIVE ? data[3] : MANEUVER_NONE;
    out.turnDistanceM = readU32LE(data + 4);
    out.remainingDistanceM = readU32LE(data + 8);
    out.etaMinutes = readU16LE(data + 12);
    out.seq = readU16LE(data + 14);
    for (size_t i = 0; i < 20; ++i) {
      uint8_t c = data[16 + i];
      if (c == 0) break;
      out.roadHint[i] = (c >= 32 && c <= 126) ? (char)c : ' ';
    }
    out.issuedAtMs = readU32LE(data + 36);
    out.ttlMs = readU16LE(data + 40);
    if (out.ttlMs < 2000) out.ttlMs = 2000;
    if (out.ttlMs > 30000) out.ttlMs = 30000;
    out.authToken = readU32LE(data + 42);
    out.routeFlags = readU16LE(data + 46);
    return ACK_OK;
  }

  // 向下相容 V3 導航封包（38 bytes）
  if (len == NAV_V3_SIZE && data[0] == PROTO_VERSION_V3 && data[1] == PKT_NAV) {
    uint16_t expectedCrc = readU16LE(data + 36);
    if (expectedCrc != crc16Ccitt(data, 36)) return ACK_REJECTED_BAD_CRC;
    out.protoVersion = PROTO_VERSION_V3;
    out.navState = data[2] <= NAV_ARRIVED ? data[2] : NAV_IDLE;
    out.maneuver = data[3] <= MANEUVER_ARRIVE ? data[3] : MANEUVER_NONE;
    out.turnDistanceM = readU32LE(data + 4);
    out.remainingDistanceM = readU32LE(data + 8);
    out.etaMinutes = readU16LE(data + 12);
    out.seq = readU16LE(data + 14);
    for (size_t i = 0; i < 20; ++i) {
      uint8_t c = data[16 + i];
      if (c == 0) break;
      out.roadHint[i] = (c >= 32 && c <= 126) ? (char)c : ' ';
    }
    out.ttlMs = 15000;
    return ACK_OK;
  }

  return ACK_REJECTED_INVALID_ARG;
}

// ==================== Command ACK & Event 封包 (V4, 24 bytes) ====================
struct AckPayload {
  uint16_t ackSeq = 0;
  uint8_t refPktType = PKT_COMMAND;
  uint8_t cmdCode = 0;
  uint8_t ackStatus = ACK_OK;
  uint8_t reasonCode = 0;
  uint32_t deviceUptimeMs = 0;
  uint32_t eventId = 0;
  uint32_t grantedToken = 0;
  uint16_t ringSampleCount = 0;
};

inline void encodeAckV4(const AckPayload &ack, uint8_t out[ACK_V4_SIZE]) {
  memset(out, 0, ACK_V4_SIZE);
  out[0] = PROTO_VERSION_V4;
  out[1] = PKT_ACK;
  writeU16LE(out + 2, ack.ackSeq);
  out[4] = ack.refPktType;
  out[5] = ack.cmdCode;
  out[6] = ack.ackStatus;
  out[7] = ack.reasonCode;
  writeU32LE(out + 8, ack.deviceUptimeMs);
  writeU32LE(out + 12, ack.eventId);
  writeU32LE(out + 16, ack.grantedToken);
  writeU16LE(out + 20, ack.ringSampleCount);
  uint16_t crc = crc16Ccitt(out, ACK_V4_SIZE - 2);
  writeU16LE(out + 22, crc);
}

// Recent successful V4 commands can be acknowledged again without executing twice.
template <size_t CAPACITY>
class CommandReceiptCache {
 public:
  void reset() {
    for (auto &entry : entries) entry.active = false;
    next = 0;
  }

  void record(const DecodedCommand &command, uint32_t now, const AckPayload &ack) {
    entries[next] = {true, command, now, ack};
    next = (next + 1) % CAPACITY;
  }

  bool find(const DecodedCommand &command, uint32_t now, AckPayload &ack) const {
    for (const auto &entry : entries) {
      const auto &prior = entry.command;
      if (entry.active && now - entry.recordedAt <= 5000 &&
          prior.cmdSeq == command.cmdSeq && prior.cmd == command.cmd &&
          prior.arg == command.arg && prior.authToken == command.authToken &&
          prior.issuedAtMs == command.issuedAtMs && prior.ttlMs == command.ttlMs) {
        ack = entry.ack;
        return true;
      }
    }
    return false;
  }

 private:
  struct Entry {
    bool active;
    DecodedCommand command;
    uint32_t recordedAt;
    AckPayload ack;
  };
  Entry entries[CAPACITY] = {};
  size_t next = 0;
};

// ==================== 通用低 MTU 分片重組器 ====================
template <size_t MAX_LEN>
class ChunkReassembler {
 public:
  void reset() {
    active = false;
    msgId = 0;
    pktType = 0;
    expectedTotal = 0;
    receivedMask = 0;
    assembledLen = 0;
  }

  bool feed(const uint8_t *data, size_t len, const uint8_t *&outPtr, size_t &outLen, uint32_t nowMs = 0) {
    if (!data || len == 0) return false;
    if (data[0] != CHUNK_MAGIC) {
      outPtr = data;
      outLen = len;
      return true;
    }
    if (len < 6 || len > 20) return false;
    uint8_t type = data[1];
    uint8_t id = data[2];
    uint8_t idx = data[3];
    uint8_t total = data[4];
    if (total == 0 || total > 16 || idx >= total ||
        (idx + 1 < total && len != 20)) return false;
    if (active && nowMs - startedAt > 1200) reset();

    if (!active || id != msgId || type != pktType || total != expectedTotal) {
      reset();
      active = true;
      msgId = id;
      pktType = type;
      expectedTotal = total;
      startedAt = nowMs;
      memset(buf, 0, sizeof(buf));
    }

    size_t payloadLen = len - 5;
    size_t offset = (size_t)idx * 15;
    if (offset + payloadLen > MAX_LEN) {
      reset();
      return false;
    }
    memcpy(buf + offset, data + 5, payloadLen);
    if (offset + payloadLen > assembledLen) assembledLen = offset + payloadLen;
    receivedMask |= (1u << idx);

    uint32_t expectedMask = (1u << expectedTotal) - 1u;
    if (receivedMask == expectedMask) {
      outPtr = buf;
      outLen = assembledLen;
      active = false;
      return true;
    }
    return false;
  }

 private:
  bool active = false;
  uint8_t msgId = 0;
  uint8_t pktType = 0;
  uint8_t expectedTotal = 0;
  uint32_t startedAt = 0;
  uint32_t receivedMask = 0;
  size_t assembledLen = 0;
  uint8_t buf[MAX_LEN] = {};
};

} // namespace HelmetProto
