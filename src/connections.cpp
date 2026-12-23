#include "connections.h"
#include "config.h"
#include "diag_log.h"
#include "syrup_manager.h"
#include "ble_comm.h"
#include "radio_crypto.h"
#include <WiFi.h>
#include <ArduinoJson.h>
#include <LittleFS.h>
#include <RadioLib.h>
#include <SPI.h>
#include <Preferences.h>
#include <esp_wifi.h>
#include <time.h>

static uint32_t getCurrentSyncedUnixTimestamp() {
    time_t nowUtc = time(nullptr);
    return (nowUtc > 1704067200L) ? static_cast<uint32_t>(nowUtc) : 0U;
}

extern uint8_t gApChannel;

// --- PÁROSÍTÁSHOZ SZÜKSÉGES GLOBÁLIS VÁLTOZÓK ---
volatile bool gPairingMode = false;
volatile uint8_t gNewlyPairedMonitorId = 0;
String gRegMacAddress = "";

// ─── DIAGNOSZTIKA NAPLÓ ÉS RAM GYORSTÁR ───
static String gRadioLog = "";
RadioNodeState gRadioNodes[MAX_RADIO_NODES];
int gRadioNodeCount = 0;

String getRadioLog() { return gRadioLog; }
void clearRadioLog() { gRadioLog = ""; }

// ─── ESP-NOW DEDIKÁLT PUFFER ───
#define MAX_ESP_NOW_LOGS 15
static String espNowLogs[MAX_ESP_NOW_LOGS];
static int espNowLogHead = 0;
static int espNowLogCount = 0;

uint8_t loadSavedEspNowChannel() {
    Preferences prefs;
    prefs.begin("wifi_cfg", true);
    uint8_t ch = prefs.getUChar("esp_channel", 1);
    prefs.end();
    return ch;
}

void saveEspNowChannel(uint8_t ch) {
    Preferences prefs;
    prefs.begin("wifi_cfg", false);
    prefs.putUChar("esp_channel", ch);
    prefs.end();
}

void addEspNowLog(const String& mac, const String& info) {
    unsigned long uptimeSec = millis() / 1000;
    String line = "[" + String(uptimeSec) + "s] MAC: " + mac + " -> " + info;
    espNowLogs[espNowLogHead] = line;
    espNowLogHead = (espNowLogHead + 1) % MAX_ESP_NOW_LOGS;
    if (espNowLogCount < MAX_ESP_NOW_LOGS) espNowLogCount++;
}

String getEspNowLogsJson() {
    JsonDocument doc;
    JsonArray arr = doc.to<JsonArray>();
    int start = (espNowLogCount < MAX_ESP_NOW_LOGS) ? 0 : espNowLogHead;
    for (int i = 0; i < espNowLogCount; i++) {
        int idx = (start + i) % MAX_ESP_NOW_LOGS;
        arr.add(espNowLogs[idx]);
    }
    String json;
    serializeJson(doc, json);
    return json;
}

void addLogEntry(const String& proto, const String& mac, const String& info) {
    unsigned long uptimeSec = millis() / 1000;
    String line = "[" + String(uptimeSec) + "s][" + proto + "] MAC: " + mac + " | " + info + "\n";
    Serial.print(line);
    gRadioLog = line + gRadioLog;
    if (gRadioLog.length() > 2000) gRadioLog = gRadioLog.substring(0, 2000);
}

// Gyorstár frissítő függvény
void updateNodeRamCache(const String& mac, float temp, float hum, float vbat, uint32_t reportedKeyVer) {
    for (int i = 0; i < gRadioNodeCount; i++) {
        if (gRadioNodes[i].macAddress == mac) {
            gRadioNodes[i].tempInt = temp;
            gRadioNodes[i].humidity = hum;
            gRadioNodes[i].vbat = vbat;
            gRadioNodes[i].lastSeen = millis();
            if (reportedKeyVer > 0) {
                gRadioNodes[i].knownBleKeyVer = reportedKeyVer;
            }
            return;
        }
    }
    if (gRadioNodeCount < MAX_RADIO_NODES) {
        gRadioNodes[gRadioNodeCount].macAddress = mac;
        gRadioNodes[gRadioNodeCount].tempInt = temp;
        gRadioNodes[gRadioNodeCount].humidity = hum;
        gRadioNodes[gRadioNodeCount].vbat = vbat;
        gRadioNodes[gRadioNodeCount].lastSeen = millis();
        gRadioNodes[gRadioNodeCount].knownBleKeyVer = reportedKeyVer;
        gRadioNodes[gRadioNodeCount].nextKeyChunkPage = 0;
        gRadioNodeCount++;
    }
}

static RadioNodeState* findNodeInRamCache(const String& mac) {
    for (int i = 0; i < gRadioNodeCount; i++) {
        if (gRadioNodes[i].macAddress == mac) return &gRadioNodes[i];
    }
    return nullptr;
}

SPIClass spiLoRa(FSPI);
SX1262 radio = new Module(LORA_NSS, LORA_DIO1, LORA_RST, LORA_BUSY);
volatile bool loraReceivedFlag = false;

#if defined(ESP32)
  IRAM_ATTR
#endif
void setLoraFlag(void) { loraReceivedFlag = true; }

// ─── KÖZÖS JSON FELDOLGOZÓ ───
void processIncomingJson(const String& payload, const String& protocol, const String& fallbackMac) {
    JsonDocument doc;
    DeserializationError error = deserializeJson(doc, payload);

    if (error) {
        addLogEntry(protocol, fallbackMac, "JSON hiba: " + String(error.c_str()));
        return;
    }

    String commType = doc["comm_type"] | doc["t"] | "unknown";
    if (commType == "aud") commType = "comm_aud";
    if (commType == "tel") commType = "comm_tel";

    String deviceMac = doc["device_mac"] | doc["m"] | fallbackMac;
    uint32_t reportedKv = doc["kv"] | 0;
    if (reportedKv > 0) {
        RadioNodeState* st = findNodeInRamCache(deviceMac);
        if (st) st->knownBleKeyVer = reportedKv;
    }

    // Ha egy kaptármonitor piszkáláskor helyben meghallotta a fix BLE kulcsot vagy a 0xBEE5 Főni/Segítő jelet ("semmi gond")
    String motionStatus = doc["status"] | "";
    if (doc["boss_tag"].is<const char*>()) {
        String who = doc["boss_tag"].as<String>();
        if (who.length() > 0) {
            activateBossMaintenanceMode(1800, "monitor_ble:" + who);
            addLogEntry(protocol, deviceMac, "Semmi gond – jogosult BLE jelenlét a kaptárnál: " + who);
        }
    } else if (motionStatus == "ok_authorized" || commType == "motion_ok") {
        activateBossMaintenanceMode(1800, "monitor_ble:static_key");
        addLogEntry(protocol, deviceMac, "Semmi gond – jogosult mozgás (fix BLE kulcs egyezés).");
    }

    if (commType == "motion_ok") {
        return;
    }

    // Ha egy korábban ellopott / AirTag módba kapcsolt monitor visszatért
    if (doc["stolen_recovered"] == true) {
        addLogEntry(protocol, deviceMac, "VISSZAKERÜLT KAPTÁR! Lopott AirTag jeladó mód leállítva.");
    }

    if (commType == "server_ping") {
        return;
    }

    if (commType == "refill_req" || commType == "szirup_req") {
        String targetTank = doc["tank_id"] | "ABC";
        bool ok = syrupRequestRefill(deviceMac.c_str(), targetTank.c_str());
        addLogEntry(protocol, deviceMac, ok ? "Utántöltés elfogadva (ABC)" : "Utántöltés elutasítva / SZTOJ");
        return;
    }

    if (commType == "alarm" || commType == "tilt_alarm") {
        float tiltDeg = doc["tilt_deg"] | doc["tilt"] | 30.0f;
        String reason = doc["reason"] | "Kaptár elmozdulás / nyitás";
        triggerMonitorMovementAlert(deviceMac, reason, tiltDeg);
        return;
    }

    if (commType != "comm_tel" && commType != "comm_aud") {
        addLogEntry(protocol, deviceMac, "Ismeretlen comm_type: " + commType);
        return;
    }

    bool isTilted = doc["is_tilted"] | false;
    float tiltDeg = doc["tilt_deg"] | doc["tilt"] | 0.0f;
    if (isTilted || fabs(tiltDeg) >= 25.0f) {
        triggerMonitorMovementAlert(deviceMac, "Dőlés (" + String(tiltDeg, 0) + " fok)", tiltDeg);
    }

    String info = "";
    if (commType == "comm_tel") {
        float vbat = doc["sensors"]["power"]["battery_v"] | doc["v"] | 0.0;
        float temp = doc["sensors"]["sht40"]["temp_c"] | doc["tp"] | 0.0;
        float hum = doc["sensors"]["sht40"]["humidity_pct"] | doc["hm"] | 0.0;

        info = "Akku: " + String(vbat, 2) + "V, Belső Hő: " + String(temp, 1) + "°C";
        updateNodeRamCache(deviceMac, temp, hum, vbat);

        if (doc["sensors"]["feeder_distance_mm"].is<uint16_t>()) {
            uint16_t distMm = doc["sensors"]["feeder_distance_mm"];
            syrupReportFeederLevel(deviceMac.c_str(), distMm);
        } else if (doc["feed_mm"].is<uint16_t>()) {
            uint16_t distMm = doc["feed_mm"];
            syrupReportFeederLevel(deviceMac.c_str(), distMm);
        }
    } else {
        float zcr = doc["audio"]["zcr_hz"] | doc["a"]["z"] | doc["z"] | 0.0;
        info = "Audio csomag érkezett (ZCR: " + String(zcr, 1) + " Hz)";
    }

    addLogEntry(protocol, deviceMac, info);

    String cleanMac;
    cleanMac.reserve(16);
    for (size_t i = 0; i < deviceMac.length() && cleanMac.length() < 16; i++) {
        char c = deviceMac[i];
        if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f')) {
            cleanMac += static_cast<char>(toupper(c));
        }
    }
    if (cleanMac.length() < 4) {
        Serial.println("[FS] Érvénytelen eszköz MAC – fájlírás elutasítva!");
        return;
    }
    String safeType = "comm_misc";
    if (commType == "comm_tel" || commType == "comm_aud" || commType == "comm_audio" ||
        commType == "comm_hb" || commType == "tel" || commType == "aud" ||
        commType == "audio" || commType == "hb") {
        safeType = commType;
    }
    String filename = "/" + safeType + "_" + cleanMac + ".json";

    File file = LittleFS.open(filename, FILE_WRITE);
    if (!file) {
        Serial.println("[FS] Nem sikerült megnyitni a fájlt írásra!");
        return;
    }
    serializeJson(doc, file);
    file.close();
}

// ─── ESP-NOW LOGIKA ───
void sendEspNowAck(const uint8_t *mac_addr, int rssi) {
    char macStr[18];
    snprintf(macStr, sizeof(macStr), "%02X:%02X:%02X:%02X:%02X:%02X",
             mac_addr[0], mac_addr[1], mac_addr[2], mac_addr[3], mac_addr[4], mac_addr[5]);

    JsonDocument ackDoc;
    ackDoc["t"] = "comm_ack";
    ackDoc["sleep_sec"] = 300;
    ackDoc["timestamp"] = getCurrentSyncedUnixTimestamp();
    ackDoc["server_rssi"] = rssi;
    ackDoc["boss_present"] = isBossMaintenanceActive();
    ackDoc["kv"] = getAuthorizedBleKeysVersion();

    bool sentKeyChunk = false;
    RadioNodeState* nodeSt = findNodeInRamCache(String(macStr));
    uint32_t nodeKv = nodeSt ? nodeSt->knownBleKeyVer : 0;
    if (getAuthorizedBleKeysVersion() > 0 && nodeKv != getAuthorizedBleKeysVersion()) {
        uint8_t page = nodeSt ? nodeSt->nextKeyChunkPage : 0;
        uint8_t totalPages = 0;
        String chunkStr = exportCompactBleKeyChunkJson(nodeKv, page, &totalPages);
        if (chunkStr.length() > 0) {
            JsonDocument chunkDoc;
            if (!deserializeJson(chunkDoc, chunkStr)) {
                ackDoc["kp"] = chunkDoc["kp"];
                ackDoc["kt"] = chunkDoc["kt"];
                ackDoc["k"] = chunkDoc["k"];
                sentKeyChunk = true;
                if (nodeSt && totalPages > 0) {
                    nodeSt->nextKeyChunkPage = (page + 1) % totalPages;
                }
            }
        }
    }

    // Statikus BLE kulcsot csak akkor küldünk, ha nincs éppen kulcsoldal a 250B ESP-NOW keretben
    if (!sentKeyChunk) {
        String staticBleKey = getBossSecret();
        if (staticBleKey.length() >= 6) {
            ackDoc["static_ble_key"] = staticBleKey;
        }
    }

    bool cfgLocked = false;
    uint16_t cfgAcousticMin = 60;
    if (getMuleHiveConfig(String(macStr), &cfgLocked, &cfgAcousticMin)) {
        ackDoc["locked"] = cfgLocked;
        ackDoc["acoustic_min"] = cfgAcousticMin;
    }

    uint32_t remSec = 0;
    if (syrupIsMonitorInSztoj(macStr, &remSec)) {
        ackDoc["cmd"] = "sztoj";
        ackDoc["sztoj"] = true;
        ackDoc["sleep_sec"] = remSec > 0 ? remSec : 300;
        Serial.printf("[ESP-NOW SZTOJ] Monitor %s várakoztatva (%ds alvás)\n", macStr, (int)ackDoc["sleep_sec"]);
    }

    String ackPayload;
    serializeJson(ackDoc, ackPayload);

    // Kemény ESP-NOW 250 bájtos keretkorlát védelem (20B KBR1 AES-256-GCM overhead -> max 230B plaintext)
    static constexpr size_t kMaxEspNowPlain = 250 - RADIO_CRYPTO_OVERHEAD;
    if (ackPayload.length() > kMaxEspNowPlain) {
        ackDoc.remove("static_ble_key");
        ackDoc.remove("locked");
        ackDoc.remove("acoustic_min");
        ackPayload = "";
        serializeJson(ackDoc, ackPayload);
    }
    if (ackPayload.length() > kMaxEspNowPlain) {
        ackDoc.remove("k");
        ackDoc.remove("kp");
        ackDoc.remove("kt");
        ackPayload = "";
        serializeJson(ackDoc, ackPayload);
    }

    if (!esp_now_is_peer_exist(mac_addr)) {
        esp_now_peer_num_t pn = {};
        if (esp_now_get_peer_num(&pn) == ESP_OK && pn.total_num >= 18) {
            esp_now_peer_info_t oldPeer = {};
            if (esp_now_fetch_peer(true, &oldPeer) == ESP_OK) {
                esp_now_del_peer(oldPeer.peer_addr);
            }
        }
        esp_now_peer_info_t peerInfo = {};
        memcpy(peerInfo.peer_addr, mac_addr, 6);
        peerInfo.channel = 0;
        peerInfo.encrypt = false;
        esp_now_add_peer(&peerInfo);
    }

    uint8_t sealed[250];
    size_t sealedLen = radioCryptoSeal(
        reinterpret_cast<const uint8_t*>(ackPayload.c_str()),
        ackPayload.length(),
        sealed,
        sizeof(sealed)
    );
    if (sealedLen == 0) {
        Serial.println("[RCRYPT] Hiba az ESP-NOW nyugta titkosításakor!");
        return;
    }

    if (esp_now_send(mac_addr, sealed, sealedLen) != ESP_OK) {
        Serial.println("[ESP-NOW] Hiba a nyugta küldésekor!");
    } else {
        Serial.printf("[ESP-NOW] Titkosított válasz elküldve (%uB, Alvás: %ds)\n",
                      static_cast<unsigned>(sealedLen), (int)ackDoc["sleep_sec"]);
    }
}

#include <freertos/FreeRTOS.h>
#include <freertos/queue.h>

static constexpr size_t ESPNOW_MAX_FRAME_LEN = 250;
static constexpr UBaseType_t ESPNOW_RX_QUEUE_DEPTH = 12;

struct EspNowRxItem {
    uint8_t mac[6];
    uint16_t len;
    uint8_t data[ESPNOW_MAX_FRAME_LEN];
};

static QueueHandle_t sEspNowRxQueue = nullptr;

static void handleEspNowPacket(const uint8_t *mac_addr, const uint8_t *incomingData, int len) {
    if (!mac_addr || !incomingData || len <= 0) return;

    char macStr[18];
    snprintf(macStr, sizeof(macStr), "%02X:%02X:%02X:%02X:%02X:%02X",
             mac_addr[0], mac_addr[1], mac_addr[2], mac_addr[3], mac_addr[4], mac_addr[5]);

    int rssi = -65;

    uint8_t openedBuf[ESPNOW_MAX_FRAME_LEN];
    const uint8_t* activeData = incomingData;
    int activeLen = len;
    if (radioCryptoIsEnvelope(incomingData, static_cast<size_t>(len))) {
        size_t decLen = radioCryptoOpen(
            mac_addr,
            incomingData,
            static_cast<size_t>(len),
            openedBuf,
            sizeof(openedBuf)
        );
        if (decLen == 0) {
            Serial.printf("[RCRYPT] Elutasított/hamisított vagy replay ESP-NOW csomag: %s\n", macStr);
            return;
        }
        activeData = openedBuf;
        activeLen = static_cast<int>(decLen);
    } else if (radioCryptoIsCustomKey()) {
        Serial.printf("[RCRYPT] Titkosítatlan ESP-NOW csomag elutasítva (egyedi kulcs aktív): %s\n", macStr);
        return;
    }

    if (activeLen == sizeof(HiveDataMsg) && activeData[0] != '{') {
        const HiveDataMsg* bin = reinterpret_cast<const HiveDataMsg*>(activeData);
        float vbat = bin->battery_mv / 1000.0f;
        updateNodeRamCache(String(macStr), bin->temp_c, bin->humidity_pct, vbat);
        if (bin->feed_distance_mm > 0) {
            syrupReportFeederLevel(macStr, bin->feed_distance_mm);
        }
        if (bin->reason == WAKE_ALARM_TILT) {
            triggerMonitorMovementAlert(String(macStr), "Bináris dőlés/mozgás riasztás", 30.0f);
        }
        addLogEntry("ESP-NOW", String(macStr),
                    "Bináris telemetria (ID #" + String(bin->monitor_id) +
                    ", Hő: " + String(bin->temp_c, 1) + "°C, Akku: " + String(vbat, 2) + "V)");
        sendEspNowAck(mac_addr, rssi);
        return;
    }

    String payload = String((char*)activeData, activeLen);
    Serial.printf("[ESP-NOW DIAG] Bejövő tőle: %s | Tartalom: %s\n", macStr, payload.c_str());

    addEspNowLog(String(macStr), "Méret: " + String(activeLen) + "b");

    JsonDocument tempDoc;
    DeserializationError jsonErr = deserializeJson(tempDoc, payload);
    if (!jsonErr) {
        String commType = tempDoc["t"] | tempDoc["comm_type"] | "";
        if (commType == "knock") {
            if (gPairingMode) {
                Serial.printf("[ESP-NOW] Párosítási kérés érkezett: %s\n", macStr);

                JsonDocument ackDoc;
                ackDoc["t"] = "knock_ack";
                String ackPayload;
                serializeJson(ackDoc, ackPayload);

                if (!esp_now_is_peer_exist(mac_addr)) {
                    esp_now_peer_info_t peerInfo = {};
                    memcpy(peerInfo.peer_addr, mac_addr, 6);
                    peerInfo.channel = 0;
                    peerInfo.encrypt = false;
                    esp_now_add_peer(&peerInfo);
                }

                uint8_t sealedAck[250];
                size_t sealedAckLen = radioCryptoSeal(
                    reinterpret_cast<const uint8_t*>(ackPayload.c_str()),
                    ackPayload.length(),
                    sealedAck,
                    sizeof(sealedAck)
                );
                if (sealedAckLen > 0) {
                    esp_now_send(mac_addr, sealedAck, sealedAckLen);
                }

                gRegMacAddress = String(macStr);
                gNewlyPairedMonitorId = 99;
                gPairingMode = false;

                Serial.println("[ESP-NOW] Párosítás sikeres, knock_ack elküldve!");
            } else {
                Serial.printf("[ESP-NOW] Párosítás elutasítva, nincs aktív párosítási mód (MAC: %s)\n", macStr);
            }
            return;
        }
    }

    String logMsg = "ESP-NOW csomag érkezett (" + String(len) + " bájt) | Nyers: " + payload;
    addLogEntry("ESP-NOW", String(macStr), logMsg);

    processIncomingJson(payload, "ESP-NOW", String(macStr));
    sendEspNowAck(mac_addr, rssi);
}

// A Wi-Fi RX callbackben kizárólag másolás és nem-blokkoló queue-ba helyezés történik!
// Minden JSON, LittleFS, BLE scan, Ntfy és ACK művelet a fő loop()-ban (processEspNowQueue) fut.
void onEspNowReceive(const uint8_t *mac_addr, const uint8_t *incomingData, int len) {
    if (!mac_addr || !incomingData || len <= 0 || len > static_cast<int>(ESPNOW_MAX_FRAME_LEN)) {
        return;
    }
    if (!sEspNowRxQueue) return;

    EspNowRxItem item;
    memcpy(item.mac, mac_addr, 6);
    item.len = static_cast<uint16_t>(len);
    memcpy(item.data, incomingData, static_cast<size_t>(len));
    xQueueSend(sEspNowRxQueue, &item, 0);
}

void processEspNowQueue() {
    if (!sEspNowRxQueue) return;
    EspNowRxItem item;
    while (xQueueReceive(sEspNowRxQueue, &item, 0) == pdTRUE) {
        handleEspNowPacket(item.mac, item.data, static_cast<int>(item.len));
    }
}

void initServerEspNow() {
    radioCryptoInit();
    Serial.printf("[WIFI/ESP-NOW] Indítás a szinkronizált %d. csatornán...\n", gApChannel);

    if (!sEspNowRxQueue) {
        sEspNowRxQueue = xQueueCreate(ESPNOW_RX_QUEUE_DEPTH, sizeof(EspNowRxItem));
        if (!sEspNowRxQueue) {
            Serial.println("ESP-NOW RX queue létrehozási HIBA!");
        }
    }

    esp_wifi_set_channel(gApChannel, WIFI_SECOND_CHAN_NONE);

    if (esp_now_init() != ESP_OK) {
        Serial.println("ESP-NOW inicializálás HIBA a szerveren!");
        return;
    }

    esp_now_register_recv_cb((esp_now_recv_cb_t)onEspNowReceive);

    Serial.println("[ESP-NOW] Készen áll a rögzített csatornán.");
}

// ─── LORA (SX1262) LOGIKA ───
bool sendLoraAck(const String& targetMac, int rssi) {
    JsonDocument ackDoc;
    ackDoc["comm_type"] = "comm_ack";
    ackDoc["target_mac"] = targetMac;
    ackDoc["sleep_sec"] = 300;
    ackDoc["timestamp"] = getCurrentSyncedUnixTimestamp();
    ackDoc["server_rssi"] = rssi;
    ackDoc["boss_present"] = isBossMaintenanceActive();
    ackDoc["kv"] = getAuthorizedBleKeysVersion();
    String staticBleKey = getBossSecret();
    if (staticBleKey.length() >= 6) {
        ackDoc["static_ble_key"] = staticBleKey;
    }

    RadioNodeState* loraNodeSt = findNodeInRamCache(targetMac);
    uint32_t loraNodeKv = loraNodeSt ? loraNodeSt->knownBleKeyVer : 0;
    if (getAuthorizedBleKeysVersion() > 0 && loraNodeKv != getAuthorizedBleKeysVersion()) {
        uint8_t page = loraNodeSt ? loraNodeSt->nextKeyChunkPage : 0;
        uint8_t totalPages = 0;
        String chunkStr = exportCompactBleKeyChunkJson(loraNodeKv, page, &totalPages);
        if (chunkStr.length() > 0) {
            JsonDocument chunkDoc;
            if (!deserializeJson(chunkDoc, chunkStr)) {
                ackDoc["kp"] = chunkDoc["kp"];
                ackDoc["kt"] = chunkDoc["kt"];
                ackDoc["k"] = chunkDoc["k"];
                if (loraNodeSt && totalPages > 0) {
                    loraNodeSt->nextKeyChunkPage = (page + 1) % totalPages;
                }
            }
        }
    }

    bool cfgLocked = false;
    uint16_t cfgAcousticMin = 60;
    if (getMuleHiveConfig(targetMac, &cfgLocked, &cfgAcousticMin)) {
        ackDoc["locked"] = cfgLocked;
        ackDoc["acoustic_min"] = cfgAcousticMin;
    }

    uint32_t remSec = 0;
    if (syrupIsMonitorInSztoj(targetMac.c_str(), &remSec)) {
        ackDoc["cmd"] = "sztoj";
        ackDoc["sztoj"] = true;
        ackDoc["sleep_sec"] = remSec > 0 ? remSec : 300;
    }

    String ackPayload;
    serializeJson(ackDoc, ackPayload);

    uint8_t sealedLora[255];
    static constexpr size_t kMaxLoraPlain = sizeof(sealedLora) - RADIO_CRYPTO_OVERHEAD;
    if (ackPayload.length() > kMaxLoraPlain) {
        ackDoc.remove("static_ble_key");
        ackDoc.remove("locked");
        ackDoc.remove("acoustic_min");
        ackPayload = "";
        serializeJson(ackDoc, ackPayload);
    }
    if (ackPayload.length() > kMaxLoraPlain) {
        ackDoc.remove("k");
        ackDoc.remove("kp");
        ackDoc.remove("kt");
        ackPayload = "";
        serializeJson(ackDoc, ackPayload);
    }

    size_t sealedLoraLen = radioCryptoSeal(
        reinterpret_cast<const uint8_t*>(ackPayload.c_str()),
        ackPayload.length(),
        sealedLora,
        sizeof(sealedLora)
    );
    if (sealedLoraLen == 0) {
        Serial.println("[RCRYPT] Hiba a LoRa nyugta titkosításakor!");
        return false;
    }

    int state = radio.transmit(sealedLora, sealedLoraLen);
    radio.startReceive();

    if (state == RADIOLIB_ERR_NONE) {
        Serial.println("[LORA] Nyugta elküldve: " + targetMac);
        return true;
    }
    Serial.printf("[LORA] Hiba a nyugta küldésekor: %d\n", state);
    return false;
}

bool initServerLoRa() {
    radioCryptoInit();
    if (!LittleFS.begin(true)) {
        Serial.println("[FS] LittleFS hiba!");
    }

    spiLoRa.begin(LORA_SCK, LORA_MISO, LORA_MOSI, LORA_NSS);

    int state = radio.begin(868.0, 125.0, 9, 7, 0x12, 14, 8, 1.6, false);
    if (state != RADIOLIB_ERR_NONE) {
        Serial.printf("[LORA] Init hiba: %d\n", state);
        return false;
    }

    radio.setRfSwitchPins(LORA_RXEN, LORA_TXEN);
    radio.setDio1Action(setLoraFlag);

    state = radio.startReceive();
    if (state == RADIOLIB_ERR_NONE) {
        Serial.println(F("[LORA] Készen áll (868 MHz)."));
        return true;
    }
    return false;
}

void handleLoRaReceive() {
    if (loraReceivedFlag) {
        loraReceivedFlag = false;
        uint8_t rawLora[256];
        size_t rxLen = radio.getPacketLength();
        if (rxLen > sizeof(rawLora)) rxLen = sizeof(rawLora);
        int state = (rxLen > 0) ? radio.readData(rawLora, rxLen) : RADIOLIB_ERR_RX_TIMEOUT;

        if (state == RADIOLIB_ERR_NONE && rxLen > 0) {
            uint8_t openedLora[256];
            String payload;
            if (radioCryptoIsEnvelope(rawLora, rxLen)) {
                size_t decLen = radioCryptoOpen(nullptr, rawLora, rxLen, openedLora, sizeof(openedLora));
                if (decLen == 0) {
                    Serial.println("[RCRYPT] Elutasított/hamisított LoRa csomag!");
                    radio.startReceive();
                    return;
                }
                payload = String(reinterpret_cast<const char*>(openedLora), decLen);
            } else if (radioCryptoIsCustomKey()) {
                Serial.println("[RCRYPT] Titkosítatlan LoRa csomag elutasítva (egyedi kulcs aktív)!");
                radio.startReceive();
                return;
            } else {
                payload = String(reinterpret_cast<const char*>(rawLora), rxLen);
            }
            JsonDocument tempDoc;
            if (!deserializeJson(tempDoc, payload)) {
                String deviceMac = tempDoc["device_mac"] | tempDoc["m"] | "UNKNOWN";
                if (radioCryptoIsEnvelope(rawLora, rxLen) && deviceMac != "UNKNOWN") {
                    unsigned int macVals[6] = {0};
                    if (sscanf(deviceMac.c_str(), "%2x:%2x:%2x:%2x:%2x:%2x",
                               &macVals[0], &macVals[1], &macVals[2],
                               &macVals[3], &macVals[4], &macVals[5]) == 6) {
                        uint8_t macBytes[6];
                        for (int i = 0; i < 6; i++) macBytes[i] = static_cast<uint8_t>(macVals[i]);
                        if (!radioCryptoCheckReplayForEnvelope(macBytes, rawLora, rxLen)) {
                            Serial.printf("[RCRYPT] Replay LoRa csomag elutasítva: %s\n", deviceMac.c_str());
                            radio.startReceive();
                            return;
                        }
                    }
                }
                int rssi = radio.getRSSI();
                processIncomingJson(payload, "LORA", deviceMac);
                if (deviceMac != "UNKNOWN") sendLoraAck(deviceMac, rssi);
            }
        } else if (state == RADIOLIB_ERR_CRC_MISMATCH) {
            addLogEntry("LORA", "UNKNOWN", "CRC hiba a bejövő csomagban.");
        }
        radio.startReceive();
    }
}