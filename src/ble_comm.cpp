/**
 * @file ble_comm.cpp
 * @brief BLE GATT server, cryptographic 0xBEE5 TOTP phone scanner, boss maintenance mode, and Data Mule sync.
 *
 * Implements:
 * - Authorized BLE phone keyring management (synced Supabase -> Server -> Monitor)
 *   with RTC-RAM + NVS-floor anti-replay protection for 30-second TOTP HMAC-SHA256 beacons.
 * - Passive/active NimBLE scanning for nearby 0xBEE5 boss/helper phones prior to alarm escalation.
 * - Stealth Nordic UART Service (NUS) GATT server triggered by Hall/reed magnet gesture or pre-alarm,
 *   using challenge-response HMAC-SHA256 (`boss_auth`) before unlocking privileged commands.
 * - Local Data Mule telemetry bundle export and per-hive config persistence in LittleFS.
 */

#include "ble_comm.h"
#include "config.h"
#include "connections.h"
#include "crypto.h"
#include "modem_mgr.h"
#include "NtfyClient.h"
#include "supabase_sync.h"
#include "diag_log.h"
#include <NimBLEDevice.h>
#include <ArduinoJson.h>
#include <LittleFS.h>
#include <Preferences.h>
#include <WiFi.h>
#include <esp_system.h>
#include <time.h>
#include <mbedtls/md.h>

#if CURRENT_DEVICE_ROLE == ROLE_SERVER
extern NtfyClient ntfy;
extern DataConnState gData;
#endif

// ─── Authorized Phone BLE Keyring (Supabase -> Server -> Monitor) ─
static AuthBleKeyEntry gBleKeyring[MAX_AUTH_BLE_KEYS];
static int gBleKeyCount = 0;
static uint32_t gBleKeyringVersion = 0;
static bool gBleKeyringLoadedOnce = false;

// Anti-replay state across deep-sleep cycles (RTC fast RAM + NVS monotonic floor for cold boots).
RTC_DATA_ATTR static uint32_t gRtcReplayTags[MAX_AUTH_BLE_KEYS] = {0};
RTC_DATA_ATTR static uint32_t gRtcReplayLastStep[MAX_AUTH_BLE_KEYS] = {0};
static uint32_t gNvsFloorStep30s = 0;
static bool gNvsFloorLoaded = false;

/**
 * @brief Lazily loads the persistent 30-second TOTP replay floor from NVS once per boot.
 */
static void ensureBleReplayFloorLoaded() {
    if (gNvsFloorLoaded) return;
    gNvsFloorLoaded = true;
    Preferences prefs;
    if (prefs.begin("boss_cfg", true)) {
        gNvsFloorStep30s = prefs.getUInt("totp_floor", 0);
        prefs.end();
    }
}

/**
 * @brief Periodically checkpoints the accepted TOTP step to NVS to bound cold-boot replay windows.
 *
 * Writes only once every 60 steps (30 minutes) to minimize flash wear.
 *
 * @param acceptedStep Verified 30-second epoch step from a valid 0xBEE5 packet.
 */
static void maybeCheckpointBleReplayFloor(uint32_t acceptedStep) {
    ensureBleReplayFloorLoaded();
    // Write to NVS only every 60 steps (30 minutes) to preserve flash endurance.
    if (acceptedStep >= gNvsFloorStep30s + 60U) {
        gNvsFloorStep30s = acceptedStep;
        Preferences prefs;
        if (prefs.begin("boss_cfg", false)) {
            prefs.putUInt("totp_floor", gNvsFloorStep30s);
            prefs.end();
        }
    }
}

/**
 * @brief Converts a single ASCII hex character to its 0..15 nibble value, or -1 if invalid.
 */
static int hexNibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/**
 * @brief Decodes a fixed-length hexadecimal string into raw bytes.
 *
 * @param hexStr        Input hex character buffer.
 * @param hexLen        Exact length of `hexStr` (must equal `expectedBytes * 2`).
 * @param outBytes      Destination byte buffer.
 * @param expectedBytes Number of decoded bytes expected.
 * @return true if length and all hex characters are valid.
 */
static bool parseHexBytes(const char* hexStr, size_t hexLen, uint8_t* outBytes, size_t expectedBytes) {
    if (!hexStr || hexLen != expectedBytes * 2) return false;
    for (size_t i = 0; i < expectedBytes; i++) {
        int hi = hexNibble(hexStr[i * 2]);
        int lo = hexNibble(hexStr[i * 2 + 1]);
        if (hi < 0 || lo < 0) return false;
        outBytes[i] = static_cast<uint8_t>((hi << 4) | lo);
    }
    return true;
}

/**
 * @brief Serializes the in-memory BLE keyring to JSON and saves it XTEA-encrypted in NVS.
 */
static void saveBleKeyringToNvs() {
    JsonDocument doc;
    doc["ver"] = gBleKeyringVersion;
    JsonArray arr = doc["keys"].to<JsonArray>();
    for (int i = 0; i < gBleKeyCount; i++) {
        JsonObject o = arr.add<JsonObject>();
        o["t"] = gBleKeyring[i].tagHex;
        char secHex[33];
        for (int b = 0; b < 16; b++) {
            snprintf(&secHex[b * 2], 3, "%02X", gBleKeyring[i].secret[b]);
        }
        secHex[32] = '\0';
        o["s"] = secHex;
        o["r"] = String(gBleKeyring[i].role);
        o["n"] = gBleKeyring[i].name;
    }
    String raw;
    serializeJson(doc, raw);
    xteaSavePref("boss_cfg", "ble_keys_enc", raw);
}

/**
 * @brief Loads the XTEA-encrypted BLE keyring from NVS and applies it to RAM.
 */
static void loadBleKeyringFromNvs() {
    gBleKeyringLoadedOnce = true;
    String raw = xteaLoadPref("boss_cfg", "ble_keys_enc");
    raw.trim();
    if (raw.length() < 10) return;
    applyAuthorizedBleKeysJsonPayload(raw);
}

/**
 * @brief Ensures the BLE keyring has been loaded from NVS at least once this boot.
 */
void ensureBleKeyringLoaded() {
    if (!gBleKeyringLoadedOnce) {
        loadBleKeyringFromNvs();
    }
}

/**
 * @brief Returns the currently active BLE keyring version number.
 */
uint32_t getAuthorizedBleKeysVersion() {
    return gBleKeyringVersion;
}

/**
 * @brief Returns the number of authorized phone keys currently loaded in RAM.
 */
int getAuthorizedBleKeyCount() {
    return gBleKeyCount;
}

/**
 * @brief Parses a keyring JSON payload (from Supabase or NVS) and updates the active keyring.
 *
 * Preserves per-tag `lastAcceptedStep` anti-replay state across keyring refreshes
 * and persists the updated keyring to XTEA-encrypted NVS.
 *
 * @param jsonBody Raw JSON string containing `ver` and `keys` array (or `unchanged: true`).
 * @return true if the payload was valid and applied (or already up to date).
 */
bool applyAuthorizedBleKeysJsonPayload(const String& jsonBody) {
    int braceIdx = jsonBody.indexOf('{');
    if (braceIdx < 0) return false;
    String cleanJson = jsonBody.substring(braceIdx);
    int lastBrace = cleanJson.lastIndexOf('}');
    if (lastBrace > 0) {
        cleanJson = cleanJson.substring(0, lastBrace + 1);
    }

    JsonDocument doc;
    if (deserializeJson(doc, cleanJson)) return false;

    uint32_t newVer = doc["ver"] | 0;
    bool unchanged = doc["unchanged"] | false;
    if (unchanged && newVer == gBleKeyringVersion) {
        return true;
    }
    if (!doc["keys"].is<JsonArray>()) {
        return false;
    }

    JsonArray arr = doc["keys"].as<JsonArray>();
    AuthBleKeyEntry tempRing[MAX_AUTH_BLE_KEYS];
    int count = 0;

    for (JsonObject item : arr) {
        if (count >= MAX_AUTH_BLE_KEYS) break;
        String tHex = item["t"] | "";
        String sHex = item["s"] | "";
        String roleStr = item["r"] | "S";
        String nameStr = item["n"] | "Mehesz";
        tHex.trim();
        sHex.trim();
        tHex.toUpperCase();
        sHex.toUpperCase();

        if (tHex.length() != 8 || sHex.length() != 32) continue;
        AuthBleKeyEntry& e = tempRing[count];
        memset(&e, 0, sizeof(AuthBleKeyEntry));
        if (!parseHexBytes(tHex.c_str(), 8, e.tagBytes, 4)) continue;
        if (!parseHexBytes(sHex.c_str(), 32, e.secret, 16)) continue;

        strncpy(e.tagHex, tHex.c_str(), 8);
        e.tagHex[8] = '\0';
        e.role = roleStr.length() > 0 ? roleStr[0] : 'S';
        strncpy(e.name, nameStr.c_str(), sizeof(e.name) - 1);
        e.name[sizeof(e.name) - 1] = '\0';
        e.lastAcceptedStep = 0;

        for (int prev = 0; prev < gBleKeyCount; prev++) {
            if (memcmp(gBleKeyring[prev].tagBytes, e.tagBytes, 4) == 0) {
                e.lastAcceptedStep = gBleKeyring[prev].lastAcceptedStep;
                break;
            }
        }
        count++;
    }

    memcpy(gBleKeyring, tempRing, sizeof(tempRing));
    gBleKeyCount = count;
    if (newVer > 0) {
        gBleKeyringVersion = newVer;
    }
    saveBleKeyringToNvs();
    diagAdd("[BLE-KULCSOK] Frissítve: " + String(gBleKeyCount) + " jogosult telefon (ver=" + String(gBleKeyringVersion) + ")");
    return true;
}

// Maximum 1 key per page to stay safely within the 250-byte ESP-NOW frame limit.
/**
 * @brief Exports a single-key paginated JSON chunk for over-the-air keyring sync to monitors.
 *
 * @param clientKnownVer Keyring version already held by the target monitor.
 * @param pageIndex      Zero-based page index requested for this sync step.
 * @param outTotalPages  Optional output receiving total page count (0 if already synced).
 * @return Compact JSON string, or empty String if no update is required.
 */
String exportCompactBleKeyChunkJson(uint32_t clientKnownVer, uint8_t pageIndex, uint8_t* outTotalPages) {
    if (gBleKeyringVersion == 0 || clientKnownVer == gBleKeyringVersion) {
        if (outTotalPages) *outTotalPages = 0;
        return "";
    }
    const uint8_t perPage = 1;
    uint8_t totalPages = (gBleKeyCount == 0) ? 1 : static_cast<uint8_t>((gBleKeyCount + perPage - 1) / perPage);
    if (outTotalPages) *outTotalPages = totalPages;
    uint8_t page = pageIndex % totalPages;

    JsonDocument doc;
    doc["kv"] = gBleKeyringVersion;
    doc["kp"] = page;
    doc["kt"] = totalPages;
    JsonArray arr = doc["k"].to<JsonArray>();

    int startIdx = page * perPage;
    for (int i = startIdx; i < gBleKeyCount && i < startIdx + perPage; i++) {
        JsonObject o = arr.add<JsonObject>();
        o["t"] = gBleKeyring[i].tagHex;
        char secHex[33];
        for (int b = 0; b < 16; b++) {
            snprintf(&secHex[b * 2], 3, "%02X", gBleKeyring[i].secret[b]);
        }
        secHex[32] = '\0';
        o["s"] = secHex;
        o["r"] = String(gBleKeyring[i].role);
    }

    String out;
    serializeJson(doc, out);
    return out;
}

// Staging buffer kept in RTC RAM so multi-page BLE key sync survives deep-sleep cycles.
RTC_DATA_ATTR static uint32_t s_bleStagingVer = 0;
RTC_DATA_ATTR static uint16_t s_bleStagingPagesMask = 0;
RTC_DATA_ATTR static AuthBleKeyEntry s_bleStagingRing[MAX_AUTH_BLE_KEYS];
RTC_DATA_ATTR static int s_bleStagingCount = 0;

/**
 * @brief Ingests one paginated BLE key chunk from a server `comm_ack` on a monitor node.
 *
 * Accumulates pages in RTC RAM across deep-sleep wakeups until all `kt` pages for
 * version `kv` have arrived, then commits the complete keyring to RAM and NVS.
 *
 * @param ackJson Decrypted `comm_ack` JSON payload from the server.
 * @return true once all pages of a new keyring version have been assembled and saved.
 */
bool ingestMonitorBleKeyChunkJson(const String& ackJson) {
    if (s_bleStagingCount < 0 || s_bleStagingCount > MAX_AUTH_BLE_KEYS) {
        s_bleStagingVer = 0;
        s_bleStagingPagesMask = 0;
        s_bleStagingCount = 0;
    }

    JsonDocument doc;
    if (deserializeJson(doc, ackJson)) return false;
    if (!doc["k"].is<JsonArray>()) return false;

    uint32_t kv = doc["kv"] | 0;
    uint8_t kp = doc["kp"] | 0;
    uint8_t kt = doc["kt"] | 1;
    if (kv == 0 || kv == gBleKeyringVersion || kt == 0 || kt > MAX_AUTH_BLE_KEYS) return false;

    if (s_bleStagingVer != kv) {
        s_bleStagingVer = kv;
        s_bleStagingPagesMask = 0;
        s_bleStagingCount = 0;
        memset(s_bleStagingRing, 0, sizeof(s_bleStagingRing));
    }

    JsonArray arr = doc["k"].as<JsonArray>();
    for (JsonObject item : arr) {
        String tHex = item["t"] | "";
        String sHex = item["s"] | "";
        String rStr = item["r"] | "S";
        if (tHex.length() != 8 || sHex.length() != 32) continue;

        uint8_t tBytes[4];
        uint8_t sBytes[16];
        if (!parseHexBytes(tHex.c_str(), 8, tBytes, 4)) continue;
        if (!parseHexBytes(sHex.c_str(), 32, sBytes, 16)) continue;

        bool exists = false;
        for (int i = 0; i < s_bleStagingCount; i++) {
            if (memcmp(s_bleStagingRing[i].tagBytes, tBytes, 4) == 0) {
                exists = true;
                break;
            }
        }
        if (!exists && s_bleStagingCount < MAX_AUTH_BLE_KEYS) {
            AuthBleKeyEntry& e = s_bleStagingRing[s_bleStagingCount++];
            strncpy(e.tagHex, tHex.c_str(), 8);
            e.tagHex[8] = '\0';
            memcpy(e.tagBytes, tBytes, 4);
            memcpy(e.secret, sBytes, 16);
            e.role = rStr.length() > 0 ? rStr[0] : 'S';
            snprintf(e.name, sizeof(e.name), "%s_%s", e.role == 'F' ? "Foni" : "Segito", e.tagHex);
            e.lastAcceptedStep = 0;
        }
    }

    if (kp >= kt || kp >= 16 || kt > 16) {
        return false;
    }
    s_bleStagingPagesMask |= static_cast<uint16_t>(1U << kp);
    uint16_t expectedMask = static_cast<uint16_t>((1U << kt) - 1U);
    if ((s_bleStagingPagesMask & expectedMask) == expectedMask) {
        memcpy(gBleKeyring, s_bleStagingRing, sizeof(s_bleStagingRing));
        gBleKeyCount = s_bleStagingCount;
        gBleKeyringVersion = kv;
        saveBleKeyringToNvs();
        s_bleStagingVer = 0;
        s_bleStagingPagesMask = 0;
        s_bleStagingCount = 0;
        return true;
    }
    return false;
}

/**
 * @brief Packs a 4-byte BLE key tag into a big-endian uint32_t for RTC replay lookup.
 */
static uint32_t tagBytesToU32(const uint8_t tag[4]) {
    return (static_cast<uint32_t>(tag[0]) << 24) |
           (static_cast<uint32_t>(tag[1]) << 16) |
           (static_cast<uint32_t>(tag[2]) << 8)  |
           static_cast<uint32_t>(tag[3]);
}

/**
 * @brief Reads the last accepted TOTP step for a keyring slot from RTC retention memory.
 */
static uint32_t getRtcLastAcceptedStepForSlot(int idx, const uint8_t tag[4]) {
    if (idx < 0 || idx >= MAX_AUTH_BLE_KEYS) return 0;
    uint32_t t32 = tagBytesToU32(tag);
    if (gRtcReplayTags[idx] == t32) {
        return gRtcReplayLastStep[idx];
    }
    return 0;
}

/**
 * @brief Records the latest accepted TOTP step for a keyring slot in RTC retention memory.
 */
static void setRtcLastAcceptedStepForSlot(int idx, const uint8_t tag[4], uint32_t step) {
    if (idx < 0 || idx >= MAX_AUTH_BLE_KEYS) return;
    gRtcReplayTags[idx] = tagBytesToU32(tag);
    gRtcReplayLastStep[idx] = step;
}

/**
 * @brief Verifies a 0xBEE5 BLE manufacturer packet carrying a TOTP HMAC-SHA256 tag.
 *
 * Packet layout (14+ bytes): `[0xE5, 0xBE] + tag[4] + step30s_be[4] + hmac_prefix[4]`.
 * Enforces an epoch floor (>= 2024-01-01 and > NVS floor), +/-3 min clock skew
 * tolerance when system time is synced, strict monotonic step progression per tag
 * (anti-replay across deep sleep), and constant-time 32-bit HMAC prefix comparison.
 *
 * @param mfgData Raw BLE manufacturer-specific advertisement bytes.
 * @param outWho  Optional output populated with the matched owner name and tag hex.
 * @return true if the packet is authentic and fresh.
 */
static bool verifyBleManufacturerPacket(const std::string& mfgData, String* outWho) {
    if (mfgData.size() < 14 || gBleKeyCount <= 0) return false;
    const uint8_t* p = reinterpret_cast<const uint8_t*>(mfgData.data());
    if (p[0] != 0xE5 || p[1] != 0xBE) return false;

    ensureBleReplayFloorLoaded();

    const uint8_t* payload = p + 2;
    uint32_t step30s = (static_cast<uint32_t>(payload[4]) << 24) |
                       (static_cast<uint32_t>(payload[5]) << 16) |
                       (static_cast<uint32_t>(payload[6]) << 8)  |
                       static_cast<uint32_t>(payload[7]);

    // Reject TOTP packets dated before 2024-01-01 or below the NVS monotonic floor even if clock is unsynced.
    if (step30s <= 56802240UL || (gNvsFloorStep30s > 0 && step30s <= gNvsFloorStep30s)) {
        return false;
    }

    time_t nowUtc = time(nullptr);
    bool hasSyncedClock = (nowUtc > 1704067200L);

    for (int i = 0; i < gBleKeyCount; i++) {
        AuthBleKeyEntry& key = gBleKeyring[i];
        if (memcmp(key.tagBytes, payload, 4) != 0) continue;

        uint32_t prevStep = key.lastAcceptedStep;
        uint32_t rtcStep = getRtcLastAcceptedStepForSlot(i, key.tagBytes);
        if (rtcStep > prevStep) prevStep = rtcStep;

        if (hasSyncedClock) {
            uint32_t expectedStep = static_cast<uint32_t>(static_cast<uint64_t>(nowUtc) / 30ULL);
            int32_t diff = static_cast<int32_t>(step30s) - static_cast<int32_t>(expectedStep);
            if (diff < -6 || diff > 6) {
                return false;
            }
        }
        if (prevStep > 0 && step30s <= prevStep) {
            return false;
        }

        uint8_t digest[32];
        mbedtls_md_context_t ctx;
        mbedtls_md_init(&ctx);
        const mbedtls_md_info_t* info = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
        if (mbedtls_md_setup(&ctx, info, 1) == 0) {
            mbedtls_md_hmac_starts(&ctx, key.secret, 16);
            mbedtls_md_hmac_update(&ctx, payload, 8);
            mbedtls_md_hmac_finish(&ctx, digest);
        }
        mbedtls_md_free(&ctx);

        // Constant-time comparison of the 4-byte truncated HMAC-SHA256 tag.
        uint8_t diffBits = (digest[0] ^ payload[8]) |
                           (digest[1] ^ payload[9]) |
                           (digest[2] ^ payload[10]) |
                           (digest[3] ^ payload[11]);
        if (diffBits == 0) {
            key.lastAcceptedStep = step30s;
            setRtcLastAcceptedStepForSlot(i, key.tagBytes, step30s);
            maybeCheckpointBleReplayFloor(step30s);
            if (outWho) {
                *outWho = String(key.name) + " (" + String(key.tagHex) + ")";
            }
            return true;
        }
    }
    return false;
}

static volatile bool gPassiveBlePhoneFound = false;
static String gPassiveBleMatchedWho = "";
static int8_t gPassiveBleMinRssi = -75;

/**
 * @brief NimBLE scan callback verifying 0xBEE5 cryptographic phone advertisements above min RSSI.
 */
class PassiveBossPhoneScanCallbacks : public NimBLEAdvertisedDeviceCallbacks {
    void onResult(NimBLEAdvertisedDevice* dev) override {
        if (!dev || gPassiveBlePhoneFound) return;
        if (dev->getRSSI() < gPassiveBleMinRssi) return;

        // SEC-FW-02: Only the cryptographic 0xBEE5 TOTP HMAC-SHA256 beacon is accepted
        // (unauthenticated plain BLE device names/keywords are no longer trusted).
        if (!dev->haveManufacturerData()) return;
        String who;
        if (verifyBleManufacturerPacket(dev->getManufacturerData(), &who)) {
            gPassiveBleMatchedWho = who;
            gPassiveBlePhoneFound = true;
        }
    }
};

static PassiveBossPhoneScanCallbacks gPassiveScanCb;
static void onPassiveBleScanDone(NimBLEScanResults) {}

/**
 * @brief Scans nearby BLE advertisements for an authorized 0xBEE5 boss/helper phone.
 *
 * Initializes NimBLE temporarily on ROLE_MONITOR if not yet initialized and tears
 * it down afterwards to conserve power/RAM before returning to deep sleep.
 *
 * @param scanDurationMs Maximum scan duration in milliseconds.
 * @param minRssi        Minimum RSSI threshold in dBm (e.g., -75) to require close proximity.
 * @param outMatchedWho  Optional output string receiving the matched user label.
 * @return true if a valid 0xBEE5 TOTP beacon was verified within the scan window.
 */
bool scanForAuthorizedBlePhone(uint32_t scanDurationMs, int8_t minRssi, String* outMatchedWho) {
    ensureBleKeyringLoaded();
    if (gBleKeyCount <= 0) return false;

    bool initializedLocally = false;
    if (!NimBLEDevice::getInitialized()) {
        NimBLEDevice::init("");
        initializedLocally = true;
    }

    gPassiveBlePhoneFound = false;
    gPassiveBleMatchedWho = "";
    gPassiveBleMinRssi = minRssi;

    NimBLEScan* pScan = NimBLEDevice::getScan();
    pScan->setAdvertisedDeviceCallbacks(&gPassiveScanCb, true);
    pScan->setActiveScan(true);
    pScan->setInterval(45);
    pScan->setWindow(40);

    uint32_t durSec = (scanDurationMs + 999UL) / 1000UL;
    if (durSec < 1) durSec = 1;
    pScan->start(durSec, onPassiveBleScanDone, false);

    unsigned long t0 = millis();
    while ((millis() - t0) < scanDurationMs && !gPassiveBlePhoneFound) {
        delay(15);
    }

    pScan->stop();
    pScan->clearResults();

#if CURRENT_DEVICE_ROLE == ROLE_MONITOR
    if (initializedLocally) {
        NimBLEDevice::deinit(true);
    }
#else
    (void)initializedLocally;
#endif

    if (gPassiveBlePhoneFound) {
        if (outMatchedWho) *outMatchedWho = gPassiveBleMatchedWho;
        return true;
    }
    return false;
}

/**
 * @brief Broadcasts a short non-connectable 0xBEE7 BLE motion ping for an explicit 6-byte MAC.
 *
 * Payload format after 2-byte little-endian Company ID (0xE7, 0xBE):
 *   [0..5]  : 6-byte monitor Wi-Fi STA MAC address (matches HiveData.id in the mobile app)
 *   [6]     : 0x01 (confirmed movement while authorized phone is present)
 *   [7..8]  : uint16_t big-endian tilt angle in 0.1 deg units (0..1800)
 *   [9..10] : uint16_t big-endian monotonic motion sequence number
 */
static void broadcastAuthorizedMotionPingBleForMac(
    const uint8_t staMac[6],
    float tiltDeg,
    uint16_t eventSeq,
    uint32_t burstMs
) {
    if (!staMac || burstMs == 0) return;

    float clampedTilt = tiltDeg;
    if (!isfinite(clampedTilt) || clampedTilt < 0.0f) clampedTilt = 0.0f;
    if (clampedTilt > 180.0f) clampedTilt = 180.0f;
    uint16_t tiltTenths = static_cast<uint16_t>(clampedTilt * 10.0f + 0.5f);

    uint8_t mfg[13];
    mfg[0]  = static_cast<uint8_t>(MOTION_BLE_MANUFACTURER_ID & 0xFF);
    mfg[1]  = static_cast<uint8_t>((MOTION_BLE_MANUFACTURER_ID >> 8) & 0xFF);
    memcpy(&mfg[2], staMac, 6);
    mfg[8]  = 0x01;
    mfg[9]  = static_cast<uint8_t>((tiltTenths >> 8) & 0xFF);
    mfg[10] = static_cast<uint8_t>(tiltTenths & 0xFF);
    mfg[11] = static_cast<uint8_t>((eventSeq >> 8) & 0xFF);
    mfg[12] = static_cast<uint8_t>(eventSeq & 0xFF);

    bool initializedLocally = false;
    if (!NimBLEDevice::getInitialized()) {
        NimBLEDevice::init("");
        initializedLocally = true;
    }

    NimBLEAdvertising* pAdv = NimBLEDevice::getAdvertising();
    pAdv->stop();

    NimBLEAdvertisementData advData;
    advData.setFlags(0x06);
    advData.setManufacturerData(std::string(reinterpret_cast<const char*>(mfg), sizeof(mfg)));

    pAdv->setAdvertisementData(advData);
    pAdv->setAdvertisementType(BLE_GAP_CONN_MODE_NON);
    // 20..30 ms advertising interval so a nearby phone receives ~15 packets within 380 ms.
    pAdv->setMinInterval(0x0020);
    pAdv->setMaxInterval(0x0030);
    pAdv->start();

    delay(burstMs);
    pAdv->stop();

#if CURRENT_DEVICE_ROLE == ROLE_MONITOR
    if (initializedLocally) {
        NimBLEDevice::deinit(true);
    }
#else
    (void)initializedLocally;
#endif
}

/**
 * @brief Broadcasts a short non-connectable 0xBEE7 BLE motion ping using this node's Wi-Fi STA MAC.
 */
void broadcastAuthorizedMotionPingBle(float tiltDeg, uint16_t eventSeq, uint32_t burstMs) {
    uint8_t staMac[6] = {0};
    esp_read_mac(staMac, ESP_MAC_WIFI_STA);
    broadcastAuthorizedMotionPingBleForMac(staMac, tiltDeg, eventSeq, burstMs);
}

/**
 * @brief Parses a 17-char colon-delimited MAC ("AA:BB:CC:DD:EE:FF") into 6 raw bytes.
 */
static bool parseColonMac6(const String& macStr, uint8_t out6[6]) {
    if (macStr.length() != 17) return false;
    for (int i = 0; i < 6; i++) {
        if (i > 0 && macStr[i * 3 - 1] != ':') return false;
        int hi = hexNibble(macStr[i * 3]);
        int lo = hexNibble(macStr[i * 3 + 1]);
        if (hi < 0 || lo < 0) return false;
        out6[i] = static_cast<uint8_t>((hi << 4) | lo);
    }
    return true;
}

// ─── BLE GATT Server State Variables ────────────────────────
static NimBLEServer* pServer = nullptr;
static NimBLECharacteristic* pTxCharacteristic = nullptr;
static NimBLECharacteristic* pRxCharacteristic = nullptr;

static bool gBleActive = false;
static bool gDeviceConnected = false;
static unsigned long gBleTimeout = 0;
static unsigned long gLastLivePush = 0;
static String gBleDeviceName = "BeeServer";

// ─── "Boss on Site" Maintenance & Pre-Alarm State Machine ───
static String gBossSecret = "";
static String gCurrentNonce = "";
static volatile bool gCurrentBleConnAuthed = false;
static volatile bool gBleSendWelcomeChallenge = false;

struct BleRxQueueItem {
    uint16_t len;
    char payload[512];
};
static QueueHandle_t sBleRxQueue = nullptr;
static unsigned long gBossMaintenanceUntilMs = 0;
static bool gBossMaintenanceActiveFlag = false;
static String gBossAuthSourceTag = "none";

static bool gPendingAlarmActive = false;
static unsigned long gPendingAlarmDeadlineMs = 0;
static String gPendingAlarmMac = "";
static String gPendingAlarmReason = "";
static float gPendingAlarmTiltDeg = 0.0f;

/**
 * @brief Generates a 64-bit hardware-PRNG hex nonce for HMAC challenge-response auth.
 */
static String generateRandomNonce() {
    uint32_t r1 = esp_random();
    uint32_t r2 = esp_random() ^ millis();
    char buf[20];
    snprintf(buf, sizeof(buf), "%08X%08X", (unsigned int)r1, (unsigned int)r2);
    return String(buf);
}

/**
 * @brief Returns the active challenge nonce, generating one if uninitialized.
 */
String getCurrentBossNonce() {
    if (gCurrentNonce.length() < 8) {
        gCurrentNonce = generateRandomNonce();
    }
    return gCurrentNonce;
}

/**
 * @brief Returns the advertised BLE server name (e.g., `BeeServer_XXXX`).
 */
String getBleServerName() {
    return gBleDeviceName;
}

/**
 * @brief Computes lowercase hexadecimal HMAC-SHA256(secret, message) using mbedTLS.
 *
 * @param secret  Shared HMAC secret string.
 * @param message Challenge payload (typically the current nonce).
 * @return 64-character lowercase hex HMAC digest.
 */
String computeHmacSha256Hex(const String& secret, const String& message) {
    uint8_t hmacOut[32];
    mbedtls_md_context_t ctx;
    mbedtls_md_init(&ctx);
    const mbedtls_md_info_t* info = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    if (mbedtls_md_setup(&ctx, info, 1) == 0) {
        mbedtls_md_hmac_starts(
            &ctx,
            reinterpret_cast<const unsigned char*>(secret.c_str()),
            secret.length()
        );
        mbedtls_md_hmac_update(
            &ctx,
            reinterpret_cast<const unsigned char*>(message.c_str()),
            message.length()
        );
        mbedtls_md_hmac_finish(&ctx, hmacOut);
    }
    mbedtls_md_free(&ctx);

    char hex[65];
    for (int i = 0; i < 32; i++) {
        snprintf(&hex[i * 2], 3, "%02x", hmacOut[i]);
    }
    hex[64] = '\0';
    return String(hex);
}

/**
 * @brief Compares two 64-character hex digests in constant time (case-insensitive).
 */
static bool constantTimeHexEquals(const String& a, const String& b) {
    if (a.length() != 64 || b.length() != 64) return false;
    uint8_t diff = 0;
    for (int i = 0; i < 64; i++) {
        char ca = tolower(static_cast<unsigned char>(a[i]));
        char cb = tolower(static_cast<unsigned char>(b[i]));
        diff |= static_cast<uint8_t>(ca ^ cb);
    }
    return diff == 0;
}

static bool gBossSecretLoaded = false;

/**
 * @brief Generates a random 128-bit hex secret via hardware RNG on first boot.
 */
static String generateInitialDeviceSecret() {
    uint32_t r[4] = { esp_random(), esp_random(), esp_random(), esp_random() };
    char hex[33];
    snprintf(hex, sizeof(hex), "%08X%08X%08X%08X",
             (unsigned int)r[0], (unsigned int)r[1], (unsigned int)r[2], (unsigned int)r[3]);
    return String(hex);
}

/**
 * @brief Loads the boss HMAC secret from XTEA-encrypted NVS, generating one if absent/legacy.
 */
void ensureBossSecretLoaded() {
    if (gBossSecretLoaded) return;
    gBossSecretLoaded = true;
    String storedSecret = xteaLoadPref("boss_cfg", "secret_enc");
    storedSecret.trim();
    if (storedSecret.length() >= 8 && storedSecret != "KB_FONI_2026_SECRET") {
        gBossSecret = storedSecret;
    } else {
        gBossSecret = generateInitialDeviceSecret();
        xteaSavePref("boss_cfg", "secret_enc", gBossSecret);
    }
}

/**
 * @brief Returns the active boss HMAC secret, loading/initializing it if needed.
 */
String getBossSecret() {
    ensureBossSecretLoaded();
    return gBossSecret;
}

/**
 * @brief Persists a new boss HMAC secret (min 6 chars) to XTEA-encrypted NVS.
 */
void saveBossSecret(const String& secret) {
    String clean = secret;
    clean.trim();
    if (clean.length() < 6) return;
    if (gBossSecretLoaded && clean == gBossSecret) return;
    gBossSecret = clean;
    gBossSecretLoaded = true;
    xteaSavePref("boss_cfg", "secret_enc", gBossSecret);
    diagAdd("[FŐNI] Új fix BLE / HMAC titkos kulcs elmentve (XTEA NVS).");
}

/**
 * @brief Checks whether boss maintenance mode is currently active and unexpired.
 *
 * Automatically clears the flag and logs restoration of armed security when the
 * maintenance window expires.
 */
bool isBossMaintenanceActive() {
    if (!gBossMaintenanceActiveFlag) return false;
    if ((long)(gBossMaintenanceUntilMs - millis()) <= 0) {
        gBossMaintenanceActiveFlag = false;
        gBossAuthSourceTag = "none";
        diagAdd("[FŐNI] Karbantartási időablak lejárt – éles védelem visszaállt.");
        return false;
    }
    return true;
}

/**
 * @brief Returns remaining seconds in the current boss maintenance window (0 if inactive).
 */
uint32_t getBossMaintenanceRemainingSec() {
    if (!isBossMaintenanceActive()) return 0;
    long remMs = (long)(gBossMaintenanceUntilMs - millis());
    return remMs > 0 ? static_cast<uint32_t>(remMs / 1000L) : 0;
}

/**
 * @brief Returns the source tag that authorized the active maintenance window, or `"none"`.
 */
String getBossAuthSource() {
    return isBossMaintenanceActive() ? gBossAuthSourceTag : String("none");
}

/**
 * @brief Enables boss maintenance mode for `durationSec` (clamped to [60, 14400] s).
 *
 * Cancels any pending pre-alarm so an authorized beekeeper inspecting hives does
 * not trigger a theft alert.
 *
 * @param durationSec Requested maintenance duration in seconds.
 * @param sourceTag   Audit label describing the authorization source (e.g., `"hall_magnet"`).
 */
void activateBossMaintenanceMode(uint32_t durationSec, const String& sourceTag) {
    if (durationSec < 60) durationSec = 60;
    if (durationSec > 14400) durationSec = 14400;
    gBossMaintenanceActiveFlag = true;
    gBossMaintenanceUntilMs = millis() + (durationSec * 1000UL);
    gBossAuthSourceTag = sourceTag;

    if (gPendingAlarmActive) {
        gPendingAlarmActive = false;
        diagAdd("[FŐNI] Függő riasztás (" + gPendingAlarmMac + ") TÖRÖLVE – Főni azonosítva (" + sourceTag + ")!");
    } else {
        diagAdd("[FŐNI] Karbantartási mód AKTÍV (" + String(durationSec / 60) + " perc, forrás: " + sourceTag + ").");
    }
}

/**
 * @brief Immediately terminates boss maintenance mode and re-arms movement alerts.
 */
void clearBossMaintenanceMode() {
    gBossMaintenanceActiveFlag = false;
    gBossMaintenanceUntilMs = 0;
    gBossAuthSourceTag = "none";
    diagAdd("[FŐNI] Karbantartási mód kézzel lezárva – éles védelem aktív!");
}

/**
 * @brief Verifies a client's single-use nonce and HMAC-SHA256 response, activating boss mode on success.
 *
 * Always rotates `gCurrentNonce` after each verification attempt to prevent replay.
 *
 * @param clientNonce   Nonce echoed by the BLE client.
 * @param clientHmacHex 64-char hex HMAC-SHA256(gBossSecret, expectedNonce).
 * @param durationSec   Requested maintenance duration in seconds (defaults to 1800 if 0).
 * @param sourceTag     Audit label for the authentication source.
 * @return true if both nonce and constant-time HMAC matched.
 */
bool verifyAndActivateBossAuth(
    const String& clientNonce,
    const String& clientHmacHex,
    uint32_t durationSec,
    const String& sourceTag
) {
    String expectedNonce = getCurrentBossNonce();
    if (clientNonce.length() < 8 || clientNonce != expectedNonce) {
        diagAdd("[FŐNI] Érvénytelen / lejárt nonce (" + sourceTag + ")!");
        gCurrentNonce = generateRandomNonce();
        return false;
    }

    String expectedHmac = computeHmacSha256Hex(gBossSecret, expectedNonce);
    gCurrentNonce = generateRandomNonce();

    if (!constantTimeHexEquals(clientHmacHex, expectedHmac)) {
        diagAdd("[FŐNI] Hibás HMAC aláírás (" + sourceTag + ") – hozzáférés megtagadva!");
        return false;
    }

    activateBossMaintenanceMode(durationSec > 0 ? durationSec : 1800, sourceTag);
    return true;
}

// ─── Data Mule Local Telemetry & Config Exchange ────────────

/**
 * @brief Serializes all cached node telemetry (`gRadioNodes`) into a `mule_bundle` JSON payload.
 *
 * Used by the mobile app over BLE GATT to collect hive telemetry in areas without
 * cellular coverage.
 *
 * @return JSON string containing server status and per-node measurements.
 */
String buildDataMuleJson() {
    JsonDocument doc;
    doc["type"] = "mule_bundle";
    doc["server"] = gBleDeviceName;
    doc["uptime_s"] = millis() / 1000UL;
    doc["boss_present"] = isBossMaintenanceActive();
    doc["boss_rem_s"] = getBossMaintenanceRemainingSec();
    JsonArray arr = doc["nodes"].to<JsonArray>();

    unsigned long nowMs = millis();
    for (int i = 0; i < gRadioNodeCount; i++) {
        JsonObject n = arr.add<JsonObject>();
        n["mac"] = gRadioNodes[i].macAddress;
        n["tp"] = serialized(String(gRadioNodes[i].tempInt, 2));
        n["hm"] = serialized(String(gRadioNodes[i].humidity, 1));
        n["vb"] = serialized(String(gRadioNodes[i].vbat, 2));
        n["age_s"] = (nowMs - gRadioNodes[i].lastSeen) / 1000UL;
        if (gRadioNodes[i].weightKg > 0.0f) {
            n["wt"] = serialized(String(gRadioNodes[i].weightKg, 2));
        }
        if (gRadioNodes[i].audioZcr > 0.0f) {
            n["zcr"] = serialized(String(gRadioNodes[i].audioZcr, 1));
        }
    }

    String out;
    serializeJson(doc, out);
    return out;
}

/**
 * @brief Extracts up to 16 uppercase hex characters from a MAC string for safe LittleFS filenames.
 */
static String sanitizeMacHex(const String& rawMac) {
    String out;
    out.reserve(16);
    for (size_t i = 0; i < rawMac.length() && out.length() < 16; i++) {
        char c = rawMac[i];
        if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f')) {
            out += static_cast<char>(toupper(c));
        }
    }
    return out;
}

/**
 * @brief Saves per-hive configuration received over BLE Data Mule to LittleFS (`/cfg_<MAC>.json`).
 *
 * @param mac         Target monitor MAC address.
 * @param locked      Whether the hive anti-theft lock is armed.
 * @param acousticMin Acoustic sampling interval in minutes (defaults to 60 if 0).
 * @param feedingMode Syrup feeding mode identifier string.
 * @return true if the LittleFS config file was written successfully.
 */
bool applyMuleHiveConfigJson(const String& mac, bool locked, uint16_t acousticMin, const String& feedingMode) {
    String cleanMac = sanitizeMacHex(mac);
    if (cleanMac.length() < 4) return false;
    String fn = "/cfg_" + cleanMac + ".json";

    JsonDocument doc;
    doc["mac"] = mac;
    doc["locked"] = locked;
    doc["acoustic_min"] = acousticMin > 0 ? acousticMin : 60;
    doc["feeding_mode"] = feedingMode;
    doc["updated_ms"] = millis();

    File f = LittleFS.open(fn, FILE_WRITE);
    if (!f) return false;
    serializeJson(doc, f);
    f.close();
    diagAdd("[MULE] Kaptárkonfig frissítve telefonról: " + mac + " (lakat=" + String(locked ? "1" : "0") + ")");
    return true;
}

/**
 * @brief Reads persisted per-hive Data Mule settings from LittleFS if present.
 *
 * @param mac            Target monitor MAC address.
 * @param outLocked      Optional output for hive lock state.
 * @param outAcousticMin Optional output for acoustic interval in minutes.
 * @return true if a valid config file existed and parsed cleanly.
 */
bool getMuleHiveConfig(const String& mac, bool* outLocked, uint16_t* outAcousticMin) {
    String cleanMac = sanitizeMacHex(mac);
    if (cleanMac.length() < 4) return false;
    String fn = "/cfg_" + cleanMac + ".json";
    if (!LittleFS.exists(fn)) return false;
    File f = LittleFS.open(fn, FILE_READ);
    if (!f) return false;
    JsonDocument doc;
    DeserializationError err = deserializeJson(doc, f);
    f.close();
    if (err) return false;
    if (outLocked) *outLocked = doc["locked"] | false;
    if (outAcousticMin) *outAcousticMin = doc["acoustic_min"] | 60;
    return true;
}

// ─── Monitor Movement / Tilt Pre-Alarm State Machine ────────

/**
 * @brief Evaluates a hive movement/tilt event before escalating to a full theft alert.
 *
 * First checks if boss maintenance mode is already active (extending it if < 15 min
 * remain). Next performs a 1.2 s 0xBEE5 BLE scan for a nearby authorized phone. If
 * none is found, arms a 5.5 s pending pre-alarm and opens a 20 s BLE GATT window so
 * the app or Supabase presence check (evaluated in `bleLoop()`) can still suppress it.
 *
 * @param monitorMac  MAC address of the triggered monitor node.
 * @param alertReason Human-readable trigger reason.
 * @param tiltDeg     Measured tilt angle in degrees.
 */
void triggerMonitorMovementAlert(
    const String& monitorMac,
    const String& alertReason,
    float tiltDeg
) {
    static uint16_t sServerMotionRelaySeq = 0;

    auto relayAuthorizedMotionToPhone = [&]() {
        ++sServerMotionRelaySeq;
        if (sServerMotionRelaySeq == 0) sServerMotionRelaySeq = 1;
        if (gDeviceConnected) {
            JsonDocument mDoc;
            mDoc["type"] = "hive_motion";
            mDoc["mac"] = monitorMac;
            mDoc["tilt"] = serialized(String(tiltDeg, 1));
            mDoc["seq"] = sServerMotionRelaySeq;
            String out;
            serializeJson(mDoc, out);
            sendBleResponse(out);
        } else if (!gBleActive) {
            uint8_t monMac6[6];
            if (parseColonMac6(monitorMac, monMac6)) {
                broadcastAuthorizedMotionPingBleForMac(monMac6, tiltDeg, sServerMotionRelaySeq, 220);
            }
        }
    };

    if (isBossMaintenanceActive()) {
        if (getBossMaintenanceRemainingSec() < 900) {
            activateBossMaintenanceMode(1800, gBossAuthSourceTag);
        }
        diagAdd("[FŐNI MÓD] Kaptármozgás nyugtázva (" + monitorMac + " - " + alertReason + "), riasztás elnyomva.");
        relayAuthorizedMotionToPhone();
        return;
    }

    String matchedPhone;
    if (scanForAuthorizedBlePhone(1200, -78, &matchedPhone)) {
        activateBossMaintenanceMode(1800, "ble_beacon:" + matchedPhone);
        diagAdd("[FŐNI BLE-JEL] Jogosult telefon a közelben (" + matchedPhone + ") -> riasztás elnyomva (" + monitorMac + ").");
        relayAuthorizedMotionToPhone();
        return;
    }

    gPendingAlarmActive = true;
    gPendingAlarmDeadlineMs = millis() + 5500UL;
    gPendingAlarmMac = monitorMac;
    gPendingAlarmReason = alertReason;
    gPendingAlarmTiltDeg = tiltDeg;
    gCurrentNonce = generateRandomNonce();

    diagAdd("[ELŐRIASZTÁS] Mozgás (" + monitorMac + ": " + alertReason + ") -> 5 mp BLE Főni-keresés...");
    startBlePairingMode(20);
}

// ─── BLE Callbacks (minimal stack usage; work deferred to loopTask) ────────

/**
 * @brief NimBLE server connection callbacks that reset per-connection auth and queue a welcome challenge.
 */
class ServerCallbacks : public NimBLEServerCallbacks {
    void onConnect(NimBLEServer* pServer) override {
        (void)pServer;
        gDeviceConnected = true;
        gCurrentBleConnAuthed = false;
        gBleSendWelcomeChallenge = true;
    }

    void onDisconnect(NimBLEServer* pServer) override {
        (void)pServer;
        gDeviceConnected = false;
        gCurrentBleConnAuthed = false;
    }
};

/**
 * @brief NimBLE RX characteristic write callback; copies incoming commands into `sBleRxQueue`.
 */
class RxCallbacks : public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic* pCharacteristic) override {
        std::string rxValue = pCharacteristic->getValue();
        if (rxValue.empty() || !sBleRxQueue) return;
        BleRxQueueItem item;
        size_t copyLen = rxValue.size();
        if (copyLen >= sizeof(item.payload)) {
            copyLen = sizeof(item.payload) - 1;
        }
        memcpy(item.payload, rxValue.data(), copyLen);
        item.payload[copyLen] = '\0';
        item.len = static_cast<uint16_t>(copyLen);
        xQueueSend(sBleRxQueue, &item, 0);
    }
};

/**
 * @brief Parses and executes a single JSON GATT command received on the NUS RX characteristic.
 *
 * Public commands (`ping`, `get_challenge`, `boss_auth`, `get_status`) operate
 * unauthenticated; privileged commands (`boss_leave`, `mule_pull`, `sync_hive_cfg`,
 * `set_boss_secret`, `set_airtag_key`, `get_airtag_key`, `disconnect`) require
 * `gCurrentBleConnAuthed` set via `boss_auth` on the current BLE connection.
 *
 * @param rawJson Null-terminated JSON command string from `sBleRxQueue`.
 */
static void processSingleBleGattCommand(const char* rawJson) {
    JsonDocument doc;
    DeserializationError error = deserializeJson(doc, rawJson);
    if (error) {
        sendBleResponse("{\"status\":\"error\",\"msg\":\"Invalid JSON\"}");
        return;
    }

    const char* cmd = doc["cmd"] | "";

    if (strcmp(cmd, "ping") == 0) {
        sendBleResponse("{\"status\":\"pong\",\"name\":\"" + gBleDeviceName + "\",\"nonce\":\"" + getCurrentBossNonce() + "\"}");
    }
    else if (strcmp(cmd, "get_challenge") == 0) {
        gCurrentNonce = generateRandomNonce();
        JsonDocument resp;
        resp["status"] = "ok";
        resp["type"] = "challenge";
        resp["nonce"] = gCurrentNonce;
        resp["server"] = gBleDeviceName;
        resp["boss_present"] = isBossMaintenanceActive();
        resp["remaining_sec"] = getBossMaintenanceRemainingSec();
        String out;
        serializeJson(resp, out);
        sendBleResponse(out);
    }
    else if (strcmp(cmd, "boss_auth") == 0) {
        String nonce = doc["nonce"] | "";
        String hmac = doc["hmac"] | "";
        uint32_t durMin = doc["duration_min"] | 30;
        bool ok = verifyAndActivateBossAuth(nonce, hmac, durMin * 60UL, "ble_verified");
        if (ok) {
            gCurrentBleConnAuthed = true;
        }

        JsonDocument resp;
        resp["status"] = ok ? "ok" : "denied";
        resp["type"] = "boss_auth_ack";
        resp["boss_present"] = isBossMaintenanceActive();
        resp["remaining_sec"] = getBossMaintenanceRemainingSec();
        resp["mule_nodes"] = gRadioNodeCount;
        if (!ok) {
            resp["nonce"] = getCurrentBossNonce();
        }
        String out;
        serializeJson(resp, out);
        sendBleResponse(out);
    }
    else if (strcmp(cmd, "boss_leave") == 0) {
        if (!gCurrentBleConnAuthed) {
            sendBleResponse("{\"status\":\"denied\",\"msg\":\"Kapcsolat-szintu boss_auth szukseges!\"}");
            return;
        }
        clearBossMaintenanceMode();
        sendBleResponse("{\"status\":\"ok\",\"boss_present\":false}");
    }
    else if (strcmp(cmd, "mule_pull") == 0) {
        if (!gCurrentBleConnAuthed) {
            sendBleResponse("{\"status\":\"denied\",\"msg\":\"Kapcsolat-szintu boss_auth szukseges!\"}");
            return;
        }
        sendBleResponse(buildDataMuleJson());
    }
    else if (strcmp(cmd, "sync_hive_cfg") == 0) {
        if (!gCurrentBleConnAuthed) {
            sendBleResponse("{\"status\":\"denied\",\"msg\":\"Kapcsolat-szintu boss_auth szukseges!\"}");
            return;
        }
        String mac = doc["mac"] | "";
        bool locked = doc["locked"] | false;
        uint16_t acMin = doc["acoustic_min"] | 60;
        String feedMode = doc["feeding_mode"] | "off";
        bool saved = applyMuleHiveConfigJson(mac, locked, acMin, feedMode);
        sendBleResponse(saved ? "{\"status\":\"ok\",\"type\":\"cfg_ack\"}" : "{\"status\":\"error\"}");
    }
    else if (strcmp(cmd, "set_boss_secret") == 0) {
        if (!gCurrentBleConnAuthed) {
            sendBleResponse("{\"status\":\"denied\"}");
            return;
        }
        String newSec = doc["secret"] | "";
        if (newSec.length() >= 8) {
            saveBossSecret(newSec);
            sendBleResponse("{\"status\":\"ok\",\"type\":\"secret_saved\"}");
        } else {
            sendBleResponse("{\"status\":\"error\",\"msg\":\"Min 8 karakter\"}");
        }
    }
    else if (strcmp(cmd, "set_airtag_key") == 0) {
        if (!gCurrentBleConnAuthed) {
            sendBleResponse("{\"status\":\"denied\"}");
            return;
        }
        String pubHex = doc["pub_hex"] | "";
        uint8_t slot = doc["slot"] | 0;
        bool ok = setAirtagPublicKeyHex(pubHex, slot);
        sendBleResponse(ok ? "{\"status\":\"ok\",\"type\":\"airtag_key_saved\"}" : "{\"status\":\"error\",\"msg\":\"56 hex karakter (28 bajt P-224) szukseges\"}");
    }
    else if (strcmp(cmd, "get_airtag_key") == 0) {
        if (!gCurrentBleConnAuthed) {
            sendBleResponse("{\"status\":\"denied\"}");
            return;
        }
        uint8_t slot = doc["slot"] | 0;
        String privHex;
        String pubHex = getAirtagPublicKeyHex(slot, &privHex);
        JsonDocument resp;
        resp["status"] = "ok";
        resp["type"] = "airtag_key";
        resp["slot"] = slot;
        resp["pub_hex"] = pubHex;
        (void)privHex;
        String out;
        serializeJson(resp, out);
        sendBleResponse(out);
    }
    else if (strcmp(cmd, "get_status") == 0) {
        JsonDocument resp;
        resp["status"] = "ok";
        resp["role"] = CURRENT_DEVICE_ROLE;
        resp["comm_mode"] = IS_WIRED_CAN ? "wired_can" : "wireless";
        resp["uptime"] = millis() / 1000;
        resp["rssi"] = WiFi.RSSI();
        double realVbat = 0.0;
#if defined(PIN_BAT_ADC) && (PIN_BAT_ADC < 6 || PIN_BAT_ADC > 11)
        uint32_t mv = analogReadMilliVolts(PIN_BAT_ADC) * 2UL;
        if (mv >= 2500UL && mv <= 4500UL) {
            realVbat = mv / 1000.0;
        }
#endif
        resp["vbat"] = serialized(String(realVbat, 2));
        resp["boss_present"] = isBossMaintenanceActive();
        resp["remaining_sec"] = getBossMaintenanceRemainingSec();
        resp["mule_nodes"] = gRadioNodeCount;
        String out;
        serializeJson(resp, out);
        sendBleResponse(out);
    }
    else if (strcmp(cmd, "disconnect") == 0) {
        if (!gCurrentBleConnAuthed) {
            sendBleResponse("{\"status\":\"denied\"}");
            return;
        }
        stopBlePairingMode();
    }
}

// ─── Initialization ─────────────────────────────────────────

/**
 * @brief Initializes the BLE GATT server (NUS service), RX queue, boss secret, and keyring.
 *
 * Leaves BLE advertising stopped (stealth mode) until triggered by Hall magnet,
 * serial command, or a monitor movement pre-alarm.
 */
void initBleServer() {
    pinMode(PIN_HALL, INPUT);

    if (!sBleRxQueue) {
        sBleRxQueue = xQueueCreate(4, sizeof(BleRxQueueItem));
    }

    ensureBossSecretLoaded();
    gCurrentNonce = generateRandomNonce();
    loadBleKeyringFromNvs();

    String mac = WiFi.macAddress();
    mac.replace(":", "");
    String suffix = mac.substring(mac.length() - 4);
    suffix.toUpperCase();
    gBleDeviceName = "BeeServer_" + suffix;

    NimBLEDevice::init(gBleDeviceName.c_str());

    NimBLEDevice::setSecurityAuth(true, true, true);
    NimBLEDevice::setSecurityPasskey(123456);
    NimBLEDevice::setSecurityIOCap(BLE_HS_IO_DISPLAY_ONLY);

    pServer = NimBLEDevice::createServer();
    pServer->setCallbacks(new ServerCallbacks());

    NimBLEService* pService = pServer->createService(BLE_SERVICE_UUID);

    pTxCharacteristic = pService->createCharacteristic(
        BLE_CHARACTERISTIC_TX_UUID,
        NIMBLE_PROPERTY::NOTIFY
    );

    pRxCharacteristic = pService->createCharacteristic(
        BLE_CHARACTERISTIC_RX_UUID,
        NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR
    );
    pRxCharacteristic->setCallbacks(new RxCallbacks());

    pService->start();

    NimBLEDevice::getAdvertising()->stop();
    gBleActive = false;

    Serial.println("[BLE] Inicializálva: " + gBleDeviceName + " (Készenlétben, alvó rádióval)");
}

// ─── Pairing and Connection Window Control ──────────────────

/**
 * @brief Opens the BLE advertising window for `durationSec` seconds (extending if already active).
 *
 * @param durationSec Advertising timeout in seconds.
 */
void startBlePairingMode(uint32_t durationSec) {
    unsigned long targetEnd = millis() + (durationSec * 1000UL);
    if (gBleActive) {
        if ((long)(targetEnd - gBleTimeout) > 0) {
            gBleTimeout = targetEnd;
        }
        return;
    }

    gBleActive = true;
    gBleTimeout = targetEnd;
    gCurrentNonce = generateRandomNonce();

    NimBLEAdvertising* pAdvertising = NimBLEDevice::getAdvertising();
    pAdvertising->reset();
    NimBLEDevice::setOwnAddrType(BLE_OWN_ADDR_PUBLIC, false);
    pAdvertising->addServiceUUID(BLE_SERVICE_UUID);
    pAdvertising->setName(gBleDeviceName.c_str());
    pAdvertising->setScanResponse(true);
    pAdvertising->start();

    diagAdd("[BLE] Ablak aktív (" + String(durationSec) + " mp, Stealth).");
}

/**
 * @brief Stops BLE advertising, disconnects any active peer, and returns 2.4 GHz radio to ESP-NOW.
 */
void stopBlePairingMode() {
    // Enforce idle BLE advertising timeout and stream periodic status while connected.
    if (!gBleActive) return;

    NimBLEDevice::getAdvertising()->stop();
    if (pServer && pServer->getConnectedCount() > 0) {
        pServer->disconnect(0);
    }

    gBleActive = false;
    gDeviceConnected = false;

    diagAdd("[BLE] Bluetooth leállítva. 2.4 GHz rádió visszatért az ESP-NOW-hoz.");
}

/**
 * @brief Returns true while the BLE GATT advertising/connection window is active.
 */
bool isBleActive() {
    return gBleActive;
}

/**
 * @brief Returns true while a BLE central (phone) is currently connected.
 */
bool isBleConnected() {
    return gDeviceConnected;
}

/**
 * @brief Sends a JSON payload to the connected BLE peer over the NUS TX characteristic.
 *
 * Splits payloads larger than the negotiated ATT MTU (capped at 180 bytes per chunk)
 * into sequential notifications with a short 10 ms pacing delay.
 *
 * @param json JSON string to transmit.
 */
void sendBleResponse(const String& json) {
    if (!gDeviceConnected || !pTxCharacteristic) return;
    size_t chunkSize = 180;
    if (pServer) {
        uint16_t mtu = pServer->getPeerMTU(0);
        if (mtu > 23) {
            size_t usable = static_cast<size_t>(mtu - 3);
            if (usable < chunkSize) chunkSize = usable;
        }
    }
    const size_t total = json.length();
    if (total <= chunkSize) {
        pTxCharacteristic->setValue(json.c_str());
        pTxCharacteristic->notify();
        return;
    }
    for (size_t offset = 0; offset < total; offset += chunkSize) {
        size_t len = (total - offset > chunkSize) ? chunkSize : (total - offset);
        pTxCharacteristic->setValue(
            reinterpret_cast<const uint8_t*>(json.c_str() + offset),
            len
        );
        pTxCharacteristic->notify();
        if (offset + len < total) {
            delay(10);
        }
    }
}

// ─── Hidden Magnet (Hall / Reed Switch) Detection ──────────

/**
 * @brief Polls `PIN_HALL` for stealth magnet gestures without LED feedback.
 *
 * - Holding the magnet > 1.5 s opens the 180 s BLE pairing window.
 * - Holding > 4.0 s OR performing a double-tap within 4.0 s activates 30-min boss mode.
 */
void checkMagnetTrigger() {
    static unsigned long magnetPressStart = 0;
    static bool bleTriggered = false;
    static bool bossHoldTriggered = false;
    static unsigned long lastShortReleaseMs = 0;

    if (digitalRead(PIN_HALL) == LOW) {
        if (magnetPressStart == 0) {
            magnetPressStart = millis();
            if (lastShortReleaseMs > 0 && (millis() - lastShortReleaseMs) <= 4000UL) {
                lastShortReleaseMs = 0;
                bossHoldTriggered = true;
                activateBossMaintenanceMode(1800, "hall_magnet");
                startBlePairingMode(180);
            }
        } else {
            unsigned long heldMs = millis() - magnetPressStart;
            if (heldMs > 1500UL && !bleTriggered) {
                bleTriggered = true;
                startBlePairingMode(180);
            }
            if (heldMs > 4000UL && !bossHoldTriggered) {
                bossHoldTriggered = true;
                activateBossMaintenanceMode(1800, "hall_magnet");
            }
        }
    } else {
        if (magnetPressStart > 0) {
            unsigned long heldMs = millis() - magnetPressStart;
            if (heldMs >= 250UL && heldMs < 3500UL) {
                lastShortReleaseMs = millis();
            }
        }
        magnetPressStart = 0;
        bleTriggered = false;
        bossHoldTriggered = false;
    }
}

// ─── Main BLE Loop & Pre-Alarm Evaluation ───────────────────

/**
 * @brief Periodic Core 1 BLE service loop handling triggers, RX queue, pre-alarms, and live stream.
 *
 * Polls the Hall magnet, expires boss maintenance mode, sends the welcome HMAC
 * challenge on new connections, drains `sBleRxQueue`, resolves expired pre-alarms
 * (consulting Supabase boss presence before sending a Max-priority Ntfy alert),
 * enforces idle BLE advertising timeout, and pushes `live_stream` updates every 3 s.
 */
void bleLoop() {
    checkMagnetTrigger();
    isBossMaintenanceActive();

    // Send an immediate HMAC challenge when a phone connects.
    if (gBleSendWelcomeChallenge && gDeviceConnected) {
        gBleSendWelcomeChallenge = false;
        gCurrentNonce = generateRandomNonce();
        diagAdd("[BLE] Telefon csatlakozott – HMAC kihívás (nonce) generálva.");
        JsonDocument chDoc;
        chDoc["type"] = "challenge";
        chDoc["nonce"] = gCurrentNonce;
        chDoc["server"] = gBleDeviceName;
        chDoc["boss_present"] = isBossMaintenanceActive();
        chDoc["remaining_sec"] = getBossMaintenanceRemainingSec();
        String out;
        serializeJson(chDoc, out);
        sendBleResponse(out);
    }

    // Drain queued GATT RX writes from NimBLE task context on Core 1.
    if (sBleRxQueue) {
        BleRxQueueItem rxItem;
        while (xQueueReceive(sBleRxQueue, &rxItem, 0) == pdTRUE) {
            processSingleBleGattCommand(rxItem.payload);
        }
    }

    // Evaluate pending movement pre-alarm after the 5.5 s BLE grace period expires.
    if (gPendingAlarmActive) {
        if (isBossMaintenanceActive()) {
            gPendingAlarmActive = false;
        } else if ((long)(millis() - gPendingAlarmDeadlineMs) >= 0) {
            gPendingAlarmActive = false;
            bool suppressedByCloud = false;

#if CURRENT_DEVICE_ROLE == ROLE_SERVER
            bool cloudLocalVerified = false;
            if (gData.active && checkSupabaseBossPresence(&cloudLocalVerified)) {
                if (cloudLocalVerified || fabs(gPendingAlarmTiltDeg) < 40.0f) {
                    suppressedByCloud = true;
                    activateBossMaintenanceMode(1800, "supabase_presence");
                    diagAdd("[FŐNI - SUPABASE] Nyugi, a főni van a telephely közelében! Riasztás elnyomva (" + gPendingAlarmMac + ").");
                }
            }

            if (!suppressedByCloud) {
                String alertMsg = "RIASZTAS! Illetektelen kaptarmozgas/doles (" + gPendingAlarmMac + "): " + gPendingAlarmReason + " (Nincs Foni BLE vagy Supabase jelenlet!)";
                diagAdd("[RIASZTÁS] " + alertMsg);
                if (gData.active && lockModemBus(15000UL)) {
                    ntfy.send(alertMsg.c_str(), "KAPTAR RIASZTAS!", NtfyPriority::Max);
                    unlockModemBus();
                }
            }
#endif
            if (!gDeviceConnected) {
                stopBlePairingMode();
            }
        }
    }

    // Enforce idle BLE advertising timeout and stream periodic status while connected.
    if (!gBleActive) return;

    if (!gDeviceConnected && (long)(millis() - gBleTimeout) >= 0) {
        stopBlePairingMode();
        return;
    }

    if (gDeviceConnected && millis() - gLastLivePush > 3000) {
        gLastLivePush = millis();

        JsonDocument liveDoc;
        liveDoc["type"] = "live_stream";
        liveDoc["uptime"] = millis() / 1000;
        liveDoc["connected"] = true;
        liveDoc["boss_present"] = isBossMaintenanceActive();
        liveDoc["remaining_sec"] = getBossMaintenanceRemainingSec();
        liveDoc["mule_nodes"] = gRadioNodeCount;

        String payload;
        serializeJson(liveDoc, payload);
        sendBleResponse(payload);
    }
}