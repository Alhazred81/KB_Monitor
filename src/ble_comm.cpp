#include "ble_comm.h"
#include "config.h"
#include "connections.h"
#include "crypto.h"
#include "modem_mgr.h"
#include "NtfyClient.h"
#include "supabase_sync.h"
#include "web_common.h"
#include <NimBLEDevice.h>
#include <ArduinoJson.h>
#include <LittleFS.h>
#include <WiFi.h>
#include <mbedtls/md.h>

#if CURRENT_DEVICE_ROLE == ROLE_SERVER
extern NtfyClient ntfy;
extern DataConnState gData;
#endif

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

// Riasztás előtti 5.5 mp-es néma BLE ellenőrző ablak állapota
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

void saveBossSecret(const String& secret) {
    String clean = secret;
    clean.trim();
    if (clean.length() < 6) return;
    gBossSecret = clean;
    xteaSavePref("boss_cfg", "secret_enc", gBossSecret);
    diagAdd("[FŐNI] Új HMAC titkos kulcs elmentve (XTEA NVS).");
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
    if (durationSec > 14400) durationSec = 14400; // Max 4 óra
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
    // Egyszer használatos nonce rotálása visszajátszás (replay) ellen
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

        // Ha van LittleFS-ben részletes utolsó JSON csomag (súly / ZCR), abból is kiolvassuk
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

bool applyMuleHiveConfigJson(const String& mac, bool locked, uint16_t acousticMin, const String& feedingMode) {
    if (mac.length() < 4) return false;
    String cleanMac = mac;
    cleanMac.replace(":", "");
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
    String cleanMac = mac;
    cleanMac.replace(":", "");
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
    // 1. Ha a Főni már igazoltan a telephelyen van -> meghosszabbítjuk és elnyomjuk a riasztást!
    if (isBossMaintenanceActive()) {
        if (getBossMaintenanceRemainingSec() < 900) {
            activateBossMaintenanceMode(1800, gBossAuthSourceTag);
        }
        diagAdd("[FŐNI MÓD] Kaptármozgás nyugtázva (" + monitorMac + " - " + alertReason + "), riasztás elnyomva.");
        return;
    }

    // 2. Nincs még aktív Főni-mód -> 5.5 mp-es csendes BLE ellenőrző ablak indítása riasztás előtt!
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

        // Csatlakozáskor azonnal kiküldjük a kihívást, hogy az app késleltetés nélkül aláírhassa!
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
        else if (strcmp(cmd, "get_status") == 0) {
            JsonDocument resp;
            resp["status"] = "ok";
            resp["role"] = CURRENT_DEVICE_ROLE;
            resp["comm_mode"] = IS_WIRED_CAN ? "wired_can" : "wireless";
            resp["uptime"] = millis() / 1000;
            resp["rssi"] = WiFi.RSSI();
            resp["vbat"] = 4.15;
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
    pinMode(PIN_HALL, INPUT_PULLUP);

    String storedSecret = xteaLoadPref("boss_cfg", "secret_enc");
    storedSecret.trim();
    if (storedSecret.length() >= 6) {
        gBossSecret = storedSecret;
    } else {
        gBossSecret = DEFAULT_BOSS_HMAC_SECRET;
    }
    gCurrentNonce = generateRandomNonce();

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

    // Kezdetben a hirdetés ki van kapcsolva (ESP-NOW 100% szabad)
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
    pAdvertising->addServiceUUID(BLE_SERVICE_UUID);
    pAdvertising->setName(gBleDeviceName.c_str());
    pAdvertising->setScanResponse(true);
    pAdvertising->start();

    // STEALTH MÓD: Nincs semmilyen LED felkapcsolás!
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
    pTxCharacteristic->setValue(json.c_str());
    pTxCharacteristic->notify();
}

// ─── Rejtett Mágnes (Hall / Reed) Figyelése ─────────────────
// • 1.5 mp érintés -> BLE párosítási / adat-öszvér ablak (180 mp)
// • 4.0 mp folyamatos érintés VAGY 2 érintés 4 mp-en belül -> 30 perces Főni Karbantartási Mód (telefon nélkül is!)
void checkMagnetTrigger() {
    static unsigned long magnetPressStart = 0;
    static bool bleTriggered = false;
    static bool bossHoldTriggered = false;
    static unsigned long lastShortReleaseMs = 0;

    if (digitalRead(PIN_HALL) == LOW) {
        if (magnetPressStart == 0) {
            magnetPressStart = millis();
            // Dupla mágnes-érintés detektálása (4 mp-en belüli második érintés)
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
    // Lejárat ellenőrzése
    isBossMaintenanceActive();

    // Ha fut egy 5.5 mp-es előriasztási ablak, ellenőrizzük a határidőt
    if (gPendingAlarmActive) {
        if (isBossMaintenanceActive()) {
            gPendingAlarmActive = false;
        } else if ((long)(millis() - gPendingAlarmDeadlineMs) >= 0) {
            gPendingAlarmActive = false;
            bool suppressedByCloud = false;

#if CURRENT_DEVICE_ROLE == ROLE_SERVER
            // Másodlagos réteg: Ha helyi BLE-n nem válaszolt telefon, megkérdezzük a Supabase-t (ha van térerő)!
            bool cloudLocalVerified = false;
            if (gData.active && checkSupabaseBossPresence(&cloudLocalVerified)) {
                // Ha a kaptár nem borult fel (> 40°), vagy a felhőben is igazolt a helyi jelenlét -> nyugi, a Főni az!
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
