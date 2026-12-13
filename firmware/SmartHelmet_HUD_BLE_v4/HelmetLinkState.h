#pragma once

#include "AdaptivePower.h"
#include "HelmetProtocol.h"
#include "OledModes.h"

struct LinkIdentity {
  uint8_t slot = 0xFF;
  uint32_t generation = 0;

  LinkIdentity() = default;
  LinkIdentity(uint8_t slotIndex, uint32_t linkGeneration)
      : slot(slotIndex), generation(linkGeneration) {}

  bool operator==(const LinkIdentity &other) const {
    return slot == other.slot && generation == other.generation;
  }
  bool operator!=(const LinkIdentity &other) const { return !(*this == other); }
  bool present() const { return slot != 0xFF; }
};

struct RemoteLinkState {
  LinkIdentity identity;
  uint32_t authToken = 0;
  HelmetPower::LinkPolicy policy;
  HelmetProto::ReplayGuard commands;
  HelmetProto::ReplayGuard navigation;
  HelmetProto::CommandReceiptCache<16> receipts;
  HelmetProto::HudCompanionSample hud;

  bool authorized(uint32_t token) const {
    return authToken != 0 && token == authToken;
  }
};

struct NavigationOwner {
  LinkIdentity link;

  bool permits(LinkIdentity from) const {
    return !link.present() || from == link;
  }

  bool apply(LinkIdentity from, uint8_t state) {
    if (!permits(from)) return false;
    link = state == HelmetProto::NAV_IDLE ? LinkIdentity{} : from;
    return true;
  }

};
