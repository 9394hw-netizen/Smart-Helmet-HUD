#pragma once

#include "HelmetLinkState.h"

struct QueuedCommand {
  DecodedCommand cmd;
  AckStatus decodeStatus = ACK_OK;
  LinkIdentity sender;
};

struct QueuedNav {
  NavInstruction nav;
  AckStatus decodeStatus = ACK_OK;
  LinkIdentity sender;
};

// ==================== BLE GATT Server v4 管理類別 ====================
class HelmetBleServer : private BLEServerCallbacks, private BLECharacteristicCallbacks {
 public:
  void begin(const char *deviceInfoJson) {
    BLEDevice::init(BLE_DEVICE_NAME);
    // 提升 ESP32-S3 BLE 發射功率至 +9 dBm，改善騎乘時口袋／安全帽遮蔽與抗干擾能力
    BLEDevice::setPower(ESP_PWR_LVL_P9, ESP_BLE_PWR_TYPE_DEFAULT);
    BLEDevice::setPower(ESP_PWR_LVL_P9, ESP_BLE_PWR_TYPE_ADV);
    BLEDevice::setPower(ESP_PWR_LVL_P9, ESP_BLE_PWR_TYPE_SCAN);
    BLEDevice::setMTU(247);
    BLEDevice::setEncryptionLevel(ESP_BLE_SEC_ENCRYPT_NO_MITM);
    security.setAuthenticationMode(ESP_LE_AUTH_REQ_SC_BOND);
    security.setCapability(ESP_IO_CAP_NONE);
    security.setInitEncryptionKey(ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK);
    security.setRespEncryptionKey(ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK);

    instance = this;
    BLEDevice::setCustomGattsHandler(handleGatt);
    server = BLEDevice::createServer();
    server->setCallbacks(this);

    // 預留充足 GATT handle（6 個 Characteristic + 3 個 CCCD 需約 28 handles，保留 40）
    BLEService *service = server->createService(BLEUUID(BLE_SERVICE_UUID), 40);

    telemetryChar = service->createCharacteristic(
        BLE_TELEMETRY_UUID,
        BLECharacteristic::PROPERTY_NOTIFY | BLECharacteristic::PROPERTY_READ);
    telemetryCccd = protectNotifications(telemetryChar);

    cmdChar = service->createCharacteristic(
        BLE_COMMAND_UUID,
        BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
    cmdChar->setAccessPermissions(ESP_GATT_PERM_WRITE_ENCRYPTED);
    cmdChar->setCallbacks(this);

    navChar = service->createCharacteristic(
        BLE_NAVIGATION_UUID,
        BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
    navChar->setAccessPermissions(ESP_GATT_PERM_WRITE_ENCRYPTED);
    navChar->setCallbacks(this);

    oledChar = service->createCharacteristic(
        BLE_OLED_MIRROR_UUID,
        BLECharacteristic::PROPERTY_NOTIFY | BLECharacteristic::PROPERTY_READ);
    oledCccd = protectNotifications(oledChar);

    infoChar = service->createCharacteristic(
        BLE_DEVICE_INFO_UUID,
        BLECharacteristic::PROPERTY_READ);
    infoChar->setValue(deviceInfoJson);

    ackChar = service->createCharacteristic(
        BLE_ACK_EVENT_UUID,
        BLECharacteristic::PROPERTY_NOTIFY | BLECharacteristic::PROPERTY_READ);
    ackCccd = protectNotifications(ackChar);

    service->start();

    BLEAdvertising *adv = BLEDevice::getAdvertising();
    BLEAdvertisementData advData;
    advData.setFlags(0x06);
    advData.setCompleteServices(BLEUUID(BLE_SERVICE_UUID));
    adv->setAdvertisementData(advData);

    BLEAdvertisementData scanResp;
    scanResp.setName(BLE_DEVICE_NAME);
    adv->setScanResponseData(scanResp);
    adv->setScanResponse(true);
    // 20ms~40ms 快速廣播間隔與 7.5ms~30ms 低延遲連線間隔偏好，加速搜尋與斷線重連
    adv->setMinInterval(0x20);
    adv->setMaxInterval(0x40);
    adv->setMinPreferred(0x06);
    adv->setMaxPreferred(0x18);
    adv->start();

    ready = true;
  }

  static constexpr size_t maxPeers = 2;

  bool isReady() const { return ready; }
  bool isConnected() const { return connectionCount != 0; }

  void serviceConnection(uint32_t now) {
    WirePeer wires[maxPeers];
    portENTER_CRITICAL(&mux);
    memcpy(wires, peers, sizeof(wires));
    portEXIT_CRITICAL(&mux);

    size_t count = 0;
    for (size_t slot = 0; slot < maxPeers; ++slot) {
      const WirePeer &wire = wires[slot];
      Peer &peer = sessions[slot];
      if (!wire.connected) {
        if (peer.remote.identity.present()) peer = {};
        continue;
      }
      ++count;
      const LinkIdentity identity{(uint8_t)slot, wire.generation};
      if (peer.remote.identity != identity) {
        peer = {};
        peer.remote.identity = identity;
        peer.connection = wire.connection;
      }
      if ((wire.subscriptions & ~peer.subscriptions) != 0) {
        peer.forceTelemetry = true;
        peer.forceOled = true;
      }
      peer.subscriptions = wire.subscriptions;
      peer.payloadLimit = wire.mtu - 3;
    }
    if (count != connectionCount) {
      connectionCount = count;
      Serial.printf("BLE peers=%u\n", (unsigned)count);
    }
    if (advertisePending.load() && (int32_t)(now - advertiseAt.load()) >= 0) {
      advertisePending.store(false);
      if (connectionCount < maxPeers) BLEDevice::startAdvertising();
    }
  }

  RemoteLinkState *remote(LinkIdentity id) {
    if (!current(id)) return nullptr;
    Peer &peer = sessions[id.slot];
    return peer.remote.identity == id ? &peer.remote : nullptr;
  }

  bool anyAuthorized() const {
    for (const Peer &peer : sessions) {
      if (peer.remote.authToken != 0) return true;
    }
    return false;
  }

  const HudCompanionSample *freshCompanionSpeed(uint32_t now) const {
    const HudCompanionSample *latest = nullptr;
    for (const Peer &peer : sessions) {
      if (!peer.remote.identity.present() || !peer.remote.hud.speedAt(now)) continue;
      if (!latest || now - peer.remote.hud.syncedAt < now - latest->syncedAt) {
        latest = &peer.remote.hud;
      }
    }
    return latest;
  }

  void requestImmediateSync() {
    for (Peer &peer : sessions) {
      peer.forceTelemetry = true;
      peer.forceOled = true;
    }
  }

  bool popCommand(QueuedCommand &out) {
    bool found = false;
    portENTER_CRITICAL(&mux);
    if (dismissPending) {
      out = pendingDismiss;
      dismissPending = false;
      found = true;
    } else if (cmdHead != cmdTail) {
      out = cmdQueue[cmdTail];
      cmdTail = (cmdTail + 1) % commandQueueSize;
      found = true;
    }
    portEXIT_CRITICAL(&mux);
    return found;
  }

  bool popNavUpdate(QueuedNav &out) {
    bool found = false;
    portENTER_CRITICAL(&mux);
    for (size_t offset = 0; offset < maxPeers; ++offset) {
      const size_t index = (nextNavSlot + offset) % maxPeers;
      if (!navPending[index]) continue;
      out = pendingNav[index];
      navPending[index] = false;
      nextNavSlot = (index + 1) % maxPeers;
      found = true;
      break;
    }
    portEXIT_CRITICAL(&mux);
    return found;
  }

  void discardPendingNavigation(LinkIdentity from) {
    if (!from.present()) return;
    portENTER_CRITICAL(&mux);
    if (pendingNav[from.slot].sender == from) navPending[from.slot] = false;
    portEXIT_CRITICAL(&mux);
  }

  void publishTelemetry(uint32_t now, const TelemetryInput &input, bool forceNow) {
    for (Peer &peer : sessions) {
      if (!peer.remote.identity.present() ||
          !(peer.subscriptions & telemetryBit) || peer.telemetry.active()) continue;
      const uint32_t interval = peer.remote.policy.intervalMs;
      if (!forceNow && !peer.forceTelemetry && now - peer.lastTelemetryAt < interval) continue;
      TelemetryInput packet = input;
      packet.seq = ++peer.telemetrySeq;
      packet.telemetryHz = (uint8_t)(1000UL / interval);
      packet.ttlMs = interval >= 2000 ? 7200 : 2500;
      if (peer.remote.authToken != 0) packet.v4Flags |= V4_FLAG_AUTH_VALID;
      encodeTelemetryV4(packet, peer.telemetry.bytes);
      peer.lastTelemetryAt = now;
      peer.forceTelemetry = false;
      startTransfer(peer, telemetryChar, peer.telemetry, now);
    }
  }

  void publishOledFrame(uint32_t now, const OledFrame &frame, bool forceNow) {
    for (Peer &peer : sessions) {
      if (!peer.remote.identity.present() || !(peer.subscriptions & oledBit)) continue;
      if (!peer.remote.policy.mirrorEnabled) {
        peer.oled.clear();
        continue;
      }
      if (peer.oled.active() || peer.telemetry.active() || now - peer.lastOledAt < 30) continue;
      OledFrame packet = frame;
      packet.flags &= ~(1u << 6);
      if (peer.remote.authToken != 0) packet.flags |= (1u << 6);
      const bool changed = !peer.hasOled || !packet.contentEquals(peer.lastOled);
      if (!peer.remote.policy.shouldMirror(changed, forceNow || peer.forceOled,
                                          now - peer.lastOledAt)) continue;

      peer.lastOled = packet;
      peer.hasOled = true;
      peer.lastOledAt = now;
      peer.forceOled = false;
      encodeOledFrameV4(packet, ++peer.oledSeq, peer.oled.bytes);
      startTransfer(peer, oledChar, peer.oled, now);
    }
  }

  void serviceTransfers(uint32_t now) {
    for (Peer &peer : sessions) {
      if (!peer.remote.identity.present()) continue;
      if (peer.telemetry.active()) {
        sendNextPart(peer, telemetryChar, PKT_TELEMETRY, telemetryBit, peer.telemetry, now);
      } else if (peer.oled.active()) {
        sendNextPart(peer, oledChar, PKT_OLED, oledBit, peer.oled, now);
      }
    }
  }

  void publishAck(const AckPayload &ack, LinkIdentity to = {}) {
    uint8_t bytes[ACK_V4_SIZE];
    encodeAckV4(ack, bytes);
    for (Peer &peer : sessions) {
      if (!peer.remote.identity.present() ||
          (to.present() && peer.remote.identity != to) ||
          !(peer.subscriptions & ackBit)) continue;
      if (sizeof(bytes) <= peer.payloadLimit) {
        notify(peer, ackChar, bytes, sizeof(bytes));
      } else {
        const uint8_t id = ++peer.chunkId;
        for (uint8_t index = 0; index < 2; ++index) {
          const size_t length = index == 0 ? 15 : sizeof(bytes) - 15;
          uint8_t part[20] = {CHUNK_MAGIC, PKT_ACK, id, index, 2};
          memcpy(part + 5, bytes + index * 15, length);
          if (!notify(peer, ackChar, part, 5 + length)) break;
          if (index == 0) delay(4);
        }
      }
    }
  }

  void updateDeviceInfo(const char *json) {
    if (infoChar && json) infoChar->setValue(json);
  }

 private:
  static constexpr size_t commandQueueSize = 24;
  static constexpr uint8_t telemetryBit = 1;
  static constexpr uint8_t oledBit = 2;
  static constexpr uint8_t ackBit = 4;

  struct WirePeer {
    bool connected = false;
    uint16_t connection = 0;
    uint16_t mtu = 23;
    uint8_t subscriptions = 0;
    uint32_t generation = 0;
  };

  template <size_t size>
  struct Transfer {
    uint8_t bytes[size] = {};
    size_t offset = size;
    uint8_t messageId = 0;
    uint32_t nextAt = 0;
    uint32_t startedAt = 0;

    bool active() const { return offset < size; }
    void clear() { offset = size; }
  };

  struct Peer {
    RemoteLinkState remote;
    uint16_t connection = 0;
    uint16_t payloadLimit = 20;
    uint8_t subscriptions = 0;
    uint8_t chunkId = 0;
    bool forceTelemetry = true;
    bool forceOled = true;
    bool hasOled = false;
    uint32_t lastTelemetryAt = 0;
    uint32_t lastOledAt = 0;
    uint16_t telemetrySeq = 0;
    uint16_t oledSeq = 0;
    OledFrame lastOled;
    Transfer<TELEMETRY_V4_SIZE> telemetry;
    Transfer<OLED_V4_SIZE> oled;
  };

  static BLE2902 *protectNotifications(BLECharacteristic *characteristic) {
    characteristic->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED);
    auto *descriptor = new BLE2902();
    descriptor->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED |
                                     ESP_GATT_PERM_WRITE_ENCRYPTED);
    characteristic->addDescriptor(descriptor);
    return descriptor;
  }

  static HelmetBleServer *instance;
  BLESecurity security;
  BLEServer *server = nullptr;
  BLECharacteristic *telemetryChar = nullptr;
  BLECharacteristic *cmdChar = nullptr;
  BLECharacteristic *navChar = nullptr;
  BLECharacteristic *oledChar = nullptr;
  BLECharacteristic *infoChar = nullptr;
  BLECharacteristic *ackChar = nullptr;
  BLE2902 *telemetryCccd = nullptr;
  BLE2902 *oledCccd = nullptr;
  BLE2902 *ackCccd = nullptr;

  bool ready = false;
  size_t connectionCount = 0;
  std::atomic<bool> advertisePending{false};
  std::atomic<uint32_t> advertiseAt{0};
  std::atomic<esp_gatt_if_t> gattsInterface{ESP_GATT_IF_NONE};

  portMUX_TYPE mux = portMUX_INITIALIZER_UNLOCKED;
  WirePeer peers[maxPeers];
  Peer sessions[maxPeers];
  ChunkReassembler<96> navChunks[maxPeers];
  QueuedCommand cmdQueue[commandQueueSize];
  size_t cmdHead = 0, cmdTail = 0;
  bool dismissPending = false;
  QueuedCommand pendingDismiss;
  QueuedNav pendingNav[maxPeers];
  bool navPending[maxPeers] = {};
  size_t nextNavSlot = 0;

  // Only call while holding mux.
  int findWire(uint16_t connection) const {
    for (size_t i = 0; i < maxPeers; ++i) {
      if (peers[i].connected && peers[i].connection == connection) return (int)i;
    }
    return -1;
  }

  bool current(LinkIdentity id) {
    if (!id.present() || id.slot >= maxPeers) return false;
    portENTER_CRITICAL(&mux);
    const auto &peer = peers[id.slot];
    const bool found = peer.connected && peer.generation == id.generation;
    portEXIT_CRITICAL(&mux);
    return found;
  }

  bool notify(Peer &peer, BLECharacteristic *characteristic, uint8_t *bytes, size_t length) {
    const auto interfaceId = gattsInterface.load();
    if (interfaceId == ESP_GATT_IF_NONE || !current(peer.remote.identity)) return false;
    return esp_ble_gatts_send_indicate(interfaceId, peer.connection,
        characteristic->getHandle(), (uint16_t)length, bytes, false) == ESP_OK;
  }

  template <size_t size>
  void startTransfer(Peer &peer, BLECharacteristic *ch, Transfer<size> &tx, uint32_t now) {
    if (size <= peer.payloadLimit) {
      if (!notify(peer, ch, tx.bytes, size)) {
        if (ch == oledChar) peer.forceOled = true;
      }
    } else {
      tx.offset = 0;
      tx.nextAt = now;
      tx.startedAt = now;
      tx.messageId = ++peer.chunkId;
    }
  }

  template <size_t size>
  void sendNextPart(Peer &peer, BLECharacteristic *ch, uint8_t type, uint8_t subscription,
                    Transfer<size> &tx, uint32_t now) {
    if (!(peer.subscriptions & subscription) || now - tx.startedAt > 500) {
      tx.clear();
      return;
    }
    if ((int32_t)(now - tx.nextAt) < 0) return;
    const size_t remaining = size - tx.offset;
    const size_t count = remaining < 15 ? remaining : 15;
    uint8_t part[20] = {CHUNK_MAGIC, type, tx.messageId,
                        (uint8_t)(tx.offset / 15), (uint8_t)((size + 14) / 15)};
    memcpy(part + 5, tx.bytes + tx.offset, count);
    if (notify(peer, ch, part, 5 + count)) tx.offset += count;
    tx.nextAt = now + 4;
  }

  void scheduleAdvertising() {
    advertiseAt.store(millis() + 100);
    advertisePending.store(true);
  }

  void onConnect(BLEServer *srv, esp_ble_gatts_cb_param_t *param) override {
    const uint16_t connection = param->connect.conn_id;
    int selected = -1;
    portENTER_CRITICAL(&mux);
    for (size_t index = 0; index < maxPeers; ++index) {
      if (peers[index].connected) continue;
      selected = (int)index;
      auto &peer = peers[index];
      ++peer.generation;
      peer.connected = true;
      peer.connection = connection;
      peer.mtu = 23;
      peer.subscriptions = 0;
      break;
    }
    portEXIT_CRITICAL(&mux);
    if (selected < 0) {
      srv->disconnect(connection);
      return;
    }
    navChunks[selected].reset();
    srv->updateConnParams(param->connect.remote_bda, 0x0C, 0x18, 0, 500);
    scheduleAdvertising();
  }

  void onDisconnect(BLEServer *, esp_ble_gatts_cb_param_t *param) override {
    portENTER_CRITICAL(&mux);
    const int slot = findWire(param->disconnect.conn_id);
    if (slot >= 0) {
      peers[slot].connected = false;
      navPending[slot] = false;
    }
    portEXIT_CRITICAL(&mux);
    if (slot >= 0) scheduleAdvertising();
  }

  void onMtuChanged(BLEServer *, esp_ble_gatts_cb_param_t *param) override {
    portENTER_CRITICAL(&mux);
    const int slot = findWire(param->mtu.conn_id);
    if (slot >= 0) peers[slot].mtu = param->mtu.mtu < 23 ? 23 : param->mtu.mtu;
    portEXIT_CRITICAL(&mux);
  }

  static void handleGatt(esp_gatts_cb_event_t event, esp_gatt_if_t interfaceId,
                         esp_ble_gatts_cb_param_t *param) {
    if (!instance) return;
    if ((event == ESP_GATTS_REG_EVT && param->reg.status == ESP_GATT_OK) ||
        (event == ESP_GATTS_CONNECT_EVT && interfaceId != ESP_GATT_IF_NONE)) {
      instance->gattsInterface.store(interfaceId);
    }
    if (event != ESP_GATTS_WRITE_EVT ||
        param->write.is_prep || param->write.len != 2 || !param->write.value) return;
    instance->applySubscription(param->write.conn_id, param->write.handle,
                                (param->write.value[0] & 1) != 0);
  }

  void applySubscription(uint16_t connection, uint16_t handle, bool enabled) {
    const uint8_t bit = handle == telemetryCccd->getHandle() ? telemetryBit :
                        handle == oledCccd->getHandle() ? oledBit :
                        handle == ackCccd->getHandle() ? ackBit : 0;
    if (!bit) return;
    portENTER_CRITICAL(&mux);
    const int slot = findWire(connection);
    if (slot >= 0) {
      if (enabled) peers[slot].subscriptions |= bit;
      else peers[slot].subscriptions &= ~bit;
    }
    portEXIT_CRITICAL(&mux);
  }

  void onWrite(BLECharacteristic *ch, esp_ble_gatts_cb_param_t *param) override {
    const size_t length = ch->getLength();
    const uint8_t *data = ch->getData();
    if (!data || !length) return;

    // Both WRITE and EXEC_WRITE carry conn_id as their first member.
    portENTER_CRITICAL(&mux);
    const int slot = findWire(param->write.conn_id);
    const LinkIdentity sender = slot >= 0
        ? LinkIdentity{(uint8_t)slot, peers[slot].generation} : LinkIdentity{};
    portEXIT_CRITICAL(&mux);
    if (!sender.present()) return;

    if (ch == cmdChar) {
      QueuedCommand item;
      item.sender = sender;
      item.decodeStatus = decodeCommandAny(data, length, item.cmd);
      item.cmd.receivedAtMs = millis();
      portENTER_CRITICAL(&mux);
      const size_t next = (cmdHead + 1) % commandQueueSize;
      if (item.decodeStatus == ACK_OK && item.cmd.cmd == CMD_DISMISS) {
        pendingDismiss = item;
        dismissPending = true;
      } else if (next != cmdTail) {
        cmdQueue[cmdHead] = item;
        cmdHead = next;
      }
      portEXIT_CRITICAL(&mux);
    } else if (ch == navChar) {
      if (data[0] == CHUNK_MAGIC && (length < 6 || data[1] != PKT_NAV)) return;
      const uint8_t *assembled = nullptr;
      size_t assembledLen = 0;
      if (navChunks[slot].feed(data, length, assembled, assembledLen, millis())) {
        QueuedNav item;
        item.sender = sender;
        item.decodeStatus = decodeNavAny(assembled, assembledLen, item.nav);
        item.nav.receivedAtMs = millis();
        portENTER_CRITICAL(&mux);
        pendingNav[slot] = item;
        navPending[slot] = true;
        portEXIT_CRITICAL(&mux);
      }
    }
  }
};

HelmetBleServer *HelmetBleServer::instance = nullptr;
