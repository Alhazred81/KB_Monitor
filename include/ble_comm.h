#pragma once

#include <Arduino.h>

// ─── Nordic UART Service (NUS) Szabványos UUID-k ────────────
#define BLE_SERVICE_UUID           "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
#define BLE_CHARACTERISTIC_RX_UUID "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
#define BLE_CHARACTERISTIC_TX_UUID "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"

// Alapértelmezett közös titkos kulcs a HMAC-SHA256 "Főni" azonosításhoz
// (XTEA-titkosítva felülírható NVS-ben BLE-n vagy Web UI-on keresztül)
#define DEFAULT_BOSS_HMAC_SECRET   "KB_FONI_2026_SECRET"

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
