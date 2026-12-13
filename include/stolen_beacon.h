#pragma once

#include <Arduino.h>

#ifndef MAX_AIRTAG_PUBKEY_SLOTS
#define MAX_AIRTAG_PUBKEY_SLOTS 4
#endif

bool setAirtagPublicKeyHex(const String& pubKey56Hex, uint8_t slot = 0);
String getAirtagPublicKeyHex(uint8_t slot = 0, String* outPrivKey56Hex = nullptr);
uint32_t getStolenBeaconIntervalSec(uint32_t stolenElapsedSec, bool isMoving);

void broadcastStolenAirtagBurst(
    uint8_t monitorId,
    uint16_t batteryMv,
    uint32_t stolenElapsedMin,
    bool isMoving = false,
    uint32_t appleFindMyMs = 260,
    uint32_t googleFindHubMs = 180,
    uint32_t beeSosMs = 100
);