#pragma once
#include <Arduino.h>
#include <esp_now.h>
#include "hive_msg.h"

#define MAX_RADIO_NODES 20

struct RadioNodeState {
  String macAddress;
  float tempInt;
  float humidity;
  float vbat;
  unsigned long lastSeen;
  uint32_t knownBleKeyVer;
  uint8_t nextKeyChunkPage;
};

extern RadioNodeState gRadioNodes[MAX_RADIO_NODES];
extern int gRadioNodeCount;

void updateNodeRamCache(const String& mac, float temp, float hum, float vbat, uint32_t reportedKeyVer = 0);

// ESP-NOW inicializáló és főciklus-feldolgozó függvények a szerverhez
void initServerEspNow();
void processEspNowQueue();