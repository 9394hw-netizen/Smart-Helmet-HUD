#include "../SmartHelmet_HUD_BLE_v4/AdaptivePower.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <math.h>

#include "../SmartHelmet_HUD_BLE_v4/config.h"
#include "../SmartHelmet_HUD_BLE_v4/ImuProcessor.h"
#include "../SmartHelmet_HUD_BLE_v4/EventRingBuffer.h"
#include "../SmartHelmet_HUD_BLE_v4/FallAlarm.h"
#include "../SmartHelmet_HUD_BLE_v4/HelmetProtocol.h"
#include "../SmartHelmet_HUD_BLE_v4/HelmetLinkState.h"
#include "../SmartHelmet_HUD_BLE_v4/OledModes.h"

using namespace HelmetProto;

static void testImuCalibrationAndFilter() {
  ImuProcessor imu;
  imu.startCalibration();
  bool finished = false;
  ImuSample s;

  // 模擬感測器貼裝本身有 ~10 度 Roll 歪斜（靜止狀態下）
  float rollRad = 10.0f * 3.14159265f / 180.0f;
  float ay = sinf(rollRad);
  float az = cosf(rollRad);

  for (int i = 0; i < 35; ++i) {
    bool justDone = false;
    s = imu.update(0.0f, ay, az, 0.0f, 0.0f, 0.0f, 0.05f, justDone);
    if (justDone) finished = true;
  }

  assert(finished);
  assert(imu.isCalibrated());
  assert(fabsf(imu.getRollOffsetDeg() - 10.0f) < 1.0f);
  assert(fabsf(s.rollDeg) < 1.0f); // 校正後歸零

  // 模擬顯著衝擊 (3.2g)
  bool dummy = false;
  ImuSample imp = imu.update(0.5f, 2.0f, 2.5f, 120.0f, 0.0f, 0.0f, 0.05f, dummy);
  assert(imp.impactDetected);
  assert(!imp.stationary);
  printf("[PASS] ImuProcessor 互補濾波、靜止零點校正與衝擊偵測\n");
}

static void testMultiConditionFallAlarm() {
  FallAlarm fa;
  FallAlarm::MultiConditionInput in;
  in.imuValid = true;
  in.detectEnabled = true;

  // 1. 高速壓車（車速 45 km/h、非靜止、無衝擊）不應誤觸倒數
  in.tilted = true;
  in.upright = false;
  in.stationary = false;
  in.speedValid = true;
  in.speedKmh = 45.0f;
  for (uint32_t t = 0; t <= 3000; t += 100) {
    fa.updateMulti(t, in);
  }
  assert(fa.state == FallAlarm::PRE_TRIGGER);

  // 回正後立即回到 ARMED
  in.tilted = false;
  in.upright = true;
  fa.updateMulti(3100, in);
  assert(fa.state == FallAlarm::ARMED);

  // 2. 模擬衝擊 + 速度驟降 + 傾斜靜止 -> 於 HOLD_FAST_MS (1.4s) 內觸發倒數並產生 eventId
  in.tilted = true;
  in.upright = false;
  in.impactDetected = true;
  in.stationary = true;
  in.speedKmh = 0.0f;
  fa.updateMulti(4000, in);
  in.impactDetected = false;
  fa.updateMulti(5450, in);
  assert(fa.state == FallAlarm::COUNTDOWN);
  assert(fa.activeEventId == 1);
  assert((fa.activeReasonMask & FallAlarm::REASON_SUSTAINED_TILT) != 0);
  assert((fa.activeReasonMask & FallAlarm::REASON_IMPACT_PEAK) != 0);
  assert((fa.activeReasonMask & FallAlarm::REASON_SPEED_DROP) != 0);
  assert((fa.activeReasonMask & FallAlarm::REASON_STATIONARY) != 0);

  // 3. 15 秒未解除進入 ALARM
  fa.updateMulti(5450 + 15000, in);
  assert(fa.state == FallAlarm::ALARM);

  // 4. 實體按鈕按下立刻進入 WAIT_RECOVERY
  in.pressEdge = true;
  in.released = false;
  fa.updateMulti(21000, in);
  assert(fa.state == FallAlarm::WAIT_RECOVERY);

  // 5. 放開按鈕且扶正直立滿 3 秒恢復 ARMED
  in.pressEdge = false;
  in.released = true;
  in.tilted = false;
  in.upright = true;
  fa.updateMulti(21500, in);
  fa.updateMulti(24600, in);
  assert(fa.state == FallAlarm::ARMED);
  printf("[PASS] FallAlarm V4 多條件異常狀態機、壓車防誤報與實體按鍵解除\n");
}

static void testEventRingBuffer() {
  EventRingBuffer<150> ring;
  for (uint32_t i = 0; i < 120; ++i) {
    EventBufferSample s;
    s.uptimeMs = i * 100;
    s.axMilliG = 100;
    s.ayMilliG = 0;
    s.azMilliG = 1000;
    ring.push(s);
  }
  assert(ring.size() == 120);
  assert(!ring.isFrozen());

  // 觸發事件錄製後應再錄 50 筆（事件後 5 秒）即自動凍結
  ring.triggerEventCapture(7);
  for (uint32_t i = 0; i < 60; ++i) {
    EventBufferSample s;
    s.uptimeMs = (120 + i) * 100;
    s.axMilliG = (i == 0) ? 3100 : 0;
    s.azMilliG = 1000;
    s.rollTenths = 680;
    ring.push(s);
  }
  assert(ring.isFrozen());
  assert(ring.getCapturedEventId() == 7);
  assert(ring.size() == 150);

  float maxG = 0, maxTilt = 0;
  ring.computeSummary(maxG, maxTilt);
  assert(maxG > 3.0f);
  assert(fabsf(maxTilt - 68.0f) < 0.2f);

  ring.releaseFreeze();
  assert(!ring.isFrozen());
  printf("[PASS] EventRingBuffer 事件前後 15 秒環形緩衝區與自動凍結\n");
}

static void testBleProtocolV4AndBackwardCompat() {
  // 1. Telemetry V4 編碼與 CRC16 驗證
  TelemetryInput in;
  in.seq = 42;
  in.uptimeMs = 123456;
  in.gpsFix = true;
  in.gpsSpeedValid = true;
  in.imuValid = true;
  in.gpsReceiving = true;
  in.detectEnabled = true;
  in.oledOk = true;
  in.speedKmh = 48.5;
  in.lat = 25.033964;
  in.lon = 121.564468;
  in.axG = 0.12f;
  in.ayG = -0.25f;
  in.azG = 0.96f;
  in.rollDeg = -12.5f;
  in.pitchDeg = 3.2f;
  in.satsUsed = 10;
  in.satsView = 13;
  in.ttlMs = 2500;
  in.activeEventId = 9;
  in.v4Flags = V4_FLAG_AUTH_VALID | V4_FLAG_IMU_CALIBRATED;
  in.peakImpactG = 2.85f;
  in.gpsHdopValid = true;
  in.gpsHdop = 1.1f;
  in.calRollOffsetDeg = 4.5f;
  in.calPitchOffsetDeg = -2.0f;

  uint8_t pkt[TELEMETRY_V4_SIZE];
  encodeTelemetryV4(in, pkt);
  assert(pkt[0] == PROTO_VERSION_V4);
  assert(pkt[1] == PKT_TELEMETRY);
  uint16_t crc = readU16LE(pkt + 74);
  assert(crc == crc16Ccitt(pkt, 74));
  assert(crc == 0x4ECD);
  printf("[INFO] Telemetry V4 reference CRC16 = 0x%04X\n", crc);

  // 2. Command v4 / v3 / v2 解碼與竄改拒收
  uint8_t cmdV4[COMMAND_V4_SIZE] = {};
  cmdV4[0] = PROTO_VERSION_V4;
  cmdV4[1] = PKT_COMMAND;
  writeU16LE(cmdV4 + 2, 77);
  writeU32LE(cmdV4 + 4, 987654);
  writeU16LE(cmdV4 + 8, 5000);
  writeU32LE(cmdV4 + 10, 0x1234ABCD);
  cmdV4[14] = CMD_CALIBRATE_IMU;
  cmdV4[15] = 1;
  writeU16LE(cmdV4 + 16, crc16Ccitt(cmdV4, 16));

  DecodedCommand dc;
  assert(decodeCommandAny(cmdV4, sizeof(cmdV4), dc) == ACK_OK);
  assert(dc.protoVersion == 4 && dc.cmdSeq == 77 && dc.authToken == 0x1234ABCD && dc.cmd == CMD_CALIBRATE_IMU);

  cmdV4[15] ^= 0xFF;
  assert(decodeCommandAny(cmdV4, sizeof(cmdV4), dc) == ACK_REJECTED_BAD_CRC);

  // 舊版 v2 2-byte 指令相容
  uint8_t cmdV2[2] = {CMD_SET_LED_MODE, 1};
  assert(decodeCommandAny(cmdV2, 2, dc) == ACK_OK);
  assert(dc.protoVersion == 2 && dc.cmd == CMD_SET_LED_MODE && dc.arg == 1);

  // 3. Navigation V4 編解碼 + 分片重組（模擬 ATT MTU=23）
  uint8_t navV4[NAV_V4_SIZE] = {};
  navV4[0] = PROTO_VERSION_V4;
  navV4[1] = PKT_NAV;
  navV4[2] = NAV_NAVIGATING;
  navV4[3] = MANEUVER_LEFT;
  writeU32LE(navV4 + 4, 180);
  writeU32LE(navV4 + 8, 2400);
  writeU16LE(navV4 + 12, 8);
  writeU16LE(navV4 + 14, 11);
  memcpy(navV4 + 16, "XINYI RD SEC 5", 14);
  writeU32LE(navV4 + 36, 555000);
  writeU16LE(navV4 + 40, 10000);
  writeU32LE(navV4 + 42, 0x1234ABCD);
  writeU16LE(navV4 + 46, NAV_FLAG_TWO_WHEELER | NAV_FLAG_SHARP_CURVE);
  writeU16LE(navV4 + 48, crc16Ccitt(navV4, 48));

  ChunkReassembler<96> reasm;
  const uint8_t *assembled = nullptr;
  size_t assembledLen = 0;
  uint8_t total = (uint8_t)((NAV_V4_SIZE + 14) / 15);
  for (uint8_t idx = 0; idx < total; ++idx) {
    uint8_t chunk[20] = {};
    size_t off = idx * 15;
    size_t n = (off + 15 <= NAV_V4_SIZE) ? 15 : (NAV_V4_SIZE - off);
    chunk[0] = CHUNK_MAGIC;
    chunk[1] = PKT_NAV;
    chunk[2] = 5;
    chunk[3] = idx;
    chunk[4] = total;
    memcpy(chunk + 5, navV4 + off, n);
    bool done = reasm.feed(chunk, 5 + n, assembled, assembledLen);
    assert(done == (idx == total - 1));
  }
  assert(assembledLen == NAV_V4_SIZE);
  NavInstruction parsedNav;
  assert(decodeNavAny(assembled, assembledLen, parsedNav) == ACK_OK);
  assert(parsedNav.protoVersion == 4);
  assert(parsedNav.turnDistanceM == 180);
  assert(parsedNav.ttlMs == 10000);
  assert((parsedNav.routeFlags & NAV_FLAG_TWO_WHEELER) != 0);

  // 4. ACK V4 與 OLED V4 編碼驗證
  AckPayload ack;
  ack.ackSeq = 77;
  ack.refPktType = PKT_COMMAND;
  ack.cmdCode = CMD_AUTH_HANDSHAKE;
  ack.ackStatus = ACK_OK;
  ack.grantedToken = 0xCAFEBABE;
  uint8_t ackBuf[ACK_V4_SIZE];
  encodeAckV4(ack, ackBuf);
  assert(readU16LE(ackBuf + 22) == crc16Ccitt(ackBuf, 22));

  OledFrame f;
  f.mode = FRAME_NAV_EXPIRED;
  f.uptimeMs = 123456;
  f.ttlMs = 3000;
  f.setLine(0, "BLE DISCONNECTED");
  uint8_t oledBuf[OLED_V4_SIZE];
  encodeOledFrameV4(f, 9, oledBuf);
  assert(readU16LE(oledBuf + 162) == crc16Ccitt(oledBuf, 162));

  // 硬體擴充預設停用檢查
  assert(!HAS_BATTERY_ADC);
  assert(!ENABLE_HW_EXPANSION_CAMERA);
  assert(!ENABLE_HW_EXPANSION_WIFI);

  printf("[PASS] BLE Protocol V4 編解碼、分片重組、ACK、授權與 v2/v3 向下相容\n");
}

static void testReplayGuardTtlAndSensorFault() {
  // 1. 單調序號防重放與 16-bit 自然溢位驗證
  ReplayGuard rg;
  assert(rg.checkAndAccept(1));
  assert(!rg.checkAndAccept(1));   // 重複序號必拒收
  assert(rg.checkAndAccept(2));
  assert(!rg.checkAndAccept(1));   // 過舊亂序必拒收
  assert(!rg.checkAndAccept(65535)); // 距離 2 為 -3（過舊視窗）必拒收

  // 模擬跨 16-bit 上限自然溢位（65534 -> 65535 -> 0 -> 1）
  rg.reset();
  assert(rg.checkAndAccept(65534));
  assert(rg.checkAndAccept(65535));
  assert(rg.checkAndAccept(0));      // 溢位後嚴格遞增應接受
  assert(!rg.checkAndAccept(65535)); // 溢位後舊序號必拒收
  rg.reset();                        // BLE 斷線重連後重置視窗
  assert(rg.checkAndAccept(1));

  // 2. 指令 TTL 過期驗證
  DecodedCommand dc;
  dc.protoVersion = PROTO_VERSION_V4;
  dc.ttlMs = 3000;
  dc.receivedAtMs = 10000;
  assert(!isCommandExpired(dc, 12999));
  assert(isCommandExpired(dc, 13001));

  // 3. 感測器中斷（imuValid = false）時不得誤觸傾倒警報，且實體鍵仍可取消既有倒數
  FallAlarm fa;
  FallAlarm::MultiConditionInput faultIn;
  faultIn.imuValid = false;
  faultIn.tilted = true; // 就算上層誤送 tilted，imuValid=false 仍不得觸發
  faultIn.detectEnabled = true;
  for (uint32_t t = 0; t <= 5000; t += 100) {
    fa.updateMulti(t, faultIn);
  }
  assert(fa.state == FallAlarm::ARMED);

  // 手動啟動測試倒數後，即使 IMU 離線，實體按鈕仍可立即取消進入 WAIT_RECOVERY
  assert(fa.triggerCountdown(6000));
  assert(fa.state == FallAlarm::COUNTDOWN);
  faultIn.pressEdge = true;
  faultIn.released = false;
  fa.updateMulti(6500, faultIn);
  assert(fa.state == FallAlarm::WAIT_RECOVERY);

  assert(FW_VERSION_MAJOR == 4 && FW_VERSION_MINOR >= 2);
  printf("[PASS] V4.1 ReplayGuard 防重放、TTL 過期拒收與感測器異常保護\n");
}

static void testAdaptivePowerAndCommandReceipts() {
  HelmetPower::LinkPolicy policy;
  const uint32_t expected[] = {2000, 500, 200, 100, 100};
  assert(policy.intervalMs == 125 && policy.shouldMirror(false, false, 1000));
  for (uint8_t index = 0; index < 5; index++) {
    assert(policy.apply(index) && policy.intervalMs == expected[index]);
    assert(!policy.shouldMirror(true, true, 2000));
  }
  assert(!policy.apply(5) && !policy.apply(0x40));
  assert(policy.apply(HelmetPower::kMirror | 2));
  assert(policy.shouldMirror(true, false, 0));
  assert(policy.shouldMirror(false, true, 0));
  assert(!policy.shouldMirror(false, false, 9999));

  CommandReceiptCache<2> receipts;
  DecodedCommand cmd;
  cmd.cmdSeq = 7;
  cmd.cmd = CMD_START_TEST;
  cmd.issuedAtMs = 1000;
  cmd.authToken = 10;
  AckPayload expectedAck;
  expectedAck.eventId = 21;
  receipts.record(cmd, 100, expectedAck);
  AckPayload recovered;
  assert(receipts.find(cmd, 300, recovered) && recovered.eventId == 21);
  assert(!receipts.find(cmd, 5200, recovered));
  cmd.authToken = 11;
  assert(!receipts.find(cmd, 300, recovered));
  cmd.authToken = 10;
  receipts.reset();
  assert(!receipts.find(cmd, 300, recovered));

  ChunkReassembler<64> chunks;
  uint8_t first[20] = {CHUNK_MAGIC, PKT_NAV, 7, 0, 2};
  uint8_t last[6] = {CHUNK_MAGIC, PKT_NAV, 7, 1, 2, 1};
  const uint8_t *completed = nullptr;
  size_t length = 0;
  assert(!chunks.feed(first, sizeof(first), completed, length, 300));
  assert(!chunks.feed(last, sizeof(last), completed, length, 1800));
  assert(chunks.feed(first, sizeof(first), completed, length, 1850));
  assert(length == 16);
  printf("[PASS] Adaptive telemetry, OLED subscription, retry receipts and fragment timeout\n");
}

static void testOledModesAndSafety() {
  assert(FW_VERSION_MAJOR == 4 && FW_VERSION_MINOR >= 3);
  const uint8_t modes[] = {OLED_HUD, OLED_BIG_SPEED, OLED_NAV, OLED_CLOCK,
                           OLED_COURSE, OLED_STATUS, OLED_SLEEP};
  const size_t modeCount = sizeof(modes) / sizeof(modes[0]);
  for (size_t i = 0; i < modeCount; ++i) {
    assert(nextOledMode(modes[i]) == modes[(i + 1) % modeCount]);
  }

  assert(canCycleOledOnPress(FallAlarm::ARMED, FallAlarm::ARMED, false, false));
  assert(!canCycleOledOnPress(FallAlarm::ARMED, FallAlarm::COUNTDOWN, false, false));
  assert(!canCycleOledOnPress(FallAlarm::COUNTDOWN, FallAlarm::WAIT_RECOVERY, false, false));
  assert(!canCycleOledOnPress(FallAlarm::ALARM, FallAlarm::WAIT_RECOVERY, false, false));
  assert(!canCycleOledOnPress(FallAlarm::ARMED, FallAlarm::ARMED, true, false));
  assert(!canCycleOledOnPress(FallAlarm::ARMED, FallAlarm::ARMED, false, true));

  OledFrame frame;
  buildClockFrame(frame, false, 12, 30);
  assert(frame.mode == FRAME_CLOCK && strcmp(frame.heroText, "--:--") == 0);
  buildClockFrame(frame, true, 9, 5);
  assert(strcmp(frame.heroText, "09:05") == 0);
  frame.clear();
  buildCourseFrame(frame, true, 90, true, 4.9);
  assert(frame.mode == FRAME_COURSE && strcmp(frame.heroText, "---") == 0);
  buildCourseFrame(frame, false, 90, true, 20);
  assert(strcmp(frame.heroText, "---") == 0);
  buildCourseFrame(frame, true, 359.8, true, 20);
  assert(strcmp(frame.heroText, "000") == 0 && strcmp(frame.heroUnit, "N") == 0);
  buildCourseFrame(frame, true, 135, true, 20);
  assert(strcmp(frame.heroUnit, "SE") == 0);
  frame.clear();
  buildStatusFrame(frame, "NO_DATA", 0, false, false, true, true, false);
  assert(frame.mode == FRAME_STATUS && strcmp(frame.lines[2], "IMU LOST") == 0);
  assert(strcmp(frame.lines[3], "BLE OFFLINE") == 0);
  assert(strcmp(frame.lines[4], "FALL MONITOR WAIT") == 0);

  uint8_t legacyOled[OLED_V3_SIZE];
  encodeOledFrameV3(frame, 1, legacyOled);
  assert(legacyOled[4] == FRAME_HUD);
  uint8_t oled[OLED_V4_SIZE];
  encodeOledFrameV4(frame, 1, oled);
  assert(oled[4] == FRAME_STATUS);

  TelemetryInput input;
  input.oledMode = OLED_COURSE;
  input.v4Flags = V4_FLAG_EXTENDED_OLED | V4_FLAG_AUTH_VALID | V4_FLAG_RING_FROZEN;
  uint8_t telemetry[TELEMETRY_V4_SIZE];
  encodeTelemetryV4(input, telemetry);
  assert(((telemetry[39] >> 2) & 0x03) == OLED_HUD);
  const uint16_t flags = readU16LE(telemetry + 64);
  assert((flags & V4_OLED_MODE_MASK) >> V4_OLED_MODE_SHIFT == OLED_COURSE);
  assert((flags & ~V4_OLED_MODE_MASK) == input.v4Flags);
  assert(readU16LE(telemetry + 74) == crc16Ccitt(telemetry, 74));
  input.oledMode = OLED_SLEEP;
  encodeTelemetryV4(input, telemetry);
  assert(((telemetry[39] >> 2) & 0x03) == OLED_SLEEP);
  printf("[PASS] OLED modes, legacy fallback and safety button priority\n");
}

static void testHudSample() {
  uint8_t packet[HUD_SAMPLE_SIZE] = {PROTO_VERSION_V4, PKT_HUD_SAMPLE};
  writeU16LE(packet + 2, 7);
  writeU16LE(packet + 8, 2000);
  writeU32LE(packet + 10, 0x12345678);
  writeU32LE(packet + 14, 86399u | (245u << 17));
  writeU16LE(packet + 18, crc16Ccitt(packet, 18));
  DecodedCommand sample;
  assert(decodeCommandAny(packet, sizeof(packet), sample) == ACK_OK);
  assert(sample.hasHudSample && sample.cmd == CMD_SYNC_HUD);
  assert(sample.hudTaipeiSeconds == 86399 && sample.hudSpeedTenths == 245);
  assert(sample.authToken == 0x12345678);

  HudCompanionSample display;
  display.sync(sample, 0xFFFFFF00u);
  uint32_t time = 0;
  assert(display.timeAt(744, time) && time == 0);
  assert(display.speedAt(744));
  assert(!display.speedAt(3244));
  assert(!display.timeAt(86400000, time));
  packet[14] ^= 1;
  assert(decodeCommandAny(packet, sizeof(packet), sample) == ACK_REJECTED_BAD_CRC);
  writeU32LE(packet + 14, 86400u);
  writeU16LE(packet + 18, crc16Ccitt(packet, 18));
  assert(decodeCommandAny(packet, sizeof(packet), sample) == ACK_REJECTED_INVALID_ARG);
  printf("[PASS] HUD companion packet CRC, valid midnight and stale-speed removal\n");
}

static void testIndependentBleLinks() {
  const LinkIdentity phone{0, 2}, laptop{1, 1}, reconnectedPhone{0, 3};
  RemoteLinkState phoneState, laptopState;
  phoneState.identity = phone;
  laptopState.identity = laptop;
  phoneState.authToken = 123;
  laptopState.authToken = 456;
  assert(!phoneState.authorized(laptopState.authToken));
  assert(phoneState.authorized(123));
  assert(laptopState.commands.checkAndAccept(7));
  assert(phoneState.commands.checkAndAccept(7));
  assert(!phoneState.commands.checkAndAccept(7));
  assert(laptopState.commands.checkAndAccept(8));
  assert(phoneState.policy.apply(3));
  assert(laptopState.policy.intervalMs != phoneState.policy.intervalMs);

  NavigationOwner owner;
  assert(owner.apply(phone, NAV_NAVIGATING));
  assert(!owner.apply(laptop, NAV_IDLE));
  assert(!owner.apply(laptop, NAV_NAVIGATING));
  assert(!owner.permits(reconnectedPhone));
  assert(owner.apply(phone, NAV_IDLE));
  assert(owner.apply(laptop, NAV_NAVIGATING));
  assert(!owner.apply(phone, NAV_IDLE));

  ChunkReassembler<96> phoneChunks, laptopChunks;
  const uint8_t *out = nullptr;
  size_t size = 0;
  uint8_t headPhone[20] = {CHUNK_MAGIC, PKT_NAV, 3, 0, 2, 11};
  uint8_t headLaptop[20] = {CHUNK_MAGIC, PKT_NAV, 3, 0, 2, 22};
  uint8_t tailPhone[6] = {CHUNK_MAGIC, PKT_NAV, 3, 1, 2, 33};
  uint8_t tailLaptop[6] = {CHUNK_MAGIC, PKT_NAV, 3, 1, 2, 44};
  assert(!phoneChunks.feed(headPhone, sizeof(headPhone), out, size, 100));
  assert(!laptopChunks.feed(headLaptop, sizeof(headLaptop), out, size, 101));
  assert(phoneChunks.feed(tailPhone, sizeof(tailPhone), out, size, 102));
  assert(size == 16 && out[0] == 11 && out[15] == 33);
  assert(laptopChunks.feed(tailLaptop, sizeof(tailLaptop), out, size, 103));
  assert(size == 16 && out[0] == 22 && out[15] == 44);
  printf("[PASS] Independent peer tokens, sequences, fragmented navigation and route ownership\n");
}

int main() {
  testImuCalibrationAndFilter();
  testMultiConditionFallAlarm();
  testEventRingBuffer();
  testBleProtocolV4AndBackwardCompat();
  testReplayGuardTtlAndSensorFault();
  testAdaptivePowerAndCommandReceipts();
  testOledModesAndSafety();
  testHudSample();
  testIndependentBleLinks();
  printf("ALL ESP32 V%u.%u CORE TESTS PASSED!\n", FW_VERSION_MAJOR, FW_VERSION_MINOR);
  return 0;
}
