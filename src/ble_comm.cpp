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

// ─── Jogosult Telefonok BLE Kulcskarikája (Supabase -> Szerver -> Monitor) ─
static AuthBleKeyEntry gBleKeyring[MAX_AUTH_BLE_KEYS];
static int gBleKeyCount = 0;
static uint32_t gBleKeyringVersion = 0;
static bool gBleKeyringLoadedOnce = false;

// Deep-sleep ciklusokon átívelő replay-védelem (RTC gyorsmemóriában)
RTC_DATA_ATTR static uint32_t gRtcReplayTags[MAX_AUTH_BLE_KEYS] = {0};
RTC_DATA_ATTR static uint32_t gRtcReplayLastStep[MAX_AUTH_BLE_KEYS] = {0};

static int hexNibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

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

static void loadBleKeyringFromNvs() {
    gBleKeyringLoadedOnce = true;
    String raw = xteaLoadPref("boss_cfg", "ble_keys_enc");
    raw.trim();
    if (raw.length() < 10) return;
    applyAuthorizedBleKeysJsonPayload(raw);
}

void ensureBleKeyringLoaded() {
    if (!gBleKeyringLoadedOnce) {
        loadBleKeyringFromNvs();
    }
}

uint32_t getAuthorizedBleKeysVersion() {
    return gBleKeyringVersion;
}

int getAuthorizedBleKeyCount() {
    return gBleKeyCount;
}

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

// Maximum 1 kulcs / oldal a 250 bájtos ESP-NOW keretméret biztonságos betartásához!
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

// RTC RAM-ban tartott staging buffer, hogy deep sleep ciklusok között ne vesszen el a többoldalas BLE kulcsszinkron
RTC_DATA_ATTR static uint32_t s_bleStagingVer = 0;
RTC_DATA_ATTR static uint16_t s_bleStagingPagesMask = 0;
RTC_DATA_ATTR static AuthBleKeyEntry s_bleStagingRing[MAX_AUTH_BLE_KEYS];
RTC_DATA_ATTR static int s_bleStagingCount = 0;

// Monitoroldali kulcsoldal-befogadás a szerver comm_ack nyugtájából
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

static uint32_t tagBytesToU32(const uint8_t tag[4]) {
    return (static_cast<uint32_t>(tag[0]) << 24) |
           (static_cast<uint32_t>(tag[1]) << 16) |
           (static_cast<uint32_t>(tag[2]) << 8)  |
           static_cast<uint32_t>(tag[3]);
}

static uint32_t getRtcLastAcceptedStepForSlot(int idx, const uint8_t tag[4]) {
    if (idx < 0 || idx >= MAX_AUTH_BLE_KEYS) return 0;
    uint32_t t32 = tagBytesToU32(tag);
    if (gRtcReplayTags[idx] == t32) {
        return gRtcReplayLastStep[idx];
    }
    return 0;
}

static void setRtcLastAcceptedStepForSlot(int idx, const uint8_t tag[4], uint32_t step) {
    if (idx < 0 || idx >= MAX_AUTH_BLE_KEYS) return;
    gRtcReplayTags[idx] = tagBytesToU32(tag);
    gRtcReplayLastStep[idx] = step;
}

static bool verifyBleManufacturerPacket(const std::string& mfgData, String* outWho) {
    if (mfgData.size() < 14 || gBleKeyCount <= 0) return false;
    const uint8_t* p = reinterpret_cast<const uint8_t*>(mfgData.data());
    if (p[0] != 0xE5 || p[1] != 0xBE) return false;

    const uint8_t* payload = p + 2;
    uint32_t step30s = (static_cast<uint32_t>(payload[4]) << 24) |
                       (static_cast<uint32_t>(payload[5]) << 16) |
                       (static_cast<uint32_t>(payload[6]) << 8)  |
                       static_cast<uint32_t>(payload[7]);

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
        // Szigorú replay-védelem óraszinkronnal és anélkül is: csak növekvő 30 mp-es ablak fogadható el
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

        uint8_t diffBits = (digest[0] ^ payload[8]) |
                           (digest[1] ^ payload[9]) |
                           (digest[2] ^ payload[10]) |
                           (digest[3] ^ payload[11]);
        if (diffBits == 0) {
            key.lastAcceptedStep = step30s;
            setRtcLastAcceptedStepForSlot(i, key.tagBytes, step30s);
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

static String gPassiveStaticKey = "";

class PassiveBossPhoneScanCallbacks : public NimBLEAdvertisedDeviceCallbacks {
    void onResult(NimBLEAdvertisedDevice* dev) override {
        if (!dev || gPassiveBlePhoneFound) return;
        if (dev->getRSSI() < gPassiveBleMinRssi) return;

        // 1. Kézzel frissíthető fix BLE kulcs ellenőrzése (eszköznévben vagy manufacturer adatban, párosítás nélkül)
        if (gPassiveStaticKey.length() >= 6) {
            if (dev->haveName()) {
                String advName = dev->getName().c_str();
                if (advName.indexOf(gPassiveStaticKey) >= 0) {
                    gPassiveBleMatchedWho = "static_key:" + gPassiveStaticKey;
                    gPassiveBlePhoneFound = true;
                    return;
                }
            }
            if (dev->haveManufacturerData()) {
                std::string mfg = dev->getManufacturerData();
                if (mfg.find(gPassiveStaticKey.c_str()) != std::string::npos) {
                    gPassiveBleMatchedWho = "static_key:" + gPassiveStaticKey;
                    gPassiveBlePhoneFound = true;
                    return;
                }
            }
        }

        // 2. Meglévő 0xBEE5 TOTP HMAC-SHA256 kulcslista ellenőrzése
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

bool scanForAuthorizedBlePhone(uint32_t scanDurationMs, int8_t minRssi, String* outMatchedWho) {
    ensureBleKeyringLoaded();
    ensureBossSecretLoaded();

    gPassiveStaticKey = getBossSecret();
    bool hasStaticKey = (gPassiveStaticKey.length() >= 6);
    if (gBleKeyCount <= 0 && !hasStaticKey) return false;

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

// ─── BLE Állapotváltozók ────────────────────────────────────
static NimBLEServer* pServer = nullptr;
static NimBLECharacteristic* pTxCharacteristic = nullptr;
static NimBLECharacteristic* pRxCharacteristic = nullptr;

static bool gBleActive = false;
static bool gDeviceConnected = false;
static unsigned long gBleTimeout = 0;
static unsigned long gLastLivePush = 0;
static String gBleDeviceName = "BeeServer";

// ─── "Főni a telephelyen" & Előriasztási Állapotgép ─────────
static String gBossSecret = DEFAULT_BOSS_HMAC_SECRET;
static String gCurrentNonce = "";
static unsigned long gBossMaintenanceUntilMs = 0;
static bool gBossMaintenanceActiveFlag = false;
static String gBossAuthSourceTag = "none";

static bool gPendingAlarmActive = false;
static unsigned long gPendingAlarmDeadlineMs = 0;
static String gPendingAlarmMac = "";
static String gPendingAlarmReason = "";
static float gPendingAlarmTiltDeg = 0.0f;

static String generateRandomNonce() {
    uint32_t r1 = esp_random();
    uint32_t r2 = esp_random() ^ millis();
    char buf[20];
    snprintf(buf, sizeof(buf), "%08X%08X", (unsigned int)r1, (unsigned int)r2);
    return String(buf);
}

String getCurrentBossNonce() {
    if (gCurrentNonce.length() < 8) {
        gCurrentNonce = generateRandomNonce();
    }
    return gCurrentNonce;
}

String getBleServerName() {
    return gBleDeviceName;
}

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

void ensureBossSecretLoaded() {
    if (gBossSecretLoaded) return;
    gBossSecretLoaded = true;
    String storedSecret = xteaLoadPref("boss_cfg", "secret_enc");
    storedSecret.trim();
    if (storedSecret.length() >= 6) {
        gBossSecret = storedSecret;
    } else {
        gBossSecret = DEFAULT_BOSS_HMAC_SECRET;
    }
}

String getBossSecret() {
    ensureBossSecretLoaded();
    return gBossSecret;
}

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

uint32_t getBossMaintenanceRemainingSec() {
    if (!isBossMaintenanceActive()) return 0;
    long remMs = (long)(gBossMaintenanceUntilMs - millis());
    return remMs > 0 ? static_cast<uint32_t>(remMs / 1000L) : 0;
}

String getBossAuthSource() {
    return isBossMaintenanceActive() ? gBossAuthSourceTag : String("none");
}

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

void clearBossMaintenanceMode() {
    gBossMaintenanceActiveFlag = false;
    gBossMaintenanceUntilMs = 0;
    gBossAuthSourceTag = "none";
    diagAdd("[FŐNI] Karbantartási mód kézzel lezárva – éles védelem aktív!");
}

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

// ─── Adat-öszvér (Data Mule) Helyi Mérés- és Konfigcsere ────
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

        String cleanMac = gRadioNodes[i].macAddress;
        cleanMac.replace(":", "");
        String fn = "/comm_tel_" + cleanMac + ".json";
        if (LittleFS.exists(fn)) {
            File f = LittleFS.open(fn, FILE_READ);
            if (f) {
                JsonDocument fDoc;
                if (!deserializeJson(fDoc, f)) {
                    float wt = fDoc["weight_kg"] | fDoc["w"] | 0.0f;
                    float zcr = fDoc["audio_zcr"] | fDoc["z"] | 0.0f;
                    if (wt > 0.0f) n["wt"] = serialized(String(wt, 2));
                    if (zcr > 0.0f) n["zcr"] = serialized(String(zcr, 1));
                }
                f.close();
            }
        }
    }

    String out;
    serializeJson(doc, out);
    return out;
}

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

// ─── Monitor Mozgás / Dőlés Előriasztás ─────────────────────
void triggerMonitorMovementAlert(
    const String& monitorMac,
    const String& alertReason,
    float tiltDeg
) {
    if (isBossMaintenanceActive()) {
        if (getBossMaintenanceRemainingSec() < 900) {
            activateBossMaintenanceMode(1800, gBossAuthSourceTag);
        }
        diagAdd("[FŐNI MÓD] Kaptármozgás nyugtázva (" + monitorMac + " - " + alertReason + "), riasztás elnyomva.");
        return;
    }

    String matchedPhone;
    if (scanForAuthorizedBlePhone(1200, -78, &matchedPhone)) {
        activateBossMaintenanceMode(1800, "ble_beacon:" + matchedPhone);
        diagAdd("[FŐNI BLE-JEL] Jogosult telefon a közelben (" + matchedPhone + ") -> riasztás elnyomva (" + monitorMac + ").");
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

// ─── BLE Callbacks ──────────────────────────────────────────
class ServerCallbacks : public NimBLEServerCallbacks {
    void onConnect(NimBLEServer* pServer) override {
        gDeviceConnected = true;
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

    void onDisconnect(NimBLEServer* pServer) override {
        gDeviceConnected = false;
        diagAdd("[BLE] Telefon lecsatlakozott.");
        stopBlePairingMode();
    }
};

class RxCallbacks : public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic* pCharacteristic) override {
        std::string rxValue = pCharacteristic->getValue();
        if (rxValue.empty()) return;

        String rxString = String(rxValue.c_str());
        JsonDocument doc;
        DeserializationError error = deserializeJson(doc, rxString);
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
            clearBossMaintenanceMode();
            sendBleResponse("{\"status\":\"ok\",\"boss_present\":false}");
        }
        else if (strcmp(cmd, "mule_pull") == 0) {
            if (!isBossMaintenanceActive()) {
                sendBleResponse("{\"status\":\"denied\",\"msg\":\"Elobb boss_auth szukseges!\"}");
                return;
            }
            sendBleResponse(buildDataMuleJson());
        }
        else if (strcmp(cmd, "sync_hive_cfg") == 0) {
            if (!isBossMaintenanceActive()) {
                sendBleResponse("{\"status\":\"denied\",\"msg\":\"Elobb boss_auth szukseges!\"}");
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
            if (!isBossMaintenanceActive()) {
                sendBleResponse("{\"status\":\"denied\"}");
                return;
            }
            String newSec = doc["secret"] | "";
            if (newSec.length() >= 6) {
                saveBossSecret(newSec);
                sendBleResponse("{\"status\":\"ok\",\"type\":\"secret_saved\"}");
            } else {
                sendBleResponse("{\"status\":\"error\",\"msg\":\"Min 6 karakter\"}");
            }
        }
        else if (strcmp(cmd, "set_airtag_key") == 0) {
            if (!isBossMaintenanceActive()) {
                sendBleResponse("{\"status\":\"denied\"}");
                return;
            }
            String pubHex = doc["pub_hex"] | "";
            uint8_t slot = doc["slot"] | 0;
            bool ok = setAirtagPublicKeyHex(pubHex, slot);
            sendBleResponse(ok ? "{\"status\":\"ok\",\"type\":\"airtag_key_saved\"}" : "{\"status\":\"error\",\"msg\":\"56 hex karakter (28 bajt P-224) szukseges\"}");
        }
        else if (strcmp(cmd, "get_airtag_key") == 0) {
            if (!isBossMaintenanceActive()) {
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
            // Biztonság: a privát kulcs (auto_priv_hex) titkosítatlan BLE GATT-on soha nem kerül kiadásra!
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
            stopBlePairingMode();
        }
    }
};

// ─── Inicializálás ──────────────────────────────────────────
void initBleServer() {
    // GPIO 34 (PIN_HALL) input-only láb belső felhúzó ellenállás nélkül -> külső 10k pull-up ajánlott!
    pinMode(PIN_HALL, INPUT);

    String storedSecret = xteaLoadPref("boss_cfg", "secret_enc");
    storedSecret.trim();
    if (storedSecret.length() >= 6) {
        gBossSecret = storedSecret;
    } else {
        gBossSecret = DEFAULT_BOSS_HMAC_SECRET;
    }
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

// ─── Párosítási és Csatlakozási Mód ────────────────────────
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

void stopBlePairingMode() {
    if (!gBleActive) return;

    NimBLEDevice::getAdvertising()->stop();
    if (pServer && pServer->getConnectedCount() > 0) {
        pServer->disconnect(0);
    }

    gBleActive = false;
    gDeviceConnected = false;

    diagAdd("[BLE] Bluetooth leállítva. 2.4 GHz rádió visszatért az ESP-NOW-hoz.");
}

bool isBleActive() {
    return gBleActive;
}

bool isBleConnected() {
    return gDeviceConnected;
}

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

// ─── Rejtett Mágnes (Hall / Reed) Figyelése ─────────────────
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

// ─── Fő Ciklus & Előriasztás Kiértékelése ───────────────────
void bleLoop() {
    checkMagnetTrigger();
    isBossMaintenanceActive();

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
                if (gData.active) {
                    ntfy.send(alertMsg.c_str(), "KAPTAR RIASZTAS!", NtfyPriority::Max);
                }
            }
#endif
            if (!gDeviceConnected) {
                stopBlePairingMode();
            }
        }
    }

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