#pragma once

#include <Arduino.h>
#include "stolen_beacon.h"

// ─── Nordic UART Service (NUS) Szabványos UUID-k ────────────
#define BLE_SERVICE_UUID           "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
#define BLE_CHARACTERISTIC_RX_UUID "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
#define BLE_CHARACTERISTIC_TX_UUID "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"

// Alapértelmezett közös titkos kulcs a HMAC-SHA256 "Főni" azonosításhoz
// (XTEA-titkosítva felülírható NVS-ben BLE-n vagy Web UI-on keresztül)
#define DEFAULT_BOSS_HMAC_SECRET   "KB_FONI_2026_SECRET"

// Gördülő BLE Főni/Segítő azonosító (Manufacturer ID: 0xBEE5 -> LE: 0xE5, 0xBE)
#define BOSS_BLE_MANUFACTURER_ID   0xBEE5
// Lopott kaptár vészjelző / SOS hirdetés (Manufacturer ID: 0xBEE6 -> LE: 0xE6, 0xBE)
#define STOLEN_BLE_MANUFACTURER_ID 0xBEE6
#define MAX_AUTH_BLE_KEYS          12

struct AuthBleKeyEntry {
    char     tagHex[9];      // 8 hex karakter + '\0' (pl. "8F3A19C2")
    uint8_t  tagBytes[4];    // 4 bájt bináris tag
    uint8_t  secret[16];     // 16 bájt (128-bit) HMAC-SHA256 titkos kulcs
    char     role;           // 'F' = Főni (admin), 'S' = Segítő (helper)
    char     name[16];       // Rövid név naplózáshoz
    uint32_t lastAcceptedStep;
};

// ─── Függvény deklarációk ───────────────────────────────────
void initBleServer();
void bleLoop();

// Párosítási / Kapcsolódási ablak indítása rejtett mágnesre vagy előriasztásra
void startBlePairingMode(uint32_t durationSec = 180);
void stopBlePairingMode();

bool isBleActive();
bool isBleConnected();

// ─── "Főni a telephelyen" (Karbantartási Mód & HMAC-SHA256) ─
bool isBossMaintenanceActive();
uint32_t getBossMaintenanceRemainingSec();
String getBossAuthSource();
String getCurrentBossNonce();
String getBleServerName();

void ensureBossSecretLoaded();
String getBossSecret();
void saveBossSecret(const String& secret);
String computeHmacSha256Hex(const String& secret, const String& message);
bool verifyAndActivateBossAuth(
    const String& clientNonce,
    const String& clientHmacHex,
    uint32_t durationSec,
    const String& sourceTag
);
void activateBossMaintenanceMode(uint32_t durationSec, const String& sourceTag);
void clearBossMaintenanceMode();

// Monitor mozgás / dőlés / felnyitás esemény:
// 5 mp-es néma BLE keresőablakot nyit riasztás előtt, majd ellenőrzi a Supabase-t is!
void triggerMonitorMovementAlert(
    const String& monitorMac,
    const String& alertReason,
    float tiltDeg = 0.0f
);

// Adat-öszvér (Data Mule) JSON export & kaptárkonfig fogadása térerő nélküli szinkronhoz
String buildDataMuleJson();
bool applyMuleHiveConfigJson(const String& mac, bool locked, uint16_t acousticMin, const String& feedingMode);
bool getMuleHiveConfig(const String& mac, bool* outLocked, uint16_t* outAcousticMin);

// Adatküldés a telefon felé (telemetria / válasz JSON)
void sendBleResponse(const String& json);

// Mágnes figyelése (lopásbiztos, LED-mentes: 1.5s = BLE, 4s vagy dupla érintés = 30p Főni mód)
void checkMagnetTrigger();

// ─── Supabase -> Szerver -> Monitor BLE Kulcslista & Passzív 0xBEE5 Hallgatózás ─
uint32_t getAuthorizedBleKeysVersion();
int getAuthorizedBleKeyCount();
bool applyAuthorizedBleKeysJsonPayload(const String& jsonBody);
String exportCompactBleKeyChunkJson(uint32_t clientKnownVer, uint8_t pageIndex, uint8_t* outTotalPages = nullptr);
bool ingestMonitorBleKeyChunkJson(const String& ackJson);

// Monitoroldali (és szerveroldali) 2.5 mp-es BLE belehallgatás kaptárpiszkáláskor:
// ellenőrzi, hogy a közvetlen közelben (RSSI >= minRssi) sugároz-e egy jogosult Főni/Segítő telefon (0xBEE5 + TOTP HMAC-SHA256).
void ensureBleKeyringLoaded();
bool scanForAuthorizedBlePhone(
    uint32_t scanDurationMs = 2600,
    int8_t minRssi = -75,
    String* outMatchedWho = nullptr
);